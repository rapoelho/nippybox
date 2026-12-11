#!/bin/env bash

# Settings
nippy-settings-daemon &

# Wallpaper
bash $HOME/.fehbg &

## Mate Polkit
/usr/libexec/polkit-mate-authentication-agent-1 &
/usr/libexec/gvfsd &

if [ -z "$XDG_RUNTIME_DIR" ]; then
	export XDG_RUNTIME_DIR=/run/user/$(id -u)
fi

# Pipewire
pipewire &

## Panel
nippy-panel start &

## Clippy
nippy-clippy-daemon &

## Thunar
thunar --daemon &

## Keyboard/Mouse Configs
nippy-session &

## Compositor
nippy-compositor start &

## Exposé
skippy-xd --start-daemon &

## Conky
(sleep 10; conky) &
