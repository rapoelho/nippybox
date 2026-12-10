#!/usr/bin/env bash
# Estado das travas do teclado (Caps Lock e Num Lock) para a barra do eww.
set -u

mask=$(xset q 2>/dev/null | grep -o 'LED mask:  [0-9a-fA-F]*' | awk '{ print $3 }')
mask=$((16#${mask:-0}))

caps=false
num=false
(( mask & 1 )) && caps=true
(( mask & 2 )) && num=true

printf '{"caps":%s,"num":%s}\n' "$caps" "$num"
