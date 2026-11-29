#!/usr/bin/env bash
# Makes the guest's system image and kernel without root: pacman installs into a
# directory inside a user namespace, from this PC's package databases and cache
# (missing packages are downloaded, signatures checked).
set -euo pipefail
here=$(dirname -- "$(realpath -- "${BASH_SOURCE[0]}")")

if [[ ${1:-} == --in-namespace ]]; then
    root=${2:?} cache=${3:?}
    mkdir -p "$root"/{var/lib/pacman/sync,var/log,var/cache/pacman/pkg,etc/pacman.d/hooks,proc,dev,run,tmp}
    chmod 755 "$root"
    chmod 1777 "$root/tmp"
    cp /var/lib/pacman/sync/*.db* "$root/var/lib/pacman/sync/"
    mount -t proc proc "$root/proc"
    # Only the harmless device nodes, so package scripts cannot reach the host's.
    mount -t tmpfs -o mode=755 tmpfs "$root/dev"
    for node in null zero full random urandom tty; do
        touch "$root/dev/$node"
        mount --bind "/dev/$node" "$root/dev/$node"
    done
    ln -s /proc/self/fd "$root/dev/fd"
    mount -t tmpfs -o mode=755 tmpfs "$root/run"
    # The guest boots the kernel directly, so no initramfs is needed.
    ln -s /dev/null "$root/etc/pacman.d/hooks/90-mkinitcpio-install.hook"
    mapfile -t packages < <(grep -v '^#' "$here/packages.list")
    install_packages() {
        pacman --root "$root" --dbpath "$root/var/lib/pacman" --config "$cache/pacman.conf" \
            --gpgdir "$cache/gnupg" --cachedir /var/cache/pacman/pkg --cachedir "$cache/pkg" \
            --hookdir "$root/etc/pacman.d/hooks" --logfile "$root/var/log/pacman.log" \
            --disable-sandbox --noconfirm --needed -S "$@"
    }
    # base first: package scripts of later ones call its tools (vercmp).
    install_packages base
    install_packages "${packages[@]}"
    pacman --root "$root" --dbpath "$root/var/lib/pacman" --config "$cache/pacman.conf" -Q >"$cache/guest-packages.txt"
    # umount reports submounts the lazy unmount already took; check the result.
    umount -R -l "$root/proc" "$root/dev" "$root/run" 2>/dev/null || true
    if grep -qF " $root/" /proc/self/mounts; then
        echo "still mounted below $root; not making an image of it" >&2
        exit 1
    fi
    cp "$root"/usr/lib/modules/*-cachyos/vmlinuz "$cache/vmlinuz"
    truncate -s "${VM_SYSTEM_SIZE:-24G}" "$cache/system.img.tmp"
    mkfs.ext4 -q -F -d "$root" "$cache/system.img.tmp"
    mv -- "$cache/system.img.tmp" "$cache/system.img"
    exit
fi

cache=${1:?Usage: bash vm/make-image.sh CACHE_DIRECTORY}
mkdir -p "$cache/pkg" "$cache/gnupg"
cache=$(realpath -- "$cache")
chmod 700 "$cache/gnupg"
[[ ! -e $cache/system.img ]] || { echo "$cache/system.img exists; move it away first" >&2; exit 1; }
# Public keys and their trust only; the host's private keyring is not readable.
cp /etc/pacman.d/gnupg/{pubring.gpg,pubring.kbx,trustdb.gpg,gpg.conf} "$cache/gnupg/"
sed '/^DownloadUser/d' /etc/pacman.conf >"$cache/pacman.conf"
root=$(mktemp -d "$cache/root.XXXXXX")
in_namespace() { unshare --map-root-user --map-auto --mount --pid --fork "$@"; }
# Files in the tree belong to the namespace's users, so remove it in there.
cleanup() {
    [[ $root == "$cache"/root.* && -d $root ]] || return 0
    in_namespace rm -rf --one-file-system -- "${root:?}"
}
trap cleanup EXIT
in_namespace bash "$here/make-image.sh" --in-namespace "$root" "$cache"
echo "image ready: $cache/system.img, kernel $cache/vmlinuz"
