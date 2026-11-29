#!/usr/bin/env bash
# Self-tests for bin/plasma-handoff: maint decisions, staging, switching,
# rollback, garbage collection, notifications, linkage marks, greeter check
# and health. Build and test steps are faked (tests/maint-hooks.sh); the real
# pipeline is exercised separately (see INSTALL.md, "End-to-end run").
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

tool=$repo/bin/plasma-handoff
fake_lib=$(readlink -f /usr/lib/libz.so.1)

setup() {
    W=$T/$1
    mkdir -p "$W"/{opt,state,config,local,units,runtime,work,power/AC,root/usr/bin,bin,fake,data/config}
    export PH_TEST=1 PH_NO_NICE=1 PH_OPT=$W/opt PH_STATE=$W/state PH_CONFIG=$W/config
    export PH_PACMAN_LOCAL=$W/local PH_PACMAN_LOCK=$W/db.lck PH_UNIT_DIR=$W/units
    export PH_RUNTIME=$W/runtime PH_WORK=$W/work PH_HOLDER=$W/holder PH_POWER=$W/power
    export PH_PACMAN=$W/bin/pacman PH_NOTIFY=$W/bin/notify-send PH_SYSTEMCTL=$W/bin/systemctl
    export PH_STOCK_PREFIX=$W/root PH_HOOKS=$repo/tests/maint-hooks.sh FAKE_DIR=$W/fake
    export PH_CCACHE=$W/no-ccache
    export PLASMA_HANDOFF_DATA=$W/data FAKE_LIB=$fake_lib FAKE_PLASMASHELL=/usr/bin/true
    echo Mains >"$W/power/AC/type"
    echo 1 >"$W/power/AC/online"
    cp "$repo"/config/* "$PLASMA_HANDOFF_DATA/config/"
    ln -s "$repo/tests" "$PLASMA_HANDOFF_DATA/tests"
    cp -a "$repo/patches" "$PLASMA_HANDOFF_DATA/"
    {
        echo "FIXED_GATE+=(qt6-base)"
        printf 'WALLPAPER_SEED=%q\n' "$W/seed.jpg"
    } >>"$PLASMA_HANDOFF_DATA/config/stack.conf"
    echo jpg >"$W/seed.jpg"
    for p in "kwin 6.8.3-3.1" "plasma-workspace 6.8.3-1.1" "kscreenlocker 6.8.3-1.1" \
        "qt6-wayland 6.12.1-1.1" "libplasma 6.8.3-1.1" "qt6-base 6.12.1-1.1" "glibc 2.42-1" "zlib 1.3.1-2"; do
        fake_pkg "$W/local" $p
    done
    # pacman -Qo: map files to packages by name.
    cat >"$W/bin/pacman" <<'EOF'
#!/bin/sh
[ "$1" = -Qo ] || exit 1
shift
rc=0
for f in "$@"; do
    case $f in
    *libQt6*) echo "$f is owned by qt6-base 6.12.1-1.1" ;;
    *libc.so* | *ld-linux* | *libm.so*) echo "$f is owned by glibc 2.42-1" ;;
    *libz.so*) echo "$f is owned by zlib 1.3.1-2" ;;
    *) echo "error: No package owns $f" >&2; rc=1 ;;
    esac
done
exit $rc
EOF
    cat >"$W/bin/notify-send" <<EOF
#!/bin/sh
shift 4 2>/dev/null
printf '%s\n' "\$*" >>"$W/notifications"
EOF
    cat >"$W/bin/systemctl" <<'EOF'
#!/bin/sh
# Usage as plasma-handoff calls it: systemctl --user show -p <Prop> --value <unit>
prop=$4 unit=$6
case $unit in plasma-kwin_wayland.service) r=KWIN ;; *) r=SHELL ;; esac
eval "echo \${FAKE_${r}_$prop:-}"
EOF
    chmod +x "$W"/bin/*
    : >"$W/notifications"
}

ph() {
    bash "$tool" "$@" 2>&1
}

guard_says() {
    PH_GUARD_DRY_RUN=1 sh "$repo/bin/guard" "$1" 2>/dev/null
}

notes() { cat "$W/notifications"; }
note_count() { grep -c . "$W/notifications" || true; }
set_pkg() {
    rm -rf "$W/local/$1"-[0-9]*
    fake_pkg "$W/local" "$1" "$2"
}
cur() { readlink "$W/opt/current"; }
prev() { readlink "$W/opt/previous" 2>/dev/null; }

# ---------------------------------------------------------------- tests

t first-build
setup first
out=$(ph maint)
expect_contains "$out" "maint: installed"
b=$W/opt/$(cur)
[[ -d $b ]] && ok || bad "no current build"
expect_contains "$(cat "$b/STAMP")" "qt6-base-6.12.1-1.1"
expect_contains "$(cat "$b/STAMP")" "kwin-6.8.3-3.1"
expect_not_contains "$(cat "$b/STAMP")" "glibc"
expect_contains "$(cat "$b/CLOSURE")" "glibc-2.42-1"
expect_contains "$(cat "$b/ENV")" "KWIN_LOGIN_VM_WALLPAPER=@BUILD@/wallpaper.jpg"
[[ -r $b/wallpaper.jpg ]] && ok || bad "wallpaper not staged"
expect_eq "$(cat "$b/LAYOUT")" rpath
[[ -r $b/share/plasma/wallpapers/org.kde.image/contents/ui/main.qml ]] && ok || bad "wallpaper QML not staged"
(cd "$b" && sha256sum --quiet -c MANIFEST) && ok || bad "MANIFEST does not verify"
[[ ! -w $b && ! -w $b/bin/plasmashell ]] && ok || bad "build is writable"
expect_contains "$(cat "$b/INPUTS")" "component fake kwin 6.8.3-3.1"
expect_eq "$(guard_says kwin)" "patched: $b"
expect_contains "$(notes)" "Tested build"
[[ -z $(prev) ]] && ok || bad "previous set on first build"
ls "$W/opt/builds" | grep -q '\.tmp$' && bad "tmp left" || ok

t up-to-date
out=$(ph maint)
expect_contains "$out" "up to date"
expect_eq "$(note_count)" 1
expect_eq "$(ls "$W/opt/builds" | wc -l)" 1

t status
out=$(ph status)
expect_contains "$out" "next login, kwin: patched: $b"
expect_contains "$out" "packages: match"

t qt-update
first=$(cur)
set_pkg qt6-base 6.12.2-1
expect_contains "$(guard_says kwin)" "stock: package changed since build"
out=$(ph status)
expect_contains "$out" "qt6-base 6.12.1-1.1 -> 6.12.2-1"
sleep 1
out=$(ph maint)
expect_contains "$out" "maint: installed"
expect_contains "$(notes)" "Package update detected (qt6-base 6.12.1-1.1 -> 6.12.2-1)"
expect_eq "$(prev)" "$first"
[[ $(cur) != "$first" ]] && ok || bad "current not switched"
expect_eq "$(guard_says kwin)" "patched: $W/opt/$(cur)"
expect_contains "$(cat "$W/opt/$(cur)/STAMP")" "qt6-base-6.12.2-1"
second=$(cur)

t rollback
out=$(ph rollback)
expect_contains "$out" "rollback: current ${first#builds/}"
expect_eq "$(cur)" "$first"
expect_eq "$(prev)" "$second"
expect_contains "$(guard_says kwin)" "stock: package changed"
out=$(ph rollback)
expect_eq "$(cur)" "$second"

t tests-fail
touch "$W/fake/tests-fail"
set_pkg kwin 6.8.3-3.2
n=$(note_count)
sleep 1
out=$(ph maint)
expect_contains "$out" "failed: tests failed: private-colour"
expect_eq "$(cur)" "$second"
expect_contains "$(notes)" "Rebuild not installed: tests failed"
ls "$W/opt/builds" | grep -q '\.tmp$' && bad "tmp left after failure" || ok
[[ -n $(ls "$W/state/failed") ]] && ok || bad "no failed marker"
expect_contains "$(guard_says kwin)" "stock: package changed since build"
n=$(note_count)
out=$(ph maint)
expect_contains "$out" "inputs unchanged since a failed run"
expect_eq "$(note_count)" "$n"

t forced-retry
rm "$W/fake/tests-fail"
out=$(ph maint)
expect_contains "$out" "inputs unchanged since a failed run"
sleep 1
out=$(ph maint --force)
expect_contains "$out" "maint: installed"
expect_contains "$(cat "$W/opt/$(cur)/STAMP")" "kwin-6.8.3-3.2"

t gc
expect_eq "$(ls "$W/opt/builds" | wc -l)" 2
expect_contains "$(cat "$W/state/events.log")" "gc: removed build"

t rebase-needed
touch "$W/fake/patch-fails"
set_pkg kwin 6.9.0-1
before=$(cur)
sleep 1
out=$(ph maint)
expect_contains "$out" "rebase needed"
expect_contains "$(notes)" "needs a patch rebase"
expect_eq "$(cur)" "$before"
rm "$W/fake/patch-fails"

t fetch-retry
touch "$W/fake/fetch-fails"
set_pkg kwin 6.9.1-1
sleep 1
out=$(ph maint)
expect_contains "$out" "cannot fetch"
expect_contains "$(notes)" "Rebuild postponed"
out=$(ph maint)
expect_not_contains "$out" "inputs unchanged since a failed run"
rm "$W/fake/fetch-fails"

t missing-series-patch
setup missingpatch
echo absent.patch >>"$PLASMA_HANDOFF_DATA/patches/kscreenlocker/series"
if out=$(ph maint); then
    bad "maint accepted a missing patch"
else
    expect_contains "$out" "patch kscreenlocker/absent.patch listed in patches/kscreenlocker/series is missing"
fi

t unexpected-step-error
setup unexpected
touch "$W/fake/build-crashes"
out=$(ph maint)
expect_contains "$out" "step build failed unexpectedly"
[[ ! -e $W/opt/current ]] && ok || bad "installed despite build error"

t update-during-build
setup during
touch "$W/fake/update-during"
out=$(ph maint)
expect_contains "$out" "packages changed during the build"
[[ ! -e $W/opt/current ]] && ok || bad "installed a stale build"
expect_eq "$(ls "$W/opt/builds" | wc -l)" 0
sleep 1
out=$(ph maint)
expect_contains "$out" "maint: installed"
expect_contains "$(cat "$W/opt/$(cur)/STAMP")" "qt6-base-6.12.9-1"

t battery
setup battery
echo 0 >"$W/power/AC/online"
out=$(ph maint)
expect_contains "$out" "on battery"
[[ ! -e $W/opt/current ]] && ok || bad "built on battery"
expect_contains "$(notes)" "waiting for AC"
ph maint >/dev/null
expect_eq "$(note_count)" 1
echo 1 >"$W/power/AC/online"
out=$(ph maint)
expect_contains "$out" "maint: installed"

t no-mains-supply
setup nomains
rm -r "$W/power/AC"
out=$(ph maint)
expect_contains "$out" "maint: installed"

t pacman-busy
setup busy
touch "$W/db.lck"
out=$(PH_IDLE_MAX=2 ph maint)
expect_contains "$out" "package manager busy"
rm "$W/db.lck"

t concurrent
setup concurrent
mkdir -p "$W/state"
flock "$W/state/maint.lock" sleep 5 &
sleep 0.5
out=$(ph maint)
expect_contains "$out" "another maint run is active"
wait

t dry-run
setup dry
out=$(ph maint --dry-run)
expect_contains "$out" "would build"
[[ ! -e $W/opt/current ]] && ok || bad "dry run built"

t linkage-unusable
setup linkage
ph maint >/dev/null
b=$W/opt/$(cur)
touch "$W/fake/linkage-broken"
out=$(ph maint)
expect_contains "$out" "unusable"
expect_contains "$(guard_says kwin)" "marked unusable"
expect_contains "$(notes)" "no longer links"
rm "$W/fake/linkage-broken"
out=$(ph maint)
expect_contains "$out" "links again"
expect_eq "$(guard_says kwin)" "patched: $b"

# A build with LAYOUT must take the replaced libraries it ships by itself; an
# older build gets them through LD_LIBRARY_PATH.
t linkage-replaced-library-from-system
setup replaced
echo 'REPLACED_SONAMES+=(libz.so.1)' >>"$PLASMA_HANDOFF_DATA/config/stack.conf"
printf 'const char *zlibVersion(void);\nint main(void) { return !zlibVersion(); }\n' |
    cc -x c - -x none "$fake_lib" -o "$W/bin/with-libz"
export FAKE_PLASMASHELL=$W/bin/with-libz
ph maint >/dev/null
b=$W/opt/$(cur)
expect_eq "$(guard_says kwin)" "patched: $b"
chmod u+w "$b/lib"
cp "$fake_lib" "$b/lib/libz.so.1"
out=$(ph maint)
expect_contains "$out" "unusable: bin/plasmashell: libz.so.1 resolves to /usr/lib/libz.so.1 instead of the build"
chmod u+w "$b"
rm -f -- "${b:?}/LAYOUT"
out=$(ph maint)
expect_contains "$out" "links again"

t no-wallpaper
setup nowp
rm "$W/seed.jpg"
ph maint >/dev/null
expect_not_contains "$(cat "$W/opt/$(cur)/ENV")" "KWIN_LOGIN_VM_WALLPAPER"

t config-change-rebuilds
setup config
ph maint >/dev/null
one=$(cur)
sed -i 's/^TEST_TIMEOUT=.*/TEST_TIMEOUT=901/' "$PLASMA_HANDOFF_DATA/config/tests.conf"
sleep 1
out=$(ph maint)
expect_contains "$out" "maint: installed"
[[ $(cur) != "$one" ]] && ok || bad "config change did not rebuild"

t key-matches-own-stamp
setup ownkey
# A package gated only because the build links it must not make the new build
# look out of date on the next run.
sed -i '/^FIXED_GATE+=(qt6-base)$/d; s/^\(FIXED_GATE=(.*\)qt6-base/\1/' "$PLASMA_HANDOFF_DATA/config/stack.conf"
qt_prog=/usr/lib/qt6/bin/qtpaths
export FAKE_PLASMASHELL=$qt_prog
ph maint >/dev/null
expect_contains "$(cat "$W/opt/$(cur)/STAMP")" "qt6-base-6.12.1-1.1"
out=$(ph maint)
expect_contains "$out" "up to date"
expect_eq "$(ls "$W/opt/builds" | wc -l)" 1

t rollback-hold
setup hold
ph maint >/dev/null
old=$(cur)
sleep 1
set_pkg qt6-base 6.12.2-1
ph maint >/dev/null
new=$(cur)
set_pkg qt6-base 6.12.3-1
sleep 1
ph maint >/dev/null
bad_build=$(cur)
out=$(ph rollback)
expect_eq "$(cur)" "$new"
expect_contains "$out" "holding the inputs of ${bad_build#builds/}"
out=$(ph maint)
expect_contains "$out" "held since the rollback from ${bad_build#builds/}"
expect_eq "$(cur)" "$new"
expect_contains "$(ph maint --dry-run)" "held since the rollback"
# A package seen later in the session is not a change of the rejected inputs.
echo zlib >"$W/state/observed-gate"
expect_contains "$(ph maint)" "held since the rollback"
expect_contains "$(ph status)" "held: rollback from ${bad_build#builds/}"
expect_contains "$(ph maint --force --dry-run)" "would build"
rm "$W/state/observed-gate"
# Rolling forward again releases the hold.
ph rollback >/dev/null
expect_eq "$(cur)" "$bad_build"
expect_contains "$(ph maint)" "up to date"
expect_not_contains "$(ph status)" "held:"
ph rollback >/dev/null
# Changed inputs end it.
sleep 1
set_pkg qt6-base 6.12.4-1
expect_not_contains "$(ph status)" "held:"
expect_contains "$(ph maint)" "maint: installed"
expect_eq "$(prev)" "$new"

t rollback-hold-config
setup holdconfig
ph maint >/dev/null
one=$(cur)
sleep 1
sed -i 's/^TEST_TIMEOUT=.*/TEST_TIMEOUT=901/' "$PLASMA_HANDOFF_DATA/config/tests.conf"
ph maint >/dev/null
two=$(cur)
ph rollback >/dev/null
expect_contains "$(ph maint)" "held since the rollback"
# --force builds the held inputs and ends the hold.
sleep 1
out=$(ph maint --force)
expect_contains "$out" "maint: installed"
[[ $(cur) != "$one" && $(cur) != "$two" ]] && ok || bad "force did not build"
expect_not_contains "$(ph status)" "held:"
ph rollback >/dev/null
sed -i 's/^TEST_TIMEOUT=.*/TEST_TIMEOUT=902/' "$PLASMA_HANDOFF_DATA/config/tests.conf"
expect_contains "$(ph maint --dry-run)" "would build"

t rollback-same-inputs
setup holdsame
ph maint >/dev/null
sleep 1
ph maint --force >/dev/null
out=$(ph rollback)
expect_not_contains "$out" "holding"
expect_not_contains "$(ph status)" "held:"
expect_contains "$(ph maint)" "up to date"

# The tool's real build step with a fake cmake that records how it is called.
fake_cmake() {
    echo 16 >"$W/ncpu"
    printf '#!/bin/sh\ncat "%s/ncpu"\n' "$W" >"$W/bin/nproc"
    cat >"$W/bin/cmake" <<EOF
#!/bin/sh
echo "\$* CCACHE_DIR=\${CCACHE_DIR:-} BASEDIR=\${CCACHE_BASEDIR:-}" >>"$W/cmake.log"
# The first compile "unplugs" the laptop if asked to.
[ "\$1" = --build ] && [ -e "$W/unplug" ] && echo 0 >"$W/power/AC/online"
exit 0
EOF
    chmod +x "$W/bin/nproc" "$W/bin/cmake"
    touch "$W/fake/real-build"
}
built_with() { grep -e '^--build' "$W/cmake.log" | sed 's/.*--parallel \([0-9]*\).*/\1/' | tr '\n' ' '; }

t jobs-on-ac
setup jobs
fake_cmake
PATH=$W/bin:$PATH PH_CCACHE=$W/no-ccache ph maint >/dev/null
expect_eq "$(built_with)" "15 15 15 "
expect_not_contains "$(cat "$W/cmake.log")" "COMPILER_LAUNCHER"
expect_not_contains "$(cat "$W/cmake.log")" "CCACHE_DIR=/"

t jobs-follow-cpu-count
setup jobscpu
fake_cmake
echo 4 >"$W/ncpu"
PATH=$W/bin:$PATH PH_CCACHE=$W/no-ccache ph maint >/dev/null
expect_eq "$(built_with)" "3 3 3 "
rm "$W/cmake.log"
echo 1 >"$W/ncpu"
PATH=$W/bin:$PATH PH_CCACHE=$W/no-ccache ph maint --force >/dev/null
expect_eq "$(built_with)" "1 1 1 "

t jobs-unplugged-during-build
setup jobsbattery
fake_cmake
touch "$W/unplug"
PATH=$W/bin:$PATH PH_CCACHE=$W/no-ccache ph maint >/dev/null
expect_eq "$(built_with)" "15 8 8 "

t ccache
setup ccache
fake_cmake
printf '#!/bin/sh\n' >"$W/bin/ccache"
chmod +x "$W/bin/ccache"
PATH=$W/bin:$PATH PH_CCACHE=$W/bin/ccache ph maint >/dev/null
expect_eq "$(grep -c -e "-DCMAKE_C_COMPILER_LAUNCHER=$W/bin/ccache -DCMAKE_CXX_COMPILER_LAUNCHER=$W/bin/ccache" "$W/cmake.log")" 3
expect_contains "$(cat "$W/cmake.log")" "CCACHE_DIR=$W/work/ccache BASEDIR=$W/work/runs/"

t foreign-runpath
setup runpath
echo 'int main(void) { return 0; }' | cc -x c - -Wl,-rpath,"$W/work" -o "$W/bin/with-runpath"
export FAKE_PLASMASHELL=$W/bin/with-runpath
out=$(ph maint)
expect_contains "$out" "staged build searches libraries outside itself: bin/plasmashell: RUNPATH $W/work"
[[ ! -e $W/opt/current ]] && ok || bad "build with a foreign RUNPATH installed"

t empty-runpath-entry
setup runpathempty
echo 'int main(void) { return 0; }' | cc -x c - -Wl,-rpath,'$ORIGIN:' -o "$W/bin/with-empty"
export FAKE_PLASMASHELL=$W/bin/with-empty
out=$(ph maint)
expect_contains "$out" "bin/plasmashell: empty RUNPATH entry (current directory)"
[[ ! -e $W/opt/current ]] && ok || bad "build searching the current directory installed"

t greeter
setup greeter
mkdir -p "$W/holder/greeter" "$W/root/usr/local/bin"
printf 'kwin-6.8.3-3.1\nqt6-base-6.12.0-1\n' >"$W/holder/PACKAGES"
echo '#!/bin/sh' >"$W/root/usr/local/bin/startplasma-login-wayland"
h=$(sha256sum <"$W/root/usr/local/bin/startplasma-login-wayland" | cut -c1-64)
printf '%s %s\n%s %s\n' "$h" /usr/local/bin/startplasma-login-wayland 0000 /etc/unreadable-by-user >"$W/holder/MANIFEST"
out=$(ph greeter)
expect_contains "$out" "greeter-stale: Login screen holder is stale (qt6-base-6.12.0-1 -> 6.12.1-1.1)"
expect_contains "$out" "greeter-starter"
expect_not_contains "$out" "greeter-old"
printf 'kwin-6.8.3-3.1\n' >"$W/holder/PACKAGES"
echo 'LD_LIBRARY_PATH=x ./copy' >"$W/holder/greeter-start"
out=$(ph greeter)
expect_contains "$out" "greeter-old: The installed login screen holder does not check"
expect_not_contains "$out" "greeter-stale"
expect_not_contains "$out" "greeter-load"
echo 'ldd -r "$1"' >"$W/holder/greeter-start"
echo 'int f(void) { return 0; }' | cc -x c - -shared -fPIC -o "$W/holder/greeter/libph.so"
echo 'int f(void); int main(void) { return f(); }' |
    cc -x c - -x none "$W/holder/greeter/libph.so" -o "$W/holder/greeter/kwin_wayland"
out=$(ph greeter)
expect_not_contains "$out" "greeter-load"
rm "$W/holder/greeter/libph.so"
out=$(ph greeter)
expect_contains "$out" "greeter-load: A login screen copy no longer loads (kwin_wayland:"
n=$(note_count)
ph greeter >/dev/null
expect_eq "$(note_count)" "$n"
fake_prog "$W/root/usr/bin/startplasma-login-wayland" x
out=$(ph greeter)
expect_not_contains "$out" "greeter-starter"
expect_not_contains "$out" "greeter-manifest"
echo changed >>"$W/root/usr/local/bin/startplasma-login-wayland"
out=$(ph greeter)
expect_contains "$out" "greeter-manifest: Login screen holder files changed outside install.sh: /usr/local/bin/startplasma-login-wayland"
expect_contains "$(cat "$W/state/events.log")" "not readable without root (not checked): /etc/unreadable-by-user"

t health
setup health
export FAKE_PLASMASHELL=/usr/bin/sleep
ph maint >/dev/null
b=$W/opt/$(cur)
id=${b##*/}
"$b/bin/plasmashell" 30 &
spid=$!
mkdir -p "$W/state/attempts"
echo 1 >"$W/state/attempts/$id.plasmashell"
printf 'invocation=inv-ps\nmode=patched\nbuild=%s\nreason=ok\n' "$b" >"$W/runtime/decision.plasmashell"
printf 'invocation=inv-kw\nmode=stock\nbuild=\nreason=kill switch present\n' >"$W/runtime/decision.kwin"
FAKE_SHELL_InvocationID=inv-ps FAKE_SHELL_MainPID=$spid FAKE_SHELL_ActiveEnterTimestampMonotonic=0 \
    FAKE_KWIN_InvocationID=inv-kw FAKE_KWIN_MainPID=$$ ph health >/dev/null
[[ ! -e $W/state/attempts/$id.plasmashell ]] && ok || bad "attempt counter not reset"
expect_contains "$(notes)" "This login started stock kwin: kill switch present"
# Young process: counter kept.
echo 1 >"$W/state/attempts/$id.plasmashell"
FAKE_SHELL_InvocationID=inv-ps FAKE_SHELL_MainPID=$spid \
    FAKE_SHELL_ActiveEnterTimestampMonotonic=$(awk '{printf "%d", $1 * 1000000}' /proc/uptime) ph health >/dev/null
[[ -e $W/state/attempts/$id.plasmashell ]] && ok || bad "counter reset too early"
# Wrong executable.
FAKE_SHELL_InvocationID=inv-ps FAKE_SHELL_MainPID=$$ ph health >/dev/null
expect_contains "$(notes)" "Session check: plasmashell runs"
kill $spid 2>/dev/null; wait $spid 2>/dev/null
export FAKE_PLASMASHELL=/usr/bin/true

t reset
setup resetcounters
mkdir -p "$W/state/attempts"; echo 2 >"$W/state/attempts/x.kwin"
ph reset >/dev/null
[[ ! -e $W/state/attempts/x.kwin ]] && ok || bad "reset left counters"

# The tool's own run_variant with a fake image test: each run gets its own
# session bus and an empty HOME.
t imagefrontend-isolated
setup imagefrontend
mkdir -p "$W/run/logs" "$W/run/build/plasma-workspace/bin"
cat >"$W/run/build/plasma-workspace/bin/testimagefrontend" <<'EOF'
#!/bin/sh
echo "HOME=$HOME"
echo "BUS=$DBUS_SESSION_BUS_ADDRESS"
ls -A "$HOME" | sed 's/^/left over: /'
touch "$HOME/settings"
echo "Totals: 9 passed, 0 failed, 0 skipped"
EOF
chmod +x "$W/run/build/plasma-workspace/bin/testimagefrontend"
cat >"$W/session.conf" <<EOF
<busconfig>
  <type>session</type>
  <listen>unix:abstract=plasma-handoff-test-${T##*/}</listen>
  <policy context="default"><allow send_destination="*"/><allow receive_sender="*"/><allow own="*"/></policy>
</busconfig>
EOF
cat >"$W/bin/dbus-run-session" <<EOF
#!/bin/sh
exec /usr/bin/dbus-run-session --config-file="$W/session.conf" "\$@"
EOF
chmod +x "$W/bin/dbus-run-session"
image_test() {
    (
        eval "$(sed -n '/^run_variant() {/,/^}/p' "$tool")"
        eval "$(grep '^locker_lib() ' "$tool")"
        eval "$(sed -n '/^test_tmp() {/,/^}/p' "$tool")"
        final_prefix=/unused TEST_TIMEOUT=30 IMAGEFRONTEND_PASSED=9
        export XDG_RUNTIME_DIR=$W/runtime DBUS_SESSION_BUS_ADDRESS=unix:path=$W/desktop-bus
        export PATH=$W/bin:$PATH
        run_variant "$W/run" imagefrontend imagefrontend
    )
}
for round in first second; do
    expect_eq "$(image_test)" "pass 9 passed"
    log=$(<"$W/run/logs/test-imagefrontend.log")
    expect_contains "$log" "HOME=$W/run/test-home."
    expect_contains "$log" "BUS=unix:"
    expect_not_contains "$log" "desktop-bus"
    expect_not_contains "$log" "left over:"
done

finish
