#!/bin/bash
# Checks the tile the apply hook hands to the car. The car API's PUT /v1/tiles only checks that
# def/ exists, so a typo in the window name, the webapp.json key, the icon name or the URL fence
# would still install and give a tile that never opens. This runs hooks/apply.sh with a fake
# curl in place of the car API and checks what it rendered:
#   - the PUT went to /v1/tiles/nova-play with the rendered dir;
#   - the window name passes the car sandbox's rule (sandbox.bash: ^WebApp\.[a-z\-]+\.[a-z\-]+$),
#     and INSTANCE_ID, the webapp.json key and the locale key are the tile ID;
#   - the icon webapp.json names is there;
#   - the URL fence lets the start page and the site's own pages stay in the tile and sends
#     look-alike hosts out. QtCar matches each allowedUrls entry as an unanchored QRegExp search
#     over the whole URL; Python's re.search does the same for these patterns.
# Bash 3.2 safe. Usage: nova-play/test/run.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
pkg="$here/../coilshift/io.github.ivan-prodanov.nova-play"
work=$(mktemp -d "${TMPDIR:-/tmp}/novaplay.XXXXXX")
trap 'rm -rf "$work"' EXIT
fails=0
check() { if "$@"; then echo "ok   $desc"; else echo "FAIL $desc"; fails=$((fails + 1)); fi; }

mkdir -p "$work/bin" "$work/run"
cat > "$work/bin/curl" <<'EOF'
#!/bin/bash
# fake car API: records the method, path and body of each call
m='' path='' body=''
while [ $# -gt 0 ]; do
    case "$1" in
        -X) m=$2; shift 2 ;;
        --data-binary) body=$2; shift 2 ;;
        http://csdk/*) path=${1#http://csdk}; shift ;;
        *) shift ;;
    esac
done
printf '%s %s %s\n' "$m" "$path" "$body" >> "$FAKE_LOG"
echo '{}'
EOF
chmod 755 "$work/bin/curl"

id=io-github-ivan-prodanov-nova-play.nova-play
for run in 1 2; do
    PATH="$work/bin:$PATH" FAKE_LOG="$work/calls" CSDK_PKG=io.github.ivan-prodanov.nova-play \
        CSDK_PACKAGE_DIR="$pkg" CSDK_RUN="$work/run" CSDK_API_SOCKET="$work/sock" CSDK_TOKEN=t \
        bash "$pkg/hooks/apply.sh"
    rc=$?
    desc="apply run $run exits 0"; check [ "$rc" = 0 ]
done
def="$work/run/tile/def"

desc="each apply PUTs the tile once with the rendered dir"
check [ "$(cat "$work/calls")" = "$(printf 'PUT /v1/tiles/nova-play {"dir":"%s"}\nPUT /v1/tiles/nova-play {"dir":"%s"}' "$work/run/tile" "$work/run/tile")" ]
desc="def holds exactly config, webapp.json, webappLocData_en.json and the icon"
check [ "$(cd "$def" && ls | tr '\n' ' ')" = "config icon_nova-play.png webapp.json webappLocData_en.json " ]
no_placeholder() { ! grep -q '@ID@' "$def/config" "$def/webapp.json" "$def/webappLocData_en.json"; }
desc="no @ID@ left"
check no_placeholder

eval "$(bash -c '. "$1"; printf "win=%q inst=%q start=%q profile=%q block=%q\n" "$CHROMIUM_CONFIG_X11_WINDOW_NAME" "$CHROMIUM_CONFIG_INSTANCE_ID" "$CHROMIUM_CONFIG_STARTING_URL" "$CHROMIUM_CONFIG_SANDBOX_PROFILE" "${CHROMIUM_CONFIG_FORCE_DISABLE_VIDEO_BLOCKING-unset}"' _ "$def/config")"
desc="window name WebApp.$id passes the sandbox rule"
check [ "$win" = "WebApp.$id" ]
desc="window name matches ^WebApp\\.[a-z-]+\\.[a-z-]+\$"
check python3 -I -c 'import re,sys; sys.exit(0 if re.fullmatch(r"WebApp\.[a-z\-]+\.[a-z\-]+", sys.argv[1]) else 1)' "$win"
desc="INSTANCE_ID is the tile ID"
check [ "$inst" = "$id" ]
desc="sandbox profile chromium-entertainment"
check [ "$profile" = chromium-entertainment ]
desc="video stays under Tesla's in-Drive block (no FORCE_DISABLE_VIDEO_BLOCKING)"
check [ "$block" = unset ]

desc="webapp.json and the URL fence"
check python3 -I - "$def" "$id" "$start" <<'PY'
import json, os, re, sys
d, tid, start = sys.argv[1:4]
app = json.load(open(os.path.join(d, "webapp.json")))
loc = json.load(open(os.path.join(d, "webappLocData_en.json")))
assert list(app) == [tid], list(app)
assert list(loc) == [tid] and loc[tid]["title"] == "Nova Play", loc
a = app[tid]
assert a["title"] == "Nova Play" and a["url"] == start == "https://play.nova.bg/"
assert "infoz" in a["platforms"]
for k in ("iconImage", "buttonImage"):
    assert a[k] == "./icon_nova-play.png" and os.path.isfile(os.path.join(d, a[k][2:])), k
for k in ("regions", "excludeRegions", "languages", "GDPR_compliant", "audioLatencyMs"):
    assert k not in a, k
assert a["allowInDrive"] is True and a["allowBackgroundAudioWhenDismissed"] is True
fence = [re.compile(p) for p in a["allowedUrls"]]
inside = lambda u: any(p.search(u) for p in fence)
for u in (start, "https://play.nova.bg/login", "https://play.nova.bg/video/vremeto/vreme-ob-2026-12-04/670162",
          "https://nova.bg/news", "https://nbg-api.fite.tv/api/v2/x", "http://play.nova.bg/"):
    assert inside(u), "should stay in the tile: " + u
for u in ("https://evilnova.bg/", "https://nova.bg.example.com/", "https://www.facebook.com/nova.play/",
          "https://example.com/?u=https://play.nova.bg/", "https://unitedmedia.net/", "https://www.epay.bg/"):
    assert not inside(u), "should leave the tile: " + u
PY

echo
[ "$fails" = 0 ] && echo "all checks passed" || { echo "$fails check(s) failed"; exit 1; }
