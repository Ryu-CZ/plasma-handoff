#!/usr/bin/env bash
# Run from guest.sh on a disposable package-test boot.
set -uo pipefail
dmi=/sys/class/dmi/id/product_name
if [[ $EUID != 0 || ! -r $dmi || $(<"$dmi") != plasma-handoff-build-guest ]]; then
    echo 'FAIL package-run: this script requires the root shell of the build test guest' >&2
    exit 1
fi
run=${1:-}
if [[ ! $run =~ ^package-[0-9]{8}T[0-9]{6}$ ]]; then
    echo 'FAIL package-run: expected a package run name from vm/run.sh' >&2
    exit 2
fi

payload=$(dirname -- "$(realpath -- "$0")")
work=/mnt/plasma-handoff-work
if ! mkdir -p "$work" || ! { mountpoint -q "$work" || mount /dev/vdc "$work"; }; then
    echo 'FAIL package-run: could not mount the guest work disk' >&2
    exit 1
fi
out=$work/results/$run
logs=$out/logs
mkdir -p "$logs" || exit 1
summary=$out/summary
: >"$summary" || exit 1

package=$payload/plasma-handoff.pkg.tar.zst
app=/usr/lib/plasma-handoff
tool=/usr/bin/plasma-handoff
state=/var/lib/plasma-handoff
builds=$state/builds
cache=/var/cache/plasma-handoff
conf=/etc/plasma-handoff
unit=plasma-handoff-build.service
timer=plasma-handoff-build.timer
user_units=/usr/lib/systemd/user
kwin_dropin=$user_units/plasma-kwin_wayland.service.d/50-plasma-handoff.conf
shell_dropin=$user_units/plasma-plasmashell.service.d/50-plasma-handoff.conf
health=plasma-handoff-health.service
tester_home= tester_runtime= published=
greeter= greeter_home= greeter_runtime=
greeter_start=$app/holder/greeter-start
greeter_outputs=/var/lib/plasmalogin/.config/kwinoutputconfig.json
theme_dir=/usr/local/lib/mytheme
theme_roles=(wallpaper greeter)
theme_dropins=(
    /etc/systemd/user/plasma-wallpaper.service.d/70-mytheme.conf
    /etc/systemd/user/plasma-login.service.d/70-mytheme.conf
)
theme_created_files=() theme_created_dirs=()
theme_ready=no
greeter_patch=plasma-handoff-vm-fixture.patch
greeter_patch_added=no
greeter_files=(
    /usr/lib/systemd/system/plasma-handoff-logout-holder.service
    /usr/lib/systemd/system/plasmalogin.service.d/50-plasma-handoff.conf
    "$user_units/plasma-login-kwin_wayland.service.d/80-plasma-handoff.conf"
    "$user_units/plasma-wallpaper.service.d/80-plasma-handoff.conf"
    "$user_units/plasma-login.service.d/80-plasma-handoff.conf"
    /etc/xdg/plasma-workspace/shutdown/plasma-handoff-logout-holder
    /usr/share/polkit-1/rules.d/60-plasma-handoff.rules
)
failed=0

# An unsigned local artifact on the read-only payload is the only package source.
cat >"$out/pacman.conf" <<'EOF'
[options]
LocalFileSigLevel = Never
EOF
pacman_offline=(pacman --config "$out/pacman.conf")

fail() { reason=$*; return 1; }

check() {
    local name=$1 reason=
    shift
    if "$@"; then
        printf 'PASS %s%s\n' "$name" "${reason:+ ($reason)}" | tee -a "$summary"
    else
        printf 'FAIL %s: %s\n' "$name" "${reason:-see logs}" | tee -a "$summary"
        failed=1
        return 1
    fi
}

unit_journal() { journalctl -b -u "$unit" --no-pager -o short-monotonic; }
trap 'unit_journal >"$logs/unit.log" 2>&1 || :' EXIT

test_install() {
    [[ -f $package ]] || fail 'package missing from payload; rebuild with PACKAGE=' || return 1
    # The initial install also fires the hook. Hold the first build until the
    # stock checks and seed setup are complete. Reinstall tests the live hook.
    systemctl mask --runtime "$unit" >"$logs/install-mask.log" 2>&1 ||
        fail 'could not hold the build service (install-mask.log)' || return 1
    if ! "${pacman_offline[@]}" -U --noconfirm "$package" >"$logs/install.log" 2>&1; then
        local -a deps=()
        local missing
        mapfile -t deps < <(bsdtar -xOf "$package" .PKGINFO | sed -n 's/^depend = //p')
        if ((${#deps[@]})); then
            "${pacman_offline[@]}" -T "${deps[@]}" >"$logs/missing-dependencies.log" 2>>"$logs/install.log" || :
            missing=$(paste -sd ' ' "$logs/missing-dependencies.log")
            [[ -z $missing ]] || fail "missing dependencies: $missing" || return 1
        fi
        fail 'offline pacman -U failed (install.log)'
        return 1
    fi
    cp "$kwin_dropin" "$out/kwin-dropin.conf" 2>"$logs/save-dropin.log" || :
}

test_files() {
    local file
    for file in "$tool" "$app/plasma-handoff" "$app/guard" "$greeter_start" \
        "$app/holder/bin/startplasma-login-wayland" "$app/tests/greeter-smoke.sh"; do
        [[ -x $file ]] || fail "missing executable $file" || return 1
    done
    for file in "/usr/lib/systemd/system/$unit" "/usr/lib/systemd/system/$timer" \
        "$kwin_dropin" "$shell_dropin" "$user_units/$health" "$user_units/plasma-workspace.target.wants/$health" \
        /usr/share/libalpm/hooks/90-plasma-handoff.hook "$app/greeter.sh" "${greeter_files[@]}"; do
        [[ -f $file ]] || fail "missing $file" || return 1
    done
    getent passwd plasma-handoff >"$logs/build-user.log" || fail 'sysusers did not create plasma-handoff' || return 1
    [[ $(cut -d: -f6 "$logs/build-user.log") == "$cache" ]] || fail 'build user has the wrong home' || return 1
    for file in "$builds" "$conf"; do
        [[ -d $file && $(stat -c '%u:%g %a' "$file") == '0:0 755' ]] || fail "expected $file to be root:root 0755" || return 1
    done
}

prepare_tester() {
    [[ -z $tester_runtime ]] || return 0
    local uid runtime
    id tester >/dev/null 2>&1 || useradd --create-home tester >>"$logs/tester.log" 2>&1 ||
        fail 'could not create tester (tester.log)' || return 1
    uid=$(id -u tester) || return 1
    ((uid >= 1000 && uid < 65534)) || fail "tester is not a regular user (uid $uid)" || return 1
    tester_home=$(getent passwd tester | cut -d: -f6)
    runtime=/run/user/$uid
    install -d -m0700 -o tester -g "$(id -gn tester)" "$runtime" >>"$logs/tester.log" 2>&1 ||
        fail 'could not create tester runtime directory (tester.log)' || return 1
    tester_runtime=$runtime
}

as_tester() {
    timeout -k 3s 20s runuser -u tester -- env -i PATH=/usr/bin:/bin HOME="$tester_home" \
        XDG_RUNTIME_DIR="$tester_runtime" USER=tester LOGNAME=tester "$@"
}

test_not_enabled() {
    [[ ! -e $conf/enabled && ! -L $conf/enabled ]] || fail 'enabled marker present' || return 1
    local timer_state
    timer_state=$(systemctl is-enabled "$timer" 2>"$logs/timer.log") || :
    [[ $timer_state == disabled ]] || fail "expected a disabled timer, got ${timer_state:-no state} (timer.log)" || return 1
    prepare_tester || return 1
    as_tester "$tool" status >"$logs/status-before-build.log" 2>&1 &&
        grep -Fxq 'enabled: no' "$logs/status-before-build.log" || fail 'status failed for tester (status-before-build.log)'
}

test_guard_stock() {
    local log=$1 expected=$2
    prepare_tester || return 1
    as_tester "$app/guard" kwin --version >"$log" 2>&1 || :
    grep -Fq "plasma-handoff guard[kwin]: stock: $expected" "$log" || fail "missing stock decision or reason (${log##*/})"
}

test_guard_before_build() {
    [[ ! -e $state/current && ! -L $state/current ]] || fail 'current exists before the build check' || return 1
    test_guard_stock "$logs/guard-stock-before-build.log" 'system handoff is disabled'
}

test_build() {
    local seeds=$cache/seeds dropin=/run/systemd/system/$unit.d build bad component
    local -a components=(kwin plasma-workspace kscreenlocker)
    if pacman -Q plasma-login-manager >/dev/null 2>&1; then
        components+=(plasma-login-manager)
    fi
    for component in "${components[@]}"; do
        [[ -d $payload/home/.cache/plasma-handoff-maint/git/$component.git ]] ||
            fail "payload is missing $component.git" || return 1
    done
    # Copy out of the read-only payload so Git sees build-user-owned mirrors.
    {
        mkdir -p "$seeds" "$dropin" &&
            cp -a "$payload/home/.cache/plasma-handoff-maint/git/." "$seeds/" &&
            chown -R "plasma-handoff:$(id -gn plasma-handoff)" "$seeds" &&
            printf '[Service]\nEnvironment=PLASMA_HANDOFF_SEED_DIR=%s\n' "$seeds" >"$dropin/50-offline-seeds.conf" &&
            systemctl unmask --runtime "$unit" && systemctl daemon-reload
    } >"$logs/build-setup.log" 2>&1 || fail 'could not prepare the build service (build-setup.log)' || return 1

    if ! timeout -k 10s 60m systemctl start "$unit" >"$logs/build-start.log" 2>&1; then
        systemctl stop --no-block "$unit" >>"$logs/build-start.log" 2>&1 || :
        unit_journal >"$logs/build-journal.log" 2>&1 || :
        fail 'build service failed or timed out after 60 minutes (build-journal.log)'
        return 1
    fi
    unit_journal >"$logs/build-journal.log" 2>&1 || :
    systemctl show -p Result -p ExecMainStatus "$unit" >"$logs/build-result.log" || return 1
    grep -Fxq 'Result=success' "$logs/build-result.log" || fail 'unit result was not success (build-result.log)' || return 1
    build=$(readlink -e "$state/current") || fail 'current is missing after build' || return 1
    [[ -L $state/current && -d $build && ${build%/*} == "$builds" ]] || fail "current points outside builds: $build" || return 1
    bad=$(find "$build" \( ! -user root -o ! -group root -o \( ! -type l -perm /022 \) \) -print -quit) || return 1
    [[ -z $bad ]] || fail "wrong ownership or writable by group or others: $bad" || return 1
    "$tool" status >"$logs/status-after-build.log" 2>&1 &&
        grep -Fq "published ${build##*/}" "$logs/status-after-build.log" || fail 'status did not record publication (status-after-build.log)' || return 1
    cp "$build/"{INPUTS,STAMP,TESTS} "$logs/" 2>"$logs/build-metadata.log" || :
    published=$build
}

test_guard_patched() {
    [[ -n $published ]] || fail 'requires a published build' || return 1
    prepare_tester || return 1
    "$tool" enable >"$logs/enable.log" 2>&1 || fail 'enable failed (enable.log)' || return 1
    as_tester "$app/guard" kwin --version >"$logs/guard-patched.log" 2>&1 || :
    grep -Fq "plasma-handoff guard[kwin]: patched: $published/bin/kwin_wayland_wrapper " "$logs/guard-patched.log" ||
        fail 'missing patched decision for current (guard-patched.log)'
}

test_guard_tamper() {
    [[ -n $published && -e $conf/enabled ]] || fail 'requires an enabled published build' || return 1
    local binary=$published/bin/kwin_wayland_wrapper mode rc=0 log=$logs/guard-tamper.log
    mode=$(stat -c '%a' "$binary") || return 1
    chmod g+w "$binary" || fail 'could not make the patched binary group writable' || return 1
    as_tester "$app/guard" kwin --version >"$log" 2>&1 || :
    chmod "$mode" "$binary" || rc=$?
    ((rc == 0)) || fail 'could not restore the patched binary mode' || return 1
    grep -Eq 'guard\[kwin\]: stock: .*unsafe ownership, permissions or target for bin/kwin_wayland_wrapper' "$log" ||
        fail 'missing stock permission decision (guard-tamper.log)'
}

test_publish_reject() {
    [[ -n $published ]] || fail 'requires a published build' || return 1
    local candidate=$cache/staging/vm-tamper rc=0
    if ! { cp -a "$published" "$candidate" && printf '\n# tampered by package test\n' >>"$candidate/ENV" && touch "$candidate"; }; then
        rm -rf -- "${candidate:?}"
        fail 'could not prepare the tampered stage'
        return 1
    fi
    "$tool" publish >"$logs/publish-reject.log" 2>&1 || rc=$?
    rm -rf -- "${candidate:?}" || fail 'could not remove tampered stage before reinstall' || return 1
    ((rc != 0)) || fail 'publish accepted the tampered stage' || return 1
    [[ $(readlink -e "$state/current") == "$published" ]] || fail 'current changed after rejection' || return 1
    "$tool" status >"$logs/status-after-reject.log" 2>&1 &&
        grep -Fq "last failure: publish rejected vm-tamper: hash mismatch for 'ENV'" "$logs/status-after-reject.log" ||
        fail 'status did not record the hash rejection (status-after-reject.log)'
}

test_hook() {
    [[ -n $published ]] || fail 'requires a published build to check the unchanged key' || return 1
    local cursor deadline active result previous
    previous=$(readlink "$state/previous") || previous=
    journalctl --sync || :
    cursor=$(journalctl -b -u "$unit" -n 1 --show-cursor --no-pager -o cat | sed -n 's/^-- cursor: //p')
    [[ -n $cursor ]] || fail 'no journal cursor before reinstall' || return 1
    "${pacman_offline[@]}" -U --noconfirm "$package" >"$logs/reinstall.log" 2>&1 || fail 'reinstall failed (reinstall.log)' || return 1
    grep -Fq 'Queue the Plasma handoff build' "$logs/reinstall.log" || fail 'pacman did not report the hook (reinstall.log)' || return 1

    deadline=$((SECONDS + 180))
    while ((SECONDS < deadline)); do
        journalctl -b -u "$unit" --after-cursor="$cursor" --no-pager -o cat >"$logs/hook-journal.log" 2>&1 || return 1
        active=$(systemctl show -p ActiveState --value "$unit")
        result=$(systemctl show -p Result --value "$unit")
        if [[ $active == inactive && $result == success ]] && grep -Fxq "up to date: ${published##*/}" "$logs/hook-journal.log"; then
            [[ $(readlink -e "$state/current") == "$published" && $(readlink "$state/previous" 2>/dev/null) == "$previous" ]] ||
                fail 'hook changed the build pointers' || return 1
            if grep -Fq 'maint: building ' "$logs/hook-journal.log"; then
                fail 'hook rebuilt the unchanged inputs (hook-journal.log)'
                return 1
            fi
            return 0
        fi
        [[ $active != failed ]] || fail 'hook build service failed (hook-journal.log)' || return 1
        sleep 2
    done
    fail 'no completed up-to-date invocation after reinstall (hook-journal.log)'
}

test_rollback() {
    local before previous
    if [[ ! -L $state/previous ]]; then
        reason='skipped: no previous build'
        return 0
    fi
    before=$(readlink -e "$state/current") && previous=$(readlink -e "$state/previous") ||
        fail 'could not resolve current and previous' || return 1
    "$tool" rollback >"$logs/rollback.log" 2>&1 || fail 'rollback failed (rollback.log)' || return 1
    [[ $(readlink -e "$state/current") == "$previous" && $(readlink -e "$state/previous") == "$before" ]] ||
        fail 'rollback did not swap current and previous'
}

test_greeter_build() {
    local bad
    greeter=$(readlink -e "$state/greeter-current") || fail 'greeter-current is missing after build' || return 1
    [[ -L $state/greeter-current && ${greeter%/*} == "$state/greeter" && -x $greeter/kwin_wayland && -f $greeter/libkwin.so.6 &&
        -x $greeter/plasma-login-wallpaper && -s $greeter/PACKAGES ]] || fail 'greeter build is incomplete' || return 1
    [[ -f $greeter/LOCAL_PATCHES && ! -s $greeter/LOCAL_PATCHES && ! -e $greeter/plasma-login-greeter ]] ||
        fail 'unexpected local patches or greeter executable in the clean guest' || return 1
    bad=$(find "$state/greeter-current" "$state/greeter" -maxdepth 0 \
        \( ! -user root -o ! -group root -o \( ! -type l -perm /022 \) \) -print -quit) || return 1
    [[ -n $bad ]] || bad=$(find "$greeter" \( ! -user root -o ! -group root -o -perm /022 \) -print -quit) || return 1
    [[ -z $bad ]] || fail "greeter ownership or permissions are unsafe: $bad" || return 1
    grep -Fq "published ${greeter##*/}" "$state/greeter-status" || fail 'greeter status did not record publication' || return 1
    cp "$greeter/PACKAGES" "$logs/greeter-PACKAGES" &&
        cp "$greeter/TESTS" "$logs/greeter-TESTS"
}

greeter_decision() {
    local role=$1 log=$2 expected=$3 uid
    local -a args=()
    shift 3
    if [[ $role == kwin ]]; then args=(--version); fi
    if [[ -z $greeter_runtime ]]; then
        uid=$(id -u plasmalogin) && greeter_home=$(getent passwd plasmalogin | cut -d: -f6) &&
            install -d -m0700 -o plasmalogin -g "$(id -gn plasmalogin)" "/run/user/$uid" ||
            fail 'could not prepare the plasmalogin user' || return 1
        greeter_runtime=/run/user/$uid
    fi
    timeout -k 3s 20s runuser -u plasmalogin -- env -i PATH=/usr/bin:/bin HOME="$greeter_home" \
        XDG_RUNTIME_DIR="$greeter_runtime" USER=plasmalogin LOGNAME=plasmalogin \
        "$@" "$greeter_start" "$role" "${args[@]}" >"$log" 2>&1 || :
    grep -Fq "greeter-start[$role]: $expected" "$log" || fail "missing $role decision (${log##*/})"
}

test_greeter_refused_v7() {
    local fake=/usr/local/bin/startplasma-login-wayland rc=0
    [[ ! -e $fake && ! -L $fake ]] || fail "v7 fixture already exists: $fake" || return 1
    mkdir -p "${fake%/*}" && (set -o noclobber; : >"$fake") || fail 'could not create v7 fixture' || return 1
    "$tool" greeter enable >"$logs/greeter-refused-v7.log" 2>&1 || rc=$?
    rm -- "$fake" || fail 'could not remove v7 fixture' || return 1
    ((rc != 0)) && [[ ! -e $conf/greeter-enabled && ! -L $conf/greeter-enabled ]] &&
        grep -Fq "$fake" "$logs/greeter-refused-v7.log" &&
        grep -Fq 'sudo bash ./install.sh --restore' "$logs/greeter-refused-v7.log" ||
        fail 'greeter did not refuse the v7 fixture (greeter-refused-v7.log)'
}

test_greeter_enable() {
    "$tool" greeter enable >"$logs/greeter-enable.log" 2>&1 &&
        [[ $(stat -c '%u:%g %a' "$conf/greeter-enabled") == '0:0 644' ]] &&
        "$tool" greeter status >>"$logs/greeter-enable.log" 2>&1 &&
        grep -Fxq 'greeter enabled: yes' "$logs/greeter-enable.log" ||
        fail 'greeter was not enabled (greeter-enable.log)'
}

test_greeter_stale() {
    local fixture rc=0
    local -a fixture_env
    [[ -n $greeter ]] || fail 'requires a published greeter build' || return 1
    fixture=$(mktemp -d "$out/stale-greeter.XXXXXX") || return 1
    if ! { chmod 755 "$fixture" && mkdir "$fixture/greeter" &&
        cp -a "$greeter" "$fixture/greeter/stale" &&
        sed -i 's/^kwin-.*/kwin-0-0/' "$fixture/greeter/stale/PACKAGES" &&
        ln -s greeter/stale "$fixture/greeter-current"; }; then
        rm -rf -- "${fixture:?}"
        fail 'could not prepare a stale decision fixture'
        return 1
    fi
    fixture_env=(PH_TEST=1 PH_STOCK_PREFIX=/ PH_SYSTEM_LIB="$fixture" PH_SYSTEM_CONFIG="$conf"
        PH_ROOT_UID=0 PH_PACMAN_LOCAL=/var/lib/pacman/local PH_PACMAN_LOCK=/var/lib/pacman/db.lck)
    greeter_decision kwin "$logs/greeter-stale.log" 'stock: package changed: kwin-0-0 is not installed' "${fixture_env[@]}" || rc=$?
    rm -rf -- "${fixture:?}" || fail 'could not remove the stale greeter fixture' || return 1
    return "$rc"
}

test_greeter_theme_fallback() {
    local i role dropin dir program notice log
    local enable_log=$logs/greeter-theme-enable.log
    [[ -n $greeter && -f $conf/greeter-enabled ]] || fail 'requires an enabled greeter build' || return 1
    mkdir -m 0755 -- "$theme_dir" || fail "could not create $theme_dir" || return 1
    theme_created_dirs+=("$theme_dir")
    for i in "${!theme_roles[@]}"; do
        role=${theme_roles[i]}
        program=$theme_dir/plasma-login-$role
        dropin=${theme_dropins[i]}
        dir=${dropin%/*}
        if [[ ! -d $dir ]]; then
            mkdir -m 0755 -- "$dir" || fail "could not create $dir" || return 1
            theme_created_dirs+=("$dir")
        fi
        [[ ! -e $dropin && ! -L $dropin ]] || fail "theme drop-in already exists: $dropin" || return 1
        theme_created_files+=("$program" "$dropin")
        printf '#!/bin/sh\necho "mytheme %s"\nexit 0\n' "${program##*/}" >"$program" &&
            chmod 0755 -- "$program" &&
            printf '[Service]\nExecStart=\nExecStart=%s\n' "$program" >"$dropin" &&
            chmod 0644 -- "$dropin" || fail "could not install the $role theme fixture" || return 1
    done
    theme_ready=yes
    for i in "${!theme_roles[@]}"; do
        role=${theme_roles[i]}
        program=$theme_dir/plasma-login-$role
        dropin=${theme_dropins[i]}
        log=$logs/greeter-theme-$role.log
        notice="$dropin overrides the program and the build has no local plasma-login-manager patches; running $program"
        greeter_decision "$role" "$log" "$notice" &&
            grep -Fxq "mytheme ${program##*/}" "$log" ||
            fail "missing $role theme notice or script output (${log##*/})" || return 1
    done
    "$tool" greeter enable >"$enable_log" 2>&1 || fail 'greeter enable failed with theme installed (greeter-theme-enable.log)' || return 1
    for dropin in "${theme_dropins[@]}"; do
        grep -Fq "$dropin overrides the program" "$enable_log" ||
            fail "greeter enable did not name $dropin (greeter-theme-enable.log)" || return 1
    done
}

test_greeter_local_patch() {
    local build binary role fixture=$out/$greeter_patch
    [[ -n $greeter && -f $conf/greeter-enabled ]] || fail 'requires an enabled greeter build' || return 1
    [[ $theme_ready == yes ]] || fail 'requires both theme fixtures' || return 1
    cat >"$fixture" <<'EOF' || return 1
diff --git a/src/frontend/greeter/plasma-handoff-vm-fixture.txt b/src/frontend/greeter/plasma-handoff-vm-fixture.txt
new file mode 100644
--- /dev/null
+++ b/src/frontend/greeter/plasma-handoff-vm-fixture.txt
@@ -0,0 +1 @@
+Plasma handoff VM fixture
EOF
    "$tool" greeter add-patch plasma-login-manager "$fixture" >"$logs/greeter-add-patch.log" 2>&1 ||
        fail 'greeter add-patch failed (greeter-add-patch.log)' || return 1
    greeter_patch_added=yes
    "$tool" status >"$logs/greeter-patch-status.log" 2>&1 &&
        grep -Fxq "local greeter patch: plasma-login-manager/$greeter_patch" "$logs/greeter-patch-status.log" ||
        fail 'status did not list the local patch (greeter-patch-status.log)' || return 1

    if ! timeout -k 10s 60m "$tool" build >"$logs/greeter-patch-build.log" 2>&1; then
        systemctl stop --no-block "$unit" >>"$logs/greeter-patch-build.log" 2>&1 || :
        unit_journal >"$logs/greeter-patch-journal.log" 2>&1 || :
        fail 'local patch build failed or timed out (greeter-patch-journal.log)'
        return 1
    fi
    unit_journal >"$logs/greeter-patch-journal.log" 2>&1 || :
    build=$(readlink -e "$state/greeter-current") &&
        [[ $build != "$greeter" && ${build%/*} == "$state/greeter" ]] ||
        fail 'local patch build did not publish a new greeter-current' || return 1
    printf '%s\n' plasma-login-manager | cmp -s - "$build/LOCAL_PATCHES" ||
        fail 'LOCAL_PATCHES must contain only plasma-login-manager' || return 1
    binary=$build/plasma-login-greeter
    [[ -f $binary && ! -L $binary && -x $binary && $(find "$binary" -user root ! -perm /022 -print) == "$binary" ]] ||
        fail 'bundled plasma-login-greeter is missing or has unsafe ownership or permissions' || return 1
    grep -Eq '^[0-9a-f]{64} [0-7]{4} plasma-login-greeter$' "$build/MANIFEST" ||
        fail 'MANIFEST does not list plasma-login-greeter' || return 1

    for role in "${theme_roles[@]}"; do
        greeter_decision "$role" "$logs/greeter-local-$role.log" "patched: $build/plasma-login-$role" || return 1
    done
    greeter_decision kwin "$logs/greeter-local-kwin.log" "patched: $build/kwin_wayland"
}

test_greeter_local_cleanup() {
    local rc=0 log=$logs/greeter-local-cleanup.log
    {
        if [[ $greeter_patch_added == yes ]]; then
            "$tool" greeter remove-patch plasma-login-manager "$greeter_patch" || rc=1
        fi
        if ((${#theme_created_files[@]})); then
            rm -f -- "${theme_created_files[@]}" || rc=1
        fi
        if ((${#theme_created_dirs[@]})); then
            rmdir -- "${theme_created_dirs[@]}" || rc=1
        fi
    } >"$log" 2>&1
    ((rc == 0)) || fail 'could not clean up the greeter fixtures (greeter-local-cleanup.log)'
}

test_greeter_disable() {
    local backup=$greeter_outputs.before-plasma-handoff
    local absent=$greeter_outputs.none-before-plasma-handoff
    local original=$out/greeter-outputs-original.json
    [[ ! -e $backup && ! -L $backup && ! -e $absent && ! -L $absent ]] ||
        fail 'greeter outputs fixture conflicts with a previous copy' || return 1
    install -d -m0700 -o plasmalogin -g "$(id -gn plasmalogin)" "${greeter_outputs%/*}" || return 1
    if [[ -f $greeter_outputs ]]; then
        cp -a -- "$greeter_outputs" "$backup" || return 1
    else
        printf '%s\n' '[{"name":"outputs","data":[]}]' >"$backup" || return 1
    fi
    cp "$backup" "$original" && printf '%s\n' '[]' >"$greeter_outputs" || return 1
    "$tool" greeter disable >"$logs/greeter-disable.log" 2>&1 &&
        [[ ! -e $conf/greeter-enabled && ! -L $conf/greeter-enabled && ! -e $backup ]] &&
        cmp -s "$original" "$greeter_outputs" ||
        fail 'greeter disable did not restore the outputs (greeter-disable.log)' || return 1
    greeter_decision kwin "$logs/greeter-stock-after-disable.log" 'stock: greeter is disabled'
}

test_remove() {
    local current previous build greeter_enabled=no
    current=$(readlink -e "$state/current") || current=
    previous=$(readlink -e "$state/previous") || previous=
    # Exercise pruning even on a first run with only a current build.
    if [[ -d $builds ]]; then
        mkdir "$builds/vm-unused" || fail 'could not create an unreferenced removal fixture' || return 1
    fi
    if [[ -n $greeter ]]; then
        "$tool" greeter enable >"$logs/greeter-enable-before-remove.log" 2>&1 ||
            fail 'could not enable greeter for the removal check' || return 1
        greeter_enabled=yes
    fi
    "${pacman_offline[@]}" -R --noconfirm plasma-handoff >"$logs/remove.log" 2>&1 || fail 'pacman removal failed (remove.log)' || return 1
    if [[ $greeter_enabled == yes ]]; then
        grep -Fq 'Greeter handoff disabled.' "$logs/remove.log" ||
            fail 'pre_remove did not disable the greeter (remove.log)' || return 1
    fi
    find "$state" "$conf" -maxdepth 2 -printf '%M %u:%g %p -> %l\n' >"$logs/remains.log" 2>&1 || :
    cat "$logs/remains.log"
    for build in "$app" "$cache" "$conf/enabled" "$conf/greeter-enabled" "${greeter_files[@]}"; do
        [[ ! -e $build && ! -L $build ]] || fail "removal left $build" || return 1
    done
    for build in "$builds"/*; do
        [[ ! -e $build || $build == "$current" || $build == "$previous" ]] || fail "unreferenced build left behind: $build" || return 1
    done
    [[ $(readlink -e "$state/current") == "$current" && $(readlink -e "$state/previous") == "$previous" ]] ||
        fail 'removal did not preserve the referenced builds'
}

test_guard_after_remove() {
    [[ ! -e $kwin_dropin && ! -e $shell_dropin ]] || fail 'packaged drop-ins still present' || return 1
    prepare_tester || return 1
    local body
    body=$(sed -n "s|^ExecStart=/bin/sh -c '\\(.*\\)' guard --xwayland$|\\1|p" "$out/kwin-dropin.conf") || return 1
    [[ -n $body ]] || fail 'could not read the saved KWin ExecStart line' || return 1
    # systemd passes literal dollar signs to the shell for each $$ in ExecStart.
    body=${body//\$\$/\$}
    as_tester /bin/sh -xc "$body" guard --xwayland >"$logs/guard-after-remove.log" 2>&1 || :
    grep -Fxq '+ exec /usr/bin/kwin_wayland_wrapper --xwayland' "$logs/guard-after-remove.log" ||
        fail 'saved drop-in did not exec the stock wrapper (guard-after-remove.log)'
}

{
    uname -a
    ls -l /dev/udmabuf
    getent group kvm
} >"$logs/guest.log" 2>&1
check install test_install || exit 1
check files test_files || :
check not-enabled test_not_enabled || :
check guard-stock-before-build test_guard_before_build || :
check build test_build || :
check guard-not-enabled test_guard_stock "$logs/guard-not-enabled.log" 'system handoff is disabled' || :
check guard-patched test_guard_patched || :
check guard-tamper test_guard_tamper || :
check publish-reject test_publish_reject || :
check hook test_hook || :
check rollback test_rollback || :
check greeter-build test_greeter_build || :
check greeter-start-stock-before-enable greeter_decision kwin "$logs/greeter-stock-before-enable.log" 'stock: greeter is disabled' || :
check greeter-enable-refused-v7 test_greeter_refused_v7 || :
check greeter-enable test_greeter_enable || :
check greeter-start-patched greeter_decision kwin "$logs/greeter-patched.log" "patched: $greeter/kwin_wayland" || :
check greeter-start-stale test_greeter_stale || :
check greeter-theme-fallback test_greeter_theme_fallback || :
check greeter-local-patch test_greeter_local_patch || :
check greeter-local-cleanup test_greeter_local_cleanup || :
check greeter-disable test_greeter_disable || :
[[ ! -d $state/logs ]] || cp -a "$state/logs" "$out/published-logs" || :
[[ ! -d $state/greeter-logs ]] || cp -a "$state/greeter-logs" "$out/greeter-logs" || :
check remove test_remove || :
check guard-after-remove test_guard_after_remove || :
cp /var/log/pacman.log "$logs/pacman.log" 2>/dev/null || :
exit "$failed"
