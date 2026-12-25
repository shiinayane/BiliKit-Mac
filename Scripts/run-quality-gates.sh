#!/bin/sh

set -eu

umask 077

mode="${1:-app}"
case "$mode" in
    static|package|app|ci-app) ;;
    *)
        echo "用法：$0 [static|package|app|ci-app]" >&2
        exit 2
        ;;
esac

repository_root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd -P)
cd "$repository_root"

# 只有 CI 缓存任务使用固定目录。先独占新建，清理时绝不接管已有目录。
cache_hit=${BILIKIT_CACHE_HIT:-}
if [ -n "$cache_hit" ] || [ "${BILIKIT_CACHE_SAVE:-}" = true ]; then
    cache_archive="${RUNNER_TEMP:?}/BiliKit-build.tar"
    artifact_root="$RUNNER_TEMP/BiliKit-quality-gate"
    mkdir "$artifact_root"
else
    artifact_root=$(mktemp -d "${TMPDIR:-/tmp}/BiliKit-quality-gate.XXXXXX")
fi
# 失败时把测试结果包留到 BILIKIT_FAILURE_OUTPUT（CI 上传为 artifact），其余一律清理。
save_failure_evidence() {
    [ -n "${BILIKIT_FAILURE_OUTPUT:-}" ] || return 0
    mkdir -p "$BILIKIT_FAILURE_OUTPUT"
    for bundle in "$artifact_root"/DerivedData/Logs/Test/*.xcresult; do
        [ -d "$bundle" ] && cp -R "$bundle" "$BILIKIT_FAILURE_OUTPUT/"
    done
    if [ -d "$artifact_root/package-test-results" ]; then
        cp -R "$artifact_root/package-test-results" "$BILIKIT_FAILURE_OUTPUT/"
    fi
    return 0
}

cleanup() {
    status=$?
    if [ "$status" -ne 0 ]; then
        save_failure_evidence || echo "[Gate] warning: 未能保存失败现场" >&2
    fi
    if ! rm -rf -- "$artifact_root" 2>/dev/null; then
        echo "[Gate] warning: 未能完整清理临时产物：$artifact_root" >&2
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

reset_build() {
    echo "::warning::构建缓存不可用，清空本次产物并冷构建"
    cache_hit=
    rm -rf -- "$artifact_root"
    mkdir "$artifact_root"
    . Scripts/isolated-toolchain.sh
}

if [ -n "$cache_hit" ]; then
    # 用 pax 保留纳秒时间，外层压缩与传输交给 actions/cache。
    if ! tar -xf "$cache_archive" -C "$artifact_root" ||
        ! python3 -B Scripts/ci-build-cache.py restore "$artifact_root/inputs.json"; then
        reset_build
    fi
fi
. Scripts/isolated-toolchain.sh

save_build() {
    [ "${BILIKIT_CACHE_SAVE:-}" = true ] || return 0
    # 只归档构建目录，不带 HOME、凭据、测试日志或结果。见 SECURITY-MODEL §7。
    python3 -B Scripts/ci-build-cache.py record "$artifact_root/inputs.json" &&
        tar --format pax -cf "$cache_archive" -C "$artifact_root" --exclude 'DerivedData/Logs' \
            inputs.json ModuleCache.noindex "$@" ||
        {
            rm -f -- "$cache_archive"
            echo "::warning::本次构建缓存未生成"
        }
}

run_static() {
    echo "[Gate] static"
    python3 -B Scripts/check-architecture.py
    python3 -B Scripts/check-file-length.py
    sh Scripts/check-secrets.sh
    sh Scripts/check-project-contract.sh
    python3 -B Scripts/check-localization.py
    sh Scripts/check-swift-format.sh
    git diff --check
    git diff --cached --check
    python3 -B -m unittest discover -s Scripts/tests -p 'test_*.py'

    echo "[Gate] release safety contracts"
    python3 -B -m unittest discover -s Scripts/release -p 'test_*.py'
    (cd Updates/cloudflare && python3 -B -m unittest discover -s tests)
}

# 播放测试等待 AVPlayer 重试时，其他模块可在独立进程中运行，避免 AppKit 测试共用主线程。
run_ci_package_tests() {
    # 构建并枚举一次。仅恢复后的构建失败允许冷重建，测试与完整性检查失败不重试。
    if ! swiftpm_test list --quiet > "$artifact_root/list.txt"; then
        [ -n "$cache_hit" ] || return 1
        reset_build
        swiftpm_test list --quiet > "$artifact_root/list.txt"
    fi

    # SwiftPM 在 --skip-build 下也独占工作目录。用 APFS 写时复制隔离锁，副本不进入缓存。
    playback_root="$artifact_root/playback"
    mkdir "$playback_root"
    cp -cR "$artifact_root/swiftpm" "$playback_root/swiftpm"

    results="$artifact_root/package-test-results"
    mkdir "$results"
    playback=BiliPlaybackTests
    awk -F. -v module="$playback" -v dir="$results" '
        { print > (dir ($1 == module ? "/playback.txt" : "/other.txt")) }
    ' "$artifact_root/list.txt"

    echo "[Gate] 并行运行 $playback 与其余包测试"
    (
        artifact_root="$playback_root"
        . Scripts/isolated-toolchain.sh
        swiftpm_test --quiet --skip-build --test-product "$playback" --xunit-output "$results/playback.xml"
    ) &
    playback_pid=$!
    # 两组都退出后才能收集失败现场和清理工作目录。
    test_status=0
    swiftpm_test --quiet --skip-build --skip "^${playback}($|[.])" --xunit-output "$results/other.xml" || test_status=$?
    wait "$playback_pid" || test_status=$?
    [ "$test_status" -eq 0 ] || return "$test_status"

    for group in playback other; do
        python3 -B Scripts/check-package-test-results.py "$results/$group.txt" "$results/$group.xml"
    done
}

# CI 的另一台 runner 已负责静态检查和按需运行的包测试。本地 app 仍依次执行所有阶段。
if [ "$mode" != "ci-app" ]; then
    run_static
    if [ "$mode" = "static" ]; then
        exit 0
    fi

    echo "[Gate] package"
    if [ "${GITHUB_ACTIONS:-}" = true ]; then
        run_ci_package_tests
    else
        package_test "" --quiet
    fi
    if [ "$mode" = "package" ]; then
        save_build swiftpm swiftpm-cache
        exit 0
    fi
fi

echo "[Gate] app build-for-testing"
if ! app_xcodebuild build-for-testing; then
    [ -n "$cache_hit" ] || exit 1
    reset_build
    app_xcodebuild build-for-testing
fi

set -- "$derived_data"/Build/Products/*.xctestrun
[ "$#" -eq 1 ] && [ -f "$1" ] || {
    echo "需要唯一的 App 测试运行配置" >&2
    exit 1
}

echo "[Gate] app tests"
# App 测试由 xcodebuild 判定：宿主中途退出时没跑完的测试记为失败，所以不像包测试那样另做逐项核对。
isolated xcode-home xcodebuild \
    -quiet \
    -xctestrun "$1" \
    -destination 'platform=macOS' \
    -derivedDataPath "$derived_data" \
    test-without-building \
    -only-testing:BiliKitMacTests

# CI 把发布工具链构建的 App 交给较旧系统做启动冒烟（Scripts/smoke-launch-app.sh）。
if [ -n "${BILIKIT_APP_OUTPUT:-}" ]; then
    tar -cf "$BILIKIT_APP_OUTPUT" -C "$derived_data/Build/Products/Debug" BiliKit.app
fi

save_build DerivedData SourcePackages
echo "[Gate] app passed"
