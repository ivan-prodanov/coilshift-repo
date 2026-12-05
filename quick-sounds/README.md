# quick-sounds

A speaker button in the touchscreen's top bar. Its dropdown holds:
- **Megaphone**, a toggle;
- **Music outside**, a toggle;
- **Music outside (beta)**, a toggle: the same, but as loud as the menu sounds;
- **Fart**;
- your USB `Boombox` sounds.

The Fart and USB sounds play **once on the outside speaker only**, at full volume, through a loudness chain
(in gear too, with fart-in-drive installed). The megaphone gets the same chain everywhere. The horn, the
Horn/Lock/Boombox sound settings and Replace Horn are not changed.

> **Status: 1.1.1 published 2026-12-05: Music outside (beta), not yet tried on the car (1.1.0
> published the same day, an hour earlier). 1.0.8 published 2026-12-05 (owner: the megaphone "works
> perfectly").**
> - 1.0.0 to 1.0.3 (the USB rows only) were published 2026-11-29 and tested parked; the owner calls
>   1.0.3's loudness perfect.
> - 1.0.4 added the Megaphone, Music outside and Fart rows, and the megaphone overlay (published
>   2026-11-30, never installed on the car).
> - 1.0.5 (Music outside through the chain, a `gst-launch` relay) crashed the touchscreen on the car
>   when Music outside was tapped, and its capture cannot open there. 1.0.6 is 1.0.4's code again. What
>   happened and what a working version needs: [MUSIC-OUTSIDE.md](MUSIC-OUTSIDE.md).
> - 1.0.6 on the car (2026-12-04/05): the USB rows and Fart are loud enough, Music outside works, and
>   the megaphone is silent everywhere. The overlay bound the script from the package tree on `/var`,
>   which the car mounts `noexec`, and a bind keeps that flag, so runit could not start the megaphone.
>   1.0.7 binds an executable copy in `$CSDK_RUN` instead (see How it works). Its menu bytes are
>   1.0.6's.
> - 1.0.8 (owner: "Raise it now", before hearing 1.0.7): the megaphone tops out at 0 dB, the menu
>   sounds' level, instead of Tesla's -5 dB. One more byte-rule site (see How it works).
> - 1.1.0 (owner: "Yes, build it", 2026-12-05): a second Music outside row, **Music outside (beta)**,
>   to compare with the first: Tesla's own Music outside (cabin at its volume, the wheel on the
>   outside level) with the outside copy through the loudness chain, played by a new root service.
>   The recipe was proven by hand over SSH first ("yes, works"). Design:
>   [MUSIC-OUTSIDE-BETA.md](MUSIC-OUTSIDE-BETA.md); plan: [PLAN-music-outside-beta.md](PLAN-music-outside-beta.md).
> - 1.1.1 (the final review of 1.1.0, published right after it): the service no longer asks audiod
>   for its streams while Music outside is off (audiod writes every `stream-dump` to its syslog,
>   6.7 KB each, measured on the car), keeps a stream it moved until QtCar and audiod answer, and
>   follows a switch away from FM when audiod keeps the FM stream on. Menu bytes unchanged.
> - Next: car checks B1-B7 below, with the crash watcher armed (`/run/claude-qs-watch`).
>
> Durable form only: CoilShift package `io.github.ivan-prodanov.quick-sounds` (byte rules, role
> `browser-ui`, `live: restart`: the status bar is built when the UI starts, so the button shows after
> the next touchscreen restart; plus an overlay of `/usr/bin/megaphone`). There is no `.sh` live patcher.
> Design: [DESIGN.md](DESIGN.md) (the approved USB-only design; what changed since is listed at its top).
> Plan: [PLAN.md](PLAN.md).

## Behaviour

- **Icon.** Tesla's own speaker glyph (`volume/speaker_icon.png`), placed among the status icons
  between the bug-report icon and the network icons. It shows whenever the speaker manager exists:
  Megaphone, Music outside and Fart need no USB stick.
- **Megaphone** (row 0) calls Tesla's own `startMegaphone()` / `stopMegaphone()`, the Boombox screen's
  calls: the mic opens, media pauses, and it stops cleanly.
  - The row reads "Stop megaphone" while `GUI_megaphoneActive` is set, also when the megaphone was
    started from the Boombox screen.
  - The package overlays Tesla's `/usr/bin/megaphone` (a `gst-launch` pipeline from `pcm.megaphone_voice`
    through its echo, reverb and pitch to the `megaphone` node) with a copy that adds the loudness chain
    before the sink, with gentler gain (`volume` x4) for a live mic.
  - The CoilShift daemon binds it (`PUT /v1/overlays/megaphone`), keeps Tesla's pristine copy, and
    reverts on remove. Escalator's `restart-megaphone` execs the script afresh at each start, so the
    Toybox megaphone gets the chain too (owner: "yes everywhere").
  - If the overlay can't be made executable, the package drops it and Tesla's own megaphone runs:
    the megaphone is never left dead.
  - **Level.** The megaphone tops out at 0 dB, the menu sounds' level, not Tesla's -5 dB. It starts
    at the top (`ESMicrophone::enter` sets the volume to 7, above the top level 6). The volume wheel
    still scales it, from -25 dB at 0 through -15 dB at 4 up to 0 dB at 6. This takes a touchscreen
    restart, like the menu.
- **Music outside** (row 1) is Tesla's own Boombox music mode: `previewSoundCollection(BoomBox)`
  (looping CurrentMedia, what the Boombox screen's own button previews) and `stopPreview()`.
  - The row reads "Stop music outside" while the speaker is in a preview state other than the
    megaphone. That also covers a sound preview started on the Boombox screen (state 1,
    `ESPreviewSound`), so the label is wrong while one plays; a tap then stops that preview. Checking
    state 3 (`ESPreviewCurrentMedia`) or `GUI_externalSpeakerMediaActive` instead would fix it.
  - It does not go through the chain: Tesla's music isn't a pipeline we run, so that needs a live
    capture. 1.0.5 tried and failed: [MUSIC-OUTSIDE.md](MUSIC-OUTSIDE.md).
- **Music outside (beta)** (row 2) starts and stops the same Tesla mode as row 1, so the cabin keeps
  playing at the volume it had and the scroll wheel sets only the outside level (Tesla's -25 / -15 /
  0 dB). The difference is outside: the copy there goes through the loudness chain, about 12 dB louder
  on average (music measured at -15 dB in, -2 / -1 dB out).
  - The row also enables an audiod stream as a marker: `games`, owned by `qs-music-beta`, on the
    exterior. The package's service (`bin/qs-music-beta.sh`) acts on it while QtCar's
    `MEDIA_streamSink` is 2 (exterior): it tells audiod the music stream QtCar put outside is
    cabin-only, and plays a copy on `games` through the chain (`pw-record` on the music sink's
    monitor → `gst-launch-1.0` → `pw-play`). `games` is `ROLE_GAME`: it goes out on MEDIA1 without
    muting the cabin, which a `ROLE_MEGAPHONE` stream (fart, megaphone, tirefillassist…) would.
  - The rows read "Stop music outside" / "Stop music outside (beta)" for the row that started it
    (`menu+0x9b0`). Tapping the other row while it plays hands over without a gap: only the marker
    changes. Either Stop, or the Boombox screen's own button, ends it.
  - A source switch is followed (QtCar puts the new stream outside; the service moves it and the
    copy follows). FM/XM radio has no pcm to tap: Tesla's own copy plays.
  - When it ends, the copy stops within half a second and the music stream goes back to the sink
    QtCar wants (when QtCar or audiod doesn't answer, on a later tick). A UI restart or a QtCar that
    stops answering ends it too.
- **Fart** (row 3) plays through the fart player with `qsPendingUsbSound` = 0x100: `fart_command` calls
  Tesla's own `getCommand()` (its saved or random fart), then splices the chain in with
  `QString::replace(" ! audioconvert ! audioresample ! ", " ! audioconvert ! audio/x-raw,format=F32LE !
  <chain> ! audioconvert ! audioresample ! ")`, and sets 0 dB. Emissions and wheel farts stay stock.
- **Dropdown.** It opens like the profile menu, from the icon toward the middle of the screen. It lists
  Megaphone, Music outside, Music outside (beta) and Fart, then one row per USB sound, labelled with the file name without its
  extension, in the order Tesla lists them. The USB rows follow the stick live: a USB rescan relabels
  them in place.
  - Rows use the profile dropdown's own row style (`ProfileDropdown/FooterButton`) with the text 30 px
    in (`LabelPadding:-30,0,0,0`, as Tesla's ProfileSettings row).
  - `ButtonView::updatePaddings` takes the label rect as the button rect minus the padding, so a positive
    value pushes the text outward.
- **A tap** on any row closes the dropdown. On Fart or a USB row, the sound plays once, **outside
  only**, through Tesla's outside-only sound player (the one the fart, lock and Summon sounds use), at
  Tesla's maximum outside level (0 dB; Tesla's megaphone tops out at -5 dB, ours at 0). Nothing goes to the cabin
  speakers, and the media volume doesn't matter. A tap while a sound plays replaces it at once. Sounds
  stop after 15 s at most: audiod's built-in auto-stop for the fart, lock and phone-left-behind streams.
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
- **Gears.**
  - In gear the outside sound player is gated by `inDrivingGear`. On this car the installed
    **fart-in-drive** package (its gate 3) lifts that, so Fart and USB sounds play while driving too.
    Without it, they play only in Park.
  - Megaphone and both Music outside rows are Tesla's own speaker states (`ESMicrophone`, `ESPreviewCurrentMedia`).
    Their `driveCycle()` moves the speaker to `ESStoppingMedia`, so a shift into gear most likely ends
    them, as on the Boombox screen. Whether a tap starts them while in gear is unchecked.
- **Reverse.** The dropdown most likely won't open in Reverse: `StatusBarItem::gearChanged` hides status
  dropdowns while the shift state is R.
- **Tesla's limits.** As on the Boombox screen: at most 5 files (`externalsounds/pes_usb_max_sounds`),
  `.wav` or `.mp3`. A name may hold only letters, digits (`QChar::isLetter` / `isDigit`, so accented
  letters too) and `.-_() ` (`pes_usb_name_allowed_chars`), up to 32 characters.
- **Hidden items.** Tesla's developer actions behind this item (packet capture, ftrace, trace dump,
  frame meter) are hidden and unreachable. The SystemLoad (CPU) item that Tesla creates in the same
  branch is not created: it would show a CPU icon whenever CPU load passes a threshold.

## How it works (2026.38.6, libQtCarGUI.so.1.0.0)

The package repurposes Tesla's hidden developer status item, `TcpdumpStatusBarItem`, and its
`TcpdumpDropDownMenu`. Two code blobs, sharing [`blob/common.h`](blob/common.h):
- [`blob/qs.S`](blob/qs.S) (2270 bytes, 45 fixups) over `TcpdumpStatusBarItem::updateButtonDisplay()`,
  which the repurposed item no longer needs: the item, the labels, the sound rows;
- [`blob/qs2.S`](blob/qs2.S) (1415 bytes, 24 fixups) over `TcpdumpDropDownMenu::initUIMLLayout()`, which
  it replaces: the dropdown's layout and the two Music outside rows.

`gen.py` holds each blob to Ghidra's size for its host (3320 and 2580 bytes; `.dynsym` says 4037 and
2803, which `verify.py` prints). [`blob/gen.py`](blob/gen.py) assembles both and writes the rule set, so
never hand-edit the hex.

| Site | Where | Change |
|---|---|---|
| locate | `ExternalSpeakerManager::instance()` | captures the singleton pointer it tests first (`$esm`), so the blob reads the manager without ever creating it |
| blob | `TcpdumpStatusBarItem::updateButtonDisplay()` | `qs`, entry `update` at offset 0 |
| create | `StatusBar::StatusBar` | the `RuntimeEnv::instance()+9` test's `je` → `nop nop`: the item is created on every car |
| anchor | `StatusBar::StatusBar` | the item's `DropDownMenuStyle` argument loses its `xor edx,1` (3-byte nop), so it gets `rightHandDrive()` like the lock and profile items |
| skip SystemLoad | `StatusBar::StatusBar` | `call operator new` → `jmp short` over the SystemLoad item's new, constructor and `addStatusItem` |
| blob | `TcpdumpDropDownMenu::initUIMLLayout()` | `qs2`, entry `menu_init` at offset 0 |
| rows 0, 3..8 | the slots `startAutoStopVariableTcpdump`, `togglePerfReadout`, `frameMeterTopLeft`, `frameMeterBottomLeft`, `frameMeterBottomRight`, `frameMeterClose`, `startStopFtracing` | first bytes → `mov esi, i; jmp play` |
| rows 1, 2 | the slots `startStopVariableTcpdump`, `startStopVariableTouchCapture` | first bytes → `jmp qs2+music_toggle` / `jmp qs2+beta_toggle` |
| refresh | `TcpdumpDropDownMenu::dumpTrace()` | first bytes → `jmp menu_refresh` (connected to the manager's `stateChanged()`, so the toggles' labels follow) |
| fart hook | `FartSoundPlayer::getCommand()` | its first 7 bytes (`push r15; push r14; mov r15,rdi`) → `jmp fart_command; nop; nop` |
| megaphone 0 dB | the static initializer that registers `ExternalSpeakerMaxExternalDBMegaphone` (unnamed; scope `sections: exec`, pinned by that value's GOT slot) | its default's 8-byte load `vmovsd xmm0,[rip+-5.0]` → `vxorps xmm0,xmm0,xmm0` + 4-byte nop: default 0.0 |

**The megaphone's top level** is the ConfigRealValue `externalsounds/max_external_db_megaphone`
(default -5.0; its siblings `min_`/`mid_external_db_megaphone` are -25 and -15).
`ExternalSpeakerManager::setExternalSpeakerDbFromVolumeControl` (decomp 2502275) maps the volume onto
them while `GUI_megaphoneActive` is set. All three are registered with env 1. A fused car reads only
env-3 keys from `settings.conf` (the country key `nav/forceCountryCode` is env 3), so a settings
override would be ignored there, and the default is what applies. The default is loaded from a
`.rodata.cst8` constant that five unrelated functions share (HVAC seat heaters, two camera
functions, two cluster functions). So the patch changes the load in the registration, never the
constant. `verify.py` checks:
- there is exactly one such registration (`mov edx,1; mov rsi,r12; mov rdi,[GOT of the value]`);
- its key string is right;
- stock loads -5.0, and the patched code loads 0.0;
- the shared constant is unchanged.

Rows: 0 Megaphone, 1 Music outside, 2 Music outside (beta), 3 Fart, 4..8 USB sounds 0..4.

Blob entries: `qs`: `update` +0x0, `menu_refresh` +0x9f, `play` +0x293, `fart_command` +0x35c.
`qs2`: `menu_init` +0x0, `music_toggle` +0x104, `beta_toggle` +0x108.

- **`update`** (the item's `updateButtonDisplay()`; also run by the eight DataValues the item's
  constructor connects):
  - sets both icon views to the speaker glyph, and reads the manager through `$esm`;
  - if the manager exists: connects `collectionSoundsUpdated()` → `updateButtonDisplay()` with
    `Qt::UniqueConnection` (a no-op once connected), and shows the item;
  - if not: hides the item and re-runs in 2 s;
  - then shows or hides the dropdown's `+0x8b0` view like the stock code, and calls `menu_refresh`.
- **`menu_init`** (`qs2`, the menu's `initUIMLLayout()` itself):
  - finds the 11 `ButtonView` slots of `TcpdumpDropdownContent` the stock way
    (`getSubViewByUIMarkupName` + `__dynamic_cast`) and hides all of them;
  - keeps the first nine as rows (`menu+0x968..+0x9a8`), gives each the profile row style, and
    connects its `tapped(ControlBase*)` to slot i.
  - The row pointers sit inside the twelve fields `menu+0x960..+0x9bf` that the menu's constructor
    zeroes (the menu is 0x9e0 bytes; a `SingleShotTimer` follows at `+0x9c0`).
  - Tesla's own label updaters (`updateEthTraceButtonDisplay`, `triggerStartStopButtonText`,
    `touchTriggerStartStopButtonText`, `updateFtraceButtonDisplay`) are connected only from the stock
    `initUIMLLayout()`, so nothing else relabels the rows. That matters for `menu+0x9b0`, the
    Music outside flag: stock kept the Ftrace button there, and `updateFtraceButtonDisplay` reads it
    as a `ButtonView*`; only the stock `initUIMLLayout()` connects that slot (`verify.py` checks the
    string's only reference).
- **`menu_refresh`**:
  - connects the manager's `stateChanged()` → the menu's `dumpTrace()` (now `menu_refresh`), with
    `Qt::UniqueConnection`;
  - row 0: "Megaphone", or "Stop megaphone" while `GUI_megaphoneActive` is set;
  - rows 1 and 2: "Music outside" and "Music outside (beta)". While `inPreviewState()` holds and the
    megaphone is off, the row that started it (`menu+0x9b0`: 0 row 1, 1 row 2) reads "Stop music
    outside" / "Stop music outside (beta)";
  - row 3: "Fart";
  - rows 4..8: `QFileInfo::completeBaseName()` of Tesla's accepted USB file i (`manager+0x38`, a
    `QList<QFileInfo>`, at most 5 counted); unused rows hide.
- **`play`** (row i tapped), with no manager just the dismiss:
  - row 0: `stopMegaphone()` while `GUI_megaphoneActive` is set, else `startMegaphone()`;
  - rows 1 and 2 never get here (their slots go to `qs2`);
  - row 3 and rows 4..8, in order:
    1. for a USB row, re-checks it against the current list;
    2. `stopAllSoundPlayers()`;
    3. sets the manager's dynamic property `qsPendingUsbSound` = 0x100 for Fart, or the USB index + 1;
    4. `playSoundFromType(5)` (the fart player);
    5. sets the property back to 0;
  - then `dismiss()`es the dropdown.
- **`music_toggle` / `beta_toggle`** (`qs2`, rows 1 / 2) → `music_row` with the row's choice (0 / 1):
  - Music outside on (a preview state, not the megaphone) and started by this row: flag 0,
    `stopPreview()`, then for the beta the marker off. Tesla's music goes off first, so the service
    puts the stream back on the sink QtCar has just chosen (cabin).
  - On, started by the other row: flag and marker follow this row, Tesla's music keeps playing;
    `dumpTrace()` (= `menu_refresh`) redraws the labels, since no `stateChanged()` comes.
  - Off: flag = this row, `previewSoundCollection(getSoundCollection("BoomBox"))`, then for the beta
    the marker on.
  - The marker is `Audio::asyncStreamEnable("qs-music-beta", "games", on, Exterior, 0, false)` on the
    manager's `Audio` (`+0x10`), the call Tesla's sound players make, skipped while `GUI_audioReady`
    is false (their guard). Then `dismiss()`.
- **The service** (`bin/qs-music-beta.sh`, CoilShift `service` hook `musicbeta`, root, restart
  always), every 250 ms while a marker is on or the beta runs, every second otherwise:
  - reads QtCar's `MEDIA_streamSink` from `com.tesla.CenterDisplay` (the vehicle process answers
    `(false, '')` for it), and `audioctl stream-dump` only while Music outside is on (sink 2) and a
    few seconds after, while a marker waits or the beta runs: audiod writes every dump to its syslog
    (6.7 KB each), so with Music outside off audiod isn't asked;
  - beta on = `games` enabled by `qs-music-beta` and `MEDIA_streamSink` 2. Then every `ROLE_MUSIC`
    stream with a pcm on `SINK_EXTERIOR` gets `audioctl stream <owner> enable <stream> cabin` (QtCar
    still believes it is outside, so the cabin volume stays frozen and the wheel keeps driving
    `sink-volume exterior`), and the relay runs on its pcm:
    `pw-record --target <pcm> … -P '{ stream.capture.sink=true }' -` → `gst-launch-1.0 -q fdsrc fd=0 !
    rawaudioparse … ! <chain> ! … fdsink fd=1 sync=false` → `pw-play --target games … -`, three
    processes over two FIFOs in `$CSDK_RUN`. The `chromium-app` sink's monitor has no
    `monitor.channel-volumes`, so the capture is full scale whatever the wheel says. A source switch
    re-swaps and moves the relay; a dead relay restarts (5 a minute, then Tesla's copy plays).
  - otherwise the relay stops and the stream goes back to QtCar's sink (exterior while
    `MEDIA_streamSink` is 2, else cabin), watched for 3 s for a late sink change. If Music outside
    ended elsewhere while the marker stayed, the marker goes off too; a marker that never sees sink 2
    goes off after 5 s; an Arcade game taking `games` ends the beta without touching it. On stop it
    cleans up the same way; a run that died leaves the stream's name in `$CSDK_RUN`, and the next
    run puts it back.
  - Events go to `$CSDK_RUN/events.log` (`/run/coilshift/pkgs/io.github.ivan-prodanov.quick-sounds/`),
    the relay's stderr to `relay.err` next to it.
- **`fart_command`**:
  - **Armed for a USB sound:** takes the arm and re-checks the row. It looks up Tesla's sound `USB<i>`
    (`getSoundSource`, type 0x20) for the file's path and returns Tesla's fart pipeline for it with the
    chain, `gst-launch-1.0 filesrc location="<path>" ! queue ! decodebin ! audioconvert !
    audio/x-raw,format=F32LE ! <chain> ! audioconvert ! audioresample ! alsasink device="fart"`. The
    path is quoted because names may hold spaces; quotes, `%` and `!` can't occur in an accepted name.
    It calls `setExternalSpeakerDbValue(0.0)`. If the file is gone it returns an empty command, which
    `QProcess` cannot start; the player resets on its `error()` signal.
  - **Armed for Fart (0x100):** takes the arm, runs Tesla's own `getCommand()` through the trampoline
    (its saved or random fart), splices the chain in with `QString::replace`, and sets 0 dB.
  - **Not armed:** restores every register it used, replays the 7 replaced bytes and jumps to
    `getCommand()+7`, so a real fart is Tesla's code.
- **Megaphone overlay** (`hooks/apply.sh`, phase late):
  - It copies `bin/megaphone` to `$CSDK_RUN/megaphone` (mode 0755, rewritten in place when the bytes
    differ) and calls `PUT /v1/overlays/megaphone` with target `/usr/bin/megaphone` and that copy as
    the source.
  - Why a copy: the package tree is on `/var`, mounted `noexec,nosymfollow`, and a bind keeps its
    source's mount flags. 1.0.4-1.0.6 bound `$CSDK_PACKAGE_DIR/bin/megaphone`, and the car showed
    `/usr/bin/megaphone` mounted `noexec` (2026-12-05), so runit's `chpst … /usr/bin/megaphone` could
    never run it. `$CSDK_RUN` is on `/run` (tmpfs, exec), where CoilShift's own packages keep their
    overlay sources too.
  - `/run` is wiped at boot and the overlay is boot-scoped. CoilShift runs the apply hook again at every
    boot (close-on-lock's marker was written 3 min after a boot), so both come back together.
  - The hook reads `/proc/1/mountinfo`, where runit lives. An update over 1.0.6 finds that noexec bind
    and deletes it before the `PUT`. If the result is still `noexec`, or the `PUT` fails, it deletes
    the overlay and logs a warning, so Tesla's own megaphone runs. It never fails the package.
  - `hooks/remove.sh` deletes the overlay and the copy, and turns the Music outside (beta) marker
    off if `qs-music-beta` owns `games`.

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
- `inPreviewState` 2499607 (states 1-3); the state ids `ES*::state_id()` 2495091-2495276; the
  states' slots in `ExternalSpeakerSM::ExternalSpeakerSM` 2490803; `ESMicrophone::driveCycle` 2494042,
  `ESPreviewCurrentMedia::driveCycle` 2494106
- `TcpdumpDropDownMenu::TcpdumpDropDownMenu` 5654749 (zeroes `+0x960..+0x9bf`)
- `USBFileFinder::validateFilename` 2551220

## Checks

```bash
python3 -I -B quick-sounds/blob/gen.py --check   # the rule set matches qs.S and qs2.S
python3 -I -B quick-sounds/blob/verify.py        # applies the change list to a copy and checks it
quick-sounds/test/hooks.sh                       # the megaphone overlay hooks, on a stub car API
quick-sounds/test/music-beta.sh                  # the Music outside (beta) service, on a fake car (~45 s)
```

`test/music-beta.sh` runs the service against a fake `audioctl` (stream-dump's own format), a fake
`gdbus` and fake relay programs, playing QtCar and the row itself. Its cases: idle, start (the exact
relay commands), source switch, the stock row taking over, Music outside stopped elsewhere, the
restore race and its guard window, an unreadable `MEDIA_streamSink`, the stale-marker grace, an Arcade
takeover, a dead relay, audiod not answering, stop, radio (and FM left on by audiod after a switch),
a beta end QtCar doesn't answer, a restart's restore, and the remove hook's marker cleanup. Idle, it
checks that audiod isn't asked at all.

`test/hooks.sh` runs the hooks against a stub car API and a fake `/proc/1/mountinfo`:
- a fresh install binds the 0755 copy;
- an update over 1.0.6's noexec bind deletes it first;
- a bind that is still `noexec`, or a failed `PUT`, falls back to Tesla's megaphone with a warning;
- a changed script is rewritten in place;
- remove drops the overlay and the copy.

Run against the 1.0.6 hook, it fails 8 of its checks.

`verify.py` disassembles the patched copy and checks:
- **Reach:** every outside call or rip operand of the blob is on an allowlist, and there are no
  indirect branches.
- **Writes:** the blob writes memory only to:
  - its own stack;
  - QString reference counts;
  - the menu's row pointers and its Music outside flag (`qs2`);
  - the returned QString's slot.

  The destination operand is taken at parenthesis depth 0, so indexed stores are checked too.
- **Prefixes:** a prefix objdump prints on its own line (`lock`) belongs to the next instruction, so a
  branch into the middle of a locked instruction fails.
- **Entries:** each entry exists and starts an instruction; `qs2` sits at `initUIMLLayout()` with
  `menu_init` at offset 0.
- **Music outside (beta):** the toggles pass 0 / 1 to `music_row`; it calls Tesla's preview pair, the
  marker, `dumpTrace` and `dismiss`, stops Tesla's music before the marker and starts it before the
  marker; the stream call's arguments (client `qs-music-beta`, stream `games`, sink 2, the manager's
  `Audio`, the `GUI_audioReady` guard); no blob names 1.0.5's stream or Tesla's client; the two menu
  fields (`+0x9a8`, `+0x9b0`) are zeroed by the constructor and used by no stock code that still runs.
- **`play`:**
  - it calls `stopAllSoundPlayers`, the arm, `playSoundFromType(5)` and the disarm, in that order;
  - it calls Tesla's `startMegaphone` and `stopMegaphone` for the Megaphone toggle, and no longer
    `previewSoundCollection` (the Music outside rows are `qs2`'s).
- **`fart_command`:**
  - it takes the arm, re-checks the row and sets the level to 0 dB;
  - its fallback replays exactly `push r15; push r14; mov r15,rdi` and jumps to `getCommand()+7`;
  - the USB command is Tesla's fart pipeline with the path quoted and the chain (high-pass, compressor,
    gain, limiter, in that order);
  - the Fart row calls Tesla's own `getCommand` through the trampoline and splices the same chain in
    with `QString::replace`.
- **Stock bytes:**
  - every function a honk runs is byte-identical to Tesla's;
  - so is `ESPreviewSound::enter` (patched in 1.0.0/1.0.1, no longer).
- **Sites:** each site does what the table above says.
- **Template and style:** the blob names all 11 template slots, and the row style exists in
  `styles-common.conf`.
- **Strings:** the blob carries the row labels, the signals and the slots it connects.
- **Megaphone overlay:** `bin/megaphone` is Tesla's `/usr/bin/megaphone` plus the gentler chain before
  its final sink.

PLT stubs are named through their GOT slot and `.rela.plt`, never through objdump's labels.

## Car checks

**Done:**
- 1.0.0/1.0.1, parked, 2026-11-29:
  - the icon and the dropdown work;
  - the menu opened the wrong way (fixed in 1.0.1);
  - the sound was on the cabin speakers and faint outside (fixed in 1.0.2).
- 1.0.3, parked, 2026-11-29: the USB rows play outside; the owner calls the loudness perfect. The 1.0.2
  list (C1-C8) has no item-by-item record; what still applies is folded into Q1-Q10 below.
- 1.0.5, 2026-11-30: tapping Music outside crashed the UI ([MUSIC-OUTSIDE.md](MUSIC-OUTSIDE.md)).
- 1.0.6, 2026-12-04/05 (owner): the five USB rows and Fart play outside, loud enough. Music outside
  works ("flawlessly"). Megaphone: nothing heard. Over SSH, `/usr/bin/megaphone` was a bind of the
  package tree's file with `noexec,nosymfollow` in `/proc/self/mountinfo`, and `sv status megaphone`
  read `down`. Fixed in 1.0.7.

**Megaphone, on 1.0.8.** The overlay needs no UI restart, because the hook rebinds at once. The
0 dB level needs one, like the menu:
- M1, SSH, before any tap: `grep ' /usr/bin/megaphone ' /proc/1/mountinfo` shows one line, a `tmpfs`
  source ending in `/megaphone`, and no `noexec`. `grep -c rglimiter /usr/bin/megaphone` prints 1.
  CoilShift's log has no "the megaphone stays stock" warning.
- M2: tap Megaphone and speak. `sv status megaphone` reads `run:` with the same pid a few seconds later
  (not restarting). The voice is heard outside, clearly louder than stock. Tap again: it stops, and
  `sv status megaphone` reads `down`. The Boombox screen's megaphone sounds the same.
- M3: the level, after a UI restart. While the megaphone is on, `audioctl stream-dump` (it also logs
  to `/var/log/audiod/current`) shows `sink_volume.exterior` at 0 dB, where 1.0.7 and stock show -5.
- M4: feedback. With the megaphone at 0 dB, listen in the pauses for hiss and for a feedback howl,
  with the windows up and then with one open. If either shows, lower `volume volume=4` in
  `bin/megaphone` first: it needs no UI restart.
- M5: after a reboot of the car computer, M1 again: the copy and the overlay come back by themselves.

**Music outside (beta), on 1.1.1** (after a UI restart; music playing from a web app first, then
Spotify or USB). Over SSH, `cat /run/coilshift/pkgs/io.github.ivan-prodanov.quick-sounds/events.log`
and `audioctl stream-dump`:
- B1: tap Music outside (beta). The cabin keeps playing at the same volume; outside is clearly louder
  than with Music outside; the wheel changes only the outside level. The events log shows the swap and
  `relay on`; `stream-dump` shows the music stream on `SINK_CABIN`, `games` on `SINK_EXTERIOR` owned
  by `qs-music-beta`, `megaphone_active 0`.
- B2: tap Stop music outside (beta). Outside goes quiet at once; the cabin plays on. `games` is off,
  the music stream on `SINK_CABIN`, no `pw-record` / `gst-launch-1.0` / `pw-play` left (`ps`).
- B3: switch rows while it plays: beta → Music outside (outside drops to Tesla's plain copy, no gap in
  the cabin) and back. The labels follow.
- B4: change the music source during the beta (web app → Spotify → USB): outside follows, louder, and
  only once (no plain copy underneath). FM/XM radio: Tesla's plain copy. FM → web app: the louder
  copy again (capture `stream-dump` there: does audiod keep FM enabled?).
- B5: stop it from the Boombox screen's own button during the beta: outside stops within half a second,
  `games` goes off, the music stays in the cabin.
- B6: Music outside (row 1) behaves exactly as on 1.0.8.
- B7: restart the UI during the beta: afterwards no relay runs, the music is on QtCar's sink, and the
  menu reads Music outside / Music outside (beta).

**Before the first tap on a new UI build:** arm a crash watcher first. The log-cleanup mod empties
`/var/log/*/current`, so copy `/var/log/qtcar/current` the moment crashloghelper logs a `SIGNAL`.
1.0.5's crash site was lost this way. 1.1.0's beta row calls `Audio::asyncStreamEnable` from the
UI, one of the two suspects of 1.0.5's crash (the other, a `QProcess`, is gone).

**Parked:**
- Q1: the icon shows after a UI restart, with and without the stick, and looks right in both themes.
  Without the stick the menu lists only Megaphone, Music outside, Music outside (beta) and Fart. Nothing plays at UI start, on
  inserting the stick or on opening the menu.
- Q2: the USB rows match the stick's `Boombox` files (5 at most) and update while the menu is open. A tap
  plays once, loud, outside only: nothing on the cabin speakers, even at a high media volume. A second
  tap replaces it at once.
- Q3: a stale USB row after pulling the stick does nothing. Also tap within about 1 s of pulling it,
  before the rescan ends: nothing is heard, and the next tap after the rescan works.
- Q4: Fart plays a fart once, outside only, louder than the Boombox screen's Emissions fart. A second
  tap replaces it.
- Q5: Megaphone opens the mic and pauses the media; the voice is heard outside. Reopened, the row reads
  "Stop megaphone"; a tap stops it and the row reads "Megaphone" again. Started from the Boombox screen
  instead, the row also reads "Stop megaphone".
- Q6: the megaphone overlay and level: now M1-M5 above.
- Q7: with music playing, Music outside plays it outside as the Boombox screen's own button does, and
  the row reads "Stop music outside". A tap stops it and the music is back as before. Expected: while a
  Boombox-screen sound preview plays, the row also reads "Stop music outside" (see Behaviour).
- Q8: combinations: Music outside on, then Fart or a USB row; Megaphone on, then Music outside; Megaphone
  on, then a USB row. Note what is heard; the UI must not crash. Afterwards, with nothing playing,
  `audioctl stream-dump` shows `megaphone_active 0` and `exterior_active 0`.
- Q9: with the Horn sound set to USB file 1, play file 3 from the menu, then honk: file 1 plays. The
  Horn, Lock, Boombox and Replace Horn settings are unchanged. The Boombox screen's Emissions fart still
  plays Tesla's fart, inside and outside, at its stock level.
- Q10: uninstalling restores stock after a UI restart: no icon, and `/usr/bin/megaphone` without
  `rglimiter`.

**Drive:**
- D1: Fart and a USB sound play when stationary in D, then at walking pace.
- D2: a tap at the P→D shift doesn't crash, and the next tap plays.
- D3: with Megaphone or Music outside on, shift P→D. Expected: it ends (its state's `driveCycle()` goes
  to `ESStoppingMedia`) and the row's label goes back.
- D4: in D, tap Megaphone and Music outside: note whether they start.
- D5: in R, check whether the dropdown opens at all (expected: it does not).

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
- The blob reads `GUI_megaphoneActive`'s value byte (`+0x49`) directly. Tesla's code reads the same
  byte inside a `DataValue::ConditionalLocker`; the blob runs on the UI thread.
- `getSoundSource("USB<i>")` never misses (`USB0`..`USB4` persist without a stick), so the USB rows are
  checked against Tesla's current list (`manager+0x38`) before and inside the tap.

## Files

- `blob/qs.S`, `blob/qs2.S`: the blob sources; `blob/common.h`: what they share.
- `blob/gen.py`: writes the rule set.
- `blob/verify.py`: the offline checks.
- `coilshift/io.github.ivan-prodanov.quick-sounds/`: the package. `tools/build.sh` builds it into
  `dist/public/`.
  - `coilshift.json`: the manifest (capabilities `byte_rules:browser-ui`, `overlay` and `service`);
  - `rules/quick_sounds.json`: the byte rules, written by `gen.py`;
  - `bin/megaphone`: the megaphone script with the chain;
  - `bin/qs-music-beta.sh`: the Music outside (beta) service;
  - `hooks/apply.sh`, `hooks/remove.sh`: add and drop the megaphone overlay (remove also turns the
    beta's marker off);
  - `lib/csdk.sh`: the car API helper.
- `test/hooks.sh`: the behaviour test of the megaphone overlay hooks.
- `test/music-beta.sh`: the behaviour test of the Music outside (beta) service.
- `MUSIC-OUTSIDE-BETA.md`, `PLAN-music-outside-beta.md`: the 1.1.0 design and plan.
- `MUSIC-OUTSIDE.md`: the failed 1.0.5 attempt at Music outside through the chain, and what a working
  version needs.
