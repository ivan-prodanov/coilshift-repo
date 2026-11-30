# quick-sounds

A speaker button in the touchscreen's top bar. Its dropdown holds:
- **Megaphone**, a toggle;
- **Music outside**, a toggle;
- **Fart**;
- your USB `Boombox` sounds.

Sounds play **once on the outside speaker only**, at full volume, in any gear, through a loudness chain.
The megaphone gets the same chain everywhere. The horn, the Horn/Lock/Boombox sound settings and Replace
Horn are not changed.

> **Status: 1.0.6 built and offline-verified on 2026.38.6 (2026-11-30): the 1.0.4 code, republished.**
> - 1.0.0 to 1.0.3 were published 2026-11-29 and tested parked; the owner calls 1.0.3's loudness perfect.
> - 1.0.4 adds the Megaphone, Music outside and Fart rows, and the megaphone overlay (published
>   2026-11-30, never installed on the car).
> - 1.0.5 (Music outside through the chain, a `gst-launch` relay) crashed the touchscreen on the car
>   when Music outside was tapped, and its capture cannot open there. 1.0.6 is 1.0.4's code again. What
>   happened and what a working version needs: [MUSIC-OUTSIDE.md](MUSIC-OUTSIDE.md).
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
- **Music outside** (row 1) is Tesla's own Boombox music mode: `previewSoundCollection(BoomBox)`
  (looping CurrentMedia, what the Boombox screen's own button previews) and `stopPreview()`.
  - The row reads "Stop music outside" while the speaker is in a preview state other than the megaphone.
  - It does not go through the chain yet: Tesla's music isn't a pipeline we run, so that needs a live
    capture (a follow-up).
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
`TcpdumpDropDownMenu`. One code blob, [`blob/qs.S`](blob/qs.S) (1894 bytes, 40 fixups), goes over
`TcpdumpStatusBarItem::updateButtonDisplay()`, which the repurposed item no longer needs. `gen.py` holds
the blob to 3320 bytes, Ghidra's size for that function; `.dynsym` says 4037, which `verify.py` prints.
[`blob/gen.py`](blob/gen.py) assembles it and writes the rule set, so never hand-edit the hex.

| Site | Where | Change |
|---|---|---|
| locate | `ExternalSpeakerManager::instance()` | captures the singleton pointer it tests first (`$esm`), so the blob reads the manager without ever creating it |
| blob | `TcpdumpStatusBarItem::updateButtonDisplay()` | `qs`, entry `update` at offset 0 |
| create | `StatusBar::StatusBar` | the `RuntimeEnv::instance()+9` test's `je` → `nop nop`: the item is created on every car |
| anchor | `StatusBar::StatusBar` | the item's `DropDownMenuStyle` argument loses its `xor edx,1` (3-byte nop), so it gets `rightHandDrive()` like the lock and profile items |
| skip SystemLoad | `StatusBar::StatusBar` | `call operator new` → `jmp short` over the SystemLoad item's new, constructor and `addStatusItem` |
| init | `TcpdumpDropDownMenu::initUIMLLayout()` | first bytes → `jmp menu_init` |
| row 0..4 | the slots `startAutoStopVariableTcpdump`, `startStopVariableTcpdump`, `startStopVariableTouchCapture`, `togglePerfReadout`, `frameMeterTopLeft` | first bytes → `mov esi, i; jmp play` |
| refresh | `TcpdumpDropDownMenu::dumpTrace()` | first bytes → `jmp menu_refresh` (connected to the manager's `stateChanged()`, so the toggles' labels follow) |
| rows 5..7 | the slots `frameMeterBottomLeft`, `frameMeterBottomRight`, `frameMeterClose` | first bytes → `mov esi, i; jmp play` |
| fart hook | `FartSoundPlayer::getCommand()` | its first 7 bytes (`push r15; push r14; mov r15,rdi`) → `jmp fart_command; nop; nop` |

Blob entries: `update` +0x0, `menu_init` +0xa5, `menu_refresh` +0x1a9, `play` +0x239,
`fart_command` +0x2bd.

- **`update`** (the item's `updateButtonDisplay()`):
  - sets both icon views to the speaker glyph, and reads the manager through `$esm`;
  - if the manager exists: connects `collectionSoundsUpdated()` → `updateButtonDisplay()` with
    `Qt::UniqueConnection` (a no-op once connected), and shows the item iff the USB list is non-empty;
  - if not: hides the item and re-runs in 2 s;
  - then shows or hides the dropdown's `+0x8b0` view like the stock code, and refreshes the rows.
- **`menu_init`**:
  - finds the 11 `ButtonView` slots of `TcpdumpDropdownContent` the stock way
    (`getSubViewByUIMarkupName` + `__dynamic_cast`) and hides all of them;
  - keeps the first five as rows (`menu+0x968..+0x988`), gives each the profile row style, and connects
    its `tapped(ControlBase*)` to slot i.
- **`menu_refresh`**: row i shows `QFileInfo::completeBaseName()` of Tesla's accepted USB file i
  (`manager+0x38`, a `QList<QFileInfo>`); unused rows hide.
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
- **Template and style:** the blob names all 11 template slots, and the row style exists in
  `styles-common.conf`.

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

- `blob/qs.S`: the blob source.
- `blob/gen.py`: writes the rule set.
- `blob/verify.py`: the offline checks.
- `coilshift/io.github.ivan-prodanov.quick-sounds/`: the package (`coilshift.json` + `rules/quick_sounds.json`).
  `tools/build.sh` builds it into `dist/public/`.
