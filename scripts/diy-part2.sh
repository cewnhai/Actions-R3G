#!/bin/bash
# Run inside the ImmortalWrt tree after feeds install, before make defconfig.
set -ex

# Default LAN 192.168.2.1
sed -i 's/192.168.1.1/192.168.2.1/g' package/base-files/files/bin/config_generate
grep -q '192.168.2.1' package/base-files/files/bin/config_generate

# Root with empty password on first boot
sed -i 's/^root:[^:]*:/root::/' package/base-files/files/etc/shadow || true

# OpenList2 needs golang >= 1.25; ImmortalWrt 24.10 feed golang is older.
# sbwml README fix for older branches: replace the golang feed package.
# (feeds install already symlinked package/feeds/packages/golang to this path)
rm -rf feeds/packages/lang/golang
git clone --depth 1 https://github.com/sbwml/packages_lang_golang -b 26.x feeds/packages/lang/golang
# sbwml repo root has no Makefile: the package Makefile is in golang/ subdir
# (it includes ../golang-*.mk), so the real path has golang twice.
test -f feeds/packages/lang/golang/golang/Makefile
echo "=== golang feed version ==="
grep -E 'GO_VERSION_MAJOR_MINOR|GO_VERSION_PATCH|PKG_VERSION' \
  feeds/packages/lang/golang/golang/Makefile | head -5 || true

# Built-in OpenClash Meta core (mipsle-softfloat for MT7621/mipsel_24kc),
# so it works without a first download and does not eat overlay space.
# URL pattern verified against the arm64/amd64 files in the same core branch:
#   raw.githubusercontent.com/vernesong/OpenClash/core/master/meta/clash-linux-<arch>.tar.gz
mkdir -p files/etc/openclash/core
tmp="$(mktemp -d)"
curl -fsSL --retry 3 -o "$tmp/core.tar.gz" \
  https://raw.githubusercontent.com/vernesong/OpenClash/core/master/meta/clash-linux-mipsle-softfloat.tar.gz
tar -xzf "$tmp/core.tar.gz" -C "$tmp"
core_bin="$(find "$tmp" -maxdepth 2 -type f -name 'clash*' | head -n 1)"
test -n "$core_bin"
cp "$core_bin" files/etc/openclash/core/clash_meta
chmod +x files/etc/openclash/core/clash_meta
# Fail the build if the downloaded core is not a MIPS binary
file files/etc/openclash/core/clash_meta | tee /dev/stderr | grep -qi 'MIPS'
rm -rf "$tmp"
