#!/usr/bin/env bash
# Makes the read-only disk the guest takes its inputs from: this repository's
# tool and config, the patch repositories (bare clones, patches are read at the
# pinned commits), the source mirrors and build inputs of the maint tool.
set -euo pipefail
here=$(dirname -- "$(realpath -- "${BASH_SOURCE[0]}")")
repo=${here%/vm}
cache=$(realpath -- "${1:?Usage: bash vm/make-payload.sh CACHE_DIRECTORY}")
work=$HOME/.cache/plasma-handoff-maint
source "$repo/config/stack.conf"

stage=$(mktemp -d "$cache/payload.XXXXXX")
trap '[[ $stage == "$cache"/payload.* ]] && rm -rf -- "${stage:?}"' EXIT
home=$stage/home
mkdir -p "$stage/tool/config" "$home/sandbox/pi" "$home/.cache/plasma-handoff-maint/git" \
    "$home/.local/opt/plasma-login-handoff-test-6.8.3"
install -m755 "$repo/bin/guard" "$repo/bin/plasma-handoff" "$stage/tool/"
install -m644 "$repo"/config/{stack.conf,tests.conf,session.env} "$stage/tool/config/"
install -m755 "$here/guest.sh" "$here/variants.sh" "$stage/"
git -C "$repo" describe --always --dirty >"$stage/tool/VERSION"
for key in "${!STACK_REPO[@]}"; do
    git clone -q --bare --no-hardlinks "${STACK_REPO[$key]}" "$home/sandbox/pi/${STACK_REPO[$key]##*/}"
done
cp -a "$work"/git/*.git "$home/.cache/plasma-handoff-maint/git/"
cp -a "$work/deps" "$home/.cache/plasma-handoff-maint/"
# A generated startup wallpaper: nothing personal goes into the guest.
magick -size 1920x1080 gradient:'#4895d0-#d28b48' "$home/.local/opt/plasma-login-handoff-test-6.8.3/wallpaper.jpg"
size=$(($(du -sm "$stage" | cut -f1) * 5 / 4 + 64))
mke2fs -q -F -t ext4 -d "$stage" "$cache/payload.img.tmp" "${size}M"
mv -- "$cache/payload.img.tmp" "$cache/payload.img"
echo "payload ready: $cache/payload.img (${size} MB)"
