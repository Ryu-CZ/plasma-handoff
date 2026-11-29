#!/usr/bin/env bash
set -eu

if [[ $# != 2 ]]; then
    echo "Usage: $0 <KWin build bin directory> <patched plasmashell binary>" >&2
    exit 2
fi
kwin_bin=$(realpath -- "$1")
export KWIN_EXPERIMENTAL_LOCK_WALLPAPER_SHELL
KWIN_EXPERIMENTAL_LOCK_WALLPAPER_SHELL=$(realpath -- "$2")
test -x "$kwin_bin/kwin_wayland"
test -x "$kwin_bin/testLockScreen"
test -x "$KWIN_EXPERIMENTAL_LOCK_WALLPAPER_SHELL"

backend=(--virtual)
export LOCK_TEST_OUTPUT_PREFIX=Virtual
if [[ "${LOCK_TEST_NESTED:-0}" == 1 ]]; then
    if [[ "${LOCK_TEST_PRIVATE:-0}" == 1 ]]; then
        echo 'The private Plasma publisher test is virtual-only' >&2
        exit 2
    fi
    parent=${WAYLAND_DISPLAY:?Start the nested test from a Wayland session}
    [[ "$parent" = /* ]] || parent="${XDG_RUNTIME_DIR:?}/$parent"
    test -S "$parent"
    backend=(--wayland-display "$parent")
    LOCK_TEST_OUTPUT_PREFIX=WL
fi

if [[ -n "${LOCK_TEST_SHELL_PACKAGE:-}" ]]; then
    if [[ "${LOCK_TEST_PRIVATE:-0}" == 1 ]]; then
        echo 'The custom shell package is only supported in the smoke test' >&2
        exit 2
    fi
    LOCK_TEST_SHELL_PACKAGE=$(realpath -- "$LOCK_TEST_SHELL_PACKAGE")
    test -r "$LOCK_TEST_SHELL_PACKAGE/metadata.json"
    test -r "$LOCK_TEST_SHELL_PACKAGE/contents/lockscreen/LockScreen.qml"
fi

# Run one test command under timeout, which puts it in its own process group.
# Afterwards kill whatever that group left running (greeter, plasmashell,
# activated services), so leftovers cannot load the next run or keep writing
# into $tmp while it is removed.
group=
stop_group() {
    [[ -n $group ]] || return 0
    local names
    names=$(pgrep -l -g "$group" | awk '{print $2}' | tr '\n' ' ')
    if [[ -n $names ]]; then
        echo "Stopping leftover test processes: ${names% }" >&2
        kill -TERM -- "-$group" 2>/dev/null || :
        for _ in {1..10}; do pgrep -g "$group" >/dev/null || break; sleep 0.2; done
        kill -KILL -- "-$group" 2>/dev/null || :
        for _ in {1..10}; do pgrep -g "$group" >/dev/null || break; sleep 0.2; done
    fi
    group=
}
run_grouped() {
    local status=0
    timeout -k 3 "$@" &
    group=$!
    wait "$group" || status=$?
    stop_group
    return "$status"
}

tmp=$(mktemp -d)
trap 'stop_group; rm -rf -- "$tmp"' EXIT
# An outer timeout signals only its own process group; clean up ours too.
trap 'exit 143' TERM
trap 'exit 130' INT
mkdir -m 700 "$tmp"/{runtime,config,cache,data,state,services}
export HOME="$tmp" XDG_RUNTIME_DIR="$tmp/runtime" XDG_CONFIG_HOME="$tmp/config"
export XDG_CACHE_HOME="$tmp/cache" XDG_DATA_HOME="$tmp/data" XDG_STATE_HOME="$tmp/state"
export DBUS_SYSTEM_BUS_ADDRESS="unix:path=$tmp/no-system-bus" XDG_CURRENT_DESKTOP=KDE
export QT_NO_XDG_DESKTOP_PORTAL=1 QT_FORCE_STDERR_LOGGING=1
unset WAYLAND_DISPLAY WAYLAND_SOCKET DISPLAY SESSION_MANAGER
ulimit -c 0

# Use a known non-black background, or an image to exercise asynchronous loading.
if [[ -n "${LOCK_TEST_WALLPAPER_IMAGE:-}" ]]; then
    image=$(realpath -- "$LOCK_TEST_WALLPAPER_IMAGE")
    test -r "$image"
    kwriteconfig6 --file kscreenlockerrc --group Greeter --key WallpaperPlugin org.kde.image
    kwriteconfig6 --file kscreenlockerrc --group Greeter --group Wallpaper --group org.kde.image --group General --key Image "file://$image"
else
    kwriteconfig6 --file kscreenlockerrc --group Greeter --key WallpaperPlugin org.kde.color
    kwriteconfig6 --file kscreenlockerrc --group Greeter --group Wallpaper --group org.kde.color --group General --key Color 111,58,130
fi
# Allow only the service Plasma needs to load its desktop in the transport test.
cp /usr/share/dbus-1/services/org.kde.ActivityManager.service "$tmp/services/"
printf '%s\n' '<busconfig><type>session</type><listen>unix:tmpdir=/tmp</listen>' \
    "<servicedir>$tmp/services</servicedir>" \
    '<policy context="default"><allow send_destination="*"/><allow receive_sender="*"/><allow own="*"/></policy></busconfig>' >"$tmp/dbus.conf"

if [[ "${LOCK_TEST_PRIVATE:-0}" == 1 ]]; then
    # Each scenario exits its own compositor while still locked.
    for scenario in handoff mixed-scale late-grant desktop-grant revoke disconnect managed-denied; do
        echo "Private wallpaper scenario: $scenario"
        session="$tmp/$scenario"
        mkdir -p -m 700 "$session"/{runtime,config,cache,data,state}
        cp "$XDG_CONFIG_HOME/kscreenlockerrc" "$session/config/"
        managed=0
        [[ $scenario != managed-denied ]] || managed=1
        startup_export=0
        if [[ $scenario == handoff ]]; then
            startup_export=1
            touch "$session/scenario-start"
        fi
        KWIN_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER="$managed" \
        PLASMA_HANDOFF_STARTUP_EXPORT="$startup_export" \
        HOME="$session" XDG_RUNTIME_DIR="$session/runtime" XDG_CONFIG_HOME="$session/config" \
            XDG_CACHE_HOME="$session/cache" XDG_DATA_HOME="$session/data" XDG_STATE_HOME="$session/state" \
            QT_QPA_PLATFORM=offscreen run_grouped 45 dbus-run-session --config-file="$tmp/dbus.conf" -- \
            env -u KWIN_EXPERIMENTAL_LOCK_WALLPAPER_SHELL -u PLASMA_EXPERIMENTAL_LOCK_WALLPAPER -u KWIN_LOCK_TEST_CAPTURE_DIR \
            LOCK_TEST_PRIVATE_PLASMASHELL="$KWIN_EXPERIMENTAL_LOCK_WALLPAPER_SHELL" \
            LOCK_TEST_PRIVATE_SCENARIO="$scenario" \
            "$kwin_bin/testLockScreen" testPlasmaWallpaperProducer
        if [[ $scenario == handoff ]]; then
            startup=$session/state/plasma-handoff/startup-$LOCK_TEST_OUTPUT_PREFIX-0.jpg
            if [[ ! -f $startup ]]; then
                echo "handoff: startup wallpaper export is missing: $startup" >&2
                exit 1
            fi
            if [[ $startup -ot $session/scenario-start ]]; then
                echo "handoff: startup wallpaper export predates the scenario: $startup" >&2
                exit 1
            fi
            if [[ $(od -An -N3 -tx1 -- "$startup" | tr -d '[:space:]') != ffd8ff ]]; then
                echo "handoff: startup wallpaper export is not a JPEG: $startup" >&2
                exit 1
            fi
        fi
    done
    exit
fi

run_grouped 25 dbus-run-session -- env -u KWIN_EXPERIMENTAL_LOCK_WALLPAPER_SHELL \
    "$kwin_bin/testLockScreen" testWallpaperHandoff testWallpaperInvalidatedOnResize \
    testPrivateWallpaperProducer testKeyboard testStackingOrder

if [[ -n "${LOCK_TEST_SHELL_PACKAGE:-}" ]]; then
    staged="$XDG_DATA_HOME/plasma/shells/org.kde.plasma.desktop"
    mkdir -p "$(dirname "$staged")"
    cp -a -- "$LOCK_TEST_SHELL_PACKAGE" "$staged"
    export LOCK_TEST_SHELL_PACKAGE QML_IMPORT_TRACE=1
fi

export PLASMA_EXPERIMENTAL_LOCK_WALLPAPER=1 QT_LOGGING_RULES='kwin_core.debug=true'
export HANDOFF_LOG="$tmp/kwin.log"
cat >"$tmp/session" <<'EOF'
#!/usr/bin/env bash
set -eu
test "${WAYLAND_DISPLAY##*/}" = lock-wallpaper-smoke
QT_QPA_PLATFORM=offscreen dbus-update-activation-environment QT_QPA_PLATFORM
QT_QPA_PLATFORM=wayland "$KWIN_EXPERIMENTAL_LOCK_WALLPAPER_SHELL" --no-respawn &
shell=$!
trap 'kill "$shell" 2>/dev/null || :; wait "$shell" || :' EXIT

for ((i=0; i<50; i++)); do
    if grep -Fq "Cached experimental lock wallpaper for \"$LOCK_TEST_OUTPUT_PREFIX-0\"" "$HANDOFF_LOG" &&
       grep -Fq "Cached experimental lock wallpaper for \"$LOCK_TEST_OUTPUT_PREFIX-1\"" "$HANDOFF_LOG"; then
        # A different bus owner must not be able to invalidate the cache.
        gdbus call --session --dest org.kde.KWin --object-path /KWin \
            --method org.kde.KWin.setExperimentalLockWallpaper "$LOCK_TEST_OUTPUT_PREFIX-0" 0 0 '[]'
        grep -Fq 'Ignoring lock wallpaper from a different D-Bus owner' "$HANDOFF_LOG"
        if [[ "${LOCK_TEST_NESTED:-0}" == 1 || -n "${LOCK_TEST_SHELL_PACKAGE:-}" ]]; then
            # This name resolves on the private bus, never on the host bus.
            saver=(gdbus call --session --dest org.freedesktop.ScreenSaver
                --object-path /org/freedesktop/ScreenSaver)
            sleep 2
            "${saver[@]}" --method org.freedesktop.ScreenSaver.Lock
            test "$("${saver[@]}" --method org.freedesktop.ScreenSaver.GetActive)" = '(true,)'
            echo 'Nested locker is active'
            # Leave time to observe the greeter without entering credentials.
            if [[ -n "${LOCK_TEST_SHELL_PACKAGE:-}" ]]; then
                sleep 10
            else
                sleep 4
            fi
            test "$("${saver[@]}" --method org.freedesktop.ScreenSaver.GetActive)" = '(true,)'
        fi
        touch "$HOME/transport-passed"
        exit 0
    fi
    sleep 0.2
done
exit 1
EOF
chmod +x "$tmp/session"

run_grouped 30 dbus-run-session --config-file="$tmp/dbus.conf" -- "$kwin_bin/kwin_wayland" \
    "${backend[@]}" --socket lock-wallpaper-smoke --width 800 --height 600 --output-count 2 \
    --no-kactivities --exit-with-session "$tmp/session" >"$HANDOFF_LOG" 2>&1 || {
    tail -45 "$HANDOFF_LOG" >&2
    exit 1
}
if [[ ! -f "$tmp/transport-passed" ]]; then
    tail -45 "$HANDOFF_LOG" >&2
    exit 1
fi
if [[ -n "${LOCK_TEST_SHELL_PACKAGE:-}" ]]; then
    if ! grep -Fq "$staged/contents/lockscreen/LockScreenUi.qml" "$HANDOFF_LOG"; then
        echo 'Greeter did not load the staged LockScreenUi.qml' >&2
        exit 1
    fi
    echo 'Greeter resolved the staged LockScreenUi.qml'
fi
grep -E 'Cached experimental lock wallpaper|Ignoring lock wallpaper from a different D-Bus owner|Nested locker is active' "$HANDOFF_LOG"
