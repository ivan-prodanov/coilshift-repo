# Music outside (beta) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Quick Sounds 1.1.0: a "Music outside (beta)" row under "Music outside" that keeps Tesla's Music
outside behaviour (cabin frozen, wheel → outside level) but swaps Tesla's plain outside copy for a copy
through the loudness chain.

**Architecture:** The UI only toggles Tesla's own Music outside and a marker (audiod stream `games`,
owner `qs-music-beta`, exterior). A new root CoilShift service sees the marker, moves the music stream to
the cabin in audiod and relays its sink monitor through the chain into `games`. The music rows move into a
second blob (`qs2`, over `TcpdumpDropDownMenu::initUIMLLayout`) because `qs` has 129 bytes left.

**Tech Stack:** x86-64 assembly blobs + csdk byte rules (`blob/gen.py`, `blob/verify.py`), bash 3.2
service, audiod's `audioctl`, PipeWire `pw-record`/`pw-play`, `gst-launch-1.0`, gdbus.

**Spec:** `quick-sounds/MUSIC-OUTSIDE-BETA.md` (owner-approved 2026-12-05). The 1.0.5 two-blob code
(`git show 47df68d:quick-sounds/blob/{common.h,qs2.S,gen.py,verify.py}`) is the template for Task 1.

## Global Constraints

- Firmware 2026.38.6, `libQtCarGUI.so.1.0.0`; role `browser-ui`, live `restart`.
- Package version `1.1.0`; capabilities gain `service`.
- Row labels exactly: `Music outside (beta)` / `Stop music outside (beta)`; the existing rows' labels unchanged.
- Marker: `audioctl stream qs-music-beta enable games exterior` / `disable games`. The service never
  touches `games` unless its owner is `qs-music-beta`.
- Music swap: `audioctl stream master-source-controller enable <stream> cabin`; restore to `exterior`
  when `MEDIA_streamSink` is `2`, else `cabin`.
- `MEDIA_streamSink` is read from `com.tesla.CenterDisplay` (`/LocalDataValue`,
  `com.tesla.LocalDataValue.DataGetValueRequest`); VehicleService answers `(false, '')` for it.
- Relay: `pw-record --target <pcm> --rate 48000 --channels 2 --format s16 -P '{ stream.capture.sink=true }' -`
  → `gst-launch-1.0 -q fdsrc fd=0 ! rawaudioparse format=pcm pcm-format=s16le sample-rate=48000 num-channels=2 ! audioconvert ! audio/x-raw,format=F32LE ! <CHAIN> ! audioconvert ! audio/x-raw,format=S16LE ! fdsink fd=1 sync=false`
  → `pw-play --target games --rate 48000 --channels 2 --format s16 -`; env `PIPEWIRE_RUNTIME_DIR=/var/run/pipewire`
  and `. /etc/gst-registry.vars`. CHAIN = the blob's CHAIN (volume 8).
- Stop latency ≤ 0.5 s after the marker goes or `MEDIA_streamSink` leaves 2.
- Public repo: no car identifiers anywhere; `tools/leakscan.sh` before any push, run unpiped.

## Review Focus

- QtCar sets `MEDIA_streamSink` = 2 a moment after the marker appears → the service must not treat a
  fresh marker as stale (grace 5 s) — test `stale_grace`.
- Music source switched during beta (QtCar re-sends exterior for the new stream) → re-swap + relay on
  the new pcm — test `source_switch`.
- Music outside stopped elsewhere (Boombox screen, QtCar restart) while the marker stays → relay off,
  marker disabled, stream on QtCar's sink — test `sink_left`.
- An Arcade game takes `games` → beta ends without touching `games` — test `takeover`.
- FM/XM radio (pcm `none`) → no swap, no relay, Tesla's copy plays — test `radio`.

---

### Task 1: The ninth row (blobs)

**Files:**
- Create: `quick-sounds/blob/common.h`, `quick-sounds/blob/qs2.S`
- Modify: `quick-sounds/blob/qs.S`, `quick-sounds/blob/gen.py`, `quick-sounds/blob/verify.py`
- Generated: `quick-sounds/coilshift/io.github.ivan-prodanov.quick-sounds/rules/quick_sounds.json`, `rules-digests.tsv`

**Interfaces:**
- Produces: rows 0 Megaphone, 1 Music outside, 2 Music outside (beta), 3 Fart, 4-8 USB 1-5 (`ROWS 9`,
  `FIRST_USB_ROW 4`); menu field `MENU_BETA 0x9b0` (byte: 1 = the music outside was started by the beta
  row); marker calls as in Global Constraints. Task 2 relies only on the marker.

- [ ] **Step 1: `common.h`** — `QT_UNIQUE_CONNECTION`, `ROWS 9`, `MENU_ROWS 0x968`, `MENU_BETA 0x9b0`, `CHAIN`; both `.S` include it.
- [ ] **Step 2: `qs2.S`** over `initUIMLLayout` (2580 bytes, prologue `41564155beffffffff`), entries:
  - `menu_init` (offset 0): moved verbatim from qs.S; its slot table gets a 9th entry `1startStopFtracing()`.
  - `music_toggle` (row 1's slot `startStopVariableTcpdump` jumps here) and `beta_toggle` (row 2's slot
    `startStopVariableTouchCapture`): rdi = menu; both → `.Lmusic_row(want = 0 | 1)`:
    on = Tesla preview on and not the megaphone (qs's `.Lmusic_on`, duplicated); cur = `[menu+MENU_BETA]`.
    on && cur == want → (want: marker off) flag 0, `stopPreview`. on && cur != want → marker = want,
    flag = want, `TcpdumpDropDownMenu::dumpTrace()` (= `jmp menu_refresh`) to relabel. Not on → flag =
    want, `previewSoundCollection(getSoundCollection("BoomBox"))`, then marker on if want. Always
    `DisclosureView::dismiss(menu)`.
  - `.Lstream_enable(on)`: 1.0.5's `stream_enable` with client `qs-music-beta`, stream `games`, sink
    `2` (Exterior), `Audio*` = `[esm + 0x10]`, skipped while `GUI_audioReady` is false (Tesla's guard).
- [ ] **Step 3: `qs.S`** — drop `menu_init`, `.Lplay_music`, `.Lboombox`, the slot tables; `menu_refresh`:
  row 1 Stop iff music_on && !flag, row 2 Stop iff music_on && flag, row 3 Fart, USB loop from 4; `play`:
  row 3 = Fart, rows 4-8 USB.
- [ ] **Step 4: `gen.py`** — `blob()` parameterised as in 1.0.5 (`blob2()`), `SRC2`, `MENU_INIT_SIZE 2580`,
  `MENU_INIT_PROLOGUE`; the `initUIMLLayout -> jmp menu_init` site removed (qs2 is placed there);
  `ROW_SLOTS` gets `startStopFtracing` (find `41574156415541545553`) as row 8; rows 1 and 2 get
  `jmp {rel:blob:qs2+music_toggle|beta_toggle}` (span [0,5]) instead of `mov esi,i; jmp play`; PLT list +
  `Audio::asyncStreamEnable`, `stopPreview`, `previewSoundCollection`, `getSoundCollection`,
  `inPreviewState`, `dismiss`; `dumpTrace` as a `sym:` target; `GUI_audioReady`, `GUI_megaphoneActive` GOT.
- [ ] **Step 5: `verify.py`** — checks for both blobs (allowlists, entries, writes only to the row fields,
  `MENU_BETA` and the stack); row slots: rows 0, 3-8 `mov esi,i; jmp play`, rows 1/2 `jmp qs2+music_toggle /
  beta_toggle`; `initUIMLLayout` starts with qs2's `menu_init`; `.Lmusic_row` calls `asyncStreamEnable`
  only with the strings `qs-music-beta`, `games` and sink 2; labels present; 9 slot names.
- [ ] **Step 6: Run** `python3 -I quick-sounds/blob/gen.py && python3 -I quick-sounds/blob/verify.py`
  Expected: `all checks passed`.
- [ ] **Step 7: Run** `tools/build.sh --record` (deliberate rule-set change). Expected: builds, digest row updated.
- [ ] **Step 8: Commit** `feat(quick-sounds): ninth row, Music outside (beta), in a second blob`.

### Task 2: The service

**Files:**
- Create: `quick-sounds/coilshift/io.github.ivan-prodanov.quick-sounds/bin/qs-music-beta.sh`, `quick-sounds/test/music-beta.sh`
- Modify: `coilshift.json` (1.1.0, `service` capability, `hooks.service: [{"id": "musicbeta", "run": "bin/qs-music-beta.sh", "restart": "always"}]`, summary), `hooks/remove.sh` (marker off)

**Interfaces:**
- Consumes: the marker (Task 1). Env overrides for tests: `QS_AUDIOCTL`, `QS_GDBUS`, `QS_PWREC`, `QS_GST`,
  `QS_PWPLAY`, `QS_POLL` (default 0.25), `QS_IDLE_POLL` (1), `QS_STALE` (5 s), `QS_LOG`.

- [ ] **Step 1: Write `test/music-beta.sh`** — fakes: `audioctl` answers `stream-dump` from a state file
  (records: name owner role enabled pcm sink sink_dev) and applies/logs `enable`/`disable`; `gdbus` answers
  `MEDIA_streamSink` from a file and logs a wrong destination; `pw-record`/`gst-launch-1.0`/`pw-play` record
  their arguments and sleep. Cases (each asserts the audioctl log and which fakes run):
  `idle` (no marker: nothing sent, no relay), `start` (marker + sink 2 + chromium-app EXTERIOR →
  `enable chromium-app cabin`, relay with `--target chromium-app` and `--target games`), `source_switch`
  (spotify EXTERIOR → `enable spotify cabin`, relay restarted on spotify), `marker_off` (relay gone ≤ 0.5 s,
  `enable spotify exterior`), `sink_left` (sink → 1: relay gone, `disable games`, stream on cabin),
  `stale_grace` (marker, sink 1 for 2 s then 2 → starts; marker with sink 1 for > 5 s → `disable games`),
  `takeover` (games owner `audio-manager` → relay gone, no `disable games`), `radio` (pcm `none`: nothing),
  `relay_died` (a fake exits → restarted), `term` (TERM: relay gone, stream restored), `startup_restore`
  (start with sink 2, no marker, chromium-app CABIN → `enable chromium-app exterior`).
- [ ] **Step 2: Run it** — `quick-sounds/test/music-beta.sh`. Expected: FAIL (no service).
- [ ] **Step 3: Implement `bin/qs-music-beta.sh`** (bash 3.2, `csdk.sh`, close-on-lock's `log`/`status`
  style, events in `$CSDK_RUN/events.log`): one awk pass over `stream-dump` per tick; states IDLE/ACTIVE as
  the spec's Service section; `MEDIA_streamSink` read only while a marker exists or ACTIVE; the relay as three
  processes over two FIFOs in `$CSDK_RUN` (PIDs kept, all killed on stop, restarted at most 5 times a minute);
  the swapped stream's name kept for the restore.
- [ ] **Step 4: Run** `quick-sounds/test/music-beta.sh` and `quick-sounds/test/hooks.sh`. Expected: all ok.
- [ ] **Step 5: Run** `tools/build.sh` (lint, harness, rule test). Expected: passes.
- [ ] **Step 6: Commit** `feat(quick-sounds): 1.1.0, Music outside (beta) service`.

### Task 3: Docs and car check

**Files:** `quick-sounds/README.md` (status, rows, How it works, car checks B1-B7), `MUSIC-OUTSIDE-BETA.md` (status), top `README.md` status line.

- [ ] **Step 1: Docs**, then `tools/leakscan.sh --git` (unpiped). Expected: clean. Commit `docs(quick-sounds): 1.1.0`.
- [ ] **Step 2: Ask the owner** before publishing (CoilShift installs a publish within minutes; the UI
  needs a restart). Before the first tap: arm a car-side watcher copying `/var/log/qtcar/current` on a
  crashloghelper signal line.
- [ ] **Step 3: Car checks B1-B7** — B1 beta: cabin keeps, outside chained, wheel → outside; B2 Stop (beta):
  outside off, `games` off, chromium-app CABIN, no relay; B3 switch beta ↔ normal via the rows; B4 source
  switch during beta; B5 stop from the Boombox screen during beta (≤ 0.5 s); B6 the normal row as in 1.0.8;
  B7 UI restart during beta: the service cleans up.
