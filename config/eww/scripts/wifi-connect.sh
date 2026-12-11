#!/usr/bin/env bash
# Conecta a uma rede Wi-Fi. Recebe o SSID em base64 e se a rede é protegida.
set -u

ssid_encoded="${1:-}"
locked="${2:-false}"

[ -n "$ssid_encoded" ] || exit 1

ssid=$(printf '%s' "$ssid_encoded" | base64 -d 2>/dev/null || true)
[ -n "$ssid" ] || exit 1

notify() {
    notify-send "Wi-Fi" "$1" >/dev/null 2>&1 || true
}

refresh_bar() {
    eww update network="$("$HOME/.config/eww/scripts/network.sh")" >/dev/null 2>&1 || true
}

# Conexão já salva
if nmcli -t -f NAME connection show 2>/dev/null | grep -Fxq "$ssid"; then
    if nmcli connection up id "$ssid" >/dev/null 2>&1; then
        notify "Connected to $ssid"
    else
        notify "Failed to connect to $ssid"
    fi
    refresh_bar
    exit 0
fi

# Rede aberta
if [ "$locked" != "true" ]; then
    if nmcli device wifi connect "$ssid" >/dev/null 2>&1; then
        notify "Connected to $ssid"
    else
        notify "Failed to connect to $ssid"
    fi
    refresh_bar
    exit 0
fi

# Rede protegida: senha via rofi/askpass
pass_rasi="$HOME/.config/rofi/askpass.rasi"

password=$(rofi -dmenu -theme "$pass_rasi" -password -p "Password: $ssid" < /dev/null)
status=$?

[ "$status" -eq 0 ] || exit 0
[ -n "$password" ] || exit 0

if nmcli device wifi connect "$ssid" password "$password" >/dev/null 2>&1; then
    notify "Connected to $ssid"
else
    notify "Failed to connect to $ssid"
fi

refresh_bar
