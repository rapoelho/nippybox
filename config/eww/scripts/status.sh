#!/usr/bin/env bash
# Estado de rede em JSON para o indicador da barra do eww.
# Bateria, áudio e travas agora vêm do daemon `eww-daemon.py`.
set -u

net_icon="󰖪"
net_class="disconnected"
net_label=""

device_status=$(nmcli -t -f TYPE,STATE device status 2>/dev/null || true)

if grep -q '^wifi:connected' <<<"$device_status"; then
    net_icon="󰖩"
    net_class="connected"
    net_label=$(nmcli -t -f ACTIVE,SIGNAL device wifi list --rescan no 2>/dev/null |
        awk -F: '$1 == "yes" { print $2; exit }')
    if [ -z "${net_label:-}" ]; then
        net_label=$(nmcli -t -f IN-USE,SIGNAL device wifi list --rescan no 2>/dev/null |
            awk -F: '$1 == "*" { print $2; exit }')
    fi
    net_label="${net_label:-}"
elif grep -q '^ethernet:connected' <<<"$device_status"; then
    net_icon="󰈀"
    net_class="connected"
fi

printf '{"network":{"icon":"%s","label":"%s","class":"%s"}}\n' \
    "$net_icon" "$net_label" "$net_class"
