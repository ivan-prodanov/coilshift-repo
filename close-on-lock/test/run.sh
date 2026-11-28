#!/bin/bash
# Behaviour test for the close-on-lock service: runs bin/cs-closeonlock.sh against a fake gdbus
# that plays the car, changes the car's state and checks which requests the service sends.
#
# The fake car:
#   - DataValues are files in $DV. A read must go to com.tesla.VehicleService and a write to
#     com.tesla.CenterDisplay; anything else is recorded as WRONG-DEST and fails the check.
#   - VAPI_doorState is DoorType names, empty when everything is shut (as on the real car).
#   - A trunk Close loads $DV/lg_plan, one liftgate state per line. Each read of
#     VAPI_trunkLiftgateState takes the next one, and "Closed" removes TrunkRear from the door
#     state. With no plan the liftgate stays as it is.
#   - With $DV/sim_lock, a Lock locks the car, but only with the trunk shut.
#   - Lock attempts are pulses: a value that goes back to None / <invalid> shortly after.
# Bash 3.2 safe, like the car. Usage: close-on-lock/test/run.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
pkg="$here/../coilshift/io.github.ivan-prodanov.close-on-lock"
work=$(mktemp -d "${TMPDIR:-/tmp}/closeonlock.XXXXXX")
state="$work/dv"; mkdir -p "$state"
fails=0 svc=''
cleanup() { [ -n "$svc" ] && kill "$svc" 2>/dev/null; rm -rf "$work"; }
trap cleanup EXIT

cat > "$work/gdbus" <<'EOF'
#!/bin/bash
m='' name='' value='' dest=''
while [ $# -gt 0 ]; do
    case "$1" in
        --dest) dest=$2; shift 2 ;;
        --method) m=${2##*.}; name=$3; value=${4-}; break ;;
        *) shift ;;
    esac
done
case "$m" in
    DataGetValueRequest)
        [ "$dest" = com.tesla.VehicleService ] || echo "WRONG-DEST read $name $dest" >> "$DV/sets"
        if [ "$name" = VAPI_trunkLiftgateState ] && [ -s "$DV/lg_queue" ]; then
            next=$(head -n 1 "$DV/lg_queue"); tail -n +2 "$DV/lg_queue" > "$DV/lg_queue.t"; mv "$DV/lg_queue.t" "$DV/lg_queue"
            printf '%s' "$next" > "$DV/VAPI_trunkLiftgateState"
            if [ "$next" = Closed ]; then
                d=$(cat "$DV/VAPI_doorState"); printf '%s' "${d//TrunkRear/}" > "$DV/VAPI_doorState"
            fi
        fi
        if [ -f "$DV/$name" ] && [ "$(cat "$DV/$name")" != INVALID ]; then
            printf "(true, '%s')\n" "$(cat "$DV/$name")"
        else
            printf "(false, '')\n"
        fi ;;
    DataSetValueRequest)
        [ "$dest" = com.tesla.CenterDisplay ] || echo "WRONG-DEST write $name $dest" >> "$DV/sets"
        printf '%s %s\n' "$name" "$value" >> "$DV/sets"
        v=${value#<\'}; v=${v%\'>}
        if [ "$name $v" = "GUI_rearTrunkRequest Close" ] && [ -f "$DV/lg_plan" ]; then
            cp "$DV/lg_plan" "$DV/lg_queue"
        fi
        if [ "$name $v" = "GUI_lockRequest Lock" ] && [ -f "$DV/sim_lock" ]; then
            case "$(cat "$DV/VAPI_doorState")" in *TrunkRear*) ;; *) printf true > "$DV/VAPI_isLocked" ;; esac
        fi
        printf '(true,)\n' ;;
    *) exit 1 ;;
esac
EOF
chmod 755 "$work/gdbus"

set_dv() { printf '%s' "$2" > "$state/$1"; }
pulse() { set_dv "$1" "$2"; ( sleep "$3"; set_dv "$1" "$4" ) & }  # NAME VALUE SECONDS BACK-TO
settle() { sleep 0.4; }
long() { sleep 1.8; }
plan() { printf '%s\n' "$@" > "$state/lg_plan"; }
check() { # check NAME EXPECTED-SETS: compare the requests sent since the last check
    local got
    got=$(cat "$state/sets" 2>/dev/null)
    : > "$state/sets"
    if [ "$got" = "$2" ]; then
        echo "ok   $1"
    else
        echo "FAIL $1"; echo "  want: $(printf '%s' "$2" | tr '\n' '|')"; echo "  got:  $(printf '%s' "$got" | tr '\n' '|')"
        fails=$((fails + 1))
    fi
}
check_locked() { # check_locked NAME WANT
    if [ "$(cat "$state/VAPI_isLocked")" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1 (isLocked=$(cat "$state/VAPI_isLocked"))"; fails=$((fails + 1)); fi
}
check_log() { # check_log NAME TEXT: events.log has TEXT since the last check_log
    if grep -q -- "$2" "$work/events.log.new" 2>/dev/null; then echo "ok   $1"; else echo "FAIL $1 (no '$2' in events.log)"; fails=$((fails + 1)); fi
}
log_mark() { : > "$work/events.log.new"; tail -f -n 0 "$work/events.log" >> "$work/events.log.new" 2>/dev/null & TAILER=$!; }
log_stop() { sleep 0.1; kill "$TAILER" 2>/dev/null; wait "$TAILER" 2>/dev/null; }
lock_cycle() { set_dv VAPI_isLocked false; settle; set_dv VAPI_isLocked true; settle; }
# arm [DOORS]: unlocked, the trunk open (and DOORS), idle pulse signals, a liftgate that
# closes; wait for the baseline, drop the sets.
arm() {
    set_dv VAPI_isLocked false; set_dv VAPI_doorState "${1:-TrunkRear}"; set_dv VAPI_shiftState P
    set_dv VAPI_lockRejected '<invalid>'; set_dv VAPI_lockIndication '<invalid>'; set_dv VAPI_lockRequestType None
    set_dv VAPI_trunkLiftgateState EndOfTravel
    plan Closing Closing Closing LatchEntry LatchClosing Closed
    touch "$state/sim_lock"
    settle; : > "$state/sets"
}

frunk="GUI_frontTrunkRequest <'Pressed'>
GUI_frontTrunkRequest <'None'>"
trunk="GUI_rearTrunkRequest <'Close'>
GUI_rearTrunkRequest <'None'>"
close_lock="$trunk
GUI_lockRequest <'Lock'>
GUI_lockRequest <'None'>"

set_dv VAPI_isLocked true; set_dv VAPI_doorState TrunkFront; set_dv VAPI_shiftState P
DV="$state" CSDK_PACKAGE_DIR="$pkg" CSDK_API_SOCKET="$work/no.sock" CSDK_TOKEN=x \
    CL_GDBUS="$work/gdbus" CL_LOG="$work/events.log" CL_POLL=0.05 CL_FAST=0.02 CL_HOLD=0.1 \
    CL_SETTLE=0.2 CL_STEP=0.02 CL_CLOSE_MAX=100 CL_START_MAX=10 CL_STALL_MAX=6 CL_LOCK_MAX=20 \
    bash "$pkg/bin/cs-closeonlock.sh" &
svc=$!
settle
check "starting up already locked sends nothing" ""

echo "-- on lock (frunk)"
lock_cycle;                                   check "lock, frunk open: frunk re-sent" "$frunk"
set_dv VAPI_doorState '';  lock_cycle;        check "lock, all shut (empty door state): nothing" ""
set_dv VAPI_doorState TrunkFront; set_dv VAPI_shiftState D; lock_cycle
                                              check "lock in D (drive-away): nothing" ""
set_dv VAPI_shiftState INVALID; lock_cycle;   check "lock, gear unreadable: frunk re-sent" "$frunk"
set_dv VAPI_shiftState P
set_dv VAPI_doorState 16; lock_cycle;         check "door state as a number: frunk" "$frunk"
set_dv VAPI_doorState 0x10; lock_cycle;       check "door state as hex: frunk" "$frunk"
set_dv VAPI_doorState INVALID; lock_cycle;    check "door state unreadable: nothing" ""
set_dv VAPI_doorState TrunkFront
set_dv VAPI_isLocked INVALID; settle; set_dv VAPI_isLocked true; settle
                                              check "locked -> unreadable -> locked: nothing" ""

echo "-- refused lock with the trunk open"
log_mark
arm; pulse VAPI_lockRequestType ActiveRemoteLock 0.3 None; pulse VAPI_lockRejected true 0.3 '<invalid>'; long
log_stop
                                              check "first app lock (a pulse): trunk closed, then locked" "$close_lock"
                                              check_locked "  ...and the car is locked" true
                                              check_log "  ...events.log names the attempt" "lock attempt with the trunk open (VAPI_lockRequestType=ActiveRemoteLock"
arm; pulse VAPI_lockRequestType ActiveNFCLock 0.08 None; long
                                              check "a short pulse (80 ms), key card: close, then lock" "$close_lock"
arm; pulse VAPI_lockIndication 3 0.2 '<invalid>'; long
                                              check "lock indication 3: close, then lock" "$close_lock"
arm; pulse VAPI_lockRejected true 0.2 '<invalid>'; long
                                              check "lock rejected alone: close, then lock" "$close_lock"
arm 'TrunkFront|TrunkRear'; pulse VAPI_lockRequestType ActiveBLELock 0.2 None; long
f_and_t="$close_lock
$frunk"
                                              check "frunk and trunk open: trunk closed, locked, then frunk re-sent" "$f_and_t"
log_mark
arm; plan Closing Closing BackOff Opening EndOfTravel; pulse VAPI_lockRequestType ActiveRemoteLock 0.2 None; long
log_stop
                                              check "obstacle (liftgate reverses): close sent, no lock" "$trunk"
                                              check_locked "  ...and the car stays unlocked" false
                                              check_log "  ...events.log says it reversed" "reversed while closing (BackOff)"
plan Closing Closing LatchEntry LatchClosing Closed
pulse VAPI_lockRequestType ActiveRemoteLock 0.2 None; long
                                              check "  ...the next attempt closes and locks" "$close_lock"
log_mark
arm; rm -f "$state/lg_plan"; set_dv VAPI_trunkLiftgateState Off; pulse VAPI_lockRequestType ActiveRemoteLock 0.2 None; long
log_stop
                                              check "liftgate never starts: close sent, no lock" "$trunk"
                                              check_log "  ...events.log says it did not start" "did not start closing (Off)"
log_mark
arm; plan Closing Closing Off Off Off Off Off Off Off Off Off Off; pulse VAPI_lockRequestType ActiveRemoteLock 0.2 None; long
log_stop
                                              check "liftgate stops halfway: close sent, no lock" "$trunk"
                                              check_log "  ...events.log says it stopped" "stopped while closing (Off)"
log_mark
arm; rm -f "$state/sim_lock"; pulse VAPI_lockRequestType ActiveRemoteLock 0.2 None; long
log_stop
                                              check "the car refuses our lock: one try" "$close_lock"
                                              check_log "  ...events.log says it did not lock" "did not report locked"
set_dv VAPI_doorState TrunkRear; long;        check "  ...trunk reopened: our own lock does not re-trigger" ""
arm; pulse VAPI_lockRequestType ActiveRemoteUnlock 0.2 None; pulse VAPI_lockIndication 2 0.2 '<invalid>'; long
                                              check "unlock signals: nothing" ""
arm 'DriverFront|TrunkRear'; pulse VAPI_lockRejected true 0.2 '<invalid>'; long
                                              check "a side door open: nothing" ""
arm; set_dv VAPI_shiftState D; pulse VAPI_lockRejected true 0.2 '<invalid>'; long
                                              check "in D: nothing" ""
set_dv VAPI_shiftState P
arm; pulse VAPI_lockRequestType ActiveRemoteLock 0.2 None; set_dv VAPI_isLocked true; long
                                              check "attempt, but the car locked after all: trunk closed on the lock" "$trunk"

kill -TERM "$svc"
i=0; while kill -0 "$svc" 2>/dev/null && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
if kill -0 "$svc" 2>/dev/null; then
    echo "FAIL TERM stops the service"; fails=$((fails + 1))
else
    wait "$svc"; rc=$?; svc=''
    if [ "$rc" -eq 0 ]; then echo "ok   TERM stops the service (exit 0)"; else echo "FAIL TERM exit $rc"; fails=$((fails + 1)); fi
fi

[ "$fails" -eq 0 ] && echo "all passed" || echo "$fails failed"
exit "$fails"
