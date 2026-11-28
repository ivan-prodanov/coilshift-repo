#!/bin/bash
# cs-closeonlock: CoilShift service (restart: always). Bash 3.2, the car's.
#
# Close frunk on lock: the frunk counterpart of CoilShift's own "Close Trunk on Lock"
# (dev.coilshift.close-trunk, a native module that does the trunk, on walk-away and on lock).
# An open frunk gets the touchscreen's "open frunk" again (GUI_frontTrunkRequest=Pressed). An
# aftermarket power frunk takes a second release as "close" (car-verified on the owner's car);
# a stock frunk is already open, so nothing happens. Two triggers, like close-trunk:
#
#   lock       the car locks (unlocked -> locked) with the frunk open. The car does lock with
#              the frunk open (car-verified). Not in R, N or D (a drive-away lock).
#   departure  the car is unlocked with the frunk open and the key (VAPI_keyfobPresent) has
#              been gone for GONE ticks; a key back for fewer than BACK ticks is ridden out.
#              Only in Park, with nobody in the driver's seat (VAPI_driverPresent), not in car
#              wash mode and with the side doors shut. Once the frunk is shut, the car is locked
#              (GUI_lockRequest=Lock) if its own walk-away lock would apply here
#              (VehicleLinkUtils::enableWalkAwayLocks: Walk-Away Door Lock on, not in car
#              wash, showroom or transport mode, not excluded at home) and nothing else is open.
#
# The package's own switch is the bool setting "enabled" in CoilShift (default on). An outside
# package can't add a row to the car's Locks settings the way Close Trunk on Lock does: that is
# a native hook into QtCar, which CoilShift reserves for its own packages.
#
# Each close is followed: up to FOLLOW steps for VAPI_doorState to show the frunk shut, then one
# more press, then it gives up. At most MAX_PRESSES presses per opening of the frunk, so a
# press never lands on a frunk that is still moving from the last one. Close Trunk on Lock sends
# its second close after 8 s (its module's constants: key gone > 4999 ms, a return < 5001 ms
# ridden out, 8000 ms, 10000 ms, 20000 ms, a 500 ms timer); that is safe for the trunk, whose
# Close never reopens it. The frunk release is a toggle for a power-frunk kit, so a second press
# on a kit still closing would reverse it: the second press waits 20 s.
#
# Reads go to the vehicle process (com.tesla.VehicleService, ~7 ms per read; the touchscreen
# process takes ~66 ms). Writes go to the touchscreen process (com.tesla.CenterDisplay), which
# owns the GUI_ requests and hands them to the vehicle process for the CAN bus, exactly like a
# tap. Each request goes back to None a second later, so the next one is a fresh press. None of
# these values is a short pulse, so a read every POLL seconds is enough: idle, four reads a
# second (~2-3 % of one core). The car API has no lock event and these values have no D-Bus change signal.
#
# VAPI_doorState reads as DoorType names, and as an empty string when everything is shut.
# Besides CoilShift's own (sealed) log, every event goes to $CSDK_RUN/events.log in plain text
# with the uptime, so a car test can be read over SSH.
set -u
: "${CSDK_PACKAGE_DIR:?}"
. "$CSDK_PACKAGE_DIR/lib/csdk.sh"

GDBUS=${CL_GDBUS:-/usr/bin/gdbus}
RSVC=${CL_RSVC:-com.tesla.VehicleService}   # reads
WSVC=${CL_WSVC:-com.tesla.CenterDisplay}    # writes
POLL=${CL_POLL:-0.5}              # seconds per tick (Close Trunk on Lock ticks every 500 ms too)
GONE=${CL_GONE:-10}               # ticks the key must be gone before a departure (5 s, as theirs)
BACK=${CL_BACK:-10}               # ticks the key must be back to cancel the timer (5 s, as theirs)
HOLD=${CL_HOLD:-1}                # seconds a request is held before it goes back to None
STEP=${CL_STEP:-0.5}              # seconds between reads while following a close or a lock
FOLLOW=${CL_FOLLOW:-40}           # STEPs a press gets to shut the frunk (40 x 0.5 s = 20 s)
LOCK_MAX=${CL_LOCK_MAX:-10}       # STEPs the car gets to report locked (5 s)
MAX_PRESSES=${CL_MAX_PRESSES:-2}  # presses per opening of the frunk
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

is_true() { case "$1" in true|True|1) return 0 ;; esac; return 1; }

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

# walkaway_applies: the car's own rule for walk-away locks (VehicleLinkUtils::
# enableWalkAwayLocks). GUI_locatedAtHomeHighPrecision reads <redacted> over D-Bus, so with
# "exclude home" on, it never locks.
walkaway_applies() {
    local m
    is_true "$(dv GUI_magicLockRequest)" || { log info "Walk-Away Door Lock is off"; return 1; }
    for m in GUI_carWashMode GUI_showroomMode GUI_transportMode; do
        if is_true "$(dv "$m")"; then log info "$m is on"; return 1; fi
    done
    if is_true "$(dv GUI_walkAwayLocksExcludeHome)"; then
        case "$(dv GUI_locatedAtHomeHighPrecision)" in
            false|False|0) ;;
            *) log info "walk-away locks exclude home, and home can't be ruled out"; return 1 ;;
        esac
    fi
    return 0
}

# close_frunk WHY: press the frunk release and follow it, up to MAX_PRESSES presses for this
# opening of the frunk. Succeeds once the frunk shows shut.
PRESSES=0
close_frunk() {
    local i doors
    while [ "$PRESSES" -lt "$MAX_PRESSES" ]; do
        PRESSES=$((PRESSES + 1))
        log info "$1: sending the frunk open again (press $PRESSES)"
        press GUI_frontTrunkRequest Pressed || return 1
        i=0
        while [ "$i" -lt "$FOLLOW" ]; do
            i=$((i + 1))
            if doors=$(dv VAPI_doorState) && ! frunk_open "$doors"; then
                log info "frunk shut"
                return 0
            fi
            sleep "$STEP"
        done
    done
    log warn "the frunk is still open after $MAX_PRESSES presses: given up (a stock frunk can't close)"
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

# The car locked with the frunk open.
on_lock() {
    local doors
    if driving; then log info "locked in a driving gear: frunk left alone"; return 0; fi
    if ! doors=$(dv VAPI_doorState); then log warn "locked, but the door state is unreadable"; return 0; fi
    frunk_open "$doors" || return 0
    if [ "$PRESSES" -ge "$MAX_PRESSES" ]; then log info "locked: this open frunk had its presses"; return 0; fi
    close_frunk "locked (doors='$doors')"
}

# The key has been gone long enough while unlocked with the frunk open.
on_departure() {
    local doors
    if driving; then log info "key gone in a driving gear: nothing"; return 0; fi
    if is_true "$(dv VAPI_driverPresent)"; then log info "key gone, but someone is in the driver's seat: nothing"; return 0; fi
    if is_true "$(dv GUI_carWashMode)"; then log info "key gone in car wash mode: nothing"; return 0; fi
    if ! doors=$(dv VAPI_doorState); then log warn "key gone, but the door state is unreadable"; return 0; fi
    if side_open "$doors"; then log info "key gone with a door open (doors='$doors'): nothing"; return 0; fi
    frunk_open "$doors" || return 0
    if [ "$PRESSES" -ge "$MAX_PRESSES" ]; then log info "key gone: this open frunk had its presses"; return 0; fi
    close_frunk "key gone long enough (doors='$doors')" || return 0
    if [ "$(locked)" = 1 ]; then log info "the car locked by itself"; return 0; fi
    doors=$(dv VAPI_doorState) || return 0
    if trunk_open "$doors" || side_open "$doors"; then
        log info "frunk shut, but something else is open (doors='$doors'): not locking"
        return 0
    fi
    walkaway_applies || { log info "frunk shut: not locking"; return 0; }
    log info "frunk shut: locking"
    lock_car
}

# departure_tick: one tick while unlocked with the frunk open.
GONE_AT='' BACK_FOR=0 DEPARTED=''
departure_tick() {
    local key
    key=$(dv VAPI_keyfobPresent) || return 0
    if is_true "$key"; then
        if [ -n "$GONE_AT" ] || [ -n "$DEPARTED" ]; then
            BACK_FOR=$((BACK_FOR + 1))
            if [ "$BACK_FOR" -ge "$BACK" ]; then
                [ -n "$GONE_AT" ] && log info "key back: departure timer stopped"
                GONE_AT='' DEPARTED='' BACK_FOR=0
            fi
        fi
        return 0
    fi
    BACK_FOR=0
    [ -z "$DEPARTED" ] || return 0
    if [ -z "$GONE_AT" ]; then
        GONE_AT=$TICK
        log info "key gone with the frunk open: departure timer started"
        return 0
    fi
    [ $((TICK - GONE_AT)) -ge "$GONE" ] || return 0
    GONE_AT='' DEPARTED=1
    on_departure
}

# enabled: the package's own switch, the bool setting "enabled" (default on). CoilShift keeps
# one file per setting in $CSDK_SETTINGS; no file means the default. A builtin read, no process,
# so it is checked on every tick and a change takes effect within POLL seconds.
enabled() {
    local v=''
    if [ -n "${CSDK_SETTINGS:-}" ] && [ -f "$CSDK_SETTINGS/enabled" ]; then
        { read -r v < "$CSDK_SETTINGS/enabled"; } 2>/dev/null
    fi
    case "$v" in false|False|FALSE|0|off|no) return 1 ;; esac
    return 0
}

# status STATE REASON: the line CoilShift shows under the package.
status() { csdk_api PUT /status "{\"state\":\"$1\",\"reason\":$(csdk_json_string "$2")}" >/dev/null 2>&1 || true; }

trap 'log info "stopped"; exit 0' TERM INT HUP
log info "close-frunk-on-lock active"

was='' TICK=0 on=''
while :; do
    TICK=$((TICK + 1))
    if enabled; then cur=1; else cur=0; fi
    if [ "$cur" != "$on" ]; then
        on=$cur
        if [ "$on" = 1 ]; then
            status ok "Watching for lock and departure."
            log info "switched on"
        else
            status ok "Switched off in the settings: does nothing."
            log info "switched off"
            PRESSES=0 GONE_AT='' BACK_FOR=0 DEPARTED=''
        fi
    fi
    now=$(locked)
    # The lock state is tracked while off too, so switching on never acts on an old lock.
    if [ -n "$now" ]; then
        [ "$on" = 1 ] && [ "$was" = 0 ] && [ "$now" = 1 ] && on_lock
        was=$now
    fi
    if [ "$on" = 1 ] && doors=$(dv VAPI_doorState); then
        if frunk_open "$doors"; then
            [ "$now" = 0 ] && departure_tick
        else
            PRESSES=0 GONE_AT='' BACK_FOR=0 DEPARTED=''   # the frunk is shut: a new opening starts fresh
        fi
    fi
    sleep "$POLL"
done
