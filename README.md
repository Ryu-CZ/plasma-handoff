# plasma-handoff

Patches and a build tool that remove the black and dim frames between the
screens of a KDE Plasma 6 Wayland session: sign-in, desktop, lock screen and
unlock. Stock Plasma packages stay installed. The tool builds patched copies
of KWin, plasmashell and kscreenlocker next to them, tests them, and starts
them only when they match the installed Plasma and Qt.

**State (2026-11-29): work in progress.** The per-user install runs daily on
one laptop. The Arch package awaits migration testing on real hardware.

## What it fixes

```mermaid
flowchart LR
    A["Desktop session"] -- "log out" --> B["Login screen<br/>(greeter)"]
    B -- "sign in" --> C["Session start<br/>(splash → desktop)"]
    C --> A
    A -- "lock (Meta+L)" --> D["Lock screen"]
    D -- "unlock" --> A

    classDef lock fill:#dbeafe,stroke:#2563eb
    classDef login fill:#dcfce7,stroke:#16a34a
    classDef logout fill:#fef3c7,stroke:#d97706
    class D lock
    class C login
    class B logout
```

| Handoff | Stock behaviour | With the patches |
|---|---|---|
| Lock (blue) | The desktop goes black, then the greeter fades in | KWin draws a cached copy of each monitor's wallpaper under a transparent greeter from the first locked frame |
| Sign-in (green) | Dark frames between the splash and the desktop | KWin shows the startup wallpaper from its first frame and keeps the closed splash until the desktop has painted. Plasmashell sends KSplash's "desktop" stage only after the wallpaper is painted, once per process |
| Logout (amber) | Black between the desktop and the login screen | The optional logout holder and patched login screen copies keep the desktop frame visible until the login screen takes over |

## How it works

```mermaid
flowchart LR
    U["pacman updates<br/>kwin, plasma-workspace,<br/>kscreenlocker, qt6-*"] --> T["plasma-handoff maint<br/>clone tag, apply patches/,<br/>build, run gating tests"]
    T -- "all tests pass" --> S["stage build<br/>builds/STAMP, switch current"]
    T -- "a test fails" --> K["keep the previous build"]
    S --> G["guard (systemd drop-in)<br/>at login"]
    G -- "build matches installed<br/>Plasma and Qt" --> P["patched KWin and plasmashell"]
    G -- "mismatch, or 3 quick<br/>failed logins" --> Q["stock Plasma"]
```

- **Patches** are in `patches/<component>/`, applied in the order of that
  folder's `series` file against the upstream tag of the installed package.
- **Gating tests** run headless KWin sessions: the lock handoff in 7
  scenarios with a real plasmashell, the protocol tests, and the image
  wallpaper test. A build that fails is never used.
- **The guard** starts the patched binaries only when the build was made for
  the installed versions. Otherwise, and after 3 logins that end within
  60 s, it starts stock Plasma. `plasma-handoff rollback` goes back to the
  previous build.

## Status

Tested on CachyOS, Plasma 6.8.3, Qt 6.12.1, one Intel laptop with its
internal display.

| What | State | Evidence |
|---|---|---|
| Lock and unlock, live | Works | Daily use since 2026-11-26. Checked by eye |
| Sign-in without dark frames, live | Works | Logins on 2026-11-27, checked by eye; journal timing lines |
| Build and tests as a system user, no session | Works | VM guest: full build in about 11 min, 78 of 78 test runs at normal CPU weight |
| Gating tests at idle CPU weight | 5 of 85 runs fail at KWin's test connection setup | Likely CPU starvation. Tests will run at normal weight |
| Logout handoff (holder, greeter copies) | Packaged, off until `greeter enable`; works in the VM (no display) | v7 root bundle in daily use; packaged version not yet on a real logout |
| Startup wallpaper follows the user's wallpaper | Works in the VM gating tests | plasmashell exports `startup.jpg`; not yet on a real login |
| Arch package and pacman hook | Works in a VM: install, build, publish, guard, hook, removal (13 of 13) | [docs/LOG.md](docs/LOG.md). Not yet on real hardware |
| NVIDIA, multiple monitors, hotplug | Untested | |

Lock-handoff limits: only colour and static image wallpapers are cached;
anything else gives black under the greeter. An opaque lock theme hides the
wallpaper.

## Layout

| Path | Contents |
|---|---|
| `patches/` | KWin, plasma-workspace and kscreenlocker patches with `series` files |
| `bin/plasma-handoff` | Build, test, stage, rollback, garbage collection |
| `bin/guard` | Starts the patched or stock binary at login |
| `config/` | Components, test expectations, session environment |
| `units/` | systemd services, timer and session drop-ins |
| `pkg/` | Arch PKGBUILD, pacman hook and package configuration |
| `tests/` | Self-tests of the tool and guard; `lock-integration.sh` gating runner |
| `vm/` | Headless QEMU guest that builds and tests as a system user |

## Install

The system package is untested on real hardware until the migration.
For an existing per-user install, its `90-plasma-handoff.conf` drop-ins take
precedence. Move them out of the user unit directories before testing and
reload with `systemctl --user daemon-reload`. Move them back to restore them.

1. From `pkg/`, run `makepkg --nodeps`, then install the resulting package with
   `sudo pacman -U ./plasma-handoff-*.pkg.tar.zst`. Undo with
   `sudo pacman -R plasma-handoff`. Uninstall keeps the current and previous
   builds for running sessions. Reclaim that space after reboot.
2. Run `sudo plasma-handoff build` and wait for it to finish. Stop an active
   build with `sudo systemctl stop plasma-handoff-build.service`. Use
   `sudo plasma-handoff rollback` to restore a previous published build.
3. Run `plasma-handoff status` and check the build result and current build.
   This is read-only, so there is nothing to undo.
4. Run `sudo plasma-handoff enable` and sign out and back in. To undo, run
   `sudo plasma-handoff disable` and sign out and back in again.
5. Run `plasma-handoff splash on` to use the wallpaper splash. Undo with
   `plasma-handoff splash off` before uninstalling.

The splash tries your exported startup wallpaper, then the current build's
wallpaper, then black. It still tries those images with `startup_wallpaper=off`
in `/etc/plasma-handoff/plasma-handoff.conf`, which disables KWin's startup
wallpaper.

`makepkg` reads committed sources from the local repository. To build from
GitHub, replace the `git+file://…` URL in `pkg/PKGBUILD` with
`git+https://github.com/Ryu-CZ/plasma-handoff.git`, keeping the source name.

Create `/etc/plasma-handoff/disabled` to force stock Plasma for everyone, or
`~/.config/plasma-handoff/disabled` for your account. Remove the file to undo.
If the desktop will not start, press **Ctrl+Alt+F3**, log in, and run
`sudo plasma-handoff disable` before starting a new graphical session.

### Manjaro with SDDM

The session patches apply to Plasma 6.8.2 and 6.8.3. On Manjaro with SDDM,
use the session build for lock/unlock and the splash-to-desktop handoff.
Leave `greeter enable` off: the optional logout handoff needs Plasma Login
Manager, not SDDM. The patches do not address DisplayPort link blanking or
flicker during normal desktop use.

## Login screen and local patches

On Plasma Login Manager, after a successful build, run
`sudo plasma-handoff greeter enable` to enable the logout handoff.
See [the migration guide](docs/MIGRATE.md#part-b-login-screen-and-logout-holder)
if you use the v7 holder.

If you built a login theme such as `mytheme` from patched
plasma-login-manager source, export its changes as one patch against the
installed plasma-login-manager version. Then run:

```bash
sudo plasma-handoff greeter add-patch plasma-login-manager mytheme.patch
sudo plasma-handoff build
```

The build applies local patches after the packaged ones. The theme's own
drop-ins can stay as the fallback. The packaged login screen drop-ins use
`80-plasma-handoff.conf` so they sort after a theme's `70-` drop-ins.
Without matching local patches, the launcher runs the theme's program.

Local patches live in `/etc/plasma-handoff/patches/greeter/`, under
`plasma-login-manager` or `kwin`. Use `plasma-handoff status` to list them
and `sudo plasma-handoff greeter remove-patch plasma-login-manager mytheme.patch`
to remove the example patch before rebuilding.

## Self-tests

No root and no live effect; everything runs in a scratch folder.

```bash
PLASMA_HANDOFF_TEST_TMP=$PWD/.test-tmp bash tests/run.sh
```

Building needs about 8 GB RAM, the build dependencies of the three
components, and network access to invent.kde.org.

## History

Earlier research and dated test results are in the project repos this one
was assembled from:
[plasma-lock-handoff](https://github.com/Ryu-CZ/plasma-lock-handoff),
[plasma-login-handoff](https://github.com/Ryu-CZ/plasma-login-handoff),
[plasma-logout-handoff](https://github.com/Ryu-CZ/plasma-logout-handoff).

## License

GPL-2.0-or-later, the same as the KDE code the patches change.
