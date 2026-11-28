#!/bin/bash
# Behaviour test for the close-on-lock service: runs bin/cs-closeonlock.sh against a fake gdbus
# whose DataValues are files, changes the car's state and checks which requests the service
# sends. The fake can also play the car: with sim_close a trunk Close clears the trunk bit, and
# with sim_lock a Lock locks the car, but only while the trunk is shut (the car refuses a lock
# with the trunk open). Bash 3.2 safe, like the car. Usage: close-on-lock/test/run.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
pkg="$here/../coilshift/io.github.ivan-prodanov.close-on-lock"
work=$(mktemp -d "${TMPDIR:-/tmp}/closeonlock.XXXXXX")
state="$work/dv"; mkdir -p "$state"
fails=0 svc=''
cleanup() { [ -n "$svc" ] && kill "$svc" 2>/dev/null; rm -rf "$work"; }
trap cleanup EXIT

# The fake gdbus: "call ... --method com.tesla.LocalDataValue.<M> NAME [VALUE]".
cat > "$work/gdbus" <<'EOF'
#!/bin/bash
m='' name='' value=''
while [ $# -gt 0 ]; do
    case "$1" in
        --method) m=${2##*.}; name=$3; value=${4-}; break ;;
        *) shift ;;
    esac
done
case "$m" in
    DataGetValueRequest)
        if [ -f "$DV/$name" ] && [ "$(cat "$DV/$name")" != INVALID ]; then
            printf "(true, '%s')\n" "$(cat "$DV/$name")"
        else
            printf "(false, '')\n"
        fi ;;
    DataSetValueRequest)
        printf '%s %s\n' "$name" "$value" >> "$DV/sets"
        v=${value#<\'}; v=${v%\'>}
        printf '%s' "$v" > "$DV/$name"
        doors=$(cat "$DV/VAPI_doorState" 2>/dev/null)
        if [ "$name $v" = "GUI_rearTrunkRequest Close" ] && [ -f "$DV/sim_close" ]; then
            printf '%s' $(( doors & ~32 )) > "$DV/VAPI_doorState"
        fi
        if [ "$name $v" = "GUI_lockRequest Lock" ] && [ -f "$DV/sim_lock" ] && [ $(( doors & 32 )) -eq 0 ]; then
            printf true > "$DV/VAPI_isLocked"
        fi
        printf '(true,)\n' ;;
    *) exit 1 ;;
esac
EOF
chmod 755 "$work/gdbus"

set_dv() { printf '%s' "$2" > "$state/$1"; }
settle() { sleep 0.4; }
long() { sleep 1.5; }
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
lock_cycle() { set_dv VAPI_isLocked false; settle; set_dv VAPI_isLocked true; settle; }
# arm: unlocked, only the trunk open, idle attempt signals; wait for the baseline, drop sets.
arm() {
    set_dv VAPI_isLocked false; set_dv VAPI_doorState "${1:-32}"; set_dv VAPI_shiftState P
    set_dv GUI_lockRequest None; set_dv VAPI_lockRejected false; set_dv VAPI_lockIndication INVALID
    set_dv VAPI_lockRequestType ActiveRemoteUnlock
    settle; : > "$state/sets"
}

frunk="GUI_frontTrunkRequest <'Pressed'>
GUI_frontTrunkRequest <'None'>"
both="GUI_frontTrunkRequest <'Pressed'>
GUI_rearTrunkRequest <'Close'>
GUI_frontTrunkRequest <'None'>
GUI_rearTrunkRequest <'None'>"
trunk="GUI_rearTrunkRequest <'Close'>
GUI_rearTrunkRequest <'None'>"
close_lock="$trunk
GUI_lockRequest <'Lock'>
GUI_lockRequest <'None'>"

set_dv VAPI_isLocked true; set_dv VAPI_doorState 16; set_dv VAPI_shiftState P
DV="$state" CSDK_PACKAGE_DIR="$pkg" CSDK_API_SOCKET="$work/no.sock" CSDK_TOKEN=x \
    CL_GDBUS="$work/gdbus" CL_POLL=0.05 CL_HOLD=0.1 CL_SETTLE=0.2 CL_CLOSE_TICKS=20 \
    bash "$pkg/bin/cs-closeonlock.sh" &
svc=$!
settle
check "starting up already locked sends nothing" ""

echo "-- on lock"
lock_cycle;                                   check "lock, frunk open: frunk re-sent" "$frunk"
set_dv VAPI_doorState 48; lock_cycle;         check "lock with both open (a car that allows it): both" "$both"
set_dv VAPI_doorState 0;  lock_cycle;         check "lock, all shut: nothing" ""
set_dv VAPI_doorState 16; set_dv VAPI_shiftState D; lock_cycle
                                              check "lock in D (drive-away): nothing" ""
set_dv VAPI_shiftState INVALID; lock_cycle;   check "lock, gear unreadable: frunk re-sent" "$frunk"
set_dv VAPI_shiftState P
set_dv VAPI_doorState TrunkFront; lock_cycle; check "door state as names: frunk" "$frunk"
set_dv VAPI_doorState 0x10; lock_cycle;       check "door state as hex: frunk" "$frunk"
set_dv VAPI_doorState 016; lock_cycle;        check "leading zero is decimal: frunk" "$frunk"
set_dv VAPI_doorState INVALID; lock_cycle;    check "door state unreadable: nothing" ""
set_dv VAPI_doorState 16
set_dv VAPI_isLocked INVALID; settle; set_dv VAPI_isLocked true; settle
                                              check "locked -> unreadable -> locked: nothing" ""

echo "-- refused lock with the trunk open"
touch "$state/sim_close" "$state/sim_lock"
arm; set_dv GUI_lockRequest Lock; long;       check "touchscreen lock: trunk closed, then locked" "$close_lock"
                                              check_locked "  ...and the car is locked" true
arm; set_dv VAPI_lockRejected true; long;     check "lock rejected flag: close, then lock" "$close_lock"
arm; set_dv VAPI_lockIndication 3; long;      check "lock indication 3: close, then lock" "$close_lock"
arm; set_dv VAPI_lockIndication 1; long;      check "lock indication 1, still unlocked: close, then lock" "$close_lock"
arm; set_dv VAPI_lockRequestType ActiveNFCLock; long
                                              check "lock request type key card: close, then lock" "$close_lock"
arm; set_dv VAPI_lockRequestType 14; long;    check "lock request type as number (14 app): close, then lock" "$close_lock"
arm 48; set_dv VAPI_lockRejected true; long
f_and_t="$close_lock
$frunk"
                                              check "frunk and trunk open: trunk closed, locked, then frunk re-sent" "$f_and_t"
arm; set_dv VAPI_lockRequestType ActiveNFCUnlock; long
                                              check "an unlock request type: nothing" ""
arm; set_dv VAPI_lockIndication 2; long;      check "unlock indication: nothing" ""
arm; set_dv VAPI_lockRejected true; set_dv VAPI_isLocked true; long
                                              check "attempt, but the car locked after all: trunk closed on the lock" "$trunk"
arm 33; set_dv VAPI_lockRejected true; long;  check "a side door open: nothing" ""
arm; set_dv VAPI_shiftState D; set_dv VAPI_lockRejected true; long
                                              check "in D: nothing" ""
rm -f "$state/sim_close"
arm; set_dv VAPI_lockRejected true; sleep 2.5
                                              check "trunk never latches: close sent, no lock" "$trunk"
                                              check_locked "  ...and the car stays unlocked" false
touch "$state/sim_close"; rm -f "$state/sim_lock"
arm; set_dv VAPI_lockRejected true; long;     check "the car refuses our lock too: one try" "$close_lock"
set_dv VAPI_doorState 32; long;               check "  ...trunk reopened: our own lock request does not re-trigger" ""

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
