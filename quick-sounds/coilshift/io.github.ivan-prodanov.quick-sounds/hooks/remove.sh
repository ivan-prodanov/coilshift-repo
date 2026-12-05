#!/bin/bash
# remove hook: drop the megaphone overlay; Tesla's /usr/bin/megaphone is back for the next start.
# Then delete the executable copy the apply hook kept in $CSDK_RUN.
set -u
pkg=${CSDK_PACKAGE_DIR:-$(cd "$(dirname "$0")/.." && pwd)}
. "$pkg/lib/csdk.sh"
csdk_api DELETE /overlays/megaphone >/dev/null 2>&1 || true
if [ -n "${CSDK_RUN:-}" ]; then
    rm -f "$CSDK_RUN/megaphone"
fi
exit 0
