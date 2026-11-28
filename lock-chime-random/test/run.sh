#!/bin/bash
# lock-chime-random/test/run.sh: the package status, on fakes (bash 3.2, like the car).
#
#   1. lr_status: what it says for each Lock Sound choice and folder state;
#   2. the service: the status follows a USB stick mounted after the service started, and a
#      Lock Sound change, with no lock in between (up to 1.1.2 it was only re-checked at start
#      and after a lock read the file, so a stick mounted late stayed "not mounted" for good
#      while Lock Sound was anything but USB).
#
# Everything runs under CSDK_FAKE_ROOT on a copy of the package whose lib/csdk.sh records the
# status instead of calling the car API. gdbus and inotifywait are fakes; the only signal sent is
# TERM to the service this script started.
set -u

here=$(cd "$(dirname "$0")" && pwd)
PKG_SRC=$(cd "$here/../coilshift/io.github.ivan-prodanov.lock-chime-random" && pwd)
fails=0
ok()  { echo "ok   $*"; }
bad() { echo "FAIL $*"; fails=$((fails + 1)); }
work=$(mktemp -d "${TMPDIR:-/tmp}/lock-chime-test.XXXXXX")
SVC=''
cleanup() { [ -n "$SVC" ] && kill "$SVC" 2>/dev/null; rm -rf "$work"; }
trap cleanup EXIT

# The package, with a csdk.sh that writes each PUT /status body to $work/status.
pkg=$work/pkg
cp -R "$PKG_SRC" "$pkg"
cat > "$pkg/lib/csdk.sh" <<'EOF'
csdk_api() { [ "$1 $2" = "PUT /status" ] && printf '%s\n' "$3" > "$CSDK_STATE/../status"; return 0; }
csdk_log() { return 0; }
csdk_json_string() { local t=$1; t=${t//\\/\\\\}; t=${t//\"/\\\"}; printf '"%s"' "$t"; }
EOF

# Fakes: gdbus answers GUI_pesLock from $work/peslock ("fail" = unreadable); inotifywait idles.
mkdir -p "$work/bin"
cat > "$work/bin/gdbus" <<'EOF'
#!/bin/bash
v=$(cat "$FAKE_PESLOCK" 2>/dev/null)
[ "$v" = fail ] && exit 1
case "$*" in *GUI_pesLock*) printf "(true, '%s')\n" "$v" ;; *) printf "(false, '')\n" ;; esac
EOF
cat > "$work/bin/inotifywait" <<'EOF'
#!/bin/bash
exec sleep 100000
EOF
chmod +x "$work/bin/gdbus" "$work/bin/inotifywait"

root=$work/root
mkdir -p "$root/home/tesla/.Tesla/data" "$root/mnt/media" "$work/state" "$work/settings"
export CSDK_FAKE_ROOT=$root CSDK_PACKAGE_DIR=$pkg CSDK_STATE=$work/state CSDK_SETTINGS=$work/settings
export LCR_GDBUS=$work/bin/gdbus FAKE_PESLOCK=$work/peslock PATH="$work/bin:$PATH"
TARGET=$root/home/tesla/.Tesla/data/LockChime.wav
STATUS=$work/status

# wav FILE: a 4-sample WAV, mono, 48 kHz, 16-bit.
wav() {
    printf 'RIFF\050\000\000\000WAVEfmt \020\000\000\000\001\000\001\000\200\273\000\000\000\167\001\000\002\000\020\000data\004\000\000\000\000\000\000\000' > "$1"
}
mount_stick() { mkdir -p "$root/mnt/media/usb-sda3/LockChime"; wav "$root/mnt/media/usb-sda3/LockChime/a.wav"; }
unmount_stick() { rm -rf "$root/mnt/media/usb-sda3"; }
status() { cat "$STATUS" 2>/dev/null; }
# expect NAME PATTERN: the last status matches the shell PATTERN.
expect() {
    case "$(status)" in $2) ok "$1" ;; *) bad "$1: got $(status)" ;; esac
}

# ---- 1. lr_status ----
. "$pkg/lib/csdk.sh"
. "$pkg/lib/lockrand.sh"

wav "$TARGET"
mount_stick
echo USBLock > "$work/peslock"
lr_status; expect "USB lock sound, folder with a clip: ready" '*"ok"*"Ready: 1 clip(s)'*

echo ClownHorn > "$work/peslock"
lr_status; expect "another Lock Sound: says to choose USB" '*"degraded"*Choose USB in Toybox > Boombox > Lock Sound'*
case "$(status)" in *"isn't on any USB partition"*) bad "another Lock Sound: blames the USB stick" ;; esac

echo Random > "$work/peslock"
lr_status; expect "Random (never picks USB): says to choose USB" '*"degraded"*Choose USB'*

echo fail > "$work/peslock"
lr_status; expect "Lock Sound unreadable: falls back to the folder check" '*"ok"*"Ready: 1 clip(s)'*

echo USBLock > "$work/peslock"
unmount_stick
lr_status; expect "USB lock sound, no stick: folder not mounted" "*\"degraded\"*isn't on any USB partition*"

rm -f "$TARGET"
lr_status; expect "no LockChime.wav yet: first turn on a USB lock sound" '*"degraded"*"First turn on a USB lock sound'*

# ---- 2. the service ----
wav "$TARGET"
unmount_stick
echo USBLock > "$work/peslock"
rm -f "$STATUS"
LCR_STATUS_EVERY=1 /bin/bash "$pkg/bin/cs-lockrand.sh" > "$work/svc.log" 2>&1 &
SVC=$!

# wait_for NAME PATTERN: up to 8 s for the status to match.
wait_for() {
    local i
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do
        case "$(status)" in $2) ok "$1"; return 0 ;; esac
        sleep 0.5
    done
    bad "$1: got $(status)"
}
wait_for "service start, no stick: folder not mounted" "*\"degraded\"*isn't on any USB partition*"
mount_stick
wait_for "stick mounted later, no lock: ready" '*"ok"*"Ready: 1 clip(s)'*
echo ClownHorn > "$work/peslock"
wait_for "Lock Sound changed, no lock: says to choose USB" '*"degraded"*Choose USB'*
echo USBLock > "$work/peslock"
wait_for "Lock Sound back to USB, no lock: ready" '*"ok"*"Ready: 1 clip(s)'*

kill "$SVC" 2>/dev/null; wait "$SVC" 2>/dev/null; SVC=''

echo
if [ "$fails" -eq 0 ]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
