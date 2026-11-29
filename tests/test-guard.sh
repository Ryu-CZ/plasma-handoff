#!/usr/bin/env bash
# Self-tests for bin/guard against fake pacman databases, fake builds and
# fake stock programs. Nothing outside the scratch directory is touched.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

guard=$repo/bin/guard

# Fresh fake world for each test.
setup() {
    W=$T/$1
    mkdir -p "$W"/{opt/builds,state,config,local,units,runtime,root/usr/bin,bin}
    export PH_TEST=1 PH_OPT=$W/opt PH_STATE=$W/state PH_CONFIG=$W/config
    export PH_PACMAN_LOCAL=$W/local PH_PACMAN_LOCK=$W/db.lck PH_UNIT_DIR=$W/units
    export PH_RUNTIME=$W/runtime PH_SYSTEMCTL=$W/bin/systemctl PH_STOCK_PREFIX=$W/root
    fake_prog "$W/root/usr/bin/kwin_wayland_wrapper" stock-kwin
    fake_prog "$W/root/usr/bin/plasmashell" stock-plasmashell
    printf '[Service]\nType=simple\nExecStart=%s --xwayland\n' "$W/root/usr/bin/kwin_wayland_wrapper" \
        >"$W/units/plasma-kwin_wayland.service"
    printf '[Service]\nType=dbus\nExecStart=%s --no-respawn\n' "$W/root/usr/bin/plasmashell" \
        >"$W/units/plasma-plasmashell.service"
    cat >"$W/bin/systemctl" <<'EOF'
#!/bin/sh
echo "${FAKE_KWIN_INVOCATION:-}"
EOF
    chmod +x "$W/bin/systemctl"
    fake_pkg "$W/local" qt6-base 6.12.1-1.1
    fake_pkg "$W/local" kwin 6.8.3-3.1
    make_build b1
    ln -s builds/b1 "$W/opt/current"
}

make_build() {
    local b=$W/opt/builds/$1
    fake_prog "$b/bin/kwin_wayland_wrapper" "patched-kwin-$1"
    fake_prog "$b/bin/plasmashell" "patched-plasmashell-$1"
    mkdir -p "$b/lib" "$b/share"
    printf 'qt6-base-6.12.1-1.1\nkwin-6.8.3-3.1\n' >"$b/STAMP"
    cat >"$b/ENV" <<'EOF'
# role NAME=value
kwin KWIN_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER=1
kwin KSCREENLOCKER_EXPERIMENTAL_WALLPAPER_UNDERLAY=1
kwin KWIN_LOGIN_VM_WALLPAPER=@BUILD@/wallpaper.jpg
plasmashell PLASMA_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER=1
plasmashell PLASMA_HANDOFF_STARTUP_EXPORT=1
EOF
}

run_guard() {
    # Fixed outer environment, as the user manager would provide it.
    env -i HOME="$W/home" PATH="${GUARD_PATH:-/usr/bin:/bin}" XDG_DATA_DIRS=/usr/local/share:/usr/share \
        LD_LIBRARY_PATH=/outer/lib KWIN_TEST_MANAGED_LOCKED_REVOCATION=1 KWIN_TEST_OTHER=x \
        INVOCATION_ID="${INVOCATION:-inv-kwin-1}" FAKE_KWIN_INVOCATION="${FAKE_KWIN_INVOCATION:-}" \
        PH_TEST=1 PH_OPT="$PH_OPT" PH_STATE="$PH_STATE" PH_CONFIG="$PH_CONFIG" \
        PH_PACMAN_LOCAL="$PH_PACMAN_LOCAL" PH_PACMAN_LOCK="$PH_PACMAN_LOCK" PH_UNIT_DIR="$PH_UNIT_DIR" \
        PH_RUNTIME="$PH_RUNTIME" PH_SYSTEMCTL="$PH_SYSTEMCTL" PH_STOCK_PREFIX="$PH_STOCK_PREFIX" PH_GUARD_DRY_RUN="${PH_GUARD_DRY_RUN:-0}" \
        sh "$guard" "$@" 2>&1
}

decision() {
    sed -n "s/^$2=//p" "$W/runtime/decision.$1"
}

t patched-kwin
setup patched-kwin
out=$(run_guard kwin --xwayland)
expect_contains "$out" "RAN patched-kwin-b1 --xwayland"
expect_contains "$out" "ENV LD_LIBRARY_PATH=$W/opt/builds/b1/lib"
expect_contains "$out" "ENV PATH=$W/opt/builds/b1/bin:/usr/bin:/bin"
expect_contains "$out" "ENV KWIN_LOGIN_VM_WALLPAPER=$W/opt/builds/b1/wallpaper.jpg"
expect_contains "$out" "startup wallpaper: build $W/opt/builds/b1/wallpaper.jpg"
expect_contains "$out" "ENV KWIN_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER=1"
expect_contains "$out" "ENV KSCREENLOCKER_EXPERIMENTAL_WALLPAPER_UNDERLAY=1"
expect_not_contains "$out" "KWIN_TEST_"
expect_not_contains "$out" "PLASMA_EXPERIMENTAL"
expect_not_contains "$out" "PLASMA_HANDOFF_STARTUP_EXPORT"
expect_eq "$(decision kwin mode)" patched
expect_eq "$(decision kwin build)" "$W/opt/builds/b1"
expect_eq "$(decision kwin invocation)" inv-kwin-1
expect_eq "$(cat "$W/state/attempts/b1.kwin")" 1

t patched-plasmashell-alone
setup patched-plasmashell-alone
out=$(run_guard plasmashell --no-respawn)
expect_contains "$out" "RAN patched-plasmashell-b1 --no-respawn"
expect_contains "$out" "ENV XDG_DATA_DIRS=$W/opt/builds/b1/share:/usr/local/share:/usr/share"
expect_contains "$out" "ENV PATH=/usr/bin:/bin"
expect_contains "$out" "ENV PLASMA_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER=1"
expect_contains "$out" "ENV PLASMA_HANDOFF_STARTUP_EXPORT=1"
expect_not_contains "$out" "KWIN_LOGIN_VM_WALLPAPER"

# A build with LAYOUT=rpath gets the flags and none of the path variables.
t rpath-layout-kwin
setup rpathkwin; echo rpath >"$W/opt/builds/b1/LAYOUT"
out=$(run_guard kwin --xwayland)
expect_contains "$out" "RAN patched-kwin-b1 --xwayland"
expect_contains "$out" "ENV LD_LIBRARY_PATH=/outer/lib"
expect_contains "$out" "ENV PATH=/usr/bin:/bin"
expect_contains "$out" "ENV XDG_DATA_DIRS=/usr/local/share:/usr/share"
expect_contains "$out" "ENV KWIN_LOGIN_VM_WALLPAPER=$W/opt/builds/b1/wallpaper.jpg"
expect_contains "$out" "ENV KWIN_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER=1"
expect_contains "$out" "ENV KSCREENLOCKER_EXPERIMENTAL_WALLPAPER_UNDERLAY=1"
expect_not_contains "$out" "KWIN_TEST_"

t rpath-layout-plasmashell
out=$(run_guard plasmashell --no-respawn)
expect_contains "$out" "RAN patched-plasmashell-b1 --no-respawn"
expect_contains "$out" "ENV LD_LIBRARY_PATH=/outer/lib"
expect_contains "$out" "ENV XDG_DATA_DIRS=/usr/local/share:/usr/share"
expect_contains "$out" "ENV PLASMA_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER=1"

# Settings file.
t config-all-on
setup confon
printf '# comment\n\nlock=on\nstartup_wallpaper=on\n' >"$W/config/plasma-handoff.conf"
out=$(run_guard kwin --xwayland)
expect_contains "$out" "ENV KWIN_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER=1"
expect_contains "$out" "ENV KWIN_LOGIN_VM_WALLPAPER="

t config-lock-off
setup conflock; printf 'lock=off' >"$W/config/plasma-handoff.conf"   # no newline
out=$(run_guard kwin --xwayland)
expect_contains "$out" "RAN patched-kwin-b1"
expect_not_contains "$out" "MANAGED_LOCK"
expect_not_contains "$out" "UNDERLAY"
expect_contains "$out" "ENV KWIN_LOGIN_VM_WALLPAPER="
out=$(run_guard plasmashell --no-respawn)
expect_contains "$out" "RAN patched-plasmashell-b1"
expect_not_contains "$out" "MANAGED_LOCK"

t config-startup-wallpaper-off
setup confstart; echo 'startup_wallpaper=off' >"$W/config/plasma-handoff.conf"
touch "$W/state/startup.jpg"
out=$(run_guard kwin --xwayland)
expect_contains "$out" "RAN patched-kwin-b1"
expect_not_contains "$out" "ENV KWIN_LOGIN_VM_WALLPAPER"
expect_contains "$out" "startup wallpaper: off (setting)"
expect_contains "$out" "ENV KWIN_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER=1"

t startup-wallpaper-user
setup user-startup
truncate -s 41943040 "$W/state/startup.jpg"
out=$(run_guard kwin --xwayland)
expect_contains "$out" "ENV KWIN_LOGIN_VM_WALLPAPER=$W/state/startup.jpg"
expect_contains "$out" "startup wallpaper: user $W/state/startup.jpg"

t startup-wallpaper-user-without-build-fallback
setup user-startup-only
touch "$W/state/startup.jpg"
sed -i '/^kwin KWIN_LOGIN_VM_WALLPAPER=/d' "$W/opt/builds/b1/ENV"
out=$(run_guard kwin --xwayland)
expect_contains "$out" "ENV KWIN_LOGIN_VM_WALLPAPER=$W/state/startup.jpg"

t startup-wallpaper-symlink
setup symlink-startup
touch "$W/state/other.jpg"
ln -s other.jpg "$W/state/startup.jpg"
out=$(run_guard kwin --xwayland)
expect_contains "$out" "ENV KWIN_LOGIN_VM_WALLPAPER=$W/opt/builds/b1/wallpaper.jpg"
expect_contains "$out" "startup wallpaper: build $W/opt/builds/b1/wallpaper.jpg"

t startup-wallpaper-too-large
setup large-startup
truncate -s 41943041 "$W/state/startup.jpg"
out=$(run_guard kwin --xwayland)
expect_contains "$out" "ENV KWIN_LOGIN_VM_WALLPAPER=$W/opt/builds/b1/wallpaper.jpg"
expect_contains "$out" "startup wallpaper: build $W/opt/builds/b1/wallpaper.jpg"

t startup-wallpaper-wrong-owner
setup wrong-owner-startup
touch "$W/state/startup.jpg"
cat >"$W/bin/stat" <<'EOF'
#!/bin/sh
if [ "$4" = "$PH_STATE/startup.jpg" ]; then
    owner=$(id -u)
    echo "$((owner + 1)) 0"
else
    exec /usr/bin/stat "$@"
fi
EOF
chmod +x "$W/bin/stat"
out=$(GUARD_PATH="$W/bin:/usr/bin:/bin" run_guard kwin --xwayland)
expect_contains "$out" "ENV KWIN_LOGIN_VM_WALLPAPER=$W/opt/builds/b1/wallpaper.jpg"
expect_contains "$out" "startup wallpaper: build $W/opt/builds/b1/wallpaper.jpg"

t config-off-removes-inherited
setup confinherit; echo 'lock=off' >"$W/config/plasma-handoff.conf"
out=$(env -i PATH=/usr/bin:/bin KWIN_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER=1 PH_TEST=1 PH_OPT="$PH_OPT" \
    PH_STATE="$PH_STATE" PH_CONFIG="$PH_CONFIG" PH_PACMAN_LOCAL="$PH_PACMAN_LOCAL" PH_PACMAN_LOCK="$PH_PACMAN_LOCK" \
    PH_UNIT_DIR="$PH_UNIT_DIR" PH_RUNTIME="$PH_RUNTIME" PH_SYSTEMCTL="$PH_SYSTEMCTL" sh "$guard" kwin --xwayland 2>&1)
expect_contains "$out" "RAN patched-kwin-b1"
expect_not_contains "$out" "MANAGED_LOCK"

# Every stock reason: stock program from the packaged unit, environment untouched.
stock_case() {
    local name=$1 reason=$2
    t "$name"
    out=$(run_guard kwin --xwayland)
    expect_contains "$out" "RAN stock-kwin --xwayland"
    expect_contains "$out" "ENV LD_LIBRARY_PATH=/outer/lib"
    expect_contains "$out" "ENV PATH=/usr/bin:/bin"
    expect_contains "$out" "ENV KWIN_TEST_MANAGED_LOCKED_REVOCATION=1"
    expect_contains "$out" "$reason"
    expect_eq "$(decision kwin mode)" stock
}

setup kill; touch "$W/config/disabled"
stock_case kill-switch "kill switch"

setup simulate; touch "$W/config/simulate-stale"
stock_case simulate-stale "simulated stale package"

setup lock; touch "$W/db.lck"
stock_case pacman-lock "package update in progress"

setup nocurrent; rm "$W/opt/current"
stock_case no-current "no installed build"

setup tmpbuild; mkdir -p "$W/opt/builds/b2.tmp"; ln -sfn builds/b2.tmp "$W/opt/current"
stock_case tmp-build "is not a finished build"

setup outside; mkdir -p "$W/elsewhere"; ln -sfn ../elsewhere "$W/opt/current"
stock_case outside-builds "is not under"

setup dangling; ln -sfn builds/nope "$W/opt/current"
stock_case dangling-current "missing"

setup stale; rm -r "$W/local/qt6-base-6.12.1-1.1"; fake_pkg "$W/local" qt6-base 6.12.2-1
stock_case stale-package "qt6-base-6.12.1-1.1 is not installed"

setup pkgrel; rm -r "$W/local/kwin-6.8.3-3.1"; fake_pkg "$W/local" kwin 6.8.3-3.2
stock_case pkgrel-only "kwin-6.8.3-3.1 is not installed"

setup emptystamp; : >"$W/opt/builds/b1/STAMP"
stock_case empty-stamp "empty STAMP"

setup commentstamp; printf '# nothing\n\n' >"$W/opt/builds/b1/STAMP"
stock_case comment-only-stamp "empty STAMP"

setup badstamp; printf '../../etc\n' >"$W/opt/builds/b1/STAMP"
stock_case malformed-stamp "malformed STAMP"

setup noenv; rm "$W/opt/builds/b1/ENV"
stock_case missing-env "lacks ENV"

setup noprog; rm "$W/opt/builds/b1/bin/kwin_wayland_wrapper"
stock_case missing-program "lacks bin/kwin_wayland_wrapper"

setup noexec; chmod -x "$W/opt/builds/b1/bin/kwin_wayland_wrapper"
stock_case not-executable "not executable"

setup badlayout; echo other >"$W/opt/builds/b1/LAYOUT"
stock_case unknown-layout "unknown layout 'other'"

setup emptylayout; : >"$W/opt/builds/b1/LAYOUT"
stock_case empty-layout "unknown layout ''"

setup badconf; echo 'lock=maybe' >"$W/config/plasma-handoff.conf"
stock_case bad-setting-value "unknown setting 'lock=maybe'"

setup badconf2; echo 'greeter=on' >"$W/config/plasma-handoff.conf"
stock_case unknown-setting "unknown setting 'greeter=on'"

setup confdir; mkdir "$W/config/plasma-handoff.conf"
stock_case unreadable-settings "cannot read"

setup unusable; mkdir -p "$W/state/unusable"; echo "ldd: libfoo not found" >"$W/state/unusable/b1"
stock_case unusable "marked unusable: ldd: libfoo not found"

setup badenv; echo 'kwin 1BAD=x' >>"$W/opt/builds/b1/ENV"
stock_case malformed-env-name "malformed ENV"

setup badenv2; echo 'kwin NOEQUALS' >>"$W/opt/builds/b1/ENV"
stock_case malformed-env-noequals "malformed ENV"

t crash-loop
setup crashloop
run_guard kwin --xwayland >/dev/null
run_guard kwin --xwayland >/dev/null
out=$(run_guard kwin --xwayland)
expect_contains "$out" "RAN stock-kwin"
expect_contains "$out" "2 patched starts without a healthy session"
# Counters are per role: plasmashell still starts patched.
out=$(run_guard plasmashell --no-respawn)
expect_contains "$out" "RAN patched-plasmashell-b1"
# A new build id starts fresh.
make_build b2; ln -sfn builds/b2 "$W/opt/current"
out=$(run_guard kwin --xwayland)
expect_contains "$out" "RAN patched-kwin-b2"

t garbage-counter
setup garbagecounter; mkdir -p "$W/state/attempts"; echo 'x9' >"$W/state/attempts/b1.kwin"
out=$(run_guard kwin --xwayland)
expect_contains "$out" "RAN patched-kwin-b1"

t unwritable-counter
setup unwritable; chmod a-w "$W/state"
out=$(run_guard kwin --xwayland)
if [[ $(id -u) == 0 ]]; then ok; else expect_contains "$out" "RAN stock-kwin"; expect_contains "$out" "cannot write attempt counter"; fi
chmod u+w "$W/state"

t runtime-unwritable-patched
setup rtro; chmod a-w "$W/runtime"
out=$(run_guard kwin --xwayland)
expect_contains "$out" "RAN patched-kwin-b1"
expect_contains "$out" "could not record decision"
chmod u+w "$W/runtime"

# Stock command line handling.
t unit-execstart-unsafe
setup unsafe; touch "$W/config/disabled"
printf '[Service]\nExecStart=%s --xwayland $FOO\n' "$W/root/usr/bin/kwin_wayland_wrapper" >"$W/units/plasma-kwin_wayland.service"
out=$(run_guard kwin --from-dropin)
expect_contains "$out" "RAN stock-kwin --from-dropin"

t unit-missing
setup unitmissing; touch "$W/config/disabled"; rm "$W/units/plasma-kwin_wayland.service"
out=$(run_guard kwin --from-dropin)
expect_contains "$out" "RAN stock-kwin --from-dropin"

t unit-changed-args
setup unitargs; touch "$W/config/disabled"
printf '[Service]\nExecStart=%s --xwayland --new-flag\n' "$W/root/usr/bin/kwin_wayland_wrapper" >"$W/units/plasma-kwin_wayland.service"
out=$(run_guard kwin --xwayland)
expect_contains "$out" "RAN stock-kwin --xwayland --new-flag"

t unit-not-executable
setup unitnx; touch "$W/config/disabled"
printf '[Service]\nExecStart=/nonexistent/kwin --xwayland\n' >"$W/units/plasma-kwin_wayland.service"
out=$(run_guard kwin --xwayland)
expect_contains "$out" "is not executable; using"
expect_contains "$out" "RAN stock-kwin --xwayland"

t unit-relative
setup unitrel; touch "$W/config/disabled"
printf '[Service]\nExecStart=-%s --xwayland\n' "$W/root/usr/bin/kwin_wayland_wrapper" >"$W/units/plasma-kwin_wayland.service"
out=$(run_guard kwin --from-dropin)
expect_contains "$out" "RAN stock-kwin --from-dropin"

# plasmashell follows the running kwin's decision.
t follow-kwin-stock
setup followstock
INVOCATION=kw1 run_guard kwin --xwayland >/dev/null
touch "$W/config/simulate-stale"; INVOCATION=kw1 run_guard kwin --xwayland >/dev/null; rm "$W/config/simulate-stale"
out=$(FAKE_KWIN_INVOCATION=kw1 INVOCATION=ps1 run_guard plasmashell --no-respawn)
expect_contains "$out" "RAN stock-plasmashell --no-respawn"
expect_contains "$out" "following kwin's stock decision"

t follow-kwin-build
setup followbuild
INVOCATION=kw1 run_guard kwin --xwayland >/dev/null
make_build b2; ln -sfn builds/b2 "$W/opt/current"   # switched mid-session
out=$(FAKE_KWIN_INVOCATION=kw1 INVOCATION=ps1 run_guard plasmashell --no-respawn)
expect_contains "$out" "RAN patched-plasmashell-b1"

t ignore-other-invocation
setup otherinv
INVOCATION=kw1 run_guard kwin --xwayland >/dev/null
make_build b2; ln -sfn builds/b2 "$W/opt/current"
out=$(FAKE_KWIN_INVOCATION=kw2 INVOCATION=ps1 run_guard plasmashell --no-respawn)
expect_contains "$out" "RAN patched-plasmashell-b2"

t follow-kwin-build-now-stale
setup followstale
INVOCATION=kw1 run_guard kwin --xwayland >/dev/null
rm -r "$W/local/qt6-base-6.12.1-1.1"; fake_pkg "$W/local" qt6-base 6.12.2-1
out=$(FAKE_KWIN_INVOCATION=kw1 INVOCATION=ps1 run_guard plasmashell --no-respawn)
expect_contains "$out" "RAN stock-plasmashell"
expect_contains "$out" "not installed"

t follow-kwin-forged-build
setup forged
INVOCATION=kw1 run_guard kwin --xwayland >/dev/null
sed -i "s|^build=.*|build=$W/elsewhere|" "$W/runtime/decision.kwin"
out=$(FAKE_KWIN_INVOCATION=kw1 INVOCATION=ps1 run_guard plasmashell --no-respawn)
expect_contains "$out" "RAN stock-plasmashell"

t dry-run
setup dryrun
out=$(PH_GUARD_DRY_RUN=1 run_guard kwin --xwayland)
expect_eq "$out" "patched: $W/opt/builds/b1"
[[ ! -e $W/state/attempts/b1.kwin && ! -e $W/runtime/decision.kwin ]] && ok || bad "dry run changed state"
touch "$W/config/disabled"
out=$(PH_GUARD_DRY_RUN=1 run_guard kwin --xwayland)
expect_eq "$out" "stock: kill switch $W/config/disabled present"
[[ ! -e $W/runtime/decision.kwin ]] && ok || bad "dry run recorded a decision"

t unknown-role
setup unknown
out=$(run_guard foo; echo "exit=$?")
expect_contains "$out" "exit=2"

# The shipped drop-ins, rendered the way systemd would (%h, $$).
render_dropin() {
    sed -n 's/^ExecStart=\(.\)/\1/p' "$1" | sed -e "s|%h|$W/home|g" -e 's/\$\$/$/g'
}
dropin_run() {
    local cmd=$1
    env -i HOME="$W/home" PATH="$W/root/usr/bin:/usr/bin:/bin" PH_TEST=1 PH_OPT="$PH_OPT" PH_STATE="$PH_STATE" \
        PH_CONFIG="$PH_CONFIG" PH_PACMAN_LOCAL="$PH_PACMAN_LOCAL" PH_PACMAN_LOCK="$PH_PACMAN_LOCK" \
        PH_UNIT_DIR="$PH_UNIT_DIR" PH_RUNTIME="$PH_RUNTIME" PH_SYSTEMCTL="$PH_SYSTEMCTL" PH_STOCK_PREFIX="$PH_STOCK_PREFIX" \
        PH_FAKE_USR="$W/root/usr" sh -c "eval \"set -- \$1\"; exec \"\$@\"" dropin "$cmd" 2>&1
}

for unit in kwin plasmashell; do
    case $unit in
    kwin) f=$repo/units/plasma-kwin_wayland.service.d/90-plasma-handoff.conf; prog=kwin_wayland_wrapper ;;
    plasmashell) f=$repo/units/plasma-plasmashell.service.d/90-plasma-handoff.conf; prog=plasmashell ;;
    esac
    t "dropin-$unit-guard-missing"
    setup "dropin-$unit"
    cmd=$(render_dropin "$f" | sed "s|/usr/bin/$prog|$W/root/usr/bin/$prog|")
    out=$(dropin_run "$cmd")
    expect_contains "$out" "RAN stock-$unit"
    t "dropin-$unit-guard-present"
    mkdir -p "$W/home/.local/lib/plasma-handoff"
    cp "$guard" "$W/home/.local/lib/plasma-handoff/guard"
    out=$(dropin_run "$cmd")
    expect_contains "$out" "RAN patched-$unit-b1"
    t "dropin-$unit-guard-broken"
    printf '#!/bin/sh\nexit 1\n' >"$W/home/.local/lib/plasma-handoff/guard"
    chmod +x "$W/home/.local/lib/plasma-handoff/guard"
    out=$(dropin_run "$cmd"; echo "exit=$?")
    # A guard that runs but fails cannot be caught by the drop-in (exec);
    # systemd then marks the unit failed. Document that, don't hide it.
    expect_contains "$out" "exit=1"
done

finish
