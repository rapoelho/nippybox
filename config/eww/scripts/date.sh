#!/usr/bin/env bash
# Data atual em JSON para o cabeçalho destacado do calendário.
set -u

weekdays=(domingo segunda-feira terça-feira quarta-feira quinta-feira sexta-feira sábado)
months=(janeiro fevereiro março abril maio junho julho agosto setembro outubro novembro dezembro)

read -r day month year dow < <(date '+%-d %-m %Y %w')

wd="${weekdays[$dow]}"
wd="${wd^}"
mo="${months[$((month - 1))]}"
mo="${mo^}"

printf '{"day":"%02d","weekday":"%s","month":"%s","year":"%s"}\n' \
    "$day" "$wd" "$mo" "$year"
