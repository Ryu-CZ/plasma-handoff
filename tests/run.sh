#!/usr/bin/env bash
# Runs all self-tests. No live effect: everything happens in scratch
# directories under ~/.cache/plasma-handoff-maint/test-tmp by default.
# Set PLASMA_HANDOFF_TEST_TMP to use a different directory.
set -u
dir=$(dirname "$0")
rc=0
sh -n "$dir/../bin/guard" || rc=1
bash -n "$dir/../bin/plasma-handoff" || rc=1
for t in "$dir"/test-*.sh; do
    bash "$t" || rc=1
done
exit "$rc"
