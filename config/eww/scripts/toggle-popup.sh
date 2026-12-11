#!/usr/bin/env bash
# Abre/fecha um pop-up da barra e fecha os demais.
set -u

runtime_dir="${XDG_RUNTIME_DIR:-/tmp}"

target="${1:-}"
[ -n "$target" ] || exit 1

popups=(network-popup audio-popup media-popup battery-popup calendar-popup)

escape_pid="$runtime_dir/eww-popup-escape.pid"

# Helper X11 que fecha os pop-ups com Esc enquanto estiverem abertos.
ensure_escape_daemon() {
    if [ -f "$escape_pid" ]; then
        local pid
        pid=$(cat "$escape_pid" 2>/dev/null)
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null &&
            grep -q 'popup-escape.py' "/proc/$pid/cmdline" 2>/dev/null; then
            return 0
        fi
    fi
    setsid "$HOME/.config/eww/scripts/popup-escape.py" >/dev/null 2>&1 &
}

signal_escape_daemon() {
    [ -f "$escape_pid" ] || return 0
    local pid
    pid=$(cat "$escape_pid" 2>/dev/null)
    [ -n "$pid" ] || return 0
    grep -q 'popup-escape.py' "/proc/$pid/cmdline" 2>/dev/null || return 0
    kill -USR1 "$pid" 2>/dev/null || true
}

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
    ensure_escape_daemon
    eww open "$target" >/dev/null 2>&1 || true
fi

signal_escape_daemon
