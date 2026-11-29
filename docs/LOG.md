# Log

Dated results, newest first. Current state is in the [README](../README.md).

## 2026-11-29

### Local greeter patches: r20.g8324b9c VM 23 of 23

A login theme built from patched plasma-login-manager source sets its own
programs with `70-` drop-ins. They beat the packaged `50-` ones, so the logout
wallpaper ran without the logout patch. Fix (`7599bba`): local patches in
`/etc/plasma-handoff/patches/greeter/`, a published `plasma-login-greeter`
when plasma-login-manager has local patches, `80-` greeter drop-ins, and
greeter-start runs the theme's program when the build lacks its patches.
VM (`8324b9c`): theme fallback, `add-patch` plus rebuild, cleanup. The extra
greeter rebuild adds about 8 minutes.

First live install (r17, session part only): login patched from
`/var/lib/plasma-handoff/builds`, startup image from the user file, lock
wallpaper identity granted, no black frame.

### Release candidate r17.g3a7ed67: VM 20 of 20

The package given for the first real install (adds the splash theme and the
KWin Startup lines at warning level). All 20 package checks passed, 1240 s.

### Greeter flavour and logout holder: VM package test 20 of 20

Package `r14.g157bb82`, guest image with plasma-login-manager, 1243 s.
- Both flavours were built, gated and published: session
  `…-f0bdf458`, greeter `…-kwin6.8.3-plm6.8.3-42de4c6e`.
- Greeter gate: the headless greeter KWin logged `logout-holder backdrop: first
  paint`. plasma-login-wallpaper registered on a private bus.
- `greeter-start` as user plasmalogin: stock before enable. `enable` was
  refused while a v7 file existed, then worked. After enable it chose the
  patched copy. With a PACKAGES mismatch it gave stock ("package changed").
  `disable` and removal passed.
- The guest has no network. A `plasma-login-manager.git` mirror had to be
  seeded from a local clone first; the first run stopped at that.

Not tested: a real logout to the login screen (needs a display), restart and
shutdown with the packaged holder.

### Startup wallpaper export: gated in the VM

Package `r10.gfe625d1` (patch `startup-wallpaper-export`). Same VM package
test, 13 of 13. All six gating variants passed 7/7. Each handoff scenario
requires a fresh JPEG at `$XDG_STATE_HOME/plasma-handoff/startup-<output>.jpg`.
No "Could not export startup wallpaper" warnings. It compiled for the first
time in this run. Not yet seen on a real login.

### VM package test: 13 of 13

`vm/run.sh CACHE package` with package `r8.g5719bf5`. CachyOS guest, Plasma
6.8.3, Qt 6.12.1, 12 vCPU, no network, software GL, `/dev/udmabuf` only.

| Check | Result |
|---|---|
| Offline `pacman -U`, files, build user, root-owned directories | Pass |
| Not enabled after install; timer off; `status` as a normal user | Pass |
| Guard before build, and before `enable` | Stock, with the reason logged |
| Build service: build, gating tests, root publish | Pass: 10 min wall clock, 7.7 GB peak |
| Guard after `enable` | Patched |
| Guard with the patched `kwin_wayland_wrapper` made group-writable | Stock: "unsafe ownership, permissions or target" |
| Publish of a staged build with one file changed after MANIFEST | Rejected; current unchanged |
| Reinstall through pacman | Hook queued the service; "up to date", no rebuild |
| Rollback | Skipped: no previous build |
| `pacman -R` | Tool, units, cache and `/etc/plasma-handoff` gone; current build, logs and status kept |
| Guard drop-in command after removal | Falls back to `/usr/bin/kwin_wayland_wrapper` |

Earlier runs of the same test found two bugs, both fixed:
- `libnotify` was a hard dependency; it is optional (`39f2474`).
- `status` failed with `HOME: unbound variable` when started without HOME (`5719bf5`).

Not tested: a real login with the package, rollback with two builds, a
real Plasma version update, NVIDIA, more than one user logged in.

### Lock tests at idle CPU weight

From the per-user tool in its VM guest: at `CPUWeight=idle` 5 of 85 runs
failed at KWin's test connection setup (lockscreen.cpp:246); at normal weight 78
of 78 passed. The package builds at idle priority (`chrt --idle`, nice 19,
idle I/O) and runs the gating tests at normal priority.
