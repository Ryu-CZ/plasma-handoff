#!/usr/bin/env bash
# Greeter gates run without a graphical session or a host D-Bus connection.
set -euo pipefail
gate=${1:?kwin or wallpaper}
bundle=${2:?greeter bundle}
tmp=$(mktemp -d "${3:?test runtime directory}/greeter.XXXXXX")
group=

cleanup() {
    if [[ -n $group ]] && kill -TERM -- "-$group" 2>/dev/null; then
        for _ in {1..10}; do
            pgrep -g "$group" >/dev/null || break
            sleep 0.2
        done
        kill -KILL -- "-$group" 2>/dev/null || :
    fi
    rm -rf -- "${tmp:?}"
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

run_grouped() {
    timeout -k 3 "$@" &
    group=$!
    wait "$group"
}

mkdir -m 700 "$tmp"/{runtime,config,cache,data,state}
export HOME=$tmp XDG_RUNTIME_DIR=$tmp/runtime XDG_CONFIG_HOME=$tmp/config
export XDG_CACHE_HOME=$tmp/cache XDG_DATA_HOME=$tmp/data XDG_STATE_HOME=$tmp/state
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=$tmp/no-system-bus
export LD_LIBRARY_PATH=$bundle QT_NO_XDG_DESKTOP_PORTAL=1 QT_FORCE_STDERR_LOGGING=1
unset DISPLAY WAYLAND_DISPLAY WAYLAND_SOCKET SESSION_MANAGER

case $gate in
    kwin)
        printf 'P3\n2 2\n255\n32 64 96 96 64 32\n32 64 96 96 64 32\n' >"$tmp/backdrop.ppm"
        printf '#!/bin/sh\nsleep 2\n' >"$tmp/session"
        chmod +x "$tmp/session"
        export KWIN_LOGIN_VM_WALLPAPER=$tmp/backdrop.ppm
        run_grouped 30 dbus-run-session -- "$bundle/kwin_wayland" --virtual --socket ph-greeter \
            --width 640 --height 480 --no-lockscreen --no-global-shortcuts --no-kactivities \
            --exit-with-session "$tmp/session" >"$tmp/kwin.log" 2>&1 || { cat "$tmp/kwin.log"; exit 1; }
        cat "$tmp/kwin.log"
        grep -Fq 'logout-holder backdrop: first paint' "$tmp/kwin.log" || {
            echo 'greeter KWin did not log the first backdrop paint' >&2
            exit 1
        }
        ;;
    wallpaper)
        # The app has no help/version mode. It registers this name after Qt
        # startup and creating its wallpaper windows, before entering app.exec().
        export QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software
        run_grouped 20 dbus-run-session -- bash -ec '
            "$1" &
            wallpaper=$!
            gdbus wait --session --timeout 10 org.kde.plasma.wallpaper
            kill -0 "$wallpaper"
        ' greeter-wallpaper "$bundle/plasma-login-wallpaper"
        ;;
    *) echo "unknown greeter gate: $gate" >&2; exit 2 ;;
esac
