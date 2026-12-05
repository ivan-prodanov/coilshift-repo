#!/bin/bash
# Behaviour test for the megaphone overlay in hooks/apply.sh and hooks/remove.sh: runs them
# against a stub car API (lib/csdk.sh replaced) and a fake /proc/1/mountinfo.
#
# The stub records each API call in $work/calls. A PUT /overlays/megaphone rewrites the fake
# mountinfo to what the case says the daemon's bind would give (exec or noexec); a DELETE
# removes the line. Bash 3.2 safe, like the car. Usage: quick-sounds/test/hooks.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
real="$here/../coilshift/io.github.ivan-prodanov.quick-sounds"
work=$(mktemp -d "${TMPDIR:-/tmp}/qs-hooks.XXXXXX")
trap 'rm -rf "$work"' EXIT
fails=0

pkg="$work/pkg"
mkdir -p "$pkg/lib" "$pkg/bin" "$pkg/hooks"
cp "$real/hooks/apply.sh" "$real/hooks/remove.sh" "$pkg/hooks/"
cp "$real/bin/megaphone" "$pkg/bin/megaphone"
cat > "$pkg/lib/csdk.sh" <<'EOF'
# stub car API for test/hooks.sh
csdk_json_string() { printf '"%s"' "$1"; }
csdk_log() { printf 'LOG %s %s\n' "$1" "$2" >> "$WORK/calls"; }
csdk_api() {
    printf 'API %s %s %s\n' "$1" "$2" "${3-}" >> "$WORK/calls"
    mi="$CSDK_FAKE_ROOT/proc/1/mountinfo"
    case "$1 $2" in
        "PUT /overlays/megaphone")
            [ -n "${FAIL_PUT:-}" ] && return 22
            grep -v ' /usr/bin/megaphone ' "$mi" > "$mi.new" 2>/dev/null; mv -f "$mi.new" "$mi"
            echo "6335 24 0:21 /coilshift/pkgs/x/megaphone /usr/bin/megaphone $PUT_OPTS shared:102 - tmpfs tmpfs rw" >> "$mi" ;;
        "DELETE /overlays/megaphone")
            grep -v ' /usr/bin/megaphone ' "$mi" > "$mi.new" 2>/dev/null; mv -f "$mi.new" "$mi" ;;
    esac
    return 0
}
EOF
export WORK="$work"

# run_case NAME BEFORE PUT_OPTS [FAIL_PUT]: a fresh run dir and fake root, BEFORE = the
# options of a megaphone mount already there ("" = none), then apply.sh.
run_case() {
    rm -rf "$work/run" "$work/root" "$work/calls"
    mkdir -p "$work/root/proc/1"
    echo "27 24 0:21 / /run rw,nosuid,nodev,relatime - tmpfs tmpfs rw,mode=755" > "$work/root/proc/1/mountinfo"
    if [ -n "$2" ]; then
        echo "6335 24 253:17 /lib/coilshift/pkgs/q/bin/megaphone /usr/bin/megaphone $2 shared:102 - ext4 /dev/mapper/slc-var.crypt rw" >> "$work/root/proc/1/mountinfo"
    fi
    : > "$work/calls"
    CSDK_PACKAGE_DIR="$pkg" CSDK_RUN="$work/run" CSDK_FAKE_ROOT="$work/root" PUT_OPTS="$3" FAIL_PUT="${4-}" \
        bash "$pkg/hooks/apply.sh"
    rc=$?
    calls=$(cat "$work/calls")
}

check() { # check WHAT CONDITION...
    local what=$1; shift
    if "$@"; then echo "ok   $what"; else echo "FAIL $what"; echo "$calls" | sed 's/^/     | /'; fails=$((fails + 1)); fi
}
has() { case "$calls" in *"$1"*) return 0 ;; esac; return 1; }
count() { printf '%s\n' "$calls" | grep -c -F -e "$1"; }
mounted_exec() { grep ' /usr/bin/megaphone ' "$work/root/proc/1/mountinfo" | grep -q -v noexec; }
not_mounted() { ! grep -q ' /usr/bin/megaphone ' "$work/root/proc/1/mountinfo"; }

# 1. Fresh install: one PUT of the /run copy, no DELETE, an executable identical copy.
run_case fresh "" "rw,nosuid,nodev,relatime"
check "fresh: exit 0" [ "$rc" -eq 0 ]
check "fresh: PUT names the copy in CSDK_RUN" has "API PUT /overlays/megaphone {\"target\":\"/usr/bin/megaphone\",\"source\":\"$work/run/megaphone\"}"
check "fresh: no DELETE" [ "$(count 'API DELETE')" -eq 0 ]
check "fresh: no warning" [ "$(count 'LOG warn')" -eq 0 ]
check "fresh: copy is identical" cmp -s "$pkg/bin/megaphone" "$work/run/megaphone"
check "fresh: copy is 0755" [ "$(stat -f %Lp "$work/run/megaphone" 2>/dev/null || stat -c %a "$work/run/megaphone")" = 755 ]
check "fresh: exec mount" mounted_exec

# 2. Update over 1.0.6: its noexec overlay is bound. DELETE first, then PUT; ends executable.
run_case update "rw,nosuid,nodev,noexec,relatime,nosymfollow" "rw,nosuid,nodev,relatime"
check "update: exit 0" [ "$rc" -eq 0 ]
check "update: DELETE before PUT" [ "$(printf '%s\n' "$calls" | grep -E -o 'API (DELETE|PUT)' | tr '\n' ' ')" = "API DELETE API PUT " ]
check "update: no warning" [ "$(count 'LOG warn')" -eq 0 ]
check "update: exec mount" mounted_exec

# 3. The bind still comes out noexec: fall back to Tesla's own megaphone, warn, exit 0.
run_case noexec "" "rw,nosuid,nodev,noexec,relatime"
check "noexec: exit 0" [ "$rc" -eq 0 ]
check "noexec: PUT then DELETE" [ "$(printf '%s\n' "$calls" | grep -E -o 'API (DELETE|PUT)' | tr '\n' ' ')" = "API PUT API DELETE " ]
check "noexec: warns" has "LOG warn the megaphone overlay is mounted noexec"
check "noexec: stock megaphone (no overlay)" not_mounted

# 4. The PUT fails: stock megaphone, warn, exit 0.
run_case putfail "" "rw" 1
check "putfail: exit 0" [ "$rc" -eq 0 ]
check "putfail: warns" has "LOG warn megaphone overlay failed"

# 5. Rerun with a changed script: the copy is rewritten in place (same inode).
run_case first "" "rw,nosuid,nodev,relatime"
ino1=$(ls -i "$work/run/megaphone" | awk '{print $1}')
echo "# changed" >> "$pkg/bin/megaphone"
CSDK_PACKAGE_DIR="$pkg" CSDK_RUN="$work/run" CSDK_FAKE_ROOT="$work/root" PUT_OPTS="rw" bash "$pkg/hooks/apply.sh"
ino2=$(ls -i "$work/run/megaphone" | awk '{print $1}')
check "rerun: same inode" [ "$ino1" = "$ino2" ]
check "rerun: new bytes" cmp -s "$pkg/bin/megaphone" "$work/run/megaphone"
cp "$real/bin/megaphone" "$pkg/bin/megaphone"

# 6. Remove: DELETE and the copy is gone.
: > "$work/calls"
CSDK_PACKAGE_DIR="$pkg" CSDK_RUN="$work/run" CSDK_FAKE_ROOT="$work/root" bash "$pkg/hooks/remove.sh"
rc=$?; calls=$(cat "$work/calls")
check "remove: exit 0" [ "$rc" -eq 0 ]
check "remove: DELETE" has "API DELETE /overlays/megaphone"
check "remove: copy gone" [ ! -e "$work/run/megaphone" ]

if [ "$fails" -eq 0 ]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
