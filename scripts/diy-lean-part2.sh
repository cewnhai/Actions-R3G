#!/bin/bash
# Run inside the lean lede tree after feeds install, before make defconfig.
set -ex

# Default LAN 192.168.2.1
sed -i 's/192.168.1.1/192.168.2.1/g' package/base-files/files/bin/config_generate
grep -q '192.168.2.1' package/base-files/files/bin/config_generate

# Root with empty password on first boot.
# NOTE: lean's default-settings uci-defaults sets a root password at
# first boot; files-lean uci-defaults (99-zzz-...) runs after it and
# clears it again. This shadow edit is just belt-and-suspenders.
sed -i 's/^root:[^:]*:/root::/' package/base-files/files/etc/shadow || true

# Closed-source wifi: strip the open mt76 drivers from this device's
# DEVICE_PACKAGES. Open kmod-mt7603/kmod-mt76x2 and closed
# kmod-mt7603e/kmod-mt76x2e must not coexist (lede issue #12534:
# both claim the same PCI radios, wifi shows up but passes no traffic).
# Only touch the xiaomi_mi-router-3g block, not the -v2/-pro variants.
sed -i '/^define Device\/xiaomi_mi-router-3g$/,/^endef/ s/kmod-mt7603 kmod-mt76x2 //' \
  target/linux/ramips/image/mt7621.mk
echo "=== device definition after strip ==="
grep -A4 '^define Device/xiaomi_mi-router-3g$' target/linux/ramips/image/mt7621.mk
if grep -A4 '^define Device/xiaomi_mi-router-3g$' target/linux/ramips/image/mt7621.mk \
     | grep -q 'kmod-mt7603 \|kmod-mt76x2 '; then
  echo "ERROR: open wifi drivers still in DEVICE_PACKAGES" >&2
  exit 1
fi

# WiFi SSID 1004, open, both bands.
# The closed driver does not use uci wireless; it reads dat profile
# files installed by the mt_wifi package to
# /etc/wireless/mt7615/mt7615.1.dat (2.4G, from mt7603.dat) and
# /etc/wireless/mt7615/mt7615.2.dat (5G, from mt7612.dat).
# Upstream defaults are SSID1=OpenWrt_2G / OpenWrt_5G with
# AuthMode=OPEN, EncrypType=NONE, RadioOn=1, so only SSID1 changes.
for dat in package/lean/mt/drivers/mt_wifi/files/mt7603.dat \
           package/lean/mt/drivers/mt_wifi/files/mt7612.dat; do
  test -f "$dat"
  sed -i 's/^SSID1=.*/SSID1=1004/' "$dat"
  grep -q '^SSID1=1004$' "$dat"
  grep -E '^(SSID1|AuthMode|EncrypType|RadioOn)=' "$dat"
done

# OpenList2 needs golang >= 1.25. The lede tree is pinned
# (f1a2fa87, ramips kernel 5.10) but feeds are not: feeds.conf.default
# there points to coolsnowwolf/packages master, whose golang is
# 1.27.4 (checked 2026-12-14), so no sbwml golang replacement like
# the ImmortalWrt build. Hard-fail if the feed golang ever drops
# below 1.25 instead of dying mid-compile.
echo "=== golang feed version ==="
grep -E 'GO_VERSION_MAJOR_MINOR|GO_VERSION_PATCH' \
  feeds/packages/lang/golang/golang/Makefile | head -5
go_mm="$(sed -n 's/^GO_VERSION_MAJOR_MINOR:=//p' \
  feeds/packages/lang/golang/golang/Makefile | head -n 1)"
test -n "$go_mm"
awk -v v="$go_mm" 'BEGIN { split(v, a, ".");
  if (a[1] > 1 || (a[1] == 1 && a[2] >= 25)) exit 0; exit 1 }' || {
  echo "ERROR: feed golang $go_mm < 1.25, OpenList2 will not build" >&2
  exit 1; }
echo "golang $go_mm >= 1.25 OK"

# Built-in OpenClash Meta core (mipsle-softfloat for MT7621/mipsel_24kc),
# same as the ImmortalWrt build.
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
