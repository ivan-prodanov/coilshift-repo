#!/bin/bash
# remove hook: drop the megaphone overlay; Tesla's /usr/bin/megaphone is back for the next start.
# Then delete the executable copy the apply hook kept in $CSDK_RUN, and turn off the Music outside
# (beta) marker (audiod stream games) if it is ours: an Arcade game may own games.
set -u
pkg=${CSDK_PACKAGE_DIR:-$(cd "$(dirname "$0")/.." && pwd)}
. "$pkg/lib/csdk.sh"
csdk_api DELETE /overlays/megaphone >/dev/null 2>&1 || true
if [ -n "${CSDK_RUN:-}" ]; then
    rm -f "$CSDK_RUN/megaphone"
fi
AUDIOCTL=${QS_AUDIOCTL:-/usr/bin/audioctl}
if "$AUDIOCTL" stream-dump 2>/dev/null | awk '/^stream:/ { n = $2 } n == "games" && $1 == "owner:" { o = $2 }
        n == "games" && $1 == "enabled:" { e = $2 } END { exit !(o == "qs-music-beta" && e == 1) }'; then
    "$AUDIOCTL" stream qs-music-beta disable games >/dev/null 2>&1 || true
fi
exit 0
