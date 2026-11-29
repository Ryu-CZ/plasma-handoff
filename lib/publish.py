"""Write a staging manifest and import a build without trusting staging paths."""

from collections import Counter, deque
from contextlib import contextmanager
from datetime import datetime
import hashlib
import os
from pathlib import Path
import re
import shutil
import stat
import sys
import tempfile
from typing import NamedTuple


BUILD_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+:-]*")
LOG_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*\.log")
DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW


class Layout(NamedTuple):
    builds: str
    prefix: str
    inventory: str


LAYOUTS = {
    "session": Layout("builds", "", "STAMP"),
    "greeter": Layout("greeter", "greeter-", "PACKAGES"),
}


class Rejected(Exception):
    pass


@contextmanager
def fd_open(name, flags, parent=None):
    fd = os.open(name, flags, dir_fd=parent)
    try:
        yield fd
    finally:
        os.close(fd)


@contextmanager
def directory(path):
    # Every component is opened without following links, including components
    # above the staging directory that are writable by the service account.
    fd = os.open("/", DIR_FLAGS)
    try:
        for part in Path(os.path.abspath(path)).parts[1:]:
            child = os.open(part, DIR_FLAGS, dir_fd=fd)
            os.close(fd)
            fd = child
        yield fd
    finally:
        os.close(fd)


def regular_stream(fd):
    # Reopen the pinned O_PATH descriptor, so a racing rename cannot cause a
    # FIFO, a device, or a substituted symlink to be opened for reading as root.
    return open(f"/proc/self/fd/{fd}", "rb")


def read_regular(parent, name, limit, *, truncate=False):
    with fd_open(name, os.O_PATH | os.O_NOFOLLOW, parent) as fd:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_mode & 0o6000:
            raise Rejected(f"unsafe {name!r}: expected a regular, unlinked file")
        with regular_stream(fd) as source:
            data = source.read(limit + 1)
    if len(data) > limit:
        if not truncate:
            raise Rejected(f"{name!r} exceeds the size limit")
        return data[:limit] + b"\n[log truncated]\n"
    return data


def safe_links(links):
    for path, target in links.items():
        parts = path.split("/")[:-1]
        pending = deque(target.split("/"))
        followed = 0
        while pending:
            part = pending.popleft()
            if part in ("", "."):
                continue
            if part == "..":
                if not parts:
                    raise Rejected(f"symlink {path!r} leaves the build")
                parts.pop()
                continue
            nested = links.get("/".join([*parts, part]))
            if nested is None:
                parts.append(part)
                continue
            followed += 1
            if followed >= 40:
                raise Rejected(f"symlink loop or chain too long at {path!r}")
            pending.extendleft(reversed(nested.split("/")))


def walk_tree(root, expected=None, destination=None):
    entries = {}
    links = {}
    link_counts = Counter()
    inodes = {}

    def walk(parent, prefix):
        if os.fstat(parent).st_mode & 0o6000:
            raise Rejected(f"setuid or setgid bits on {prefix or '.'!r}")
        for name in os.listdir(parent):
            if not prefix and name == "MANIFEST":
                continue
            path = prefix + name
            if "\n" in name or "\r" in name:
                raise Rejected(f"newline in build path {path!r}")
            with fd_open(name, os.O_PATH | os.O_NOFOLLOW, parent) as fd:
                info = os.fstat(fd)
                mode = stat.S_IMODE(info.st_mode)
                if mode & 0o6000:
                    raise Rejected(f"setuid or setgid bits on {path!r}")
                if stat.S_ISDIR(info.st_mode):
                    if destination is not None:
                        (destination / path).mkdir(mode=0o755)
                    # Reopen the pinned directory, including if it was renamed.
                    with fd_open(f"/proc/self/fd/{fd}", os.O_RDONLY | os.O_DIRECTORY) as subdir:
                        walk(subdir, path + "/")
                    continue
                if not (stat.S_ISLNK(info.st_mode) or stat.S_ISREG(info.st_mode)):
                    raise Rejected(f"special file {path!r}")
                if expected is not None:
                    if path not in expected:
                        raise Rejected(f"unlisted file {path!r}")
                    if mode != expected[path][1]:
                        raise Rejected(f"mode mismatch for {path!r}")
                key = info.st_dev, info.st_ino
                link_counts[key] += 1
                inodes[path] = (key, info.st_nlink)
                digest = hashlib.sha256()
                if stat.S_ISLNK(info.st_mode):
                    target = os.readlink("", dir_fd=fd)
                    if target.startswith("/"):
                        raise Rejected(f"absolute symlink {path!r}")
                    links[path] = target
                    digest.update(os.fsencode(target))
                else:
                    with regular_stream(fd) as source:
                        if destination is not None:
                            target_file = destination / path
                            with target_file.open("xb") as output:
                                for chunk in iter(lambda: source.read(1024 * 1024), b""):
                                    digest.update(chunk)
                                    output.write(chunk)
                            mode &= ~0o022
                            target_file.chmod(mode)
                        else:
                            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                                digest.update(chunk)
                if os.fstat(fd).st_nlink != info.st_nlink:
                    raise Rejected(f"link count changed for {path!r}")
                if expected is not None and digest.hexdigest() != expected[path][0]:
                    raise Rejected(f"hash mismatch for {path!r}")
                entries[path] = (digest.hexdigest(), mode)

    walk(root, "")
    for path, (key, count) in inodes.items():
        if count != link_counts[key]:
            raise Rejected(f"hard link to outside the build at {path!r}")
    if expected is not None and (missing := expected.keys() - entries.keys()):
        raise Rejected(f"missing file {min(missing)!r} listed in MANIFEST")
    safe_links(links)
    if destination is not None:
        for path, target in links.items():
            (destination / path).symlink_to(target)
    return entries


def manifest_bytes(entries):
    return b"".join(os.fsencode(f"{digest} {mode:04o} {path}\n")
                    for path, (digest, mode) in sorted(entries.items()))


def parse_manifest(raw):
    entries = {}
    for line in os.fsdecode(raw).split("\n"):
        if not line:
            continue
        fields = line.split(" ", 2)
        if len(fields) != 3:
            raise Rejected("malformed MANIFEST line")
        digest, mode, path = fields
        if (not re.fullmatch(r"[0-9a-f]{64}", digest) or not re.fullmatch(r"[0-7]{4}", mode)
                or any(part in ("", ".", "..") for part in path.split("/"))
                or path == "MANIFEST" or path in entries):
            raise Rejected(f"invalid or duplicate MANIFEST entry {path!r}")
        entries[path] = digest, int(mode, 8)
    return entries


def check_packages(payload, db, lock, required, inventory):
    stamp = payload / inventory
    if stamp.is_symlink() or not stamp.is_file():
        raise Rejected(f"missing regular {inventory}")
    packages = set()
    if lock.exists():
        raise Rejected("package update in progress")
    for line in stamp.read_text().splitlines():
        if not line or line.startswith("#"):
            continue
        fields = line.rsplit("-", 2)
        if len(fields) != 3 or any(not BUILD_ID.fullmatch(field) for field in fields):
            raise Rejected(f"malformed {inventory} line {line!r}")
        if not (db / line).is_dir():
            raise Rejected(f"package changed: {line} is not installed")
        if fields[0] in packages:
            raise Rejected(f"duplicate package in {inventory}: {fields[0]}")
        packages.add(fields[0])
    if missing := required - packages:
        raise Rejected(f"{inventory} missing required packages: {', '.join(sorted(missing))}")
    if lock.exists():
        raise Rejected("package update in progress")


def finished_id(name):
    return BUILD_ID.fullmatch(name) and not name.endswith(".tmp")


def newest_staging(parent):
    candidates = []
    for name in os.listdir(parent):
        if not finished_id(name):
            continue
        try:
            with fd_open(name, DIR_FLAGS, parent) as fd:
                os.stat("MANIFEST", dir_fd=fd, follow_symlinks=False)
                candidates.append((os.fstat(fd).st_mtime_ns, name))
        except (FileNotFoundError, NotADirectoryError):
            continue
    return max(candidates)[1] if candidates else None


def trusted_directory(path, root_uid):
    path.mkdir(mode=0o755, exist_ok=True)
    info = path.lstat()
    if (not stat.S_ISDIR(info.st_mode) or info.st_uid != root_uid or info.st_mode & 0o6022
            or (os.geteuid() == 0 and info.st_gid != 0)):
        raise Rejected(f"unsafe published directory: {path}")


def atomic_write(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, prefix=f".{path.name}.", delete=False) as out:
        tmp = Path(out.name)
        try:
            out.write(data)
            out.close()
            tmp.chmod(0o644)
            tmp.replace(path)
        finally:
            tmp.unlink(missing_ok=True)


def report(opt, root_uid, message, *, prefix="", failed=False, build=None, work=None):
    message = " ".join("".join(c if c.isprintable() else " " for c in message).split())
    status = opt / f"{prefix}status"
    last_failure = "none"
    if failed:
        last_failure = message
    elif status.is_file():
        for line in status.read_text().splitlines():
            if line.startswith("last failure: "):
                last_failure = line.removeprefix("last failure: ")
    timestamp = datetime.now().astimezone().isoformat(timespec="seconds")
    result = f"last result: {timestamp} {message}\nlast failure: {last_failure}\n"
    print(f"{prefix.removesuffix('-')}: {message}" if prefix else message,
          file=sys.stderr if failed else sys.stdout)
    atomic_write(status, result.encode("utf-8", "backslashreplace"))
    logs = opt / f"{prefix}logs"
    trusted_directory(logs, root_uid)
    atomic_write(logs / "latest", result.encode("utf-8", "backslashreplace"))
    if build and finished_id(build):
        saved = logs / build
        trusted_directory(saved, root_uid)
        atomic_write(saved / "result", result.encode("utf-8", "backslashreplace"))
        try:
            with directory(work / "runs" / build / "logs") as source:
                names = sorted(name for name in os.listdir(source) if LOG_NAME.fullmatch(name))
                for name in names[:64]:
                    try:
                        data = read_regular(source, name, 16 * 1024 * 1024, truncate=True)
                    except (OSError, Rejected):
                        continue
                    atomic_write(saved / name, data)
        except OSError as error:
            if not isinstance(error, FileNotFoundError):
                print(f"could not save build logs: {error}", file=sys.stderr)


def switch_current(opt, tmp, build, layout):
    current = opt / f"{layout.prefix}current"
    previous = opt / f"{layout.prefix}previous"
    new_current, new_previous = tmp / "current", tmp / "previous"
    new_current.symlink_to(f"{layout.builds}/{build}")
    old_previous = None
    if current.is_symlink():
        old_current = os.readlink(current)
        if previous.is_symlink():
            old_previous = os.readlink(previous)
        new_previous.symlink_to(old_current)
        new_previous.replace(previous)
    try:
        new_current.replace(current)
    except OSError:
        if current.is_symlink():
            if old_previous is None:
                previous.unlink()
            else:
                new_previous.symlink_to(old_previous)
                new_previous.replace(previous)
        raise


def prune_builds(opt, layout):
    protected = {(opt / f"{layout.prefix}{name}").resolve() for name in ("current", "previous")}
    others = [path for path in (opt / layout.builds).iterdir()
              if finished_id(path.name) and not path.is_symlink() and path.is_dir() and path not in protected]
    others.sort(key=lambda path: (path.stat().st_mtime_ns, path.name), reverse=True)
    for path in others[3:]:
        shutil.rmtree(path)


def publish(opt, work, db, lock, root_uid, required, flavour="session"):
    layout = LAYOUTS[flavour]
    build = None
    try:
        try:
            with directory(work / "staging") as staging:
                build = newest_staging(staging)
                if build is None:
                    return 0
                builds = opt / layout.builds
                trusted_directory(builds, root_uid)
                final = builds / build
                if final.is_dir() and not final.is_symlink():
                    return 0  # Already imported. In particular, respect a rollback.
                with fd_open(build, DIR_FLAGS, staging) as candidate:
                    expected = parse_manifest(read_regular(candidate, "MANIFEST", 16 * 1024 * 1024))
                    with tempfile.TemporaryDirectory(dir=opt, prefix=".publish.") as private:
                        tmp = Path(private)
                        payload = tmp / "payload"
                        payload.mkdir(mode=0o755)
                        entries = walk_tree(candidate, expected, payload)
                        (payload / "MANIFEST").write_bytes(manifest_bytes(entries))
                        check_packages(payload, db, lock, required, layout.inventory)
                        payload.rename(final)
                        try:
                            switch_current(opt, tmp, build, layout)
                        except OSError:
                            shutil.rmtree(final)
                            raise
        except FileNotFoundError:
            if build is None and not (work / "staging").exists():
                return 0
            raise
    except (OSError, Rejected, UnicodeError, RecursionError) as error:
        report(opt, root_uid, f"publish rejected {build or 'staging'}: {error}", prefix=layout.prefix, failed=True,
               build=build, work=work)
        return 1
    # Executed under the publication lock shared with rollback.
    shutil.rmtree(opt / f"{layout.prefix}held", ignore_errors=True)
    report(opt, root_uid, f"published {build}", prefix=layout.prefix, build=build, work=work)
    prune_builds(opt, layout)
    return 0


def invocation_record(runtime, name):
    invocation = os.environ.get("INVOCATION_ID")
    if not invocation:
        return None
    try:
        with directory(runtime) as fd:
            recorded, _, body = read_regular(fd, name, 8192).decode(errors="replace").partition("\n")
        if recorded == invocation:
            return body
    except (OSError, Rejected):
        pass
    return None


def main(action, *args):
    if action == "manifest":
        root = Path(args[0])
        with directory(root) as fd:
            manifest = manifest_bytes(walk_tree(fd))
        (root / "MANIFEST").write_bytes(manifest)
        return 0
    opt, work, runtime, db, lock = map(Path, args[:5])
    root_uid = int(args[5])
    flavour = args[6]
    layout = LAYOUTS[flavour]
    os.umask(0o022)
    if os.geteuid() == 0:
        os.setegid(0)
    failure = invocation_record(runtime, f"{layout.prefix}build-failure")
    if failure is not None:
        build, _, reason = failure.partition("\n")
        report(opt, root_uid, f"build failed: {reason}", prefix=layout.prefix, failed=True, build=build, work=work)
        return int(action == "publish")
    if action == "build-failed":
        active = (invocation_record(runtime, "build-flavour") or "session").strip()
        if active == flavour:
            reason = " ".join(os.environ.get(key, "") for key in ("SERVICE_RESULT", "EXIT_CODE", "EXIT_STATUS"))
            report(opt, root_uid, f"build failed: {reason}", prefix=layout.prefix, failed=True)
            return 0
    # If the service was interrupted, any completed sibling stage can still publish.
    return publish(opt, work, db, lock, root_uid, set(args[7:]), flavour)


if __name__ == "__main__":
    try:
        sys.exit(main(*sys.argv[1:]))
    except (OSError, Rejected, UnicodeError, RecursionError) as error:
        sys.exit(f"plasma-handoff: {error}")
