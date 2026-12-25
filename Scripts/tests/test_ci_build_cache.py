import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


class BuildCacheTests(unittest.TestCase):
    """跨 checkout 只恢复内容相同的受版本控制输入，不能给变更或未跟踪文件套用旧时间。"""

    def test_restore_inputs(self):
        script = Path(__file__).resolve().parents[1] / "ci-build-cache.py"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            subprocess.run(["git", "init", "-q"], cwd=root, check=True)
            folder = root / "BiliKitMac"
            folder.mkdir()
            same, changed, other = [folder / name for name in ("相 同.swift", "Edit.swift", "Local.swift")]
            for path in (same, changed, other):
                path.write_text("old")
            subprocess.run(["git", "add", "--", same, changed], cwd=root, check=True)
            original = same.stat().st_mtime_ns
            command = [sys.executable, script]
            subprocess.run([*command, "record", "inputs.json"], cwd=root, check=True)
            changed.write_text("new")
            for path in (same, changed, other):
                os.utime(path, ns=(original, original + 2_000_000_000))
            fresh = changed.stat().st_mtime_ns
            subprocess.run([*command, "restore", "inputs.json"], cwd=root, check=True)
            self.assertEqual(same.stat().st_mtime_ns, original)
            self.assertEqual(changed.stat().st_mtime_ns, fresh)
            self.assertEqual(other.stat().st_mtime_ns, fresh)
