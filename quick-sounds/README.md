# quick-sounds

A speaker button in the touchscreen's top bar. Tap it and a dropdown lists the sounds in the USB
stick's `Boombox` folder; tap one and it plays **once** on the outside speaker, in any gear. The horn,
the Horn/Lock/Boombox sound settings and Replace Horn are not changed.

> **Status: built and offline-verified on 2026.38.6 (2026-11-29); not yet tried on the car.**
> Durable form only: CoilShift package `io.github.ivan-prodanov.quick-sounds` 1.0.0 (byte rules,
> role `browser-ui`, `live: restart`: the status bar is built when the UI starts, so the button
> shows after the next touchscreen restart). There is no `.sh` live patcher.
> Design: [DESIGN.md](DESIGN.md). Plan: [PLAN.md](PLAN.md).

## Behaviour

- The icon (Tesla's own speaker glyph, `volume/speaker_icon.png`) sits among the status icons, between
  the bug-report icon and the network icons. It shows while Tesla lists at least one USB Boombox sound
  and hides otherwise (no stick, empty folder).
- The dropdown has one row per sound, labelled with the file name without its extension, in the order
  Tesla lists them. Rows use the profile dropdown's own row style (`ProfileDropdown/FooterButton`, text
  30 px in). Rows follow the stick live: a USB rescan relabels them in place.
- A tap plays that file once, as loud as it plays as the horn sound (Tesla's Horn collection volume: a
  set level that rises with speed), and closes the dropdown. A tap while a sound plays replaces it.
- Tesla's limits apply, as on the Boombox screen: at most 5 files (`externalsounds/pes_usb_max_sounds`),
  `.wav` or `.mp3`, names of letters, digits and `.-_() `, up to 32 characters.
- Tesla's hidden developer actions behind this item (packet capture, ftrace, trace dump, frame meter)
  are hidden and unreachable. The SystemLoad (CPU) item that Tesla creates in the same branch is not
  created: it would show a CPU icon whenever CPU load passes a threshold.

## How it works (2026.38.6, libQtCarGUI.so.1.0.0)

The package repurposes Tesla's hidden developer status item, `TcpdumpStatusBarItem`, and its
`TcpdumpDropDownMenu`. One code blob, [`blob/qs.S`](blob/qs.S) (1839 bytes, 46 fixups), goes over
`TcpdumpStatusBarItem::updateButtonDisplay()` (3320 bytes), which the repurposed item no longer needs.
[`blob/gen.py`](blob/gen.py) assembles it and writes the rule set, so never hand-edit the hex.

| Site | Where | Change |
|---|---|---|
| locate | `ExternalSpeakerManager::instance()` | captures the singleton pointer it tests first (`$esm`), so the blob reads the manager without ever creating it |
| blob | `TcpdumpStatusBarItem::updateButtonDisplay()` | `qs`, entry `update` at offset 0 |
| create | `StatusBar::StatusBar` | the `RuntimeEnv::instance()+9` test's `je` → `nop nop`: the item is created on every car |
| skip SystemLoad | `StatusBar::StatusBar` | `call operator new` → `jmp short` over the SystemLoad item's new, constructor and `addStatusItem` |
| init | `TcpdumpDropDownMenu::initUIMLLayout()` | first bytes → `jmp menu_init` |
| row 0..4 | the slots `startAutoStopVariableTcpdump`, `startStopVariableTcpdump`, `startStopVariableTouchCapture`, `togglePerfReadout`, `frameMeterTopLeft` | first bytes → `mov esi, i; jmp play` |
| preview | `ESPreviewSound::enter()` | `call playSoundCollection` → `call preview_play` |

Blob entries: `update` +0x0, `menu_init` +0xa5, `menu_refresh` +0x1a9, `play` +0x239, `preview_play` +0x2df.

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
- **`play`** (row i tapped): re-checks i against the current list. It sets the manager's dynamic
  property `qsPendingUsbSound` = i + 1, calls `stopPreview()` and
  `previewSoundCollection(Horn)` (what the Boombox screen's preview button does), then `dismiss()`es
  the dropdown.

## How it plays

The owner's rule (2026-11-29): **the honk path stays Tesla's bytes.**

Every Tesla play path plays a collection's *saved* sound: `ExternalSoundCollection::getSavedSound()`
reads the persisted saved-sound DataValue at `collection+0x30` (for the Horn collection,
`GUI_pesTheChosenHorn`). `playSoundCollection(c, idx)`'s idx only picks a variant inside that sound.
A honk runs `ESHornSound::enter` → `playHorn` → `playSoundCollection` → `tryPlayCurrentSource` →
`getSavedSound`. So the menu does not touch that chain. It hooks only the preview path:

1. `play` arms `qsPendingUsbSound` and asks Tesla's speaker state machine for a preview of the Horn
   collection.
2. When the preview state starts, `ESPreviewSound::enter` calls `preview_play(manager, collection, -1)`
   instead of `playSoundCollection`. Not armed: tail-jump to the stock `playSoundCollection`, so
   Boombox-screen previews are unchanged. Armed: clear the property (one tap, one play), look up
   `"USB<i>"` with `getSoundSource` (one `ExternalSound` per file, type 0x20, built by
   `updateUSBSounds`), and run Tesla's own steps with that sound in place of the saved one:
   - `setCurrentPlayingSource(collection)` and `setCurrentSoundID(-1)`, as `playSoundCollection` does;
   - `tryPlayCurrentSource()`'s USB branch: the sound's id into `manager+0xb0`
     (`idForExternalSound`), `GUI_externalSpeakerMediaActive` = true, `manager+0xa8` = 1 (waiting for
     media confirmation), then `playUSBAudio(path, false)`.

   Its telemetry (`markToyboxUse("pes_mode")`, `GUI_externalSpeakerWasPlayed`) is skipped.
3. Tesla's own media-confirmation, routing and stop handling take it from there, as for a preview.

Decomp refs (`../tesla-dump/2026.38.6/re/ghidra/decomp/libQtCarGUI.so.1.0.0.c`):
- `tryPlayCurrentSource` 2503441-2503642
- `playSoundCollection` 2503646
- `ESPreviewSound::enter` 2503691
- `setCurrentSoundID` 2500514
- `updateUSBSounds` 2504086
- `getSavedSound` 2476365

**Known side effect (accepted by the owner):** if a tap's preview never starts, the pending sound stays
armed and the next Boombox-screen preview plays it instead. The next tap overwrites it.

## Checks

```bash
python3 -I quick-sounds/blob/gen.py --check   # the rule set matches qs.S
python3 -I quick-sounds/blob/verify.py        # applies the change list to a copy and checks it
```

`verify.py` disassembles the patched copy and checks the following:
- every outside call or rip operand of the blob is on an allowlist, and there are no indirect branches;
- the blob writes memory only to its own stack, QString reference counts, the menu's row pointers and
  `manager+0xa8/+0xb0`;
- every function a honk runs is byte-identical to Tesla's;
- each site does what the table above says;
- the blob names all 11 template slots, and the row style exists in `styles-common.conf`.

PLT stubs are named through their GOT slot and `.rela.plt`, never through objdump's labels.

## Car checks (pending)

**Parked:**
- C1: the icon shows with the stick in at UI start, and looks right in both themes.
- C2: the icon hides without the stick; nothing plays at UI start, on insertion or on opening the menu.
- C3: rows update while the menu is open.
- C4: a stale row after pulling the stick does nothing.
- C5: plays once, a second tap replaces it, and the menu closes.
- C6: with the Horn sound set to USB file 1, play file 3 from the menu, then honk: file 1 plays, and
  the settings are unchanged.
- C7: uninstalling restores stock after a UI restart.

**Drive:**
- D1: plays when stationary in D, then at walking pace.
- D2: a tap at the P→D shift doesn't crash, and the next tap plays.

## Files

- `blob/qs.S`: the blob source.
- `blob/gen.py`: writes the rule set.
- `blob/verify.py`: the offline checks.
- `coilshift/io.github.ivan-prodanov.quick-sounds/`: the package (`coilshift.json` + `rules/quick_sounds.json`).
  `tools/build.sh` builds it into `dist/public/`.
