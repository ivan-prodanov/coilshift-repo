#!/bin/bash
# cs-closeonlock: CoilShift service (restart: always). Bash 3.2, the car's.
#
# Frunk (on lock): when the car locks, unless it is in a driving gear, an open frunk gets the
#   touchscreen's "open frunk" again (GUI_frontTrunkRequest=Pressed). An aftermarket power
#   frunk takes a second release as "close". A stock frunk is already open, so nothing happens.
#   The car locks with the frunk open, so the lock itself is the trigger. Car-verified 1.0.1.
#   A car that does lock with the trunk open also gets the trunk closed here.
#
# Trunk (on a refused lock): the car refuses to lock while the trunk is open (car-verified on
#   1.0.1), so there is no lock to react to. While the car is unlocked and the trunk is open,
#   the service also watches for a lock attempt, through any of: the touchscreen's lock request
#   (GUI_lockRequest), the security controller's refusal flag (VAPI_lockRejected), its lock
#   indication (VAPI_lockIndication, 1 or 3) and the source of its last lock request
#   (VAPI_lockRequestType). If the car is still unlocked a moment later, the side doors are
#   shut and it is not in R, N or D: close the trunk (GUI_rearTrunkRequest=Close, the
#   touchscreen popup's close-only request), wait for it to latch, then lock the car
#   (GUI_lockRequest=Lock, the touchscreen's lock button). One try per attempt. Which signal
#   fired goes in the log. Which of them this car actually sends is not confirmed yet.
#
# Each request goes back to None a second later, so the next one is a fresh press.
# The requests go to the touchscreen process (com.tesla.CenterDisplay). It owns the GUI_
# requests and hands them to the vehicle process that puts them on the CAN bus, exactly like a
# tap. The SDK's PUT /v1/dv is not used: it skips a value the car already shows and keeps a
# ledger entry, which is wrong for a press. The car API sends no lock event and none of these
# values has a D-Bus change signal, so they are polled.
set -u
: "${CSDK_PACKAGE_DIR:?}"
. "$CSDK_PACKAGE_DIR/lib/csdk.sh"

GDBUS=${CL_GDBUS:-/usr/bin/gdbus}
POLL=${CL_POLL:-0.5}              # seconds between reads
HOLD=${CL_HOLD:-1}                # seconds a request is held before it goes back to None
SETTLE=${CL_SETTLE:-1.5}          # seconds after a lock attempt before deciding it was refused
CLOSE_TICKS=${CL_CLOSE_TICKS:-40} # POLLs to wait for the trunk to latch (40 x 0.5 s = 20 s)

log() { csdk_log "$1" "$2" 2>/dev/null || true; }

# ldv METHOD NAME [VALUE]: one call on the touchscreen process's LocalDataValue interface,
# what /usr/local/bin/get-local-dv and set-local-dv do, without their extra bash. The timeout
# keeps a restarting touchscreen from holding the loop for gdbus's default 25 s.
ldv() {
    "$GDBUS" call --system --timeout 5 --dest com.tesla.CenterDisplay \
        --object-path /LocalDataValue --method "com.tesla.LocalDataValue.$1" "$2" ${3+"$3"} 2>/dev/null
}

# dv NAME: print the value of a valid DataValue. The car answers "(true, 'value')", or
# "(false, '')" when the value is invalid. Fails when invalid or unreadable.
dv() {
    local out
    out=$(ldv DataGetValueRequest "$1") || return 1
    case "$out" in "(true, "*) ;; *) return 1 ;; esac
    out=${out#(true, }; out=${out%)}; out=${out#\'}; out=${out%\'}
    printf '%s\n' "$out"
}

# put NAME VALUE: set a DataValue. The car answers "(true,)" when it took it.
put() {
    case "$(ldv DataSetValueRequest "$1" "<'$2'>")" in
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
# 32 TrunkRear). It may read as the bitmask, decimal or hex, or as DoorType names; all are
# handled. Arithmetic only ever sees digits.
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
# that does lock with the trunk open). The frunk goes first: the touchscreen stops offering
# frunk control once the alarm arms.
on_lock() {
    local doors sent='' d
    if driving; then log info "locked in a driving gear: closures left alone"; return 0; fi
    if ! doors=$(dv VAPI_doorState); then log warn "locked, but the door state is unreadable"; return 0; fi
    if frunk_open "$doors" && put GUI_frontTrunkRequest Pressed; then sent="$sent GUI_frontTrunkRequest"; fi
    if trunk_open "$doors" && put GUI_rearTrunkRequest Close; then sent="$sent GUI_rearTrunkRequest"; fi
    if [ -z "$sent" ]; then
        log info "locked (doors=$doors): nothing to close"
        return 0
    fi
    log info "locked (doors=$doors): sent$sent"
    sleep "$HOLD"
    for d in $sent; do put "$d" None; done
}

# A lock attempt was seen while unlocked with the trunk open: if it was refused, close the
# trunk and then lock.
on_attempt() {
    local doors i
    log info "lock attempt with the trunk open ($1)"
    sleep "$SETTLE"
    if [ "$(locked)" = 1 ]; then log info "the car locked after all"; return 0; fi
    if driving; then log info "in a driving gear: trunk left alone"; return 0; fi
    if ! doors=$(dv VAPI_doorState); then log warn "door state unreadable: trunk left alone"; return 0; fi
    if side_open "$doors"; then log info "a door is open (doors=$doors): trunk left alone"; return 0; fi
    if ! trunk_open "$doors"; then log info "the trunk is already shut (doors=$doors)"; return 0; fi
    log info "lock refused with the trunk open (doors=$doors): closing the trunk"
    press GUI_rearTrunkRequest Close || return 0
    i=0
    while doors=$(dv VAPI_doorState) && trunk_open "$doors"; do
        i=$((i + 1))
        if [ "$i" -ge "$CLOSE_TICKS" ]; then
            log warn "the trunk did not close (doors=$doors): not locking"
            return 0
        fi
        sleep "$POLL"
    done
    if [ -z "${doors:-}" ]; then
        log warn "door state unreadable while closing: not locking"
        return 0
    fi
    log info "trunk shut (doors=$doors): locking"
    press GUI_lockRequest Lock
}

is_true() { case "$1" in true|True|1) return 0 ;; esac; return 1; }
is_lock_request() { case "$1" in Lock|RemoteLock|1|4) return 0 ;; esac; return 1; }
is_lock_indication() { case "$1" in 1|3) return 0 ;; esac; return 1; }
# LockRequestType: the *Lock values (4 drive-away, 9 walk-away, 12 touchscreen, 14 app,
# 16 key card, 18 phone key), as numbers or names.
is_lock_type() {
    case "$1" in
        *Unlock|*Promotion) return 1 ;;
        *Lock|4|9|12|14|16|18) return 0 ;;
    esac
    return 1
}

# watch_attempt: read the four attempt signals and compare them with the last read; set WHY
# when one shows a new lock attempt. The first read after arming only sets the baseline.
A_ON='' A_REQ='' A_REJ='' A_IND='' A_TYP='' WHY=''
watch_attempt() {
    local req rej ind typ
    WHY=''
    req=$(dv GUI_lockRequest) || req=''
    rej=$(dv VAPI_lockRejected) || rej=''
    ind=$(dv VAPI_lockIndication) || ind=''
    typ=$(dv VAPI_lockRequestType) || typ=''
    if [ -n "$A_ON" ]; then
        if [ "$req" != "$A_REQ" ] && is_lock_request "$req"; then WHY="GUI_lockRequest=$req"; fi
        if [ "$rej" != "$A_REJ" ] && is_true "$rej"; then WHY="${WHY:+$WHY, }VAPI_lockRejected=$rej"; fi
        if [ "$ind" != "$A_IND" ] && is_lock_indication "$ind"; then WHY="${WHY:+$WHY, }VAPI_lockIndication=$ind"; fi
        if [ "$typ" != "$A_TYP" ] && is_lock_type "$typ"; then WHY="${WHY:+$WHY, }VAPI_lockRequestType=$typ"; fi
    fi
    A_ON=1 A_REQ=$req A_REJ=$rej A_IND=$ind A_TYP=$typ
}

trap 'log info "stopped"; exit 0' TERM INT HUP
csdk_api PUT /status '{"state":"ok","reason":"Watching for lock."}' >/dev/null 2>&1 || true
log info "close-on-lock active"

was=''
while :; do
    now=$(locked)
    if [ -n "$now" ]; then
        [ "$was" = 0 ] && [ "$now" = 1 ] && on_lock
        was=$now
    fi
    # Armed only while unlocked with the trunk open, so the four extra reads cost nothing the
    # rest of the time.
    if [ "$now" = 0 ] && doors=$(dv VAPI_doorState) && trunk_open "$doors"; then
        watch_attempt
        if [ -n "$WHY" ]; then
            on_attempt "$WHY"
            A_ON=''   # our own lock request must not count: start a fresh baseline
        fi
    else
        A_ON=''
    fi
    sleep "$POLL"
done
