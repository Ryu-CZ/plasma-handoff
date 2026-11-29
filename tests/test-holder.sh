#!/usr/bin/env bash
# Run the launchers and root command against stubbed programs and paths.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

export PLASMA_HANDOFF_MODE=system PH_TEST=1 PH_ROOT_UID=$(id -u)
unset PH_HOOKS PLASMA_HANDOFF_DATA LD_LIBRARY_PATH KWIN_LOGIN_VM_WALLPAPER
W=$T/world
mkdir -p "$W"/{opt,state,local,units,runtime,work,power,cache,lib/greeter/b1,sysconfig,run,bin}
export PH_OPT=$W/opt PH_STATE=$W/state PH_CONFIG=$W/sysconfig PH_RUNTIME=$W/runtime PH_WORK=$W/work
export PH_SYSTEM_LIB=$W/lib PH_SYSTEM_CACHE=$W/cache PH_SYSTEM_CONFIG=$W/sysconfig PH_SYSTEM_RUNTIME=$W/run
export PH_UNIT_DIR=$W/units PH_PACMAN_LOCAL=$W/local PH_PACMAN_LOCK=$W/db.lck PH_STOCK_PREFIX=$W/root
export PH_CCACHE=$W/bin/ccache PH_NOTIFY=$W/bin/notify-send PH_SYSTEMCTL=$W/bin/systemctl PH_PACMAN=$W/bin/pacman
export PH_HOLDER=$W/holder PH_POWER=$W/power
export XDG_CONFIG_HOME=$W/user-config XDG_CONFIG_DIRS=$W/xdg
export FAKE_COMMANDS=$W/commands

stock=$PH_STOCK_PREFIX/usr/bin
systemd=$PH_STOCK_PREFIX/usr/lib/systemd/user
kwin_unit=$systemd/plasma-login-kwin_wayland.service
kwin_defaults='--no-lockscreen --no-global-shortcuts --no-kactivities --inputmethod plasma-keyboard --locale1'
build=$PH_SYSTEM_LIB/greeter/b1
pointer=$PH_SYSTEM_LIB/greeter-current
marker=$PH_SYSTEM_CONFIG/greeter-enabled
kill=$PH_SYSTEM_CONFIG/disabled
launcher=$repo/holder/greeter-start
hook=$repo/holder/logout-holder-hook
mkdir -p "$stock" "$systemd"

cat >"$W/bin/id" <<'EOF'
#!/bin/sh
case $1 in
    -u) echo "${FAKE_UID:-1000}" ;;
    *) exec /usr/bin/id "$@" ;;
esac
EOF
cat >"$W/bin/systemctl" <<'EOF'
#!/bin/sh
printf 'systemctl %s\n' "$*" >>"$FAKE_COMMANDS"
EOF
cat >"$stock/logger" <<'EOF'
#!/bin/sh
printf 'logger %s\n' "$*" >>"$FAKE_COMMANDS"
EOF
cat >"$stock/ldd" <<'EOF'
#!/bin/sh
printf 'ldd %s %s\n' "$*" "$LD_LIBRARY_PATH" >>"$FAKE_COMMANDS"
[ "$1" = -r ] && [ "$LD_LIBRARY_PATH" = "${2%/*}" ] || exit 2
case "${FAKE_LDD:-}" in
    missing) echo 'libfixture.so => not found' ;;
    undefined) echo 'undefined symbol: fixture' ;;
    failed) exit 3 ;;
    timeout) /usr/bin/sleep 4 ;;
esac
EOF
cat >"$stock/kreadconfig6" <<'EOF'
#!/bin/sh
case " $* " in
    *" --key WallpaperPluginId "*) echo "${FAKE_PLUGIN:-org.kde.image}" ;;
    *" --group Greeter --group Wallpaper --group org.kde.image --group General --key Image "*) echo "${FAKE_IMAGE:-}" ;;
    *) exit 2 ;;
esac
EOF
cat >"$stock/timeout" <<'EOF'
#!/bin/sh
printf 'timeout %s\n' "$*" >>"$FAKE_COMMANDS"
shift
exec "$@"
EOF
chmod +x "$stock"/* "$W/bin"/*
cp "$W/bin/systemctl" "$stock/systemctl"
fake_prog "$stock/kwin_wayland" stock-kwin
fake_prog "$stock/plasma-login-wallpaper" stock-wallpaper
fake_prog "$PH_STOCK_PREFIX/usr/lib/plasma-login-greeter" stock-greeter
fake_prog "$stock/vendor-wallpaper" vendor-wallpaper
fake_prog "$stock/startplasma-login-wayland" stock-starter
printf '[Service]\nExecStart=/usr/bin/kwin_wayland %s\n' "$kwin_defaults" >"$kwin_unit"
cat >"$systemd/plasma-wallpaper.service" <<'EOF'
[Service]
ExecStart=/usr/bin/vendor-wallpaper --vendor "with spaces"
[Install]
ExecStart=/usr/bin/invalid
EOF
printf '[Service]\nExecStart=/usr/lib/plasma-login-greeter\n' >"$systemd/plasma-login.service"
fake_prog "$build/kwin_wayland" patched-kwin
printf 'echo "ENV XDG_CONFIG_DIRS=$XDG_CONFIG_DIRS"\n' >>"$build/kwin_wayland"
fake_prog "$build/plasma-login-wallpaper" patched-wallpaper
: >"$build/libkwin.so.6"
for pkg in kwin qt6-wayland plasma-login-manager; do
    fake_pkg "$PH_PACMAN_LOCAL" "$pkg" 6.8.3-1
    echo "$pkg-6.8.3-1"
done >"$build/PACKAGES"
cp "$build/PACKAGES" "$W/packages"

ph() { PATH=$W/bin:$PATH bash "$repo/bin/plasma-handoff" "$@" 2>&1; }
root_ph() { FAKE_UID=0 ph "$@"; }
start() { "$launcher" "$@" 2>&1; }
expect_stock() {
    local output
    output=$(start kwin --probe)
    expect_contains "$output" "greeter-start[kwin]: stock: $1"
    expect_contains "$output" "RAN stock-kwin $kwin_defaults --probe"
    expect_contains "$output" 'ENV LD_LIBRARY_PATH=<unset>'
    expect_contains "$(cat "$FAKE_COMMANDS")" "logger -t plasma-handoff -- greeter-start[kwin]: stock: $1"
}
link_build() { ln -sfnT -- "$1" "$pointer"; }

t disabled-and-kill-switch
: >"$FAKE_COMMANDS"
expect_stock 'greeter is disabled'
expect_not_contains "$(cat "$FAKE_COMMANDS")" 'ldd'
output=$(LD_LIBRARY_PATH=inherited KWIN_LOGIN_VM_WALLPAPER=original start kwin --probe)
expect_contains "$output" 'ENV LD_LIBRARY_PATH=inherited'
expect_contains "$output" 'ENV KWIN_LOGIN_VM_WALLPAPER=original'
output=$(start wallpaper --probe)
expect_contains "$output" 'RAN vendor-wallpaper --vendor with spaces --probe'
mv "$systemd/plasma-wallpaper.service" "$W/vendor-unit"
expect_contains "$(start wallpaper --probe)" 'RAN stock-wallpaper --probe'
mv "$W/vendor-unit" "$systemd/plasma-wallpaper.service"
touch "$marker"
ln -s nonexistent "$kill"
expect_stock 'system kill switch is present'
rm -- "$kill"

t current-and-permissions
expect_stock 'no published greeter build'
link_build greeter/missing
expect_stock 'cannot resolve greeter-current'
link_build "$W"
expect_stock 'greeter-current points outside'
link_build greeter/b1
chmod g+w "$build"
expect_stock "unsafe ownership, permissions or type: $build"
chmod g-w "$build"
PH_ROOT_UID=$((PH_ROOT_UID + 1)) expect_stock "unsafe ownership, permissions or type: $PH_SYSTEM_LIB"
chmod o+w "$build/libkwin.so.6"
expect_stock "unsafe ownership, permissions or type: $build/libkwin.so.6"
chmod o-w "$build/libkwin.so.6"
ln -s kwin_wayland "$build/extra"
expect_stock "unsafe ownership, permissions or type: $build/extra"
rm -- "$build/extra"
chmod a-x "$build/plasma-login-wallpaper"
expect_stock 'missing or unusable greeter copy: plasma-login-wallpaper'
chmod +x "$build/plasma-login-wallpaper"

t package-validation
mv "$build/PACKAGES" "$W/moved"
expect_stock 'missing regular PACKAGES'
mv "$W/moved" "$build/PACKAGES"
printf 'broken\n' >>"$build/PACKAGES"
expect_stock 'malformed PACKAGES line'
sed 's/^kwin-.*/kwin-0-0/' "$W/packages" >"$build/PACKAGES"
expect_stock 'package changed: kwin-0-0 is not installed'
sed '/^kwin-/d' "$W/packages" >"$build/PACKAGES"
expect_stock 'PACKAGES missing required packages: kwin'
cp "$W/packages" "$build/PACKAGES"
touch "$PH_PACMAN_LOCK"
expect_stock 'package update in progress'
rm -- "$PH_PACMAN_LOCK"

t linkage-and-patched
FAKE_LDD=missing expect_stock 'kwin_wayland does not load: libfixture.so => not found'
FAKE_LDD=undefined expect_stock 'kwin_wayland does not load: undefined symbol: fixture'
FAKE_LDD=failed expect_stock 'ldd -r failed for kwin_wayland (exit 3)'
FAKE_LDD=timeout expect_stock 'ldd -r timed out for kwin_wayland'
expect_contains "$(FAKE_LDD=missing start wallpaper)" 'stock: plasma-login-wallpaper does not load'
expect_eq "$(FAKE_LDD=missing start --published)" ''
: >"$FAKE_COMMANDS"
mkdir "$PH_STOCK_PREFIX/saved"
touch "$PH_STOCK_PREFIX/saved/image one.jpg"
output=$(FAKE_IMAGE=file:///saved/image%20one.jpg start kwin --probe)
expect_contains "$output" "greeter-start[kwin]: patched: $build/kwin_wayland"
expect_contains "$output" "RAN patched-kwin $kwin_defaults --probe"
expect_contains "$output" "ENV LD_LIBRARY_PATH=$build"
expect_contains "$output" "ENV KWIN_LOGIN_VM_WALLPAPER=$PH_STOCK_PREFIX/saved/image one.jpg"
expect_contains "$output" "ENV XDG_CONFIG_DIRS=$repo/holder/xdg:$XDG_CONFIG_HOME/kdedefaults:$XDG_CONFIG_DIRS"
expect_contains "$(cat "$FAKE_COMMANDS")" "ldd -r $build/libkwin.so.6 $build"
expect_not_contains "$(FAKE_PLUGIN=other KWIN_LOGIN_VM_WALLPAPER=original start kwin)" 'ENV KWIN_LOGIN_VM_WALLPAPER='
output=$(start wallpaper --probe)
expect_contains "$output" "greeter-start[wallpaper]: patched: $build/plasma-login-wallpaper"
expect_contains "$output" 'RAN patched-wallpaper --vendor with spaces --probe'
expect_contains "$(cat "$FAKE_COMMANDS")" "ldd -r $build/plasma-login-wallpaper $build"

t drop-in-merge
wall_unit=plasma-wallpaper.service
etc_wall=$PH_STOCK_PREFIX/etc/systemd/user/$wall_unit.d
run_wall=$PH_STOCK_PREFIX/run/systemd/user/$wall_unit.d
lib_wall=$systemd/$wall_unit.d
mkdir -p "$etc_wall" "$run_wall" "$lib_wall"
fake_prog "$PH_STOCK_PREFIX/usr/local/lib/mytheme/plasma-login-wallpaper" mytheme-wallpaper
printf '[Service]\nExecStart=/bad/usr-lib\n' >"$lib_wall/70-mytheme.conf"
printf '[Service]\nExecStart=/bad/run\n' >"$run_wall/70-mytheme.conf"
printf '[Service]\nExecStart=\nExecStart=/usr/local/lib/mytheme/plasma-login-wallpaper "with spaces"\n' >"$etc_wall/70-mytheme.conf"
printf '[Service]\nExecStart=/bad/earlier\n' >"$lib_wall/60-earlier.conf"
printf '[Service]\nExecStart=/bad/shadowed-by-run\n' >"$lib_wall/75-unrelated.conf"
printf '[Service]\nEnvironment=THEME=1\n' >"$run_wall/75-unrelated.conf"
cp "$repo/units/user-system/$wall_unit.d/80-plasma-handoff.conf" "$lib_wall/"
printf '[Service]\nExecStart=/bad/not-a-conf\n' >"$etc_wall/90-ignore.txt"
: >"$FAKE_COMMANDS"
output=$(start wallpaper --probe)
wall_notice="$etc_wall/70-mytheme.conf overrides the program and the build has no local plasma-login-manager patches; running $PH_STOCK_PREFIX/usr/local/lib/mytheme/plasma-login-wallpaper"
expect_contains "$output" "$wall_notice"
expect_contains "$output" 'RAN mytheme-wallpaper with spaces --probe'
expect_not_contains "$(cat "$FAKE_COMMANDS")" 'ldd'
expect_eq "$(grep -Fc -- "$wall_notice" "$FAKE_COMMANDS")" 1

t drop-in-multiple-and-unparseable
late=$run_wall/79-later.conf
for invalid in '/usr/bin/vendor-wallpaper' '/usr/bin/vendor-wallpaper "a;b"' '/usr/bin/vendor-wallpaper "$THEME"' '/usr/bin/vendor-wallpaper "%n"' '/usr/bin/vendor-wallpaper a\ b' '/usr/local/lib/mytheme/greeter-start'; do
    ln -sfn "$launcher" "$PH_STOCK_PREFIX/usr/local/lib/mytheme/greeter-start"
    printf '[Service]\nExecStart=%s\n' "$invalid" >"$late"
    if [[ $invalid != /usr/bin/vendor-wallpaper ]]; then sed -i '1a ExecStart=' "$late"; fi
    output=$(start wallpaper)
    expect_contains "$output" 'could not parse plasma-wallpaper.service ExecStart'
    expect_contains "$output" 'RAN stock-wallpaper'
done
printf '[Service]\nExecStart=\nExecStart=/usr/bin/vendor-wallpaper --from-run\n' >"$late"
expect_contains "$(start wallpaper)" 'RAN patched-wallpaper --from-run'
rm -- "$late"

t greeter-and-local-patch-policy
expect_contains "$(start greeter)" 'RAN stock-greeter'
greeter_dropin=$PH_STOCK_PREFIX/etc/systemd/user/plasma-login.service.d
kwin_dropin=$PH_STOCK_PREFIX/etc/systemd/user/plasma-login-kwin_wayland.service.d
mkdir -p "$greeter_dropin" "$kwin_dropin"
fake_prog "$PH_STOCK_PREFIX/usr/local/lib/mytheme/plasma-login-greeter" mytheme-greeter
fake_prog "$PH_STOCK_PREFIX/usr/local/lib/mytheme/kwin_wayland" mytheme-kwin
printf '[Service]\nExecStart=\nExecStart=/usr/local/lib/mytheme/plasma-login-greeter\n' >"$greeter_dropin/70-mytheme.conf"
printf '[Service]\nExecStart=\nExecStart=/usr/local/lib/mytheme/kwin_wayland --from-mytheme\n' >"$kwin_dropin/70-mytheme.conf"
output=$(root_ph greeter enable)
expect_eq "$?" 0
expect_contains "$output" "$wall_notice"
expect_contains "$output" "$greeter_dropin/70-mytheme.conf overrides the program"
expect_contains "$output" "$kwin_dropin/70-mytheme.conf overrides the program and the build has no local kwin patches"
expect_contains "$(start greeter --probe)" 'RAN mytheme-greeter --probe'
expect_contains "$(start kwin)" 'RAN mytheme-kwin --from-mytheme'

fake_prog "$build/plasma-login-greeter" patched-greeter
printf 'kwin\nplasma-login-manager\n' >"$build/LOCAL_PATCHES"
python3 -I "$repo/lib/publish.py" manifest "$build"
output=$(root_ph greeter enable)
expect_eq "$?" 0
expect_not_contains "$output" 'overrides the program'
expect_contains "$(start wallpaper --probe)" 'RAN patched-wallpaper with spaces --probe'
expect_contains "$(start greeter --probe)" 'RAN patched-greeter --probe'
expect_contains "$(start kwin)" 'RAN patched-kwin --from-mytheme'
expect_contains "$(cat "$FAKE_COMMANDS")" "ldd -r $build/plasma-login-greeter $build"
printf 'kwin\n' >"$build/LOCAL_PATCHES"
output=$(start wallpaper)
expect_contains "$output" 'LOCAL_PATCHES does not match MANIFEST'
expect_contains "$output" 'RAN mytheme-wallpaper'
python3 -I "$repo/lib/publish.py" manifest "$build"
expect_contains "$(start wallpaper)" "$wall_notice"
rm -- "$build/"{MANIFEST,LOCAL_PATCHES,plasma-login-greeter} "$etc_wall/"{70-mytheme.conf,90-ignore.txt} \
    "$greeter_dropin/70-mytheme.conf" "$kwin_dropin/70-mytheme.conf"
rmdir "$etc_wall" "$greeter_dropin" "$kwin_dropin"
rm -r -- "$run_wall" "$lib_wall"

t vendor-kwin-arguments
expect_contains "$(start kwin)" "RAN patched-kwin $kwin_defaults"
rm -- "$marker"
expect_contains "$(start kwin)" "RAN stock-kwin $kwin_defaults"

t changed-vendor-kwin-command
fake_prog "$stock/vendor-kwin" vendor-kwin
for program in "$stock/vendor-kwin" "$build/kwin_wayland"; do
    printf '%s\n' 'printf "ARG=<%s>\n" "$@"' >>"$program"
done
cat >"$kwin_unit" <<'EOF'
[Service]
ExecStart = /usr/bin/vendor-kwin --new-keyboard "new keyboard"
[Install]
ExecStart=/usr/bin/invalid
EOF
output=$(start kwin)
expect_contains "$output" 'RAN vendor-kwin --new-keyboard new keyboard'
expect_contains "$output" $'ARG=<--new-keyboard>\nARG=<new keyboard>'
expect_not_contains "$output" '--locale1'
touch "$marker"
output=$(start kwin)
expect_contains "$output" 'RAN patched-kwin --new-keyboard new keyboard'
expect_contains "$output" $'ARG=<--new-keyboard>\nARG=<new keyboard>'
expect_not_contains "$output" '--locale1'

t unparseable-vendor-kwin-command
printf '%s\n' '[Service]' 'ExecStart=/usr/bin/vendor-kwin "unclosed' >"$kwin_unit"
: >"$FAKE_COMMANDS"
output=$(start kwin)
reason='could not parse plasma-login-kwin_wayland.service ExecStart (using built-in KWin command)'
expect_contains "$output" "greeter-start[kwin]: stock: $reason"
expect_contains "$output" "RAN stock-kwin $kwin_defaults"
expect_contains "$(cat "$FAKE_COMMANDS")" "logger -t plasma-handoff -- greeter-start[kwin]: stock: $reason"
expect_not_contains "$(cat "$FAKE_COMMANDS")" 'ldd'
rm -- "$marker"
expect_contains "$(start kwin)" "RAN stock-kwin $kwin_defaults"
printf '[Service]\nExecStart=/usr/bin/kwin_wayland %s\n' "$kwin_defaults" >"$kwin_unit"

t starter
mkdir "$W/private"
ln -s "$repo/holder/login-screen-start" "$W/private/startplasma-login-wayland"
: >"$FAKE_COMMANDS"
expect_contains "$("$W/private/startplasma-login-wayland" --probe)" 'RAN stock-starter --probe'
expect_eq "$(cat "$FAKE_COMMANDS")" ''
fake_prog "$PH_STOCK_PREFIX/usr/local/bin/startplasma-login-wayland" local-starter
expect_contains "$("$W/private/startplasma-login-wayland" --probe)" 'RAN local-starter --probe'
rm -- "$PH_STOCK_PREFIX/usr/local/bin/startplasma-login-wayland"
touch "$marker"
expect_contains "$("$W/private/startplasma-login-wayland" --probe)" 'RAN stock-starter --probe'
expect_contains "$(cat "$FAKE_COMMANDS")" 'systemctl --user --job-mode=fail stop plasma-login-wayland.target plasma-login-kwin_wayland.service'

t enable-refuses-every-v7-file
rm -- "$marker"
paths=(
    usr/local/lib/logout-holder/{logout-holder,greeter-start,PACKAGES,MANIFEST,wallpaper-fallback,xdg/kwinrc}
    usr/local/lib/logout-holder/greeter/{kwin_wayland,libkwin.so.6,plasma-login-wallpaper}
    usr/local/bin/startplasma-login-wayland
    etc/systemd/system/logout-holder.service
    etc/xdg/plasma-workspace/shutdown/logout-holder
    etc/polkit-1/rules.d/60-logout-holder.rules
    etc/systemd/user/{plasma-login-kwin_wayland,plasma-wallpaper}.service.d/80-logout-holder.conf
)
for path in "${paths[@]}"; do
    file=$PH_STOCK_PREFIX/$path
    mkdir -p "${file%/*}"
    ln -s nonexistent "$file"
    if output=$(root_ph greeter enable); then
        bad "enable accepted /$path"
    fi
    expect_contains "$output" "v7 logout holder file present: /$path"
    expect_contains "$output" 'sudo bash ./install.sh --restore'
    [[ ! -e $marker && ! -L $marker ]] && ok || bad "enable created the flag"
    [[ -L $file ]] && ok || bad "enable removed the legacy file"
    rm -- "$file"
done

t enable-validate-and-status
rm -- "$pointer"
if output=$(root_ph greeter enable); then
    bad 'enable accepted a missing build'
fi
expect_contains "$output" 'no published greeter build'
[[ ! -e $marker && ! -L $marker ]] && ok || bad 'enable created the flag without a build'
link_build greeter/b1
if output=$(ph greeter enable); then
    bad 'enable accepted an unprivileged caller'
fi
output=$(root_ph greeter enable)
expect_contains "$output" 'Ctrl+Alt+F3'
expect_contains "$output" 'systemctl restart plasmalogin'
expect_eq "$(stat -c %a "$marker")" 644
expect_contains "$(root_ph greeter status)" 'greeter enabled: yes'
expect_contains "$(ph status)" 'greeter enabled: yes'

t disable-restores-the-original
outputs=$PH_STOCK_PREFIX/var/lib/plasmalogin/.config/kwinoutputconfig.json
mkdir -p "${outputs%/*}"
printf 'original' >"$outputs.before-plasma-handoff"
chmod 600 "$outputs.before-plasma-handoff"
printf 'copied' >"$outputs"
printf 'v7 backup' >"$outputs.before-logout-holder"
: >"$FAKE_COMMANDS"
output=$(root_ph greeter disable)
expect_contains "$output" 'Ctrl+Alt+F3'
expect_contains "$output" 'systemctl restart plasmalogin'
expect_contains "$(cat "$FAKE_COMMANDS")" 'systemctl stop plasma-handoff-logout-holder.service'
expect_eq "$(cat "$outputs")" original
expect_eq "$(stat -c %a "$outputs")" 600
expect_eq "$(cat "$outputs.before-logout-holder")" 'v7 backup'
[[ ! -e $outputs.before-plasma-handoff ]] && ok || bad 'backup was not consumed'
[[ ! -e $marker && ! -L $marker ]] && ok || bad 'disable left the flag'
expect_contains "$(ph status)" 'greeter enabled: no'
root_ph greeter disable >/dev/null
expect_eq "$(cat "$outputs")" original

t disable-removes-a-copy-with-no-original
touch "$marker" "$outputs.none-before-plasma-handoff"
root_ph greeter disable >/dev/null
[[ ! -e $outputs && ! -e $outputs.none-before-plasma-handoff ]] && ok || bad 'disable left a copy or sentinel'

t hook-off-does-no-work
: >"$FAKE_COMMANDS"
"$hook" && ok || bad 'disabled hook failed'
expect_eq "$(cat "$FAKE_COMMANDS")" ''
touch "$marker"
ln -s nonexistent "$kill"
"$hook" && ok || bad 'killed hook failed'
expect_eq "$(cat "$FAKE_COMMANDS")" ''

finish
