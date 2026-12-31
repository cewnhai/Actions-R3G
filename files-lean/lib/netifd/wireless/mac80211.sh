#!/bin/sh
# R3G mtwifi-cfg minimal port, registered as mac80211:
# LuCI wireless.js hwtype = UCI wireless type, only mac80211/
# broadcom get WPA crypto dropdown; closed driver has no real
# mac80211, this handler overrides stock mac80211.sh in image.
# Original: (2026-12-27): netifd wireless handler
# for the MT7603E/MT7612E closed drivers. Hardcoded dual-chip table
# (no l1profile/DBDC): radio0=mt7615.1 ra0/apcli0,
# radio1=mt7615.2 rai0/apclii0. UCI wireless -> dat translation is
# done by /sbin/mtwifi_cfg; this handler only assigns ifnames and
# reports vifs to netifd so the stock LuCI wireless page works.

. /lib/netifd/netifd-wireless.sh

init_wireless_driver "$@"

drv_mac80211_init_device_config() {
	config_add_int txpower
	config_add_string country
}

drv_mac80211_init_iface_config() {
	config_add_string mode 'ssid:string' bssid encryption key key1 key2 key3 key4
	config_add_int channel maxassoc
	config_add_string macfilter
	config_add_array maclist
	config_add_boolean hidden isolate wmm
}

drv_mac80211_cleanup() {
	return
}

# $1 = device section name; echoes "<ap_ifname> <apcli_ifname>"
mtwifi_r3g_ifnames() {
	case "$1" in
		radio0) echo "ra0 apcli0" ;;
		radio1) echo "rai0 apclii0" ;;
		*) echo "" ;;
	esac
}

mtwifi_vif_config() {
	local name="$1" ifname disabled
	json_select config
	json_get_var disabled disabled
	json_select ..
	[ "$disabled" = "1" ] && return
	json_get_var ifname mtwifi_ifname
	[ -n "$ifname" ] && wireless_add_vif "$name" "$ifname"
}

drv_mac80211_setup() {
	local dev="$1" ap_if apcli_if
	set -- $(mtwifi_r3g_ifnames "$dev")
	ap_if="$1"; apcli_if="$2"
	[ -n "$ap_if" ] || { logger -t netifd-mtwifi "unknown device $dev"; return; }

	lock /tmp/mtwifi.lock
	logger -t netifd-mtwifi "up: $dev ($ap_if/$apcli_if)"

	# Minimal scope: one AP vif + one ApCli (sta) vif per radio.
	# Extra ifaces get no ifname and stay inert.
	local ap_done=0 sta_done=0
	_mtwifi_ap_data() {
		[ "$ap_done" = "1" ] && { json_add_string mtwifi_ifname ""; return; }
		ap_done=1
		json_add_string mtwifi_ifname "$ap_if"
	}
	_mtwifi_sta_data() {
		[ "$sta_done" = "1" ] && { json_add_string mtwifi_ifname ""; return; }
		sta_done=1
		json_add_string mtwifi_ifname "$apcli_if"
	}
	for_each_interface ap _mtwifi_ap_data
	for_each_interface sta _mtwifi_sta_data

	json_add_string device "$dev"
	json_dump | /sbin/mtwifi_cfg setup

	for_each_interface ap mtwifi_vif_config
	for_each_interface sta mtwifi_vif_config

	ifconfig "$ap_if" up 2>/dev/null
	wireless_set_up
	lock -u /tmp/mtwifi.lock
}

drv_mac80211_teardown() {
	local dev="$1"
	lock /tmp/mtwifi.lock
	logger -t netifd-mtwifi "down: $dev"
	/sbin/mtwifi_cfg down "$dev"
	lock -u /tmp/mtwifi.lock
}

add_driver mac80211
