#!/usr/bin/env bash
# After a login: which of your processes started with a build path or a patched
# flag in their environment? Read only; run it in any terminal.
#
# Expected: flags (no paths) in kwin_wayland_wrapper, kwin_wayland, plasmashell
# and, while the screen is locked, kscreenlocker_greet. /proc/PID/environ is the
# environment at start, so a flag a program removes later still shows there.
# Anything else is a leak. Exit status 1 if there is one.
paths='^(LD_LIBRARY_PATH|PATH|XDG_DATA_DIRS)=.*plasma-handoff/builds/'
flags='^(KWIN_EXPERIMENTAL|KWIN_LOGIN|KSCREENLOCKER_EXPERIMENTAL|PLASMA_EXPERIMENTAL)[A-Z_]*='
checked=0 leaks=0 unreadable=()
expected=() mapped=()
for p in /proc/[0-9]*; do
    [[ -O $p ]] || continue
    exe=$(readlink "$p/exe" 2>/dev/null)
    name=${exe% (deleted)}
    name=${name##*/}
    [[ -n $name ]] || name=$(cat "$p/comm" 2>/dev/null)
    if ! env=$(tr '\0' '\n' 2>/dev/null <"$p/environ"); then
        [[ -d $p ]] && unreadable+=("$name")
        continue
    fi
    checked=$((checked + 1))
    grep -qE '/plasma-handoff/builds/.*/lib/' "$p/maps" 2>/dev/null && mapped+=("$name")
    hits=$(grep -E "$paths|$flags" <<<"$env" | cut -d= -f1 | tr '\n' ' ')
    [[ -n $hits ]] || continue
    case $name in
    kwin_wayland_wrapper | kwin_wayland | plasmashell | kscreenlocker_greet)
        if ! grep -qE "$paths" <<<"$env"; then
            expected+=("$name ${p#/proc/}: $hits")
            continue
        fi
        ;;
    esac
    leaks=$((leaks + 1))
    echo "LEAK $name ${p#/proc/}: $hits"
done
printf 'expected: %s\n' "${expected[@]:-none}"
echo "patched libraries mapped by: $(printf '%s\n' "${mapped[@]}" | sort | uniq -c | awk '{printf "%s (%s) ", $2, $1}')"
manager=$(systemctl --user show-environment | grep -cE "$paths|$flags")
echo "user manager environment: $manager matching variables"
((${#unreadable[@]})) && echo "not readable: $(printf '%s\n' "${unreadable[@]}" | sort -u | tr '\n' ' ')"
echo "checked $checked processes: $leaks leaking"
((leaks == 0 && manager == 0))
