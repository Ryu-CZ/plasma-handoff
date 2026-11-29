# Greeter build steps. Sourced by the system build tool.

step_greeter_build() {
    local run=$1
    setup_ccache "$run"
    cmake_build "$run" kwin "${STOCK_PATHS[@]}" "$RELATIVE_RPATH" -DBUILD_TESTING=OFF -DVulkan_INCLUDE_DIR="$(vulkan_include)" &&
        compile "$run" kwin --target kwin_wayland ||
        fail "greeter build failed: kwin (log $run/logs/build-kwin.log)"
    cmake_build "$run" plasma-login-manager "${STOCK_PATHS[@]}" "$RELATIVE_RPATH" -DBUILD_TESTING=OFF &&
        compile "$run" plasma-login-manager --target plasma-login-wallpaper ||
        fail "greeter build failed: plasma-login-manager (log $run/logs/build-plasma-login-manager.log)"
}

step_greeter_bundle() {
    local run=$1 bundle=$build_output/$run_id.tmp
    make_writable_and_remove "$bundle"
    mkdir -p "$bundle"
    cp -L -- "$run/build/kwin/bin/"{kwin_wayland,libkwin.so.6} \
        "$run/build/plasma-login-manager/bin/plasma-login-wallpaper" "$bundle/"
}

# The holder bundle's rule: gate packages providing private symbols used by
# the copies, plus the stock packages they share plugins or protocols with.
write_greeter_inventory() (
    local run=$1 bundle=$2 resolved ownership package version
    shopt -s nullglob
    local -a traces=("$run/bindings/"kwin_wayland.* "$run/bindings/"plasma-login-wallpaper.*) libraries
    ((${#traces[@]})) || { echo 'no dynamic-loader binding traces' >&2; return 1; }
    resolved=$(awk -v copies="$bundle/" '
        $2 == "binding" && index($4, copies) == 1 && index($7, copies) != 1 {
            names = $0
            gsub(/QtPrivate/, "", names)
            if (/PRIVATE/ || names ~ /symbol `[^\047]*Private/ || $7 ~ /private/) print $7
        }' "${traces[@]}" | sort -u) || return 1
    grep -q '/libQt6' <<<"$resolved" || { echo 'no private Qt bindings found' >&2; return 1; }
    mapfile -t libraries <<<"$resolved"
    ownership=$("$pacman_cmd" -Qqo "${libraries[@]}") || return 1
    while IFS= read -r package; do
        version=$(pkg_version "$package") || { echo "gated package $package is not installed" >&2; return 1; }
        printf '%s-%s\n' "$package" "$version"
    done < <(printf '%s\n' "${FIXED_GATE[@]}" "$ownership" | sed '/^$/d' | sort -u)
)

step_greeter_tests() {
    local run=$1 bundle copy log gate
    bundle=$(realpath -e "$build_output/$run_id.tmp")
    : >"$run/TESTS"
    mkdir -p "$run/bindings" "$(test_tmp)"
    event "greeter tests: waiting for a quiet machine: $(wait_quiet)"
    for copy in kwin_wayland libkwin.so.6 plasma-login-wallpaper; do
        log=$run/logs/ldd-$copy.log
        if ! LD_LIBRARY_PATH=$bundle LD_DEBUG=bindings LD_DEBUG_OUTPUT=$run/bindings/$copy \
            ldd -r "$bundle/$copy" >"$log" 2>&1 || grep -Eq 'not found|undefined symbol' "$log"; then
            echo "gating ldd-$copy fail log logs/ldd-$copy.log" >>"$run/TESTS"
            fail "greeter linkage failed: $copy (log $log)"
            return 1
        fi
        echo "gating ldd-$copy pass log logs/ldd-$copy.log" >>"$run/TESTS"
    done
    write_greeter_inventory "$run" "$bundle" >"$bundle/PACKAGES" 2>"$run/logs/inventory.log" ||
        fail "greeter package inventory failed (log $run/logs/inventory.log)"

    for gate in kwin wallpaper; do
        log=$run/logs/test-$gate.log
        if ! bash "$data_dir/tests/greeter-smoke.sh" "$gate" "$bundle" "$(test_tmp)" >"$log" 2>&1; then
            echo "gating $gate fail log logs/test-$gate.log" >>"$run/TESTS"
            fail "greeter $gate smoke test failed (log $log)"
            return 1
        fi
        echo "gating $gate pass log logs/test-$gate.log" >>"$run/TESTS"
    done
}

step_greeter_stage() {
    finalize_stage "$1" "$build_output/$run_id.tmp"
}
