#!/usr/bin/env bash
# Abre/fecha um pop-up da barra e fecha os demais.
set -u

target="${1:-}"
[ -n "$target" ] || exit 1

popups=(network-popup audio-popup media-popup battery-popup calendar-popup)

is_open() {
    eww active-windows 2>/dev/null |
        awk -F': ' -v name="$1" '$2 == name { found = 1 } END { exit !found }'
}

for popup in "${popups[@]}"; do
    [ "$popup" = "$target" ] && continue
    if is_open "$popup"; then
        eww close "$popup" >/dev/null 2>&1 || true
    fi
done

if is_open "$target"; then
    eww close "$target" >/dev/null 2>&1 || true
else
    eww open "$target" >/dev/null 2>&1 || true
fi
