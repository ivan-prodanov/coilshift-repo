#!/bin/bash
# cs-closeonlock: CoilShift service (restart: always). Bash 3.2, the car's.
#
# Frunk (on lock): when the car locks, unless it is in a driving gear, an open frunk gets the
#   touchscreen's "open frunk" again (GUI_frontTrunkRequest=Pressed). An aftermarket power
#   frunk takes a second release as "close"; a stock frunk is already open, so nothing happens.
#   The car locks with the frunk open, so the lock is the trigger. Car-verified on 1.0.1.
#   A car that does lock with the trunk open gets the trunk closed here too.
#
# Trunk (on a refused lock): the car refuses to lock while the trunk is open (car-verified), so
#   there is no lock to react to. While the car is unlocked with the trunk open, the service
#   watches the security controller's lock-attempt signals: VAPI_lockRequestType (a ...Lock
#   source), VAPI_lockRejected (true) and VAPI_lockIndication (1 or 3). They are short pulses
#   that read None / <invalid> between events (car-checked on 1.0.2, which polled every ~0.8 s
#   through the touchscreen and missed one attempt in two), so they are sampled every FAST
#   seconds from the vehicle process. If the car is still unlocked a moment after an attempt, a
#   side door is not open and it is not in R, N or D:
#     1. GUI_rearTrunkRequest=Close (the touchscreen trunk popup's close-only request).
#     2. Follow the liftgate (VAPI_trunkLiftgateState) until VAPI_doorState shows it shut.
#        Reversing (BackOff, Opening: an obstacle), stopping, never starting or taking longer
#        than CLOSE_MAX seconds ends it there: no retry, no lock.
#     3. GUI_lockRequest=Lock (the touchscreen's lock button), then check that it locked.
#   One go per attempt.
#
# Reads go to the vehicle process (com.tesla.VehicleService): it decodes these values from CAN
# and answers in ~7 ms; the touchscreen process takes ~66 ms per read (car-measured). Writes go
# to the touchscreen process (com.tesla.CenterDisplay): it owns the GUI_ requests and hands them
# to the vehicle process for the CAN bus, exactly like a tap (car-verified for the trunk Close
# and the frunk). Each request goes back to None a second later, so the next one is a fresh
# press. The SDK's PUT /v1/dv is not used: it skips a value the car already shows and keeps a
# ledger entry. The car API has no lock event and these values have no D-Bus change signal.
#
# VAPI_doorState reads as names, and as an EMPTY string when every closure is shut
# (car-checked). 1.0.2 took that empty value for "unreadable" and never locked.
#
# Besides CoilShift's own (sealed) log, every event goes to $CSDK_RUN/events.log in plain text
# with the uptime, so a car test can be read over SSH.
set -u
: "${CSDK_PACKAGE_DIR:?}"
. "$CSDK_PACKAGE_DIR/lib/csdk.sh"

GDBUS=${CL_GDBUS:-/usr/bin/gdbus}
RSVC=${CL_RSVC:-com.tesla.VehicleService}   # reads
WSVC=${CL_WSVC:-com.tesla.CenterDisplay}    # writes
POLL=${CL_POLL:-0.5}            # seconds between reads while idle
FAST=${CL_FAST:-0.1}            # seconds between attempt-signal reads while armed
STATE_EVERY=${CL_STATE_EVERY:-5} # while armed, re-read lock and door state every N fast ticks
HOLD=${CL_HOLD:-1}              # seconds a request is held before it goes back to None
SETTLE=${CL_SETTLE:-1.5}        # seconds after an attempt before deciding it was refused
STEP=${CL_STEP:-0.25}           # seconds between reads while the trunk closes or the car locks
CLOSE_MAX=${CL_CLOSE_MAX:-120}  # STEPs the trunk may take to shut (120 x 0.25 s = 30 s)
START_MAX=${CL_START_MAX:-16}   # STEPs it may take to start moving (16 x 0.25 s = 4 s)
STALL_MAX=${CL_STALL_MAX:-12}   # STEPs it may sit still once started (12 x 0.25 s = 3 s)
LOCK_MAX=${CL_LOCK_MAX:-20}     # STEPs the car may take to report locked (5 s)
LOG=${CL_LOG:-${CSDK_RUN:-/tmp}/events.log}

# log LEVEL MESSAGE: CoilShift's log and the plain events.log (kept under ~64 KB).
log() {
    local up _
    csdk_log "$1" "$2" 2>/dev/null || true
    { read -r up _ < "${CL_UPTIME:-/proc/uptime}"; } 2>/dev/null || up=?
    if [ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null || echo 0)" -gt 65536 ]; then
        mv -f "$LOG" "$LOG.1" 2>/dev/null
    fi
    printf '%s %s %s\n' "$up" "$1" "$2" >> "$LOG" 2>/dev/null || true
}

# dv NAME: print the value of a valid DataValue from the vehicle process. The car answers
# "(true, 'value')", or "(false, '')" when the value is invalid. Fails when invalid or
# unreadable. A valid value may be empty (VAPI_doorState with everything shut).
dv() {
    local out
    out=$("$GDBUS" call --system --timeout 5 --dest "$RSVC" --object-path /LocalDataValue \
        --method com.tesla.LocalDataValue.DataGetValueRequest "$1" 2>/dev/null) || return 1
    case "$out" in "(true, "*) ;; *) return 1 ;; esac
    out=${out#(true, }; out=${out%)}; out=${out#\'}; out=${out%\'}
    printf '%s\n' "$out"
}

# put NAME VALUE: set a request in the touchscreen process. The car answers "(true,)".
put() {
    case "$("$GDBUS" call --system --timeout 5 --dest "$WSVC" --object-path /LocalDataValue \
        --method com.tesla.LocalDataValue.DataSetValueRequest "$1" "<'$2'>" 2>/dev/null)" in
        "(true,)") return 0 ;;
        *) log warn "the car did not take $1=$2"; return 1 ;;
    esac
}

# press NAME VALUE: put, hold, back to None.
press() {
    put "$1" "$2" || return 1
    sleep "$HOLD"
    put "$1" None
    return 0
}

# open_in DOORS BITS NAMES...: whether VAPI_doorState shows any of these closures open
# (DoorType: 1 DriverFront, 2 PassengerFront, 4 DriverRear, 8 PassengerRear, 16 TrunkFront,
# 32 TrunkRear). It reads as DoorType names (empty when all are shut); a decimal or hex bitmask
# is handled too. Arithmetic only ever sees digits.
open_in() {
    local doors=$1 bits=$2 hex n
    shift 2
    case "$doors" in
        0x*|0X*)
            hex=${doors#0[xX]}
            case "$hex" in ''|*[!0-9a-fA-F]*) return 1 ;; esac
            [ $(( 16#$hex & bits )) -ne 0 ] ;;
        ''|*[!0-9]*)
            for n in "$@"; do
                case "$doors" in *"$n"*) return 0 ;; esac
            done
            return 1 ;;
        *) [ $(( 10#$doors & bits )) -ne 0 ] ;;
    esac
}
frunk_open() { open_in "$1" 16 TrunkFront; }
trunk_open() { open_in "$1" 32 TrunkRear; }
side_open()  { open_in "$1" 15 DriverFront PassengerFront DriverRear PassengerRear; }

# locked: print 1, 0, or nothing when VAPI_isLocked can't be read.
locked() {
    case "$(dv VAPI_isLocked)" in
        true|True|1) echo 1 ;;
        false|False|0) echo 0 ;;
    esac
}

# driving: whether the car is in R, N or D. An unreadable gear right after the driver has left
# still counts as parked.
driving() {
    case "$(dv VAPI_shiftState)" in R|N|D) return 0 ;; esac
    return 1
}

# The car locked: re-send the frunk release to an open frunk, and close an open trunk (a car
# that does lock with it open). The frunk goes first: the touchscreen stops offering frunk
# control once the alarm arms.
on_lock() {
    local doors sent='' d
    if driving; then log info "locked in a driving gear: closures left alone"; return 0; fi
    if ! doors=$(dv VAPI_doorState); then log warn "locked, but the door state is unreadable"; return 0; fi
    if frunk_open "$doors" && put GUI_frontTrunkRequest Pressed; then sent="$sent GUI_frontTrunkRequest"; fi
    if trunk_open "$doors" && put GUI_rearTrunkRequest Close; then sent="$sent GUI_rearTrunkRequest"; fi
    if [ -z "$sent" ]; then
        log info "locked (doors='$doors'): nothing to close"
        return 0
    fi
    log info "locked (doors='$doors'): sent$sent"
    sleep "$HOLD"
    for d in $sent; do put "$d" None; done
}

# close_trunk: send Close and follow the liftgate. Succeeds once the door state shows the trunk
# shut; fails, after logging why, when it reverses, stops, never starts or takes too long.
close_trunk() {
    local i=0 moved=0 still=0 st doors
    press GUI_rearTrunkRequest Close || return 1
    while [ "$i" -lt "$CLOSE_MAX" ]; do
        i=$((i + 1))
        if doors=$(dv VAPI_doorState) && ! trunk_open "$doors"; then
            log info "trunk shut (liftgate ${st:-?}, after ~$i steps)"
            return 0
        fi
        st=$(dv VAPI_trunkLiftgateState) || st='?'
        case "$st" in
            Closing|LatchClosing|LatchEntry)
                moved=1 still=0 ;;
            Closed)
                still=0 ;;   # the door state follows a moment later
            BackOff|Opening|LatchOpening|LatchExit)
                log warn "the trunk reversed while closing ($st): obstacle? not locking"
                return 1 ;;
            *)
                if [ "$moved" = 1 ]; then
                    still=$((still + 1))
                    if [ "$still" -ge "$STALL_MAX" ]; then
                        log warn "the trunk stopped while closing ($st): not locking"
                        return 1
                    fi
                elif [ "$i" -ge "$START_MAX" ]; then
                    log warn "the trunk did not start closing ($st): not locking"
                    return 1
                fi ;;
        esac
        sleep "$STEP"
    done
    log warn "the trunk was not shut after the time limit (${st:-?}): not locking"
    return 1
}

# lock_car: send the touchscreen's lock and check that the car locked.
lock_car() {
    local i=0
    put GUI_lockRequest Lock || return 1
    while [ "$i" -lt "$LOCK_MAX" ]; do
        i=$((i + 1))
        if [ "$(locked)" = 1 ]; then
            log info "locked"
            put GUI_lockRequest None
            return 0
        fi
        sleep "$STEP"
    done
    put GUI_lockRequest None
    log warn "sent the lock, but the car did not report locked"
    return 1
}

# on_attempt WHY: a lock attempt was seen while unlocked with the trunk open.
on_attempt() {
    local doors
    log info "lock attempt with the trunk open ($1)"
    sleep "$SETTLE"
    if [ "$(locked)" = 1 ]; then log info "the car locked after all"; return 0; fi
    if driving; then log info "in a driving gear: trunk left alone"; return 0; fi
    if ! doors=$(dv VAPI_doorState); then log warn "door state unreadable: trunk left alone"; return 0; fi
    if side_open "$doors"; then log info "a door is open (doors='$doors'): trunk left alone"; return 0; fi
    if ! trunk_open "$doors"; then log info "the trunk is already shut"; return 0; fi
    log info "lock refused with the trunk open (doors='$doors'): closing the trunk"
    close_trunk || return 0
    lock_car
}

# Lock-attempt values. Each is a pulse: only a change to one of these counts.
is_true() { case "$1" in true|True|1) return 0 ;; esac; return 1; }
is_lock_indication() { case "$1" in 1|3) return 0 ;; esac; return 1; }
# LockRequestType: the *Lock values (4 drive-away, 9 walk-away, 12 touchscreen, 14 app,
# 16 key card, 18 phone key), as names or numbers.
is_lock_type() {
    case "$1" in
        *Unlock|*Promotion) return 1 ;;
        *Lock|4|9|12|14|16|18) return 0 ;;
    esac
    return 1
}

# sample: read the three pulse signals; set WHY when one shows a new lock attempt. Changes
# are logged with the uptime, which measures the pulses.
P_REJ='' P_IND='' P_TYP='' WHY=''
sample() {
    local rej ind typ
    WHY=''
    typ=$(dv VAPI_lockRequestType) || typ=''
    rej=$(dv VAPI_lockRejected) || rej=''
    ind=$(dv VAPI_lockIndication) || ind=''
    if [ "$typ" != "$P_TYP" ]; then
        log debug "VAPI_lockRequestType '$P_TYP' -> '$typ'"
        is_lock_type "$typ" && WHY="VAPI_lockRequestType=$typ"
    fi
    if [ "$rej" != "$P_REJ" ]; then
        log debug "VAPI_lockRejected '$P_REJ' -> '$rej'"
        is_true "$rej" && WHY="${WHY:+$WHY, }VAPI_lockRejected=$rej"
    fi
    if [ "$ind" != "$P_IND" ]; then
        log debug "VAPI_lockIndication '$P_IND' -> '$ind'"
        is_lock_indication "$ind" && WHY="${WHY:+$WHY, }VAPI_lockIndication=$ind"
    fi
    P_REJ=$rej P_IND=$ind P_TYP=$typ
}

trap 'log info "stopped"; exit 0' TERM INT HUP
csdk_api PUT /status '{"state":"ok","reason":"Watching for lock."}' >/dev/null 2>&1 || true
log info "close-on-lock active"

was='' armed='' tick=0
while :; do
    if [ -z "$armed" ] || [ "$tick" -ge "$STATE_EVERY" ]; then
        tick=0
        now=$(locked)
        if [ -n "$now" ]; then
            [ "$was" = 0 ] && [ "$now" = 1 ] && on_lock
            was=$now
        fi
        if [ "$now" = 0 ] && doors=$(dv VAPI_doorState) && trunk_open "$doors"; then
            if [ -z "$armed" ]; then
                armed=1
                log info "armed: unlocked with the trunk open"
                sample; WHY=''   # baseline: whatever shows now is not a new attempt
            fi
        elif [ -n "$armed" ]; then
            armed=''
            log info "disarmed"
        fi
    fi
    if [ -n "$armed" ]; then
        tick=$((tick + 1))
        sample
        if [ -n "$WHY" ]; then
            on_attempt "$WHY"
            armed='' tick=0   # re-arm with a fresh baseline: our own lock never counts
        fi
        sleep "$FAST"
    else
        sleep "$POLL"
    fi
done
