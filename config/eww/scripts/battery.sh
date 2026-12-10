#!/usr/bin/env bash
# Estado das baterias e do brilho em JSON para o pop-up do eww.
set -u

json_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

format_time() {
    local raw="$1"
    if [ -z "$raw" ]; then
        printf '%s' "--"
        return
    fi

    printf '%s' "$raw" | awk '
        {
            value = $1 + 0
            if ($0 ~ /hour/) {
                hours = int(value)
                minutes = int((value - hours) * 60 + 0.5)
                if (minutes >= 60) { hours++; minutes = 0 }
                if (hours > 0 && minutes > 0) printf "%dh %02dmin", hours, minutes
                else if (hours > 0) printf "%dh", hours
                else printf "%dmin", minutes
            } else if ($0 ~ /minute/) {
                printf "%dmin", int(value + 0.5)
            } else {
                printf "--"
            }
        }'
}

format_rate() {
    local raw="$1"
    if [ -z "$raw" ]; then
        printf '%s' "--"
        return
    fi

    printf '%s' "$raw" | awk '{ printf "%.2f W", $1 }'
}

translate_state() {
    case "${1:-unknown}" in
        charging) echo "Carregando" ;;
        discharging) echo "Descarregando" ;;
        fully-charged) echo "Cheia" ;;
        pending-charge) echo "Aguardando carga" ;;
        "Not charging" | not-charging) echo "Não carregando" ;;
        unknown | "") echo "Desconhecido" ;;
        *) echo "$1" ;;
    esac
}

battery_visual() {
    local pct="$1"
    local state="$2"

    case "$state" in
        charging)
            BAT_ICON="󰂄"
            BAT_CLASS="charging"
            return
            ;;
        fully-charged)
            BAT_ICON="󰂂"
            BAT_CLASS="good"
            return
            ;;
    esac

    if [ "$pct" -le 10 ]; then
        BAT_ICON="󰂃"
        BAT_CLASS="critical"
    elif [ "$pct" -le 25 ]; then
        BAT_ICON="󰁻"
        BAT_CLASS="low"
    elif [ "$pct" -le 45 ]; then
        BAT_ICON="󰁽"
        BAT_CLASS="good"
    elif [ "$pct" -le 65 ]; then
        BAT_ICON="󰁿"
        BAT_CLASS="good"
    elif [ "$pct" -le 85 ]; then
        BAT_ICON="󰂁"
        BAT_CLASS="good"
    else
        BAT_ICON="󰂂"
        BAT_CLASS="good"
    fi
}

# ---------------------------- Resumo ----------------------------

display_present=false
display_pct=0
display_state_raw="unknown"
display_time_raw=""
display_rate_raw=""
display_icon="󰂎"
display_class=""

display_info=$(upower -i /org/freedesktop/UPower/devices/DisplayDevice 2>/dev/null || true)

if [ -n "$display_info" ] && grep -q 'present:[[:space:]]*yes' <<<"$display_info"; then
    display_present=true
    display_pct=$(awk -F: '/percentage:/ {
        gsub(/%/, "", $2); gsub(/ /, "", $2); printf "%d", $2; exit
    }' <<<"$display_info")
    display_state_raw=$(awk -F: '/state:/ {
        gsub(/^[ \t]+/, "", $2); print $2; exit
    }' <<<"$display_info")
    display_time_raw=$(awk -F': ' '/time to (empty|full):/ { print $2; exit }' <<<"$display_info")
    display_rate_raw=$(awk -F': ' '/energy-rate:/ { print $2; exit }' <<<"$display_info")
    display_pct="${display_pct:-0}"
    battery_visual "$display_pct" "${display_state_raw:-unknown}"
    display_icon="$BAT_ICON"
    display_class="$BAT_CLASS"
fi

# --------------------------- Baterias ---------------------------

batteries_json=""
batteries_sep=""

while IFS= read -r device; do
    case "$device" in
        *"/battery_BAT"*) ;;
        *) continue ;;
    esac

    info=$(upower -i "$device" 2>/dev/null || true)
    [ -n "$info" ] || continue

    name=$(awk -F: '/native-path:/ { gsub(/^[ \t]+/, "", $2); print $2; exit }' <<<"$info")
    model=$(awk -F: '/model:/ { gsub(/^[ \t]+/, "", $2); print $2; exit }' <<<"$info")
    pct=$(awk -F: '/percentage:/ {
        gsub(/%/, "", $2); gsub(/ /, "", $2); printf "%d", $2; exit
    }' <<<"$info")
    state_raw=$(awk -F: '/state:/ { gsub(/^[ \t]+/, "", $2); print $2; exit }' <<<"$info")
    time_raw=$(awk -F': ' '/time to (empty|full):/ { print $2; exit }' <<<"$info")
    rate_raw=$(awk -F': ' '/energy-rate:/ { print $2; exit }' <<<"$info")

    pct="${pct:-0}"
    state_raw="${state_raw:-unknown}"
    battery_visual "$pct" "$state_raw"

    batteries_json+="${batteries_sep}{\"name\":\"$(json_escape "${name:-Bateria}")\",\"model\":\"$(json_escape "${model:-}")\",\"percent\":${pct},\"state\":\"$(json_escape "$(translate_state "$state_raw")")\",\"time\":\"$(json_escape "$(format_time "$time_raw")")\",\"rate\":\"$(json_escape "$(format_rate "$rate_raw")")\",\"icon\":\"$BAT_ICON\",\"class\":\"$BAT_CLASS\"}"
    batteries_sep=","
done < <(upower -e 2>/dev/null || true)

# ---------------------------- Brilho ----------------------------

brightness_pct=$(brightnessctl -m 2>/dev/null | head -n 1 | cut -d, -f4 | tr -d '%')
brightness_pct="${brightness_pct:-0}"

printf '{"present":%s,"display":{"percent":%d,"state":"%s","time":"%s","rate":"%s","icon":"%s","class":"%s"},"batteries":[%s],"brightness":{"percent":%d}}\n' \
    "$display_present" \
    "$display_pct" \
    "$(json_escape "$(translate_state "$display_state_raw")")" \
    "$(json_escape "$(format_time "$display_time_raw")")" \
    "$(json_escape "$(format_rate "$display_rate_raw")")" \
    "$display_icon" "$display_class" \
    "$batteries_json" \
    "$brightness_pct"
