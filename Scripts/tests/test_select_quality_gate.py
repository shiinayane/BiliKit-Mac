import subprocess
import unittest
from pathlib import Path


class GateSelectionTests(unittest.TestCase):
    """PR 只跳过与改动无关的编译，混合变更保留所有所需检查。"""

    def test_required_checks(self):
        script = Path(__file__).resolve().parents[1] / "select-quality-gate.sh"
        dmg = "Scripts/release/dmg/package-lock.json"
        app = "BiliKitMac/App.swift"
        core = "Packages/BiliKitCore/Sources/Model.swift"
        for paths, checks, build, tool in [
            ([], "package", True, False),
            (["README.md", "Scripts/release/release.py", "Updates/cloudflare/feed.py"], "static", False, False),
            ([dmg], "static", False, True),
            ([app, "BiliKitMacTests/AppTests.swift", "README.md"], "static", True, False),
            ([core, app, dmg], "package", True, True),
            ([".github/workflows/ci.yml"], "package", True, False),
            (["unknown", "README.md"], "package", True, False),
        ]:
            with self.subTest(paths=paths):
                output = subprocess.check_output(["sh", script], input="\n".join(paths), text=True)
                self.assertEqual(dict(line.split("=") for line in output.splitlines()), {
                    "checks": checks, "app": str(build).lower(), "dmg": str(tool).lower(),
                })
