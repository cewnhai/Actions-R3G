#!/bin/sh
# R3G mtwifi-cfg minimal port: /sbin/wifi config detect.
# Hardcoded dual-chip table, no l1profile/DBDC.

append DRIVERS "mtwifi"

detect_mtwifi() {
	# Only generate once; existing UCI wireless is user state.
	config_get type radio0 type
	[ "$type" = "mac80211" ] && return

	uci -q batch <<-EOF
		set wireless.radio0=wifi-device
		set wireless.radio0.type=mac80211
		set wireless.radio0.band=2g
		set wireless.radio0.channel=auto
		set wireless.radio0.htmode=HT40
		set wireless.radio0.country=CN
		set wireless.radio0.txpower=20
		set wireless.radio0.disabled=0
		set wireless.default_radio0=wifi-iface
		set wireless.default_radio0.device=radio0
		set wireless.default_radio0.network=lan
		set wireless.default_radio0.mode=ap
		set wireless.default_radio0.ssid=1004
		set wireless.default_radio0.encryption=none
		set wireless.radio1=wifi-device
		set wireless.radio1.type=mac80211
		set wireless.radio1.band=5g
		set wireless.radio1.channel=auto
		set wireless.radio1.htmode=VHT80
		set wireless.radio1.country=CN
		set wireless.radio1.txpower=20
		set wireless.radio1.disabled=0
		set wireless.default_radio1=wifi-iface
		set wireless.default_radio1.device=radio1
		set wireless.default_radio1.network=lan
		set wireless.default_radio1.mode=ap
		set wireless.default_radio1.ssid=1004
		set wireless.default_radio1.encryption=none
	EOF
	uci -q commit wireless
}
