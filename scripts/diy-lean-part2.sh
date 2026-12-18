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

# 5G DFS scan note (2026-12-18, on-device): SiteSurvey on the pin
# build skips the DFS band (52-64) -- scan saw ch40/153 only, so an
# upstream AP on ch56 (user's AX3600 relay target) never appears.
# Setting DfsEnable=1 / IEEE80211H=1 in mt7615.2.dat and rebooting
# was tested on-device the same evening and did NOT fix it (user:
# still nothing); user restored the original dat. Do not bake those
# switches into the firmware defaults without new evidence. Next
# relay idea is BSSID-pinned ApCli, or relay the 2.4G band instead.
# Also on-device: `iwpriv rai0 set ApCliEnable=...` is not accepted,
# and `mtkwifi reload` took the wireless interfaces down (reboot
# to recover) -- do not suggest either again.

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

# procd vs 5.10 kernel headers (run 49142707980):
# The pinned tree ships procd 2026-06-17, whose jail/seccomp-oci.c
# (built for procd-seccomp, a default package when CONFIG_SECCOMP is
# on) references AUDIT_ARCH_LOONGARCH64. That macro entered the
# kernel UAPI with LoongArch in 5.19, so the 5.10 headers this
# build uses do not define it and procd fails to compile.
# Guard the loongarch branch instead of dropping procd-seccomp
# (keeps libpreload-seccomp/utrace) or -D-defining the macro
# (redefinition risk under -Werror if headers ever provide it).
# On mipsel the branch is never taken; returning 0 matches the
# unknown-architecture path. Patch context verified against
# procd PKG_SOURCE_VERSION 60fdbf00 (2026-06-17).
test -d package/system/procd/patches
grep -q 'PKG_SOURCE_DATE:=2026-06-17' package/system/procd/Makefile || {
  echo "ERROR: procd version changed, re-verify seccomp-oci patch" >&2
  exit 1; }
cat > package/system/procd/patches/999-fix-audit-arch-loongarch64.patch <<'PATCHEOF'
--- a/jail/seccomp-oci.c
+++ b/jail/seccomp-oci.c
@@ -120,7 +120,11 @@
 	else if (!strcmp(archname, "SCMP_ARCH_AARCH64"))
 		return AUDIT_ARCH_AARCH64;
 	else if (!strcmp(archname, "SCMP_ARCH_LOONGARCH64"))
+#ifdef AUDIT_ARCH_LOONGARCH64
 		return AUDIT_ARCH_LOONGARCH64;
+#else
+		return 0;
+#endif
 	else if (!strcmp(archname, "SCMP_ARCH_MIPS"))
 		return AUDIT_ARCH_MIPS;
 	else if (!strcmp(archname, "SCMP_ARCH_MIPS64"))
PATCHEOF
grep -q 'AUDIT_ARCH_LOONGARCH64' \
  package/system/procd/patches/999-fix-audit-arch-loongarch64.patch
echo "procd seccomp-oci loongarch guard patch installed"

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

# mtwifi page beautification (2026-12-18, user request): the
# luci-app-mtwifi templates (package/lean/mt/luci-app-mtwifi/luasrc/
# view/admin_mtk/*.htm) ship no CSS of their own and render with
# stock cbi-* classes, which looks dated next to the maofan theme.
# Inject one <link> to /luci-static/mtwifi-beauty.css (shipped via
# the files-lean overlay: files-lean/www/luci-static/) right after
# <%+header%> in all four templates. CSS-only, no template logic
# touched; if upstream ever drops the header anchor this fails the
# build loudly instead of silently shipping the old look.
for htm in package/lean/mt/luci-app-mtwifi/luasrc/view/admin_mtk/mtk_wifi_overview.htm \
           package/lean/mt/luci-app-mtwifi/luasrc/view/admin_mtk/mtk_wifi_apcli.htm \
           package/lean/mt/luci-app-mtwifi/luasrc/view/admin_mtk/mtk_wifi_dev_cfg.htm \
           package/lean/mt/luci-app-mtwifi/luasrc/view/admin_mtk/mtk_wifi_vif_cfg.htm; do
  test -f "$htm"
  grep -q '<%+header%>' "$htm" || {
    echo "ERROR: no <%+header%> anchor in $htm, mtwifi-beauty link not injected" >&2
    exit 1; }
  if ! grep -q 'mtwifi-beauty.css' "$htm"; then
    sed -i 's|<%+header%>|<%+header%>\n<link rel="stylesheet" href="/luci-static/mtwifi-beauty.css" />|' "$htm"
  fi
  grep -q 'mtwifi-beauty.css' "$htm"
done
echo "mtwifi-beauty.css link injected into admin_mtk templates"

# DFS channel support for mt7612e closed driver (2026-12-19):
# upstream package/lean/mt/drivers/mt7612e never exposes AP_DFS:
# Makefile PKG_KCONFIG lacks AP_DFS and config.in lacks
# MT76X2E_AP_DFS, so driver CONFIG_AP_DFS is always empty,
# DFS_SUPPORT undefined, and the 5G channel table misses DFS
# channels 52-64 (site survey skips them, ApCli cannot relay an
# upstream AP on ch56). Add both; config defaults y so defconfig
# picks it up. Anchors checked, build fails loudly if upstream
# layout changes.
mt7612e_mk=package/lean/mt/drivers/mt7612e/Makefile
mt7612e_cfg=package/lean/mt/drivers/mt7612e/config.in
test -f "$mt7612e_mk"
test -f "$mt7612e_cfg"
grep -q '^PKG_KCONFIG:=' "$mt7612e_mk" || {
  echo "ERROR: no PKG_KCONFIG anchor in $mt7612e_mk, AP_DFS not added" >&2
  exit 1; }
if ! grep -qw 'AP_DFS' "$mt7612e_mk"; then
  sed -i '/^PKG_KCONFIG:=/,/^$/ s/AP_TXBF_SUPPORT/AP_TXBF_SUPPORT AP_DFS/' "$mt7612e_mk"
fi
grep -qw 'AP_DFS' "$mt7612e_mk" || {
  echo "ERROR: AP_DFS still missing in $mt7612e_mk after patch" >&2
  exit 1; }
if ! grep -q '^config MT76X2E_AP_DFS$' "$mt7612e_cfg"; then
  grep -q '^endif$' "$mt7612e_cfg" || {
    echo "ERROR: no endif anchor in $mt7612e_cfg, MT76X2E_AP_DFS not added" >&2
    exit 1; }
  sed -i 's/^endif$/config MT76X2E_AP_DFS\n\tbool\n\tdefault y\n\nendif/' "$mt7612e_cfg"
fi
grep -q '^config MT76X2E_AP_DFS$' "$mt7612e_cfg"
echo "mt7612e AP_DFS enabled (PKG_KCONFIG + MT76X2E_AP_DFS default y)"
