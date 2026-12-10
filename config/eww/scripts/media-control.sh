#!/usr/bin/env bash
# Ações de mídia do eww: previous, play-pause, next e cycle-player.
set -u

STATE_FILE="${XDG_RUNTIME_DIR:-/tmp}/eww-media-player"
action="${1:-}"

mapfile -t players < <(playerctl -l 2>/dev/null | grep -v '^playerctld$' || true)

if [ "${#players[@]}" -eq 0 ]; then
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

case "$action" in
    previous)
        playerctl -p "$sel" previous
        ;;
    play-pause)
        playerctl -p "$sel" play-pause
        ;;
    next)
        playerctl -p "$sel" next
        ;;
    cycle-player)
        idx=0
        for i in "${!players[@]}"; do
            [ "${players[$i]}" = "$sel" ] && idx=$i
        done
        next_idx=$(( (idx + 1) % ${#players[@]} ))
        (umask 077; printf '%s' "${players[$next_idx]}" > "$STATE_FILE")
        ;;
    *)
        printf 'Uso: %s {previous|play-pause|next|cycle-player}\n' "$0" >&2
        exit 1
        ;;
esac
