#!/bin/sh
set -eu

# CI 输入 PR 的 git diff --no-renames --name-only，跨目录移动时必须同时检查新旧路径。
# 空输入（包括非 PR）或未知路径均跑完整检查。DMG 工具验证独立叠加，不被混合改动覆盖。
awk '
    /^Scripts\/release\/dmg\/(package(-lock)?\.json|\.node-version)$/ { dmg = 1; next }
    /^Scripts\/release\/(release|test_release)\.py$/ { next }
    /^Updates\/cloudflare\// || /\.md$/ { next }
    /^BiliKitMac(Tests)?\/.*\.swift$/ { app = 1; next }
    { full = 1 }
    END {
        if (!NR) full = 1
        print "checks=" (full ? "package" : "static")
        print "app=" (full || app ? "true" : "false")
        print "dmg=" (dmg ? "true" : "false")
    }
'
