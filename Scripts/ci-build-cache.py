"""CI 只复用相同工具链的构建产物。按内容恢复输入时间，测试及完整性检查仍由 Gate 执行。"""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys


def inputs():
    # 只从当前 checkout 枚举文件，缓存清单不能指定要修改的路径。
    paths = subprocess.check_output(["git", "ls-files", "-z", "--", "Packages/BiliKitCore", "BiliKitMac",
                                     "BiliKitMacTests", "BiliKitMac.xcodeproj", "Configuration"])
    for name in os.fsdecode(paths).split("\0"):
        path = Path(name)
        if name and not path.is_symlink() and path.is_file():
            yield path, hashlib.sha256(path.read_bytes()).hexdigest()


def restore(manifest):
    previous = json.loads(manifest.read_text())
    restored = changed = 0
    for path, digest in inputs():
        old = previous.pop(str(path), None)
        if old and old[0] == digest:
            os.utime(path, ns=(path.stat().st_atime_ns, old[1]))
            restored += 1
        else:
            changed += 1
    print(f"构建输入：恢复时间 {restored}，新增或变化 {changed}，删除 {len(previous)}")


if __name__ == "__main__":
    command, file = sys.argv[1:]
    manifest = Path(file)
    if command == "record":
        manifest.write_text(json.dumps({str(p): [digest, p.stat().st_mtime_ns] for p, digest in inputs()}))
    elif command == "restore":
        restore(manifest)
    else:
        sys.exit("需要 record 或 restore")
