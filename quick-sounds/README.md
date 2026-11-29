# quick-sounds

A speaker button in the touchscreen's top bar. Tap it and a dropdown lists the sounds in the USB
stick's `Boombox` folder; tap one and it plays **once** on the outside speaker, in any gear. The horn,
the Horn/Lock/Boombox sound settings and Replace Horn are not changed.

> **Status: 1.0.1 built and offline-verified on 2026.38.6 (2026-11-29); 1.0.0 published 2026-11-29 for
> the first parked car test.** 1.0.1 fixes the review's findings: a tap while a sound plays now replaces
> it, and no pending sound outlives a tap.
> Durable form only: CoilShift package `io.github.ivan-prodanov.quick-sounds` 1.0.1 (byte rules,
> role `browser-ui`, `live: restart`: the status bar is built when the UI starts, so the button
> shows after the next touchscreen restart). There is no `.sh` live patcher.
> Design: [DESIGN.md](DESIGN.md). Plan: [PLAN.md](PLAN.md).

## Behaviour

- The icon (Tesla's own speaker glyph, `volume/speaker_icon.png`) sits among the status icons, between
  the bug-report icon and the network icons. It shows while Tesla lists at least one USB Boombox sound
  and hides otherwise (no stick, empty folder).
- The dropdown has one row per sound, labelled with the file name without its extension, in the order
  Tesla lists them. Rows use the profile dropdown's own row style (`ProfileDropdown/FooterButton`, text
  30 px in: `LabelPadding:-30,0,0,0`, as Tesla's ProfileSettings row; `ButtonView::updatePaddings` takes
  the label rect as the button rect minus the padding, so a positive value pushes the text outward).
  The dropdown opens like the profile menu, from the icon toward the screen's middle. Rows follow the stick live: a USB rescan relabels them in place.
- A tap plays that file once, as loud as it plays as the horn sound (Tesla's Horn collection volume: a
  set level that rises with speed), and closes the dropdown. A tap while a sound plays replaces it: the
  playing preview stops and the new one starts about a quarter second later.
- The dropdown most likely won't open in Reverse: `StatusBarItem::gearChanged` hides status dropdowns
  while the shift state is R (status items follow the reverse behaviour). Every other gear works.
- Tesla's limits apply, as on the Boombox screen: at most 5 files (`externalsounds/pes_usb_max_sounds`),
  `.wav` or `.mp3`, names of letters, digits and `.-_() `, up to 32 characters.
- Tesla's hidden developer actions behind this item (packet capture, ftrace, trace dump, frame meter)
  are hidden and unreachable. The SystemLoad (CPU) item that Tesla creates in the same branch is not
  created: it would show a CPU icon whenever CPU load passes a threshold.

## How it works (2026.38.6, libQtCarGUI.so.1.0.0)

The package repurposes Tesla's hidden developer status item, `TcpdumpStatusBarItem`, and its
`TcpdumpDropDownMenu`. One code blob, [`blob/qs.S`](blob/qs.S) (2071 bytes, 54 fixups), goes over
`TcpdumpStatusBarItem::updateButtonDisplay()`, which the repurposed item no longer needs. `gen.py`
holds it to 3320 bytes, Ghidra's size for the function; `.dynsym` says 4037, which `verify.py` prints.
[`blob/gen.py`](blob/gen.py) assembles it and writes the rule set, so never hand-edit the hex.

| Site | Where | Change |
|---|---|---|
| locate | `ExternalSpeakerManager::instance()` | captures the singleton pointer it tests first (`$esm`), so the blob reads the manager without ever creating it |
| blob | `TcpdumpStatusBarItem::updateButtonDisplay()` | `qs`, entry `update` at offset 0 |
| create | `StatusBar::StatusBar` | the `RuntimeEnv::instance()+9` test's `je` → `nop nop`: the item is created on every car |
| anchor | `StatusBar::StatusBar` | the item's `DropDownMenuStyle` argument loses its `xor edx,1` (3-byte nop): it gets `rightHandDrive()` like the lock and profile items instead of the inverse Tesla gives this far-right debug item |
| skip SystemLoad | `StatusBar::StatusBar` | `call operator new` → `jmp short` over the SystemLoad item's new, constructor and `addStatusItem` |
| init | `TcpdumpDropDownMenu::initUIMLLayout()` | first bytes → `jmp menu_init` |
| row 0..4 | the slots `startAutoStopVariableTcpdump`, `startStopVariableTcpdump`, `startStopVariableTouchCapture`, `togglePerfReadout`, `frameMeterTopLeft` | first bytes → `mov esi, i; jmp play` |
| retry | the slot `frameMeterBottomLeft` (now reached only through moc, by `play`'s timer) | first bytes → `jmp retry` |
| preview | `ESPreviewSound::enter()` | `call playSoundCollection` → `call preview_play` |

Blob entries: `update` +0x0, `menu_init` +0xa5, `menu_refresh` +0x1a9, `play` +0x239, `retry` +0x2b5,
`preview_play` +0x3ab.

- **`update`** (the item's `updateButtonDisplay()`): sets both icon views to the speaker glyph and
  reads the manager through `$esm`. If the manager exists, it connects
  `collectionSoundsUpdated()` → `updateButtonDisplay()` with `Qt::UniqueConnection`, so this is a no-op
  once connected, and shows the item iff the USB list is non-empty. If the manager doesn't exist yet,
  it hides the item and re-runs in 2 s (`QTimer::singleShot`). It then shows/hides the dropdown's
  `+0x8b0` view like the stock code, and refreshes the rows (`menu_refresh` on `item+0x40`, the menu).
- **`menu_init`**: finds the 11 `ButtonView` slots of `TcpdumpDropdownContent` the stock way
  (`getSubViewByUIMarkupName` + `__dynamic_cast`) and hides all of them. It keeps the first five as rows
  (`menu+0x968..+0x988`), gives each the profile row style and connects its `tapped(ControlBase*)` to
  slot i.
- **`menu_refresh`**: row i shows `QFileInfo::completeBaseName()` of Tesla's accepted USB file i
  (`manager+0x38`, a `QList<QFileInfo>`); unused rows hide.
- **`play`** (row i tapped): re-checks i against the current list, then `dismiss()`es the dropdown.
  - With the speaker state machine in ESNormal (`inNormalState()`, state 0), it previews right away.
    It sets the manager's dynamic property `qsPendingUsbSound` = i + 1, calls
    `previewSoundCollection(Horn)`, and sets the property back to 0. `ESNormal::preview` enters
    ESPreviewSound synchronously (`ExternalSpeakerSM::goState` calls `leave()`/`enter()` inline), so
    the arm is used up inside that call and never outlives it.
  - Otherwise something plays. If it's a preview (states 1-3, `inPreviewState()`), `play` calls
    `stopPreview()`, as the Boombox screen's preview button does. That goes through ESStoppingMedia,
    whose `preview()` is the unhandled base. `stopMedia()` returns to ESNormal 150 ms later. `play`
    then keeps i + 1 in `menu+0x990` and fires `frameMeterBottomLeft()` once after 250 ms
    (`QTimer::singleShot`).
- **`retry`**: takes and clears `menu+0x990`, re-checks the row against the list, and previews it the
  same way if the speaker is back in ESNormal. Otherwise (a honk, the megaphone, a slow stop) it gives up
  quietly.

## How it plays

The owner's rule (2026-11-29): **the honk path stays Tesla's bytes.**

Every Tesla play path plays a collection's *saved* sound: `ExternalSoundCollection::getSavedSound()`
reads the persisted saved-sound DataValue at `collection+0x30` (for the Horn collection,
`GUI_pesTheChosenHorn`). `playSoundCollection(c, idx)`'s idx only picks a variant inside that sound.
A honk runs `ESHornSound::enter` → `playHorn` → `playSoundCollection` → `tryPlayCurrentSource` →
`getSavedSound`. So the menu does not touch that chain. It hooks only the preview path:

1. `play` (or `retry`) arms `qsPendingUsbSound`, asks Tesla's speaker state machine for a preview of
   the Horn collection, and disarms.
2. When the preview state starts, `ESPreviewSound::enter` calls `preview_play(manager, collection, -1)`
   instead of `playSoundCollection`. Not armed: tail-jump to the stock `playSoundCollection`, so
   Boombox-screen previews are unchanged. Armed: clear the property (one tap, one play), re-check the
   row against the list, look up `"USB<i>"` with `getSoundSource`, and run Tesla's own steps with that
   sound in place of the saved one. `updateUSBSounds` builds one `ExternalSound` per file, type 0x20,
   and keeps `USB0`..`USB4` even for empty slots, so the lookup never misses; the row re-check is what
   guards a changed stick. The steps:
   - `setCurrentPlayingSource(collection)` and `setCurrentSoundID(-1)`, as `playSoundCollection` does;
   - `tryPlayCurrentSource()`'s USB branch: the sound's id into `manager+0xb0`
     (`idForExternalSound`), `GUI_externalSpeakerMediaActive` = true, `manager+0xa8` = 1 (waiting for
     media confirmation), then `playUSBAudio(path, false)`.

   Its telemetry (`markToyboxUse("pes_mode")`, `GUI_externalSpeakerWasPlayed`) is skipped.
3. Tesla's own media-confirmation, routing and stop handling take it from there, as for a preview.

Loudness: `setCurrentSoundID(-1)` points `manager+0x150` at the Horn collection's *saved* sound, and
`setExternalSpeakerDbForPlayingSound` takes the starting dB and the speed ramp from it (unless the
collection has a fixed dB). On this firmware every Horn source is -15 dB, so the menu sound plays at
the level a USB horn sound gets.

Decomp refs (`../tesla-dump/2026.38.6/re/ghidra/decomp/libQtCarGUI.so.1.0.0.c`):
- `tryPlayCurrentSource` 2503441-2503642
- `playSoundCollection` 2503646
- `ESPreviewSound::enter` 2503691
- `setCurrentSoundID` 2500514
- `updateUSBSounds` 2504086
- `getSavedSound` 2476365
- `stopPreview` 2499394
- `stopMedia` 2499719
- `ESNormal::preview` 2493361
- `ExternalSpeakerSM::goState` 2492918

## Checks

```bash
python3 -I -B quick-sounds/blob/gen.py --check   # the rule set matches qs.S
python3 -I -B quick-sounds/blob/verify.py        # applies the change list to a copy and checks it
```

`verify.py` disassembles the patched copy and checks the following:
- every outside call or rip operand of the blob is on an allowlist, and there are no indirect branches;
- the blob writes memory only to its own stack, QString reference counts, the menu's row pointers,
  `menu+0x990` and `manager+0xa8/+0xb0`. The destination operand is taken at parenthesis depth 0, so
  indexed stores are checked;
- a prefix objdump prints on its own line (`lock`) belongs to the next instruction, so a branch into
  the middle of a locked instruction fails;
- every `previewSoundCollection` call is followed by `setProperty(QVariant(0))`, so no arm outlives it.
  The blob asks `inNormalState()` first, and `preview_play` re-checks the row against `usb_count`;
- every function a honk runs is byte-identical to Tesla's;
- each site does what the table above says;
- the blob names all 11 template slots, and the row style exists in `styles-common.conf`.

PLT stubs are named through their GOT slot and `.rela.plt`, never through objdump's labels.

## Car checks (pending)

**Parked:**
- C1: the icon shows with the stick in at UI start, and looks right in both themes.
- C2: the icon hides without the stick; nothing plays at UI start, on insertion or on opening the menu.
- C3: rows update while the menu is open.
- C4: a stale row after pulling the stick does nothing. Also tap within about 1 s of pulling it, before
  the rescan ends: nothing is heard, and the next tap after the rescan works.
- C5: plays once, a second tap replaces it (about a quarter second later), and the menu closes. Also
  tap right as a sound ends.
- C6: with the Horn sound set to USB file 1, play file 3 from the menu, then honk: file 1 plays, and
  the settings are unchanged.
- C7: uninstalling restores stock after a UI restart.

**Drive:**
- D1: plays when stationary in D, then at walking pace.
- D2: a tap at the P→D shift doesn't crash, and the next tap plays.
- D3: in R, check whether the dropdown opens at all (expected: it does not).

## Notes (from the 2026-11-29 review, not changed)

- The icon is Tesla's 40×40 `volume/speaker_icon.png` per theme, with no `2560_1600` variant; the status
  icons are 30×30 and 41×41. If it looks off next to them in C1, the fallback is to ship sized icons over
  the item's own `status/icon_tcpdump_*` files.
- While the manager doesn't exist, each non-timer `update` starts its own 2 s retry chain. The manager is
  created early (`CenterDisplay::initManagers`), so this should never stack up.
- The row style is the profile dropdown's footer-button style plus an inline `LabelPadding`; C1 judges
  the look.

## Files

- `blob/qs.S`: the blob source.
- `blob/gen.py`: writes the rule set.
- `blob/verify.py`: the offline checks.
- `coilshift/io.github.ivan-prodanov.quick-sounds/`: the package (`coilshift.json` + `rules/quick_sounds.json`).
  `tools/build.sh` builds it into `dist/public/`.
