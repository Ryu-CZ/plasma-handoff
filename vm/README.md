# Build test guest

Answers one question: can `plasma-handoff maint` build and test as a system
user, in a system service, with no user session? Results are in
[PACKAGING.md](../PACKAGING.md#build-and-tests-in-a-vm).

Nothing here needs root or changes the host session. All files are in one
cache directory.

## Run

```bash
C=$HOME/.cache/plasma-handoff-maint/vm
bash vm/make-image.sh "$C"      # guest system disk and kernel
bash vm/make-payload.sh "$C"    # tool, data, source mirrors
bash vm/run.sh "$C" build sw    # full maint run
bash vm/run.sh "$C" tests udmabuf udmabuf   # two test rounds, no rebuild
```

- Start the build in an idle cgroup; the guest takes `nproc-4` CPUs and 12 GB
  (`VM_CPUS`, `VM_MEM`).
- Rebuild the image after editing `packages.list`: move `system.img` away,
  then run `make-image.sh`.
- Rebuild the payload after editing the tool, config, patches, integration
  runner, `guest.sh` or `variants.sh`. `tests` reuses the last build, so a changed patch needs
  `build`.
- Undo: `rm -rf -- "$HOME/.cache/plasma-handoff-maint/vm"`. If `root.*` is left
  over from an aborted image build, remove it inside
  `unshare --map-root-user --map-auto`.

## Package test

From the repository root, use a clean commit with the package test code and
the existing guest image and source mirrors. Build the package without
installing it on the host.

For the greeter build, the image needs `plasma-login-manager`. Seed the
matching upstream tag in the `plasma-login-manager.git` mirror under
`~/.cache/plasma-handoff-maint/git/` before making the offline payload.

```bash
C=$HOME/.cache/plasma-handoff-maint/vm
(cd pkg && makepkg -f --nodeps --noconfirm)
PACKAGE=$(makepkg -D pkg --packagelist) bash vm/make-payload.sh "$C"
VM_TIMEOUT=7200 bash vm/run.sh "$C" package
```

Read `summary` and `logs/` in `$C/results/package-<timestamp>/`. The same
directory contains the serial and QEMU logs. The guest installs from the
payload offline and stops after reporting any missing package dependencies.
On a first build it records rollback as skipped because there is no previous
build. The package phase exits nonzero on a failed check.

The package phase also checks greeter selection, refusal while a v7 file is
present, stale-package fallback, and display-settings restoration. Check a
real logout-to-greeter handoff by eye at migration with a display attached.

## Read the result

The `build` and `tests` phases can exit 0 even when a check fails. Read these lines:

| Line | Meaning |
|---|---|
| `build phase done, unit exit 0` | the maint run passed |
| `tests: …` and the `TESTS` block | one result per test variant |
| `--- sessions and user managers` | empty: no login session, no user manager |
| `<variant>-<time>-<round> <test> pass` | `tests` phase, from `results/<label>/summary` |

Logs, after the guest is off:

```bash
O=$(mktemp -d "$C/out.XXXXXX")
debugfs -R "rdump /home/.local/state/plasma-handoff $O" "$C/work.img"
```

Build logs are under `/home/.cache/plasma-handoff-maint/runs`, test-only
results under `/results`. `debugfs` prints ownership warnings; ignore them.

## Parts

| File | Does |
|---|---|
| `packages.list` | guest packages: Arch `depends` and `makedepends`, plus what the run needs beyond them |
| `make-image.sh` | pacman into a directory in a user namespace, then `mkfs.ext4 -d` |
| `make-payload.sh` | read-only input disk |
| `run.sh`, `serial.py` | QEMU/KVM with no network, driven over the serial console |
| `guest.sh` | build user, service units, evidence |
| `package-test.sh` | offline package lifecycle checks and evidence |
| `variants.sh` | the six test variants without a rebuild |

| Variant | Devices the service gets |
|---|---|
| `sw` | none (`PrivateDevices=yes`), software OpenGL |
| `udmabuf` | only `/dev/udmabuf`: `DevicePolicy=closed`, group `kvm` (udev's default for that node) |

## Limits

- The guest has no network. Source and dependency downloads are not tested.
- Software rendering only. Nothing here says anything about NVIDIA or real
  displays.
- The `build` and `tests` phases keep work under the build user's home.
- Set `QEMU_PREFIX` to use a different unpacked QEMU.
