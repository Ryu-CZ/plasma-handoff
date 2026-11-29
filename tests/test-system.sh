#!/usr/bin/env bash
# System paths and root-only dispatch are exercised in scratch space as this uid.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

tool=$repo/bin/plasma-handoff
guard=$repo/bin/guard
helper=$repo/lib/publish.py
export PLASMA_HANDOFF_MODE=system PH_TEST=1 PH_ROOT_UID=$(id -u) PH_NO_NICE=1
unset PH_HOOKS PLASMA_HANDOFF_DATA PLASMA_HANDOFF_GREETER_PATCH_DIR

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
    local id=$1
    if [[ ${2:-session} == greeter ]]; then
        candidate=$W/cache/greeter/staging/$id
        mkdir -p "$candidate/lib"
        fake_prog "$candidate/kwin_wayland" "greeter-kwin-$id"
        fake_prog "$candidate/plasma-login-wallpaper" "greeter-wallpaper-$id"
        echo 'kwin library fixture' >"$candidate/libkwin.so.6"
        printf '%s\n' "$W/local/"* | sed 's|.*/||' >"$candidate/PACKAGES"
        return
    fi
    candidate=$W/cache/staging/$id
    mkdir -p "$candidate/lib"
    fake_prog "$candidate/bin/kwin_wayland_wrapper" "patched-kwin-$1"
    fake_prog "$candidate/bin/plasmashell" "patched-shell-$1"
    printf '%s\n' "$W/local/"* | sed 's|.*/||' >"$candidate/STAMP"
    cp "$repo/config/session.env" "$candidate/ENV"
    printf 'rpath\n' >"$candidate/LAYOUT"
}

manifest() { /usr/bin/python3 -I "$helper" manifest "$candidate"; }
current() { readlink "$W/lib/${1:-}current"; }
previous() { readlink "$W/lib/${1:-}previous"; }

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
    if out=$(root_ph publish "$reject_flavour"); then
        bad "publish succeeded: $out"
    else
        expect_contains "$out" "$message"
    fi
    expect_rejection
    mv "$candidate" "$W/cache/rejected-${candidate##*/}"
}

expect_rejection() {
    expect_contains "$(cat "$W/lib/${reject_prefix}status")" "last failure: publish rejected ${candidate##*/}"
    expect_eq "$(current "$reject_prefix")" "$reject_tree/b1"
    expect_eq "$(previous "$reject_prefix")" "$reject_tree/b2"
    [[ ! -e $W/lib/$reject_tree/${candidate##*/} ]] && ok || bad 'rejected build was copied'
}

bad_stage() {
    t "$reject_flavour-reject-$1"
    new_stage "bad-$1" "$reject_flavour"
    manifest
    touch -d @2 "${candidate%/*}/b2"
}

# When the sandbox or account cannot create a special file, simulate its stat
# mode while exercising the same publisher used by the root command.
reject_special_metadata() {
    local name=$1 kind=$2 out rc
    touch "$candidate/$name"
    out=$(/usr/bin/python3 -I - "$helper" "$candidate" "$PH_ROOT_UID" "$name" "$kind" "$reject_flavour" <<'PY' 2>&1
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
world = Path(os.environ["FAKE_WORLD"])
sys.exit(publish(world / "lib", work, world / "local", world / "db.lck", int(sys.argv[3]), set(), sys.argv[6]))
PY
    )
    rc=$?
    expect_eq "$rc" 1
    expect_contains "$out" "special file '$name'"
    expect_rejection
    mv "$candidate" "$W/cache/rejected-${candidate##*/}"
}

run_rejection_checks() {
    local reject_flavour=$1 reject_prefix= reject_tree=builds
    local reject_inventory=STAMP reject_payload=ENV reject_executable=bin/plasmashell
    if [[ $reject_flavour == greeter ]]; then
        reject_prefix=greeter-
        reject_tree=greeter
        reject_inventory=PACKAGES
        reject_payload=kwin_wayland
        reject_executable=plasma-login-wallpaper
    fi
    bad_stage extra
    touch "$candidate/extra"
    reject 'unlisted file'
    bad_stage missing
    rm "$candidate/$reject_payload"
    reject 'missing file'
    bad_stage hash
    echo changed >>"$candidate/$reject_payload"
    reject 'hash mismatch'
    bad_stage mode
    chmod o+w "$candidate/$reject_payload"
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
    chmod u+s "$candidate/$reject_executable"
    reject 'setuid or setgid'
    bad_stage setgid
    chmod g+s "$candidate/lib"
    reject 'setuid or setgid'
    bad_stage hardlink
    ln "$candidate/$reject_payload" "$W/cache/outside"
    reject 'hard link to outside'
    bad_stage hardlink-symlink
    ln -s "$reject_payload" "$candidate/link"
    manifest
    ln -P "$candidate/link" "$W/cache/outside-symlink"
    reject 'hard link to outside'
    bad_stage manifest-symlink
    mv "$candidate/MANIFEST" "$W/cache/external-manifest"
    ln -s ../../external-manifest "$candidate/MANIFEST"
    reject "unsafe 'MANIFEST'"
    bad_stage stale
    printf 'kwin-6.8.2-1\n' >>"$candidate/$reject_inventory"
    manifest
    reject 'kwin-6.8.2-1 is not installed'
    bad_stage incomplete-stamp
    sed -i '/^qt6-wayland-/d' "$candidate/$reject_inventory"
    manifest
    reject "$reject_inventory missing required packages: qt6-wayland"
    bad_stage package-lock
    touch "$PH_PACMAN_LOCK"
    reject 'package update in progress'
    rm "$PH_PACMAN_LOCK"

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
}

run_rejection_checks session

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
install -m644 "$repo/lib/greeter.sh" "$app/"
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

t greeter-shares-kwin-mirror
fake_pkg "$W/local" plasma-login-manager 6.8.3-1
mkdir "$W/offline mirrors/plasma-login-manager.git"
printf 'mytheme\n' >"$W/mytheme.patch"
root_ph greeter add-patch kwin "$W/mytheme.patch" >/dev/null
: >"$W/git.log"
out=$(PLASMA_HANDOFF_SEED_DIR="$W/offline mirrors" ph build)
expect_eq "$?" 10
expect_eq "$(grep -Fc "clone -q --shared --no-checkout $W/cache/git/kwin.git " "$W/git.log")" 2
expect_contains "$(cat "$W/git.log")" "clone -q --mirror $W/offline mirrors/plasma-login-manager.git "
expect_contains "$(cat "$W/git.log")" "$W/cache/greeter/runs/"
expected_patch_order=$(cat "$repo/patches/greeter/kwin/series" "$W/sysconfig/patches/greeter/kwin/series")
applied=$(sed -n 's|^patch kwin [0-9]* .*/\([^/]*\) sha256 .*|\1|p' "$W/cache/greeter/runs/"*/INPUTS | tail -n "$(wc -l <<<"$expected_patch_order")")
expect_eq "$applied" "$expected_patch_order"

t greeter-rejections
unset PH_HOOKS PLASMA_HANDOFF_DATA
setup greeter-rejections
fake_pkg "$W/local" plasma-login-manager 6.8.3-1
new_stage b1 greeter
manifest
expect_contains "$(root_ph publish greeter)" 'greeter: published b1'
touch -d @1 "$candidate"
new_stage b2 greeter
manifest
expect_contains "$(root_ph publish greeter)" 'greeter: published b2'
expect_contains "$(root_ph rollback greeter)" 'greeter-rollback: current b1, previous b2'
run_rejection_checks greeter
expect_eq "$(current 2>/dev/null)" ''

setup_flavours() {
    setup "$1"
    fake_pkg "$W/local" plasma-login-manager 6.8.3-1
    fake_pkg "$W/local" kdecoration 6.8.3-1
    fake_pkg "$W/local" kconfig 6.99.0-1
    export PH_HOOKS=$W/hooks FAKE_DIR=$W FAKE_PLASMASHELL=/usr/bin/true
    export FAKE_LIB=$(readlink -f /usr/lib/libz.so.1)
    export PH_NO_NICE=1 PLASMA_HANDOFF_DATA=$W/data
    mkdir "$W/data"
    cp -a "$repo"/{config,patches} "$W/data/"
    ln -s "$repo/tests" "$W/data/tests"
    ln -s "$repo/tests/maint-hooks.sh" "$W/maint-hooks.sh"
    cat >"$W/hooks" <<'EOF'
source "$FAKE_WORLD/maint-hooks.sh"
wait_quiet() { echo 'fixture load'; }
EOF
    cat >"$W/bin/cmake" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$FAKE_WORLD/cmake.log"
[[ $1 == --build ]] || exit 0
mkdir -p "$2/bin"
if [[ ${2##*/} == kwin ]]; then
    cp "$FAKE_WORLD/bin/kwin-smoke" "$2/bin/kwin_wayland"
    printf 'fixture libkwin\n' >"$2/bin/libkwin.so.6"
else
    cp "$FAKE_WORLD/bin/wallpaper-smoke" "$2/bin/plasma-login-wallpaper"
    if [[ " $* " == *' plasma-login-greeter '* ]]; then
        cp /usr/bin/true "$2/bin/plasma-login-greeter"
    fi
fi
EOF
    cat >"$W/bin/ldd" <<'EOF'
#!/usr/bin/env bash
copy=${!#}
[[ $copy == */greeter/staging/* ]] || exec /usr/bin/ldd "$@"
[[ $1 == -r && $LD_LIBRARY_PATH == "${copy%/*}" ]] || exit 1
printf '%s\n' "${copy##*/}" >>"$FAKE_WORLD/ldd.log"
if [[ $copy == */kwin_wayland ]]; then
    printf '123: binding file %s [0] to /usr/lib/libQt6Core.so.6 [0]: normal symbol api [Qt_6_PRIVATE_API]\n' "$copy" >"$LD_DEBUG_OUTPUT.fixture"
    printf '123: binding file %s [0] to /usr/lib/ignore.so [0]: normal symbol \140QtPrivate\047\n' "$copy" >>"$LD_DEBUG_OUTPUT.fixture"
elif [[ $copy == */plasma-login-wallpaper ]]; then
    printf '123: binding file %s [0] to /usr/lib/libkdecoration.so.3 [0]: normal symbol \140KDecorationPrivate\047\n' "$copy" >"$LD_DEBUG_OUTPUT.fixture"
elif [[ $copy == */plasma-login-greeter ]]; then
    printf '123: binding file %s [0] to /usr/lib/libKF6ConfigCore.so.6 [0]: normal symbol \140KConfigPrivate\047\n' "$copy" >"$LD_DEBUG_OUTPUT.fixture"
fi
EOF
    cat >"$W/bin/pacman" <<'EOF'
#!/usr/bin/env bash
case $1 in
    -Qo) exit 0 ;;
    -Qqo)
        [[ " $* " == *' /usr/lib/libQt6Core.so.6 '* && " $* " == *' /usr/lib/libkdecoration.so.3 '* ]] || exit 1
        printf '%s\n' qt6-base kdecoration
        if [[ " $* " == *' /usr/lib/libKF6ConfigCore.so.6 '* ]]; then printf '%s\n' kconfig; fi
        ;;
    *) exit 1 ;;
esac
EOF
    cat >"$W/bin/dbus-run-session" <<'EOF'
#!/bin/sh
[ "$1" = -- ] || exit 1
shift
exec "$@"
EOF
    cat >"$W/bin/kwin-smoke" <<'EOF'
#!/usr/bin/env bash
[[ " $* " == *' --virtual '* && " $* " == *' --exit-with-session '* ]] || exit 1
[[ $(head -n 1 "$KWIN_LOGIN_VM_WALLPAPER") == P3 ]] || exit 1
[[ ! -e $FAKE_WORLD/greeter-test-fails ]] || exit 0
echo 'logout-holder backdrop: first paint'
EOF
    cat >"$W/bin/wallpaper-smoke" <<'EOF'
#!/bin/sh
[ "$QT_QPA_PLATFORM" = offscreen ] || exit 1
touch "$XDG_RUNTIME_DIR/wallpaper-ready"
exec sleep 20
EOF
    cat >"$W/bin/gdbus" <<'EOF'
#!/usr/bin/env bash
[[ $* == 'wait --session --timeout 10 org.kde.plasma.wallpaper' ]] || exit 1
for _ in {1..20}; do
    [[ ! -e $XDG_RUNTIME_DIR/wallpaper-ready ]] || exit 0
    sleep 0.05
done
exit 1
EOF
    chmod +x "$W"/bin/*
}

t build-both-flavours
setup_flavours dual
out=$(INVOCATION_ID=initial ph build)
expect_eq "$?" 0
expect_eq "$(grep -c 'build: staged' <<<"$out")" 2
out=$(INVOCATION_ID=initial root_ph publish)
expect_eq "$?" 0
session_first=$(current)
greeter_first=$(current greeter-)
greeter=$W/lib/$greeter_first
expect_contains "$session_first" builds/
expect_contains "$greeter_first" greeter/
expect_eq "$(cat "$greeter/PACKAGES")" $'kdecoration-6.8.3-1\nkwin-6.8.3-1\nplasma-login-manager-6.8.3-1\nqt6-base-6.8.3-1\nqt6-wayland-6.8.3-1'
expect_contains "$(cat "$greeter/MANIFEST")" '0755 kwin_wayland'
expect_contains "$(cat "$greeter/MANIFEST")" '0755 plasma-login-wallpaper'
expect_contains "$(cat "$greeter/MANIFEST")" '0644 LOCAL_PATCHES'
expect_eq "$(cat "$greeter/LOCAL_PATCHES")" ''
[[ ! -e $greeter/plasma-login-greeter ]] && ok || bad 'published an unsolicited greeter binary'
expect_contains "$(cat "$greeter/TESTS")" 'gating kwin pass'
expect_contains "$(cat "$greeter/TESTS")" 'gating wallpaper pass'
expect_eq "$(cat "$W/ldd.log")" $'kwin_wayland\nlibkwin.so.6\nplasma-login-wallpaper'
expect_contains "$(cat "$W/cmake.log")" '--target plasma-login-wallpaper'
out=$(ph status)
expect_contains "$out" $'session:\nlast result:'
expect_contains "$out" $'greeter:\nlast result:'
expect_contains "$out" "greeter-current:  ${greeter_first##*/}"

t greeter-series-validation
greeter_series=$W/data/patches/greeter/kwin/series
printf 'missing-greeter.patch\n' >>"$greeter_series"
out=$(INVOCATION_ID=bad-series ph build)
expect_eq "$?" 10
expect_contains "$out" "up to date: ${session_first##*/}"
expect_contains "$out" 'missing-greeter.patch listed in patches/greeter/kwin/series'
sed -i '$d' "$greeter_series"

t greeter-key-independence
greeter_patch=$W/data/patches/greeter/plasma-login-manager/plasma-login-manager-6.8.3-logout-vm-wallpaper.patch
session_patch=$W/data/patches/kwin/kwin-6.8.3-splash-hold.patch
echo 'fixture changed the greeter patch' >>"$greeter_patch"
out=$(INVOCATION_ID=greeter-update ph build)
expect_eq "$?" 0
expect_contains "$out" "up to date: ${session_first##*/}"
expect_eq "$(grep -c 'build: staged' <<<"$out")" 1
out=$(INVOCATION_ID=greeter-update root_ph publish)
expect_eq "$?" 0
expect_eq "$(current)" "$session_first"
greeter_second=$(current greeter-)
expect_eq "$(previous greeter-)" "$greeter_first"
expect_not_contains "$greeter_second" "$greeter_first"
expect_contains "$(root_ph rollback greeter)" "greeter-rollback: current ${greeter_first##*/}"
expect_eq "$(current greeter-)" "$greeter_first"
expect_eq "$(previous greeter-)" "$greeter_second"
expect_eq "$(current)" "$session_first"

t greeter-gate-failure-publishes-session
echo 'fixture changed the greeter again' >>"$greeter_patch"
echo 'fixture changed session' >>"$session_patch"
touch "$W/greeter-test-fails"
out=$(INVOCATION_ID=greeter-fails ph build)
expect_eq "$?" 10
expect_contains "$out" 'greeter kwin smoke test failed'
out=$(INVOCATION_ID=greeter-fails root_ph publish)
expect_eq "$?" 1
expect_contains "$out" 'greeter: build failed: greeter kwin smoke test failed'
expect_eq "$(current greeter-)" "$greeter_first"
session_second=$(current)
expect_not_contains "$session_second" "$session_first"
expect_eq "$(previous)" "$session_first"
expect_contains "$(cat "$W/lib/status")" "published ${session_second##*/}"
expect_contains "$(cat "$W/lib/greeter-status")" 'last failure: build failed: greeter kwin smoke test failed'

t session-gate-failure-publishes-greeter
rm "$W/greeter-test-fails"
echo 'fixture changed the greeter to retry' >>"$greeter_patch"
echo 'fixture changed session to fail' >>"$session_patch"
touch "$W/tests-fail"
out=$(INVOCATION_ID=session-fails ph build)
expect_eq "$?" 10
expect_contains "$out" 'tests failed: private-colour'
out=$(INVOCATION_ID=session-fails root_ph publish)
expect_eq "$?" 1
expect_contains "$out" 'greeter: published '
expect_eq "$(current)" "$session_second"
expect_not_contains "$(current greeter-)" "$greeter_first"
expect_eq "$(previous greeter-)" "$greeter_first"
expect_contains "$(cat "$W/lib/status")" 'last failure: build failed: tests failed: private-colour'

t local-greeter-patch-commands
setup_flavours local-patches
export PLASMA_HANDOFF_GREETER_PATCH_DIR="$W/sysconfig/redirected tree/greeter"
local_component=$PLASMA_HANDOFF_GREETER_PATCH_DIR/plasma-login-manager
theme=$W/mytheme.patch
mkdir -p "$local_component"
printf 'fixture mytheme\n' >"$theme"
chmod 0600 "$theme"
out=$(ph greeter add-patch plasma-login-manager "$theme")
expect_eq "$?" 1
expect_contains "$out" 'requires root'
out=$(root_ph greeter add-patch plasma-login-manager "$theme")
expect_eq "$?" 0
expect_contains "$out" 'The next plasma-handoff build applies it.'
expect_eq "$(cat "$local_component/series")" mytheme.patch
expect_eq "$(cat "$local_component/mytheme.patch")" 'fixture mytheme'
expect_eq "$(stat -c '%u:%g %a' "$local_component/mytheme.patch")" "${PH_ROOT_UID}:$(id -g) 644"
expect_contains "$(ph status)" 'local greeter patch: plasma-login-manager/mytheme.patch'
out=$(root_ph greeter add-patch plasma-login-manager "$theme")
expect_eq "$?" 1
expect_contains "$out" 'already exists'
cp -- "$theme" "$W/#mytheme.patch"
out=$(root_ph greeter add-patch plasma-login-manager "$W/#mytheme.patch")
expect_eq "$?" 2
expect_contains "$out" 'invalid greeter patch name'
out=$(root_ph greeter remove-patch plasma-login-manager ../mytheme.patch)
expect_eq "$?" 2
expect_contains "$out" 'invalid greeter patch name'

t local-greeter-patch-validation
for unsafe in "$W/sysconfig" "${PLASMA_HANDOFF_GREETER_PATCH_DIR%/*}" "$PLASMA_HANDOFF_GREETER_PATCH_DIR" "$local_component" "$local_component/series" "$local_component/mytheme.patch"; do
    chmod g+w "$unsafe"
    out=$(INVOCATION_ID=unsafe ph build)
    expect_eq "$?" 10
    expect_contains "$out" "unsafe local greeter patch"
    expect_contains "$out" "$unsafe"
    chmod g-w "$unsafe"
done
out=$(FAKE_WRONG_OWNER_PATH="$local_component/mytheme.patch" INVOCATION_ID=owner ph build)
expect_eq "$?" 10
expect_contains "$out" "unsafe local greeter patch file"
printf '../mytheme.patch\n' >>"$local_component/series"
out=$(INVOCATION_ID=bad-local-series ph build)
expect_eq "$?" 10
expect_contains "$out" "invalid file name '../mytheme.patch'"
sed -i '$d' "$local_component/series"

t local-greeter-patch-build-and-fingerprint
out=$(INVOCATION_ID=local ph build)
expect_eq "$?" 0
expect_contains "$out" 'build: staged'
out=$(INVOCATION_ID=local root_ph publish)
expect_eq "$?" 0
local_first=$(current greeter-)
greeter=$W/lib/$local_first
expect_eq "$(cat "$greeter/LOCAL_PATCHES")" plasma-login-manager
expect_contains "$(cat "$greeter/MANIFEST")" '0755 plasma-login-greeter'
expect_contains "$(cat "$greeter/PACKAGES")" 'kconfig-6.99.0-1'
expect_contains "$(cat "$greeter/TESTS")" 'gating ldd-plasma-login-greeter pass'
expect_contains "$(cat "$W/cmake.log")" '--target plasma-login-wallpaper plasma-login-greeter'
out=$(INVOCATION_ID=unchanged-local ph build)
expect_eq "$?" 0
expect_contains "$out" "up to date: ${local_first##*/}"
echo 'changed mytheme' >>"$local_component/mytheme.patch"
out=$(INVOCATION_ID=updated-local ph build)
expect_eq "$?" 0
expect_eq "$(grep -c 'build: staged' <<<"$out")" 1
out=$(INVOCATION_ID=updated-local root_ph publish)
expect_eq "$?" 0
expect_eq "$(previous greeter-)" "$local_first"
expect_not_contains "$(current greeter-)" "$local_first"
expect_not_contains "$(cat "$W/lib/$(current greeter-)/KEY")" "$(cat "$greeter/KEY")"

t local-greeter-remove
printf '# mytheme fixture\n  mytheme.patch  \n' >"$local_component/series"
out=$(root_ph greeter remove-patch plasma-login-manager mytheme.patch)
expect_eq "$?" 0
expect_contains "$out" 'The next plasma-handoff build omits it.'
expect_eq "$(cat "$local_component/series")" '# mytheme fixture'
[[ ! -e $local_component/mytheme.patch ]] && ok || bad 'removed patch still exists'
expect_contains "$(ph status)" 'local greeter patches: none'
out=$(INVOCATION_ID=removed-local ph build)
expect_eq "$?" 0
out=$(INVOCATION_ID=removed-local root_ph publish)
expect_eq "$?" 0
expect_eq "$(cat "$W/lib/$(current greeter-)/LOCAL_PATCHES")" ''
[[ ! -e $W/lib/$(current greeter-)/plasma-login-greeter ]] && ok || bad 'greeter executable remained in new bundle'

t interrupted-greeter-publishes-completed-session
unset PH_HOOKS PLASMA_HANDOFF_DATA PLASMA_HANDOFF_GREETER_PATCH_DIR
setup interrupted
new_stage ready-session
manifest
printf 'stopped\ngreeter\n' >"$PH_SYSTEM_RUNTIME/build-flavour"
out=$(INVOCATION_ID=stopped SERVICE_RESULT=timeout EXIT_CODE=killed EXIT_STATUS=TERM root_ph publish --build-failed)
expect_eq "$?" 0
expect_contains "$out" 'published ready-session'
expect_contains "$out" 'greeter: build failed: timeout killed TERM'
expect_eq "$(current)" builds/ready-session
expect_eq "$(current greeter- 2>/dev/null)" ''

finish
