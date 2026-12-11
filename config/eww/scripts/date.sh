#!/usr/bin/env bash
# Data atual em JSON para o cabeçalho destacado do calendário.
set -u

weekdays=(Sunday Monday Tuesday Wednesday Thursday Friday Saturday)
months=(January February March April May June July August September October November December)

read -r day month year dow < <(date '+%-d %-m %Y %w')

wd="${weekdays[$dow]}"
wd="${wd^}"
mo="${months[$((month - 1))]}"
mo="${mo^}"

printf '{"day":"%02d","weekday":"%s","month":"%s","year":"%s"}\n' \
    "$day" "$wd" "$mo" "$year"
