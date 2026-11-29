# Quick Sounds Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A CoilShift package that turns Tesla's hidden developer status-bar item into a speaker button whose dropdown lists the USB stick's Boombox sounds; a tap plays one once on the outside speaker.

**Architecture:** One byte rule set on role `browser-ui` (`libQtCarGUI.so.1.0.0`, 2026.38.6). It places one code blob `qs` over `TcpdumpStatusBarItem::updateButtonDisplay`, which the repurposed item no longer needs. Small sites then redirect into the blob's entries:
- the item is created at UI start;
- its visibility follows the USB list;
- the dropdown's layout code and five of its slots go through the blob.

A generator assembles the blob source with clang and writes the rule set, so the assembly stays the reviewed source. A verifier applies the change list to a copy of the library and checks every call the blob makes against an allowlist.

**Tech Stack:** x86-64 assembly (clang, Intel syntax), Python 3 (`python3 -I`), csdk 0.1.2 (`tools/build.sh`), `fw` lookups in `../tesla-dump/2026.38.6/re/fw`.

**Spec:** `quick-sounds/DESIGN.md` (approved 2026-11-29). Read it first: the firmware facts and addresses there are the starting point for every task.

## Global Constraints

- Package id `io.github.ivan-prodanov.quick-sounds`, version `1.0.0`, title "Quick Sounds", capability `byte_rules:browser-ui`. No hooks and no settings.
- Rule set `quick-sounds/coilshift/io.github.ivan-prodanov.quick-sounds/rules/quick_sounds.json`, `schema: 2`, `role: browser-ui`, `live: "restart"`. The item is created when the UI starts, so a hot write cannot add it.
- Build 2026.38.6 only: `libQtCarGUI.so.1.0.0` sha256 `1cb38fbe2d7625e4fe1c9a8033fb8f62078c561f240f16ffc610d882de7df4d6`. Every other build must refuse (2026.8.6-amd while its dump exists: row `refused` in `rules-digests.tsv`).
- The blob must fit its host: `TcpdumpStatusBarItem::updateButtonDisplay` is 3320 bytes (ghidra 0x28f9840). At most 64 fixups.
  - If it outgrows that, a second blob `qs2` may go over `TcpdumpDropDownMenu::initUIMLLayout` (2580 B, ghidra 0x3fde8d0) for menu-only code. Fixups cannot target another blob, so nothing may call across the two.
- Tesla's USB limit stays: `externalsounds/pes_usb_max_sounds` = 5 is not touched. The menu uses five rows and hides the other six slots of `TcpdumpDropdownContent`.
- Never write any saved selection or persisted DataValue: `GUI_pesTheChosenHorn`, the lock sound, Boombox, `GUI_disableHorn`, `GUI_pesHornSoundEnabled`. Not even briefly.
- No text on screen except the sound names. No identifiers (VIN, tailnet, local paths) in any file that gets published.
- DataValue layout as the stock code reads it: bool value `+0x49`; enum valid bit `+0x34 & 1`, value `+0x4c`.
- Resolve PLT targets through `.rela.plt` or `fw at` / `fw dis`, never objdump's `<sym@plt+…>` labels (they name the previous entry on these lld PLTs).
- Commits go on local branch `quick-sounds`. Push and publish only after the owner says so: a publish makes CoilShift apply it to the car and restart the UI.

## Review Focus

- **The stick is pulled with the menu open, then a stale row is tapped:** nothing plays and nothing crashes. `play` re-reads the current list and bounds-checks the index (Task 3, on-car check C4).
- **A USB rescan finishes while the menu is open:** rows relabel in place, extra rows hide, and the icon hides at zero (Task 2, on-car check C3).
- **A tap lands as the car shifts into Drive** (stock stops outside sounds on a shift): no crash, and the next tap plays (Task 3, on-car check D2).
- **A honk after a menu play:** still the saved horn sound, so no shared sound index is left changed (Task 3, on-car check C6).
- **The UI starts with the stick already in, or the stick goes in later:** the icon appears both ways (Task 1, on-car checks C1 and C2).

---

### Task 1: Item on screen (tooling, creation, visibility, icon)

**Files:**
- Create: `quick-sounds/blob/qs.S`, `quick-sounds/blob/gen.py`, `quick-sounds/blob/verify.py`
- Create (written by `gen.py`): `quick-sounds/coilshift/io.github.ivan-prodanov.quick-sounds/rules/quick_sounds.json`

**Interfaces:**
- Produces:
  - blob `qs`, placed `symbol_start` over `_ZN20TcpdumpStatusBarItem19updateButtonDisplayEv` (`prologue` = that function's real first bytes), with these entries:
    - `update` at offset 0, `(rdi = TcpdumpStatusBarItem*)`, the item's new `updateButtonDisplay()`;
    - `connect_item`, `(rdi = DataValue*, rsi = item, rdx = "1updateButtonDisplay()", rcx/r8/r9 as dvConnect got them)`.
  - Internal helper `usb_count() -> eax`: the number of USB sounds Tesla currently lists (0..5). Tasks 2 and 3 call it.
  - `gen.py [--check]`, the same contract as `voice-button-swap/blob/gen.py`.
  - `verify.py LIB`: exit 0 or 1, printing each blob call target.
- Sites:
  - **create**: in `_ZN9StatusBarC2EP11DisplayView` (scope by symbol), the `RuntimeEnv::instance()` + `cmp byte [rax+9],0` + `je` sequence after ghidra 0x37db259. The Tcpdump branch is always taken. Required.
  - **connect**: in `_ZN20TcpdumpStatusBarItemC2EP11DisplayView17DropDownMenuStyle`, the first `call dvConnect` (the `GUI_demoMode` one) becomes `call {rel:blob:qs+connect_item}`. Required.

- [ ] **Step 1: Write `verify.py` and its expectations first.**
  - It runs `tools/bin/csdk rules test RULES LIB`, parses the `offset … expected … replacement …` lines and applies them to a temp copy. It then disassembles the blob range and each site with `/usr/bin/objdump -d --start-address/--stop-address`.
  - It resolves every `call`/`jmp` rel32 and every `[rip+d]` operand to a name, through `.rela.plt` (for PLT stubs), `.rela.dyn` GLOB_DAT (for GOT slots) and `.dynsym` (for defined symbols).
  - Assertions:
    - every external target of the blob is in `ALLOWED` (a set in `verify.py`; this task lists only what `update`/`connect_item` need: `ExternalSpeakerManager::instance`, `QObject::connect`, `StatusBarItem::show`, `StatusIcon::setImage`, plus whatever `usb_count` reads);
    - every `jmp`/`call` that stays inside the blob lands on an instruction boundary;
    - the create site's branch now always reaches the `TcpdumpStatusBarItem` constructor call;
    - the connect site calls `qs+connect_item`.
- [ ] **Step 2:** Run `python3 -I quick-sounds/blob/verify.py ../tesla-dump/2026.38.6/usr/tesla/UI/lib/libQtCarGUI.so.1.0.0`. Expected: FAIL, because the rule set does not exist yet.
- [ ] **Step 3: Write `qs.S` and `gen.py`.**
  - `update`:
    - shows the item (`StatusBarItem::show(this, usb_count() > 0, 0)`);
    - sets both icon views (`this+0x50` light, `this+0x48` dark) to Tesla's speaker artwork `volume/speaker_icon.png` with `StatusIcon::setImage`;
    - keeps a guard so a null manager means hidden.
  - `connect_item`: `QObject::connect(ExternalSpeakerManager::instance(), "2collectionSoundsUpdated()", rsi, rdx, 0)`, then returns. The signature strings live inside the blob.
  - The other seven `dvConnect`s to `updateButtonDisplay()` stay; they just re-run `update`.
  - `gen.py` copies voice-button-swap's assemble/parse/fixup mapping, adding `sym:` targets for direct calls to defined functions. It writes the blob, the two sites and `requires_symbols` for every symbol scoped or called.
- [ ] **Step 4:** Run `gen.py`, then `verify.py`. Expected: PASS. Then run `tools/bin/csdk rules test --expect-refusal quick-sounds/coilshift/io.github.ivan-prodanov.quick-sounds/rules/quick_sounds.json ../tesla-dump/2026.8.6/usr/tesla/UI/lib/libQtCarGUI.so.1.0.0`. Expected: refusal confirmed.
- [ ] **Step 5:** Confirm `SystemLoadStatusBarItem`, created in the same branch, stays hidden on a production car. Read its constructor (ghidra 0x28e7d90) and its update path; record the condition in the README notes. If it would show, add a site that skips its constructor call, plus a `verify.py` assertion for it.
- [ ] **Step 6:** Commit on `quick-sounds`: `feat(quick-sounds): speaker item in the status bar, shown while the stick has Boombox sounds`.

### Task 2: Dropdown rows from the USB list

**Files:**
- Modify: `quick-sounds/blob/qs.S`, `quick-sounds/blob/gen.py`, `quick-sounds/blob/verify.py` (`ALLOWED` grows)

**Interfaces:**
- Consumes: `usb_count()` from Task 1.
- Produces:
  - Entry `menu_init`, `(rdi = TcpdumpDropDownMenu*)`.
  - Entry `menu_refresh`, `(rdi = TcpdumpDropDownMenu*)`.
  - Row pointers kept in the menu's existing fields `this+0x968 … +0x988` (rows 0..4).
- Sites:
  - **init**: the first bytes of `_ZN19TcpdumpDropDownMenu14initUIMLLayoutEv` become `jmp {rel:blob:qs+menu_init}`.
  - **refresh slot**: the first bytes of `TcpdumpDropDownMenu::frameMeterBottomLeft()` become `jmp {rel:blob:qs+menu_refresh}`.

- [ ] **Step 1:** Extend `verify.py`:
  - the init site jumps to `qs+menu_init`;
  - the refresh-slot site jumps to `qs+menu_refresh`;
  - the new external targets are in `ALLOWED`.

  Run it. Expected: FAIL.
- [ ] **Step 2: Write `menu_init` (no return value).**
  - Find all 11 `ButtonView`s of `TcpdumpDropdownContent` by name, the way the stock `initUIMLLayout` finds them, and hide all 11.
  - Store the first five (`CaptureStartAutoStopButton`, `CaptureStartStopButton`, `TouchCaptureStartStopButton`, `SnifferButton`, `FtraceStartStopButton`) as rows 0..4.
  - Give each row the profile menu's row style: copy the style name the profile dropdown uses (`driver_profile.uiml` / `ProfileDropDownMenu`); do not invent one.
  - Connect `ExternalSpeakerManager::instance()` `"2collectionSoundsUpdated()"` to `this` `"1frameMeterBottomLeft()"`.
  - Call `menu_refresh`.
  - Keep the stock 15 s auto-dismiss (set by the constructor, untouched).
- [ ] **Step 3: Write `menu_refresh`.** For i < `usb_count()`: set row i's label to the name the Boombox screen's Horn Sound list shows for that USB file (file name without extension), then show it. Hide the rest.
- [ ] **Step 4:** Run `gen.py`, then `verify.py`. Expected: PASS. Check the blob size is reported ≤ 3320.
- [ ] **Step 5:** Commit: `feat(quick-sounds): dropdown lists the stick's Boombox sounds, debug actions gone`.

### Task 3: Tap plays the sound once

**Files:**
- Modify: `quick-sounds/blob/qs.S`, `quick-sounds/blob/gen.py`, `quick-sounds/blob/verify.py`

**Interfaces:**
- Consumes: rows 0..4 and their slot connections. Each row's `"2tapped(ControlBase*)"` is connected in `menu_init`, row i → slot i, using these slot names in order:
  - `1startAutoStopVariableTcpdump()`
  - `1startStopVariableTcpdump()`
  - `1startStopVariableTouchCapture()`
  - `1togglePerfReadout()`
  - `1frameMeterTopLeft()`
- Produces:
  - Entry `play`, `(rdi = TcpdumpDropDownMenu*, esi = row index)`.
  - Five slot sites: each slot function's first bytes become `mov esi, i` + `jmp {rel:blob:qs+play}`.

- [ ] **Step 1: Choose and record the play route** in `quick-sounds/README.md` § How it plays, with decomp line refs.
  - Start from the spec's play-path facts: `previewSoundCollection`, `setCurrentSoundID`, `ExternalSound::setCurrentSoundIdx`, `tryPlayCurrentSource` → `playUSBAudio` for type 0x20, and `getSoundSource`.
  - The route must go through `ExternalSpeakerManager`, so the outside speaker is enabled and the volume is the sound-playback kind (set level, rising with speed). It must write no saved selection.
  - It must leave no shared state changed that a later honk would read, such as the `USB` source's current index. Restore that state, or show that the horn re-resolves it before playing.
  - **Stop rule:** if no route meets all of this, stop and report to the controller instead of loosening a constraint.
- [ ] **Step 2:** Extend `verify.py`:
  - five slot sites, each `mov esi,i; jmp qs+play` with i = 0..4;
  - every write the blob makes goes to a stack slot or to a field the spec names; no store reaches a DataValue's value field;
  - the route's targets are in `ALLOWED`.

  Run it. Expected: FAIL.
- [ ] **Step 3: Write `play`.**
  - Returns if `esi >= usb_count()` (the list may have changed since the menu was drawn).
  - Stops any current preview: `ExternalSpeakerManager::stopPreview`.
  - Plays USB sound `esi` once by the recorded route.
  - Closes the dropdown with the dismiss the `DropDownMenu`/`DisclosureView` base uses on an outside tap.
- [ ] **Step 4:** Run `gen.py`, then `verify.py`. Expected: PASS.
- [ ] **Step 5:** Commit: `feat(quick-sounds): tapping a row plays it once on the outside speaker`.

### Task 4: Package, docs, build gates

**Files:**
- Create: `quick-sounds/coilshift/io.github.ivan-prodanov.quick-sounds/coilshift.json`, `quick-sounds/README.md` (finish it)
- Modify: `README.md` (feature table row), `rules-digests.tsv` (a 2026.38.6 digest row and a 2026.8.6-amd `refused` row)

- [ ] **Step 1: Write the manifest.** `schema: 1`, the id/version/title above, `sdk: ">=1.0 <2"`, `byte_rules` listing the rule set.
  - Summary, in the owner's terms: "Adds a speaker button to the top bar. Tap it for a list of the sounds in your USB stick's Boombox folder; tap one to play it once on the outside speaker, in any gear. Your horn and Boombox settings are not changed. Shows after the next touchscreen restart."
- [ ] **Step 2: Write `README.md`.** Cover:
  - behaviour;
  - the sites and the blob layout, with entries and offsets;
  - the play route (from Task 3);
  - the SystemLoad finding (from Task 1);
  - status "offline-verified, not yet tried on the car".
- [ ] **Step 3:** Run `tools/build.sh --record`. Review the `rules-digests.tsv` diff: only the two new rows. Then run `tools/build.sh`. Expected: lint `--strict`, `csdk test` (`apply,apply` = one apply; `apply,remove` leaves an empty ledger) and the digest checks all pass.
- [ ] **Step 4:** Run `tools/leakscan.sh`. Expected: clean.
- [ ] **Step 5:** Commit: `feat(quick-sounds): package 1.0.0, docs and digests`.

### Task 5: On the car with the owner, then publish

This needs the owner in the car. Wake the car only when everything below is ready (it re-sleeps about 5 minutes after waking). Before the publish step, ask the owner for the go-ahead: CoilShift applies it within minutes and restarts the UI and the car gateway.

- [ ] **Step 1:** Run `tools/build.sh --site` and `tools/publish.sh` (owner-approved). The UI restart lands while parked.
- [ ] **Step 2: Parked checks.** Record each result in the README.
  - **C1** With the stick in at UI start, the icon shows; light and dark themes both look right.
  - **C2** Stick out: the icon hides. Stick back in: the icon shows within the rescan. Nothing plays
    at UI start, on stick insertion or on opening the menu.
  - **C3** Add or remove a file with the menu open: the rows update and extra rows hide.
  - **C4** Pull the stick, then tap a row still on screen: nothing plays, no UI restart.
  - **C5** A tap plays once outside and the menu closes. A second tap during playback replaces the sound.
  - **C6** Set the Horn sound to USB file 1, play file 3 from the menu, then honk: file 1 plays. The Horn/Lock/Boombox/Replace Horn settings are unchanged.
  - **C7** Uninstalling restores the stock bar after the next UI restart.
- [ ] **Step 3: Drive checks.**
  - **D1** Stationary in D with the brake held, then at walking pace in a safe place: a tap plays.
  - **D2** A tap right as the car shifts P→D: no crash, and the next tap plays.
- [ ] **Step 4:** If the speaker icon looks wrong next to the status icons, the fallback is 30 px and 41 px icons derived from Tesla's speaker glyph, shipped over the item's own `status/icon_tcpdump_*` files. That is a follow-up change, not part of 1.0.0.
- [ ] **Step 5:** Update the README status and the top-level README row to "verified on the car (date)". Commit, then push `quick-sounds` and fast-forward `main` like the previous release (owner-approved).
