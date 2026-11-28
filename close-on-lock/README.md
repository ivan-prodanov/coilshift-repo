# close-on-lock

**Close the frunk and trunk when you lock the car**, if they were left open.

- **Frunk open:** when the car locks, it gets the frunk's *open* command again. An aftermarket
  power frunk takes a second release as "close". A stock frunk is already open, so nothing happens.
- **Trunk open:** this car **refuses to lock** while the trunk is open. A lock attempt it refuses
  for that reason closes the trunk. Once the trunk is shut, the package locks the car. If the
  trunk doesn't shut (it reverses on an obstacle, stops or never starts), nothing more happens and
  the car stays unlocked. The next lock attempt tries again. This needs a power liftgate.

It's meant for every way of locking: the app, the key card, the phone key, the touchscreen, walking
away. Nothing is touched while the car is in R, N or D, or, for the trunk, while a side door is
open.

**Status:**
- **1.0.1, car-verified 2026-11-28:** the frunk closes on lock (the owner's car, aftermarket power
  frunk).
- **1.0.2, car-tested 2026-11-28, did not work for the trunk:**
  - The first app lock was missed. The lock-attempt signals are short pulses that read `None` or
    `<invalid>` in between, and 1.0.2 read them only about every 0.8 s, through the slow
    touchscreen process.
  - The second attempt closed the trunk but never locked. With everything shut, `VAPI_doorState`
    reads as an empty string, which 1.0.2 took for "unreadable".
- **1.0.3:** reads from the vehicle process (7 ms per read instead of 66 ms) and samples the
  attempt signals every 0.1 s while armed. It follows the liftgate as it closes, fixes the
  empty-door-state bug and keeps a plain log (below). Tested off the car only.
- Read from the 2026.38.6 dump (Model 3/Y build). S/X are assumed to work the same.

**1.0.1 history:** adds an apply hook that only records the version. The car's CoilShift refused
1.0.0: "does not expand: package … has no apply hook and no byte rules, the only things SDK 1.0
runs". SDK 1.0 on the car only expands a package that has an apply hook or byte rules, even when it
also has a service. `csdk lint --strict` and `csdk test` both passed 1.0.0, so `tools/build.sh`
now fails any package that has neither.

## Install

Install **Close frunk & trunk on lock** in CoilShift. There are no settings. The status line under
it says `Watching for lock.` once the service runs.

## How it works

A CoilShift service, `bin/cs-closeonlock.sh`, polls, because the car API sends no lock event and
none of these values has a D-Bus change signal:

- **Reads** go to the vehicle process, `com.tesla.VehicleService`, which decodes these values from
  CAN. It answers in about 7 ms; the touchscreen process (`com.tesla.CenterDisplay`) takes about
  66 ms per read (car-measured).
- **Writes** go to the touchscreen process. It owns the `GUI_` requests and passes them to the
  vehicle process for the CAN bus, exactly like a tap. This is car-verified for the trunk Close
  and the frunk.
- **Every request goes back to `None`** a second later, so the next one is a fresh press. The SDK's
  `PUT /v1/dv` is not used: it skips a value the car already shows and keeps a ledger entry.

**`VAPI_doorState`** reads as `DoorType` names and is **empty when everything is shut**
(car-checked). A decimal or hex bitmask (1/2/4/8 side doors, 16 `TrunkFront`, 32 `TrunkRear`) is
handled too.

### Idle: every 0.5 s

The service reads `VAPI_isLocked`. While the car is unlocked it also reads `VAPI_doorState`.

**On a lock** (unlocked → locked; starting up or waking up already locked does nothing): unless
the gear reads R, N or D, an open frunk gets `GUI_frontTrunkRequest=Pressed`, the touchscreen's own
"open frunk". It goes first because the touchscreen stops offering frunk control once the alarm
arms. An open trunk on a car that did lock gets `GUI_rearTrunkRequest=Close`. A gear that can't be
read right after the driver has left still counts as parked.

### Armed: unlocked with the trunk open, every 0.1 s

The three lock-attempt signals from the security controller are read. Each is a pulse that reads
`None` or `<invalid>` between events, so only a change counts:

| Signal | Counts when it changes to |
|---|---|
| `VAPI_lockRequestType` (source of a lock request) | a `…Lock` type: app, key card, phone key, touchscreen, walk-away (or 4, 9, 12, 14, 16, 18) |
| `VAPI_lockRejected` | `true` |
| `VAPI_lockIndication` (`VCSEC_lockIndicationRequest`) | `1` (lock) or `3` |

The lock and door state are re-read every 5th tick. The value present when it arms is the
baseline and doesn't count.

**On an attempt:** after 1.5 s, if the car is still unlocked, not in R, N or D, with the side
doors shut and the trunk open:

1. **Close:** `GUI_rearTrunkRequest=Close`, the touchscreen trunk popup's Close
   (`TrunkOpenPopupController::trunkCloseRequested`). It's a close-only bit
   (`VehicleControlMessage3::assembleMessage`, `UI_closeTrunkRequest`) and never opens a shut
   trunk.
2. **Follow the liftgate** every 0.25 s through `VAPI_trunkLiftgateState`, Tesla's
   `PowerLiftGateStatus`, until `VAPI_doorState` shows the trunk shut:
   - `Closing`, `LatchEntry`, `LatchClosing`: moving, so keep waiting. `Closed`: the door state
     follows a moment later.
   - `BackOff`, `Opening`, `LatchOpening`, `LatchExit`: it reversed, most likely on an obstacle.
     Stop.
   - Anything else for 3 s after it started moving: it stopped. Stop.
   - Not moving within 4 s: it never started. Stop.
   - Not shut after 30 s: stop.

   Stopping means no retry (it won't push into an obstacle again) and no lock.
3. **Lock:** `GUI_lockRequest=Lock`, the touchscreen's lock button, which Grok's "lock the car"
   also uses. Then wait up to 5 s for `VAPI_isLocked`, and log the result. Once it locks, the
   on-lock path runs, so an open frunk closes too.

There's one go per attempt. Afterwards it re-arms with a fresh baseline, so the package's own lock
never counts as an attempt, and a new attempt starts a new go.

**Cost:** while armed, about 30 reads a second at about 6 ms of CPU each (~15–20 % of one of the
8 cores). Idle: 2–4 reads a second.

### The plain log

Every event also goes to **`/run/coilshift/pkgs/io.github.ivan-prodanov.close-on-lock/events.log`**,
with the uptime in seconds (the previous file is `events.log.1` once it passes 64 KB). That
includes each change of the three attempt signals, which measures how long their pulses last.
CoilShift's own package logs are sealed (`SSPLOG`) and can't be read on the car.

```sh
tail -n 40 /run/coilshift/pkgs/io.github.ivan-prodanov.close-on-lock/events.log
```

### Firmware facts behind it (2026.38.6)

- **No factory power frunk:** `VehicleUtils::hasPowerFrunk()` is hard-coded `return 0`. The frunk
  CAN request is one release bit (`VehicleControlMessage::frunkLatchRequest` =
  `GUI_frontTrunkRequest == Pressed`), and Tesla's own `automation::...::FrunkAction` only opens.
- **Tesla's Automations engine has no "vehicle locked" trigger.**
- **The lock-attempt signals** come from the security controller (VCSEC) over CAN.
  `GUICanCracker` decodes them in the vehicle process, and the touchscreen doesn't read
  `VAPI_lockRejected`. Other processes get them through Tesla's own pushed `VehicleIndicators`
  stream (a signed `QDataStream` over the service data port), which isn't reachable from a script.
- **`VAPI_trunkLiftgateState`** uses `PowerLiftGateStatus` (0 Init, 1 Off, 2 BackOff, 3 Opening,
  4 Closing, 5 Closed, 6 LatchOpening, 7 LatchClosing, 8 NotInstalled, 9 Unknown, 10 LatchExit,
  11 EndOfTravel, 12 LatchEntry); `VehicleUtils::computeDesiredTrunkButtonType` checks 3, 4, 12,
  10 and 1.

## To check on the car (1.0.3)

With the trunk open, lock from the app, then the key card, the phone key and the touchscreen, then
walk away. Read `events.log` after each one:

- `lock attempt with the trunk open (...)` names the signal that fired. The `debug` lines just
  before it show each pulse with its timing.
- Then `trunk shut ...` and `locked`. Or the reason it stopped: `reversed`, `stopped`,
  `did not start`, `did not report locked`.
- No `lock attempt` line at all means none of the three signals changed, or the pulse was
  shorter than one sample (about 0.12 s).

## Test

```sh
close-on-lock/test/run.sh
```

It runs the real service under the system bash (on macOS that's bash 3.2, like the car's) against
a fake `gdbus` that plays the car:

- It checks that reads go to the vehicle process and writes to the touchscreen.
- The door state uses names and is empty when everything is shut.
- The liftgate follows a scripted sequence of states, and a Lock only locks with the trunk shut.
- Lock attempts are pulses, down to 80 ms.

It covers 32 cases:

- **On lock:** each format and guard.
- **On a refused lock:** the first attempt as a pulse; each signal; frunk plus trunk; an obstacle
  that reverses the liftgate, and the next attempt after it; a liftgate that never starts or stops
  halfway; a lock the car refuses (one try, no re-trigger); unlock signals; a side door open; in D;
  a lock that succeeds after all.
- **Stopping:** the service stops cleanly on TERM.
