#!/bin/bash
# Behaviour test for the Music outside (beta) service (bin/qs-music-beta.sh) and the remove hook's
# marker cleanup: runs them against a fake car and checks what they send to audiod and which relay
# processes run.
#
# The fake car:
#   - audiod's streams are lines in $WORK/streams: NAME OWNER ROLE ENABLED PCM SINK SINK_DEV
#     ("-" = no pcm line). The fake audioctl prints them the way `audioctl stream-dump` does
#     (flag lines first, then one "stream: NAME" block of tab-indented fields per stream), and
#     applies and logs `stream OWNER enable NAME SINK` / `stream OWNER disable NAME`.
#   - $WORK/audiod_down makes audioctl fail with no output (audiod unreachable); every
#     stream-dump is counted in $WORK/dumps.log (audiod writes each one to its syslog).
#   - QtCar's MEDIA_streamSink is $WORK/sink (1 cabin, 2 exterior; "x" = unreadable). Only
#     com.tesla.CenterDisplay answers it; a read elsewhere is an error.
#   - pw-record, gst-launch-1.0 and pw-play log their arguments (and PIPEWIRE_RUNTIME_DIR) and
#     sleep; $WORK/pid.<name> is the running one.
# The test plays QtCar (editing streams and sink) and the blob (the games marker).
# Bash 3.2 safe, like the car. Usage: quick-sounds/test/music-beta.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
real="$here/../coilshift/io.github.ivan-prodanov.quick-sounds"
work=$(mktemp -d "${TMPDIR:-/tmp}/qs-beta.XXXXXX")
export WORK="$work"
fails=0 svc=''
cleanup() {
    [ -n "$svc" ] && kill "$svc" 2>/dev/null
    for f in "$work"/pid.*; do [ -f "$f" ] && kill "$(cat "$f")" 2>/dev/null; done
    rm -rf "$work"
}
trap cleanup EXIT

CHAIN='audiocheblimit mode=high-pass cutoff=150 poles=4 ! audiodynamic characteristics=soft-knee mode=compressor threshold=0.0625 ratio=0.2 ! volume volume=8 ! rglimiter'

pkg="$work/pkg"
mkdir -p "$pkg/lib" "$pkg/bin" "$pkg/hooks" "$work/fake"
cp "$real/bin/qs-music-beta.sh" "$pkg/bin/" 2>/dev/null
cp "$real/hooks/remove.sh" "$pkg/hooks/"
cat > "$pkg/lib/csdk.sh" <<'EOF'
# stub car API for test/music-beta.sh
csdk_json_string() { printf '"%s"' "$1"; }
csdk_log() { printf 'LOG %s %s\n' "$1" "$2" >> "$WORK/api"; }
csdk_api() { printf 'API %s %s %s\n' "$1" "$2" "${3-}" >> "$WORK/api"; return 0; }
EOF

cat > "$work/fake/audioctl" <<'EOF'
#!/bin/bash
S="$WORK/streams"
[ -e "$WORK/audiod_down" ] && exit 1
case "${1-}" in
    stream-dump)
        echo dump >> "$WORK/dumps.log"
        printf 'megaphone_active: 0\nexterior_active: 1\nsink_volume.exterior: -15.000000\n\n'
        while read -r n o r e p s d; do
            [ -n "$n" ] || continue
            printf 'stream: %s\n\towner: %s\n\trole: %s\n\tenabled: %s\n\tpersist: 0\n' "$n" "$o" "$r" "$e"
            [ "$p" = - ] || printf '\tpcm: %s\n' "$p"
            printf '\tsink: %s\n\tvolume: 1.000000\n\tsink_dev: %s\n\n' "$s" "$d"
        done < "$S" ;;
    stream)
        owner=$2 verb=$3 name=$4 sink=${5-}
        echo "$verb $owner $name${sink:+ $sink}" >> "$WORK/audioctl.log"
        case "$sink" in cabin) S2=SINK_CABIN ;; exterior) S2=SINK_EXTERIOR ;; *) S2=SINK_NONE ;; esac
        if [ "$verb" = enable ]; then
            awk -v n="$name" -v o="$owner" -v s="$S2" '$1 == n { $2 = o; $4 = 1; $6 = s; f = 1 } { print }
                END { if (!f) print n, o, "ROLE_GAME", 1, n, s, "SINK_DEV_MEDIA1" }' "$S" > "$S.new"
        else
            awk -v n="$name" '$1 == n { $4 = 0 } { print }' "$S" > "$S.new"
        fi
        mv -f "$S.new" "$S" ;;
    *) exit 1 ;;
esac
EOF
cat > "$work/fake/gdbus" <<'EOF'
#!/bin/bash
dest='' name=''
while [ $# -gt 0 ]; do
    case "$1" in
        --dest) dest=$2; shift 2 ;;
        --method) name=${3-}; break ;;
        *) shift ;;
    esac
done
echo "read $name $dest" >> "$WORK/gdbus.log"
if [ "$dest" != com.tesla.CenterDisplay ] || [ "$name" != MEDIA_streamSink ]; then
    echo "WRONG read $name $dest" >> "$WORK/errors"; printf "(false, '')\n"; exit 0
fi
v=$(cat "$WORK/sink")
[ "$v" = x ] && { echo "Error: timeout" >&2; exit 1; }
printf "(true, '%s')\n" "$v"
EOF
cat > "$work/fake/relay" <<'EOF'
#!/bin/bash
p=$(basename "$0")
echo $$ > "$WORK/pid.$p"
printf '%s [%s] %s\n' "$p" "${PIPEWIRE_RUNTIME_DIR-}" "$*" >> "$WORK/relay.log"
exec sleep 1000
EOF
chmod 755 "$work/fake/audioctl" "$work/fake/gdbus" "$work/fake/relay"
for p in pw-record gst-launch-1.0 pw-play; do ln -s relay "$work/fake/$p"; done

export QS_AUDIOCTL="$work/fake/audioctl" QS_GDBUS="$work/fake/gdbus" QS_PWREC="$work/fake/pw-record" \
    QS_GST="$work/fake/gst-launch-1.0" QS_PWPLAY="$work/fake/pw-play" QS_GST_VARS="$work/none" \
    QS_POLL=0.25 QS_IDLE_POLL=0.25 QS_STALE=2

# stream NAME OWNER ROLE ENABLED PCM SINK SINK_DEV: add or replace a stream (QtCar's view of audiod)
stream() {
    awk -v n="$1" '$1 != n' "$work/streams" > "$work/streams.new" 2>/dev/null
    echo "$*" >> "$work/streams.new"
    mv -f "$work/streams.new" "$work/streams"
}
sink_of() { awk -v n="$1" '$1 == n { print $6 }' "$work/streams"; }
media_sink() { echo "$1" > "$work/sink"; }
marker_on() { stream games qs-music-beta ROLE_GAME 1 games SINK_EXTERIOR SINK_DEV_MEDIA1; }
marker_off() { stream games qs-music-beta ROLE_GAME 0 games SINK_EXTERIOR SINK_DEV_MEDIA1; }
# QtCar's Music outside on/off for the current source NAME (what previewSoundCollection / stopPreview do)
tesla_on() { media_sink 2; stream "$1" master-source-controller ROLE_MUSIC 1 "$1" SINK_EXTERIOR SINK_DEV_MEDIA0; }

fresh() { # fresh: a car with chromium-app playing in the cabin, no service, empty logs
    stop_svc
    for f in "$work"/pid.*; do [ -f "$f" ] && kill "$(cat "$f")" 2>/dev/null; done
    rm -rf "$work/run" "$work"/pid.* "$work/streams" "$work/audiod_down"
    mkdir -p "$work/run"
    : > "$work/streams"; : > "$work/audioctl.log"; : > "$work/relay.log"; : > "$work/gdbus.log"; : > "$work/api"; : > "$work/dumps.log"
    stream chromium-app master-source-controller ROLE_MUSIC 1 chromium-app SINK_CABIN SINK_DEV_MEDIA0
    stream tdm-diagnostic audiod ROLE_DIAGNOSTIC 1 - SINK_NONE SINK_DEV_NONE
    media_sink 1
}
start_svc() {
    CSDK_PACKAGE_DIR="$pkg" CSDK_RUN="$work/run" bash "$pkg/bin/qs-music-beta.sh" 2>>"$work/errors" &
    svc=$!
}
stop_svc() { # stop_svc: TERM, then wait for the service to exit
    [ -n "$svc" ] || return 0
    kill "$svc" 2>/dev/null
    wait "$svc" 2>/dev/null
    svc=''
}

alive() { [ -f "$work/pid.$1" ] && kill -0 "$(cat "$work/pid.$1")" 2>/dev/null; }
relay_on() { alive pw-record && alive gst-launch-1.0 && alive pw-play; }
relay_off() { ! alive pw-record && ! alive gst-launch-1.0 && ! alive pw-play; }
sent() { cat "$work/audioctl.log"; }
take_sent() { sent; : > "$work/audioctl.log"; }
starts() { grep -c '^pw-record ' "$work/relay.log"; }
last() { grep "^$1 " "$work/relay.log" | tail -1; }

check() { # check WHAT CONDITION...
    local what=$1; shift
    if "$@"; then echo "ok   $what"; else echo "FAIL $what"; fails=$((fails + 1)); fi
}
same() { # same WHAT EXPECTED ACTUAL
    if [ "$2" = "$3" ]; then echo "ok   $1"; else
        echo "FAIL $1"; printf '     expected: %s\n     got:      %s\n' "$2" "$3" | sed 's/$/|/'; fails=$((fails + 1)); fi
}

# idle: chromium-app in the cabin, no marker: nothing sent, no relay; past the startup sweep
# (QS_STALE) audiod isn't asked at all while QtCar's MEDIA_streamSink isn't 2: every stream-dump
# lands in audiod's syslog (6.7 KB each, measured on the car 2026-12-05)
fresh
start_svc
sleep 1
same "idle: nothing sent to audiod" "" "$(sent)"
check "idle: no relay" relay_off
sleep 1.5
: > "$work/dumps.log"
sleep 1
same "idle: no stream-dump while Music outside is off" 0 "$(grep -c . "$work/dumps.log")"

# start: Tesla's Music outside on (chromium-app exterior, sink 2), then the marker
tesla_on chromium-app
marker_on
sleep 0.8
same "start: chromium-app goes cabin-only" "enable master-source-controller chromium-app cabin" "$(take_sent)"
same "start: chromium-app is on the cabin" SINK_CABIN "$(sink_of chromium-app)"
check "start: relay runs" relay_on
same "start: pw-record taps chromium-app's monitor" \
    "pw-record [/var/run/pipewire] --target chromium-app --rate 48000 --channels 2 --format s16 -P { stream.capture.sink=true } -" \
    "$(last pw-record)"
same "start: gst-launch-1.0 runs the chain" \
    "gst-launch-1.0 [/var/run/pipewire] -q fdsrc fd=0 ! rawaudioparse format=pcm pcm-format=s16le sample-rate=48000 num-channels=2 ! audioconvert ! audio/x-raw,format=F32LE ! $CHAIN ! audioconvert ! audio/x-raw,format=S16LE ! fdsink fd=1 sync=false" \
    "$(last gst-launch-1.0)"
same "start: pw-play plays into games" \
    "pw-play [/var/run/pipewire] --target games --rate 48000 --channels 2 --format s16 -" \
    "$(last pw-play)"
sleep 1
same "start: steady, nothing more sent" "" "$(take_sent)"
same "start: one relay" 1 "$(starts)"

# source_switch: QtCar moves Music outside to spotify (chromium-app off, spotify exterior)
old=$(cat "$work/pid.pw-record")
stream chromium-app master-source-controller ROLE_MUSIC 0 chromium-app SINK_CABIN SINK_DEV_MEDIA0
tesla_on spotify
sleep 0.8
same "source_switch: spotify goes cabin-only" "enable master-source-controller spotify cabin" "$(take_sent)"
check "source_switch: relay runs" relay_on
check "source_switch: the old relay is gone" eval '! kill -0 '"$old"' 2>/dev/null'
same "source_switch: the relay taps spotify" "--target spotify" "$(last pw-record | grep -o -e '--target [a-z-]*')"

# marker_off: the stock row takes over (marker off, Tesla's Music outside stays)
marker_off
sleep 0.5
check "marker_off: relay gone within 0.5 s" relay_off
same "marker_off: spotify back on QtCar's sink, exterior" "enable master-source-controller spotify exterior" "$(take_sent)"

# sink_left: beta again, then Music outside is stopped from the Boombox screen (sink 1, marker stays)
marker_on
sleep 0.8
same "sink_left: beta again: spotify cabin-only" "enable master-source-controller spotify cabin" "$(take_sent)"
check "sink_left: relay runs" relay_on
media_sink 1
sleep 0.5
check "sink_left: relay gone within 0.5 s" relay_off
same "sink_left: the marker goes off, spotify stays in the cabin" "disable qs-music-beta games" "$(take_sent)"
same "sink_left: spotify is on the cabin" SINK_CABIN "$(sink_of spotify)"

# restore_race: a beta stop whose MEDIA_streamSink still read 2: the service puts spotify outside,
# then QtCar's sink turns 1 within the guard window (3 s): spotify goes back to the cabin
tesla_on spotify; marker_on
sleep 0.8
take_sent >/dev/null
marker_off
sleep 0.5
same "restore_race: spotify back outside (sink still 2)" "enable master-source-controller spotify exterior" "$(take_sent)"
media_sink 1
sleep 0.5
same "restore_race: sink 1 a moment later: spotify back in the cabin" "enable master-source-controller spotify cabin" "$(take_sent)"
tesla_on spotify; marker_on
sleep 0.8
take_sent >/dev/null
marker_off
sleep 4.5
take_sent >/dev/null
media_sink 1
sleep 0.6
same "restore_race: after the window, a sink change is QtCar's own business" "" "$(take_sent)"

# sink_unreadable: QtCar doesn't answer for a moment: the beta holds; for longer than QS_STALE: it ends
tesla_on spotify; marker_on
sleep 0.8
take_sent >/dev/null
media_sink x
sleep 1
same "sink_unreadable: 1 s: nothing sent" "" "$(sent)"
check "sink_unreadable: 1 s: relay still runs" relay_on
sleep 2
check "sink_unreadable: past QS_STALE: relay gone" relay_off
same "sink_unreadable: past QS_STALE: cabin, marker off" "disable qs-music-beta games" "$(take_sent)"
same "sink_unreadable: spotify is on the cabin" SINK_CABIN "$(sink_of spotify)"

# stale_grace: a fresh marker before QtCar's sink turns 2 is not stale; one that never sees 2 is
media_sink 1
stream spotify master-source-controller ROLE_MUSIC 1 spotify SINK_CABIN SINK_DEV_MEDIA0
marker_on
sleep 1
same "stale_grace: marker with sink 1 for 1 s: nothing" "" "$(sent)"
tesla_on spotify
sleep 0.8
same "stale_grace: sink 2: starts" "enable master-source-controller spotify cabin" "$(take_sent)"
check "stale_grace: relay runs" relay_on
marker_off; media_sink 1
stream spotify master-source-controller ROLE_MUSIC 1 spotify SINK_CABIN SINK_DEV_MEDIA0
sleep 0.6
take_sent >/dev/null
marker_on
sleep 3
same "stale_grace: marker with sink 1 past QS_STALE: marker off" "disable qs-music-beta games" "$(take_sent)"
check "stale_grace: no relay" relay_off

# takeover: an Arcade game takes games during the beta: beta ends, games is not touched
tesla_on spotify
marker_on
sleep 0.8
take_sent >/dev/null
check "takeover: relay runs" relay_on
stream games audio-manager ROLE_GAME 1 games SINK_CABIN SINK_DEV_MEDIA1
sleep 0.5
check "takeover: relay gone" relay_off
same "takeover: spotify back outside, games untouched" "enable master-source-controller spotify exterior" "$(take_sent)"

# relay_died: a relay process exits on its own: all three restart
marker_on
sleep 0.8
take_sent >/dev/null
n=$(starts)
kill "$(cat "$work/pid.gst-launch-1.0")"
sleep 0.8
check "relay_died: relay runs again" relay_on
same "relay_died: restarted once" $((n + 1)) "$(starts)"

# audiod_down: audiod doesn't answer for a moment during the beta: nothing changes, and when it
# answers again the beta goes on (spotify still in the cabin, relay running)
take_sent >/dev/null
touch "$work/audiod_down"
sleep 0.8
check "audiod_down: relay still runs" relay_on
rm -f "$work/audiod_down"
sleep 0.6
same "audiod_down: nothing sent" "" "$(take_sent)"
check "audiod_down: relay runs after audiod is back" relay_on
same "audiod_down: spotify still in the cabin" SINK_CABIN "$(sink_of spotify)"

# term: the service stops during the beta: relay gone, spotify back on QtCar's sink
stop_svc
check "term: relay gone" relay_off
same "term: spotify back outside" "enable master-source-controller spotify exterior" "$(take_sent)"

# radio: FM/XM has no pcm: no swap, no relay, Tesla's own copy plays
fresh
stream chromium-app master-source-controller ROLE_MUSIC 0 chromium-app SINK_CABIN SINK_DEV_MEDIA0
tesla_on radio
stream radio master-source-controller ROLE_MUSIC 1 none SINK_EXTERIOR SINK_DEV_MEDIA0
marker_on
start_svc
sleep 1
same "radio: nothing sent" "" "$(sent)"
check "radio: no relay" relay_off
# radio_left: switch to spotify while audiod keeps FM enabled on the exterior: spotify's copy
# goes through the relay (FM is the old source)
tesla_on spotify
sleep 0.8
same "radio_left: spotify goes cabin-only" "enable master-source-controller spotify cabin" "$(take_sent)"
check "radio_left: relay runs" relay_on
sleep 0.6
check "radio_left: relay still runs" relay_on
# radio_back: QtCar drops FM, then turns it on again (spotify stays enabled in the cabin): FM is
# the new source, the relay stops and Tesla's own FM copy plays
stream radio master-source-controller ROLE_MUSIC 0 none SINK_EXTERIOR SINK_DEV_MEDIA0
sleep 0.5
check "radio_back: relay runs while FM is off" relay_on
stream radio master-source-controller ROLE_MUSIC 1 none SINK_EXTERIOR SINK_DEV_MEDIA0
sleep 0.5
check "radio_back: FM again: relay gone" relay_off
same "radio_back: nothing sent" "" "$(take_sent)"

# unread_end: the beta ends while QtCar doesn't answer (the stock row takes over): the stream stays
# in the cabin until QtCar answers, then goes to its sink (2: outside)
fresh
tesla_on spotify
marker_on
start_svc
sleep 0.8
same "unread_end: spotify cabin-only" "enable master-source-controller spotify cabin" "$(take_sent)"
media_sink x
marker_off
sleep 0.6
check "unread_end: relay gone" relay_off
same "unread_end: nothing sent while QtCar is silent" "" "$(take_sent)"
media_sink 2
sleep 0.6
same "unread_end: QtCar answers 2: spotify back outside" "enable master-source-controller spotify exterior" "$(take_sent)"

# startup_restore: a service killed mid-beta left chromium-app in the cabin; marker gone, sink 2
fresh
stop_svc
echo "chromium-app" > "$work/run/qs-music-beta.swapped"
media_sink 2
start_svc
sleep 0.8
same "startup_restore: chromium-app back outside" "enable master-source-controller chromium-app exterior" "$(take_sent)"
check "startup_restore: no relay" relay_off
stop_svc

# remove hook: the marker goes off, but only our own
for owner in qs-music-beta audio-manager; do
    fresh
    stream games "$owner" ROLE_GAME 1 games SINK_EXTERIOR SINK_DEV_MEDIA1
    CSDK_PACKAGE_DIR="$pkg" CSDK_RUN="$work/run" bash "$pkg/hooks/remove.sh"
    rc=$?
    if [ "$owner" = qs-music-beta ]; then want="disable qs-music-beta games"; else want=""; fi
    same "remove hook ($owner owns games): exit $rc, sends '$want'" "0 $want" "$rc $(sent)"
done

same "no reads anywhere but CenterDisplay's MEDIA_streamSink, nothing on stderr" "" "$(cat "$work/errors" 2>/dev/null)"
if [ "$fails" -eq 0 ]; then echo "all ok"; else echo "$fails failed"; exit 1; fi
