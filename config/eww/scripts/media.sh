#!/usr/bin/env bash
# Estado do player de mídia (MPRIS) em JSON para o eww.
set -u

STATE_FILE="${XDG_RUNTIME_DIR:-/tmp}/eww-media-player"

json_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

# Players MPRIS ativos (ignora o proxy playerctld)
mapfile -t players < <(playerctl -l 2>/dev/null | grep -v '^playerctld$' || true)

if [ "${#players[@]}" -eq 0 ]; then
    printf '{"active":false,"player":"","player_label":"","players":[],"can_switch":false,"title":"","artist":"","album":"","status":"Stopped","status_label":"Stopped","bar_icon":"\xef\xa2\x89","control_icon":"\xef\x81\x8b","prev_icon":"\xef\xa6\xad","next_icon":"\xef\xa6\xac","class":"stopped"}\n'
    exit 0
fi

# Player salvo (se ainda existir); senão o primeiro disponível
sel=""
[ -f "$STATE_FILE" ] && sel=$(<"$STATE_FILE")
valid=false
for p in "${players[@]}"; do
    [ "$p" = "$sel" ] && valid=true
done
$valid || sel="${players[0]}"

status=$(playerctl -p "$sel" status 2>/dev/null || true)
title=$(playerctl -p "$sel" metadata --format '{{title}}' 2>/dev/null | tr -d '\n' || true)
artist=$(playerctl -p "$sel" metadata --format '{{artist}}' 2>/dev/null | tr -d '\n' || true)
album=$(playerctl -p "$sel" metadata --format '{{album}}' 2>/dev/null | tr -d '\n' || true)

case "$status" in
    Playing)
        class="playing"
        status_label="Playing"
        control_icon=$'\xef\x81\x8c' # pause (U+F04C)
        ;;
    Paused)
        class="paused"
        status_label="Paused"
        control_icon=$'\xef\x81\x8b' # play (U+F04B)
        ;;
    *)
        class="stopped"
        status_label="Stopped"
        control_icon=$'\xef\x81\x8b' # play (U+F04B)
        ;;
esac

bar_icon=$'\xef\xa2\x86' # music-note (U+F886)
prev_icon=$'\xef\xa6\xad' # skip-previous (U+F9AD)
next_icon=$'\xef\xa6\xac' # skip-next (U+F9AC)
can_switch=false
[ "${#players[@]}" -gt 1 ] && can_switch=true

players_json=""
players_sep=""
for p in "${players[@]}"; do
    players_json+="${players_sep}\"$(json_escape "$p")\""
    players_sep=","
done

player_label="${sel^}"

printf '{"active":true,"player":"%s","player_label":"%s","players":[%s],"can_switch":%s,"title":"%s","artist":"%s","album":"%s","status":"%s","status_label":"%s","bar_icon":"%s","control_icon":"%s","prev_icon":"%s","next_icon":"%s","class":"%s"}\n' \
    "$(json_escape "$sel")" \
    "$(json_escape "$player_label")" \
    "$players_json" \
    "$can_switch" \
    "$(json_escape "$title")" \
    "$(json_escape "$artist")" \
    "$(json_escape "$album")" \
    "$status" \
    "$status_label" \
    "$bar_icon" \
    "$control_icon" \
    "$prev_icon" \
    "$next_icon" \
    "$class"
