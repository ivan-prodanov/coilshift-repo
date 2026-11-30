# quick-sounds

A speaker button in the touchscreen's top bar. Its dropdown holds:
- **Megaphone**, a toggle;
- **Music outside**, a toggle;
- **Fart**;
- your USB `Boombox` sounds.

Sounds play **once on the outside speaker only**, at full volume, in any gear, through a loudness chain.
The megaphone gets the same chain everywhere. The horn, the Horn/Lock/Boombox sound settings and Replace
Horn are not changed.

> **Status: 1.0.5 built and offline-verified on 2026.38.6 (2026-11-30), not published, not car-tested.**
> - 1.0.0 to 1.0.3 were published 2026-11-29 and tested parked; the owner calls 1.0.3's loudness perfect.
> - 1.0.4 (published 2026-11-30) adds the Megaphone, Music outside and Fart rows, and the megaphone overlay.
> - 1.0.5 puts **Music outside through the loudness chain** (a relay in a second blob, `qs2`). Run the
>   SSH checks M1-M3 under Car checks before publishing it. Design: [MUSIC-OUTSIDE.md](MUSIC-OUTSIDE.md).
> Durable form only: CoilShift package `io.github.ivan-prodanov.quick-sounds` (byte rules, role
> `browser-ui`, `live: restart`: the status bar is built when the UI starts, so the button shows after
> the next touchscreen restart). There is no `.sh` live patcher.
> Design: [DESIGN.md](DESIGN.md). Plan: [PLAN.md](PLAN.md).

## Behaviour

- **Icon.** Tesla's own speaker glyph (`volume/speaker_icon.png`), placed among the status icons
  between the bug-report icon and the network icons. It shows whenever the speaker manager exists:
  Megaphone, Music outside and Fart need no USB stick.
- **Megaphone** (row 0) calls Tesla's own `startMegaphone()` / `stopMegaphone()`, the Boombox screen's
  calls: the mic opens, media pauses, and it stops cleanly.
  - The row reads "Stop megaphone" while `GUI_megaphoneActive` is set.
  - The package overlays Tesla's `/usr/bin/megaphone` (a `gst-launch` pipeline from `pcm.megaphone_voice`
    through its echo, reverb and pitch to the `megaphone` node) with a copy that adds the loudness chain
    before the sink, with gentler gain (`volume` x4) for a live mic.
  - The CoilShift daemon binds it (`PUT /v1/overlays/megaphone`), keeps Tesla's pristine copy, and
    reverts on remove. Escalator's `restart-megaphone` execs the script afresh at each start, so the
    Toybox megaphone gets the chain too (owner: "yes everywhere").
- **Music outside** (row 1) plays whatever music is on, outside, through the loudness chain, at 0 dB.
  The cabin keeps its own music at the cabin volume, so turn that down for outside only.
  - A tap starts a relay: one `gst-launch-1.0` (the program Tesla's fart player runs) that taps each
    music sink's monitor (`chromium-app`, `mediaserver`, `spotify`, `a2dp`, `browser-fullscreen`), runs
    each through the chain and plays the result on audiod's `tirefillassist` outside stream. That stream
    has no auto-stop.
  - It stops Tesla's own Boombox music first, so the music isn't outside twice.
  - The row reads "Stop music outside" while the relay runs. A second tap kills it, turns the stream off
    and hands the level back to Tesla (`releaseExternalSpeakerAfterSound()`).
  - Every second while it runs, the level goes back to 0 dB (a lock chime or a menu sound ending drops it
    to the parked minimum), and a relay that exited on its own is cleaned up.
  - Radio (FM/XM) has no PipeWire node and can't be relayed. 1.0.4's row was Tesla's Boombox music mode,
    without the chain.
- **Fart** (row 2) plays through the fart player with `qsPendingUsbSound` = 0x100: `fart_command` calls
  Tesla's own `getCommand()` (its saved or random fart), then splices the chain in with
  `QString::replace(" ! audioconvert ! audioresample ! ", " ! audioconvert ! audio/x-raw,format=F32LE !
  <chain> ! audioconvert ! audioresample ! ")`, and sets 0 dB. Emissions and wheel farts stay stock.
- **Dropdown.** It opens like the profile menu, from the icon toward the middle of the screen. There is
  one row per sound, labelled with the file name without its extension, in the order Tesla lists them.
  Rows follow the stick live: a USB rescan relabels them in place.
  - Rows use the profile dropdown's own row style (`ProfileDropdown/FooterButton`) with the text 30 px
    in (`LabelPadding:-30,0,0,0`, as Tesla's ProfileSettings row).
  - `ButtonView::updatePaddings` takes the label rect as the button rect minus the padding, so a positive
    value pushes the text outward.
- **A tap.** The file plays once, **outside only**, through Tesla's outside-only sound player (the one
  the fart, lock and Summon sounds use), at Tesla's maximum outside level (0 dB; the megaphone tops out
  at -5 dB). Nothing goes to the cabin speakers, and the media volume doesn't matter. The dropdown
  closes. A tap while a sound plays replaces it at once. Sounds stop after 15 s at most: audiod's
  built-in auto-stop for the fart, lock and phone-left-behind streams.
- **Loudness.** On the car, while a menu sound plays, `audioctl stream-dump` shows:
  - `fart` with `ROLE_MEGAPHONE` on `SINK_DEV_MEDIA1`, exactly like the megaphone stream;
  - `sink_volume.exterior` 0 dB, the top. The megaphone runs at -5, then -25 dB.

  The megaphone still sounds louder because a processed mic voice is dense. So the pipeline processes
  the file:
  - `audiocheblimit` high-pass at 150 Hz: bass the small horn speaker can't play only eats headroom;
  - `audiodynamic` 5:1 soft-knee compressor above -24 dBFS;
  - `volume` x8 (+18 dB);
  - `rglimiter` soft limit, so peaks don't hard-clip.

  Measured on the car's own GStreamer with `level`, average loudness rose from -8.8 to -3.1 dBFS on
  Bruh, -9.7 to -1.6 on Dixie, and -14.4 to -4.2 on SadTrombone. Every element is present on the car
  (GStreamer 1.26.5).
- **Gears.** In gear the outside sound player is gated by `inDrivingGear`. On this car the installed
  **fart-in-drive** package (its gate 3) lifts that, so menu sounds play while driving too. Without it,
  they play only in Park.
- **Reverse.** The dropdown most likely won't open in Reverse: `StatusBarItem::gearChanged` hides status
  dropdowns while the shift state is R.
- **Tesla's limits.** As on the Boombox screen: at most 5 files (`externalsounds/pes_usb_max_sounds`),
  `.wav` or `.mp3`, names of letters, digits and `.-_() `, up to 32 characters.
- **Hidden items.** Tesla's developer actions behind this item (packet capture, ftrace, trace dump,
  frame meter) are hidden and unreachable. The SystemLoad (CPU) item that Tesla creates in the same
  branch is not created: it would show a CPU icon whenever CPU load passes a threshold.

## How it works (2026.38.6, libQtCarGUI.so.1.0.0)

The package repurposes Tesla's hidden developer status item, `TcpdumpStatusBarItem`, and its
`TcpdumpDropDownMenu`. Two code blobs go over functions the repurposed item no longer needs:
- [`blob/qs.S`](blob/qs.S) (2125 bytes, 43 fixups) over `TcpdumpStatusBarItem::updateButtonDisplay()`:
  the item, the rows' labels, the sounds. `gen.py` holds it to 3320 bytes, Ghidra's size for that
  function (`.dynsym` says 4037).
- [`blob/qs2.S`](blob/qs2.S) (2271 bytes, 40 fixups) over `TcpdumpDropDownMenu::initUIMLLayout()`, which
  it replaces: the menu's layout (`menu_init`, at offset 0) and the music relay. Held to 2580 bytes,
  Ghidra's size (`.dynsym` says 2803).

[`blob/common.h`](blob/common.h) holds what both share (the chain, the menu fields).
[`blob/gen.py`](blob/gen.py) assembles both and writes the rule set, so never hand-edit the hex.

| Site | Where | Change |
|---|---|---|
| locate | `ExternalSpeakerManager::instance()` | captures the singleton pointer it tests first (`$esm`), so the blob reads the manager without ever creating it |
| blob | `TcpdumpStatusBarItem::updateButtonDisplay()` | `qs`, entry `update` at offset 0 |
| create | `StatusBar::StatusBar` | the `RuntimeEnv::instance()+9` test's `je` → `nop nop`: the item is created on every car |
| anchor | `StatusBar::StatusBar` | the item's `DropDownMenuStyle` argument loses its `xor edx,1` (3-byte nop), so it gets `rightHandDrive()` like the lock and profile items |
| skip SystemLoad | `StatusBar::StatusBar` | `call operator new` → `jmp short` over the SystemLoad item's new, constructor and `addStatusItem` |
| blob | `TcpdumpDropDownMenu::initUIMLLayout()` | `qs2`, entry `menu_init` at offset 0: the function itself |
| rows 0, 2..4 | the slots `startAutoStopVariableTcpdump`, `startStopVariableTouchCapture`, `togglePerfReadout`, `frameMeterTopLeft` | first bytes → `mov esi, i; jmp play` |
| row 1 | the slot `startStopVariableTcpdump` | first bytes → `jmp qs2+music_toggle` |
| refresh | `TcpdumpDropDownMenu::dumpTrace()` | first bytes → `jmp menu_refresh` (connected to the manager's `stateChanged()`, so the toggles' labels follow) |
| tick | `TcpdumpDropDownMenu::startStopFtracing()` | first bytes → `jmp qs2+music_tick` (only the stock `initUIMLLayout` connected this slot) |
| rows 5..7 | the slots `frameMeterBottomLeft`, `frameMeterBottomRight`, `frameMeterClose` | first bytes → `mov esi, i; jmp play` |
| fart hook | `FartSoundPlayer::getCommand()` | its first 7 bytes (`push r15; push r14; mov r15,rdi`) → `jmp fart_command; nop; nop` |

Blob entries:
- `qs`: `update` +0x0, `menu_refresh` +0x9f, `play` +0x231, `fart_command` +0x2fa.
- `qs2`: `menu_init` +0x0, `music_toggle` +0x104, `music_tick` +0x146.

- **`update`** (the item's `updateButtonDisplay()`):
  - sets both icon views to the speaker glyph, and reads the manager through `$esm`;
  - if the manager exists: connects `collectionSoundsUpdated()` → `updateButtonDisplay()` with
    `Qt::UniqueConnection` (a no-op once connected), and shows the item iff the USB list is non-empty;
  - if not: hides the item and re-runs in 2 s;
  - then shows or hides the dropdown's `+0x8b0` view like the stock code, and refreshes the rows.
- **`menu_init`** (`qs2`):
  - finds the 11 `ButtonView` slots of `TcpdumpDropdownContent` the stock way
    (`getSubViewByUIMarkupName` + `__dynamic_cast`) and hides all of them;
  - keeps the first eight as rows (`menu+0x968..+0x9a0`), gives each the profile row style, and connects
    its `tapped(ControlBase*)` to slot i.
- **`menu_refresh`**: rows 0-2 are Megaphone, Music outside (its label follows `menu+0x9a8`, the
  relay's `QProcess*`) and Fart. Rows 3-7 show `QFileInfo::completeBaseName()` of Tesla's accepted USB
  file i (`manager+0x38`, a `QList<QFileInfo>`); unused rows hide.
- **`play`** (row i tapped), in order:
  1. re-checks i against the current list;
  2. `stopAllSoundPlayers()`;
  3. sets the manager's dynamic property `qsPendingUsbSound` = i + 1;
  4. `playSoundFromType(5)` (the fart player);
  5. sets the property back to 0;
  6. `dismiss()`es the dropdown.
- **`fart_command`**:
  - **Armed:** takes the arm and re-checks the row. It returns Tesla's own fart pipeline for that USB
    file, `gst-launch-1.0 filesrc location="<path>" ! queue ! decodebin ! audioconvert ! audioresample !
    alsasink device="fart"` (the path quoted, since Tesla allows spaces in names), and calls
    `setExternalSpeakerDbValue(0.0)`.
  - **Not armed:** restores every register it used, replays the 7 replaced bytes and jumps to
    `getCommand()+7`, so a real fart is Tesla's code.
- **`music_toggle`** (`qs2`, row 1): starts the relay when `menu+0x9a8` is empty, else stops it; then
  `dismiss()`es the dropdown and calls `dumpTrace()` (= `menu_refresh`) for the label.
  - **Start:** if Tesla's Boombox music is on (a preview state, not the megaphone), `stopPreview()`.
    Then `Audio::asyncStreamEnable("external-speaker-manager", "tirefillassist", true, Exterior)` on the
    manager's `Audio` (`+0x10`), the call `ExternalSoundPlayer::playSound()` makes, and
    `setExternalSpeakerDbValue(0.0)`. Then a `QProcess` (parent: the menu) with the UI's environment
    plus `PIPEWIRE_ALSA='{ stream.capture.sink=true node.dont-fallback=true }'`, started with the relay
    command, and the first tick.
  - **Stop:** `kill()` + `deleteLater()`, `menu+0x9a8` = 0, the stream off (`false`, sink 0, as
    `stopStaleTrickOrTreatAmbient()` turns one off), `releaseExternalSpeakerAfterSound()`.
- **`music_tick`** (`qs2`, the `startStopFtracing()` slot, by `QTimer::singleShot(1000)`): while
  `QProcess::state()` is running, `setExternalSpeakerDbValue(0.0)` (Tesla's call is a no-op when the
  level is unchanged) and re-arm. Once the relay is not running: a stop, then `dumpTrace()`.
- **The relay command** is built at run time with `QString::arg`, one branch per source:

  ```
  gst-launch-1.0 -q
    alsasrc device=pipewire:NODE=<sink> ! audioconvert ! audio/x-raw,format=F32LE ! <chain>
      ! audioconvert ! audioresample ! alsasink device=tirefillassist      (x5)
  ```

  - `pipewire:NODE=` is `pcm.pipewire`'s capture target (`50-pipewire.conf`).
  - PipeWire 1.2.2's ALSA plugin copies `PIPEWIRE_ALSA` into the stream's properties.
  - With `stream.capture.sink`, WirePlumber 0.5 links a capture stream to the named sink's monitor ports
    (`find-defined-target.lua`, `linking-utils.canLink`).
  - PipeWire mixes the five branches into the `tirefillassist` null sink, which audiod sends outside.
  - `node.dont-fallback` makes a missing sink an error instead of a fallback.

## How it plays

The owner's rules (2026-11-29): **the honk path stays Tesla's bytes**, and **outside only**.

**Why not the Boombox path.** Tesla's Boombox plays USB sounds through the media player:
`playUSBAudio` → `MediaWindow::playCustomMediaFile(path, …, StreamSink Exterior)` → a message to the
media server. Once playback is confirmed (`onPlayingLocalMediaChanged`, media id == `manager+0xb0`),
`enableExternalSpeaker()` mirrors it outside. The file plays on the cabin speakers at the media volume,
and the outside copy is scaled by that volume too. With the media volume at 0 it is barely audible
outside, while the cabin blasts it at a high volume. A honk with a USB horn sound takes the same path.
1.0.0 and 1.0.1 played this way.

**The outside-only player.** Tesla's `ExternalSoundPlayer` is what the fart, lock, phone-left-behind
and Summon sounds use. `ExternalSoundPlayer::playSound()` (decomp 2483469) does this:
1. If no process is running, it calls `Audio::asyncStreamEnable("external-speaker-manager", <player
   name>, true, Exterior)`.
2. It calls `setExternalSpeakerDbValue(<player volume>)`.
3. It starts `getCommand()`'s pipeline with `QProcess`, with `PIPEWIRE_NODE=<player name>`.
4. It sets its active DataValue.

`stopSound()` (decomp 2482895) disables the stream and drops the process at once (`deleteLater`,
`+0x78 = 0`). That's why `play` calls `stopAllSoundPlayers()` first: the fart player then starts fresh
and synchronously, so `getCommand()` runs inside `play`'s `playSoundFromType()` call and the arm never
outlives it. A busy player would otherwise defer its replay, and the deferred `getCommand()` would play
a fart. `setExternalSpeakerDbValue` caps the level at 0 dB (after `gui/ext_speaker_volume_adjust_db`,
default 0).

**Other gates on the fart player:**
- `canPlaySound` = `VehicleUtils::boomboxAllowed()`;
- `GUI_audioReady`;
- `inDrivingGear` (lifted by fart-in-drive).

While a menu sound plays, `GUI_externalFartActive` is true, as for a fart.

Decomp refs (`../tesla-dump/2026.38.6/re/ghidra/decomp/libQtCarGUI.so.1.0.0.c`):
- `ExternalSoundPlayer::playSound` 2483469
- `stopSound` 2482895
- `FartSoundPlayer::getCommand` 2483269
- `stopAllSoundPlayers` 2501566
- `playSoundFromType` 2501382
- `setExternalSpeakerDbValue` 2502099
- `onPlayingLocalMediaChanged` 2502961
- `updateUSBSounds` 2504086

## Checks

```bash
python3 -I -B quick-sounds/blob/gen.py --check   # the rule set matches qs.S
python3 -I -B quick-sounds/blob/verify.py        # applies the change list to a copy and checks it
```

`verify.py` disassembles the patched copy and checks:
- **Reach:** every outside call or rip operand of the blob is on an allowlist, and there are no
  indirect branches.
- **Writes:** the blob writes memory only to:
  - its own stack;
  - QString reference counts;
  - the menu's row pointers;
  - the returned QString's slot.

  The destination operand is taken at parenthesis depth 0, so indexed stores are checked too.
- **Prefixes:** a prefix objdump prints on its own line (`lock`) belongs to the next instruction, so a
  branch into the middle of a locked instruction fails.
- **`play`:** it calls `stopAllSoundPlayers`, the arm, `playSoundFromType(5)` and the disarm, in that
  order.
- **`fart_command`:**
  - it takes the arm, re-checks the row and sets the level to 0 dB;
  - its fallback replays exactly `push r15; push r14; mov r15,rdi` and jumps to `getCommand()+7`;
  - the command is Tesla's fart pipeline with the path quoted.
- **Stock bytes:**
  - every function a honk runs is byte-identical to Tesla's;
  - so are `ESPreviewSound::enter` and `frameMeterBottomLeft` (patched in 1.0.0/1.0.1, no longer).
- **Sites:** each site does what the table above says.
- **Template and style:** `qs2` names all 11 template slots, and the row style exists in
  `styles-common.conf`.
- **Music outside (`qs2`):**
  - row 1's slot jumps to `music_toggle`, `startStopFtracing()` to `music_tick`;
  - `music_start` runs in this order: Boombox check, stream on (1, sink 2 = Exterior), 0 dB, a 0x10-byte
    `QProcess`, the environment, `start(…, ReadWrite)`, the tick;
  - `music_stop`: `kill`, `deleteLater`, field cleared, stream off (0, 0), `releaseExternalSpeakerAfterSound`;
  - `music_tick`: process state, 0 dB, re-arm at 1000 ms on `startStopFtracing()`;
  - the stream call is on the manager's `Audio` (`+0x10`), client `external-speaker-manager`, stream
    `tirefillassist`;
  - the command, rebuilt in Python with `QString::arg`'s rules: five branches, each with the menu sounds'
    chain into `tirefillassist`, no placeholder or quote left, never tapping its own output;
  - `PIPEWIRE_ALSA` holds exactly `stream.capture.sink=true` and `node.dont-fallback=true`;
  - the firmware: each source and `tirefillassist` is a null sink with monitor ports in
    `tesla-pipewire.conf`, `pcm.tirefillassist` plays into that node, and `pcm.pipewire`'s `NODE` is the
    capture target;
  - the field: no stock Tcpdump menu or item code but `initUIMLLayout` uses `menu+0x9a8`, and the
    constructor zeroes it.

  Three deliberate mutations (stream `fart`, sink 1, a source swapped for `tirefillassist`) each fail
  the run.

PLT stubs are named through their GOT slot and `.rela.plt`, never through objdump's labels.

## Car checks

**Done (1.0.0/1.0.1, parked, 2026-11-29):**
- The icon and the dropdown work.
- The menu opened the wrong way (fixed in 1.0.1).
- The sound was on the cabin speakers and faint outside (fixed in 1.0.2).

**Parked, for 1.0.2:**
- C1: the icon shows with the stick in at UI start, and looks right in both themes.
- C2: the icon hides without the stick. Nothing plays at UI start, on insertion or on opening the menu.
- C3: rows update while the menu is open.
- C4: a stale row after pulling the stick does nothing. Also tap within about 1 s of pulling it, before
  the rescan ends: nothing is heard, and the next tap after the rescan works.
- C5: a tap plays once, loud, outside only: nothing on the cabin speakers, even at a high media volume.
  A second tap replaces it at once. The menu closes.
- C6: with the Horn sound set to USB file 1, play file 3 from the menu, then honk: file 1 plays, and
  the settings are unchanged.
- C7: the Emissions fart still plays a fart (inside and outside) after menu sounds.
- C8: uninstalling restores stock after a UI restart.

**Drive:**
- D1: plays when stationary in D, then at walking pace.
- D2: a tap at the P→D shift doesn't crash, and the next tap plays.
- D3: in R, check whether the dropdown opens at all (expected: it does not).

**Music outside (1.0.5).** M1-M3 run over SSH as root before publishing, parked, with music playing
in the car (Spotify or any web app). Start each with `export PIPEWIRE_RUNTIME_DIR=/var/run/pipewire`.
- M1, the tap works: a capture of `chromium-app`'s monitor shows music. The `rms` values must sit well
  above -100 dB.

  ```bash
  PIPEWIRE_ALSA='{ stream.capture.sink=true node.dont-fallback=true }' timeout 4 gst-launch-1.0 -m alsasrc device=pipewire:NODE=chromium-app ! audioconvert ! level ! fakesink 2>&1 | grep -m3 -o 'rms=([^)]*)[^;]*'
  ```

- M2, before the volume knob: repeat M1 at cabin volume 2 and at 9. The `rms` should barely change.
- M3, the whole relay runs: run the command `verify.py` prints ("relay command:") for 10 s with the
  same `PIPEWIRE_ALSA`. It must run with no error. Meanwhile `pw-link -l | grep -B1 -A1 monitor_` shows
  the five sinks' monitors linked to `gst-launch-1.0` capture nodes. Nothing plays outside yet (only the
  UI can turn the stream on).
- M4, the package: tap **Music outside**. The music is loud outside, and the row reads "Stop music
  outside". `audioctl stream-dump` shows `tirefillassist` on `SINK_EXTERIOR`. Tap again: it stops, and
  the row reads "Music outside". If M4 is silent while M1-M3 passed, try audiod's other no-auto-stop
  outside stream, `trickortreatambient`: one string in `qs2.S`.
- M5: with the relay on, tap **Fart**. When the fart ends, the music is back at full level within 1 s.
- M6: start Tesla's own Boombox music from Toybox, then tap **Music outside**: Tesla's stops, ours plays
  (not twice). The megaphone still works while the relay runs.
- M7: `pkill -f 'alsasink device=tirefillassist'` over SSH. Within 1 s the row reads "Music outside".
- M8, drive: stationary in D, then at walking pace. Does the relay keep playing? Is the pedestrian
  warning sound still clearly audible (the DSP ducks outside media while it plays)?

## Notes

- The icon is Tesla's 40×40 `volume/speaker_icon.png` per theme, with no `2560_1600` variant; the status
  icons are 30×30 and 41×41. If it looks off next to them, the fallback is to ship sized icons over the
  item's own `status/icon_tcpdump_*` files.
- While the manager doesn't exist, each non-timer `update` starts its own 2 s retry chain. The manager is
  created early (`CenterDisplay::initManagers`), so this should never stack up.
- A menu sound and an Emissions fart share the fart player: a menu tap stops a playing fart, and a fart
  during a menu sound replaces it (the player's retry).
- `stopAllSoundPlayers()` also stops a lock or phone-left-behind sound that happens to be playing at the
  moment of a tap.

## Files

- `blob/qs.S`: the first blob's source (the item, the rows' labels, the sounds).
- `blob/qs2.S`: the second blob's source (the menu's layout, the music relay).
- `blob/common.h`: what both blobs share.
- `blob/gen.py`: writes the rule set.
- `blob/verify.py`: the offline checks.
- `coilshift/io.github.ivan-prodanov.quick-sounds/`: the package (`coilshift.json` + `rules/quick_sounds.json`).
  `tools/build.sh` builds it into `dist/public/`.
