#!/usr/bin/env bash
# Estado da rede e lista de redes Wi-Fi em JSON para o pop-up do eww.
set -u

json_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

nm_unescape() {
    local value="$1"
    value="${value//\\:/:}"
    value="${value//\\\\/\\}"
    printf '%s' "$value"
}

# --------------------------- Redes Wi-Fi ---------------------------

declare -A best_active=()
declare -A best_signal=()
declare -A best_security=()

while IFS= read -r line; do
    [ -n "$line" ] || continue

    security="${line##*:}"
    rest="${line%:*}"
    signal="${rest##*:}"
    rest="${rest%:*}"
    ssid_raw="${rest#*:}"
    in_use="${rest%%:*}"
    ssid=$(nm_unescape "$ssid_raw")

    [ -n "$ssid" ] || continue
    [[ "$signal" =~ ^[0-9]+$ ]] || signal=0

    current_active=0
    [ "$in_use" = "*" ] && current_active=1

    previous_signal="${best_signal["$ssid"]:--1}"
    previous_active="${best_active["$ssid"]:-0}"

    if [ "$current_active" -gt "$previous_active" ] ||
        { [ "$current_active" -eq "$previous_active" ] && [ "$signal" -gt "$previous_signal" ]; }; then
        best_active["$ssid"]=$current_active
        best_signal["$ssid"]=$signal
        best_security["$ssid"]=$security
    fi
done < <(nmcli -t -f IN-USE,SSID,SIGNAL,SECURITY device wifi list --rescan no 2>/dev/null || true)

wifi_json=""
wifi_sep=""
active_ssid=""
active_signal=""

LIM=5
COUNT=0
while IFS=$'\t' read -r active signal ssid security; do
    [ "${COUNT:-0}" -ge "$LIM" ] && break
    COUNT=$((COUNT+1))
    [ -n "$ssid" ] || continue

    active_bool=false
    [ "$active" = "1" ] && active_bool=true

    locked=false
    security_label="Open"
    if [ -n "$security" ] && [ "$security" != "--" ]; then
        locked=true
        security_label="$security"
    fi

    meta="${security_label} · Signal ${signal}%"
    ssid64=$(printf '%s' "$ssid" | base64 | tr -d '\n')

    if [ "$active" = "1" ]; then
        icon="󰖩"
    elif [ "$locked" = "true" ]; then
        icon="󰌾"
    else
        icon="󰖩"
    fi

    wifi_json+="${wifi_sep}{\"ssid\":\"$(json_escape "$ssid")\",\"ssid64\":\"$ssid64\",\"signal\":$signal,\"signal_label\":\"${signal}%\",\"security\":\"$(json_escape "$security_label")\",\"locked\":$locked,\"active\":$active_bool,\"icon\":\"$icon\",\"meta\":\"$(json_escape "$meta")\"}"
    wifi_sep=","

    if [ "$active" = "1" ]; then
        active_ssid="$ssid"
        active_signal="$signal"
    fi
done < <(
    for ssid in "${!best_signal[@]}"; do
        printf '%s\t%s\t%s\t%s\n' \
            "${best_active[$ssid]}" "${best_signal[$ssid]}" "$ssid" "${best_security[$ssid]}"
    done | sort -t $'\t' -k1,1nr -k2,2nr
)

# --------------------------- Estado atual ---------------------------

wifi_device=""
wifi_connection=""
ethernet_device=""
ethernet_connection=""

while IFS= read -r line; do
    [ -n "$line" ] || continue

    device="${line%%:*}"
    rest="${line#*:}"
    type="${rest%%:*}"
    rest="${rest#*:}"
    state="${rest%%:*}"
    connection=$(nm_unescape "${rest#*:}")

    [ "$state" = "connected" ] || continue

    case "$type" in
        wifi)
            wifi_device="$device"
            wifi_connection="$connection"
            ;;
        ethernet)
            ethernet_device="$device"
            ethernet_connection="$connection"
            ;;
    esac
done < <(nmcli -t -f DEVICE,TYPE,STATE,CONNECTION device status 2>/dev/null || true)

state_connected=false
state_type="none"
state_label="Disconnected"
state_detail="No active connection"
state_icon="󰖪"
state_class="disconnected"

if [ -n "$wifi_device" ]; then
    state_connected=true
    state_type="wifi"
    state_label="${active_ssid:-$wifi_connection}"
    state_icon="󰖩"
    state_class="connected"

    ip_address=$(nmcli -g IP4.ADDRESS device show "$wifi_device" 2>/dev/null |
        head -n 1 | cut -d/ -f1)
    state_detail="$wifi_device"
    [ -n "$ip_address" ] && state_detail="$wifi_device · $ip_address"
elif [ -n "$ethernet_device" ]; then
    state_connected=true
    state_type="ethernet"
    state_label="${ethernet_connection:-Ethernet}"
    state_icon="󰈀"
    state_class="connected"

    ip_address=$(nmcli -g IP4.ADDRESS device show "$ethernet_device" 2>/dev/null |
        head -n 1 | cut -d/ -f1)
    state_detail="$ethernet_device"
    [ -n "$ip_address" ] && state_detail="$ethernet_device · $ip_address"
fi

printf '{"state":{"connected":%s,"type":"%s","label":"%s","detail":"%s","icon":"%s","class":"%s"},"wifi":[%s]}\n' \
    "$state_connected" \
    "$state_type" \
    "$(json_escape "$state_label")" \
    "$(json_escape "$state_detail")" \
    "$state_icon" \
    "$state_class" \
    "$wifi_json"
