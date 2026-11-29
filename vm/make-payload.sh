#!/usr/bin/env bash
# Makes the read-only disk with the tool, its data, KDE source mirrors and
# cached build dependencies.
# Set PACKAGE to add an Arch package for the package test phase.
set -euo pipefail
here=$(dirname -- "$(realpath -- "${BASH_SOURCE[0]}")")
repo=${here%/vm}
cache=$(realpath -- "${1:?Usage: bash vm/make-payload.sh CACHE_DIRECTORY}")
work=$HOME/.cache/plasma-handoff-maint

stage=$(mktemp -d "$cache/payload.XXXXXX")
trap '[[ $stage == "$cache"/payload.* ]] && rm -rf -- "${stage:?}"' EXIT
home=$stage/home
mkdir -p "$stage/tool/config" "$stage/tool/tests" "$home/.cache/plasma-handoff-maint/git"
install -m755 "$repo/bin/guard" "$repo/bin/plasma-handoff" "$stage/tool/"
install -m644 "$repo"/config/{stack.conf,tests.conf,session.env} "$stage/tool/config/"
cp -a "$repo/patches" "$stage/tool/"
install -m644 "$repo/tests/lock-integration.sh" "$stage/tool/tests/"
install -m755 "$here/guest.sh" "$here/variants.sh" "$stage/"
if [[ -n ${PACKAGE:-} ]]; then
    install -m755 "$here/package-test.sh" "$stage/"
    install -m644 -- "$PACKAGE" "$stage/plasma-handoff.pkg.tar.zst"
fi
git -C "$repo" describe --always --dirty >"$stage/tool/VERSION"
cp -a "$work"/git/*.git "$home/.cache/plasma-handoff-maint/git/"
cp -a "$work/deps" "$home/.cache/plasma-handoff-maint/"
# A generated startup wallpaper: nothing personal goes into the guest.
magick -size 1920x1080 gradient:'#4895d0-#d28b48' "$stage/tool/wallpaper.jpg"
size=$(($(du -sm "$stage" | cut -f1) * 5 / 4 + 64))
mke2fs -q -F -t ext4 -d "$stage" "$cache/payload.img.tmp" "${size}M"
mv -- "$cache/payload.img.tmp" "$cache/payload.img"
echo "payload ready: $cache/payload.img (${size} MB)"
