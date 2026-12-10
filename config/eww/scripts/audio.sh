#!/usr/bin/env bash
# Estado do áudio em JSON. Atualiza imediatamente via eventos do PipeWire/PulseAudio.
set -u

json_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

sink_description() {
    local sink desc

    sink=$(pactl get-default-sink 2>/dev/null)
    desc=$(pactl list sinks 2>/dev/null | awk -v target="$sink" '
        /^Sink #/ { if (found && desc != "") { print desc; exit } found = 0; desc = "" }
        /^[[:space:]]*Name:[[:space:]]*/ {
            line = $0
            sub(/^[[:space:]]*Name:[[:space:]]*/, "", line)
            if (line == target) found = 1
        }
        found && /^[[:space:]]*Description:[[:space:]]*/ {
            line = $0
            sub(/^[[:space:]]*Description:[[:space:]]*/, "", line)
            desc = line
        }
        END { if (found && desc != "") print desc }
    ')

    printf '%s' "${desc:-$sink}"
}

emit() {
    local mute volume icon class device

    mute=$(pactl get-sink-mute @DEFAULT_SINK@ 2>/dev/null | awk '{ print $2 }')
    volume=$(pactl get-sink-volume @DEFAULT_SINK@ 2>/dev/null |
        grep -o '[0-9]\+%' | head -n 1 | tr -d '%')
    volume="${volume:-0}"
    device=$(sink_description)

    if [ "${mute:-no}" = "yes" ]; then
        icon="󰖀"
        class="muted"
    elif [ "$volume" -le 0 ]; then
        icon="󰖁"
        class=""
    elif [ "$volume" -le 40 ]; then
        icon="󰕽"
        class=""
    elif [ "$volume" -le 70 ]; then
        icon="󰕿"
        class=""
    else
        icon="󰕾"
        class=""
    fi

    printf '{"volume":%d,"muted":%s,"icon":"%s","class":"%s","device":"%s"}\n' \
        "$volume" \
        "$([ "${mute:-no}" = "yes" ] && echo true || echo false)" \
        "$icon" "$class" "$(json_escape "$device")"
}

emit

pactl subscribe 2>/dev/null | while read -r event; do
    case "$event" in
        *" on sink "* | *" on server "*) emit ;;
    esac
done
