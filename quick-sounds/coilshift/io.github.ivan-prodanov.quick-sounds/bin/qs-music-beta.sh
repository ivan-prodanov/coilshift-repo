#!/bin/bash
# qs-music-beta: CoilShift service (restart: always). Bash 3.2, the car's.
#
# Music outside (beta), the Quick Sounds row next to Music outside (design MUSIC-OUTSIDE-BETA.md).
# The row starts Tesla's own Music outside (QtCar keeps the cabin music at its volume, gives the
# scroll wheel to the outside level and sets MEDIA_streamSink = 2) and enables a marker, the audiod
# stream "games" owned by "qs-music-beta", on the exterior. While both hold, this service:
#   - tells audiod the music stream QtCar put on the exterior is cabin-only (audioctl ... enable
#     <stream> cabin; QtCar keeps believing it is outside), so Tesla's plain copy stops going out;
#   - plays a copy of that music on the marker stream through the loudness chain the menu sounds
#     use: pw-record (the music sink's monitor, full scale) -> gst-launch-1.0 (the chain) -> pw-play
#     into games, three processes over two FIFOs in $CSDK_RUN. games is ROLE_GAME: outside on
#     MEDIA1 without muting the cabin (a ROLE_MEGAPHONE stream would), at the wheel's outside level.
# When either goes (the row's Stop, the stock row taking over, Music outside stopped elsewhere,
# QtCar restarting, an Arcade game taking games), the relay stops within a tick and the stream goes
# back to the sink QtCar wants: exterior while MEDIA_streamSink is 2, else cabin (when QtCar or
# audiod doesn't answer, on a later tick). A marker that never sees MEDIA_streamSink 2 is turned
# off after QS_STALE seconds. FM/XM radio has no pcm to tap: Tesla's own copy plays.
#
# Reads: MEDIA_streamSink from the touchscreen process (com.tesla.CenterDisplay; the vehicle
# process doesn't serve it) every tick. `audioctl stream-dump` only while it matters: while
# MEDIA_streamSink is 2 and QS_STALE seconds after (and after the start), while a marker waits or
# the beta runs, and during a guard window. audiod writes every dump to its syslog (6.7 KB each,
# measured 2026-12-05), so with Music outside off audiod isn't asked at all. Idle: one
# MEDIA_streamSink read a second. Every event also goes to $CSDK_RUN/events.log in plain text.
set -u
set -f   # the chain is split into words; nothing here wants globbing
: "${CSDK_PACKAGE_DIR:?}"
. "$CSDK_PACKAGE_DIR/lib/csdk.sh"

AUDIOCTL=${QS_AUDIOCTL:-/usr/bin/audioctl}
GDBUS=${QS_GDBUS:-/usr/bin/gdbus}
PWREC=${QS_PWREC:-/usr/bin/pw-record}
GST=${QS_GST:-/usr/bin/gst-launch-1.0}
PWPLAY=${QS_PWPLAY:-/usr/bin/pw-play}
GST_VARS=${QS_GST_VARS:-/etc/gst-registry.vars}
POLL=${QS_POLL:-0.25}             # seconds per tick while a marker is on or the beta runs
IDLE_POLL=${QS_IDLE_POLL:-1}      # seconds per tick otherwise
STALE=${QS_STALE:-5}              # seconds a marker may wait for MEDIA_streamSink 2 (or QtCar for an answer)
GUARD=${QS_GUARD:-3}              # seconds a restore to the exterior is watched for a late sink change
RUN=${CSDK_RUN:-/tmp}
LOG=${QS_LOG:-$RUN/events.log}
ME=qs-music-beta                  # the marker: stream games, this owner (blob/qs2.S)
MARK=games
SWAPFILE=$RUN/qs-music-beta.swapped   # the stream we moved to the cabin, for a restart's restore
RAW=$RUN/qs-music-beta.raw LOUD=$RUN/qs-music-beta.loud
# the loudness chain of every outside sound of this package (blob/common.h CHAIN)
CHAIN='audiocheblimit mode=high-pass cutoff=150 poles=4 ! audiodynamic characteristics=soft-knee mode=compressor threshold=0.0625 ratio=0.2 ! volume volume=8 ! rglimiter'
MAX_RESTARTS=5                    # relay restarts a minute before giving up (Tesla's copy plays)

ticks_of() { awk -v s="$1" -v p="$POLL" 'BEGIN { t = int(s / p + 0.5); print (t < 1 ? 1 : t) }'; }
STALE_TICKS=$(ticks_of "$STALE")
GUARD_TICKS=$(ticks_of "$GUARD")

# log LEVEL MESSAGE: CoilShift's log and the plain events.log (kept under ~64 KB).
log() {
    local up _
    csdk_log "$1" "$2" 2>/dev/null || true
    { read -r up _ < /proc/uptime; } 2>/dev/null || up=$(date +%s)
    if [ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null || echo 0)" -gt 65536 ]; then
        mv -f "$LOG" "$LOG.1" 2>/dev/null
    fi
    printf '%s %s %s\n' "$up" "$1" "$2" >> "$LOG" 2>/dev/null || true
}

# status STATE REASON: the line CoilShift shows under the package.
status() { csdk_api PUT /status "{\"state\":\"$1\",\"reason\":$(csdk_json_string "$2")}" >/dev/null 2>&1 || true; }

# streams: one line per stream audiod lists: NAME OWNER ROLE ENABLED PCM SINK ("-" = not listed).
streams() {
    "$AUDIOCTL" stream-dump 2>/dev/null | awk '
        function out() { if (n != "") print n, f["owner"], f["role"], f["enabled"], f["pcm"], f["sink"]; n = "" }
        /^stream:/ { out(); n = $2; split("", f); f["owner"] = f["role"] = f["enabled"] = f["pcm"] = f["sink"] = "-"; next }
        n != "" && $1 ~ /:$/ { k = substr($1, 1, length($1) - 1); if (k in f && $2 != "") f[k] = $2 }
        /^[ \t]*$/ { out() }
        END { out() }'
}

# marker STREAMS: "mine" (games on, ours), "other" (games on, someone else's) or nothing.
marker() {
    awk -v m="$MARK" -v me="$ME" '$1 == m && $4 == 1 { print ($2 == me ? "mine" : "other"); exit }' <<< "$1"
}

# media_sink: QtCar's MEDIA_streamSink (1 cabin, 2 exterior), nothing when it doesn't answer.
media_sink() {
    local out
    out=$("$GDBUS" call --system --timeout 2 --dest com.tesla.CenterDisplay --object-path /LocalDataValue \
        --method com.tesla.LocalDataValue.DataGetValueRequest MEDIA_streamSink 2>/dev/null) || return 0
    case "$out" in "(true, '"*"')") out=${out#"(true, '"}; printf '%s\n' "${out%"')"}" ;; esac
}

# send OWNER enable|disable NAME [SINK]: one audiod stream command, logged.
send() {
    if "$AUDIOCTL" stream "$@" >/dev/null 2>&1; then log info "audiod: $*"; else log warn "audiod refused: $*"; fi
}

marker_off() { send "$ME" disable "$MARK"; }

set_swapped() {
    SWAPPED=$1
    if [ -n "$1" ]; then echo "$1" > "$SWAPFILE"; else rm -f "$SWAPFILE"; fi
}

# restore SINK: put the stream we moved back on QtCar's sink (2 = exterior, else cabin). With SINK
# empty (QtCar didn't answer) or no answer from audiod, the stream stays remembered and a later
# tick restores it. A move to the exterior is watched for GUARD seconds: a beta stop whose
# MEDIA_streamSink was read just before QtCar changed it would otherwise leave the music outside.
restore() {
    local want=cabin to=SINK_CABIN n o r e p s d
    [ -n "$SWAPPED" ] && [ -n "$1" ] || return 0
    d=$(streams)
    [ -n "$d" ] || return 0
    if [ "$1" = 2 ]; then want=exterior to=SINK_EXTERIOR; fi
    while read -r n o r e p s; do
        [ "$n" = "$SWAPPED" ] && [ "$e" = 1 ] || continue
        [ "$s" = "$to" ] || send "$o" enable "$n" "$want"
        if [ "$want" = exterior ]; then GUARDED=$n GUARD_LEFT=$GUARD_TICKS; fi
    done <<< "$d"
    set_swapped ''
}

# guard_tick STREAMS: during the guard window, a stream we put outside goes back to the cabin
# once QtCar's sink is 1.
guard_tick() {
    local n o r e p s
    GUARD_LEFT=$((GUARD_LEFT - 1))
    if [ "$(media_sink)" = 1 ]; then
        while read -r n o r e p s; do
            [ "$n" = "$GUARDED" ] && [ "$e" = 1 ] && [ "$s" = SINK_EXTERIOR ] && send "$o" enable "$n" cabin
        done <<< "$1"
        GUARD_LEFT=0
    fi
    [ "$GUARD_LEFT" -gt 0 ] || GUARDED=''
}

relay_alive() {
    [ -n "$P1" ] && kill -0 "$P1" 2>/dev/null && kill -0 "$P2" 2>/dev/null && kill -0 "$P3" 2>/dev/null
}

stop_relay() {
    local p i
    [ -n "$P1$P2$P3" ] || return 0
    for p in $P1 $P2 $P3; do kill "$p" 2>/dev/null; done
    i=0
    while [ "$i" -lt 10 ] && { kill -0 "$P1" || kill -0 "$P2" || kill -0 "$P3"; } 2>/dev/null; do
        sleep 0.05; i=$((i + 1))
    done
    for p in $P1 $P2 $P3; do kill -9 "$p" 2>/dev/null; wait "$p" 2>/dev/null; done
    P1='' P2='' P3='' RELAY_PCM=''
    rm -f "$RAW" "$LOUD"
}

# start_relay PCM: the music sink's monitor -> the chain -> games.
start_relay() {
    rm -f "$RAW" "$LOUD"
    if ! mkfifo "$RAW" "$LOUD"; then log warn "mkfifo failed in $RUN"; return 1; fi
    : > "$RUN/relay.err"
    "$PWPLAY" --target "$MARK" --rate 48000 --channels 2 --format s16 - < "$LOUD" > /dev/null 2>> "$RUN/relay.err" &
    P3=$!
    # shellcheck disable=SC2086 # the chain is meant to split into gst-launch's words
    "$GST" -q fdsrc fd=0 ! rawaudioparse format=pcm pcm-format=s16le sample-rate=48000 num-channels=2 \
        ! audioconvert ! audio/x-raw,format=F32LE ! $CHAIN ! audioconvert ! audio/x-raw,format=S16LE \
        ! fdsink fd=1 sync=false < "$RAW" > "$LOUD" 2>> "$RUN/relay.err" &
    P2=$!
    "$PWREC" --target "$1" --rate 48000 --channels 2 --format s16 -P '{ stream.capture.sink=true }' - \
        > "$RAW" 2>> "$RUN/relay.err" &
    P1=$!
    RELAY_PCM=$1
    log info "relay on $1"
}

# restart_allowed: at most MAX_RESTARTS relay restarts in a minute.
restart_allowed() {
    local now t keep='' n=0
    now=$(date +%s)
    for t in $RESTARTS; do
        if [ $((now - t)) -lt 60 ]; then keep="$keep $t"; n=$((n + 1)); fi
    done
    RESTARTS="$keep $now"
    [ "$n" -lt "$MAX_RESTARTS" ]
}

# active_tick STREAMS: the beta runs. Every music stream QtCar puts on the exterior (the start, a
# source switch) goes cabin-only and the relay follows it. A radio stream (no pcm) on the exterior
# stops the relay, unless it was already there when a pcm source last went outside: audiod may
# keep the old FM stream enabled when the source switches away from it.
active_tick() {
    local n o r e p s x target='' tpcm='' radio='' keep='' newradio=0
    while read -r n o r e p s; do
        [ "$r" = ROLE_MUSIC ] && [ "$e" = 1 ] || continue
        if [ "$s" = SINK_EXTERIOR ]; then
            case "$p" in -|none) radio="$radio $n"; continue ;; esac
            [ "$FAILED" = 0 ] || continue
            send "$o" enable "$n" cabin
            set_swapped "$n"
            target=$n tpcm=$p RADIO_OLD=SWAP
        elif [ "$n" = "$SWAPPED" ] && [ -z "$target" ]; then
            target=$n tpcm=$p
        fi
    done <<< "$1"
    [ "$RADIO_OLD" != SWAP ] || RADIO_OLD=$radio
    for x in $radio; do
        case " $RADIO_OLD " in *" $x "*) keep="$keep $x" ;; *) newradio=1 ;; esac
    done
    RADIO_OLD=$keep
    if [ "$newradio" = 1 ] || [ -z "$target" ] || [ "$FAILED" = 1 ]; then
        stop_relay
        return
    fi
    if [ "$tpcm" != "$RELAY_PCM" ]; then
        stop_relay
        start_relay "$tpcm"
    elif ! relay_alive; then
        stop_relay
        if restart_allowed; then
            log warn "the relay exited: restarting"
            start_relay "$tpcm"
        else
            log warn "the relay keeps exiting: Tesla's own copy plays outside (see $RUN/relay.err)"
            status warn "Music outside (beta): the relay keeps failing; Tesla's own Music outside plays."
            FAILED=1
            restore 2
        fi
    fi
}

# beta_end REASON SINK: the beta ends: relay off, the stream back on QtCar's sink.
beta_end() {
    ACTIVE=0 FAILED=0 RESTARTS='' UNREAD=0 RADIO_OLD=''
    stop_relay
    restore "$2"
    log info "Music outside (beta) off: $1"
    [ -z "$SWAPPED" ] || log info "$SWAPPED stays in the cabin until QtCar and audiod answer"
    status ok "Music outside (beta): off."
}

tick() {
    local d mark sink
    sink=$(media_sink)
    if [ "$sink" = 2 ]; then SWEEP=$STALE_TICKS; elif [ "$SWEEP" -gt 0 ]; then SWEEP=$((SWEEP - 1)); fi
    # Music outside off and nothing pending: audiod isn't asked (each dump goes to its syslog)
    if [ "$ACTIVE" = 0 ] && [ "$SWEEP" = 0 ] && [ "$MARK_WAIT" = 0 ] && [ -z "$GUARDED" ]; then
        [ -z "$SWAPPED" ] || restore "$sink"
        return 0
    fi
    d=$(streams)
    [ -n "$d" ] || return 0             # audiod doesn't answer: nothing changes this tick
    mark=$(marker "$d")
    if [ "$ACTIVE" = 1 ] && [ "$mark" = mine ] && [ -z "$sink" ]; then
        UNREAD=$((UNREAD + 1))          # QtCar doesn't answer: hold, up to QS_STALE
        [ "$UNREAD" -ge "$STALE_TICKS" ] || return 0
        beta_end "QtCar's MEDIA_streamSink unreadable for ${STALE}s" ''
        marker_off
        return 0
    fi
    UNREAD=0
    if [ "$mark" = mine ] && [ "$sink" = 2 ]; then
        MARK_WAIT=0
        if [ "$ACTIVE" = 0 ]; then
            ACTIVE=1 GUARDED=''
            log info "Music outside (beta) on"
            status ok "Music outside (beta): on."
        fi
        active_tick "$d"
        return 0
    fi
    if [ "$ACTIVE" = 1 ]; then
        case "$mark" in
            mine)  beta_end "Music outside ended elsewhere (MEDIA_streamSink $sink)" "$sink"; marker_off ;;
            other) beta_end "games taken by another owner" "$sink" ;;
            *)     beta_end "the row" "$sink" ;;
        esac
        return 0
    fi
    [ -z "$SWAPPED" ] || restore "$sink"   # one QtCar or audiod didn't let finish
    [ -z "$GUARDED" ] || guard_tick "$d"
    if [ "$mark" = mine ]; then          # a fresh marker: QtCar's sink 2 is a moment away
        MARK_WAIT=$((MARK_WAIT + 1))
        if [ "$MARK_WAIT" -ge "$STALE_TICKS" ]; then
            log info "marker without Music outside for ${STALE}s: off"
            marker_off
            MARK_WAIT=0
        fi
    else
        MARK_WAIT=0
    fi
}

on_term() {
    [ "$ACTIVE" = 1 ] && beta_end "the service stops" "$(media_sink)"
    stop_relay
    log info "stopped"
    exit 0
}

export PIPEWIRE_RUNTIME_DIR=/var/run/pipewire
if [ -r "$GST_VARS" ]; then set -a; . "$GST_VARS"; set +a; fi
mkdir -p "$RUN" 2>/dev/null
ACTIVE=0 FAILED=0 RESTARTS='' UNREAD=0 MARK_WAIT=0 GUARDED='' GUARD_LEFT=0 RADIO_OLD=''
SWEEP=$STALE_TICKS                # the first ticks look at audiod: a marker a previous run left
P1='' P2='' P3='' RELAY_PCM='' SWAPPED=''
trap on_term TERM INT HUP
log info "Music outside (beta) service started"
status ok "Music outside (beta): off."

# A previous run that died mid-beta left a stream in the cabin: unless the beta still holds (the
# first tick then resumes it), it goes back to QtCar's sink.
if [ -s "$SWAPFILE" ]; then
    read -r SWAPPED < "$SWAPFILE"
    d=$(streams)
    sink=$(media_sink)
    if [ "$(marker "$d")" != mine ] || [ "$sink" != 2 ]; then
        log info "restoring $SWAPPED, left in the cabin by a previous run"
        restore "$sink"
    fi
fi

while :; do
    tick
    if [ "$ACTIVE" = 1 ] || [ "$MARK_WAIT" -gt 0 ] || [ -n "$GUARDED" ]; then sleep "$POLL"; else sleep "$IDLE_POLL"; fi
done
