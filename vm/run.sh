#!/usr/bin/env bash
# Boots the build test guest, runs one phase of guest.sh in it and powers it
# off. The system disk is thrown away; the work disk keeps sources, builds and
# results between runs.
#   bash vm/run.sh CACHE build sw|udmabuf
#   bash vm/run.sh CACHE tests sw udmabuf
#   bash vm/run.sh CACHE package
set -euo pipefail
here=$(dirname -- "$(realpath -- "${BASH_SOURCE[0]}")")
cache=$(realpath -- "${1:?Usage: bash vm/run.sh CACHE build|tests VARIANT... or CACHE package}")
shift
(($#)) || { echo "no phase given" >&2; exit 2; }
for arg in "$@"; do [[ $arg =~ ^[a-z]+$ ]] || { echo "bad argument $arg" >&2; exit 2; }; done
phase=$1
stamp=$(date +%Y%m%dT%H%M%S)
if [[ $phase == package ]]; then
    (($# == 1)) || { echo 'package takes no variants' >&2; exit 2; }
    run_name=package-$stamp
    set -- package "$run_name"
fi
# Unpacked QEMU and its libraries are used read only.
qemu=${QEMU_PREFIX:-$HOME/.cache/plasma-handoff-6.8.3/vm/qemu/usr}
for f in system.img vmlinuz payload.img; do
    [[ -e $cache/$f ]] || { echo "$cache/$f is missing; see vm/README.md" >&2; exit 1; }
done
if [[ ! -e $cache/work.img ]]; then
    truncate -s "${VM_WORK_SIZE:-20G}" "$cache/work.img"
    mkfs.ext4 -q -F "$cache/work.img"
fi
exec 9>"$cache/vm.lock"
flock -n 9 || { echo "a guest already uses $cache" >&2; exit 1; }
sock=$(mktemp -d "${XDG_RUNTIME_DIR:?}/ph-vm.XXXXXX")
log=$cache/serial-$stamp-$phase.log
vm=
cleanup() {
    [[ -n $vm ]] && kill "$vm" 2>/dev/null
    [[ $sock == "$XDG_RUNTIME_DIR"/ph-vm.* ]] && rm -rf -- "${sock:?}"
    return 0
}
trap cleanup EXIT
env LD_LIBRARY_PATH="$qemu/lib" QEMU_MODULE_DIR="$qemu/lib/qemu" \
    "$qemu/bin/qemu-system-x86_64" -L "$qemu/share/qemu" -accel kvm -machine q35 -cpu host \
    -m "${VM_MEM:-12288}" -smp "${VM_CPUS:-$(($(nproc) - 4))}" -device VGA -nic none -display none -no-reboot \
    -smbios type=1,product=plasma-handoff-build-guest \
    -drive "file=$cache/system.img,format=raw,if=virtio,snapshot=on" \
    -drive "file=$cache/payload.img,format=raw,if=virtio,readonly=on" \
    -drive "file=$cache/work.img,format=raw,if=virtio" \
    -kernel "$cache/vmlinuz" \
    -append 'root=/dev/vda rootfstype=ext4 rootwait rw console=ttyS0 systemd.debug_shell=ttyS0 systemd.mask=serial-getty@ttyS0.service systemd.mask=systemd-firstboot.service' \
    -serial "unix:$sock/serial,server=on,wait=off" >"$cache/qemu.log" 2>&1 9>&- &
vm=$!
rc=0
started=$SECONDS
python3 -I "$here/serial.py" "$sock/serial" "$log" "${VM_TIMEOUT:-7200}" \
    "mkdir -p /mnt/payload && mount -o ro /dev/vdb /mnt/payload && bash /mnt/payload/guest.sh $*" || rc=$?
if [[ $phase == package ]]; then
    # serial.py already allowed the guest time to shut down. Release the work
    # disk even if a timed-out command kept the serial shell busy.
    kill "$vm" 2>/dev/null || :
fi
wait "$vm" || :
vm=
if [[ $phase == package ]]; then
    mkdir -p "$cache/results"
    result=$cache/results/$run_name
    extract=$(cd "$cache/results" && debugfs -R "rdump /results/$run_name ." "$cache/work.img" 2>&1) || :
    mkdir -p "$result"
    printf '%s\n' "$extract" >"$result/extract.log"
    [[ ! -f $log ]] || cp "$log" "$result/serial.log"
    cp "$cache/qemu.log" "$result/qemu.log"
    if [[ ! -s $result/summary ]]; then
        printf 'FAIL package-run: guest summary unavailable (serial exit %s)\n' "$rc" >"$result/summary"
        ((rc != 0)) || rc=1
    elif ((rc == 124)); then
        printf 'FAIL package-run: serial timeout\n' >>"$result/summary"
    elif ((rc != 0)) && ! grep -q '^FAIL ' "$result/summary"; then
        printf 'FAIL package-run: guest exited before reporting a failed check (serial exit %s)\n' "$rc" >>"$result/summary"
    fi
    cat "$result/summary"
    echo "guest result $rc after $((SECONDS - started)) s; results $result"
    exit "$rc"
fi
# The guest's output between the command and its result.
sed -n '/guest\.sh /,/^GUEST_RESULT=/p' "$log" | tr -d '\r' | grep -vE '^\[ *[0-9]+\.[0-9]+\]' || true
echo "guest result $rc after $((SECONDS - started)) s; console log $log"
exit "$rc"
