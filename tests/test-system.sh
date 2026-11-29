#!/usr/bin/env bash
# System paths and root-only dispatch are exercised in scratch space as this uid.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

tool=$repo/bin/plasma-handoff
guard=$repo/bin/guard
helper=$repo/lib/publish.py
export PLASMA_HANDOFF_MODE=system PH_TEST=1 PH_ROOT_UID=$(id -u) PH_NO_NICE=1
unset PH_HOOKS PLASMA_HANDOFF_DATA

setup() {
    W=$T/$1
    mkdir -p "$W"/{opt,state,config,local,units,runtime,work,power,root,bin,sysconfig,cache/staging,lib,run}
    export PH_OPT=$W/opt PH_STATE=$W/state PH_CONFIG=$W/config PH_RUNTIME=$W/runtime PH_WORK=$W/work
    export PH_SYSTEM_LIB=$W/lib PH_SYSTEM_CACHE=$W/cache PH_SYSTEM_CONFIG=$W/sysconfig PH_SYSTEM_RUNTIME=$W/run
    export PH_UNIT_DIR=$W/units PH_PACMAN_LOCAL=$W/local PH_PACMAN_LOCK=$W/db.lck PH_STOCK_PREFIX=$W/root
    export PH_CCACHE=$W/bin/ccache PH_NOTIFY=$W/bin/notify-send PH_SYSTEMCTL=$W/bin/systemctl PH_PACMAN=$W/bin/pacman
    export PH_HOLDER=$W/holder PH_POWER=$W/power FAKE_WORLD=$W
    cat >"$W/bin/id" <<'EOF'
#!/bin/sh
case $1 in
    -u) echo "${FAKE_UID:-1000}" ;;
    *) exec /usr/bin/id "$@" ;;
esac
EOF
    cat >"$W/bin/systemctl" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$FAKE_WORLD/systemctl.log"
case $1 in
    start) exit "${SYSTEMCTL_RESULT:-0}" ;;
    --user) printf '%s\n' "${FAKE_KWIN_INVOCATION:-}" ;;
esac
EOF
    cat >"$W/bin/stat" <<'EOF'
#!/bin/sh
case $4 in
    "${FAKE_WRONG_OWNER_PATH:-}") echo '99999 755' ;;
    *) exec /usr/bin/stat "$@" ;;
esac
EOF
    chmod +x "$W"/bin/*
    fake_prog "$W/root/usr/bin/kwin_wayland_wrapper" stock-kwin
    fake_prog "$W/root/usr/bin/plasmashell" stock-plasmashell
    for pkg in kwin plasma-workspace kscreenlocker qt6-wayland libplasma qt6-base; do
        fake_pkg "$W/local" "$pkg" 6.8.3-1
    done
}

ph() { PATH=$W/bin:$PATH bash "$tool" "$@" 2>&1; }
root_ph() { FAKE_UID=0 ph "$@"; }
run_guard() { PATH=$W/bin:$PATH sh "$guard" "$@" 2>&1; }

new_stage() {
    candidate=$W/cache/staging/$1
    mkdir -p "$candidate/lib"
    fake_prog "$candidate/bin/kwin_wayland_wrapper" "patched-kwin-$1"
    fake_prog "$candidate/bin/plasmashell" "patched-shell-$1"
    printf '%s\n' "$W/local/"* | sed 's|.*/||' >"$candidate/STAMP"
    cp "$repo/config/session.env" "$candidate/ENV"
    printf 'rpath\n' >"$candidate/LAYOUT"
}

manifest() { /usr/bin/python3 -I "$helper" manifest "$candidate"; }
current() { readlink "$W/lib/current"; }
previous() { readlink "$W/lib/previous"; }

t publish-good
setup publish
new_stage b1
echo library >"$candidate/lib/libsample.so.1"
ln "$candidate/lib/libsample.so.1" "$candidate/lib/hardlink"
ln -s libsample.so.1 "$candidate/lib/libsample.so"
chmod 0777 "$candidate/lib/libsample.so.1" "$candidate/bin" "$candidate"
manifest
expect_contains "$(cat "$candidate/MANIFEST")" '0777 lib/libsample.so.1'
expect_contains "$(cat "$candidate/MANIFEST")" '0777 lib/libsample.so'
expect_contains "$(root_ph publish)" 'published b1'
expect_eq "$(current)" builds/b1
expect_eq "$(stat -c '%a' "$W/lib/builds/b1")" 755
expect_eq "$(stat -c '%a' "$W/lib/builds/b1/bin")" 755
expect_eq "$(stat -c '%a' "$W/lib/builds/b1/lib/libsample.so.1")" 755
expect_eq "$(stat -c '%u' "$W/lib/builds/b1/lib/libsample.so.1")" "$PH_ROOT_UID"
expect_eq "$(readlink "$W/lib/builds/b1/lib/libsample.so")" libsample.so.1
expect_eq "$(cat "$W/lib/builds/b1/lib/hardlink")" library
expect_eq "$(stat -c '%h' "$W/lib/builds/b1/lib/hardlink")" 1
expect_eq "$(stat -c '%a' "$W/lib/status" "$W/lib/logs/latest")" $'644\n644'
echo changed >"$candidate/lib/libsample.so.1"
expect_eq "$(cat "$W/lib/builds/b1/lib/libsample.so.1")" library

t newest-complete
new_stage b2
manifest
touch -d @1 "$W/cache/staging/b1"
mkdir "$W/cache/staging/incomplete"
new_stage b3.tmp
manifest
expect_contains "$(root_ph publish)" 'published b2'
expect_eq "$(current)" builds/b2
expect_eq "$(previous)" builds/b1

t rollback
expect_contains "$(root_ph rollback)" 'rollback: current b1, previous b2'
expect_eq "$(current)" builds/b1
expect_eq "$(previous)" builds/b2
root_ph publish >/dev/null
expect_eq "$(current)" builds/b1

reject() {
    local message=$1 out
    if out=$(root_ph publish); then
        bad "publish succeeded: $out"
    else
        expect_contains "$out" "$message"
    fi
    expect_contains "$(cat "$W/lib/status")" "last failure: publish rejected ${candidate##*/}"
    expect_eq "$(current)" builds/b1
    expect_eq "$(previous)" builds/b2
    [[ ! -e $W/lib/builds/${candidate##*/} ]] && ok || bad 'rejected build was copied'
    mv "$candidate" "$W/cache/rejected-${candidate##*/}"
}

bad_stage() {
    t "reject-$1"
    new_stage "bad-$1"
    manifest
    touch -d @2 "$W/cache/staging/b2"
}

bad_stage extra
touch "$candidate/extra"
reject 'unlisted file'
bad_stage missing
rm "$candidate/ENV"
reject 'missing file'
bad_stage hash
echo changed >>"$candidate/ENV"
reject 'hash mismatch'
bad_stage mode
chmod o+w "$candidate/ENV"
reject 'mode mismatch'
bad_stage absolute
ln -s /etc/passwd "$candidate/lib/absolute"
printf '%s 0777 lib/absolute\n' "$(printf %s /etc/passwd | sha256sum | cut -d' ' -f1)" >>"$candidate/MANIFEST"
reject 'absolute symlink'
bad_stage escape
ln -s ../../outside "$candidate/lib/escape"
printf '%s 0777 lib/escape\n' "$(printf %s ../../outside | sha256sum | cut -d' ' -f1)" >>"$candidate/MANIFEST"
reject 'leaves the build'
bad_stage chained-escape
ln -s .. "$candidate/lib/pivot"
ln -s pivot/../outside "$candidate/lib/escape"
printf '%s 0777 lib/pivot\n' "$(printf %s .. | sha256sum | cut -d' ' -f1)" >>"$candidate/MANIFEST"
printf '%s 0777 lib/escape\n' "$(printf %s pivot/../outside | sha256sum | cut -d' ' -f1)" >>"$candidate/MANIFEST"
reject 'leaves the build'
bad_stage fifo
mkfifo "$candidate/fifo"
reject 'special file'
bad_stage setuid
chmod u+s "$candidate/bin/plasmashell"
reject 'setuid or setgid'
bad_stage setgid
chmod g+s "$candidate/bin"
reject 'setuid or setgid'
bad_stage hardlink
ln "$candidate/ENV" "$W/cache/outside"
reject 'hard link to outside'
bad_stage hardlink-symlink
ln -s ENV "$candidate/link"
manifest
ln -P "$candidate/link" "$W/cache/outside-symlink"
reject 'hard link to outside'
bad_stage manifest-symlink
mv "$candidate/MANIFEST" "$W/cache/external-manifest"
ln -s ../../external-manifest "$candidate/MANIFEST"
reject "unsafe 'MANIFEST'"
bad_stage stale
printf 'kwin-6.8.2-1\n' >>"$candidate/STAMP"
manifest
reject 'kwin-6.8.2-1 is not installed'
bad_stage incomplete-stamp
sed -i '/^qt6-base-/d' "$candidate/STAMP"
manifest
reject 'STAMP missing required packages: qt6-base'
bad_stage package-lock
touch "$PH_PACMAN_LOCK"
reject 'package update in progress'
rm "$PH_PACMAN_LOCK"

# When the sandbox or account cannot create a special file, simulate its stat
# mode while exercising the same publisher used by the root command.
reject_special_metadata() {
    local name=$1 kind=$2 out rc
    touch "$candidate/$name"
    out=$(/usr/bin/python3 -I - "$helper" "$candidate" "$PH_ROOT_UID" "$name" "$kind" <<'PY' 2>&1
import os
from pathlib import Path
import runpy
import stat
import sys

publish = runpy.run_path(sys.argv[1])["publish"]
candidate = Path(sys.argv[2])
entry = (candidate / sys.argv[4]).stat()
kind = getattr(stat, sys.argv[5])
real_fstat = os.fstat

def fake_fstat(fd):
    info = real_fstat(fd)
    if (info.st_dev, info.st_ino) == (entry.st_dev, entry.st_ino):
        fields = list(info)
        fields[0] = kind | 0o600
        return os.stat_result(fields)
    return info

os.fstat = fake_fstat
work = candidate.parents[1]
world = work.parent
sys.exit(publish(world / "lib", work, world / "local", world / "db.lck", int(sys.argv[3]), set()))
PY
    )
    rc=$?
    expect_eq "$rc" 1
    expect_contains "$out" "special file '$name'"
    expect_contains "$(cat "$W/lib/status")" "last failure: publish rejected ${candidate##*/}"
    expect_eq "$(current)" builds/b1
    expect_eq "$(previous)" builds/b2
    mv "$candidate" "$W/cache/rejected-${candidate##*/}"
}

bad_stage socket
if (cd "$candidate" && /usr/bin/python3 -I -c 'import socket; sock = socket.socket(socket.AF_UNIX); sock.bind("socket")') 2>/dev/null; then
    reject 'special file'
else
    reject_special_metadata socket S_IFSOCK
fi
bad_stage block-device
reject_special_metadata device S_IFBLK
bad_stage device
reject_special_metadata device S_IFCHR

t failure-status
expect_contains "$(ph status)" "last failure: publish rejected bad-device"
printf 'run-1\nfailed-build\nfailed gating test\n' >"$PH_SYSTEM_RUNTIME/build-failure"
mkdir -p "$W/cache/runs/failed-build/logs"
echo 'details from test' >"$W/cache/runs/failed-build/logs/step-tests.log"
out=$(INVOCATION_ID=run-1 SERVICE_RESULT=exit-code EXIT_CODE=exited EXIT_STATUS=1 root_ph publish --build-failed)
expect_contains "$out" 'build failed: failed gating test'
expect_contains "$(ph status)" 'last failure: build failed: failed gating test'
expect_eq "$(cat "$W/lib/logs/failed-build/step-tests.log")" 'details from test'

t retention
touch -d @1 "$W/cache/staging/b2"
for i in 3 4 5 6 7; do
    new_stage "b$i"
    manifest
    touch -d "@$i" "$candidate"
    expect_contains "$(root_ph publish)" "published b$i"
done
expect_eq "$(find "$W/lib/builds" -mindepth 1 -maxdepth 1 -type d | wc -l)" 5
expect_eq "$(current)" builds/b7
expect_eq "$(previous)" builds/b6
expect_contains "$(ph status)" 'last failure: build failed: failed gating test'

t root-only
for op in enable disable publish rollback; do
    if out=$(ph "$op"); then bad "$op ran unprivileged"; else expect_contains "$out" 'requires root'; fi
done
expect_eq "$(root_ph build)" ''
expect_eq "$(tail -n 1 "$W/systemctl.log")" 'start plasma-handoff-build.service'
SYSTEMCTL_RESULT=7 root_ph build >/dev/null
expect_eq "$?" 7
[[ ! -e $W/cache/state ]] && ok || bad 'root executed the build pipeline'

t guard-disabled-by-default
out=$(run_guard kwin --xwayland)
expect_contains "$out" 'system handoff is disabled'
expect_contains "$out" 'RAN stock-kwin --xwayland'
expect_contains "$(ph status)" 'enabled: no'

t guard-enabled
root_ph enable
printf 'lock=off\nstartup_wallpaper=off\nbuild_on_battery=no\n' >"$W/sysconfig/plasma-handoff.conf"
out=$(run_guard kwin --xwayland)
expect_contains "$out" 'RAN patched-kwin-b7 --xwayland'
expect_not_contains "$out" 'ENV KWIN_EXPERIMENTAL_MANAGED_LOCK_WALLPAPER'
expect_eq "$(cat "$W/state/attempts/b7.kwin")" 1
expect_contains "$(ph status)" 'enabled: yes'
expect_contains "$(ph status)" 'next login, kwin: patched:'
PH_GUARD_DRY_RUN=1 run_guard kwin >/dev/null
expect_eq "$(cat "$W/state/attempts/b7.kwin")" 1

t guard-kill-switches
for where in "$W/config" "$W/sysconfig"; do
    touch "$where/disabled"
    out=$(run_guard kwin --xwayland)
    expect_contains "$out" "kill switch $where/disabled present"
    expect_contains "$out" 'RAN stock-kwin --xwayland'
    rm "$where/disabled"
done

t guard-ownership
build=$W/lib/builds/b7
for file in "$build" "$build/bin/kwin_wayland_wrapper" "$W/lib/builds" "$W/lib" "$build/bin"; do
    out=$(FAKE_WRONG_OWNER_PATH=$file run_guard kwin --xwayland)
    expect_contains "$out" 'unsafe ownership'
    expect_contains "$out" 'RAN stock-kwin --xwayland'
    chmod g+w "$file"
    out=$(run_guard kwin --xwayland)
    expect_contains "$out" 'unsafe ownership'
    expect_contains "$out" 'RAN stock-kwin --xwayland'
    chmod g-w "$file"
done

t guard-external-program
mv "$build/bin/kwin_wayland_wrapper" "$W/cache/program"
ln -s "$W/cache/program" "$build/bin/kwin_wayland_wrapper"
expect_contains "$(run_guard kwin --xwayland)" 'unsafe ownership, permissions or target'
mv -fT "$W/cache/program" "$build/bin/kwin_wayland_wrapper"

t guard-existing-checks
mv "$W/local/kwin-6.8.3-1" "$W/cache/updated-package"
expect_contains "$(run_guard kwin --xwayland)" 'package changed'
mv "$W/cache/updated-package" "$W/local/kwin-6.8.3-1"
echo 2 >"$W/state/attempts/b7.kwin"
expect_contains "$(run_guard kwin --xwayland)" '2 patched starts without a healthy session'
root_ph disable
expect_contains "$(run_guard kwin --xwayland)" 'system handoff is disabled'

t build-stages-only
setup build
export PH_HOOKS=$repo/tests/maint-hooks.sh FAKE_DIR=$W FAKE_PLASMASHELL=/usr/bin/true
export FAKE_LIB=$(readlink -f /usr/lib/libz.so.1)
printf '#!/bin/sh\nexit 0\n' >"$W/bin/pacman"
chmod +x "$W/bin/pacman"
expect_contains "$(ph build)" 'build: staged'
expect_eq "$(ls "$W/lib")" ''
expect_eq "$(ls "$W/state")" ''
candidate=$(find "$W/cache/staging" -mindepth 1 -maxdepth 1 -type d)
expect_contains "$(cat "$candidate/MANIFEST")" '0755 bin/kwin_wayland_wrapper'
expect_contains "$(root_ph publish)" "published ${candidate##*/}"
expect_eq "$(current)" "builds/${candidate##*/}"
expect_contains "$(ph build)" 'up to date'

t system-battery-settings
setup battery
export FAKE_DIR=$W
printf '#!/bin/sh\nexit 0\n' >"$W/bin/pacman"
chmod +x "$W/bin/pacman"
mkdir "$W/power/AC"
echo Mains >"$W/power/AC/type"
echo 0 >"$W/power/AC/online"
expect_contains "$(ph build)" 'on battery; rebuild deferred'
echo build_on_battery=yes >"$W/sysconfig/plasma-handoff.conf"
expect_contains "$(ph build)" 'build: staged'

t idle-command-boundary
setup priority
export FAKE_DIR=$W PH_HOOKS=$W/hooks PH_NO_NICE=0
cat >"$W/hooks" <<'EOF'
source "$FAKE_WORLD/base-hooks"
step_sources() { idle_command git fetch --tags; }
step_tests() { timeout 30 gating-test; }
EOF
ln -s "$repo/tests/maint-hooks.sh" "$W/base-hooks"
touch "$W/real-build"
for op in chrt nice ionice cmake git timeout gating-test; do
    cat >"$W/bin/$op" <<'EOF'
#!/bin/sh
name=${0##*/}
printf '%s %s priority=%s\n' "$name" "$*" "${BUILD_PRIORITY:-normal}" >>"$FAKE_WORLD/priority"
case $name in
    chrt) shift 2; BUILD_PRIORITY=idle exec "$@" ;;
    nice | ionice) shift 2; exec "$@" ;;
    timeout) shift; exec "$@" ;;
esac
EOF
done
chmod +x "$W"/bin/*
ph build >/dev/null
expect_eq "$(grep -c '^chrt --idle 0 nice -n 19 ionice -c 3 ' "$W/priority")" 7
expect_contains "$(cat "$W/priority")" 'git fetch --tags priority=idle'
expect_eq "$(grep -c '^cmake -S .* priority=idle$' "$W/priority")" 3
expect_eq "$(grep -c '^cmake --build .* priority=idle$' "$W/priority")" 3
expect_contains "$(cat "$W/priority")" 'cmake --install'
expect_contains "$(cat "$W/priority")" 'timeout 30 gating-test priority=normal'
expect_contains "$(cat "$W/priority")" 'gating-test  priority=normal'
rm "$W/priority"
rm "$W/cache/state/failed/"*
PH_NO_NICE=1 ph build >/dev/null
expect_not_contains "$(cat "$W/priority")" 'priority=idle'
expect_contains "$(cat "$W/priority")" 'cmake --build'

t packaged-symlink
setup installed
app=$PH_STOCK_PREFIX/usr/lib/plasma-handoff
mkdir -p "$app"
install -m755 "$tool" "$guard" "$app/"
install -m644 "$helper" "$app/publish.py"
cp -a "$repo/config" "$app/"
symlink=$PH_STOCK_PREFIX/usr/bin/plasma-handoff
ln -s ../lib/plasma-handoff/plasma-handoff "$symlink"
new_stage packaged
manifest
packaged() {
    env -u PLASMA_HANDOFF_MODE -u PH_HOOKS PATH="$W/bin:$PATH" FAKE_UID=0 "$symlink" "$@" 2>&1
}
expect_contains "$(packaged publish)" 'published packaged'
expect_eq "$(current)" builds/packaged
expect_contains "$(packaged status)" 'enabled: no'
expect_contains "$(packaged status)" 'stock: system handoff is disabled'
expect_contains "$(env -u PLASMA_HANDOFF_MODE PH_GUARD_DRY_RUN=1 "$app/guard" kwin)" 'stock: system handoff is disabled'
expect_eq "$(packaged build)" ''
expect_eq "$(tail -n 1 "$W/systemctl.log")" 'start plasma-handoff-build.service'

setup_deps() {
    setup "$1"
    export PH_HOOKS=$W/hooks PH_NO_NICE=1
    cat >"$W/hooks" <<'EOF'
step_sources() { :; }
step_wallpaper_data() { :; }
step_tests() { :; }
step_stage() { fail 'fixture reached staging' retry; }
EOF
    cat >"$W/bin/cmake" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$FAKE_WORLD/cmake.log"
EOF
    chmod +x "$W/bin/cmake"
}

t missing-deps
setup_deps missing-deps
out=$(DEPS_SEED= ph build)
expect_contains "$out" 'missing build dependencies: plasma-wayland-protocols vulkan-headers'
[[ ! -e $W/cmake.log ]] && ok || bad 'compiled without the required packages or a bundle'

t system-deps
setup_deps system-deps
fake_pkg "$W/local" plasma-wayland-protocols 1.23.0-1
fake_pkg "$W/local" vulkan-headers 1:1.4.363.0-1
out=$(DEPS_SEED= ph build)
expect_contains "$out" 'fixture reached staging'
inputs=$(cat "$W/cache/runs/"*/INPUTS)
expect_contains "$inputs" 'dependencies: system packages'
expect_contains "$inputs" 'dep plasma-wayland-protocols 1.23.0-1'
expect_contains "$inputs" 'dep vulkan-headers 1:1.4.363.0-1'
expect_not_contains "$(cat "$W/cmake.log")" 'CMAKE_PREFIX_PATH'
expect_contains "$(cat "$W/cmake.log")" "-DVulkan_INCLUDE_DIR=$PH_STOCK_PREFIX/usr/include"

t seeded-bundle-in-user-mode
setup_deps seeded-bundle
mkdir -p "$W/seed/prefix" "$W/seed/vulkan-headers/include"
out=$(PLASMA_HANDOFF_MODE=user DEPS_SEED=$W/seed ph maint)
expect_contains "$out" 'fixture reached staging'
inputs=$(cat "$W/work/runs/"*/INPUTS)
expect_contains "$inputs" "dependencies: bundle $W/work/deps"
expect_contains "$inputs" 'dep vulkan-headers unknown'
expect_contains "$(cat "$W/cmake.log")" "-DCMAKE_PREFIX_PATH=$W/work/deps/prefix"
expect_contains "$(cat "$W/cmake.log")" "-DVulkan_INCLUDE_DIR=$W/work/deps/vulkan-headers/include"

t cached-bundle-precedence
setup_deps cached-bundle
mkdir -p "$W/cache/deps/prefix" "$W/cache/deps/vulkan-headers/include"
fake_pkg "$W/local" plasma-wayland-protocols 1.23.0-1
fake_pkg "$W/local" vulkan-headers 1:1.4.363.0-1
printf 'bundled-protocols\n' >"$W/cache/deps/plasma-wayland-protocols.commit"
printf 'bundled-vulkan\n' >"$W/cache/deps/vulkan-headers.commit"
out=$(DEPS_SEED= ph build)
expect_contains "$out" 'fixture reached staging'
inputs=$(cat "$W/cache/runs/"*/INPUTS)
expect_contains "$inputs" "dependencies: bundle $W/cache/deps"
expect_contains "$inputs" 'dep plasma-wayland-protocols bundled-protocols'
expect_contains "$inputs" 'dep vulkan-headers bundled-vulkan'
expect_contains "$(cat "$W/cmake.log")" "-DCMAKE_PREFIX_PATH=$W/cache/deps/prefix"

t mirror-seed-override
setup mirror-seed
export PLASMA_HANDOFF_DATA=$W/data PH_HOOKS=$W/hooks
mkdir -p "$W/data" "$W/offline mirrors/kwin.git" "$W/configured/"{kwin,plasma-workspace}.git
cp -a "$repo/config" "$W/data/"
ln -s "$repo/patches" "$repo/tests" "$W/data/"
printf 'COMPONENT_SEED[kwin]=%q\nCOMPONENT_SEED[plasma-workspace]=%q\n' \
    "$W/configured/kwin.git" "$W/configured/plasma-workspace.git" >>"$W/data/config/stack.conf"
cat >"$W/hooks" <<'EOF'
step_deps() { fail 'fixture reached dependencies' retry; }
EOF
cat >"$W/bin/git" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_WORLD/git.log"
if [[ $1 == clone ]]; then
    mkdir -p "${!#}"
elif [[ $3 == rev-parse ]]; then
    echo fake-commit
fi
EOF
chmod +x "$W/bin/git"
out=$(PLASMA_HANDOFF_SEED_DIR="$W/offline mirrors" ph build)
expect_contains "$out" 'fixture reached dependencies'
trace=$(cat "$W/git.log")
expect_contains "$trace" "clone -q --mirror $W/offline mirrors/kwin.git "
expect_contains "$trace" "clone -q --mirror $W/configured/plasma-workspace.git "
expect_contains "$trace" 'clone -q --mirror https://invent.kde.org/plasma/kscreenlocker.git '
expect_contains "$trace" 'remote set-url origin https://invent.kde.org/plasma/kwin.git'
expect_not_contains "$trace" "$W/configured/kwin.git"
: >"$W/git.log"
out=$(PLASMA_HANDOFF_MODE=user PLASMA_HANDOFF_SEED_DIR="$W/offline mirrors" ph maint)
expect_contains "$out" 'fixture reached dependencies'
expect_contains "$(cat "$W/git.log")" "clone -q --mirror $W/configured/kwin.git "
expect_not_contains "$(cat "$W/git.log")" "$W/offline mirrors"

finish
