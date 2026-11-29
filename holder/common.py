"""Policy shared by the greeter launcher and the logout holder."""

import hashlib
import os
from pathlib import Path
import stat
import subprocess
import sys

HERE = Path(__file__).resolve().parent
APP = HERE.parent
# -I omits the script directory. Use the package's own publisher checks.
sys.path.insert(0, str(APP if (APP / "publish.py").is_file() else APP / "lib"))
from publish import Rejected, check_packages, directory, finished_id, parse_manifest, read_regular


TEST = os.environ.get("PH_TEST") == "1"
ROOT = Path(os.environ.get("PH_STOCK_PREFIX", "") if TEST else "/")
CONFIG = Path(os.environ["PH_SYSTEM_CONFIG"] if TEST else "/etc/plasma-handoff")
STATE = Path(os.environ["PH_SYSTEM_LIB"] if TEST else "/var/lib/plasma-handoff")
PACMAN_LOCAL = Path(os.environ["PH_PACMAN_LOCAL"] if TEST else "/var/lib/pacman/local")
PACMAN_LOCK = Path(os.environ["PH_PACMAN_LOCK"] if TEST else "/var/lib/pacman/db.lck")
ROOT_UID = int(os.environ.get("PH_ROOT_UID", "0")) if TEST else 0
REQUIRED_PACKAGES = {"kwin", "qt6-wayland", "plasma-login-manager"}
COPIES = ("kwin_wayland", "libkwin.so.6", "plasma-login-wallpaper")
GREETER_COPY = "plasma-login-greeter"
PATCH_COMPONENTS = {"kwin", "plasma-login-manager"}


def require_enabled():
    if os.path.lexists(CONFIG / "disabled"):
        raise Rejected("system kill switch is present")
    if not (CONFIG / "greeter-enabled").is_file():
        raise Rejected("greeter is disabled")


def trusted_node(path, kind):
    info = path.lstat()
    if not kind(info.st_mode) or info.st_uid != ROOT_UID or info.st_mode & 0o6022:
        raise Rejected(f"unsafe ownership, permissions or type: {path}")


def walk_error(error):
    raise error


def published_build():
    link = STATE / "greeter-current"
    builds = STATE / "greeter"
    if not link.is_symlink():
        raise Rejected("no published greeter build (greeter-current missing)")
    try:
        build = link.resolve(strict=True)
    except (FileNotFoundError, RuntimeError):
        raise Rejected("cannot resolve greeter-current") from None
    if build.parent != builds or not finished_id(build.name):
        raise Rejected("greeter-current points outside the greeter builds")
    for path in (STATE, builds, build):
        trusted_node(path, stat.S_ISDIR)
    # The published copies are regular files. Inspect metadata and libraries
    # as well as executables before calling the dynamic loader.
    for parent, dirs, files in os.walk(build, onerror=walk_error):
        for name in dirs:
            trusted_node(Path(parent) / name, stat.S_ISDIR)
        for name in files:
            trusted_node(Path(parent) / name, stat.S_ISREG)
    for name in COPIES:
        path = build / name
        if not path.is_file() or (name != "libkwin.so.6" and not os.access(path, os.X_OK)):
            raise Rejected(f"missing or unusable greeter copy: {name}")
    check_packages(build, PACMAN_LOCAL, PACMAN_LOCK, REQUIRED_PACKAGES, "PACKAGES")
    return build


def local_patch_components(build):
    metadata = build / "LOCAL_PATCHES"
    manifest = build / "MANIFEST"
    # Older bundles predate LOCAL_PATCHES.
    if not metadata.exists() and not manifest.exists():
        return set()
    with directory(build) as parent:
        entries = parse_manifest(read_regular(parent, "MANIFEST", 16 * 1024 * 1024))
        if "LOCAL_PATCHES" not in entries and not metadata.exists():
            return set()
        data = read_regular(parent, "LOCAL_PATCHES", 128)
    actual = hashlib.sha256(data).hexdigest(), stat.S_IMODE(metadata.stat().st_mode)
    if actual != entries.get("LOCAL_PATCHES"):
        raise Rejected("LOCAL_PATCHES does not match MANIFEST")
    lines = data.decode("ascii").splitlines()
    components = set(lines)
    if components - PATCH_COMPONENTS or len(components) != len(lines):
        raise Rejected("invalid LOCAL_PATCHES component list")
    return components


def checked_linkage(build, copies, env):
    for name in copies:
        if os.geteuid() == 0 and not TEST:
            raise Rejected("greeter linkage checks require an unprivileged user")
        try:
            result = subprocess.run([ROOT / "usr/bin/ldd", "-r", build / name], env=env,
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    text=True, errors="replace", timeout=3, check=False)
        except subprocess.TimeoutExpired:
            raise Rejected(f"ldd -r timed out for {name}") from None
        for line in result.stdout.splitlines():
            if "not found" in line or "undefined symbol" in line:
                raise Rejected(f"{name} does not load: {line.strip()}")
        if result.returncode:
            raise Rejected(f"ldd -r failed for {name} (exit {result.returncode})")
