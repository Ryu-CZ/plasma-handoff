#!/usr/bin/env bash
# Runs as root inside the build test guest. The question it answers: can the
# build tool build and test as a system user, in a system service, with no user
# session?  guest.sh build VARIANT     full maint run
#            guest.sh tests VARIANT... the six test variants on the last build,
#                                      one round per argument
#            guest.sh package RUN      install and test the Arch package
# VARIANT is the device access of the service: sw (none) or udmabuf.
set -euo pipefail
[[ $(< /sys/class/dmi/id/product_name) == plasma-handoff-build-guest ]] ||
    { echo "this script is only for the build test guest" >&2; exit 1; }
phase=${1:?phase}
shift
payload=$(dirname -- "$(realpath -- "$0")")
if [[ $phase == package ]]; then
    exec bash "$payload/package-test.sh" "$@"
fi
data=/var/lib/plasma-handoff
home=$data/home
lib=/usr/local/lib/plasma-handoff
user=plasma-handoff

mkdir -p "$data"
mountpoint -q "$data" || mount /dev/vdc "$data"
printf 'u %s 600 "Plasma handoff build" %s\n' "$user" "$home" | systemd-sysusers -
install -d -m755 "$lib/config" "$lib/tests"
cp "$payload"/tool/{guard,plasma-handoff,VERSION,wallpaper.jpg} "$lib/"
cp "$payload"/tool/config/* "$lib/config/"
rm -rf -- "${lib:?}/patches"
cp -a "$payload/tool/patches" "$lib/"
install -m644 "$payload/tool/tests/lock-integration.sh" "$lib/tests/"
install -m755 "$payload/variants.sh" "$lib/"
if [[ ! -e $data/.ready ]]; then
    mkdir -p "$home" "$data/results"
    cp -a "$payload/home/." "$home/"
    chown -R "$user:$user" "$home" "$data/results"
    touch "$data/.ready"
fi

# The sandbox the planned package gives its build service (PACKAGING.md §3).
unit() {
    # $1 unit name, $2 variant, $3 command
    {
        cat <<EOF
[Service]
Type=oneshot
User=$user
Environment=HOME=$home LANG=C.UTF-8 XDG_RUNTIME_DIR=/run/plasma-handoff LIBGL_ALWAYS_SOFTWARE=1
Environment=WALLPAPER_SEED=$lib/wallpaper.jpg
RuntimeDirectory=plasma-handoff
RuntimeDirectoryMode=0700
ProtectSystem=strict
ProtectHome=yes
ReadWritePaths=$data
PrivateTmp=yes
PrivateNetwork=yes
NoNewPrivileges=yes
CPUWeight=idle
IOWeight=1
Nice=19
TimeoutStartSec=3h
ExecStart=$3
EOF
        case $2 in
        sw) echo PrivateDevices=yes ;;
        udmabuf)
            printf '%s\n' DevicePolicy=closed 'DeviceAllow=/dev/udmabuf rw' SupplementaryGroups=kvm \
                Environment=KWIN_DRM_DEVICES=/dev/udmabuf
            ;;
        *) echo "unknown variant $2" >&2; return 1 ;;
        esac
    } >"/run/systemd/system/$1.service"
    systemctl daemon-reload
}

evidence() {
    echo "--- unit"
    ls -l /dev/udmabuf
    systemctl show "$1.service" -p User -p Result -p ExecMainStatus -p PrivateDevices -p SupplementaryGroups
    echo "--- sessions and user managers while it ran"
    loginctl list-sessions --no-legend | sed 's/^/session /' || true
    loginctl list-users --no-legend | sed 's/^/logged-in user /' || true
    systemctl list-units 'user@*.service' --no-legend | sed 's/^/user manager /' || true
    echo "--- end"
}

case $phase in
build)
    variant=${1:?variant}
    # The unit's name is how the tool knows it already runs in its own cgroup.
    unit plasma-handoff-maint "$variant" "$lib/plasma-handoff maint --force"
    rc=0
    systemctl start plasma-handoff-maint.service || rc=$?
    evidence plasma-handoff-maint
    journalctl -u plasma-handoff-maint.service -o cat --no-pager | grep -E '^maint:|Consumed' || true
    state=$home/.local/state/plasma-handoff
    grep -E 'tests:|maint:' "$state/events.log" | tail -n 25 || true
    for f in "$state"/logs/*/TESTS; do echo "== $f"; cat "$f"; done 2>/dev/null || true
    echo "build phase done, unit exit $rc"
    ;;
tests)
    round=0
    stamp=$(date +%H%M%S)
    for variant in "$@"; do
        round=$((round + 1))
        label=$variant-$stamp-$round
        unit "ph-test-$label" "$variant" "$lib/variants.sh $label $data/results"
        systemctl start "ph-test-$label.service" || echo "$label: unit failed"
        evidence "ph-test-$label"
        cat "$data/results/$label/summary" 2>/dev/null || journalctl -u "ph-test-$label.service" -o cat --no-pager | tail -n 20
    done
    ;;
*)
    echo "unknown phase $phase" >&2
    exit 2
    ;;
esac
