# Music outside through the loudness chain (2026-11-30)

Goal (owner): the menu's **Music outside** button plays whatever music is on, outside, through the same
loudness chain as the menu sounds. 1.0.4 shipped the button as Tesla's own Boombox music mode, without
the chain. Asked to "go deeper", then "Build it now".

**Status: built and published as 1.0.5 (blob `qs2`), FAILED on the car, rolled back in 1.0.6 (= the 1.0.4
code: Music outside is Tesla's Boombox music again, without the chain).** The rest of this file describes
the 1.0.5 design as it was built. The code is in git history (coilshift-repo 47df68d).

## What happened on the car (2026-11-30)

- 1.0.5 installed and its code was live in QtCar (both blobs checked in `/proc/<pid>/mem`). The menu
  opened and the UI ran for 70 minutes.
- Tapping **Music outside** (with YouTube Music playing): the music stopped in the cabin, and QtCar
  segfaulted about 0.7 s after the tap. That was crashloghelper's `SIGNAL:Segmentation fault (11)`;
  a second crash followed 30 s later, probably on a second tap.
- **Not found: where it crashed.** The log-cleanup mod empties `/var/log/*/current`, and the QtCar log
  was gone before it was read. Suspects in the tap's path: `Audio::asyncStreamEnable` for
  `tirefillassist`, the `QProcess` setup and `QProcess::start`. Tesla calls each of these the same way,
  and the review found no ABI difference.
- **The stream outlived the crash.** `audioctl stream-dump` afterwards showed `tirefillassist`, owner
  `external-speaker-manager`, `enabled: 1`, `role: ROLE_MEGAPHONE`, `sink: SINK_EXTERIOR`,
  `sink_dev: SINK_DEV_MEDIA1`, with `megaphone_active: 1` and `exterior_active: 1`. So audiod accepted
  the request, and the role makes audiod treat it as a megaphone. The UI's `GUI_megaphoneActive` does not
  follow audiod. A reboot of the car computer clears it.
- **M1 failed over SSH.** `alsasrc device=pipewire:NODE=chromium-app` cannot open ("No such file or
  directory"), with or without `PIPEWIRE_ALSA`, and so does plain `device=pipewire`, although the plugin
  is installed and `pipewire-0` exists. So even without the crash, the relay could never have captured
  anything.
- **What does capture the music:** `pw-record --target chromium-app -P '{ stream.capture.sink=true }'`
  records the sink's monitor (565 KB in 3 s). GStreamer has no `pipewiresrc` here.

### What a working version needs

- Capture through `pw-record`, not the ALSA plugin. That takes a pipe (`pw-record … - | gst-launch-1.0
  fdsrc ! …`), so a shell. Run as a root CoilShift service, it avoids the UI sandbox question, with the
  UI only flipping a switch.
- Find the crash first: arm a car-side watcher that copies `/var/log/qtcar/current` the moment
  crashloghelper logs a signal, then reproduce once.
- Whether the stream's `ROLE_MEGAPHONE` matters is open: Tesla's fart stream has the same role and
  works.

## How music reaches the speakers today (2026.38.6)

```
 app                      PipeWire                         audiod                       amplifier DSP
 ───                      ────────                         ──────                       ─────────────
 web apps (Spotify web) ─▶ chromium-app (anti-pop filter) ─┐
 Tesla media / USB      ─▶ mediaserver                      ├─▶ links the playing stream ──▶ TDM-playback (hw:1,1)
 native Spotify         ─▶ spotify                          │   onto a TDM channel pair     media0 | media1 | media2 | a2dp
 Bluetooth phone        ─▶ a2dp                            ─┘   (music: MEDIA0)                │
 FM / XM radio          ─▶ (hardware tuner, no PipeWire node)                                   ▼
                                                                                  each pair → CABIN or EXTERIOR,
 menu sounds, megaphone ─▶ fart / megaphone ──────────────▶ MEDIA1 ───────────▶    at the DSP's own volume
```

- Every source writes into a **null sink** (`etc/pipewire/pipewire.conf.d/tesla-pipewire.conf`), and
  every null sink has **monitor ports** (`adapter.auto-port-config = { monitor = true }`): a tap of
  exactly what was written.
- The hardware is `TDM-playback` (WirePlumber `51-alsa-devices.conf`): 8 channels =
  `media0_L/R, media1_L/R, media2_L/R, a2dp_L/R` into the amplifier DSP.
- **The volume knob is applied in the DSP, not in PipeWire.** On the car, `audioctl stream-dump` showed
  `chromium-app … volume: 1.000000` while QtCarAudiod logged "Setting entertainment volume to 100 … 51".
  So a monitor should carry the music at full scale whatever the cabin volume is (car check M2).
- Tesla's **music outside** (Boombox "Media") flips the music stream's `sink` from `SINK_CABIN` to
  `SINK_EXTERIOR` (seen on the car: `chromium-app … sink: SINK_EXTERIOR … sink_dev: SINK_DEV_MEDIA0`).
  The DSP then sends MEDIA0 outside. No process of ours sees that audio, so the chain can't be put
  in that path.

## The design as built

Tap the music where it is still digital and full-scale, run it through our chain, and play the result
on an outside stream of our own at the top level (0 dB):

```
 music null sinks' monitors ─▶ gst-launch-1.0 (one alsasrc branch per sink): to F32 ─▶ chain ─▶ alsasink "tirefillassist"
                                                                                                      │
                                                 audiod: stream tirefillassist → SINK_EXTERIOR, 0 dB ◀┘
```

- **One program, Tesla's own.** The relay is a single `gst-launch-1.0`, the program Tesla's fart
  player already runs from the UI process (so the UI's AppArmor/minijail sandbox lets it run). There is
  no script of ours, no `pw-record`, no `pw-link`, and nothing to bind into the filesystem. The UI's
  compiled AppArmor profile (`etc/apparmor.compiled/usr.tesla.UI.bin.QtCar`) can't be read offline, so
  anything else the UI might exec was an unknown.
- **Capture without pw-link**, all from the firmware:
  - `alsasrc device=pipewire:NODE=<sink>`: `pcm.pipewire` in `usr/share/alsa/alsa.conf.d/50-pipewire.conf`
    turns `NODE` into `capture_node`, the stream's `target.object`.
  - `PIPEWIRE_ALSA='{ stream.capture.sink=true node.dont-fallback=true }'` in the process environment:
    PipeWire 1.2.2's ALSA plugin (`pcm_pipewire.c`) copies `PIPEWIRE_ALSA` into the stream's properties
    (upstream source checked; the plugin isn't in the dump).
  - WirePlumber 0.5 (`find-defined-target.lua`, `linking-utils.lua`): with `stream.capture.sink` a
    capture stream's target direction is a sink, and `canLink` accepts a sink that has monitor ports
    (`node.features.audio.monitor-ports` defaults to true, Tesla doesn't change it). So each branch is
    linked to its sink's `monitor_*` ports.
  - `node.dont-fallback`: a missing sink is an error, never a fallback to some other node.
  - The UI's environment has no `PIPEWIRE_NODE` (it would override every branch's target):
    `/etc/RunQtCar.vars` sets only `PIPEWIRE_RUNTIME_DIR` and `PIPEWIRE_CONFIG_NAME`.
  - PipeWire's `module-access` runs with upstream defaults, so a UI client may capture.
- **Mixing.** The five branches (`chromium-app`, `mediaserver`, `spotify`, `a2dp`, `browser-fullscreen`)
  each play into the `tirefillassist` null sink, and PipeWire mixes them. No `audiomixer`/`adder`
  element is needed: neither was ever confirmed on the car, while `alsasrc` ships in the same plugin as
  the `alsasink` the fart player uses. Music sources play one at a time, so the chains don't stack.
- **Process:** each branch runs `audioconvert ! audio/x-raw,format=F32LE !` then the menu sounds' chain
  (high-pass 150 Hz → `audiodynamic` 5:1 → `volume` x8 → `rglimiter`), then `! audioconvert !
  audioresample ! alsasink device=tirefillassist`. Every element was confirmed on the car (GStreamer
  1.26.5).
- **Carrier: the `tirefillassist` stream.**
  - In `audiod`'s built-in stream table it is class 4, the outside-capable class of `fart`/`megaphone`,
    with **no auto-stop** (`fart` stops after 15 s).
  - Its ALSA device exists (`pcm.tirefillassist`, `playback_node "tirefillassist"`), and so does its
    null sink.
  - Nothing in this firmware's UI uses it (the name appears only in `audiod`).
  - Fallback if audiod won't play it for us (car check M4): `trickortreatambient`, also class 4 with no
    auto-stop. The UI already enables that one as "external-speaker-manager", but only for the
    Halloween player, which this car never runs. It is one string in `qs2.S`.
- **Control, from `qs2`** (details in README § How it works):
  - **On:** Tesla's Boombox music off; `Audio::asyncStreamEnable("external-speaker-manager",
    "tirefillassist", true, Exterior)`, the call Tesla's sound players make; `setExternalSpeakerDbValue(0)`;
    a `QProcess` (parented to the menu, kept in the free menu field `+0x9a8`) started with the command
    and `PIPEWIRE_ALSA`.
  - **Off:** `kill`, `deleteLater`, the stream off, `releaseExternalSpeakerAfterSound()` (Tesla's own
    "a sound ended" level policy).
  - **Tick, 1 s, on the free slot `startStopFtracing()`:** keeps 0 dB and cleans up a relay that exited
    on its own. `releaseExternalSpeakerAfterSound()`, which every Tesla sound's end calls, drops the
    level to the parked minimum (`ExternalSpeakerMinExternalDBParked`) and emits no signal, so polling is
    the only way to notice.
  - The row reads "Stop music outside" while `+0x9a8` is set.

### What the owner gets

- The music keeps playing in the cabin at the cabin volume. Outside gets the same music through the
  chain at the top level. For **outside only**, turn the cabin volume down: the tap is before the
  volume knob (M2).
- The outside copy lags the cabin by roughly 0.1-0.3 s (alsasrc and alsasink buffers). It isn't noticeable
  outside.
- Any source with a PipeWire node works: web apps, Tesla media, USB, Spotify, Bluetooth, the theater
  browser. Radio does not.
- **In gear:** the DSP ducks outside media while the pedestrian warning sound (R138) is active, as it
  does for Tesla's own music outside. Expect dips at low speed. That sound is the legally required one
  and stays untouched. Whether audiod lets a class-4 stream play in gear is car check M8.

## Options considered

| Option | Verdict |
|---|---|
| **A. Tesla's Boombox music mode** (1.0.4) | Works and is loud already, but the audio never passes through a process of ours, so no chain. |
| **B. Ride on the megaphone** (overlay script runs the relay instead of the mic) | Rejected. `ESMicrophone::enter` pauses the media (`MediaController::pause` unless radio), sets the volume to `megaphone_initial_volume` (7) and raises `GUI_megaphoneActive` (megaphone UI and notifications). |
| **C. Ride on the trick-or-treat ambient player** (no auto-stop) | Rejected. Its `canPlaySound()` needs `hasTrickOrTreatMode()` plus a `halloween` sounds folder, and as an ambient player Tesla restarts and stops it on its own. |
| **D. A PipeWire `filter-chain` on the music sinks** (Tesla already runs one, "anti-pop", on `chromium-app`) | Rejected. Its builtins are filters and gains with no compressor, LADSPA plugins aren't installed, and it means editing Tesla's PipeWire config and restarting PipeWire. |
| **E1. Relay script** (`pw-record` + `pw-link` + `gst-launch`, bound in by the apply hook) | Superseded by E2. Needed the UI's sandbox to allow `bash`, `pw-record`, `pw-link` and a package path, which can't be checked offline. |
| **E2. One `gst-launch-1.0` started by the blob**, capture via the ALSA plugin + `PIPEWIRE_ALSA` | **Built (1.0.5).** Only Tesla's own program runs. Tesla's music path stays untouched, there's no auto-stop, and the chain is ours. |

## What only the car can settle

| Question | Check |
|---|---|
| Does capture from a sink monitor work as designed (plugin + WirePlumber)? | M1 (SSH) |
| Is the tap independent of the cabin volume? | M2 (SSH) |
| Does the full relay run, linked as expected? | M3 (SSH) |
| Does audiod play `tirefillassist` outside for `external-speaker-manager`, and may the UI's `gst-launch` capture? | M4 (package) |
| Does the 1 s tick restore the level after other sounds? | M5 |
| Interplay with Tesla's Boombox music and the megaphone | M6 |
| Cleanup of a relay that died | M7 |
| Drive behaviour, pedestrian sound still audible | M8 |
