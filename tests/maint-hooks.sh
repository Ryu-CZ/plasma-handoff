# Fake pipeline steps for tests/test-maint.sh, sourced by plasma-handoff via
# PH_HOOKS. Real ELF files (/usr/bin/true, libz) stand in for the build
# outputs so that ldd, the inventory and the linkage checks run for real.
# Behaviour is switched by files in $FAKE_DIR.

step_sources() {
    local run=$1
    [[ -e $FAKE_DIR/patch-fails ]] && fail "rebase needed: kwin v9.9.9, patch patches/kwin-x.patch does not apply (first failing file: src/x.cpp)" rebase
    [[ -e $FAKE_DIR/fetch-fails ]] && fail "cannot fetch kwin tags from https://invent.kde.org/plasma/kwin.git" retry
    echo "component fake kwin $(pkg_version kwin)" >>"$run/INPUTS"
}

step_deps() { :; }

# $FAKE_DIR/real-build keeps the tool's own step_build (with a fake cmake).
if [[ ! -e $FAKE_DIR/real-build ]]; then
step_build() {
    local run=$1 ll
    [[ -e $FAKE_DIR/build-fails ]] && fail "build failed: kwin (log $run/logs/build-kwin.log)"
    [[ -e $FAKE_DIR/build-crashes ]] && false
    ll=$(locker_lib "$run")
    mkdir -p "$run/build/kwin/bin" "$run/build/plasma-workspace/bin" "$ll/libexec"
    cp /usr/bin/true "$run/build/kwin/bin/kwin_wayland"
    cp /usr/bin/true "$run/build/kwin/bin/kwin_wayland_wrapper"
    cp "$FAKE_PLASMASHELL" "$run/build/plasma-workspace/bin/plasmashell"
    cp "$FAKE_LIB" "$run/build/kwin/bin/libkwin.so.6"
    cp "$FAKE_LIB" "$run/build/plasma-workspace/bin/libkworkspace6.so.6"
    cp "$FAKE_LIB" "$ll/libKScreenLocker.so.6"
    cp /usr/bin/true "$ll/libexec/kscreenlocker_greet"
    cp /usr/bin/true "$ll/libexec/kscreenlocker_worker"
}
fi

step_wallpaper_data() {
    local d=$1/build/plasma-workspace/share/plasma/wallpapers/org.kde.image/contents/ui
    mkdir -p "$d"
    echo "patched qml" >"$d/main.qml"
}

step_tests() {
    local run=$1
    if [[ -e $FAKE_DIR/tests-fail ]]; then
        echo "gating private-colour fail exit 1, 4/7 scenarios passed; failing: late-grant log logs/test-private-colour.log" >"$run/TESTS"
        fail "tests failed: private-colour; see logs"
    fi
    printf '%s\n' "gating private-colour pass 7/7 scenarios log x" "reported private-colour-startup-wallpaper fail exit 1 log y" >"$run/TESTS"
    if [[ -e $FAKE_DIR/update-during ]]; then
        rm -r "$pacman_local/qt6-base-$(pkg_version qt6-base)"
        fake_pkg_hook qt6-base 6.12.9-1
        rm "$FAKE_DIR/update-during"
    fi
}

fake_pkg_hook() {
    mkdir -p "$pacman_local/$1-$2"
    printf '%%NAME%%\n%s\n\n%%VERSION%%\n%s\n\n' "$1" "$2" >"$pacman_local/$1-$2/desc"
}

if [[ -e $FAKE_DIR/linkage-broken ]]; then
    linkage_problems() {
        echo "bin/plasmashell: libQt6Fake.so.6 => not found"
    }
fi
