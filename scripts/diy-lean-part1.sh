#!/bin/bash
# Run inside the lean lede tree before feeds update.
# Tree is pinned at f1a2fa87 (ramips kernel 5.10, see build-lean.yml);
# feeds are not pinned (packages master, luci openwrt-25.12).
# OpenClash/TTYD/Argon come from lean's own luci feed; third-party
# packages cloned here are OpenList2 and the Maofan theme (pin line
# only -- diy-lean618-part1.sh does not clone Maofan).
set -ex
cd package

# sbwml README: clone into package/openlist
git clone --depth 1 https://github.com/sbwml/luci-app-openlist2.git openlist
test -f openlist/openlist2/Makefile
test -f openlist/luci-app-openlist2/Makefile
echo "=== openlist2 Makefile ==="
grep -nE 'GO_PKG|PKG_VERSION' openlist/openlist2/Makefile || true

# Maofan theme + dashboard (huladabang/luci-theme-maofan).
# Upstream README "集成到固件源码编译": copy the repo's packages/
# subdirs into package/maofan/ and select maofan-data, maofan-stun,
# luci-app-maofan, luci-theme-maofan (+ nlbwmon for traffic stats)
# in the config. Collector is defaulted OFF in files-lean
# uci-defaults (iwinfo/rpcd crash history on closed-driver wifi).
git clone --depth 1 https://github.com/huladabang/luci-theme-maofan.git maofan-src
mkdir -p maofan
cp -r maofan-src/packages/. maofan/
rm -rf maofan-src
test -f maofan/luci-theme-maofan/Makefile
test -f maofan/luci-app-maofan/Makefile
test -f maofan/maofan-data/Makefile
test -f maofan/maofan-stun/Makefile
echo "=== maofan packages ==="
grep -H '^PKG_VERSION' maofan/*/Makefile || true
