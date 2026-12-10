#!/usr/bin/env bash
# Emite o estado dos workspaces do Openbox como JSON.
# O eww escuta o xprop e atualiza o widget imediatamente quando o desktop muda.
set -u

emit() {
    local current total i sep
    current=$(xdotool get_desktop 2>/dev/null || echo 0)
    total=$(xdotool get_num_desktops 2>/dev/null || echo 1)

    printf '['
    sep=""
    for ((i = 0; i < total; i++)); do
        printf '%s{"id":%d,"label":"%d","active":%s}' \
            "$sep" "$i" "$((i + 1))" \
            "$([ "$i" -eq "$current" ] && echo true || echo false)"
        sep=","
    done
    printf ']\n'
}

emit

exec stdbuf -oL xprop -root -spy _NET_CURRENT_DESKTOP _NET_NUMBER_OF_DESKTOPS |
    while read -r _; do
        emit
    done
