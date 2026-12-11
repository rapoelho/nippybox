#!/usr/bin/env bash
# Tooltip personalizado da barra do eww, alinhado verticalmente ao widget.
# Uso: bar-tooltip.sh <network|audio|battery|clock|media|caps|num|text> [texto]
#      bar-tooltip.sh hide
set -u

action="${1:-hide}"

if [ "$action" = "hide" ]; then
    eww close bar-tooltip 2>/dev/null || true
    exit 0
fi

case "$action" in
    network)
        # Consulta direta: a variavel "network" do eww pode estar inativa
        # enquanto o pop-up correspondente esta fechado.
        text=$("$HOME/.config/eww/scripts/network.sh" 2>/dev/null | python3 -c '
import json, sys
state = json.load(sys.stdin)["state"]
label = state.get("label") or ""
if state.get("connected") and label:
    print("Connected to " + label)
elif state.get("connected"):
    print("Connected")
else:
    print("Disconnected")
' 2>/dev/null)
        ;;
    audio)
        text=$(eww get system 2>/dev/null | python3 -c '
import json, sys
audio = json.load(sys.stdin)["audio"]
device = audio.get("device") or "Audio output"
volume = audio.get("volume", 0)
muted = " (muted)" if audio.get("muted") else ""
print(f"{device} · Volume {volume}%{muted}")
' 2>/dev/null)
        ;;
    battery)
        text=$(eww get system 2>/dev/null | python3 -c '
import json, sys
display = json.load(sys.stdin)["battery"]["display"]
state = display.get("state", "")
remaining = display.get("time", "--")
if state == "Discharging":
    print("Time remaining: " + remaining)
elif state == "Charging":
    print("Charging: " + remaining)
else:
    print(state)
' 2>/dev/null)
        ;;
    clock)
        # Consulta direta, em ingles: "calendar_date" so e avaliada com o
        # pop-up aberto e o date.sh segue o locale do sistema (pt_BR).
        text=$(LC_TIME=C date '+%A, %B %-d, %Y' 2>/dev/null)
        ;;
    media)
        text=$(eww get media 2>/dev/null | python3 -c '
import json, sys
media = json.load(sys.stdin)
print(media.get("title") or "No media playing")
' 2>/dev/null)
        ;;
    caps)
        text=$(eww get system 2>/dev/null | python3 -c '
import json, sys
caps = json.load(sys.stdin)["keyboard"]["caps"]
print("Caps Lock on" if caps else "Caps Lock off")
' 2>/dev/null)
        ;;
    num)
        text=$(eww get system 2>/dev/null | python3 -c '
import json, sys
num = json.load(sys.stdin)["keyboard"]["num"]
print("Num Lock on" if num else "Num Lock off")
' 2>/dev/null)
        ;;
    text)
        text="${2:-}"
        ;;
    *)
        exit 0
        ;;
esac

[ -n "${text:-}" ] || exit 0

# Altura fixa da janela do tooltip, definida em eww.yuck.
tooltip_h=32

# Posicao vertical: centro do widget sob o cursor.
eval "$(xdotool getmouselocation --shell)"
target_y=$((Y - tooltip_h / 2))

if [ "$target_y" -lt 0 ]; then
    target_y=0
fi

screen_h=$(xdotool getdisplaygeometry | awk '{ print $2 }')
max_y=$((screen_h - tooltip_h))
if [ "$target_y" -gt "$max_y" ]; then
    target_y=$max_y
fi

eww update "bar_tooltip_text=$text" >/dev/null 2>&1 || true
# A janela e uma dock: o eww reaplica a geometria a cada configure, entao a
# posicao precisa ser passada no momento da abertura (--pos XxY).
eww open bar-tooltip --pos "56x${target_y}" >/dev/null 2>&1 || true
