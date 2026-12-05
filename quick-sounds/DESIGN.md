# Quick Sounds: design (approved 2026-11-29)

> **Changed since approval** (the current behaviour is in [README.md](README.md)):
> - **Rows (1.0.4):** Megaphone and Music outside toggles and a Fart row come before the USB sounds.
>   That replaces the non-goal "Tesla's built-in Boombox sounds in the list" for these three.
> - **Icon (1.0.4):** it shows whenever the speaker manager exists, with or without the stick, since the
>   first three rows need none. That replaces "the icon shows only while the stick has at least one
>   Boombox sound".
> - **Play path and loudness (1.0.2, 1.0.3; owner: "outside only"):** sounds play through Tesla's
>   outside-only fart player at 0 dB, with a loudness chain in the pipeline. They no longer go through
>   the media player, and the level no longer rises with speed. That replaces the two play routes, the
>   loudness call and "Whatever the cabin audio does" below.
> - **Drive:** the fart player is gated by `inDrivingGear`; the installed fart-in-drive lifts it. That
>   replaces "it should need no Drive patch".
> - **Megaphone (1.0.4; owner: "yes everywhere"):** the package overlays `/usr/bin/megaphone` with a copy
>   that adds the loudness chain, for the Toybox megaphone too.
> - **Music outside through the chain (1.0.5)** failed on the car and was rolled back in 1.0.6:
>   [MUSIC-OUTSIDE.md](MUSIC-OUTSIDE.md).

**Intent.** Play a short sound from the USB stick (for example "Bruh") once on the outside speaker,
in two taps, to defuse a traffic moment. The owner does not want to open Boombox, does not want to
change the horn sound, and wants the real horn to stay a real horn.

**Why this shape.** A steering-wheel trigger is out: the two blank Juniper wheel buttons send nothing the
MCU can see (in-car probe 2026-11-29), and the scroll hold menu has no sound option. The owner asked for
a top-bar button whose menu drops down from it, like the driver-profile menu, and picked reusing Tesla's
hidden developer top-bar item for it.

## What the owner sees

```
  🔒 <profile> ▾   🔊          12:41   LTE  ᯤ
                   ┌──────────────┐
                   │ Bruh         │
                   │ Sad trombone │
                   │ Nope         │
                   └──────────────┘
```

- A speaker icon in the top bar, among the status icons to the right of the profile name and left of
  the network icons. It follows the light and dark theme like the other status icons.
- Tap it: a dropdown opens under it, styled and animated like the profile menu. It lists the sound
  files in the USB stick's Boombox folder, one row per file, labelled with the file name without its
  extension.
- Tap a row: that sound plays **once** on the outside speaker, as loud as it does today when it is
  the horn sound (a set level that rises with speed), and the dropdown closes.
- Tap a row while a sound is still playing: the first stops and the new one plays.
- It works in every gear, parked or moving.
- The list follows the stick: add or remove a file, or swap sticks, and the menu matches. It shows
  the same USB sounds the Boombox screen's Horn Sound list shows, under Tesla's rules (see Firmware
  facts: at most 5 files, `.wav`/`.mp3`, simple names up to 32 characters).

## Goals

1. Two taps from any screen to a sound playing outside.
2. Works in Drive while moving.
3. The list is the stick's Boombox sounds as Tesla lists them, with no setup on the car.

## Non-goals

- Tesla's built-in Boombox sounds in the list (owner: USB files only).
- Looping, a volume control, reordering or renaming in the menu.
- The wheel buttons, the rear screen, 2026.8.6 (frozen, being deleted).

## Anti-goals (a failure even if the menu works)

- The real horn changes or stops working, or the Horn sound, Lock sound or Replace Horn settings
  change.
- Any chance of crashing the touchscreen UI. On this car the touchscreen is the only display, so a UI
  restart while driving drops the speed readout and turn-signal telltales until it comes back. The code
  must stay safe with no stick, an empty folder, odd file names, the Boombox screen never opened, and
  taps during a USB rescan.
- A sound plays without a row being tapped: no play on opening the menu, on a USB change or at UI start.
- Tesla's debug actions behind the hidden item (packet capture, ftrace, trace dumps, frame meter)
  become reachable. They must be gone from the menu.

## Firmware facts (2026.38.6, libQtCarGUI.so.1.0.0, ghidra addresses)

**The hidden item.**
- `StatusBar::StatusBar` (0x37daa20) creates the status items in this order: Lock, Profile, Garage,
  PhoneCall, VideoChat, Sentry, LiveVehicleLocation, ClipRecorder, Das, TeslaMic, NoiseRecording,
  BugReport, **Tcpdump + SystemLoad**, Network, Hermes, Schedule, Ecall. Tcpdump and SystemLoad are
  created only when `RuntimeEnv::instance()+9` is non-zero (check after the call at 0x37db259).
- `TcpdumpStatusBarItem::TcpdumpStatusBarItem` (0x28fa810): a 60×60 button (style
  `StatusBar/TcpdumpStatusItem`), light/dark `StatusIcon`s from `status/icon_tcpdump_white.png` and
  `_black.png`, then builds a `TcpdumpDropDownMenu` and `setDropDown`s it. It connects eight
  DataValues to `updateButtonDisplay()`.
- `TcpdumpStatusBarItem::updateButtonDisplay` (0x28f9840): shows the item only when
  `(FEATURE_tcpdumpEnabled || GUI_debugToolsMenu) && GUI_isDevelopmentCar && !GUI_demoMode`, and resets
  both icons to `status/icon_tcpdump%1.png` (`_white`/`_black`, or `_red` while a capture runs).
- `TcpdumpDropDownMenu::TcpdumpDropDownMenu` (0x3fdf3d0): instantiates the UIML template
  `TcpdumpDropdownContent` (`usr/tesla/UI/assets/uiml/tcpdump_dropdown.uiml`: 11 `ButtonView` slots in
  a 500-wide vertical column), calls `initUIMLLayout`, sets a 15 s auto-dismiss.
- `TcpdumpDropDownMenu::initUIMLLayout` (0x3fde8d0): finds each slot by name, sets its label **in
  code** (`ButtonView::setLabel`, e.g. "Eth-Capture Start") and connects `tapped(ControlBase*)` to the
  debug slots (`startAutoStopVariableTcpdump`, `startStopVariableTcpdump`, `startStopVariableTouchCapture`,
  `togglePerfReadout`, `frameMeter*`, `startStopFtracing`, `dumpTrace`). So the labels cannot come from
  UIML: dynamic file names need code.
- The 11 slots cover the firmware's USB sound cap (5, below), so a fixed set of slots, with the unused
  ones hidden, is enough.
- The slots use the style `TcpdumpDropdown/ActionButton` (`styles-M3.conf`): centred 24 pt
  secondary-colour text, 80 px tall, in a 500-wide column. That is not the profile menu's row look.

**The USB sound list.**
- `ExternalSpeakerManager` is a singleton (`instance()`) that exists from UI start, independent of the
  Boombox screen.
- `ExternalSpeakerManager::onUSBMediaChanged` (0x302bdd0) starts a `USBFileFinder` on the global thread
  pool, configured from ConfigValues `ExternalSpeakerManagerPesUsbStoragePath`, `…PesUsbDir`,
  `…PesUsbNameAllowedChars`, `…PesUsbNameMaxSafeLength` and `…CollectionMaxUsbSounds` (the count cap).
- `ExternalSpeakerManager::onUSBFilesFound` (0x30349b0) drops stale results, stores the files as a
  `QList<QFileInfo>` at `this+0x38`, calls `updateUSBSounds`, refreshes every `ExternalSoundCollection`
  (`QList` at `this+0xa0`, `updateSoundList` + `validateSavedSound`) and emits
  `collectionSoundsUpdated()`. The Boombox screen's dropdowns refresh on that signal (`updateItemsList`).

**Which list the USB files are in.** `assets/external_speaker/externalspeakercollections.json` and
`ExternalSpeakerManager::sourceTypeMap` define the collections. Index 0 is Horn, 1 Santa, 2 Emissions,
3 BoomBox, 4 Locate, 5 CustomLock.
- The Boombox-folder files exist only as entries `USB0`..`USB4` in the **Horn** collection, through its
  `"USB"` source. The Lock collection has a separate `"USBLock"` source.
- The BoomBox collection (3) is `"looping": true`, `sourceList: ["CurrentMedia"]`. The Boombox screen's
  own Boombox button loops the cabin media out the speaker and never plays a USB file.
- The cap and name rules are ConfigValues with these defaults (static initialiser near ghidra 0x303f6dd):
  - `externalsounds/pes_usb_max_sounds` = 5;
  - `pes_usb_dir` = `Boombox/`;
  - `pes_usb_sound_extensions` = `\.wav$|\.mp3$`;
  - `pes_usb_name_allowed_chars` = letters, digits and `.-_() `;
  - `pes_usb_name_max_safe_len` = 32.

**The play path.**
- Tesla's preview (`ExternalSpeakerSettings::previewPressed` → `ExternalSpeakerManager::previewSoundCollection`,
  0x302bda0) always plays a collection's *saved* sound. For the Horn collection that is
  `GUI_pesTheChosenHorn`, which this package must not change (anti-goal).
- A USB sound is finally played by `ExternalSpeakerManager::playUSBAudio` (0x302ca00), reached from
  `tryPlayCurrentSource` for source type 0x20 (decomp line ~2503441). It hands the file to
  `MediaV2::MediaWindow::playCustomMediaFile`.
- Two routes, the builder's choice, both leaving the Horn selection untouched:
  - play the file directly through the USB play call with the state the speaker manager expects;
  - borrow another collection's saved-sound slot for the duration, then restore it.
- Stopping: `ExternalSpeakerSettings::stopCurrentPreview` / `ExternalSpeakerManager::stopPreview`
  (0x302cc10).
- Volume (`ExternalSpeakerManager::updateExternalSpeakerVolume`) has two behaviours:
  - cabin-media mode follows `GUI_audioVolume`;
  - sound and horn playback starts at a fixed per-sound level and gets louder with speed
    (`gui/db_increment_per_kmph`).

**Drive.** The Drive gates found so far sit on the Boombox *screen's* buttons and switches
(`boombox-in-drive`, `horn-in-drive`). The horn-in-drive work found the playback itself is not
drive-gated (only a factory GPS geofence). Shifting into a driving gear stops whatever outside sound is
playing at that moment (stock); once in gear nothing blocks a new one. The menu calls the playback
directly and never builds the Boombox screen, so it should need no Drive patch. This is still to be
confirmed on the car.

## Constraints

- CoilShift outside package, unsigned, id `io.github.ivan-prodanov.quick-sounds`, byte rules on
  libQtCarGUI (role `browser-ui`, like `voice-button-swap`). 2026.38.6 only.
- libQtCarGUI has no int3 padding, so new code goes over dead code. Once the item is repurposed, its own
  debug code is dead: `TcpdumpDropDownMenu::initUIMLLayout` (2580 B), `TcpdumpStatusBarItem::updateButtonDisplay`
  (3320 B) and the debug slots. `voice-button-swap` is the precedent (blob over a dead function).
- The item is created when the UI starts, so a hot patch cannot add it to a running UI. The menu
  appears after the next UI restart; installing or removing the package must not crash the running UI.
- Public repo: no identifiers in files; run the leakscan before any push. Publishing restarts the car
  gateway: ask the owner before publishing.
- Resolve PLT calls with `fw at` / `fw dis`, never objdump's `<sym@plt+…>` labels (off by one entry
  on these lld PLTs).

## Approaches

1. **Reuse the hidden developer item and its dropdown (owner's pick, 2026-11-29).** Tesla's own status
   button, dropdown, animation and theming come for free; the cost is native code in libQtCarGUI to
   force it on, relabel it from the USB list and wire the taps to playback.
2. *A brand-new status item.* Same look, but it needs a new class (vtable, moc tables) written as native
   code. Much more code and risk than reusing a class that already exists. Not picked.
3. *A CoilShift tile and panel.* No native code, but it opens from the app launcher (three or more taps)
   and is not in the top bar. Fails the two-tap goal. Not picked.

Wheel-button triggers were ruled out by the in-car probe (dead caps; the hold menu would need a hold,
a scroll and a press, and gives up an existing function).

## Decided by the owner

- Trigger: a top-bar button with a dropdown like the profile menu.
- Built by reusing Tesla's hidden developer item.
- The list is the USB stick's Boombox folder files only.
- Tesla's limit of 5 USB sounds stays (2026-11-29): no change to `pes_usb_max_sounds`, so the Horn
  Sound list on the Boombox screen is unchanged too.

## My calls (the owner can override)

- Row label is the file name without its extension, in the order the Boombox screen lists the USB sounds.
- Rows look like the profile menu's rows, copied from its style, not invented. The owner asked for "a
  menu like the one with the driver profile", and the stock developer rows don't match. How to restyle
  them is the builder's choice.
- The dropdown closes after a tap. A new tap stops the current sound and plays the new one.
- Loudness is the sound-playback behaviour: the same set level, rising with speed, that the sound gets
  today as the horn sound. Not the cabin-volume behaviour, which could leave it inaudible in traffic.
  No volume control in the menu.
- Whatever the cabin audio does while a USB horn sound plays today, it does the same here.
- The icon shows only while the stick has at least one Boombox sound. No stick or an empty folder hides
  it, so there is never an empty menu and no explanatory text on screen.
- Playing from the menu leaves every saved selection as it was: Horn sound, Lock sound, Boombox and
  Replace Horn. If a route borrows a slot, it restores it before the next tap and on UI restart.
- The icon is a speaker drawn in the status-bar style: white for the dark theme, black for the light
  theme, at both resolutions the status folder ships (`status/` and `2560_1600/status/`).
- No package settings: the folder is Tesla's own Boombox folder.
- Package title "Quick Sounds", folder `quick-sounds/`.

## Left to the builder

How to force the item's creation and visibility; how to keep SystemLoad hidden (it is created in the
same branch); where the code goes and how it is laid out; how slots get their labels and how unused
slots are hidden; how the rows get the profile menu's look; when the list refreshes (on
`collectionSoundsUpdated()`, on opening the menu, or both); which of the two play routes to use; how
the icon is shipped (overlaying the hidden item's own
icon files, which nothing else uses, or pointing the item at new ones); the rule patterns.

## How we know it works

- **Offline:** `csdk rules test` on a 2026.38.6 copy. Disassemble the result and resolve every call
  through `fw at` / `fw dis`. Check that the blob only touches what it means to.
- **On the car, parked:** after a UI restart the icon appears with the stick in. The dropdown lists the
  folder's files. A tap plays once outside, a second tap replaces it, and the dropdown closes. Without
  the stick the icon is gone. The horn honks the real horn. The Boombox screen's Horn/Lock/Replace Horn
  settings are unchanged. Removing the package restores stock after the next UI restart.
- **In Drive:** stationary in D with the brake held first, then at walking pace in a safe place.
- Mind the doze window: be ready before waking the car (it re-sleeps about 5 minutes after waking).
