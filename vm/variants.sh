#!/usr/bin/env bash
# The six test variants of a maint run, on the newest run tree, without
# building again. Uses the tool's own functions. $1 variant label, $2 results
# directory.
set -uo pipefail
label=${1:?label} results=${2:?results directory}/$1
lib=$(dirname -- "$(realpath -- "$0")")
source "$lib/config/tests.conf"
opt=$HOME/.local/opt/plasma-handoff
work=$HOME/.cache/plasma-handoff-maint
for f in run_variant startup_or_gating_variant failed_scenarios; do
    eval "$(sed -n "/^$f() {/,/^}/p" "$lib/plasma-handoff")"
done
eval "$(grep -E '^(locker_lib|test_tmp)\(\) ' "$lib/plasma-handoff")"
run=$(ls -1dt "$work"/runs/*/ | head -n 1)
run=${run%/}
final_prefix=$opt/builds/${run##*/}
mkdir -p "$results"
cp -- "$lib/tests/lock-integration.sh" "$run/lock-integration.sh" || exit 1
echo "run tree ${run##*/}" >"$results/summary"
wallpaper=${WALLPAPER_SEED:-$lib/wallpaper.jpg}
for name in private-colour private-image protocol imagefrontend private-colour-startup-wallpaper \
    private-image-startup-wallpaper; do
    started=$SECONDS
    result=$(startup_or_gating_variant "$run" "$name" "$wallpaper")
    echo "$label $name $result ($((SECONDS - started)) s)" >>"$results/summary"
    cp "$run/logs/test-$name.log" "$results/"
done
