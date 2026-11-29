# Move from the per-user install and the v7 holder to the package

For a PC that runs the per-user install (tool in `~/.local/lib/plasma-handoff`,
builds in `~/.local/opt/plasma-handoff`) and optionally the v7 logout holder
(`/usr/local/lib/logout-holder`). Each part has its own rollback. Nothing is
deleted; old files are moved to one backup folder.

Do the session (part A) and the login screen (part B) on separate logins,
so a problem points to one change.

## Part A: session (lock and sign-in)

| Step | Who | Command | Rollback |
|---|---|---|---|
| A1 | user | Build the package: `cd pkg && makepkg -f` | none needed |
| A2 | root | `sudo pacman -U pkg/plasma-handoff-*.pkg.tar.zst` (newest file). Changes nothing yet | `sudo pacman -R plasma-handoff` |
| A3 | root | `sudo plasma-handoff build` (10 to 30 min). Then `plasma-handoff status`: both flavours `published` | none needed |
| A4 | user | Stop the per-user units and move them to a backup folder (below) | Move them back (below) |
| A5 | user | Seed the startup image: `install -Dm600 ~/.local/opt/plasma-handoff/current/wallpaper.jpg ~/.local/state/plasma-handoff/startup.jpg` | `rm ~/.local/state/plasma-handoff/startup.jpg` |
| A6 | root | `sudo plasma-handoff enable` | `sudo plasma-handoff disable` |
| A7 | user | Log out and in. Check lock and unlock, then the journal (below) | A6 and A4 rollback, log in again |

A4, the per-user units. Their `90-` drop-ins sort after the packaged `50-`
ones and would win, and their health service has the packaged unit's name.

```bash
b=~/.local/state/plasma-handoff-migration/$(date +%Y%m%dT%H%M)
u=~/.config/systemd/user
systemctl --user disable --now plasma-handoff-maint.timer plasma-handoff-watch.path
mkdir -p "$b"
mv -n "$u"/plasma-handoff-{health,maint}.service "$u"/plasma-handoff-maint.timer \
    "$u"/plasma-handoff-watch.path "$b"/
mkdir -p "$b"/kwin.d "$b"/plasmashell.d "$b"/wants
mv -n "$u"/plasma-kwin_wayland.service.d/90-plasma-handoff.conf "$b"/kwin.d/
mv -n "$u"/plasma-plasmashell.service.d/90-plasma-handoff.conf "$b"/plasmashell.d/
mv -n "$u"/plasma-workspace.target.wants/plasma-handoff-health.service "$b"/wants/ 2>/dev/null || :
systemctl --user daemon-reload
echo "$b"
```

Rollback: move each file back to where it came from, run
`systemctl --user daemon-reload`, then
`systemctl --user enable plasma-handoff-maint.timer plasma-handoff-watch.path`.

A7, the journal after the new login:

```bash
journalctl --user -b -o cat | grep -E 'plasma-handoff guard|startup wallpaper|identity granted'
```

Expected: `patched: /var/lib/plasma-handoff/builds/…` for kwin and plasmashell,
`startup wallpaper: user …/startup.jpg`, and `Lock wallpaper identity granted`.

## Part B: login screen and logout holder

Only after part A works for at least one login.

If the login screen uses a theme built from patched plasma-login-manager
source, export its changes as one patch against your installed version. Run
`sudo plasma-handoff greeter add-patch plasma-login-manager mytheme.patch`
and `sudo plasma-handoff build` before B2. Keep the theme's drop-ins as a
fallback. The packaged `80-plasma-handoff.conf` drop-ins sort after a theme's
`70-` drop-ins and use the rebuilt copies when they include the theme patches.

| Step | Who | Command | Rollback |
|---|---|---|---|
| B1 | root | Remove v7 with its own bundle: `sudo bash <v7 bundle>/install.sh --restore` | `sudo bash <v7 bundle>/install.sh` |
| B2 | root | `sudo plasma-handoff greeter enable`. The holder and the greeter copies apply from the next logout. The re-login wait (PATH drop-in of `plasmalogin.service`) applies from the next boot | `sudo plasma-handoff greeter disable`, then B1 rollback |
| B3 | user | Log out: the desktop frame should stay until the login screen. Then restart and shut down once each | B2 rollback |

The journal: `journalctl -b -t plasma-handoff -t logout-holder` and
`journalctl -b -g 'greeter-start'`.

## Part C: splash (optional)

`plasma-handoff splash on`, then log out and in. Undo: `plasma-handoff splash off`.

## Recovery

If the desktop or the login screen does not come up: Ctrl+Alt+F3, log in,
then run `sudo plasma-handoff disable` (session) or
`sudo plasma-handoff greeter disable` (login screen), and log in again. If the
login screen stays black, reboot.

## Later

After a week without problems: remove the per-user tool
(`~/.local/lib/plasma-handoff`), its builds (`~/.local/opt/plasma-handoff`)
and the backup folder.
