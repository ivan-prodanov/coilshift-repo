# Music outside (beta): design

**Status: published as Quick Sounds 1.1.0 and 1.1.1 (review fixes), 2026-12-05 (car checks B1-B7 in README.md).
Proven by hand over SSH on 2026.38.6 the same day ("yes, works").** Replaces the failed 1.0.5 attempt
described in `MUSIC-OUTSIDE.md`. What the build changed from this design: a beta Stop turns Tesla's
music off before the marker; the menu flag is `menu+0x9b0` and the ninth row's pointer `+0x9a8`; the
service guards a restore to the exterior for 3 s and ends the beta if QtCar stops answering.

## What and why

A second row in the Quick Sounds menu, **Music outside (beta)**, next to the existing **Music outside**,
so the owner can switch between the two and compare. It behaves exactly like Tesla's Music outside:

- the cabin keeps playing at the volume it had before the row was turned on;
- the scroll wheel changes only the outside level (Tesla's own −25 / −15 / 0 dB map);

with one difference: the outside copy goes through the loudness chain the menu sounds use, so it's as
loud as the USB sounds instead of Tesla's plain copy.

Non-goals: no change to the existing row, to the cabin sound, or to Tesla's wheel mapping.
Anti-goal: the cabin music must never go silent or stay rerouted after the row is off (1.0.5 did both).

## How Tesla's Music outside works (car-checked 2026-12-05)

- The row calls `previewSoundCollection(BoomBox)`. QtCar enters `ESPreviewCurrentMedia`, sets
  `MEDIA_streamSink` = 2 (Exterior) and stops applying the wheel to the cabin: `guiVolumeChanged`
  is logged, `clampVolume` is not, so the cabin's entertainment volume stays frozen. The wheel goes to
  `setExternalSpeakerDbFromVolumeControl` → audiod `sink-volume exterior` (−25 / −15 / 0 dB).
- audiod gets `stream master-source-controller enable chromium-app exterior`. **Nothing changes in
  PipeWire:** `chromium-app`'s monitor stays linked to `TDM-playback` 7/8 (MEDIA0), and the amplifier
  sends MEDIA0 to the cabin and to the outside speaker. So Tesla's outside copy can't be unplugged on its
  own; audiod has to be told the stream is cabin-only.
- The music reaches `chromium-app` through Chromium → `chromium-app-fc-in` (anti-pop) →
  `chromium-app-fc-out` → the `chromium-app` null sink. Its monitor has no `monitor.channel-volumes`, so
  a capture there is full scale whatever the wheel says.

## Approaches

| | Approach | Verdict |
|---|---|---|
| **A** | Ride Tesla's Music outside; tell audiod the music is cabin-only; play a chained copy outside on a second stream | **Chosen.** QtCar keeps doing the cabin freeze and the wheel → outside level; the second stream gets that outside level too. Proven by ear. |
| B | Own outside stream, Tesla's mode off (1.0.5) | Rejected: the wheel would change the cabin and not the outside. |
| C | Feed the chained copy into MEDIA0 | Rejected: the cabin would get the chain too. |

**The second stream must not be class 4.** audiod's table (152-byte records; the class int at +0x60)
makes every purpose-built outside sound (`tirefillassist`, `fart`, `megaphone`, `lock`…) class 4 =
`ROLE_MEGAPHONE`, and with one of those on audiod sets `megaphone_active` and mutes the cabin music
(heard on the car). `games` (class 0xc, `ROLE_GAME`) goes to MEDIA1 → TDM 9/10 on the exterior with
`megaphone_active` 0, and the cabin kept playing (heard on the car). `video-chat`, `mini-program` and
`steam` (class 2, `ROLE_VIDEO`) behave the same on paper; they're the fallback.

## Design

**UI (blob `qs.S`, byte rules).** A ninth row: "Music outside (beta)" / "Stop music outside (beta)".
- Its tap reaches a ninth free slot of TcpdumpDropDownMenu (`startStopFtracing()`, unused by the stock
  menu once its debug buttons are hidden; to be re-checked) and takes the layout's ninth button place.
  Its ButtonView pointer goes in the next free menu field, `+0x9a8` (inside the zeroed `+0x960..+0x9bf`).
- On: exactly row 1's call, `previewSoundCollection(BoomBox)`, then
  `Audio::asyncStreamEnable("qs-music-beta", "games", true, Exterior)`. The enabled `games` stream with
  that owner is the marker the service acts on: no files, no new data values.
- Off: `asyncStreamEnable(…, false)`, then row 1's `stopPreview()`.
- Labels: one free menu field remembers which row started the music. Row 1 shows Stop when Tesla's
  preview is on and the beta didn't start it; the beta row shows Stop when it did. Either Stop ends it.

**Service (new; root CoilShift service like close-on-lock).** A loop every 250 ms:
1. Read `audioctl stream-dump` (one socket call) and QtCar's `MEDIA_streamSink` (gdbus,
   `com.tesla.CenterDisplay /LocalDataValue DataGetValueRequest`).
2. **Beta on** = `games` enabled by owner `qs-music-beta` and `MEDIA_streamSink` = 2. Then:
   - the playing music stream (ROLE_MUSIC on MEDIA0, with a pcm) on `SINK_EXTERIOR` →
     `enable <it> cabin`. This also re-swaps after a source switch, when QtCar re-sends exterior.
   - the relay runs on that stream's pcm: `pw-record --target <pcm> stream.capture.sink` →
     `gst-launch-1.0` chain (high-pass 150 Hz → audiodynamic 5:1 → volume ×8 → rglimiter) →
     `pw-play --target games`. If the source changes, it restarts on the new pcm.
   - FM/XM radio (no pcm): no swap, Tesla's plain copy stays (nothing to capture).
3. **Anything else:** relay killed within 250 ms. If we moved a stream, it goes back to QtCar's
   current sink. If `MEDIA_streamSink` left 2 while our `games` is still on (stopped from the Boombox
   screen, a QtCar restart), `games` is disabled too. The same cleanup runs at service start and stop.
4. If someone else takes `games` (an Arcade game), the beta ends.

**Level.** The wheel sets the outside level exactly as with Tesla's row; the chain adds about 12 dB
RMS (measured: music −15 dB in, −2 / −1 dB out). Gain ×8, the USB sounds' value.

## Risks and checks

- The 1.0.5 tap crashed QtCar for an unknown reason. Suspects were `asyncStreamEnable` and a
  `QProcess` started from the UI; the new row keeps only the first (the call Tesla's sound players
  make). Car test with a crash watcher armed first (the log-cleanup mod empties the QtCar log).
- Offline: `verify.py` for the new row/slot sites; a test with stubbed `audioctl`/`gdbus`/pw tools for
  the service's state machine (swap, re-swap on source switch, stop on sink change, takeover, cleanup).
- Car: the SSH recipe's checks again through the package: cabin keeps playing, outside chained, wheel
  sets outside, off restores the cabin, source switch, the stock row unaffected.
