#!/usr/bin/env python3
"""Local Developer ID release. Secrets stay in Keychain; all subprocesses use argv."""
import argparse
import base64
import datetime
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
sys.dont_write_bytecode = True
import tempfile
import urllib.request
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
REPO = 'shiinayane/BiliKit-Mac'
TEAM = '2B3LZ256AG'
BUNDLE = 'com.shiinayane.BiliKit'
IDENTITY = 'Developer ID Application: YANKAI WANG (2B3LZ256AG)'
FEED = 'https://updates.shiinayane.com/appcast.xml'
SPEC = importlib.util.spec_from_file_location('feed', ROOT / 'Updates/cloudflare/feed.py')
feed = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(feed)
CONFIG = json.loads((ROOT / 'Updates/cloudflare/release.json').read_text())
RELEASE_DOCS = ROOT / 'docs/release'
GENERAL_DMG = f'BiliKit-{feed.GENERAL_VERSION}-{feed.GENERAL_BUILD}-arm64.dmg'
GENERAL_URL = f'https://github.com/{REPO}/releases/download/v{feed.GENERAL_VERSION}/{GENERAL_DMG}'
TAP_REPO = 'shiinayane/homebrew-tap'
TAP_CASK = 'Casks/bilikit.rb'
# cask 的 url 由 version 的两段拼出，必须与 prepare 生成的 DMG 文件名同形；不一致说明 tap 被手动改过，停下核对。
CASK_URL = ('url "https://github.com/' + REPO + '/releases/download/v#{version.csv.first}/'
            'BiliKit-#{version.csv.first}-#{version.csv.second}-arm64.dmg"')
CASK_VERSION = re.compile(r'^  version "([^",]+),(\d+)"$', re.M)
CASK_SHA256 = re.compile(r'^  sha256 "([0-9a-f]{64})"$', re.M)
# 部分 macOS 27.2 测试版缺失这两个实现，版本判断通过后仍会调用空地址，见 ARCHITECTURE「平台与命名」。
BLOCKED_WEAK_IMPORTS = {
    '_$s10Foundation4DateV2leoiySbAC_ACtFZ': 'Foundation.Date.<=',
    '_$s10Foundation4DateV2geoiySbAC_ACtFZ': 'Foundation.Date.>=',
}
WEAK_IMPORTS = ROOT / 'Scripts/release/weak-imports.txt'
WEAK_IMPORT = re.compile(r'^\s*\(undefined\) weak external (\S+) \(from ([^)]+)\)$')


def require(ok, message):
    if not ok:
        raise ValueError(message)


def run(*args, cwd=ROOT):
    return subprocess.check_output([str(a) for a in args], cwd=cwd, stderr=subprocess.STDOUT).decode().strip()


def logged(path, *args, cwd=ROOT):
    print('运行：', args[0], args[1] if len(args) > 1 else '', flush=True)
    with path.open('w') as out:
        subprocess.run([str(a) for a in args], cwd=cwd, stdout=out, stderr=subprocess.STDOUT, check=True)


def save(path, value):
    temporary = path.with_suffix(path.suffix + '.tmp')
    temporary.write_text(json.dumps(value, ensure_ascii=False, indent=2) + '\n')
    temporary.replace(path)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def download(url, path):
    require(url.startswith('https://'), '只允许 HTTPS')
    request = urllib.request.Request(url, headers={'User-Agent': 'BiliKit-Release-Automation/1.0'})
    with urllib.request.urlopen(request, timeout=60) as response:
        require(response.url.startswith('https://'), '拒绝 HTTP 重定向')
        path.write_bytes(response.read())


def source():
    require(not run('git', 'status', '--porcelain'), '需要干净 worktree')
    return run('git', 'rev-parse', 'HEAD')


def version():
    project = json.loads(run('plutil', '-convert', 'json', '-o', '-', ROOT / 'BiliKitMac.xcodeproj/project.pbxproj'))
    objects = project['objects']
    targets = [value for value in objects.values() if value.get('isa') == 'PBXNativeTarget' and value.get('name') == 'BiliKitMac']
    require(len(targets) == 1, '需要唯一 BiliKitMac App target')
    configurations = objects[targets[0]['buildConfigurationList']]['buildConfigurations']
    settings = [objects[key]['buildSettings'] for key in configurations]
    versions = [value['MARKETING_VERSION'] for value in settings]
    builds = [str(value['CURRENT_PROJECT_VERSION']) for value in settings]
    require(len(versions) == 2 and len(set(versions)) == 1, 'App 版本配置不一致')
    require(len(set(builds)) == 1 and re.fullmatch(r'[1-9][0-9]*', builds[0]), 'App build 配置不一致')
    require(re.fullmatch(r'\d+\.\d+\.\d+', versions[0]), '需要三段版本')
    return versions[0], int(builds[0])


def ci(commit):
    runs = json.loads(run('gh', 'api', f'repos/{REPO}/actions/workflows/ci.yml/runs?head_sha={commit}&event=push'))['workflow_runs']
    require(runs and runs[0]['head_branch'] == 'main' and runs[0]['conclusion'] == 'success', '冻结提交必须具有通过的 main push CI')
    jobs = json.loads(run('gh', 'api', runs[0]['jobs_url']))['jobs']
    require(all(any(j['name'] == f'Build and test ({osname})' and j['conclusion'] == 'success' for j in jobs)
                for osname in ('macos-15', 'macos-26', 'macos-27')), '缺少三个 macOS 环境的 CI 成功证据')
    return runs[0]['html_url']


def release_notes(version):
    """Sparkle 更新提示与 GitHub Release 共用的唯一更新日志：每行一条面向用户的 `- ` 条目。"""
    path = RELEASE_DOCS / f'{version}-notes.md'
    require(path.is_file(), f'缺少更新日志 docs/release/{version}-notes.md')
    lines = path.read_text().strip().splitlines()
    require(lines and all(line.startswith('- ') and line[2:].strip() for line in lines),
            '更新日志只能包含面向用户的“- ”条目，不写标题或过程说明')
    return '\n'.join(lines) + '\n'


def release_page(state, notes):
    """GitHub Release 正文：固定模板中的安装与系统要求，加上同一份更新日志。"""
    template = (RELEASE_DOCS / 'release-page.md').read_text()
    require(template.count('{notes}') == 1, 'Release 页模板需要唯一的 {notes}')
    return (template.replace('{version}', state['version']).replace('{build}', str(state['build']))
            .replace('{notes}', notes.strip()))


def validate_release_item(item, notes):
    """候选 feed 必须内嵌本版本的 Markdown 更新日志，并对 arm64 安装包标注 Apple silicon 要求。"""
    description = item.find('description')
    require(description is not None and description.get(f'{{{feed.SPARKLE}}}format') == 'markdown'
            and ' '.join((description.text or '').split()) == ' '.join(notes.split()),
            'feed 未内嵌本版本的 Markdown 更新日志')
    require(item.findtext('s:hardwareRequirements', namespaces=feed.NS) == 'arm64',
            'arm64 安装包必须标注 Apple silicon 硬件要求，避免向 Intel 用户推送')


def releases():
    return json.loads(run('gh', 'api', '--paginate', '--slurp', f'repos/{REPO}/releases?per_page=100'))


def bump_cask(text, version, build, sha256):
    """返回指向本次 DMG 的 cask 文本；已指向本次 DMG 时原样返回，重跑 publish 因此不产生新提交。"""
    versions = CASK_VERSION.findall(text)
    checksums = CASK_SHA256.findall(text)
    require(len(versions) == 1 and len(checksums) == 1 and text.count(CASK_URL) == 1, 'tap cask 结构异常；停止更新')
    current = int(versions[0][1])
    # 与 feed 同一规则：tap 只前进，同 build 只能是同一个 DMG。
    require(current <= build, 'tap 已有更高 build；禁止回退 cask')
    if current == build:
        require(versions[0][0] == version and checksums[0] == sha256, 'tap 同 build cask 内容冲突')
        return text
    text = CASK_VERSION.sub(f'  version "{version},{build}"', text)
    return CASK_SHA256.sub(f'  sha256 "{sha256}"', text)


def read_tap():
    remote = json.loads(run('gh', 'api', f'repos/{TAP_REPO}/contents/{TAP_CASK}?ref=main'))
    return base64.b64decode(remote['content']).decode(), remote['sha']


def update_tap(state):
    """在 feed 复验之后调用：cask 只指向已公开且匿名下载复验过的 DMG。返回 tap 上该文件最新提交。"""
    dmg = f"BiliKit-{state['version']}-{state['build']}-arm64.dmg"
    current, blob = read_tap()
    updated = bump_cask(current, state['version'], state['build'], state['assets'][dmg]['sha256'])
    if updated != current:
        # 带上读到的 blob sha：期间 tap 被改过时 GitHub 拒绝写入，不覆盖他人的提交。
        run('gh', 'api', '-X', 'PUT', f'repos/{TAP_REPO}/contents/{TAP_CASK}',
            '-f', f"message=chore(bilikit): 更新到 {state['version']} ({state['build']})",
            '-f', 'content=' + base64.b64encode(updated.encode()).decode(),
            '-f', 'sha=' + blob, '-f', 'branch=main')
    require(read_tap()[0] == updated, 'tap cask 与本次发布不一致；核对后重跑 publish')
    return run('gh', 'api', f'repos/{TAP_REPO}/commits?sha=main&path={TAP_CASK}&per_page=1', '--jq', '.[0].sha')


def preflight():
    commit = source()
    v, build = version()
    tag = 'v' + v
    release_notes(v)
    require(run('git', 'remote', 'get-url', 'origin') in
            (f'git@github.com:{REPO}.git', f'https://github.com/{REPO}.git'), '错误仓库')
    require(run('git', 'ls-remote', 'origin', 'refs/heads/main').split()[0] == commit, '先合并到 main 并冻结最新提交')
    ci_url = ci(commit)
    for page in releases():
        for release in page:
            require(release['tag_name'] != tag, 'tag 已有 Release；先人工核对历史草稿，不自动删除/覆盖')
    require(not run('git', 'ls-remote', 'origin', 'refs/tags/' + tag), 'tag 已存在；禁止移动')
    require(IDENTITY in run('security', 'find-identity', '-v', '-p', 'codesigning'), '缺少 Developer ID identity')
    run('xcrun', 'notarytool', 'history', '--keychain-profile', 'BiliKit-Notary', '--output-format', 'json')
    node_version = (ROOT / 'Scripts/release/dmg/.node-version').read_text().strip()
    require(run('node', '--version') == f'v{node_version}', f'使用 Node {node_version}，确保 native DMG dependency ABI 一致')
    with tempfile.TemporaryDirectory(prefix='bilikit-feed-') as directory:
        old = Path(directory) / 'appcast.xml'
        download(FEED, old)
        feed.validate_feed(old.read_bytes(), CONFIG)
        items = ET.fromstring(old.read_bytes()).findall('channel/item')
        require(build > max([int(i.findtext('s:version', namespaces=feed.NS)) for i in items] or [0]), 'build 必须高于线上全部版本')
        if v == feed.TARGET_VERSION:
            require(len(items) == 1 and items[0].find('enclosure').get('url') == GENERAL_URL,
                    '定向更新需要线上已有 1.10.4 通用安装包')
    if v != feed.TARGET_VERSION:
        # 公开后才写 tap；权限、cask 结构与回退在冻结前确认，避免 Release 与 feed 已上线而 tap 落后。
        # 此时还没有 DMG，占位 SHA 只参与检查，结果丢弃。
        require(json.loads(run('gh', 'api', f'repos/{TAP_REPO}'))['permissions']['push'], '当前 gh 账号不能写 tap 仓库')
        bump_cask(read_tap()[0], v, build, '0' * 64)
    return {'commit': commit, 'version': v, 'build': build, 'tag': tag, 'ci': ci_url,
            'created': datetime.datetime.now(datetime.timezone.utc).isoformat()}


def files(app):
    return {str(p.relative_to(app)): {'link': os.readlink(p)} if p.is_symlink() else {'sha256': digest(p)}
            for p in sorted(app.rglob('*')) if p.is_symlink() or p.is_file()}


def verify_architectures(architectures, *, is_app):
    actual = set(architectures)
    # Keep official Sparkle binaries intact; the App executable defines hardware support.
    require(actual == {'arm64'} if is_app else actual in ({'arm64'}, {'arm64', 'x86_64'}),
            'App 必须仅含 arm64；嵌套组件必须支持 arm64 且不得包含未知架构')


def weak_imports(nm_output):
    """只取由外部库提供的弱引用及其来源，忽略程序自己定义的 weak 符号。"""
    return {m[1]: m[2] for line in nm_output.splitlines() if (m := WEAK_IMPORT.match(line))}


def app_weak_imports(app):
    # Xcode 的 Debug 主程序可能只是启动壳，真正的调用在同目录的调试动态库中。
    executable = app / 'Contents/MacOS/BiliKit'
    imports = weak_imports(run('nm', '-m', '-u', '-arch', 'arm64', executable))
    debug = executable.with_suffix('.debug.dylib')
    if debug.exists():
        imports.update(weak_imports(run('nm', '-m', '-u', '-arch', 'arm64', debug)))
    return imports


def reject_dangerous_imports(imports):
    blocked = [label for name, label in BLOCKED_WEAK_IMPORTS.items() if name in imports]
    require(not blocked, '主程序引用已知危险弱符号，请改写调用：' + ', '.join(blocked))


def verify_weak_imports(imports, baseline):
    reject_dangerous_imports(imports)
    unknown = sorted(imports.keys() - baseline)
    if not unknown:
        return
    # 可读名只用于提示，工具不可用时仍输出原始符号。
    try:
        labels = run('xcrun', 'swift-demangle', '--compact', *unknown).splitlines()
    except (OSError, subprocess.CalledProcessError):
        labels = unknown
    prefix = '::warning::' if os.environ.get('GITHUB_ACTIONS') == 'true' else '警告：'
    for name, label in zip(unknown, labels if len(labels) == len(unknown) else unknown):
        print(f'{prefix}新增弱链接符号 {imports[name]}: {label}', file=sys.stderr)


def check_weak_imports(app, *, debug=False):
    text = WEAK_IMPORTS.read_text()
    if debug:
        text += '\n' + WEAK_IMPORTS.with_name('weak-imports-debug.txt').read_text()
    baseline = {line.partition('#')[0].strip() for line in text.splitlines()}
    verify_weak_imports(app_weak_imports(app), baseline)


def verify_production_identity(info):
    # 工程默认产出开发渠道身份，只有 archive 传 BILIKIT_CHANNEL=Production 才是正式身份（见 Configuration/BiliKit-Channel.xcconfig）。
    require((info.get('CFBundleIdentifier'), info.get('CFBundleDisplayName'), info.get('CFBundleIconName')) ==
            (BUNDLE, 'BiliKit', 'AppIcon'), 'App 不是正式渠道身份（Bundle ID/显示名/图标）')
    require(info.get('SUFeedURL') == FEED, '更新 URL 错误')


def verify_app(app, state, notarized=True):
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    verify_production_identity(info)
    require((info['CFBundleShortVersionString'], int(info['CFBundleVersion']), info['LSMinimumSystemVersion']) ==
            (state['version'], state['build'], '15.0'), 'App 版本/最低系统错误')
    require(info.get('SUPublicEDKey') == CONFIG['publicEDKey'], '更新公钥错误')
    # 与 AppUpdater.hasValidConfiguration 核对同一组 Sparkle 键（SECURITY-MODEL §7），缺键或放宽的发布件不放行。
    require(all(info.get(k) is True for k in ('BiliKitUpdaterEnabled', 'SURequireSignedFeed', 'SUVerifyUpdateBeforeExtraction',
                                               'SUEnableInstallerLauncherService'))
            and all(info.get(k) is False for k in ('SUEnableDownloaderService', 'SUEnableSystemProfiling'))
            and info.get('SUSignedFeedFailureExpirationInterval') == 0, '更新验签或 Sparkle 安全配置错误')
    run('codesign', '--verify', '--deep', '--strict', app)
    # 导出件和挂载的 DMG 仍独立拦截危险符号，新增符号的提示只在 Archive 输出一次。
    reject_dangerous_imports(app_weak_imports(app))
    binaries = []
    for path in sorted(app.rglob('*')):
        if path.is_symlink() or not path.is_file() or 'Mach-O' not in run('file', '-b', path):
            continue
        verify_architectures(run('lipo', '-archs', path).split(), is_app=path == app / 'Contents/MacOS/BiliKit')
        signature = run('codesign', '-dvv', path)
        require('TeamIdentifier=' + TEAM in signature and 'Authority=' + IDENTITY in signature
                and 'runtime' in signature and 'Timestamp=' in signature, '嵌套签名/runtime/timestamp 错误')
        ent = subprocess.check_output(['codesign', '-d', '--entitlements', ':-', str(path)], stderr=subprocess.DEVNULL)
        values = plistlib.loads(ent) if ent.strip() else {}
        allowed = {'com.apple.application-identifier', 'com.apple.developer.team-identifier', 'com.apple.security.app-sandbox',
                   'com.apple.security.files.user-selected.read-write',
                   'com.apple.security.network.client', 'com.apple.security.network.server', 'keychain-access-groups',
                   'com.apple.security.temporary-exception.mach-lookup.global-name'}
        # Sparkle XPC helpers use only their official sandbox/inherit entitlements.
        if path != app / 'Contents/MacOS/BiliKit':
            allowed = {'com.apple.application-identifier'} if path.name == 'Autoupdate' else set()
            if path.name == 'Autoupdate':
                require(values.get('com.apple.application-identifier') == 'org.sparkle-project.Sparkle.Autoupdate', 'Autoupdate identity 错误')
        require(set(values) <= allowed, '未裁决 entitlement')
        binaries.append({'path': str(path.relative_to(app)), 'entitlements': values})
    require(len(binaries) == 6, '固定 Sparkle 版本应有六个 Mach-O；新嵌套代码需复核')
    ent = next(b['entitlements'] for b in binaries if b['path'] == 'Contents/MacOS/BiliKit')
    require(ent.get('keychain-access-groups') == [TEAM + '.' + BUNDLE] and ent.get('com.apple.security.app-sandbox') is True,
            'App Keychain/Sandbox 错误')
    require(ent.get('com.apple.application-identifier') == TEAM + '.' + BUNDLE and ent.get('com.apple.developer.team-identifier') == TEAM, 'App 签名身份错误')
    require(ent.get('com.apple.security.temporary-exception.mach-lookup.global-name') == [BUNDLE + '-spks', BUNDLE + '-spki'], 'Installer XPC 权限错误')
    require(ent.get('com.apple.security.files.user-selected.read-write') is True, '评论图片保存的用户选择文件权限错误')
    profile = app / 'Contents/embedded.provisionprofile'
    if profile.exists():
        data = plistlib.loads(subprocess.check_output(['security', 'cms', '-D', '-i', str(profile)], stderr=subprocess.DEVNULL))
        require(data['TeamIdentifier'] == [TEAM] and data['ExpirationDate'] > datetime.datetime.now(), 'profile Team/有效期错误')
        require(data['Entitlements']['com.apple.application-identifier'] in (TEAM + '.*', TEAM + '.' + BUNDLE), 'profile 不允许当前 App')
    if notarized:
        run('xcrun', 'stapler', 'validate', app)
        run('spctl', '--assess', '--type', 'execute', app)
    return binaries


def notarize(path, name, out):
    status = out / (name + '-notary-submit.json')
    if not status.exists():
        # Save submission ID before waiting, so an interrupted wait can resume safely.
        result = json.loads(run('xcrun', 'notarytool', 'submit', path, '--keychain-profile', 'BiliKit-Notary', '--output-format', 'json'))
        save(status, result)
    identifier = json.loads(status.read_text())['id']
    result = json.loads(run('xcrun', 'notarytool', 'wait', identifier, '--keychain-profile', 'BiliKit-Notary', '--output-format', 'json'))
    require(result['status'] == 'Accepted', '公证未 Accepted；查看 submission ID，禁止继续')
    log = out / (name + '-notary-log.json')
    run('xcrun', 'notarytool', 'log', identifier, '--keychain-profile', 'BiliKit-Notary', log)
    require(not json.loads(log.read_text()).get('issues'), '公证有 warning/error，需裁决')
    run('xcrun', 'stapler', 'staple', path)
    run('xcrun', 'stapler', 'validate', path)


def verify_dmg(dmg, app, state, out):
    run('codesign', '--verify', '--strict', dmg)
    signature = run('codesign', '-dvv', dmg)
    require('Authority=' + IDENTITY in signature and 'Timestamp=' in signature, 'DMG 签名身份错误')
    run('xcrun', 'stapler', 'validate', dmg)
    run('spctl', '--assess', '--type', 'open', '--context', 'context:primary-signature', dmg)
    run('hdiutil', 'verify', dmg)
    mount = out / 'mount'
    mount.mkdir(exist_ok=True)
    # 挂载用 diskutil 而不用已弃用的 hdiutil attach：macOS 27.2 上后者对外置卷上的 mountpoint 报 EPERM，
    # 候选目录常在外置卷。eject 卸载卷并分离整个映像设备，不留残余 disk 节点。
    run('diskutil', 'image', 'attach', '--readOnly', '--nobrowse', '--mountPoint', mount, dmg)
    try:
        require({p.name for p in mount.iterdir()} <= {'BiliKit.app', 'Applications', '.DS_Store', '.VolumeIcon.icns', '.background', '.fseventsd'}, 'DMG 包含意外内容')
        require((mount / 'Applications').is_symlink() and os.readlink(mount / 'Applications') == '/Applications', 'Applications 链接错误')
        require(files(mount / 'BiliKit.app') == files(app), 'DMG 内 App 字节/链接不一致')
        verify_app(mount / 'BiliKit.app', state)
    finally:
        run('diskutil', 'eject', mount)


def target_appcast(current, previous):
    """只拼接已验签的通用更新项，系统范围写入后由调用方重新签署整个 feed。"""
    channel = current.find('channel')
    require(len(channel.findall('item')) == 1 and len(previous.findall('channel/item')) == 1,
            '定向发布需要一个新版本和一个线上通用版本')
    item = channel.find('item')
    require(item.findtext('s:shortVersionString', namespaces=feed.NS) == feed.TARGET_VERSION,
            '定向更新版本不匹配')
    item.find('s:minimumSystemVersion', feed.NS).text = feed.TARGET_OS
    ET.SubElement(item, f'{{{feed.SPARKLE}}}maximumSystemVersion').text = feed.TARGET_OS
    channel.append(previous.find('channel/item'))
    feed.validate_targets(channel.findall('item'))


def fetch_general_archive(directory):
    """仅下载已发布的通用包供双包验签，禁止从候选 XML 取任意下载地址。见 SECURITY-MODEL §7。"""
    download(GENERAL_URL, directory / GENERAL_DMG)


def install_dmg_tool(scratch, out):
    tool = scratch / 'dmg-tool'
    tool.mkdir(exist_ok=True)
    for name in ('package.json', 'package-lock.json'):
        shutil.copyfile(ROOT / 'Scripts/release/dmg' / name, tool / name)
    logged(out / 'npm.log', 'npm', 'ci', '--no-audit', '--no-fund', cwd=tool)
    # create-dmg 8.1.0 的两个入口都默认导入 plist，安全版本只提供具名导出。仅适配临时安装副本。
    package = tool / 'node_modules/create-dmg'
    for name in ('cli.js', 'sla.js'):
        path = package / name
        source = path.read_text()
        original = "import plist from 'plist';"
        require(source.count(original) == 1, f'请复核 create-dmg/{name} 的 plist 导入')
        path.write_text(source.replace(original, "import * as plist from 'plist';"))
    return package / 'cli.js'


def prepare(out):
    manifest = out / 'release.json'
    if manifest.exists():
        state = json.loads(manifest.read_text())
        require(source() == state['commit'], '恢复必须使用原冻结提交')
    else:
        state = preflight()
        out.mkdir(parents=True, exist_ok=False)
        save(manifest, state)
    scratch = out / 'work'
    scratch.mkdir(exist_ok=True)
    (scratch / 'tmp').mkdir(exist_ok=True)
    os.environ['TMPDIR'] = str(scratch / 'tmp')
    os.environ['npm_config_cache'] = str(scratch / 'npm-cache')
    archive, app = out / 'BiliKit.xcarchive', out / 'export/BiliKit.app'
    def step(name, action):
        if name not in state:
            action()
            require(source() == state['commit'], '构建期间源码发生变化')
            state[name] = True
            save(manifest, state)
    def gate():
        logged(out / 'gate.log', 'sh', 'Scripts/run-quality-gates.sh', 'app')
    step('gate', gate)
    if 'toolchain' not in state:
        state['toolchain'] = {'xcode': run('xcodebuild', '-version'), 'swift': run('xcrun', 'swift', '--version'), 'macos': run('sw_vers'), 'node': run('node', '--version')}
        save(manifest, state)
    def build_archive():
        require(not archive.exists(), '不复用不完整 Archive；检查日志并创建新候选目录')
        logged(out / 'archive.log', 'xcodebuild', '-quiet', '-project', 'BiliKitMac.xcodeproj', '-scheme', 'BiliKitMac',
               '-configuration', 'Release', '-destination', 'generic/platform=macOS', '-derivedDataPath', scratch / 'DerivedData',
               '-clonedSourcePackagesDirPath', scratch / 'SourcePackages', '-archivePath', archive,
               '-disableAutomaticPackageResolution', '-onlyUsePackageVersionsFromResolvedFile', 'BILIKIT_CHANNEL=Production', 'archive')
        # export 会按 Bundle ID 联网补建 Developer ID profile，身份不对要在 export 之前停下。
        verify_production_identity(plistlib.loads((archive / 'Products/Applications/BiliKit.app/Contents/Info.plist').read_bytes()))
    step('archive', build_archive)
    check_weak_imports(archive / 'Products/Applications/BiliKit.app')
    step('export', lambda: logged(out / 'export.log', 'xcodebuild', '-exportArchive', '-archivePath', archive,
                                '-exportOptionsPlist', ROOT / 'Scripts/release/ExportOptions.plist', '-exportPath', out / 'export',
                                '-allowProvisioningUpdates'))
    verify_app(app, state, notarized=False)
    def app_notary():
        zipped = out / 'app-notary.zip'
        if not zipped.exists():
            run('ditto', '-c', '-k', '--keepParent', app, zipped)
        # ZIP receives no ticket; staple the original exported App after acceptance.
        status = out / 'app-notary-submit.json'
        if not status.exists():
            save(status, json.loads(run('xcrun', 'notarytool', 'submit', zipped, '--keychain-profile', 'BiliKit-Notary', '--output-format', 'json')))
        identifier = json.loads(status.read_text())['id']
        result = json.loads(run('xcrun', 'notarytool', 'wait', identifier, '--keychain-profile', 'BiliKit-Notary', '--output-format', 'json'))
        require(result['status'] == 'Accepted', 'App 公证失败')
        log = out / 'app-notary-log.json'
        run('xcrun', 'notarytool', 'log', identifier, '--keychain-profile', 'BiliKit-Notary', log)
        require(not json.loads(log.read_text()).get('issues'), 'App 公证 warning/error')
        run('xcrun', 'stapler', 'staple', app)
    step('app_notary', app_notary)
    save(out / 'app-verification.json', verify_app(app, state))
    save(out / 'app-files.json', files(app))
    staging = out / 'assets'
    staging.mkdir(exist_ok=True)
    dmg = staging / f"BiliKit-{state['version']}-{state['build']}-arm64.dmg"
    def make_dmg():
        require(not dmg.exists(), '拒绝覆盖 DMG')
        cli = install_dmg_tool(scratch, out)
        logged(out / 'dmg.log', 'node', cli, app, staging, '--no-code-sign', '--no-version-in-filename')
        (staging / 'BiliKit.dmg').rename(dmg)
        run('codesign', '--force', '--sign', IDENTITY, '--timestamp', '--identifier', BUNDLE + '.dmg', dmg)
    step('dmg', make_dmg)
    step('dmg_notary', lambda: notarize(dmg, 'dmg', out))
    verify_dmg(dmg, app, state, out)
    def appcast():
        # 重试时隔离旧 XML 和通用包，避免 generate_appcast 把通用包指向专版的 tag。
        binary = scratch / 'SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast'
        with tempfile.TemporaryDirectory(dir=scratch) as directory:
            work = Path(directory)
            shutil.copyfile(dmg, work / dmg.name)
            (work / (dmg.stem + '.md')).write_text(release_notes(state['version']))
            logged(out / 'appcast.log', binary, '--maximum-deltas', '0', '--download-url-prefix',
                   f"https://github.com/{REPO}/releases/download/{state['tag']}/", '--embed-release-notes', work)
            xml = work / 'appcast.xml'
            if state['version'] == feed.TARGET_VERSION:
                old = work / 'previous.xml'
                download(FEED, old)
                feed.validate_feed(old.read_bytes(), CONFIG)
                current = ET.parse(xml)
                target_appcast(current.getroot(), ET.parse(old).getroot())
                ET.register_namespace('sparkle', feed.SPARKLE)
                current.write(xml, encoding='utf-8', xml_declaration=True)
                logged(out / 'sign-appcast.log', binary.with_name('sign_update'), xml)
                fetch_general_archive(staging)
            feed.validate_feed(xml.read_bytes(), CONFIG, staging)
            xml.replace(staging / 'appcast.xml')
    step('appcast', appcast)
    state['assets'] = {p.name: {'sha256': digest(p), 'bytes': p.stat().st_size} for p in (dmg, staging / 'appcast.xml')}
    (staging / 'SHA256SUMS').write_text(''.join(f"{v['sha256']}  {k}\n" for k, v in state['assets'].items()))
    validate_candidate_assets(out, state)
    state['prepared'] = True
    save(manifest, state)
    print('候选已准备：', out, flush=True)


def validate_candidate_assets(out, state):
    staging = out / 'assets'
    data = (staging / 'appcast.xml').read_bytes()
    feed.validate_feed(data, CONFIG, staging)
    items = ET.fromstring(data).findall('channel/item')
    targeted = state['version'] == feed.TARGET_VERSION
    require(len(items) == (2 if targeted else 1), '候选更新项数量不符合发布范围')
    if targeted:
        require(items[1].find('enclosure').get('url') == GENERAL_URL, '通用更新必须指向原版安装包')
        validate_release_item(items[1], release_notes(feed.GENERAL_VERSION))
    item = items[0]
    require(item.findtext('s:version', namespaces=feed.NS) == str(state['build']) and
            item.findtext('s:shortVersionString', namespaces=feed.NS) == state['version'], 'feed 与冻结版本不一致')
    filename = f"BiliKit-{state['version']}-{state['build']}-arm64.dmg"
    require(item.find('enclosure').get('url') == f"https://github.com/{REPO}/releases/download/{state['tag']}/{filename}",
            '候选 feed 与 tag/DMG URL 不一致')
    validate_release_item(item, release_notes(state['version']))
    checksum = ''.join(f"{v['sha256']}  {k}\n" for k, v in state['assets'].items())
    require((staging / 'SHA256SUMS').read_text() == checksum, 'SHA256SUMS 与冻结资产不一致')


def load_prepared(out):
    state = json.loads((out / 'release.json').read_text())
    require(state.get('prepared') and source() == state['commit'], '需要同一干净冻结提交的完整候选')
    ci(state['commit'])
    for name, value in state['assets'].items():
        require(digest(out / 'assets' / name) == value['sha256'], '冻结资产已改变')
    validate_candidate_assets(out, state)
    return state


def draft(out):
    state = load_prepared(out)
    notes = out / 'release-page.md'
    notes.write_text(release_page(state, release_notes(state['version'])))
    # No clobber or implicit reuse of a pre-existing release/tag.
    for page in releases():
        require(all(r['tag_name'] != state['tag'] for r in page), 'Release 已存在；核对后使用 publish，禁止覆盖')
    require(not run('git', 'ls-remote', 'origin', 'refs/tags/' + state['tag']), 'tag 已存在')
    assets = [out / 'assets' / n for n in state['assets'] if n.endswith('.dmg')]
    run('gh', 'release', 'create', state['tag'], *assets, '--repo', REPO, '--target', state['commit'],
        '--draft', '--title', f"BiliKit {state['version']}", '--notes-file', notes)
    print('已上传草稿；尚未公开或部署 feed。')


def validate_acceptance(evidence, state):
    require(evidence.get('commit') == state['commit'] and evidence.get('dmg_sha256') == next(v['sha256'] for k, v in state['assets'].items() if k.endswith('.dmg')),
            '验收必须绑定当前候选')
    require(evidence.get('decision') == 'go' and evidence.get('reviewer') and evidence.get('evidence'), '缺少发布裁决与证据')
    # Test observations remain factual records; the maintainer owns the release decision.


def validate_live_build(out, state):
    live = out / 'prepublish-appcast.xml'
    download(FEED, live)
    feed.validate_feed(live.read_bytes(), CONFIG)
    items = ET.fromstring(live.read_bytes()).findall('channel/item')
    latest = max([int(i.findtext('s:version', namespaces=feed.NS)) for i in items] or [0])
    require(latest <= state['build'], '线上已有更高 build；禁止回退 feed')
    if latest == state['build']:
        require(digest(live) == state['assets']['appcast.xml']['sha256'], '同 build feed 内容冲突')


def publish(out, acceptance):
    state = load_prepared(out)
    evidence = json.loads(acceptance.read_text())
    validate_acceptance(evidence, state)
    validate_live_build(out, state)
    release = json.loads(run('gh', 'release', 'view', state['tag'], '--repo', REPO, '--json', 'isDraft,targetCommitish,assets'))
    require(release['targetCommitish'] == state['commit'], 'Release 目标提交错误')
    expected = {name: value for name, value in state['assets'].items() if name.endswith('.dmg')}
    require({a['name'] for a in release['assets']} == set(expected), '远端资产集合错误')
    for asset in release['assets']:
        value = expected[asset['name']]
        require(asset['digest'] == 'sha256:' + value['sha256'] and asset['size'] == value['bytes'], '远端草稿资产 hash/长度错误')
    existing_tag = run('git', 'ls-remote', 'origin', 'refs/tags/' + state['tag'])
    require(not existing_tag or existing_tag.split()[0] == state['commit'], 'tag 已被占用；拒绝公开错误源码')
    if release['isDraft']:
        run('gh', 'release', 'edit', state['tag'], '--repo', REPO, '--draft=false', '--prerelease=false',
            '--latest=false' if state['version'] == feed.TARGET_VERSION else '--latest')
    # Retry after interruption is read/verify only for existing public assets.
    remote_sha = run('git', 'ls-remote', 'origin', 'refs/tags/' + state['tag']).split()[0]
    require(remote_sha == state['commit'], '公开 tag 与源码不一致；停止 feed 部署')
    downloads = out / 'downloads'
    downloads.mkdir(exist_ok=True)
    for name, value in expected.items():
        download(f"https://github.com/{REPO}/releases/download/{state['tag']}/{name}", downloads / name)
        require(digest(downloads / name) == value['sha256'], '匿名下载 hash 错误；停止 feed 部署')
    dmg = downloads / next(iter(expected))
    if state['version'] == feed.TARGET_VERSION:
        fetch_general_archive(downloads)
        feed.validate_feed((out / 'assets/appcast.xml').read_bytes(), CONFIG, downloads)
    verify_dmg(dmg, out / 'export/BiliKit.app', state, out)
    # Never deploy from an arbitrary dirty deployment checkout.
    deployment = out / 'deployment'
    if not deployment.exists():
        shutil.copytree(ROOT / 'Updates/cloudflare', deployment, ignore=shutil.ignore_patterns('node_modules', '.wrangler', 'appcast.xml'))
    shutil.copyfile(out / 'assets/appcast.xml', deployment / 'public/appcast.xml')
    logged(out / 'cloudflare-npm.log', 'npm', 'ci', '--no-audit', '--no-fund', cwd=deployment)
    logged(out / 'cloudflare-dry-run.log', 'npm', 'run', 'dry-run', cwd=deployment)
    validate_live_build(out, state)
    logged(out / 'cloudflare-deploy.log', 'npm', 'run', 'deploy', cwd=deployment)
    download(FEED, downloads / 'live-appcast.xml')
    require(digest(downloads / 'live-appcast.xml') == digest(out / 'assets/appcast.xml'), '线上 feed 尚未与本次部署一致；检查缓存后复验')
    feed.validate_feed((downloads / 'live-appcast.xml').read_bytes(), CONFIG, downloads)
    tap = None if state['version'] == feed.TARGET_VERSION else update_tap(state)
    save(out / 'published.json', {'tag': state['tag'], 'commit': state['commit'], 'assets': expected,
                                  'feed_sha256': digest(downloads / 'live-appcast.xml'), 'tap_commit': tap})
    print(f"发布完成：https://github.com/{REPO}/releases/tag/{state['tag']}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=['preflight', 'prepare', 'draft', 'publish'])
    parser.add_argument('--output', type=Path)
    parser.add_argument('--acceptance', type=Path)
    args = parser.parse_args()
    os.environ.setdefault('DEVELOPER_DIR', '/Applications/Xcode.app/Contents/Developer')
    if args.command == 'preflight':
        print(json.dumps(preflight(), indent=2))
        return
    require(args.output is not None, '需要独立 --output 目录')
    out = args.output.resolve()
    require(out != ROOT and ROOT not in out.parents or ROOT / 'docs/_local' in out.parents, '产物只能位于仓库外或 docs/_local')
    if args.command == 'prepare':
        prepare(out)
    elif args.command == 'draft':
        draft(out)
    else:
        require(args.acceptance is not None, '需要 --acceptance')
        publish(out, args.acceptance.resolve())


if __name__ == '__main__':
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError, KeyError) as error:
        # Do not dump command output; Apple/account diagnostics remain local.
        sys.exit(f'发布停止：{error}；检查本地阶段日志，修复后从同一候选目录恢复。')
