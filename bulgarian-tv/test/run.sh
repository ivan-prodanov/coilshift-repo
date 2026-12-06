#!/bin/bash
# Offline checks for bulgarian-tv. No network: a fake curl answers both the car API and the
# broadcasters with canned pages, keyed by URL (and by Referer where the real sites check it).
#
#   apply    renders the tile with the web port (from CSDK_WEB_TV_PORT, or asked from the car
#            API when missing), PUTs it once per run, and the definition is what the car needs:
#            window name passes the sandbox rule, the start URL and the URL fence are the port's
#            origin only, video keeps playing in Drive, sound stops when the window closes. It
#            binds Tesla's namespace file where the daemon's nsenter looks, only when /var/run
#            isn't /run, and logs instead when the namespace never shows up.
#   tv       the back socat starts in PID 1's network namespace and the front in the tile's.
#   handler  Host check, GET only, static files without path tricks, the channel list, each
#            channel's way to its link (BNT through the relay with BNT's Referer, Euronews and
#            ON AIR straight, NOVA from Nova Play's page data with nova.bg as fallback, bTV's
#            chain), the geo answer, the time budget the chain shares, the relay (Referer,
#            playlist rewrite, segments passed through byte for byte with the upstream
#            Content-Length, 502 on errors, on a cut-off playlist and on the CDN's stand-in
#            slate, cdn.bg edges only) and "what's on".
# Bash 3.2 safe. Usage: bulgarian-tv/test/run.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
pkg="$here/../coilshift/io.github.ivan-prodanov.bulgarian-tv"
work=$(mktemp -d "${TMPDIR:-/tmp}/bgtv.XXXXXX")
trap 'rm -rf "$work"' EXIT
fails=0
check() { if "$@"; then echo "ok   $desc"; else echo "FAIL $desc"; fails=$((fails + 1)); fi; }
has() { case $1 in *"$2"*) return 0 ;; esac; return 1; }
hasnt() { ! has "$1" "$2"; }

mkdir -p "$work/bin" "$work/run" "$work/pkg/web"
cat > "$work/bin/curl" <<'EOF'
#!/bin/bash
# fake curl: the car API (unix socket) and canned broadcaster answers
out='' fmt='' ref='' url='' method=GET data='' auth='' incl=0 maxt=''
while [ $# -gt 0 ]; do
    case $1 in
        -o) out=$2; shift 2 ;;
        -w) fmt=$2; shift 2 ;;
        -e) ref=$2; shift 2 ;;
        -X) method=$2; shift 2 ;;
        --data-binary|-d) data=$2; shift 2 ;;
        -H) case $2 in Authorization:*) auth=$2 ;; esac; shift 2 ;;
        -i) incl=1; shift ;;
        -m) maxt=$2; shift 2 ;;
        -A|--unix-socket|--connect-timeout|-y|-Y) shift 2 ;;
        http://*|https://*) url=$1; shift ;;
        *) shift ;;
    esac
done
printf '%s %s ref=%s auth=%s data=%s m=%s\n' "$method" "$url" "$ref" "${auth:+yes}" "$data" "$maxt" >> "$FAKE_LOG"
[ -n "${FAKE_SLEEP:-}" ] && sleep "$FAKE_SLEEP"
code=200 body='' redirect='' effective=$url rc=0 length=''
case $url in
    http://csdk/v1/web/tv) body='{"port":29811,"netns":"chromium-entertainment","origin":"http://127.0.0.1:29811"}' ;;
    http://csdk/v1/*) body='{}' ;;
    https://tv.bnt.bg/) body='<p>x</p><iframe title="BNT1 ONLINE" src="//i.cdn.bg/live/BntOne1234"></iframe>' ;;
    https://tv.bnt.bg/bnt2) body='<iframe src="//i.cdn.bg/live/BntTwo5678"></iframe>' ;;
    https://i.cdn.bg/live/BntOne1234|https://i.cdn.bg/live/BntTwo5678)
        if [ "$FAKE_MODE" = geo ]; then body='<title>This broadcast is geo-restricted</title>'
        elif [ "$ref" = https://tv.bnt.bg/ ]; then body='<video><source src="//lb-ts.cdn.bg/bnt1/fls/bnt1HD_abr.stream/at=O0M9MS4yLjMuNA==/playlist.m3u8" type="application/x-mpegurl"></video>'
        else code=403; fi ;;
    https://lb-ts.cdn.bg/bnt1/*)
        code=302
        if [ "$ref" = https://tv.bnt.bg/ ]; then redirect=https://e170-ts.cdn.bg/bnt1/fls/bnt1HD_abr.stream/at=O0M9MS4yLjMuNA==/playlist.m3u8
        else redirect=https://e105-ts.cdn.bg/nbg/ad/playlist.m3u8; fi ;;
    https://e170-ts.cdn.bg/bnt1/fls/bnt1HD_abr.stream/*/playlist.m3u8)
        if [ "$ref" = https://tv.bnt.bg/ ]; then body=$(printf '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000000\nchunklist_b1.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=2000000\nhttps://e171-ts.cdn.bg/bnt1/fls/bnt1HD_abr.stream/at=X/chunklist_b2.m3u8')
        else effective=https://e105-ts.cdn.bg/nbg/ad/playlist.m3u8; body=$(printf '#EXTM3U\nslate.m3u8'); fi ;;
    https://e170-ts.cdn.bg/bnt1/fls/bnt1HD_abr.stream/*/media_1.ts)
        if [ "$ref" = https://tv.bnt.bg/ ] && [ "$FAKE_MODE" != slate ]; then body=$(printf 'TS\r\n\r\nDATA\001'); else code=302; redirect=https://e105-ts.cdn.bg/nbg/ad/playlist.m3u8; fi ;;
    https://e170-ts.cdn.bg/bnt1/fls/bnt1HD_abr.stream/*/cut.ts) body='TSDA'; length=100; rc=18 ;;
    https://e170-ts.cdn.bg/bnt1/fls/bnt1HD_abr.stream/*/cut.m3u8) body='#EXTM3U'; rc=28 ;;
    https://e170-ts.cdn.bg/bnt1/fls/bnt1HD_abr.stream/*/gone.ts) code=403; body='client network mismatch' ;;
    https://lb-ts.cdn.bg/nbg/bnt3/*) code=404 ;;
    https://tv.bnt.bg/bnt3) body='<iframe src="//i.cdn.bg/live/BntThree90">' ;;
    https://i.cdn.bg/live/BntThree90) body='src="//lb-ts.cdn.bg/nbg/bnt3/at=T5/playlist.m3u8"' ;;
    https://www.bgonair.bg/tvonline) body='<iframe src="https://i.cdn.bg/live/OnAir00001">' ;;
    https://i.cdn.bg/live/OnAir00001) body='src="//e112-ts.cdn.bg/mnet/fls/bonair.stream/at=T1/playlist.m3u8"' ;;
    https://euronews.bg/euronews-na-zhivo/) body='<iframe src="//i.cdn.bg/live/EuroNews01">' ;;
    https://i.cdn.bg/live/EuroNews01) body='window.APP_CONFIG={stream:"//lb-ts.cdn.bg/euronews/fls/euronews.stream/at=T2/playlist.m3u8"}' ;;
    https://play.nova.bg/live/nova-play)
        if [ "$FAKE_MODE" = nonovaplay ]; then body='<html>maintenance</html>'
        else body='<html><script id="__NEXT_DATA__" type="application/json">{"props":{"pageProps":{"screen":{"layouts":[{"topic":{"streams":[{"has_drm":false,"links":{"play":{"href":"https://lb-ts.cdn.bg/nbg/nova/live/at=T3/playlist.m3u8"}}}]}}]}}}}</script><script>x</script></html>'; fi ;;
    https://nova.bg/live) body='<iframe src="//i.cdn.bg/live/NovaTv0001">' ;;
    https://i.cdn.bg/live/NovaTv0001)
        if [ "$ref" = https://nova.bg/ ]; then body='stream: "//lb-ts.cdn.bg/ntv/fls/ntv_2.stream/at=T4/playlist.m3u8"'; else code=403; fi ;;
    https://dai-api.bweb.bg:3000/get-token) [ "$FAKE_MODE" = nobtv ] && code=500 || body='{"access_token":"ya29.fake"}' ;;
    https://dai.google.com/ssai/*) body='{"stream_id":"sid-1:BRU"}' ;;
    https://videostitcher.googleapis.com/*/liveSessions) body='{"playUri":"https://videostitcher.googleapis.com/v1/x/daiLiveSessions/s-gam/manifest.m3u8?vsauth=V"}' ;;
    https://btvplus.bg/lbin/global/geoip_check.php) body='{"restricted":true}' ;;
    https://bnt.bg/tv/schedule_name_iframe/1) body=$(printf '<style>.title{}</style>\n<div class="title"><span class="up">СЕГА:</span>\n<span class="bold"> По света и у нас &amp; спорт </span></div>') ;;
    *) code=404 ;;
esac
if [ "$incl" = 1 ]; then
    printf 'HTTP/1.1 %s X\r\nServer: fake\r\ncontent-length: %s\r\n' "$code" "${length:-${#body}}"
    [ -n "$redirect" ] && printf 'Location: %s\r\n' "$redirect"
    printf '\r\n'
fi
if [ -n "$out" ]; then printf '%s' "$body" > "$out"; else printf '%s' "$body"; fi
if [ -n "$fmt" ]; then
    fmt=${fmt//\%\{http_code\}/$code}
    fmt=${fmt//\%\{redirect_url\}/$redirect}
    fmt=${fmt//\%\{url_effective\}/$effective}
    printf '%s' "$fmt"
fi
exit "$rc"
EOF
chmod 755 "$work/bin/curl"
export FAKE_LOG="$work/calls" FAKE_MODE=''
: > "$FAKE_LOG"

# ---------------- apply ----------------
id=io-github-ivan-prodanov-bulgarian-tv.tv
# A car root as on 2026.38.6: /run and /var/run apart, Tesla's namespace under /var/run/netns.
root="$work/root"
mkdir -p "$root/run" "$root/var/run/netns"
: > "$root/var/run/netns/chromium-entertainment"
for run in 1 2; do
    PATH="$work/bin:$PATH" CSDK_PKG=io.github.ivan-prodanov.bulgarian-tv CSDK_PACKAGE_DIR="$pkg" \
        CSDK_RUN="$work/run" CSDK_API_SOCKET="$work/sock" CSDK_TOKEN=t CSDK_WEB_TV_PORT=29777 \
        CSDK_FAKE_ROOT="$root" bash "$pkg/hooks/apply.sh"
    rc=$?
    desc="apply run $run exits 0"; check [ "$rc" = 0 ]
done
def="$work/run/tile/def"
desc="each apply PUTs the tile once with the rendered dir"
check [ "$(grep -c "PUT http://csdk/v1/tiles/tv " "$FAKE_LOG")" = 2 ]
desc="each apply binds Tesla's namespace file where the daemon's nsenter looks"
check [ "$(grep -c '^PUT http://csdk/v1/binds/netns-chromium-entertainment ref= auth=yes data={"source":"/var/run/netns/chromium-entertainment","target":"/run/netns/chromium-entertainment"} ' "$FAKE_LOG")" = 2 ]
desc="the given port wins over the one the web call returns"
check grep -q 'STARTING_URL="http://127.0.0.1:29777/"' "$def/config"
desc="def holds exactly config, the icon, webapp.json and the locale file"
check [ "$(cd "$def" && ls | tr '\n' ' ')" = "config icon_tv.png webapp.json webappLocData_en.json " ]
no_placeholder() { ! grep -q -E '@ID@|@PORT@' "$def/config" "$def/webapp.json" "$def/webappLocData_en.json"; }
desc="no @ID@ or @PORT@ left"; check no_placeholder

eval "$(bash -c '. "$1"; printf "win=%q inst=%q start=%q profile=%q block=%q\n" "$CHROMIUM_CONFIG_X11_WINDOW_NAME" "$CHROMIUM_CONFIG_INSTANCE_ID" "$CHROMIUM_CONFIG_STARTING_URL" "$CHROMIUM_CONFIG_SANDBOX_PROFILE" "${CHROMIUM_CONFIG_FORCE_DISABLE_VIDEO_BLOCKING-unset}"' _ "$def/config")"
desc="window name WebApp.$id"; check [ "$win" = "WebApp.$id" ]
desc="window name passes the sandbox rule ^WebApp\\.[a-z-]+\\.[a-z-]+\$"
check python3 -I -c 'import re,sys; sys.exit(0 if re.fullmatch(r"WebApp\.[a-z\-]+\.[a-z\-]+", sys.argv[1]) else 1)' "$win"
desc="INSTANCE_ID is the tile ID"; check [ "$inst" = "$id" ]
desc="starts at the web port's origin"; check [ "$start" = "http://127.0.0.1:29777/" ]
desc="sandbox profile chromium-entertainment"; check [ "$profile" = chromium-entertainment ]
desc="picture keeps playing in Drive (FORCE_DISABLE_VIDEO_BLOCKING=true)"; check [ "$block" = true ]

desc="webapp.json: key, title, icon, Drive, no background sound, URL fence = the port only"
check python3 -I - "$def" "$id" "$start" <<'PY'
import json, os, re, sys
d, tid, start = sys.argv[1:4]
app = json.load(open(os.path.join(d, "webapp.json")))
loc = json.load(open(os.path.join(d, "webappLocData_en.json")))
assert list(app) == [tid], list(app)
assert list(loc) == [tid] and loc[tid]["title"] == "Bulgarian TV"
a = app[tid]
assert a["title"] == "Bulgarian TV" and a["url"] == start
assert "infoz" in a["platforms"]
for k in ("iconImage", "buttonImage"):
    assert a[k] == "./icon_tv.png" and os.path.isfile(os.path.join(d, a[k][2:])), k
assert a["allowInDrive"] is True and a["allowBackgroundAudioWhenDismissed"] is False
fence = [re.compile(p) for p in a["allowedUrls"]]
inside = lambda u: any(p.search(u) for p in fence)
for u in ("http://127.0.0.1:29777/", "http://localhost:29777/index.html"):
    assert inside(u), u
for u in ("http://127.0.0.1:29778/", "http://127.0.0.1:2977/", "https://tv.bnt.bg/", "http://evil.example/?http://127.0.0.1:29777/"):
    assert not inside(u), u
PY

: > "$FAKE_LOG"
rm -rf "$work/run2"
PATH="$work/bin:$PATH" CSDK_PKG=io.github.ivan-prodanov.bulgarian-tv CSDK_PACKAGE_DIR="$pkg" \
    CSDK_RUN="$work/run2" CSDK_API_SOCKET="$work/sock" CSDK_TOKEN=t CSDK_WEB_TV_PORT= \
    bash "$pkg/hooks/apply.sh"
rc=$?
desc="without CSDK_WEB_TV_PORT, apply asks the car API (PUT /web/tv) and uses its port"
check [ "$rc" = 0 ] && grep -q 'STARTING_URL="http://127.0.0.1:29811/"' "$work/run2/tile/def/config" \
    && grep -q '^PUT http://csdk/v1/web/tv ' "$FAKE_LOG"

apply_in() {  # apply_in ROOT: one apply against that car root, waiting at most a moment
    : > "$FAKE_LOG"; rm -rf "$work/run3"
    PATH="$work/bin:$PATH" CSDK_PKG=io.github.ivan-prodanov.bulgarian-tv CSDK_PACKAGE_DIR="$pkg" \
        CSDK_RUN="$work/run3" CSDK_API_SOCKET="$work/sock" CSDK_TOKEN=t CSDK_WEB_TV_PORT=29777 \
        CSDK_FAKE_ROOT="$1" TV_NS_WAIT=1 bash "$pkg/hooks/apply.sh"
}
mkdir -p "$work/nons/run" "$work/nons/var/run"
apply_in "$work/nons"; rc=$?
desc="no namespace yet: the tile is still put, no bind, a warning in the log"
check [ "$rc" = 0 ] && grep -q '^PUT http://csdk/v1/tiles/tv ' "$FAKE_LOG" && ! grep -q 'v1/binds/' "$FAKE_LOG" \
    && grep -q '^POST http://csdk/v1/log .*"level":"warn".*namespace isn' "$FAKE_LOG"
mkdir -p "$work/linked/run/netns" "$work/linked/var"
: > "$work/linked/run/netns/chromium-entertainment"
ln -s ../run "$work/linked/var/run"
apply_in "$work/linked"; rc=$?
desc="where /var/run is /run, nothing to bind"
check [ "$rc" = 0 ] && grep -q '^PUT http://csdk/v1/tiles/tv ' "$FAKE_LOG" && ! grep -q 'v1/binds/' "$FAKE_LOG"

# ---------------- tv ----------------
# Fake nsenter/socat/ip: nsenter logs the namespace it was asked for and runs the rest, socat
# just stays up, ip shows a loopback. No /proc here, so the front is restarted every second;
# two seconds are enough to see both starts.
mkdir -p "$work/tvbin" "$work/tvrun"
cat > "$work/tvbin/nsenter" <<'EOF'
#!/bin/bash
echo "nsenter $1 $3 $4" >> "$TV_LOG"
shift 2; exec "$@"
EOF
printf '#!/bin/bash
exec sleep 30
' > "$work/tvbin/socat"
printf '#!/bin/bash
echo "    inet 127.0.0.1/8 scope host lo"
' > "$work/tvbin/ip"
chmod 755 "$work/tvbin"/*
: > "$work/nsfile"
export TV_LOG="$work/tv.log"; : > "$TV_LOG"
PATH="$work/tvbin:$PATH" CSDK_PACKAGE_DIR="$pkg" CSDK_RUN="$work/tvrun" CSDK_WEB_TV_PORT=29777 \
    TV_NSFILE="$work/nsfile" TV_MAINNS=/main/ns bash "$pkg/bin/tv" 2>/dev/null &
tvpid=$!
sleep 2; kill "$tvpid" 2>/dev/null; wait "$tvpid" 2>/dev/null
pkill -f 'sleep 30' 2>/dev/null
desc="tv: the handler's socat starts in PID 1's namespace"
check grep -q "^nsenter --net=/main/ns $work/tvbin/socat UNIX-LISTEN:$work/tvrun/tv.sock," "$TV_LOG"
desc="tv: the listener starts in the tile's namespace, on 127.0.0.1:<port>"
check grep -q "^nsenter --net=$work/nsfile $work/tvbin/socat TCP-LISTEN:29777,bind=127.0.0.1," "$TV_LOG"

# ---------------- handler ----------------
# A package dir with the real handler and a stand-in web/.
mkdir -p "$work/pkg/bin"
cp "$pkg/bin/handler" "$work/pkg/bin/handler"
printf '<!doctype html><title>tv</title>\n' > "$work/pkg/web/index.html"
printf 'console.log(1)\n' > "$work/pkg/web/app.js"
printf 'secret\n' > "$work/pkg/secret.txt"
printf 'x\n' > "$work/pkg/web/notes.md"
req() { # req METHOD TARGET [HOST]: the full response
    printf '%s %s HTTP/1.1\r\nHost: %s\r\nUser-Agent: t\r\n\r\n' "$1" "$2" "${3:-127.0.0.1:29777}" \
        | CSDK_PACKAGE_DIR="$work/pkg" CSDK_RUN="$work/hrun" CSDK_WEB_TV_PORT=29777 \
          TV_CURL="$work/bin/curl" bash "$work/pkg/bin/handler" 2>>"$work/handler.err"
}
body() { req GET "$1" | python3 -I -c 'import sys; d=sys.stdin.buffer.read(); i=d.find(b"\r\n\r\n"); sys.stdout.buffer.write(d[i+4:] if i >= 0 else b"")'; }
status() { req "${2:-GET}" "$1" "${3:-}" | head -1 | tr -d '\r'; }

desc="a foreign Host is refused (DNS rebinding)"; check [ "$(status / GET evil.example:29777)" = "HTTP/1.1 403 Forbidden" ]
desc="localhost:<port> is accepted"; check [ "$(status / GET localhost:29777)" = "HTTP/1.1 200 OK" ]
desc="POST is refused"; check [ "$(status / POST)" = "HTTP/1.1 405 Method Not Allowed" ]
desc="/ is the page"; check has "$(body /)" '<title>tv</title>'
desc="a web/ file is served with its type"; check has "$(req GET /app.js)" 'Content-Type: text/javascript'
desc="Content-Length is the byte count"; check has "$(req GET /app.js)" 'Content-Length: 15'
desc="no path tricks: /../secret.txt"; check [ "$(status /../secret.txt)" = "HTTP/1.1 404 Not Found" ]
desc="no path tricks: /%2e%2e/secret.txt"; check [ "$(status /%2e%2e/secret.txt)" = "HTTP/1.1 404 Not Found" ]
desc="no dotfiles or unknown types"; check [ "$(status /.hidden)" = "HTTP/1.1 404 Not Found" ] && [ "$(status /notes.md)" = "HTTP/1.1 404 Not Found" ]

ch=$(body /api/channels)
desc="/api/channels: 9 channels in remote order, BNT 1 first"
check python3 -I -c 'import json,sys; c=json.loads(sys.argv[1])["channels"]; assert [x["id"] for x in c]==["bnt1","btv","nova","bnt2","bnt3","onair","novanews","euronews","bnt4"]; assert [x["num"] for x in c]==list(range(1,10)); assert c[0]["name"]=="БНТ 1"' "$ch"

: > "$FAKE_LOG"
r=$(body '/api/stream?ch=bnt1')
desc="BNT 1: a same-origin relay link on the edge, through /hls/bnt/"
check [ "$r" = '{"url":"/hls/bnt/e170-ts.cdn.bg/bnt1/fls/bnt1HD_abr.stream/at=O0M9MS4yLjMuNA==/playlist.m3u8"}' ]
desc="BNT 1: the player and the edge redirect were asked with BNT's Referer"
check grep -q 'GET https://i.cdn.bg/live/BntOne1234 ref=https://tv.bnt.bg/' "$FAKE_LOG"
desc="BNT 1: the player id is remembered"; check [ "$(cat "$work/hrun/ids/bnt1" 2>/dev/null)" = BntOne1234 ]
: > "$FAKE_LOG"
body '/api/stream?ch=bnt1' >/dev/null
page_not_fetched() { ! grep -q 'GET https://tv.bnt.bg/ ref' "$FAKE_LOG"; }
desc="BNT 1 again: the page isn't fetched again"; check page_not_fetched
printf 'Stale99999\n' > "$work/hrun/ids/bnt2"
r=$(body '/api/stream?ch=bnt2')
desc="a stale player id is looked up again"; check has "$r" '/hls/bnt/e170-ts.cdn.bg/' && [ "$(cat "$work/hrun/ids/bnt2")" = BntTwo5678 ]

FAKE_MODE=geo
desc="BNT outside Bulgaria: {\"error\":\"geo\"}"; check [ "$(body '/api/stream?ch=bnt1')" = '{"error":"geo"}' ]
FAKE_MODE=''
desc="Bulgaria ON AIR: the player's link, straight"
check [ "$(body '/api/stream?ch=onair')" = '{"url":"https://e112-ts.cdn.bg/mnet/fls/bonair.stream/at=T1/playlist.m3u8"}' ]
desc="Euronews: the player's link, straight"
check [ "$(body '/api/stream?ch=euronews')" = '{"url":"https://lb-ts.cdn.bg/euronews/fls/euronews.stream/at=T2/playlist.m3u8"}' ]
desc="NOVA: Nova Play's page data"
check [ "$(body '/api/stream?ch=nova')" = '{"url":"https://lb-ts.cdn.bg/nbg/nova/live/at=T3/playlist.m3u8"}' ]
FAKE_MODE=nonovaplay
desc="NOVA: nova.bg's player (with nova.bg's Referer) when Nova Play has no link"
check [ "$(body '/api/stream?ch=nova')" = '{"url":"https://lb-ts.cdn.bg/ntv/fls/ntv_2.stream/at=T4/playlist.m3u8"}' ]
FAKE_MODE=''
: > "$FAKE_LOG"
desc="bTV: the stitcher's playUri"
check [ "$(body '/api/stream?ch=btv')" = '{"url":"https://videostitcher.googleapis.com/v1/x/daiLiveSessions/s-gam/manifest.m3u8?vsauth=V"}' ]
desc="bTV: the session is asked with the token and the DAI stream id"
check grep -q 'POST https://videostitcher.googleapis.com/.*/liveSessions ref= auth=yes data={"live_config":"projects/239117298520/locations/europe-west1/liveConfigs/btv-vbr","gam_settings":{"stream_id":"sid-1:BRU"}}' "$FAKE_LOG"
FAKE_MODE=nobtv
desc="bTV: a failed chain plus bTV's own country check saying abroad is geo"; check [ "$(body '/api/stream?ch=btv')" = '{"error":"geo"}' ]
FAKE_MODE=''
desc="an unknown channel is a 404"; check [ "$(status '/api/stream?ch=nope')" = "HTTP/1.1 404 Not Found" ]
desc="a channel id with odd characters is no channel"; check [ "$(status '/api/stream?ch=bnt1;id')" = "HTTP/1.1 404 Not Found" ]

pl=$(body '/hls/bnt/e170-ts.cdn.bg/bnt1/fls/bnt1HD_abr.stream/at=O0M9MS4yLjMuNA==/playlist.m3u8')
desc="relay: the playlist, with relative entries kept"; check has "$pl" $'\nchunklist_b1.m3u8'
desc="relay: absolute cdn.bg links pointed back through /hls/bnt/"; check has "$pl" '/hls/bnt/e171-ts.cdn.bg/bnt1/fls/bnt1HD_abr.stream/at=X/chunklist_b2.m3u8'
desc="relay: playlist type"; check has "$(req GET '/hls/bnt/e170-ts.cdn.bg/bnt1/fls/bnt1HD_abr.stream/at=O0M9MS4yLjMuNA==/playlist.m3u8')" 'Content-Type: application/vnd.apple.mpegurl'
seg=/hls/bnt/e170-ts.cdn.bg/bnt1/fls/bnt1HD_abr.stream/at=O0M9MS4yLjMuNA==
desc="relay: a segment, as video/mp2t with the upstream Content-Length"
check has "$(req GET "$seg/media_1.ts")" 'Content-Type: video/mp2t' && has "$(req GET "$seg/media_1.ts")" $'Content-Length: 9\r\n'
segment_intact() { [ "$(body "$seg/media_1.ts" | od -An -c | tr -s ' \n' ' ')" = ' T S \r \n \r \n D A T A 001 ' ]; }
desc="relay: the segment's bytes pass through intact (a blank line inside the body too)"; check segment_intact
desc="relay: the segment was asked with BNT's Referer"; check grep -q "GET https://e170-ts.cdn.bg/.*/media_1.ts ref=https://tv.bnt.bg/" "$FAKE_LOG"
desc="relay: a segment cut off upstream keeps the upstream Content-Length, so the browser sees it short"
check has "$(req GET "$seg/cut.ts")" $'Content-Length: 100\r\n'
desc="relay: a playlist cut off upstream (curl failed) is a 502"; check [ "$(status "$seg/cut.m3u8")" = "HTTP/1.1 502 Bad Gateway" ]
desc="relay: an upstream 403 is a 502"; check [ "$(status "$seg/gone.ts")" = "HTTP/1.1 502 Bad Gateway" ]
FAKE_MODE=slate
desc="relay: the CDN's slate (a redirect to /nbg/ad/) for a segment is a 502"
check [ "$(status "$seg/media_1.ts")" = "HTTP/1.1 502 Bad Gateway" ]
FAKE_MODE=''
desc="relay: only *-ts.cdn.bg"; check [ "$(status '/hls/bnt/example.com/x.m3u8')" = "HTTP/1.1 404 Not Found" ] && [ "$(status '/hls/bnt/127.0.0.1/x.ts')" = "HTTP/1.1 404 Not Found" ]
desc="relay: no path tricks"; check [ "$(status '/hls/bnt/e170-ts.cdn.bg/a/../b.ts')" = "HTTP/1.1 404 Not Found" ]
desc="relay: unknown key"; check [ "$(status '/hls/zzz/e170-ts.cdn.bg/a.ts')" = "HTTP/1.1 404 Not Found" ]
desc="relay: no temp files left"; check [ -z "$(ls "$work/hrun/tmp" 2>/dev/null)" ]

desc="BNT 3: a link that neither plays nor names an edge is unavailable (the relay follows no redirects)"
check [ "$(body '/api/stream?ch=bnt3')" = '{"error":"unavailable"}' ]

# The /api/stream chain shares one budget. With 4 s and every upstream call taking 2 s, NOVA's
# chain (Nova Play, then nova.bg's page and player) runs out after two calls and answers.
: > "$FAKE_LOG"
rm -f "$work/hrun/ids/nova"
FAKE_MODE=nonovaplay
t0=$SECONDS
r=$(FAKE_SLEEP=2 TV_BUDGET=4 body '/api/stream?ch=nova')
took=$((SECONDS - t0))
FAKE_MODE=''
desc="budget: the chain stops when its time is spent (took ${took} s, $(grep -c . "$FAKE_LOG") calls, $r)"
check [ "$took" -le 5 ] && [ "$(grep -c . "$FAKE_LOG")" -le 2 ] && [ "$r" = '{"error":"unavailable"}' ]
max_m_within() { ! grep -o ' m=[0-9]*' "$FAKE_LOG" | grep -v -q -E ' m=[234]$'; }
desc="budget: each call's -m is what's left (2-4 s here), never the full 8"; check max_m_within

desc="now: BNT's current programme, unescaped and trimmed"; check [ "$(body '/api/now?ch=bnt1')" = '{"title":"По света и у нас & спорт"}' ]
desc="now: empty where nothing is published"; check [ "$(body '/api/now?ch=btv')" = '{"title":""}' ]

echo
[ "$fails" = 0 ] && echo "all checks passed" || { echo "$fails check(s) failed"; cat "$work/handler.err" 2>/dev/null | tail -5; exit 1; }
