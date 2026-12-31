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
  # Clear AutoChannelSkipList (upstream mt7612.dat ships
  # 52;56;60;64, which skips the whole 5G DFS band in scan /
  # auto-channel; on-device 2026-12-26 ApCli scan missed ch56).
  # Anchor: the key must exist and end up empty, else fail loudly.
  grep -q '^AutoChannelSkipList=' "$dat"
  sed -i 's/^AutoChannelSkipList=.*/AutoChannelSkipList=/' "$dat"
  grep -q '^AutoChannelSkipList=$' "$dat"
  grep -E '^(SSID1|AuthMode|EncrypType|RadioOn|AutoChannelSkipList)=' "$dat"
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
  python3 -c "import sys; p=sys.argv[1]; s=open(p).read(); i=s.rfind('\nendif'); assert i>=0; open(p,'w').write(s[:i]+'\nconfig MT76X2E_AP_DFS\n\tbool\n\tdefault y\n'+s[i:])" "$mt7612e_cfg"
fi
grep -q '^config MT76X2E_AP_DFS$' "$mt7612e_cfg"
echo "mt7612e AP_DFS enabled (PKG_KCONFIG + MT76X2E_AP_DFS default y)"

# mtwifi save/reload fixes (2026-12-22, on-device + upstream source):
# LuCI "save & apply" on the closed driver had two failure modes.
# A) mtkwifi.lua save_profile opened the dat profile with
#    io.open(path, "w"), truncating it in place; when the box
#    crashed/rebooted during apply before any sync, mt7615.1.dat
#    came back 0 bytes. Write path..".tmp" instead, then
#    os.rename over the profile and sync: a crash can now lose
#    the new settings, never the old file. (.tmp is not matched
#    by search_dev_and_profile's find -name "*.dat".)
# B) Reload touched every band: the controller runs
#    /sbin/mtkwifi reload mt7615.1 (2.4G) or mt7615.2 (5G), but
#    the handlers ignored devname -- wifi_common_up/down in
#    root/sbin/mtkwifi walk all ra*/rai* interfaces, and the
#    handler actually reached on this box, mt7615_up/down in
#    mt_wifi/files/mt7615.lua (installed to /lib/wifi/, dofile'd
#    by /sbin/mtkwifi; no l1dat_parser in the tree, so wifi_orig
#    dispatches mt7615_<cmd>), hardcodes ra0/apcli0/rax0/apclix0
#    AND rai0/apclii0. Editing 2.4G therefore ifconfig-up'd the
#    5G radio too, which on lean618 reboots the whole box.
#    Filter both handlers by devname: .1/.2G -> ra/rax/apcli/
#    apclix family, .2/.5G -> rai/ray/apclii/apcliy, .3 ->
#    rae/raz/apclie/apcliz (dbdc_prefix/dbdc_apcli_prefix in
#    mtkwifi.lua); nil/unrecognised devname keeps upstream
#    all-interfaces behaviour. Anchored patterns so ra never
#    matches rai and apcli never matches apclii. Scope is
#    otherwise unchanged: wifi_common_* still never touches
#    apcli (upstream set), mt7615_* still only the hardcoded
#    *0 interfaces. mt7615_restart (rmmod/modprobe drops both
#    bands, e.g. BssidNum change) and both resets (whole
#    profile dir restored) intentionally stay full-scope.
# Anchors verified byte-identical in lede master and the pin
# commit f1a2fa87 for all three files (2026-12-22); any anchor
# missing or non-unique fails the build loudly. Idempotent:
# re-running verifies the injected text instead of re-applying.
mtkwifi_lua=package/lean/mt/luci-app-mtwifi/root/usr/lib/lua/mtkwifi.lua
mtkwifi_sbin=package/lean/mt/luci-app-mtwifi/root/sbin/mtkwifi
mt7615_lua=package/lean/mt/drivers/mt_wifi/files/mt7615.lua
for f in "$mtkwifi_lua" "$mtkwifi_sbin" "$mt7615_lua"; do test -f "$f"; done
python3 - "$mtkwifi_lua" "$mtkwifi_sbin" "$mt7615_lua" <<'PYEOF'
import sys

lua_path, sbin_path, mt7615_path = sys.argv[1:4]

HELPER = r'''-- R3G local fix (2026-12-22): does vif belong to the band that
-- devname selects? devname is the profile name the LuCI
-- controller passes to /sbin/mtkwifi, e.g. "mt7615.1" = 2.4G
-- (ra*/apcli*), "mt7615.2" = 5G (rai*/apclii*); dbdc
-- ".2G"/".5G" suffixes map the same way, and rax/apclix
-- (ray/apcliy, rae/raz...) are the second sub-band of each
-- family (dbdc_prefix in mtkwifi.lua). nil or unrecognised
-- devname keeps the upstream behaviour: every interface
-- belongs. Anchored patterns, so "ra" never swallows "rai"
-- and "apcli" never swallows "apclii".
local function r3g_vif_belongs(devname, vif)
    if not devname then return true end
    local idx = tonumber(string.match(devname, "%.(%d+)$"))
        or (string.match(devname, "2G$") and 1)
        or (string.match(devname, "5G$") and 2)
    local fam = {
        [1] = {"^ra%d+$", "^rax%d+$", "^apcli%d+$", "^apclix%d+$"},
        [2] = {"^rai%d+$", "^ray%d+$", "^apclii%d+$", "^apcliy%d+$"},
        [3] = {"^rae%d+$", "^raz%d+$", "^apclie%d+$", "^apcliz%d+$"},
    }
    if not idx or not fam[idx] then return true end
    for _, pat in ipairs(fam[idx]) do
        if string.match(vif, pat) then return true end
    end
    return false
end

'''

def patch(path, marker, pairs):
    s = open(path).read()
    if marker in s:
        for _old, new in pairs:
            assert new in s, \
                "%s: %s present but injected text incomplete: %r" \
                % (path, marker, new[:80])
        print("%s: already patched, verified" % path)
        return
    for old, new in pairs:
        n = s.count(old)
        assert n == 1, "%s: anchor count %d != 1: %r" % (path, n, old[:80])
        s = s.replace(old, new, 1)
    open(path, "w").write(s)
    print("%s: patched" % path)

# A) atomic dat write in save_profile
patch(lua_path, 'local tmp_path = path..".tmp"', [
    ('''    local fd = io.open(path, "w")
    table.sort(cfgs, function(a,b) return a<b end)
    if not fd then return end''',
     '''    -- R3G local fix (2026-12-22): write a temp file and rename
    -- it over the profile, so a crash/reboot mid-save cannot
    -- leave a truncated (0-byte) dat behind; observed on-device
    -- 2026-12-22 when save+apply crashed the box before sync.
    local tmp_path = path..".tmp"
    local fd = io.open(tmp_path, "w")
    table.sort(cfgs, function(a,b) return a<b end)
    if not fd then return end'''),
    ('''    fd:close()

    if pcall(require, "mtknvram") then''',
     '''    fd:close()
    if not os.rename(tmp_path, path) then
        mtkwifi.debug("save_profile: rename failed", tmp_path, path)
        os.remove(tmp_path)
        return
    end
    os.execute("sync")

    if pcall(require, "mtknvram") then'''),
])

# B1) /sbin/mtkwifi wifi_common_up/down/reload/restart filtering.
# wifi_common_reset keeps calling wifi_common_reload() with no
# devname (whole profile dir restored -> full scope).
patch(sbin_path, "r3g_vif_belongs", [
    ("function wifi_common_up(devname)",
     HELPER + "function wifi_common_up(devname)"),
    ('\t\tif string.match(vif, "ra%a-%d+") then',
     '\t\tif string.match(vif, "ra%a-%d+")'
     ' and r3g_vif_belongs(devname, vif) then'),
    ('\t\tif string.match(vif, "ra%d+")\n'
     '\t\tor string.match(vif, "rai%d+")\n'
     '\t\tor string.match(vif, "rae%d+")\n'
     '\t\tor string.match(vif, "rax%d+") then',
     '\t\tif (string.match(vif, "ra%d+")\n'
     '\t\tor string.match(vif, "rai%d+")\n'
     '\t\tor string.match(vif, "rae%d+")\n'
     '\t\tor string.match(vif, "rax%d+"))'
     ' and r3g_vif_belongs(devname, vif) then'),
    ('function wifi_common_reload(devname)\n'
     '\tnixio.syslog("debug", "wifi_common_reload "..tostring(devname))\n'
     '\twifi_common_up()\n'
     '\twifi_common_down()\n'
     'end',
     'function wifi_common_reload(devname)\n'
     '\tnixio.syslog("debug", "wifi_common_reload "..tostring(devname))\n'
     '\twifi_common_up(devname)\n'
     '\twifi_common_down(devname)\n'
     'end'),
    ('function wifi_common_restart(devname)\n'
     '\tnixio.syslog("debug", "wifi_common_restart "..tostring(devname))\n'
     '\twifi_common_reload()\n'
     'end',
     'function wifi_common_restart(devname)\n'
     '\tnixio.syslog("debug", "wifi_common_restart "..tostring(devname))\n'
     '\t-- R3G local fix (2026-12-22): restart here is only a\n'
     '\t-- reload alias (no rmmod), so keep it band-scoped.\n'
     '\twifi_common_reload(devname)\n'
     'end'),
])

# B2) mt7615_up/down filtering: the handler /sbin/mtkwifi
# actually dispatches to on this box (see header comment).
# mt7615_reload already forwards devname. Restart/reset stay
# full-scope on purpose.
patch(mt7615_path, "r3g_vif_belongs", [
    ("function add_vif_into_lan(vif)",
     HELPER + "function add_vif_into_lan(vif)"),
    ('''function mt7615_up(devname)
    local nixio = require("nixio")
    local mtkwifi = require("mtkwifi")

    nixio.syslog("debug", "mt7615_up called!")

    os.execute("ifconfig ra0 up")
    os.execute("ifconfig apcli0 up" )
    os.execute("ifconfig rax0 up")
    os.execute("ifconfig apclix0 up" )
    os.execute("ifconfig rai0 up")
    os.execute("ifconfig apclii0 up " )
    os.execute("brctl addif br-lan ra0 " )
    os.execute("brctl addif br-lan rax0 "  )
    os.execute("brctl addif br-lan rai0 " )
    os.execute(" rm -rf /tmp/mtk/wifi/mt7615*.need_reload")
end''',
     '''function mt7615_up(devname)
    local nixio = require("nixio")
    local mtkwifi = require("mtkwifi")

    nixio.syslog("debug", "mt7615_up called!")

    -- R3G local fix (2026-12-22): same interface list as
    -- upstream, but only the band devname selects (nil = all).
    for _, vif in ipairs({"ra0", "apcli0", "rax0", "apclix0",
                          "rai0", "apclii0"}) do
        if r3g_vif_belongs(devname, vif) then
            os.execute("ifconfig "..vif.." up")
        end
    end
    for _, vif in ipairs({"ra0", "rax0", "rai0"}) do
        if r3g_vif_belongs(devname, vif) then
            os.execute("brctl addif br-lan "..vif.." ")
        end
    end
    os.execute(" rm -rf /tmp/mtk/wifi/mt7615*.need_reload")
end'''),
    ('''function mt7615_down(devname)
    local nixio = require("nixio")
    local mtkwifi = require("mtkwifi")
    nixio.syslog("debug", "mt7615_down called!")

    local devs, l1parser = mtkwifi.__get_l1dat()
    os.execute("ifconfig ra0 down")
    os.execute("ifconfig apcli0 down")
    os.execute("ifconfig rax0 down")
    os.execute("ifconfig apclix0 down")
    os.execute("ifconfig rai0 down")
    os.execute("ifconfig apclii0 down")
    os.execute(" rm -rf /tmp/mtk/wifi/mt7615*.need_reload")
end''',
     '''function mt7615_down(devname)
    local nixio = require("nixio")
    local mtkwifi = require("mtkwifi")
    nixio.syslog("debug", "mt7615_down called!")

    local devs, l1parser = mtkwifi.__get_l1dat()
    -- R3G local fix (2026-12-22): same interface list as
    -- upstream, but only the band devname selects (nil = all).
    for _, vif in ipairs({"ra0", "apcli0", "rax0", "apclix0",
                          "rai0", "apclii0"}) do
        if r3g_vif_belongs(devname, vif) then
            os.execute("ifconfig "..vif.." down")
        end
    end
    os.execute(" rm -rf /tmp/mtk/wifi/mt7615*.need_reload")
end'''),
    ('''function mt7615_restart(devname)
    local nixio = require("nixio")
    mt7615_down(devname)
    os.execute("rmmod mt_wifi")
    os.execute("modprobe mt_wifi")
    mt7615_up(devname)
end''',
     '''function mt7615_restart(devname)
    local nixio = require("nixio")
    -- R3G local fix (2026-12-22): rmmod drops BOTH bands, so
    -- down/up here must stay full-scope (nil), or the other
    -- band would be left down after a module reload.
    mt7615_down(nil)
    os.execute("rmmod mt_wifi")
    os.execute("modprobe mt_wifi")
    mt7615_up(nil)
end'''),
    ("        mt7615_reload(devname)",
     "        -- R3G local fix (2026-12-22): reset restored the\n"
     "        -- whole profile dir, reload every band (nil).\n"
     "        mt7615_reload(nil)"),
])
PYEOF
grep -q 'local tmp_path = path..".tmp"' "$mtkwifi_lua"
grep -q 'os.rename(tmp_path, path)' "$mtkwifi_lua"
grep -q 'r3g_vif_belongs' "$mtkwifi_sbin"
grep -q 'r3g_vif_belongs' "$mt7615_lua"
echo "mtwifi atomic dat write + band-scoped reload injected"

# ApCli scan SSID hex decode (2026-12-27, on-device): closed
# driver get_site_survey returns non-ASCII SSIDs as 0x<hex of
# UTF-8 bytes> (e.g. 十三幺 -> 0xE58D81E4B889E5B9BA), and
# scan_ap passed it through verbatim, so LuCI showed hex.
# Decode 0x... back to raw bytes in scan_ap; selecting it then
# writes the real UTF-8 SSID into ApCliSsid. ASCII untouched.
python3 - "$mtkwifi_lua" <<'PYEOF'
import sys
p = sys.argv[1]
s = open(p).read()
old = '            tmp.ssid = mtkwifi.__trim(string.sub(line, xx.SSID[1], xx.SSID[1]+xx.SSID[2]))'
new = old + '''
            -- R3G local fix (2026-12-27): driver hex-encodes
            -- non-ASCII SSIDs as 0x<UTF-8 bytes>; decode.
            local hex = string.match(tmp.ssid, "^0x([0-9A-Fa-f]+)$")
            if hex and #hex % 2 == 0 then
                tmp.ssid = string.gsub(hex, "..", function(b)
                    return string.char(tonumber(b, 16))
                end)
            end'''
if 'R3G local fix (2026-12-27): driver hex-encodes' in s:
    pass
elif s.count(old) == 1:
    open(p, 'w').write(s.replace(old, new))
else:
    sys.exit('ERROR: scan_ap ssid anchor not unique')
PYEOF
grep -q 'driver hex-encodes' "$mtkwifi_lua"
echo "mtwifi scan SSID hex decode injected"
# ApCli mixed WPA authmode name (2026-12-27, on-device): driver
# scan reports WPA1PSKWPA2PSK, page whitelist expects
# WPAPSKWPA2PSK, so mixed APs showed Security Not Supported.
# Normalize in scan_ap; driver itself supports mixed mode.
python3 - "$mtkwifi_lua" <<'PYEOF'
import sys
p = sys.argv[1]
s = open(p).read()
old = '            tmp.authmode = mtkwifi.__trim(string.split(tmp.security, "/")[1])'
new = old + '''
            if tmp.authmode == "WPA1PSKWPA2PSK" then tmp.authmode = "WPAPSKWPA2PSK" end'''
if 'WPA1PSKWPA2PSK" then' in s:
    pass
elif s.count(old) == 1:
    open(p, 'w').write(s.replace(old, new))
else:
    sys.exit('ERROR: scan_ap authmode anchor not unique')
PYEOF
grep -q 'WPA1PSKWPA2PSK' "$mtkwifi_lua"
echo "mtwifi scan mixed-WPA authmode normalized"

# NOTE (2026-12-30): do NOT patch LuCI wireless.js here.
# The hwtype patch shipped in #38/#39 broke the page with
# SyntaxError Unexpected token '(' on-device. Encryption
# options come from iwinfo reporting type="mac80211"
# (files-lean rpcd iwinfo) + hostapd/wpa_supplicant shims.

# libiwinfo ra backend (2026-12-30): lede iwinfo Makefile only
# compiles the ralink backend (001-ralink.patch, probe matches
# ra*/apcli*) when kmod-mt7615d_dbdc is selected, and nl80211
# only with kmod-cfg80211. This build selects neither (closed
# mt7603e/mt76x2e, open mt76 stripped), so IWINFO_BACKENDS was
# empty and /usr/bin/iwinfo could not recognize ra0/rai0.
# Backend is compile-time, there is no backend package to add;
# trigger ra from our closed driver symbol instead. Do NOT
# select kmod-mt7615d_dbdc/kmod-cfg80211 just for this: wrong
# driver / no cfg80211 in closed driver.
iwinfo_mk=package/network/utils/iwinfo/Makefile
test -f "$iwinfo_mk"
grep -q 'CONFIG_PACKAGE_kmod-mt7615d_dbdc' "$iwinfo_mk" || {
  echo "ERROR: no mt7615d_dbdc anchor in $iwinfo_mk, ra backend not enabled" >&2
  exit 1; }
if ! grep -q 'CONFIG_PACKAGE_kmod-mt7603e' "$iwinfo_mk"; then
  sed -i 's/$(if $(CONFIG_PACKAGE_kmod-mt7615d_dbdc),ra)/$(if $(CONFIG_PACKAGE_kmod-mt7615d_dbdc),ra) $(if $(CONFIG_PACKAGE_kmod-mt7603e),ra)/' "$iwinfo_mk"
  sed -i '/^PKG_CONFIG_DEPENDS/,/CONFIG_PACKAGE_kmod-cfg80211/ s/CONFIG_PACKAGE_kmod-mt7615d_dbdc \\/CONFIG_PACKAGE_kmod-mt7615d_dbdc CONFIG_PACKAGE_kmod-mt7603e \\/' "$iwinfo_mk"
fi
grep -q 'CONFIG_PACKAGE_kmod-mt7603e),ra' "$iwinfo_mk" || {
  echo "ERROR: ra backend trigger missing in $iwinfo_mk after patch" >&2
  exit 1; }
grep -E 'PKG_CONFIG_DEPENDS|IWINFO_BACKENDS' -A2 "$iwinfo_mk" | head -20
echo "libiwinfo ra backend enabled via kmod-mt7603e"

# ra backend adapt mt7603e/mt76x2e (2026-12-30, #41 on-device
# iwinfo ra0 info segfault): upstream ra backend is mt7615d_dbdc
# shaped: is_5g only knows rax/apclix (ours rai0/apclii0),
# encryption reads /tmp/profiles/mt_dbdc_*.dat (ours
# /etc/wireless/mt7615/mt7615.{1,2}.dat), ra_array_get derefs
# NULL tail, assoclist leaves wrq.u.data.length uninitialized
# and trusts a->Num unbounded (garbage Num -> buf overflow).
# Patch the 001-ralink.patch file itself before build applies it.
# MUST stay line-count neutral: iwinfo_ra.c hunk is @@ -0,0 +1,1000 @@,
# net +2 lines in #42 pushed ra_get_frequency_offset's return/} past
# the hunk count, patch dropped them -> EOF unclosed at line 1000.
ra_patch=package/network/utils/iwinfo/patches/001-ralink.patch
test -f "$ra_patch"
python3 - "$ra_patch" <<'PYEOF'
import sys
p=sys.argv[1]; s=open(p).read()
def rep(old,new):
    global s
    if old.count('\n') != new.count('\n'):
        sys.exit('ERROR: ra rep not line-count neutral: '+old[:60])
    if new in s: return
    if s.count(old)!=1: sys.exit('ERROR: ra anchor not unique: '+old[:60])
    s=s.replace(old,new)
rep('+\tif (!strncmp(ifname, "ra"MIDFIX5G, 3))',
    '+\tif (!strncmp(ifname, "ra"MIDFIX5G, 3) || !strncmp(ifname, "rai", 3))')
rep('+\telse if (!strncmp(ifname, "apcli"MIDFIX5G, 6))',
    '+\telse if (!strncmp(ifname, "apcli"MIDFIX5G, 6) || !strncmp(ifname, "apclii", 6))')
rep('+		filename = "/tmp/profiles/mt_dbdc_5g.dat";',
    '+		filename = "/etc/wireless/mt7615/mt7615.2.dat";')
rep('+		filename = "/tmp/profiles/mt_dbdc_2g.dat";',
    '+		filename = "/etc/wireless/mt7615/mt7615.1.dat";')
rep("+\tif (!tail) {\n+\t\t*tail = '\\0';\n+\t}",
    "+\tif (!tail) {\n+\t\treturn p;\n+\t}")
rep("+\tchar table[8192];", "+\tchar table[8192] = {0};")
rep("""+\tstrcpy(wrq.ifr_ifrn.ifrn_name, ifname);
+\twrq.u.data.pointer = (caddr_t)&table;
+\twrq.u.data.flags = 0;""",
"""+\tstrcpy(wrq.ifr_ifrn.ifrn_name, ifname);
+\twrq.u.data.pointer = (caddr_t)&table; wrq.u.data.length = sizeof(table);
+\twrq.u.data.flags = 0;""")
rep("+\tRT_802_11_MAC_TABLE *a = &table;",
    "+\tRT_802_11_MAC_TABLE *a = (RT_802_11_MAC_TABLE *)table; if (a->Num > MAX_LEN_OF_MAC_TABLE) a->Num = MAX_LEN_OF_MAC_TABLE;")
rep("+\tstrcpy(buf, e->device_name);",
    '+\tsnprintf(buf, 64, "%s", e->device_name);')
open(p,'w').write(s)
PYEOF
grep -q 'mt7615.2.dat' "$ra_patch" && grep -q '"rai"' "$ra_patch" || {
  echo "ERROR: ra backend adapt missing in $ra_patch" >&2; exit 1; }
echo "ra backend adapted for mt7603e/rai0/dat"
