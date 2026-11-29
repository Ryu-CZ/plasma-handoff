#!/usr/bin/env bash
# Use KConfig with a private config and state directory.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

export XDG_CONFIG_HOME=$T/config XDG_CONFIG_DIRS=$T/defaults XDG_STATE_HOME=$T/state
backup=$XDG_STATE_HOME/plasma-handoff/ksplash-before
ours=org.plasmahandoff.splash
breeze=org.kde.breeze.desktop
original=org.example.previous
key=(--file ksplashrc --group KSplash --key Theme)

splash() { bash "$repo/bin/plasma-handoff" splash "$@"; }
theme() { kreadconfig6 "${key[@]}"; }

t status-and-first-enable
mkdir -p "$XDG_CONFIG_HOME" "$XDG_CONFIG_DIRS"
kwriteconfig6 "${key[@]}" "$original"
output=$(splash status)
expect_contains "$output" "splash theme: $original"
expect_contains "$output" 'plasma-handoff splash: no'
splash on && ok || bad 'splash on failed'
expect_eq "$(theme)" "$ours"
expect_eq "$(<"$backup")" "$original"
output=$(splash status)
expect_contains "$output" "splash theme: $ours"
expect_contains "$output" 'plasma-handoff splash: yes'

t second-enable-keeps-first-theme
splash on && ok || bad 'second splash on failed'
expect_eq "$(theme)" "$ours"
expect_eq "$(<"$backup")" "$original"

t off-restores-previous-theme
splash off && ok || bad 'splash off failed'
expect_eq "$(theme)" "$original"

t off-without-a-backup-uses-breeze
export XDG_STATE_HOME=$T/no-backup
splash off && ok || bad 'splash off without a backup failed'
expect_eq "$(theme)" "$breeze"
output=$(splash status)
expect_contains "$output" "splash theme: $breeze"
expect_contains "$output" 'plasma-handoff splash: no'

finish
