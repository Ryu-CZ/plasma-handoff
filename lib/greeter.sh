# Greeter build steps. Sourced by the system build tool.

local_patch_tree=$config/patches/greeter
patch_owner=0
if [[ ${PH_TEST:-0} == 1 ]]; then
    local_patch_tree=$(realpath -ms -- "${PLASMA_HANDOFF_GREETER_PATCH_DIR:-$local_patch_tree}")
    patch_owner=${PH_ROOT_UID:-0}
fi
greeter_components=(kwin plasma-login-manager)

trusted_patch_node() {
    local path=$1 type=$2 owner mode
    if [[ ! -L $path && ( ( $type == dir && -d $path ) || ( $type == file && -f $path ) ) ]] &&
        read -r owner mode < <(stat -c '%u %a' -- "$path") &&
        [[ $owner == "$patch_owner" && $mode =~ ^[0-7]+$ ]] && (( (8#$mode & 06022) == 0 )); then
        return 0
    fi
    echo "unsafe local greeter patch $type (requires root ownership and safe permissions): $path" >&2
    return 1
}

validate_patch_dirs() {
    local path=$1
    # External paths can only be selected in tests. The redirected tree is
    # then the trust boundary if it is outside the redirected configuration.
    if [[ $path == "$config/"* || $path == "$local_patch_tree/"* ]]; then
        validate_patch_dirs "${path%/*}" || return 1
    fi
    [[ -e $path || -L $path ]] || return 0
    trusted_patch_node "$path" dir || return 1
    if [[ ! -r $path || ! -x $path ]]; then
        echo "unreadable local greeter patch directory: $path" >&2
        return 1
    fi
}

patch_series_if_present() {
    local dir=$1/$2
    [[ -e $dir || -L $dir ]] || return 0
    patch_series "$dir"
}

trusted_local_series() {
    local component=$1 dir=$local_patch_tree/$1 files file
    validate_patch_dirs "$dir" || return 1
    [[ -d $dir ]] || return 0
    trusted_patch_node "$dir/series" file || return 1
    files=$(patch_series_if_present "$local_patch_tree" "$component") || return 1
    if [[ -n $files ]]; then
        while IFS= read -r file; do
            trusted_patch_node "$dir/$file" file || return 1
        done <<<"$files"
        printf '%s\n' "$files"
    fi
}

lock_patch_config() {
    validate_patch_dirs "$config" || return 1
    [[ -d $config ]] || return 0
    exec 7<"$config" || return 1
    flock "$1" 7
}

snapshot_local_patches() (
    local snapshot=$1 component files file
    lock_patch_config -s || return 1
    make_writable_and_remove "$snapshot" || return 1
    mkdir -p -- "$snapshot" || return 1
    for component in "${greeter_components[@]}"; do
        files=$(trusted_local_series "$component") || return 1
        [[ -d $local_patch_tree/$component ]] || continue
        mkdir -- "$snapshot/$component" || return 1
        cp -- "$local_patch_tree/$component/series" "$snapshot/$component/" || return 1
        [[ -n $files ]] || continue
        while IFS= read -r file; do
            cp -- "$local_patch_tree/$component/$file" "$snapshot/$component/" || return 1
        done <<<"$files"
    done
)

local_patch_manifest() (
    local tree=${local_patch_snapshot:-$local_patch_tree} component files file
    if [[ -z ${local_patch_snapshot:-} ]]; then
        lock_patch_config -s || return 1
        validate_patch_dirs "$tree" || return 1
    fi
    [[ -d $tree ]] || return 0
    cd -- "$tree" || return 1
    for component in "${greeter_components[@]}"; do
        if [[ -n ${local_patch_snapshot:-} ]]; then
            files=$(patch_series_if_present "$tree" "$component") || return 1
        else
            files=$(trusted_local_series "$component") || return 1
        fi
        [[ -d $component ]] || continue
        sha256sum -- "$component/series" || return 1
        [[ -n $files ]] || continue
        while IFS= read -r file; do
            sha256sum -- "$component/$file" || return 1
        done <<<"$files"
    done
)

show_local_patches() (
    local component files file found=no
    lock_patch_config -s || return 1
    for component in "${greeter_components[@]}"; do
        files=$(trusted_local_series "$component") || return 1
        [[ -n $files ]] || continue
        found=yes
        while IFS= read -r file; do
            printf 'local greeter patch: %s/%s\n' "$component" "$file"
        done <<<"$files"
    done
    if [[ $found == no ]]; then echo 'local greeter patches: none'; fi
)

greeter_usage() {
    printf '%s\n' 'usage: plasma-handoff greeter [enable|disable|status]' \
        '       plasma-handoff greeter add-patch <component> <file>' \
        '       plasma-handoff greeter remove-patch <component> <name>' >&2
}

edit_local_patches() (
    local action=$1 component=$2 input=$3 name dir files line tmp patch
    local -a owner_args=()
    [[ ${PH_TEST:-0} == 1 ]] || owner_args=(-o root -g root)
    case $component in
        kwin|plasma-login-manager) ;;
        *) echo "unknown greeter patch component: $component" >&2; return 2 ;;
    esac
    name=$input
    if [[ $action == add-patch ]]; then name=${input##*/}; fi
    if ! valid_patch_name "$name" || [[ $name != "$(trim_series_line "$name")" ]]; then
        echo "invalid greeter patch name: $name" >&2
        return 2
    fi
    if [[ $action == add-patch && ( ! -f $input || ! -r $input ) ]]; then
        echo "cannot read patch file: $input" >&2
        return 1
    fi

    umask 022
    if [[ $action == add-patch && ! -e $config && ! -L $config ]]; then
        install -d -m 0755 "${owner_args[@]}" -- "$config" || return 1
    fi
    lock_patch_config -x || return 1
    dir=$local_patch_tree/$component
    patch=$dir/$name
    validate_patch_dirs "$dir" || return 1
    if [[ $action == add-patch ]]; then
        if [[ -e $patch || -L $patch ]]; then
            echo "local greeter patch already exists: $component/$name" >&2
            return 1
        fi
        if [[ ! -e $dir/series && ! -L $dir/series ]]; then
            # An existing directory without a series must have no unlisted patches.
            patch_series "$dir" /dev/null || return 1
            install -d -m 0755 "${owner_args[@]}" -- "$dir" || return 1
            install -m 0644 "${owner_args[@]}" -- /dev/null "$dir/series" || return 1
        fi
    fi
    files=$(trusted_local_series "$component") || return 1
    if [[ $action == remove-patch ]] && ! grep -Fxq -- "$name" <<<"$files"; then
        echo "local greeter patch absent from series: $component/$name" >&2
        return 1
    fi

    tmp=$(mktemp -d -- "$dir/.edit.XXXXXX") || return 1
    trap '
        if [[ -e $tmp/new-series ]]; then
            if [[ $action == add-patch && ! -e $tmp/patch ]]; then
                rm -f -- "$patch"
            elif [[ $action == remove-patch && -e $tmp/patch ]]; then
                mv -T -- "$tmp/patch" "$patch" || exit 1
            fi
        fi
        rm -rf -- "$tmp"
    ' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    if [[ $action == add-patch ]]; then
        # Preserve a final line even if the original series lacks a newline.
        while IFS= read -r line || [[ -n $line ]]; do
            printf '%s\n' "$line"
        done <"$dir/series" >"$tmp/series" || return 1
        printf '%s\n' "$name" >>"$tmp/series" || return 1
        install -m 0644 "${owner_args[@]}" -- "$input" "$tmp/patch" || return 1
    else
        while IFS= read -r line || [[ -n $line ]]; do
            [[ $(trim_series_line "$line") == "$name" ]] || printf '%s\n' "$line"
        done <"$dir/series" >"$tmp/series" || return 1
    fi
    install -m 0644 "${owner_args[@]}" -- "$tmp/series" "$tmp/new-series" || return 1
    if [[ $action == add-patch ]]; then
        mv -T -- "$tmp/patch" "$patch" || return 1
    else
        mv -T -- "$patch" "$tmp/patch" || return 1
    fi
    mv -fT -- "$tmp/new-series" "$dir/series" || return 1
    if [[ $action == add-patch ]]; then
        echo "Added $component/$name. The next plasma-handoff build applies it."
    else
        echo "Removed $component/$name. The next plasma-handoff build omits it."
    fi
)

step_greeter_build() {
    local run=$1 files
    local -a targets=(plasma-login-wallpaper)
    files=$(patch_series_if_present "$local_patch_snapshot" plasma-login-manager) || return 1
    if [[ -n $files ]]; then targets+=(plasma-login-greeter); fi
    setup_ccache "$run"
    cmake_build "$run" kwin "${STOCK_PATHS[@]}" "$RELATIVE_RPATH" -DBUILD_TESTING=OFF -DVulkan_INCLUDE_DIR="$(vulkan_include)" &&
        compile "$run" kwin --target kwin_wayland ||
        fail "greeter build failed: kwin (log $run/logs/build-kwin.log)"
    cmake_build "$run" plasma-login-manager "${STOCK_PATHS[@]}" "$RELATIVE_RPATH" -DBUILD_TESTING=OFF &&
        compile "$run" plasma-login-manager --target "${targets[@]}" ||
        fail "greeter build failed: plasma-login-manager (log $run/logs/build-plasma-login-manager.log)"
}

step_greeter_bundle() {
    local run=$1 bundle=$build_output/$run_id.tmp component files
    make_writable_and_remove "$bundle"
    mkdir -p "$bundle"
    cp -L -- "$run/build/kwin/bin/"{kwin_wayland,libkwin.so.6} \
        "$run/build/plasma-login-manager/bin/plasma-login-wallpaper" "$bundle/"
    : >"$bundle/LOCAL_PATCHES"
    for component in "${greeter_components[@]}"; do
        files=$(patch_series_if_present "$local_patch_snapshot" "$component") || return 1
        [[ -n $files ]] || continue
        echo "$component" >>"$bundle/LOCAL_PATCHES"
        if [[ $component == plasma-login-manager ]]; then
            cp -L -- "$run/build/$component/bin/plasma-login-greeter" "$bundle/"
        fi
    done
}

# The holder bundle's rule: gate packages providing private symbols used by
# the copies, plus the stock packages they share plugins or protocols with.
write_greeter_inventory() (
    local run=$1 bundle=$2 resolved ownership package version
    shopt -s nullglob
    local -a traces=("$run/bindings/"kwin_wayland.* "$run/bindings/"plasma-login-wallpaper.*) libraries
    if [[ -f $bundle/plasma-login-greeter ]]; then
        traces+=("$run/bindings/"plasma-login-greeter.*)
    fi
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
    local -a copies=(kwin_wayland libkwin.so.6 plasma-login-wallpaper)
    if [[ -f $bundle/plasma-login-greeter ]]; then copies+=(plasma-login-greeter); fi
    : >"$run/TESTS"
    mkdir -p "$run/bindings" "$(test_tmp)"
    event "greeter tests: waiting for a quiet machine: $(wait_quiet)"
    for copy in "${copies[@]}"; do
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
