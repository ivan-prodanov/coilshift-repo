#!/bin/bash
# Behaviour test for the close-frunk-on-lock service: runs bin/cs-closeonlock.sh against a fake
# gdbus that plays the car, changes the car's state and checks which requests the service sends.
#
# The fake car:
#   - DataValues are files in $DV. A read must go to com.tesla.VehicleService and a write to
#     com.tesla.CenterDisplay; anything else is recorded as WRONG-DEST and fails the check.
#   - VAPI_doorState is DoorType names, empty when everything is shut (as on the real car).
#   - With $DV/sim_frunk (an aftermarket power frunk), a frunk press removes TrunkFront from the
#     door state. Without it (a stock frunk), the frunk stays open.
#   - With $DV/sim_lock, a Lock locks the car, but only with the trunk and side doors shut.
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
        if [ -f "$DV/$name" ] && [ "$(cat "$DV/$name")" != INVALID ]; then
            printf "(true, '%s')\n" "$(cat "$DV/$name")"
        else
            printf "(false, '')\n"
        fi ;;
    DataSetValueRequest)
        [ "$dest" = com.tesla.CenterDisplay ] || echo "WRONG-DEST write $name $dest" >> "$DV/sets"
        printf '%s %s\n' "$name" "$value" >> "$DV/sets"
        v=${value#<\'}; v=${v%\'>}
        doors=$(cat "$DV/VAPI_doorState")
        if [ "$name $v" = "GUI_frontTrunkRequest Pressed" ] && [ -f "$DV/sim_frunk" ]; then
            case "$doors" in
                *[!0-9]*|'') d=${doors//TrunkFront/}; d=${d#|}; d=${d%|} ;;
                *) d=$(( doors & ~16 )) ;;
            esac
            printf '%s' "$d" > "$DV/VAPI_doorState"
        fi
        if [ "$name $v" = "GUI_lockRequest Lock" ] && [ -f "$DV/sim_lock" ]; then
            case "$doors" in *TrunkRear*|*Driver*|*Passenger*) ;; *) printf true > "$DV/VAPI_isLocked" ;; esac
        fi
        printf '(true,)\n' ;;
    *) exit 1 ;;
esac
EOF
chmod 755 "$work/gdbus"

set_dv() { printf '%s' "$2" > "$state/$1"; }
settle() { sleep 0.4; }
long() { sleep 1.2; }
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
check_log() { # check_log NAME TEXT: events.log has TEXT
    if grep -q -- "$2" "$work/events.log" 2>/dev/null; then echo "ok   $1"; else echo "FAIL $1 (no '$2' in events.log)"; fails=$((fails + 1)); fi
}
lock_cycle() { set_dv VAPI_isLocked false; settle; set_dv VAPI_isLocked true; long; }
# parked [DOORS]: unlocked in Park, everything shut for a moment (so the service starts a fresh
# opening of the frunk), then the frunk (and DOORS) open, the key present, nobody in the
# driver's seat, walk-away lock on, a power frunk; wait, drop the sets.
parked() {
    set_dv VAPI_isLocked false; set_dv VAPI_doorState ''; set_dv VAPI_keyfobPresent true; sleep 0.2
    set_dv VAPI_doorState "${1:-TrunkFront}"; set_dv VAPI_shiftState P
    set_dv VAPI_keyfobPresent true; set_dv VAPI_driverPresent false
    set_dv GUI_magicLockRequest true; set_dv GUI_walkAwayLocksExcludeHome false
    set_dv GUI_locatedAtHomeHighPrecision '<redacted>'
    set_dv GUI_carWashMode false; set_dv GUI_showroomMode false; set_dv GUI_transportMode false
    touch "$state/sim_frunk" "$state/sim_lock"
    settle; : > "$state/sets"
}
walk_away() { set_dv VAPI_keyfobPresent false; long; }

press1="GUI_frontTrunkRequest <'Pressed'>
GUI_frontTrunkRequest <'None'>"
press2="$press1
$press1"
press_lock="$press1
GUI_lockRequest <'Lock'>
GUI_lockRequest <'None'>"

set_dv VAPI_isLocked true; set_dv VAPI_doorState TrunkFront; set_dv VAPI_shiftState P
set_dv VAPI_keyfobPresent true; touch "$state/sim_frunk"
settings="$work/settings"; mkdir -p "$settings"   # no "enabled" file yet: the default, on
switch() { printf '%s' "$1" > "$settings/enabled"; settle; }
DV="$state" CSDK_PACKAGE_DIR="$pkg" CSDK_API_SOCKET="$work/no.sock" CSDK_TOKEN=x CSDK_SETTINGS="$settings" \
    CL_GDBUS="$work/gdbus" CL_LOG="$work/events.log" CL_POLL=0.05 CL_GONE=4 CL_BACK=3 \
    CL_HOLD=0.05 CL_STEP=0.02 CL_FOLLOW=10 CL_LOCK_MAX=10 \
    bash "$pkg/bin/cs-closeonlock.sh" &
svc=$!
settle
check "starting up already locked, frunk open: nothing" ""

echo "-- on lock"
lock_cycle;                                     check "lock, frunk open (power frunk): one press" "$press1"
set_dv VAPI_doorState '';  lock_cycle;          check "lock, all shut (empty door state): nothing" ""
set_dv VAPI_doorState TrunkFront; set_dv VAPI_shiftState D; lock_cycle
                                                check "lock in D (drive-away): nothing" ""
set_dv VAPI_shiftState P
set_dv VAPI_doorState 'TrunkFront|TrunkRear'; lock_cycle
                                                check "lock, frunk and trunk open: frunk only" "$press1"
rm -f "$state/sim_frunk"; set_dv VAPI_doorState TrunkFront; lock_cycle
                                                check "lock, stock frunk: two presses, then given up" "$press2"
check_log "  ...events.log says given up" "given up"
lock_cycle;                                     check "  ...still open, locked again: no more presses" ""
set_dv VAPI_doorState ''; settle; set_dv VAPI_doorState TrunkFront; touch "$state/sim_frunk"; lock_cycle
                                                check "  ...shut and reopened: presses again" "$press1"
set_dv VAPI_doorState 16; lock_cycle;           check "door state as a number: press" "$press1"

echo "-- departure (key walks away from the unlocked car)"
parked; walk_away;                              check "key gone, frunk open: press, then lock" "$press_lock"
check_locked "  ...and the car is locked" true
check_log "  ...events.log has the timer" "departure timer started"
parked; set_dv VAPI_keyfobPresent false; sleep 0.1; set_dv VAPI_keyfobPresent true; sleep 0.06; set_dv VAPI_keyfobPresent false; long
                                                check "key back for one tick: ridden out, still departs" "$press_lock"
parked; set_dv VAPI_keyfobPresent false; sleep 0.1; set_dv VAPI_keyfobPresent true; long
                                                check "key back for good before the timer: nothing" ""
walk_away;                                      check "  ...then gone again: departs" "$press_lock"
parked; set_dv VAPI_driverPresent true; walk_away
                                                check "someone in the driver's seat: nothing" ""
parked 'TrunkFront|TrunkRear'; walk_away;       check "trunk open too: frunk closed, no lock (Close Trunk on Lock's part)" "$press1"
check_locked "  ...and the car stays unlocked" false
parked; set_dv GUI_magicLockRequest false; walk_away
                                                check "Walk-Away Door Lock off: frunk closed, no lock" "$press1"
parked; set_dv GUI_walkAwayLocksExcludeHome true; walk_away
                                                check "exclude home on, home unreadable: frunk closed, no lock" "$press1"
parked 'TrunkFront|DriverFront'; walk_away;     check "a side door open: nothing" ""
parked; set_dv GUI_carWashMode true; walk_away; check "car wash mode: nothing" ""
parked; set_dv VAPI_shiftState D; walk_away;    check "in D: nothing" ""
parked; long;                                   check "key stays: nothing" ""
parked; rm -f "$state/sim_frunk"; walk_away;    check "stock frunk: two presses, given up, no lock" "$press2"
check_locked "  ...and the car stays unlocked" false
parked; set_dv VAPI_keyfobPresent INVALID; long; check "key presence unreadable: nothing" ""

echo "-- the switch (setting \"enabled\")"
switch false
check_log "switched off is logged" "switched off"
set_dv VAPI_doorState TrunkFront; lock_cycle;   check "off: lock with the frunk open does nothing" ""
parked; walk_away;                              check "off: walking away does nothing" ""
set_dv VAPI_isLocked true; set_dv VAPI_doorState TrunkFront; settle
switch true
check_log "switched on is logged" "switched on"
settle;                                         check "on again: a lock that happened while off does not count" ""
lock_cycle;                                     check "on again: the next lock presses" "$press1"
rm -f "$settings/enabled"; set_dv VAPI_doorState TrunkFront; lock_cycle
                                                check "no settings file: the default, on" "$press1"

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
