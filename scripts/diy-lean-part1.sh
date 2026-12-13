#!/bin/bash
# Run inside the lean lede tree before feeds update.
# Tree is pinned at f1a2fa87 (ramips kernel 5.10, see build-lean.yml);
# feeds are not pinned (packages master, luci openwrt-25.12).
# OpenClash/TTYD/Argon come from lean's own luci feed, so the only
# third-party package cloned here is OpenList2.
set -ex
cd package

# sbwml README: clone into package/openlist
git clone --depth 1 https://github.com/sbwml/luci-app-openlist2.git openlist
test -f openlist/openlist2/Makefile
test -f openlist/luci-app-openlist2/Makefile
echo "=== openlist2 Makefile ==="
grep -nE 'GO_PKG|PKG_VERSION' openlist/openlist2/Makefile || true
