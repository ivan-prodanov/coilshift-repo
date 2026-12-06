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
# the daemon's ledger takes the tile, the port and the service out.
set -eu
: "${CSDK_PKG:?}" "${CSDK_PACKAGE_DIR:?}" "${CSDK_RUN:?}"
. "$CSDK_PACKAGE_DIR/lib/csdk.sh"
export LC_ALL=C

tile=tv
id=$(printf '%s.%s' "${CSDK_PKG//./-}" "$tile")
src=$CSDK_PACKAGE_DIR/tile
build=$CSDK_RUN/tile

# The daemon hands every hook the port of the manifest's web entry "tv". If it ever doesn't,
# ask for it: the same name keeps the same port.
port=${CSDK_WEB_TV_PORT:-}
if [ -z "$port" ]; then
    port=$(csdk_api PUT /web/tv | sed -n 's/.*"port"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p')
fi
case $port in
    ''|*[!0-9]*) echo "no web port for tv (got '$port')" >&2; exit 1 ;;
esac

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
