#!/bin/bash
# apply hook: installs the Nova Play launcher tile, a web app that opens https://play.nova.bg/
# in its own app window, built the way CoilShift's own Streaming apps package
# (dev.coilshift.theater-webapps) builds its YouTube tile.
#
# tile/ holds the definition files with @ID@ where the tile's ID goes. The car names the tile
# <package id with dashes>.<tile>, so here io-github-ivan-prodanov-nova-play.nova-play, and its
# window WebApp.<that>. The files are rendered into $CSDK_RUN/tile/def and handed to the car API
# (PUT /v1/tiles/nova-play), which stages them under /usr/tesla/UI/assets/web-apps and
# refreshes the launcher. A second apply with the same files is no change. Remove needs no
# hook: the daemon's ledger takes the tile out.
set -eu
: "${CSDK_PKG:?}" "${CSDK_PACKAGE_DIR:?}" "${CSDK_RUN:?}"
. "$CSDK_PACKAGE_DIR/lib/csdk.sh"
export LC_ALL=C

tile=nova-play
id=$(printf '%s.%s' "${CSDK_PKG//./-}" "$tile")
src=$CSDK_PACKAGE_DIR/tile
build=$CSDK_RUN/tile

rm -rf "$build"
mkdir -p "$build/def"
for name in config webapp.json webappLocData_en.json; do
    sed "s/@ID@/$id/g" "$src/$name" > "$build/def/$name"
done
cp "$src/icon_$tile.png" "$build/def/icon_$tile.png"
chmod 644 "$build/def"/*
chmod 755 "$build" "$build/def"

csdk_api PUT "/tiles/$tile" "{\"dir\":$(csdk_json_string "$build")}" >/dev/null
exit 0
