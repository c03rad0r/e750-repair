#!/bin/sh
# E750 upstream supervisor: pick one 2.4 GHz STA, keep 4G healthy, gate the LAN.
#
#   e750-upstream tick [--dry-run]
#   e750-upstream status
#
# One 2.4 GHz radio: StarGate and the phone hotspot are mutually exclusive.
# 4G is a separate modem and stays up with the selected Wi-Fi STA. The OS
# metrics (wwan 9, wwan1 13) make 4G the automatic fallback when Wi-Fi is down.
set -u

CONF=e750_upstream
STATE=/tmp/e750-upstream.state
MODE="${1:-tick}"
DRY=0
[ "${2:-}" = "--dry-run" ] && DRY=1

log() { logger -t e750-upstream -- "$*"; }
uciget() { uci -q get "$CONF.$1" 2>/dev/null || echo "$2"; }

now=$(date +%s)
enabled=$(uciget settings.enabled 1)
fail_threshold=$(uciget settings.fail_threshold 3)
cooldown=$(uciget settings.cooldown 300)
lan_down_after=$(uciget settings.lan_down_after 180)
probe_target=$(uciget settings.probe_target 1.1.1.1)

fail_count=0
last_switch=0
last_healthy=0
lan_gated=0
if [ -r "$STATE" ]; then
	# shellcheck disable=SC1090
	. "$STATE"
fi

save_state() {
	printf 'fail_count=%s\nlast_switch=%s\nlast_healthy=%s\nlan_gated=%s\n' \
		"$fail_count" "$last_switch" "$last_healthy" "$lan_gated" > "$STATE.tmp" &&
		mv "$STATE.tmp" "$STATE"
}

current_ssid() { uci -q get wireless.sta.ssid 2>/dev/null || echo ""; }

wifi_link_ok() { iw dev phy1-sta0 link 2>/dev/null | grep -q 'Connected'; }
wifi_egress_ok() { ping -c 2 -W 2 -I phy1-sta0 "$probe_target" >/dev/null 2>&1; }
wifi_ok() {
	ifstatus wwan 2>/dev/null | grep -q '"up": true' &&
		wifi_link_ok && wifi_egress_ok
}
mobile_ok() {
	ifstatus wwan1 2>/dev/null | grep -q '"up": true' &&
		ping -c 2 -W 2 -I wwan0 "$probe_target" >/dev/null 2>&1
}

candidate_names() {
	uci show "$CONF" 2>/dev/null |
		sed -n "s/^$CONF\.\([^.]*\)\.ssid=.*/\1/p"
}

candidate_names_sorted() {
	for name in $(candidate_names); do
		printf '%s %s\n' "$(uciget "$name.priority" 0)" "$name"
	done | sort -rn | awk '{print $2}'
}

scan_signal() {
	# $1 = SSID; print the best signal seen, or nothing.
	iw dev phy1-sta0 scan 2>/dev/null | awk -v want="$1" '
		/^BSS/ {sig=""}
		/signal:/ {sig=$2}
		/SSID:/ {sub(/^[ \t]*SSID: /,""); if ($0==want) print sig}
	' | sort -rn | head -1
}

switch_to() {
	name=$1
	ssid=$2
	psk=$3
	[ -n "$ssid" ] || return 1
	if [ "$DRY" = "1" ]; then
		log "DRY would switch Wi-Fi to $ssid ($name)"
		return 0
	fi
	log "switching Wi-Fi to $ssid ($name)"
	uci set wireless.sta.ssid="$ssid"
	uci set wireless.sta.key="$psk"
	uci set wireless.sta.encryption=psk2
	uci set wireless.sta.disabled=0
	uci commit wireless
	wifi reload
	i=0
	while [ "$i" -lt 25 ]; do
		sleep 1
		if wifi_ok; then
			log "switched to $ssid"
			return 0
		fi
		i=$((i + 1))
	done
	log "switch to $ssid failed; leaving it for 4G/link gate"
	return 1
}

pick_candidate() {
	: > /tmp/e750-upstream.best
	for name in $(candidate_names_sorted); do
		ssid=$(uciget "$name.ssid" "")
		[ -n "$ssid" ] || continue
		psk=$(uciget "$name.psk" "")
		minsig=$(uciget "$name.min_signal" "-70")
		sig=$(scan_signal "$ssid")
		[ -n "$sig" ] || continue
		if awk -v s="$sig" -v m="$minsig" 'BEGIN {exit !(s >= m)}'; then
			printf '%s|%s|%s|%s\n' "$name" "$ssid" "$psk" "$sig" > /tmp/e750-upstream.best
			break
		fi
	done
}

status() {
	echo "current_ssid=$(current_ssid)"
	echo "wifi_link=$(wifi_link_ok && echo 1 || echo 0)"
	echo "wifi_egress=$(wifi_egress_ok && echo 1 || echo 0)"
	echo "4g_up=$(ifstatus wwan1 2>/dev/null | grep -q '\"up\": true' && echo 1 || echo 0)"
	echo "fail_count=$fail_count last_switch=$last_switch last_healthy=$last_healthy lan_gated=$lan_gated"
	cat "$STATE" 2>/dev/null || true
}

tick() {
	[ "$enabled" = "1" ] || { log "disabled"; exit 0; }

	w_ok=0
	m_ok=0
	wifi_ok && w_ok=1
	mobile_ok && m_ok=1

	if [ "$w_ok" = "1" ] || [ "$m_ok" = "1" ]; then
		last_healthy=$now
		if [ "$lan_gated" = "1" ]; then
			[ "$DRY" = "1" ] || ip link set eth0 up
			log "upstream available; restored eth0"
			lan_gated=0
		fi
	fi

	if [ "$w_ok" != "1" ]; then
		fail_count=$((fail_count + 1))
		if [ "$fail_count" -ge "$fail_threshold" ] &&
		   [ $((now - last_switch)) -ge "$cooldown" ]; then
			cur=$(current_ssid)
			pick_candidate
			if [ -s /tmp/e750-upstream.best ]; then
				IFS='|' read -r best_name best_ssid best_psk best_sig < /tmp/e750-upstream.best
				if [ "$best_ssid" != "$cur" ]; then
					if switch_to "$best_name" "$best_ssid" "$best_psk"; then
						fail_count=0
						last_switch=$now
					fi
				else
					log "current $cur remains below threshold; no alternate candidate"
				fi
			else
				log "no usable Wi-Fi candidate"
			fi
			rm -f /tmp/e750-upstream.best
		fi
	else
		fail_count=0
	fi

	if [ "$m_ok" != "1" ]; then
		if ! ifstatus wwan1 2>/dev/null | grep -q '"pending": true'; then
			last4g=0
			[ -r /tmp/e750-upstream.4g ] && last4g=$(cat /tmp/e750-upstream.4g 2>/dev/null || echo 0)
			if [ $((now - last4g)) -ge 300 ]; then
				if [ "$DRY" != "1" ]; then
					ifup wwan1 >/dev/null 2>&1 || true
					echo "$now" > /tmp/e750-upstream.4g
				fi
				log "4G down; requested ifup wwan1"
			fi
		fi
	fi

	if [ "$w_ok" != "1" ] && [ "$m_ok" != "1" ]; then
		[ "$last_healthy" -eq 0 ] && last_healthy=$now
		if [ $((now - last_healthy)) -ge "$lan_down_after" ] && [ "$lan_gated" != "1" ]; then
			[ "$DRY" = "1" ] || ip link set eth0 down
			log "no upstream for ${lan_down_after}s; gated eth0"
			lan_gated=1
		fi
	fi

	[ "$DRY" = "1" ] || save_state
	status
}

case "$MODE" in
	tick) tick ;;
	status) status ;;
	*)
		echo "usage: $0 tick [--dry-run] | status" >&2
		exit 1
		;;
esac
