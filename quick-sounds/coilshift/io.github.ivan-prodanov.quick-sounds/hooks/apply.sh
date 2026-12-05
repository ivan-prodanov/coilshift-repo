#!/bin/bash
# apply hook: overlay Tesla's /usr/bin/megaphone (a gst-launch pipeline from the cabin mic to the
# megaphone node) with our copy, which adds the Quick Sounds loudness chain before its final sink.
# The daemon keeps a pristine copy and reverts the bind on remove. Escalator's restart-megaphone
# execs the script afresh each time the megaphone starts, so no restart is needed.
#
# The overlay source is a copy in $CSDK_RUN, not the file in the package tree. The tree is on /var,
# which the car mounts noexec,nosymfollow, and a bind keeps its source's mount flags: 1.0.4-1.0.6
# bound $CSDK_PACKAGE_DIR/bin/megaphone, so /usr/bin/megaphone was noexec and runit could not start
# the megaphone at all (car-checked 2026-12-05 in /proc/self/mountinfo). $CSDK_RUN is on /run
# (tmpfs, exec), like the overlay sources of CoilShift's own packages. It is wiped at boot, and
# CoilShift runs this hook again at every boot (the overlay is boot-scoped too), so the copy and the
# overlay come back together. Safe to run twice.
set -u
: "${CSDK_PACKAGE_DIR:?}" "${CSDK_RUN:?}"
. "$CSDK_PACKAGE_DIR/lib/csdk.sh"
R=${CSDK_FAKE_ROOT:-}

src=$CSDK_PACKAGE_DIR/bin/megaphone
copy=$CSDK_RUN/megaphone

# stock MESSAGE: drop our overlay so Tesla's own megaphone runs, and say why. The menu is byte
# rules, so a megaphone problem must never fail the package.
stock() {
    csdk_api DELETE /overlays/megaphone >/dev/null 2>&1 || true
    csdk_log warn "$1; the megaphone stays stock" || true
    exit 0
}

# noexec_top: whether the top mount at /usr/bin/megaphone is noexec, in init's mount namespace,
# where runit starts the megaphone. No such line (no overlay, or the SDK harness, which has no
# real mounts) is not noexec.
noexec_top() {
    opts=$(awk '$5 == "/usr/bin/megaphone" { o = $6 } END { print o }' "$R/proc/1/mountinfo" 2>/dev/null)
    case ",$opts," in *,noexec,*) return 0 ;; esac
    return 1
}

mkdir -p "$CSDK_RUN" || stock "can't create $CSDK_RUN"
# Write in place (same inode), so an overlay already bound to the copy shows the new bytes.
if ! cmp -s "$src" "$copy" 2>/dev/null; then
    cat "$src" > "$copy" || stock "can't copy the megaphone script to $copy"
fi
chmod 0755 "$copy" || stock "can't make $copy executable"

# An update from 1.0.4-1.0.6 finds their noexec overlay still bound: take it down first, so the
# PUT below binds the new source whether or not the daemon rebinds on a changed source.
if noexec_top; then
    csdk_api DELETE /overlays/megaphone >/dev/null 2>&1 || true
fi

if ! csdk_api PUT /overlays/megaphone "{\"target\":\"/usr/bin/megaphone\",\"source\":$(csdk_json_string "$copy")}" >/dev/null; then
    stock "megaphone overlay failed"
fi

# Never leave the megaphone dead: if the result is still noexec, Tesla's own megaphone it is.
if noexec_top; then
    stock "the megaphone overlay is mounted noexec ($opts)"
fi
exit 0
