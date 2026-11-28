# close-on-lock

**Close the frunk and trunk when you lock the car**, if they were left open.

- **Frunk open:** when the car locks, it gets the frunk's *open* command again. An aftermarket
  power frunk takes a second release as "close". A stock frunk is already open, so nothing happens.
- **Trunk open:** this car **refuses to lock** while the trunk is open, so there's no lock to react
  to. Instead, a lock attempt that the car refuses because the trunk is open closes the trunk.
  Once the trunk has latched, the package locks the car itself. This needs a power liftgate.

It's meant for every way of locking: the touchscreen, the app, the key card, the phone key, walking
away. Nothing is touched while the car is in R, N or D (drive-away lock), or, for the trunk, while
a side door is open.

**Status:**
- **1.0.1, car-verified 2026-11-28:** the frunk closes on lock (the owner's car, aftermarket power
  frunk). The trunk didn't: the car refused the lock, so 1.0.1 never saw one.
- **1.0.2:** adds closing the trunk, then locking, on a refused lock. Tested off the car only.
  Which of the lock-attempt signals this car sends is not confirmed yet (see below).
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

A CoilShift service, `bin/cs-closeonlock.sh`, reads `VAPI_isLocked` and `VAPI_doorState` every
0.5 s. The car API sends no lock event, and none of these values has a D-Bus change signal, so it
polls. `VAPI_doorState` is a `DoorType` bitmask: 1/2/4/8 are the side doors, 16 `TrunkFront` and
32 `TrunkRear`. The service accepts a decimal or hex number or the names. The exact text form on
the car isn't confirmed yet, so each event logs it.

### On a lock (unlocked → locked)

Starting up or waking up already locked does nothing. If the gear reads R, N or D, stop. A gear
that can't be read right after the driver has left still counts as parked. Then:

- **Frunk open:** `GUI_frontTrunkRequest=Pressed`, the touchscreen's own "open frunk". It goes
  first because the touchscreen stops offering frunk control once the alarm arms
  (`VehicleUtils::shouldFrunkControlBeEnabled` checks `VAPI_alarmStatus`).
- **Trunk open** (a car that does lock with it open): `GUI_rearTrunkRequest=Close`.

### On a refused lock, with the trunk open

While the car is unlocked and the trunk is open, the service also reads four signals. Each new lock
attempt counts:

| Signal | Counts when it changes to |
|---|---|
| `GUI_lockRequest` (touchscreen lock button, Grok) | `Lock` / `RemoteLock` |
| `VAPI_lockRejected` (the security controller refused a lock) | `true` |
| `VAPI_lockIndication` (`VCSEC_lockIndicationRequest`; momentary) | `1` (lock) or `3` |
| `VAPI_lockRequestType` (source of the last request) | a `…Lock` type: 4, 9, 12, 14, 16, 18 |

1.5 s after an attempt, if the car is still unlocked, in Park (or unreadable), with the side doors
shut and the trunk still open:

1. `GUI_rearTrunkRequest=Close`, the touchscreen trunk popup's Close
   (`TrunkOpenPopupController::trunkCloseRequested`). It's a close-only bit
   (`VehicleControlMessage3::assembleMessage`, `UI_closeTrunkRequest`) and never opens a shut
   trunk. The other value, `Pressed`, is a toggle.
2. Wait up to 20 s for `VAPI_doorState` to show the trunk shut. If it doesn't, stop without
   locking.
3. `GUI_lockRequest=Lock`, the touchscreen's lock button (the same one Grok's "lock the car" uses).
   The car then locks, and the on-lock path above runs, so an open frunk closes too.

There's one try per attempt. Afterwards the signals get a fresh baseline, so the package's own
lock request never counts as a new attempt. The log names the signal(s) that fired.

### Shared

Every request goes back to `None` a second later, so the next one is a fresh press. Requests go
to the touchscreen process (`com.tesla.CenterDisplay`, D-Bus
`com.tesla.LocalDataValue.DataSetValueRequest`, as `/usr/local/bin/set-local-dv` does). It owns the
`GUI_` requests and passes them over shared memory to `QtCarVehicle`, which puts them on the CAN bus
(`libQtCarVAPI`), exactly like a tap. The SDK's `PUT /v1/dv` is not used: it skips a value the car
already shows and keeps a ledger entry, both wrong for a press.

### Firmware facts behind it (2026.38.6)

- **No factory power frunk:** `VehicleUtils::hasPowerFrunk()` is hard-coded `return 0`. The frunk
  CAN request is one release bit (`VehicleControlMessage::frunkLatchRequest` =
  `GUI_frontTrunkRequest == Pressed`), and Tesla's own `automation::...::FrunkAction` only opens.
  That is why closing a frunk needs an aftermarket kit that reacts to the release.
- **Tesla's Automations engine has no "vehicle locked" trigger**, so this can't be built from it.
- **The lock-attempt signals** come from the security controller (VCSEC) over CAN.
  `GUICanCracker` decodes them, and the touchscreen doesn't read `VAPI_lockRejected` itself. The
  lock-chime code maps `VAPI_lockIndication` 1/2/3 to three chimes (lock, unlock, a third);
  that 3 means "refused" is a guess.

## To check on the car (1.0.2)

1. **A refused lock is seen.** With the trunk open, lock from the app, the key card, the phone
   key and the touchscreen, and walk away. Look in the package log for `lock attempt with the trunk
   open (...)`: it names which signal fired for each. Then check for `closing the trunk` and
   `trunk shut ...: locking`. If one source logs nothing, none of the four signals changed for it,
   or the change was too short for a 0.5 s poll.
2. **Walk-away with the trunk open.** It may never attempt a lock at all, in which case nothing
   fires.
3. **The touchscreen lock request works with nobody inside.** If the trunk closes but the car
   doesn't lock, that's the suspect.

## Test

```sh
close-on-lock/test/run.sh
```

It runs the real service against a fake `gdbus` under the system bash. On macOS that's bash 3.2,
like the car's. The fake can also play the car: a trunk Close shuts the trunk, and a Lock locks
only while the trunk is shut. It covers 29 cases:

- **On lock:** startup while locked, each closure, drive-away, an unreadable gear or door state,
  three door-state formats and a flicker in the lock state.
- **On a refused lock:** each of the four signals (names and numbers), frunk plus trunk, unlock
  signals ignored, a lock that succeeds after all, a side door open, in D, a trunk that never
  latches, a lock the car refuses again (one try, no re-trigger).
- **Stopping:** the service stops cleanly on TERM.
