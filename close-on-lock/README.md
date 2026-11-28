# close-on-lock: Close frunk on lock

**The frunk partner of CoilShift's own "Close Trunk on Lock".** An open frunk closes when you
lock the car or walk away from it.

- It closes the frunk by sending the frunk's *open* command again: an aftermarket power frunk
  takes a second release as "close" (car-verified on the owner's car).
- On a stock frunk, which is already open, nothing happens.

The trunk is left to CoilShift's **Close Trunk on Lock** (`dev.coilshift.close-trunk`). That's a
native module with its own switch next to Walk-Away Door Lock in the Locks panel, and it does the
same for the trunk. Turn that switch on for the trunk.

**When it acts:**

| Trigger | Conditions | What happens |
|---|---|---|
| **Lock**: the car goes from unlocked to locked (the car does lock with the frunk open; car-verified) | Not in R, N or D (drive-away lock) | The frunk is closed |
| **Departure**: the key leaves the unlocked car | Gone for 5 s (a key back for under 5 s is ridden out); in Park; nobody in the driver's seat; not in car-wash mode; side doors shut | The frunk is closed. Then the car is locked, but only if its own walk-away lock would apply here and nothing else is open |

Departure is what CoilShift's trunk module does for the trunk. For the frunk it's a fallback:
normally the car's own walk-away lock fires first, and the lock trigger does the rest.

**Status:**
- **1.1.0:** frunk only, mirroring Close Trunk on Lock, with an on/off switch in its CoilShift
  settings. Tested off the car.
- **Car-verified:** the lock trigger (on 1.0.1).
- **Not tried on the car yet:** the departure trigger.
- 1.0.x also tried to do the trunk; see History below.

## Install

1. Install **Close frunk on lock** in CoilShift. Its one setting, **Close the frunk** (group
   Frunk), is the on/off switch and is on by default. The status line says
   `Watching for lock and departure.`, or `Switched off in the settings: does nothing.`
2. For the trunk, turn on CoilShift's **Close Trunk on Lock** in the car's Locks panel.

**Why the switch isn't in the car's Locks settings, as Close Trunk on Lock's is:** that row is put
there from inside the touchscreen process, by a native hook (`hook.attach`) into the Locks panel.
CoilShift loads native modules only from its own packages. The only declarative card slot an
outside package gets is `map.overlay`. So the switch lives in the package's CoilShift settings.

## How it works

`bin/cs-closeonlock.sh` is a CoilShift service.

**Polling:** it reads the switch (a file read, no process), `VAPI_isLocked` and `VAPI_doorState`
every 0.5 s, the same tick as Close
Trunk on Lock's 500 ms timer. While the car is unlocked with the frunk open, it also reads
`VAPI_keyfobPresent`. None of these is a short pulse, so that's enough. That's 4–6 reads a second,
at about 6 ms of CPU each (~2–3 % of one core). The car API has no lock event, these values have
no D-Bus change signal, and CoilShift doesn't load native modules from outside packages, so the
event-driven route isn't open to it.

**Reads and writes:**
- **Reads** go to the vehicle process, `com.tesla.VehicleService`. It answers in about 7 ms; the
  touchscreen process takes about 66 ms.
- **Writes** go to the touchscreen process, `com.tesla.CenterDisplay`, over D-Bus
  (`com.tesla.LocalDataValue.DataSetValueRequest`). It owns the `GUI_` requests and passes them
  to the vehicle process for the CAN bus, exactly like a tap.
- **Every request goes back to `None`** a second later, so the next one is a fresh press.
- **The SDK's `PUT /v1/dv` is not used:** it skips a value the car already shows and keeps a
  ledger entry.

**Closing the frunk:** `GUI_frontTrunkRequest=Pressed`, the touchscreen's own "open frunk".
- The service then follows `VAPI_doorState` for up to 20 s until the frunk shows shut.
- If it's still open, it presses once more, then gives up. Close Trunk on Lock sends its second
  close after 8 s, which is safe for a trunk because its Close never reopens it. A power-frunk kit
  takes the release as a toggle, so a second press while it's still closing would reverse it;
  that's why the second press waits 20 s.
- At most two presses per opening of the frunk, so a press never lands on a frunk that's still
  moving from the last one. The count resets when the frunk shows shut.
- On a lock, the frunk goes right away: the touchscreen stops offering frunk control once the
  alarm arms (`VehicleUtils::shouldFrunkControlBeEnabled` checks `VAPI_alarmStatus`).

**Locking after a departure:** `GUI_lockRequest=Lock`, the touchscreen's lock button. The service
then waits up to 5 s for `VAPI_isLocked`. It only locks when the car's own rule for walk-away locks
(`VehicleLinkUtils::enableWalkAwayLocks`) would allow it:
- Walk-Away Door Lock is on (`GUI_magicLockRequest`);
- the car isn't in car-wash, showroom or transport mode;
- walk-away locks aren't excluded at home. Over D-Bus `GUI_locatedAtHomeHighPrecision` reads
  `<redacted>`, so with "exclude home" on it never locks.

It never locks when the trunk or a side door is open: the car would refuse, and the trunk is
Close Trunk on Lock's job.

**`VAPI_doorState`** reads as `DoorType` names (`TrunkFront`, `TrunkRear`, `DriverFront`…),
**empty when everything is shut** (car-checked). A decimal or hex bitmask is handled too.

### The plain log

Every event also goes to **`/run/coilshift/pkgs/io.github.ivan-prodanov.close-on-lock/events.log`**,
with the uptime in seconds (the previous file is `events.log.1` once it passes 64 KB). CoilShift's
own package logs are sealed (`SSPLOG`) and can't be read on the car.

```sh
tail -n 40 /run/coilshift/pkgs/io.github.ivan-prodanov.close-on-lock/events.log
```

## To check on the car (1.1.0)

1. **Lock trigger** (verified on 1.0.1): with the frunk open, lock from the phone. The log should
   show `locked (...): sending the frunk open again`, then `frunk shut`.
2. **Walk-away with only the frunk open:** walk away.
   - If the car's own walk-away lock fires, the lock trigger closes the frunk.
   - If it doesn't, after 5 s without the key the log should show `departure timer started`,
     `key gone long enough`, `frunk shut`, `locking`, `locked`.
   - Either way the frunk should end up shut and the car locked.
3. **`VAPI_keyfobPresent` goes false when you walk away.** CoilShift's trunk module relies on the
   same value. If the timer never starts, this is the suspect.

## Test

```sh
close-on-lock/test/run.sh
```

It runs the real service under the system bash (on macOS that's bash 3.2, like the car's) against
a fake `gdbus` that plays the car:
- It checks that reads go to the vehicle process and writes to the touchscreen.
- The door state uses names and is empty when everything is shut.
- An aftermarket power frunk shuts on a press, and a stock frunk stays open.
- A Lock only locks with the trunk and side doors shut.

It covers 36 cases:
- **The lock trigger:** a power frunk, everything shut, drive-away, frunk plus trunk, a stock
  frunk (two presses, given up, no more until it reopens), a numeric door state.
- **The departure trigger:**
  - the press-then-lock flow;
  - a key back for one tick (ridden out), and back for good (cancelled, then a fresh departure);
  - someone in the driver's seat; the trunk also open (frunk only, no lock); Walk-Away Door Lock
    off; exclude-home on; a side door open; car-wash mode; in D;
  - the key staying; a stock frunk; key presence unreadable.
- **The switch:** off does nothing on a lock or a walk-away; switching on doesn't act on a lock
  that happened while off; on again presses; no settings file means the default, on.
- **Stopping:** the service stops cleanly on TERM.

## Firmware facts behind it (2026.38.6)

- **No factory power frunk:** `VehicleUtils::hasPowerFrunk()` is hard-coded `return 0`. The frunk
  CAN request is one release bit (`VehicleControlMessage::frunkLatchRequest` =
  `GUI_frontTrunkRequest == Pressed`), and Tesla's own `automation::...::FrunkAction` only opens.
  So closing a frunk needs an aftermarket kit that reacts to the release.
- **Tesla's Automations engine has no "vehicle locked" trigger.**
- **CoilShift's `dev.coilshift.close-trunk` 1.0.3** (strings of its `close-trunk.so`) watches
  `VAPI_keyfobPresent`, `VAPI_driverPresent` and `GUI_carWashMode`, sends `GUI_rearTrunkRequest`
  then `GUI_lockRequest`, and does nothing when anything besides the trunk is open. Its machine
  code holds the timing:
  - key gone longer than 4999 ms;
  - a return shorter than 5001 ms ridden out;
  - 8000 / 10000 / 20000 ms steps;
  - a 500 ms timer on the host (an in-process tick, not change events).

  This package copies its departure rules and timing for the frunk, except the second press.

## History

- **1.0.0:** refused by the car's CoilShift: "does not expand: … has no apply hook and no byte
  rules, the only things SDK 1.0 runs". SDK 1.0 on the car only expands a package with an apply
  hook or byte rules. `tools/build.sh` now fails any package without one.
- **1.0.1:** the frunk closed on lock (car-verified). The trunk didn't: this car refuses to lock
  while the trunk is open.
- **1.0.2–1.0.3:** tried the trunk on a refused lock (`VAPI_lockIndication=3`, a pulse of about
  30 ms) and following the liftgate. The phone lock worked on 1.0.3. Walk-away didn't: with the
  trunk open, the car never even attempts the walk-away lock.
- Then CoilShift's own Close Trunk on Lock turned up, already doing the trunk. **1.1.0** drops the
  trunk and mirrors that module for the frunk.
