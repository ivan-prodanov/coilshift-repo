#!/bin/bash
# apply hook: overlay Tesla's /usr/bin/megaphone (a gst-launch pipeline from the cabin mic to the
# megaphone node) with our copy, which adds the Quick Sounds loudness chain before its final sink.
# The daemon keeps a pristine copy and reverts the bind on remove. Escalator's restart-megaphone
# execs the script afresh each time the megaphone starts, so no restart is needed.
set -u
: "${CSDK_PACKAGE_DIR:?}"
. "$CSDK_PACKAGE_DIR/lib/csdk.sh"
# A failed overlay only leaves the megaphone stock; it must not fail the package (the menu is byte rules).
if ! csdk_api PUT /overlays/megaphone "{\"target\":\"/usr/bin/megaphone\",\"source\":$(csdk_json_string "$CSDK_PACKAGE_DIR/bin/megaphone")}" >/dev/null; then
    csdk_log warn "megaphone overlay failed; the megaphone stays stock" || true
fi
exit 0
