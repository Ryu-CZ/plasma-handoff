#!/bin/sh
# The holder owns the display-settings backup and validation for both paths.
case $#:${1:-} in
    0:) exec "${0%/*}/logout-holder" --sync-outputs ;;
    1:--restore) exec "${0%/*}/logout-holder" --restore-outputs ;;
    *) echo "usage: $0 [--restore]" >&2; exit 2 ;;
esac
