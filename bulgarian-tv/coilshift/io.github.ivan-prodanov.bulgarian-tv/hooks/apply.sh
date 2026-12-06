#!/bin/bash
# apply hook: installs the Bulgarian TV launcher tile. The tile opens the TV page that this
# package's own service (bin/tv) serves on its web port, http://127.0.0.1:<port>/ inside the
# chromium-entertainment network namespace, the way CoilShift's CarPlay tile opens its own.
#
# The manifest's `tile` field can't be used: the tile it builds has no way to set
# CHROMIUM_CONFIG_FORCE_DISABLE_VIDEO_BLOCKING, and the owner wants the picture to keep playing
# while driving, as CoilShift's YouTube tile does. So the definition in tile/ is rendered here
# (@ID@ = the tile's ID, @PORT@ = the web port) into $CSDK_RUN/tile/def and handed to the car
# API (PUT /v1/tiles/tv). A second apply with the same port is no change. Remove needs no hook:
# the daemon's ledger takes the tile, the port, the bind below and the service out.
#
# The namespace bind. The daemon starts the web service with `nsenter --net=/run/netns/<ns>`, but
# Tesla's `ip netns` keeps its namespaces under /var/run/netns, and on this firmware /var/run is
# a tmpfs of its own, not a link to /run. So that path doesn't exist and the service can't start
# at all (checked on the car, 2026.38.6: "nsenter: cannot open /run/netns/chromium-entertainment").
# So Tesla's namespace file is bound where the daemon looks, through the car API (PUT /v1/binds)
# so that the ledger undoes it, as CoilShift's own claude extension does. /run is memory, so this
# runs in the late phase and again every boot.
set -eu
: "${CSDK_PKG:?}" "${CSDK_PACKAGE_DIR:?}" "${CSDK_RUN:?}"
. "$CSDK_PACKAGE_DIR/lib/csdk.sh"
export LC_ALL=C
R=${CSDK_FAKE_ROOT:-}

tile=tv
id=$(printf '%s.%s' "${CSDK_PKG//./-}" "$tile")
src=$CSDK_PACKAGE_DIR/tile
build=$CSDK_RUN/tile

# The web entry "tv": its port and its namespace. The same name keeps the same port. The daemon
# also hands every hook the port; that one wins if the call fails.
web=$(csdk_api PUT /web/tv 2>/dev/null) || web=''
port=${CSDK_WEB_TV_PORT:-}
[ -n "$port" ] || port=$(printf '%s' "$web" | sed -n 's/.*"port"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p')
case $port in
    ''|*[!0-9]*) echo "no web port for tv (got '$port')" >&2; exit 1 ;;
esac
ns=$(printf '%s' "$web" | sed -n 's/.*"netns"[[:space:]]*:[[:space:]]*"\([a-z0-9][a-z0-9_-]*\)".*/\1/p')
ns=${ns:-chromium-entertainment}

# The bind (see the top). Tesla makes the namespace when its browser first starts, which on the car
# was within seconds of boot; wait for it up to 40 s of the hook's 60. If it still isn't there,
# the service can't start until the next apply, so say so.
tesla=/var/run/netns/$ns daemon=/run/netns/$ns
if [ ! "$R/run" -ef "$R/var/run" ]; then
    wait=${TV_NS_WAIT:-80}
    [ -z "$R" ] || wait=${TV_NS_WAIT:-0}
    n=0
    while [ ! -e "$R$tesla" ] && [ "$n" -lt "$wait" ]; do
        sleep 0.5 2>/dev/null || sleep 1
        n=$((n + 1))
    done
    if [ -e "$R$tesla" ]; then
        if ! out=$(csdk_api PUT "/binds/netns-$ns" "{\"source\":$(csdk_json_string "$tesla"),\"target\":$(csdk_json_string "$daemon")}" 2>&1); then
            out=$(printf '%s' "$out" | tr -d '\000-\037' | cut -c1-300)
            csdk_log error "bulgarian-tv: binding $tesla at $daemon failed, so the TV service can't start: $out" || true
        fi
    else
        csdk_log warn "bulgarian-tv: Tesla's $ns network namespace isn't there yet; the TV starts after the next apply or boot" || true
    fi
fi

rm -rf "$build"
mkdir -p "$build/def"
for name in config webapp.json webappLocData_en.json; do
    sed -e "s/@ID@/$id/g" -e "s/@PORT@/$port/g" "$src/$name" > "$build/def/$name"
done
cp "$src/icon_$tile.png" "$build/def/icon_$tile.png"
chmod 644 "$build/def"/*
chmod 755 "$build" "$build/def"

csdk_api PUT "/tiles/$tile" "{\"dir\":$(csdk_json_string "$build")}" >/dev/null
exit 0
