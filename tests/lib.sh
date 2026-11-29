# Shared helpers for the self-tests. Sourced by bash test scripts.
set -u

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
pass=0
fail=0
current_test=

# Scratch space: never /tmp (wiped on reboot is fine for tests, but keep all
# project state in one place).
test_root=${PLASMA_HANDOFF_TEST_TMP:-${PH_TEST_TMP:-${XDG_CACHE_HOME:-$HOME/.cache}/plasma-handoff-maint/test-tmp}}
mkdir -p "$test_root"
T=$(mktemp -d "$test_root/run.XXXXXX")
export TMPDIR=$T
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf -- "${T:?}"' EXIT

t() {
    current_test=$1
}

ok() {
    pass=$((pass + 1))
}

bad() {
    fail=$((fail + 1))
    echo "FAIL [$current_test]: $*" >&2
}

expect_contains() {
    # $1 haystack, $2 needle
    if [[ $1 == *"$2"* ]]; then ok; else bad "expected to contain '$2', got: $1"; fi
}

expect_not_contains() {
    if [[ $1 != *"$2"* ]]; then ok; else bad "expected not to contain '$2', got: $1"; fi
}

expect_eq() {
    if [[ $1 == "$2" ]]; then ok; else bad "expected '$2', got '$1'"; fi
}

finish() {
    echo "$(basename "$0"): $pass passed, $fail failed"
    [[ $fail == 0 ]]
}

# A fake pacman local database: one directory per name-version-pkgrel with a
# desc file, like /var/lib/pacman/local.
fake_pkg() {
    # $1 db dir, $2 name, $3 version-pkgrel
    mkdir -p "$1/$2-$3"
    printf '%%NAME%%\n%s\n\n%%VERSION%%\n%s\n\n' "$2" "$3" >"$1/$2-$3/desc"
}

# A fake program that prints how it was started.
fake_prog() {
    # $1 path, $2 label
    mkdir -p "$(dirname "$1")"
    cat >"$1" <<EOF
#!/bin/sh
echo "RAN $2 \$*"
echo "ENV LD_LIBRARY_PATH=\${LD_LIBRARY_PATH-<unset>}"
echo "ENV PATH=\${PATH-<unset>}"
echo "ENV XDG_DATA_DIRS=\${XDG_DATA_DIRS-<unset>}"
env | grep -E '^(KWIN|PLASMA|KSCREENLOCKER)_' | sort | sed 's/^/ENV /'
EOF
    chmod +x "$1"
}
