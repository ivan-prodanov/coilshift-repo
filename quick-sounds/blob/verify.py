#!/usr/bin/env python3
"""Check the Quick Sounds rule set against a libQtCarGUI build.

    python3 -I quick-sounds/blob/verify.py [LIB]

Applies the change list `csdk rules test` derives to a temp copy of LIB, disassembles both
blobs (qs, qs2) and every patched site, and checks:
  - every branch and rip-relative operand in a blob's code lands inside that blob (a branch on
    an instruction start) or on an allowlisted PLT stub, GOT slot or captured address;
  - no blob has an indirect branch, and each fits its host function;
  - each site does what DESIGN.md and MUSIC-OUTSIDE.md say.
Exit 0 = pass. PLT stubs are named through their `jmp *GOT` slot and .rela.plt, never through
objdump's labels (on these lld PLTs they name the previous entry).
"""
import json
import os
import re
import struct
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, "..", ".."))
RULES = os.path.join(ROOT, "quick-sounds", "coilshift", "io.github.ivan-prodanov.quick-sounds",
                     "rules", "quick_sounds.json")
CSDK = os.path.join(ROOT, "tools", "bin", "csdk")
DEFAULT_LIB = os.path.join(ROOT, "..", "tesla-dump", "2026.38.6", "usr", "tesla", "UI", "lib",
                           "libQtCarGUI.so.1.0.0")
OBJDUMP = "/usr/bin/objdump"

# Everything the blob may reach outside itself. Grows task by task.
ALLOWED = {
    "plt:_ZN10StatusIcon8setImageEPKcii",
    "plt:_ZN13StatusBarItem4showEbb",
    "plt:_ZN11DisplayView4showEb",
    "plt:_ZN7QObject7connectEPKS_PKcS1_S3_N2Qt14ConnectionTypeE",
    "plt:_ZN6QTimer10singleShotEiP7QObjectPKc",
    "cap:esm",  # ExternalSpeakerManager's singleton pointer (.bss), read without creating it
    # Task 2: the dropdown rows
    "plt:_ZN11DisplayView24getSubViewByUIMarkupNameERK7QStringb",
    "plt:__dynamic_cast",
    "got:_ZTI10ButtonView",
    "got:_ZTI11DisplayView",
    "plt:_ZN7QString16fromAscii_helperEPKci",
    "plt:_ZN7QString4freeEPNS_4DataE",
    "plt:_ZNK9QFileInfo16completeBaseNameEv",
    "plt:_ZN10ButtonView8setLabelERK7QString",
    "plt:_ZN11DisplayView8setStyleERK7QString",
    # Task 3 (owner ruling 2026-11-29 "outside only"): a tap stops every PES sound player, arms the
    # pending sound and plays through the fart player, whose getCommand() is hooked
    "plt:_ZN14DisclosureView7dismissEv",
    "plt:_ZNK7QObject8propertyEPKc",
    "plt:_ZN7QObject11setPropertyEPKcRK8QVariant",
    "plt:_ZN8QVariantC1Ei",
    "plt:_ZN8QVariantD2Ev",
    "plt:_ZNK8QVariant5toIntEPb",
    "plt:_ZNK22ExternalSpeakerManager14getSoundSourceERK7QString",
    "plt:_ZNK13ExternalSound17getCurrentSoundIDEv",
    "plt:_ZN22ExternalSpeakerManager19stopAllSoundPlayersEv",
    "plt:_ZN22ExternalSpeakerManager17playSoundFromTypeENS_15SoundPlayerTypeE",
    "plt:_ZNK7QString3argERKS_iRK5QChar",
    "plt:_ZN22ExternalSpeakerManager25setExternalSpeakerDbValueEd",
    "sym:_ZN15FartSoundPlayer10getCommandEv+0x7",  # the trampoline's way back into the stock getCommand
    # 1.0.4: Megaphone and Music-outside toggles (Tesla's own state machine), Fart through the chain
    "plt:_ZN22ExternalSpeakerManager14startMegaphoneEv",
    "plt:_ZN22ExternalSpeakerManager13stopMegaphoneEv",
    "plt:_ZN22ExternalSpeakerManager14inPreviewStateEv",
    "plt:_ZN22ExternalSpeakerManager11stopPreviewEv",
    "plt:_ZN22ExternalSpeakerManager22previewSoundCollectionEPK23ExternalSoundCollection",
    "plt:_ZN22ExternalSpeakerManager18getSoundCollectionERK7QString",
    "plt:_ZN7QString7replaceERKS_S1_N2Qt15CaseSensitivityE",
    "got:GUI_megaphoneActive",
    # 1.0.5, qs2: Music outside through the chain (one gst-launch-1.0 relay on the tirefillassist stream)
    "plt:_ZN5Audio17asyncStreamEnableERK7QStringS2_RKbRKNS_10StreamSinkEPvb",
    "plt:_ZN22ExternalSpeakerManager32releaseExternalSpeakerAfterSoundEv",
    "plt:_Znwm",
    "plt:_ZN8QProcessC1EP7QObject",
    "plt:_ZN19QProcessEnvironment17systemEnvironmentEv",
    "plt:_ZN19QProcessEnvironment6insertERK7QStringS2_",
    "plt:_ZN8QProcess21setProcessEnvironmentERK19QProcessEnvironment",
    "plt:_ZN19QProcessEnvironmentD1Ev",
    "plt:_ZN8QProcess5startERK7QString6QFlagsIN9QIODevice12OpenModeFlagEE",
    "plt:_ZNK8QProcess5stateEv",
    "plt:_ZN8QProcess4killEv",
    "plt:_ZN7QObject11deleteLaterEv",
    "plt:_ZN19TcpdumpDropDownMenu9dumpTraceEv",  # = jmp menu_refresh: qs2 redraws the row labels
}
FART_GET_COMMAND = "_ZN15FartSoundPlayer10getCommandEv"
FART_PLAYER_TYPE = 5   # ExternalSpeakerManager::SoundPlayerType of the fart player (FartModeManager::playExternalFart)
# No longer patched since the outside-only rework: must be Tesla's bytes again.
STOCK_AGAIN = ["_ZN14ESPreviewSound5enterEv"]
REFRESH_SLOT = "_ZN19TcpdumpDropDownMenu9dumpTraceEv"  # first bytes become `jmp menu_refresh` (stateChanged)
MEGAPHONE_SCRIPT = os.path.join(ROOT, "quick-sounds", "coilshift", "io.github.ivan-prodanov.quick-sounds", "bin", "megaphone")
TESLA_MEGAPHONE = os.path.join(os.path.dirname(DEFAULT_LIB), "..", "..", "..", "..", "usr", "bin", "megaphone")
CHAIN = ("audiocheblimit mode=high-pass cutoff=150 poles=4 ! audiodynamic characteristics=soft-knee "
         "mode=compressor threshold=0.0625 ratio=0.2 ! volume volume=8 ! rglimiter")
# The live mic gets less make-up gain (x4, +12 dB): more risks feedback through an open window.
MEGAPHONE_CHAIN = CHAIN.replace("volume volume=8", "volume volume=4")

# Owner ruling 2026-11-29 ("Leave horn path alone"): everything a honk runs stays Tesla's bytes.
HONK_PATH = [
    "_ZN11ESHornSound5enterEv",
    "_ZN22ExternalSpeakerManager8playHornEv",
    "_ZN22ExternalSpeakerManager19playSoundCollectionEPK23ExternalSoundCollectioni",
    "_ZN22ExternalSpeakerManager23setCurrentPlayingSourceEPK23ExternalSoundCollection",
    "_ZN22ExternalSpeakerManager17setCurrentSoundIDEi",
    "_ZN22ExternalSpeakerManager20tryPlayCurrentSourceEv",
    "_ZNK23ExternalSoundCollection13getSavedSoundEv",
    "_ZNK22ExternalSpeakerManager14getSoundSourceERK7QString",
    "_ZN22ExternalSpeakerManager12playUSBAudioERK7QStringb",
]
ROW_SLOTS = [  # row i's tapped() -> slot i, whose first bytes become `mov esi,i; jmp qs+play` (row 1: jmp qs2+music_toggle)
    "_ZN19TcpdumpDropDownMenu28startAutoStopVariableTcpdumpEv",
    "_ZN19TcpdumpDropDownMenu24startStopVariableTcpdumpEv",
    "_ZN19TcpdumpDropDownMenu29startStopVariableTouchCaptureEv",
    "_ZN19TcpdumpDropDownMenu17togglePerfReadoutEv",
    "_ZN19TcpdumpDropDownMenu17frameMeterTopLeftEv",
    "_ZN19TcpdumpDropDownMenu20frameMeterBottomLeftEv",
    "_ZN19TcpdumpDropDownMenu21frameMeterBottomRightEv",
    "_ZN19TcpdumpDropDownMenu15frameMeterCloseEv",
]
MUSIC_ROW = 1
TICK_SLOT = "_ZN19TcpdumpDropDownMenu17startStopFtracingEv"  # first bytes become `jmp qs2+music_tick`
MENU_MUSIC = 0x9a8  # the relay's QProcess*: a menu field only the stock initUIMLLayout (now qs2) used
# The only memory each blob writes outside its own stack frame (AT&T operands):
STORES_ALLOWED = {
    "qs": {
        "(%rdi)",                 # lock dec of a QString's reference count
        "(%rcx)",                 # fart_command: the returned QString (the caller's sret slot), empty fallback
    },
    "qs2": {
        "(%rdi)",                 # lock dec of a QString's reference count
        "0x968(%rbx,%r12,8)",     # menu_init: the menu's row pointers
        f"{MENU_MUSIC:#x}(%rbx)",  # music_start / music_stop: the relay's QProcess*
    },
}
# Music outside (owner 2026-11-30): the music null sinks the relay taps, and the stream it plays on.
MUSIC_SOURCES = ["chromium-app", "mediaserver", "spotify", "a2dp", "browser-fullscreen"]
MUSIC_STREAM = "tirefillassist"
FW = os.path.join(os.path.dirname(DEFAULT_LIB), "..", "..", "..", "..")
PIPEWIRE_CONF = os.path.join(FW, "etc", "pipewire", "pipewire.conf.d", "tesla-pipewire.conf")
ASOUND_CONF = os.path.join(FW, "etc", "asound-pipewire.conf")
ALSA_PIPEWIRE_CONF = os.path.join(FW, "usr", "share", "alsa", "alsa.conf.d", "50-pipewire.conf")

STATUSBAR_CTOR = "_ZN9StatusBarC2EP11DisplayView"
MENU_INIT = "_ZN19TcpdumpDropDownMenu14initUIMLLayoutEv"
ASSETS = os.path.join(os.path.dirname(DEFAULT_LIB), "..", "assets")
ROW_STYLE_BASE = "ProfileDropdown/FooterButton"  # the profile dropdown's own button rows
ESM_INSTANCE = "_ZN22ExternalSpeakerManager8instanceEv"

failures = []


def check(ok, what):
    print(("ok    " if ok else "FAIL  ") + what)
    if not ok:
        failures.append(what)


class Elf:
    def __init__(self, data):
        self.data = data
        shoff, = struct.unpack_from("<Q", data, 0x28)
        shentsize, shnum, shstrndx = struct.unpack_from("<HHH", data, 0x3A)
        raw = [struct.unpack_from("<IIQQQQIIQQ", data, shoff + i * shentsize) for i in range(shnum)]
        names = raw[shstrndx]
        self.sec = {}
        for s in raw:
            end = data.index(b"\0", names[4] + s[0])
            self.sec[data[names[4] + s[0]:end].decode()] = s
        phoff, = struct.unpack_from("<Q", data, 0x20)
        phentsize, phnum = struct.unpack_from("<HH", data, 0x36)
        self.loads = []
        for i in range(phnum):
            p_type, p_flags, p_off, p_va, _, p_filesz, _, _ = struct.unpack_from("<IIQQQQQQ", data, phoff + i * phentsize)
            if p_type == 1:
                self.loads.append((p_va, p_off, p_filesz))
        dynsym, dynstr = self.sec[".dynsym"], self.sec[".dynstr"]
        self.syms = []
        for i in range(dynsym[5] // 24):
            st_name, st_info, _, st_shndx, st_value, st_size = struct.unpack_from("<IBBHQQ", data, dynsym[4] + i * 24)
            end = data.index(b"\0", dynstr[4] + st_name)
            self.syms.append((data[dynstr[4] + st_name:end].decode(), st_shndx, st_value, st_size))
        self.by_name = {n: (v, z) for n, sh, v, z in self.syms if sh}
        got_name = {}
        for rel, want in ((".rela.plt", 7), (".rela.dyn", 6)):  # JUMP_SLOT, GLOB_DAT
            s = self.sec.get(rel)
            for i in range((s[5] if s else 0) // 24):
                r_off, r_info, _ = struct.unpack_from("<QQq", data, s[4] + i * 24)
                if r_info & 0xFFFFFFFF == want:
                    got_name[r_off] = (want, self.syms[r_info >> 32][0])
        self.got = {a: n for a, (t, n) in got_name.items() if t == 6}
        # .plt stubs are 16 bytes, `mov r11d,idx; jmp *[rip+slot]` (or a bare `jmp *[rip+slot]`);
        # .plt.got stubs are 8 bytes, `jmp *[rip+slot]; xchg ax,ax`, through a GLOB_DAT slot.
        self.plt = {}      # .plt stub -> name (what csdk's plt: means)
        self.pltgot = {}   # .plt.got stub -> name (csdk does not count these)
        for sec, stride, want in ((".plt", 16, 7), (".plt.got", 8, 6)):
            s = self.sec.get(sec)
            for stub in range(s[3], s[3] + s[5], stride) if s else ():
                b = self.read(stub, stride)
                at = 0 if b[:2] == b"\xff\x25" else 6 if b[6:8] == b"\xff\x25" else None
                if at is None:
                    continue
                slot = stub + at + 6 + struct.unpack_from("<i", b, at + 2)[0]
                if got_name.get(slot, (0,))[0] == want:
                    (self.plt if sec == ".plt" else self.pltgot)[stub] = got_name[slot][1]
        self.plt_of = {}
        for a, n in self.plt.items():
            self.plt_of.setdefault(n, a)

    def off(self, va):
        for p_va, p_off, size in self.loads:
            if p_va <= va < p_va + size:
                return va - p_va + p_off
        raise ValueError(f"va {va:#x} is not file-backed")

    def read(self, va, n):
        o = self.off(va)
        return self.data[o:o + n]


def disasm(path, start, stop):
    """[(va, mnemonic, operands, rip_target)] for [start, stop), AT&T syntax."""
    out = subprocess.run([OBJDUMP, "-d", "--no-show-raw-insn", f"--start-address={start:#x}",
                          f"--stop-address={stop:#x}", path], check=True, capture_output=True, text=True).stdout
    insns = []
    prefix_at = None  # objdump prints a prefix (lock, rep...) on its own line: it starts the next instruction
    for line in out.splitlines():
        m = re.match(r"\s*([0-9a-f]+):\s+(\S+)\s*(.*)$", line)
        if not m:
            continue
        ops = m.group(3)
        if m.group(2) in PREFIXES and not ops.split("#")[0].strip():
            prefix_at = int(m.group(1), 16) if prefix_at is None else prefix_at
            continue
        rip = re.search(r"#\s*0x([0-9a-f]+)", ops)
        va = int(m.group(1), 16) if prefix_at is None else prefix_at
        prefix_at = None
        insns.append((va, m.group(2), ops.split("#")[0].split("<")[0].strip(),
                      int(rip.group(1), 16) if rip else None))
    return insns


def operands(ops):
    """AT&T operands split on commas at parenthesis depth 0: 0x968(%rbx,%r12,8) stays one operand."""
    parts, depth, cur = [], 0, ""
    for ch in ops:
        depth += (ch == "(") - (ch == ")")
        if ch == "," and depth == 0:
            parts.append(cur.strip())
            cur = ""
        else:
            cur += ch
    return parts + [cur.strip()] if cur.strip() else parts


PREFIXES = {"lock", "rep", "repe", "repz", "repne", "repnz"}


def branch_target(ops):
    m = re.fullmatch(r"0x([0-9a-f]+)", ops.strip())
    return int(m.group(1), 16) if m else None


def apply_changes(lib, rules):
    run = subprocess.run([CSDK, "rules", "test", rules, lib], capture_output=True, text=True)
    if run.returncode != 0:
        print(run.stdout + run.stderr)
        sys.exit("FAIL  csdk rules test refused the rule set")
    data = bytearray(open(lib, "rb").read())
    changes = re.findall(r"offset 0x([0-9a-f]+) expected ([0-9a-f]+) replacement ([0-9a-f]+)", run.stdout)
    for off, exp, rep in changes:
        o = int(off, 16)
        assert data[o:o + len(exp) // 2].hex() == exp, f"expected bytes differ at {off}"
        data[o:o + len(rep) // 2] = bytes.fromhex(rep)
    return bytes(data), len(changes)


def capture_esm(elf):
    """The manager pointer instance() tests first: mov rax,[rip+X]; test rax,rax; je."""
    va, size = elf.by_name[ESM_INSTANCE]
    body = elf.read(va, size)
    i = body.find(bytes.fromhex("488b05"))
    assert body[i + 7:i + 10] == bytes.fromhex("4885c0"), "instance() no longer starts with the pointer test"
    return va + i + 7 + struct.unpack_from("<i", body, i + 3)[0]


def name_of(elf, va, caps):
    if va in elf.plt:
        return "plt:" + elf.plt[va]
    if va in elf.pltgot:
        return "pltgot:" + elf.pltgot[va]
    if va in elf.got:
        return "got:" + elf.got[va]
    for k, v in caps.items():
        if v == va:
            return "cap:" + k
    for n, sh, v, z in elf.syms:
        if sh and v == va:
            return "sym:" + n
    for n, sh, v, z in elf.syms:
        if sh and z and v < va < v + z:
            return f"sym:{n}+{va - v:#x}"
    return f"?{va:#x}"


def check_blob(elf, path, blob, lay, data_label, caps, required):
    """The generic checks of one blob. Returns (host_va, code_end, insns, entries, strings)."""
    tag = blob["name"]
    host_va, host_size = elf.by_name[blob["symbol"]]
    size = len(blob["hex"]) // 2
    code_end = host_va + lay[data_label]
    check(size <= host_size, f"{tag}: blob is {size} bytes, host {blob['symbol']} holds {host_size}")
    insns = disasm(path, host_va, code_end)
    starts = {i[0] for i in insns}
    reached = set()
    for va, mn, ops, rip in insns:
        if mn.startswith(("j", "call")) and "*" in ops:
            check(False, f"{tag} {va:#x}: indirect branch {mn} {ops}")
            continue
        if mn.startswith(("j", "call")):
            t = branch_target(ops)
            if host_va <= t < code_end:
                if t not in starts:
                    check(False, f"{tag} {va:#x}: {mn} into the middle of an instruction at {t:#x}")
            else:
                reached.add(name_of(elf, t, caps))
        if rip is not None and not (host_va <= rip < host_va + size):
            reached.add(name_of(elf, rip, caps))
    print(f"{tag} reaches:", ", ".join(sorted(reached)))
    for r in sorted(reached - ALLOWED):
        check(False, f"{tag} reaches {r}, which is not allowlisted")
    check(not (reached - ALLOWED), f"{tag}: every outside target is allowlisted")
    entries = blob.get("entries", {})
    for name, off in entries.items():
        check(host_va + off in starts, f"{tag}: entry {name} (+{off:#x}) starts an instruction")
    for name in required:
        check(name in entries, f"{tag}: entry {name} exists")
    for _, mn, ops, _ in insns:
        ops_list = operands(ops)
        dest = ops_list[-1] if len(ops_list) > 1 or mn.startswith(("inc", "dec", "not", "neg")) else ""
        if "(" in dest and not mn.startswith(("call", "j", "cmp", "test", "push", "lea", "nop")) \
                and "%rsp" not in dest and "%rip" not in dest:
            check(dest in STORES_ALLOWED[tag], f"{tag} writes memory only where the design says: {mn} {ops}")
    data = bytes.fromhex(blob["hex"])[code_end - host_va:]
    return host_va, code_end, insns, entries, [x.decode() for x in data.split(b"\0") if x]


def calls_in(insns, host_va, code_end, lay, label):
    """[(mnemonic, operands, branch target)] of the calls and movl's in a global label's range."""
    start = lay.get(label)
    if start is None:
        return []
    stop = min([v for v in lay.values() if v > start] + [code_end - host_va])
    return [(mn, o, branch_target(o)) for va, mn, o, _ in insns
            if host_va + start <= va < host_va + stop and (mn.startswith("call") or mn in ("movl", "xorl", "xorps"))]


def check_qs(elf, insns, host_va, code_end, entries, lay):
    """qs's own checks: the play order, the fart command's level, update's refresh."""
    plt = elf.plt_of
    sp = host_va + lay.get("set_pending", -1)
    seq = [t for mn, o, t in calls_in(insns, host_va, code_end, lay, "play") if mn.startswith("call")]
    want = [plt["_ZN22ExternalSpeakerManager19stopAllSoundPlayersEv"], sp,
            plt["_ZN22ExternalSpeakerManager17playSoundFromTypeENS_15SoundPlayerTypeE"], sp]
    check(any(seq[i:i + 4] == want for i in range(len(seq))),
          "play: stopAllSoundPlayers, arm, playSoundFromType, disarm, in that order (no arm outlives the call)")
    pl = [x for x in calls_in(insns, host_va, code_end, lay, "play") if x[0] != "xorl"]
    k = next((i for i, x in enumerate(pl) if x[2] == want[2]), None)
    check(k is not None and k > 0 and pl[k - 1][0] == "movl" and pl[k - 1][1] == f"${FART_PLAYER_TYPE:#x}, %esi",
          f"play: plays through SoundPlayerType {FART_PLAYER_TYPE} (the fart player)")
    fc = [t for mn, o, t in calls_in(insns, host_va, code_end, lay, "fart_command") if mn.startswith("call")]
    check(host_va + lay.get("usb_count", -1) in fc, "fart_command re-checks the row against usb_count")
    check(sp in fc, "fart_command consumes the arm (set_pending)")
    dbv = plt["_ZN22ExternalSpeakerManager25setExternalSpeakerDbValueEd"]
    fstart = host_va + lay.get("fart_command", -1)
    fins = [x for x in insns if fstart <= x[0] < host_va + next((v for v in sorted(lay.values()) if v > lay.get("fart_command", 0)), 0)]
    check(level_zero_before_every(fins, dbv), "fart_command sets the outside level to 0 dB (Tesla's cap) for a menu sound (every call)")
    internal_calls = {branch_target(o) for _, mn, o, _ in insns
                      if mn.startswith("call") and host_va <= (branch_target(o) or -1) < code_end}
    check(host_va + entries.get("menu_refresh", -1) in internal_calls, "update refreshes the dropdown rows (calls menu_refresh)")
    # the Music row's label follows qs2's relay field, not Tesla's preview state
    rins = [x for x in insns if host_va + lay["menu_refresh"] <= x[0] < host_va + lay["play"]]
    check(any(x[1] == "cmpq" and x[2] == f"$0x0, {MENU_MUSIC:#x}(%rbx)" for x in rins),
          f"menu_refresh: the Music row reads 'Stop music outside' while menu+{MENU_MUSIC:#x} (the relay) is set")


def level_zero_before_every(ins, dbv):
    """Every call to setExternalSpeakerDbValue in ins has xmm0 zeroed in the 3 instructions before it."""
    lvl = [j for j, x in enumerate(ins) if x[1].startswith("call") and branch_target(x[2]) == dbv]
    return len(lvl) >= 1 and all(any(x[1] in ("xorps", "pxor", "xorpd") and x[2] == "%xmm0, %xmm0"
                                     for x in ins[max(0, j - 3):j]) for j in lvl)


def check_play(elf, orig, path, host_va, entries, strings, host2_va, entries2, strings2):
    for sym in HONK_PATH:
        va, size = elf.by_name[sym]
        check(elf.read(va, size) == orig.read(va, size), f"honk path unchanged: {sym}")
    for sym in STOCK_AGAIN:
        va, size = elf.by_name[sym]
        check(elf.read(va, size) == orig.read(va, size), f"stock again (no longer patched): {sym}")
    for i, sym in enumerate(ROW_SLOTS):
        va, _ = elf.by_name[sym]
        first = disasm(path, va, va + 10)
        if i == MUSIC_ROW:
            ok = bool(first) and first[0][1] == "jmp" and branch_target(first[0][2]) == host2_va + entries2.get("music_toggle", -1)
            check(ok, f"row {i}: {sym} starts with jmp qs2's music_toggle")
            continue
        ok = (len(first) >= 2 and first[0][1] == "movl" and first[0][2] == f"${i:#x}, %esi"
              and first[1][1] == "jmp" and branch_target(first[1][2]) == host_va + entries.get("play", -1))
        check(ok, f"row {i}: {sym} starts with mov ${i},%esi; jmp play")
    gva, _ = elf.by_name[FART_GET_COMMAND]
    check(elf.read(gva + 5, 2) == b"\x90\x90" and orig.read(gva, 7) == bytes.fromhex("415741564989ff"),
          "fart hook: getCommand's 7 replaced bytes were push r15; push r14; mov r15,rdi (now jmp + 2 nops)")
    first = disasm(path, gva, gva + 5)
    check(bool(first) and first[0][1] == "jmp" and branch_target(first[0][2]) == host_va + entries.get("fart_command", -1),
          "fart hook: FartSoundPlayer::getCommand starts with jmp fart_command")
    import gen
    code_end = host_va + gen.layout()["qs_data"]
    ins = disasm(path, host_va, code_end)
    back = [k for k, x in enumerate(ins) if x[1] == "jmp" and branch_target(x[2]) == gva + 7]
    check(len(back) == 1 and [(x[1], x[2]) for x in ins[back[0] - 3:back[0]]] ==
          [("pushq", "%r15"), ("pushq", "%r14"), ("movq", "%rdi, %r15")],
          "fart trampoline: the unarmed path replays the 7 bytes, then jumps to getCommand+7")
    cmd = [x for x in strings if x.startswith("gst-launch-1.0 ")]
    check(len(cmd) == 1 and 'alsasink device="fart"' in cmd[0] and 'location="%1"' in cmd[0],
          "the command is Tesla's fart pipeline (alsasink device=\"fart\") with the path quoted")
    # Loudness (owner 2026-11-29: "external speaker volume maxing"): the car already gives this stream
    # the top exterior level (sink_volume.exterior 0 dB, the megaphone gets -5/-25), so the signal is the
    # lever: high-pass for the small horn speaker, compress, make up gain, soft-limit. Measured on the car:
    # +5.7..+10 dB average loudness. Every element was checked present on the car (GStreamer 1.26.5).
    stages = ["audiocheblimit mode=high-pass", "audiodynamic", "mode=compressor", "volume volume=", "rglimiter"]
    check(len(cmd) == 1 and all(x in cmd[0] for x in stages) and
          cmd[0].index("rglimiter") > cmd[0].index("volume volume=") > cmd[0].index("audiodynamic"),
          "the command maximises loudness: high-pass, compressor, gain, then a limiter (in that order)")
    va, _ = elf.by_name[REFRESH_SLOT]
    first = disasm(path, va, va + 5)
    check(bool(first) and first[0][1] == "jmp" and branch_target(first[0][2]) == host_va + entries.get("menu_refresh", -1),
          f"refresh: {REFRESH_SLOT} starts with jmp menu_refresh (the toggles' labels follow stateChanged)")
    # the fart row: Tesla's own fart command (an internal call to the trampoline) with the chain spliced in
    lay = gen.layout()
    tramp = [ins[k - 3][0] for k in back] if back else []
    fstart = host_va + lay.get("fart_command", -1)
    fend = host_va + min([v for v in lay.values() if v > lay.get("fart_command", 1 << 30)] + [code_end - host_va])
    fcalls = [branch_target(x[2]) for x in ins if fstart <= x[0] < fend and x[1].startswith("call")]
    check(bool(tramp) and tramp[0] in fcalls, "fart row: fart_command calls Tesla's own getCommand (through the trampoline)")
    check(elf.plt_of["_ZN7QString7replaceERKS_S1_N2Qt15CaseSensitivityE"] in fcalls,
          "fart row: the chain is spliced into Tesla's fart command with QString::replace")
    check(" ! audioconvert ! audioresample ! " in strings and
          " ! audioconvert ! audio/x-raw,format=F32LE ! " + CHAIN + " ! audioconvert ! audioresample ! " in strings,
          "fart row: replace(' ! audioconvert ! audioresample ! ', the same chain as the USB rows)")
    check(len(cmd) == 1 and CHAIN in cmd[0], "USB rows: the command carries the same chain")
    for want in ["Megaphone", "Stop megaphone", "Music outside", "Stop music outside", "Fart", "2stateChanged()", "1dumpTrace()"]:
        check(want in strings, f"the blob carries the string {want!r}")
    pc = {branch_target(x[2]) for x in ins if host_va + lay.get("play", -1) <= x[0] < host_va + min(
        [v for v in lay.values() if v > lay.get("play", 1 << 30)] + [code_end - host_va]) and x[1].startswith("call")}
    for fn in ("_ZN22ExternalSpeakerManager14startMegaphoneEv", "_ZN22ExternalSpeakerManager13stopMegaphoneEv"):
        check(elf.plt_of[fn] in pc, f"play calls Tesla's {fn} (the Megaphone toggle)")
    check(elf.plt_of["_ZN22ExternalSpeakerManager22previewSoundCollectionEPK23ExternalSoundCollection"] not in pc,
          "play no longer starts Tesla's Boombox music (the Music row is qs2's relay)")
    # the megaphone overlay: Tesla's script with the chain inserted before its final convert/queue/sink
    ok = os.path.exists(MEGAPHONE_SCRIPT) and os.path.exists(TESLA_MEGAPHONE)
    if ok:
        mine, tesla = open(MEGAPHONE_SCRIPT).read(), open(TESLA_MEGAPHONE).read()
        tail = "    ! audioconvert \\\n    ! queue \\\n    ! alsasink sync=false device=megaphone"
        ok = tail in tesla and mine == tesla.replace(tail, "    ! audioconvert \\\n    ! audio/x-raw,format=F32LE \\\n"
            + "".join(f"    ! {x.strip()} \\\n" for x in MEGAPHONE_CHAIN.split("!")) + tail)
    check(ok, "megaphone overlay = Tesla's /usr/bin/megaphone + the (gentler) chain before its final sink")
    check("qsPendingUsbSound" in strings, "qs carries the string 'qsPendingUsbSound'")
    for want in ["2tapped(ControlBase*)"] + ["1" + re.sub(r"^_ZN19TcpdumpDropDownMenu\d+", "", s)[:-2] + "()" for s in ROW_SLOTS]:
        check(want in strings2, f"qs2 (menu_init) carries the string {want!r}")


def disasm_bytes(elf, va, size):
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "orig.so")
        open(path, "wb").write(elf.data)
        return disasm(path, va, va + size)


def check_menu(elf, path, rules, host2_va, entries2, strings):
    va, size = elf.by_name[MENU_INIT]
    blob2 = next((b for b in rules["blobs"] if b["name"] == "qs2"), {})
    check(blob2.get("symbol") == MENU_INIT and va == host2_va and entries2.get("menu_init") == 0,
          "init: qs2 sits over TcpdumpDropDownMenu::initUIMLLayout() with menu_init at offset 0")
    uiml = open(os.path.join(ASSETS, "uiml", "tcpdump_dropdown.uiml")).read()
    content = uiml[uiml.index('name="TcpdumpDropdownContent"'):]
    slots = re.findall(r'<Template name="([^"]+)"', content)
    check(len(slots) == 11, f"the template has 11 button slots ({len(slots)})")
    missing = [n for n in slots if n not in strings]
    check(not missing, "menu_init names every slot of TcpdumpDropdownContent (to hide them all)" +
          (f": missing {missing}" if missing else ""))
    styles = [x for x in strings if x.startswith(ROW_STYLE_BASE)]
    check(len(styles) == 1, f"rows get the profile dropdown's own style {ROW_STYLE_BASE}")
    # ButtonView::updatePaddings: label rect = button rect - LabelPadding, so a NEGATIVE left value
    # insets the text (Tesla's ProfileDropdown/ProfileSettings row uses LabelPadding:-30,0,0,0).
    pad = re.search(r"LabelPadding:\s*(-?\d+)", styles[0]) if styles else None
    check(pad is not None and int(pad.group(1)) < 0, "row text is inset (negative left LabelPadding, as Tesla's profile rows)")
    conf = open(os.path.join(ASSETS, "styles-common.conf")).read()
    block = conf[conf.index("[ProfileDropdown]"):]
    block = block[:block.index("\n[", 1)]
    check(re.search(r"^FooterButton\s*=", block, re.M) is not None, f"{ROW_STYLE_BASE} exists in styles-common.conf")


def qt_arg(fmt, a):
    """QString::arg(a): every occurrence of the lowest-numbered %n (n = 1..99) becomes a. Text that a
    replacement inserts is not scanned again."""
    nums = [int(m) for m in re.findall(r"%(\d\d?)", fmt)]
    if not nums:
        raise ValueError("QString::arg: argument missing")
    low = min(nums)
    return re.sub(r"%(\d\d?)", lambda m: a if int(m.group(1)) == low else m.group(0), fmt)


def null_sink_block(conf, name):
    """The `{ factory = adapter ... }` block of a null sink named name in tesla-pipewire.conf, or ''."""
    m = re.search(r'node\.name\s*=\s*"%s"' % re.escape(name), conf)
    if not m:
        return ""
    start = conf.rfind("{ factory = adapter", 0, m.start())
    end = conf.find("\n    }\n", m.end())
    return conf[start:end] if start >= 0 and end >= 0 else ""


def check_music(elf, orig, lib, path, insns, host_va, code_end, entries, lay, strings):
    """Music outside through the chain (qs2; design MUSIC-OUTSIDE.md)."""
    plt = elf.plt_of
    calls = lambda label: [x for x in calls_in(insns, host_va, code_end, lay, label)]
    targets = lambda label: [t for mn, o, t in calls(label) if mn.startswith("call")]
    at = lambda label: host_va + lay.get(label, -1)
    # the two sites
    va, _ = elf.by_name[TICK_SLOT]
    first = disasm(path, va, va + 5)
    check(bool(first) and first[0][1] == "jmp" and branch_target(first[0][2]) == host_va + entries.get("music_tick", -1),
          f"tick: {TICK_SLOT} starts with jmp qs2's music_tick")
    # the toggle
    t = targets("music_toggle")
    check(at("music_start") in t and at("music_stop") in t, "music_toggle starts the relay when none runs, else stops it")
    check(plt["_ZN14DisclosureView7dismissEv"] in t and plt["_ZN19TcpdumpDropDownMenu9dumpTraceEv"] in t,
          "music_toggle closes the dropdown and redraws the labels (dumpTrace = menu_refresh)")
    # start: Tesla's Boombox music off, stream on Exterior, 0 dB, the process with PIPEWIRE_ALSA, start, tick
    c = calls("music_start")
    t = targets("music_start")
    order = [plt["_ZN22ExternalSpeakerManager14inPreviewStateEv"], at("stream_enable"),
             plt["_ZN22ExternalSpeakerManager25setExternalSpeakerDbValueEd"], plt["_Znwm"],
             plt["_ZN8QProcessC1EP7QObject"], plt["_ZN19QProcessEnvironment17systemEnvironmentEv"],
             plt["_ZN19QProcessEnvironment6insertERK7QStringS2_"],
             plt["_ZN8QProcess21setProcessEnvironmentERK19QProcessEnvironment"],
             plt["_ZN8QProcess5startERK7QString6QFlagsIN9QIODevice12OpenModeFlagEE"], at("tick_arm")]
    pos = [t.index(x) if x in t else -1 for x in order]
    check(-1 not in pos and pos == sorted(pos),
          "music_start: Boombox check, stream on, 0 dB, new QProcess, environment, start, tick (in that order)")
    check(plt["_ZN22ExternalSpeakerManager11stopPreviewEv"] in t, "music_start stops Tesla's Boombox music (not outside twice)")
    k = next((i for i, x in enumerate(c) if x[2] == at("stream_enable")), None)
    check(k is not None and k >= 2 and {c[k - 2][1], c[k - 1][1]} == {"$0x1, %edi", "$0x2, %esi"},
          "music_start: the stream goes on (1) to Audio::StreamSink 2, Exterior, as ExternalSoundPlayer::playSound() passes")
    sins = [x for x in insns if at("music_start") <= x[0] < at("music_stop")]
    check(level_zero_before_every(sins, plt["_ZN22ExternalSpeakerManager25setExternalSpeakerDbValueEd"]),
          "music_start: the outside level is 0 dB, Tesla's cap")
    k = next((i for i, x in enumerate(c) if x[2] == plt["_Znwm"]), None)
    check(k is not None and c[k - 1][1] == "$0x10, %edi", "music_start: allocates 0x10 bytes for the QProcess, as playSound() does")
    k = next((i for i, x in enumerate(c) if x[2] == plt["_ZN8QProcess5startERK7QString6QFlagsIN9QIODevice12OpenModeFlagEE"]), None)
    check(k is not None and c[k - 1][1] == "$0x3, %edx", "music_start: QProcess::start(command, ReadWrite)")
    check(any(x[1] == "movq" and x[2] == f"%r12, {MENU_MUSIC:#x}(%rbx)" for x in sins),
          f"music_start keeps the process in menu+{MENU_MUSIC:#x}")
    # stop: kill, deleteLater, stream off, Tesla's level policy
    c = calls("music_stop")
    t = targets("music_stop")
    for fn in ("_ZN8QProcess4killEv", "_ZN7QObject11deleteLaterEv",
               "_ZN22ExternalSpeakerManager32releaseExternalSpeakerAfterSoundEv"):
        check(plt[fn] in t, f"music_stop calls {fn}")
    k = next((i for i, x in enumerate(c) if x[2] == at("stream_enable")), None)
    check(k is not None and k >= 2 and {c[k - 2][1], c[k - 1][1]} == {"%edi, %edi", "%esi, %esi"},
          "music_stop: the stream goes off (0, sink 0), as stopStaleTrickOrTreatAmbient() turns one off")
    stins = [x for x in insns if at("music_stop") <= x[0] < at("stream_enable")]
    check(any(x[1] == "movq" and x[2] == f"$0x0, {MENU_MUSIC:#x}(%rbx)" for x in stins),
          f"music_stop clears menu+{MENU_MUSIC:#x} (the label and the tick see it stopped)")
    # tick: running -> 0 dB again and re-arm; exited -> stop and redraw
    t = targets("music_tick")
    check(plt["_ZNK8QProcess5stateEv"] in t and at("music_stop") in t and at("tick_arm") in t,
          "music_tick: reads the process state; cleans up an exited relay; re-arms while it runs")
    tins = [x for x in insns if at("music_tick") <= x[0] < at("music_start")]
    check(level_zero_before_every(tins, plt["_ZN22ExternalSpeakerManager25setExternalSpeakerDbValueEd"]),
          "music_tick holds the outside level at 0 dB (a Tesla sound ending drops it without a signal)")
    c = calls("tick_arm")
    k = next((i for i, x in enumerate(c) if x[2] == plt["_ZN6QTimer10singleShotEiP7QObjectPKc"]), None)
    check(k is not None and c[k - 1][1] == "$0x3e8, %edi" and "1startStopFtracing()" in strings,
          "tick_arm: QTimer::singleShot(1000 ms, the menu, startStopFtracing())")
    # the stream call: Tesla's own client name and our stream, on the manager's Audio
    t = targets("stream_enable")
    check(plt["_ZN5Audio17asyncStreamEnableERK7QStringS2_RKbRKNS_10StreamSinkEPvb"] in t,
          "stream_enable calls Audio::asyncStreamEnable")
    eins = [x for x in insns if at("stream_enable") <= x[0] < at("arg_ascii")]
    check(any(x[1] == "movq" and x[2] == "0x10(%rbp), %rdi" for x in eins),
          "stream_enable: on the manager's Audio (+0x10), as stopStaleTrickOrTreatAmbient() does")
    check("external-speaker-manager" in strings and MUSIC_STREAM in strings,
          f"stream_enable: client 'external-speaker-manager', stream '{MUSIC_STREAM}'")
    # the command, built the way music_start builds it
    try:
        cmd = next(x for x in strings if x.startswith("gst-launch-1.0 "))
        branch = next(x for x in strings if x.startswith("alsasrc "))
        b = strings.index(branch)
        sources = strings[b + 1:strings.index("PIPEWIRE_ALSA")]
        full = cmd
        for src in sources:
            full = qt_arg(qt_arg(full, branch), src)
        full = qt_arg(full, "")
    except (StopIteration, ValueError) as e:
        check(False, f"the relay command can be built: {e}")
        return
    print("relay command:", full)
    check(sources == MUSIC_SOURCES, f"the relay taps the music sinks {MUSIC_SOURCES} ({sources})")
    check(MUSIC_STREAM not in sources, "the relay never taps its own output (no feedback)")
    check("%" not in full and '"' not in full, "the command has no placeholder left and no quotes (QProcess splits it on spaces)")
    check(full.startswith("gst-launch-1.0 -q ") and full.count("alsasrc ") == len(sources), "one gst-launch-1.0, one branch per source")
    for src in sources:
        want = (f"alsasrc device=pipewire:NODE={src} ! audioconvert ! audio/x-raw,format=F32LE ! {CHAIN}"
                f" ! audioconvert ! audioresample ! alsasink device={MUSIC_STREAM}")
        check(want in full, f"branch {src}: its sink's monitor, to F32, the same chain as the menu sounds, into {MUSIC_STREAM}")
    env = strings[strings.index("PIPEWIRE_ALSA") + 1]
    props = set(re.findall(r"([\w.-]+)=(\S+)", env))
    check(env.startswith("{") and env.endswith("}") and props == {("stream.capture.sink", "true"), ("node.dont-fallback", "true")},
          "PIPEWIRE_ALSA: capture the target sink's monitor, never fall back to another node")
    # the firmware the relay relies on
    conf = open(PIPEWIRE_CONF).read()
    for src in sources + [MUSIC_STREAM]:
        blk = null_sink_block(conf, src)
        check("support.null-audio-sink" in blk and "Audio/Sink" in blk and re.search(r"monitor\s*=\s*true", blk) is not None,
              f"tesla-pipewire.conf: {src} is a null sink with monitor ports")
    asound = open(ASOUND_CONF).read()
    check(re.search(r'pcm\.%s\s*\{\s*type pipewire\s*playback_node "%s"' % (MUSIC_STREAM, MUSIC_STREAM), asound) is not None,
          f"asound-pipewire.conf: pcm.{MUSIC_STREAM} plays into the {MUSIC_STREAM} node")
    alsa = open(ALSA_PIPEWIRE_CONF).read()
    check(re.search(r"pcm\.pipewire\s*\{\s*@args \[[^\]]*\bNODE\b", alsa) is not None and "capture_node $NODE" in alsa,
          "50-pipewire.conf: pcm.pipewire's NODE argument is the capture target")
    # the field: nothing stock touches menu+0x9a8 but initUIMLLayout (now qs2); the constructor zeroes it
    used = []
    for n, sh, v, z in orig.syms:
        if sh and z and n.startswith(("_ZN19TcpdumpDropDownMenu", "_ZN20TcpdumpStatusBarItem")) and n != MENU_INIT:
            if any(f"{MENU_MUSIC:#x}(" in o for _, _, o, _ in disasm(lib, v, v + z)):
                used.append(n)
    check(not used, f"no stock Tcpdump menu or item code uses menu+{MENU_MUSIC:#x} (initUIMLLayout aside)" +
          (f": {used}" if used else ""))
    cva, csz = orig.by_name["_ZN19TcpdumpDropDownMenuC2EP10ButtonView17DropDownMenuStyle"]
    ctor = disasm(lib, cva, cva + csz)
    st = [k for k, x in enumerate(ctor) if x[1] in ("movups", "vmovups", "movdqu", "vmovdqu")
          and x[2] == f"%xmm0, {MENU_MUSIC - 8:#x}(%rbx)"]
    zero = {("xorps", "%xmm0, %xmm0"), ("pxor", "%xmm0, %xmm0"), ("vxorps", "%xmm0, %xmm0, %xmm0"),
            ("vpxor", "%xmm0, %xmm0, %xmm0")}
    check(len(st) == 1 and any((x[1], x[2]) in zero for x in ctor[max(0, st[0] - 16):st[0]])
          and not any("%xmm0" in x[2].split(",")[-1] and (x[1], x[2]) not in zero for x in ctor[max(0, st[0] - 16):st[0]]
                      if not x[1].endswith(("movdqu", "movups"))),
          f"the menu's constructor zeroes menu+{MENU_MUSIC - 8:#x}..+{MENU_MUSIC + 7:#x} (a zeroed xmm0, 16 bytes)")
    va, _ = orig.by_name[TICK_SLOT]
    check(orig.read(va, 10).hex() == "41574156415541545553", f"{TICK_SLOT}'s stock prologue is what the tick site finds")


def check_statusbar(elf, path):
    va, size = elf.by_name[STATUSBAR_CTOR]
    insns = disasm(path, va, va + size)
    rt = elf.plt_of["_ZN10RuntimeEnv8instanceEv"]
    tcp = [a for a, n in elf.plt.items() if n.startswith("_ZN20TcpdumpStatusBarItemC")]
    sysload = [a for a, n in elf.plt.items() if n.startswith("_ZN23SystemLoadStatusBarItemC")]
    add = [a for a, n in elf.plt.items() if n.startswith("_ZN13StatusBarView13addStatusItem")]
    idx = [i for i, x in enumerate(insns) if x[1].startswith("call") and branch_target(x[2]) == rt]
    found = False
    for i in idx:
        if insns[i + 1][1] == "cmpb" and "0x9(%rax)" in insns[i + 1][2]:
            found = True
            check(insns[i + 2][1] == "nop" and insns[i + 3][1] == "nop",
                  "create: the RuntimeEnv+9 test no longer branches (je -> nop nop)")
            following = [branch_target(x[2]) for x in insns[i + 2:i + 16] if x[1].startswith("call")]
            check(bool(set(following) & set(tcp)), "create: the Tcpdump item constructor follows")
    check(found, "create: found RuntimeEnv::instance(); cmpb $0x0,0x9(%rax)")
    # The lock and profile items get DropDownMenuStyle = rightHandDrive(); stock gives the Tcpdump item
    # rightHandDrive() ^ 1 (it sat at the far right), which opens its menu the other way.
    tcall = [k for k, x in enumerate(insns) if x[1].startswith("call") and branch_target(x[2]) in tcp]
    check(len(tcall) == 1 and not any(x[1] == "xorl" and x[2] == "$0x1, %edx" for x in insns[max(0, tcall[0] - 6):tcall[0]]),
          "the speaker item's dropdown gets the profile menu's style (no xor $1 on its DropDownMenuStyle)")
    calls = [(k, x) for k, x in enumerate(insns) if x[1].startswith("call") and branch_target(x[2]) in sysload]
    check(len(calls) == 1, "SystemLoad constructor is called once in StatusBar::StatusBar")
    if calls:
        k = calls[0][0]
        after_add = next(insns[j + 1][0] for j in range(k, len(insns)) if insns[j][1].startswith("call")
                         and branch_target(insns[j][2]) in add)
        jumps = [x for x in insns[max(0, k - 10):k] if x[1] == "jmp" and branch_target(x[2]) == after_add]
        check(bool(jumps), "skip SystemLoad: a jmp before its operator new lands after its addStatusItem")


def main():
    lib = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else DEFAULT_LIB)
    if not os.path.exists(RULES):
        sys.exit(f"FAIL  no rule set at {os.path.relpath(RULES, ROOT)}: run quick-sounds/blob/gen.py")
    rules = json.load(open(RULES))
    patched, n = apply_changes(lib, RULES)
    print(f"{n} changes applied to a copy of {os.path.basename(lib)}")
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "lib.so")
        open(path, "wb").write(patched)
        elf = Elf(patched)
        caps = {"esm": capture_esm(elf)}
        sys.dont_write_bytecode = True  # no __pycache__ (it embeds local paths) for import gen
        sys.path.insert(0, HERE)
        import gen  # quick-sounds/blob/gen.py: where each blob's code ends and its strings begin
        blobs = {b["name"]: b for b in rules["blobs"]}
        check(sorted(blobs) == ["qs", "qs2"], "the rule set carries the two blobs, qs and qs2")
        lay, lay2 = gen.layout(gen.SRC), gen.layout(gen.SRC2)
        host_va, code_end, insns, entries, strings = check_blob(
            elf, path, blobs["qs"], lay, "qs_data", caps, ("update", "menu_refresh", "play", "fart_command"))
        check_qs(elf, insns, host_va, code_end, entries, lay)
        host2_va, code2_end, insns2, entries2, strings2 = check_blob(
            elf, path, blobs["qs2"], lay2, "qs2_data", caps, ("menu_init", "music_toggle", "music_tick"))
        check_menu(elf, path, rules, host2_va, entries2, strings2)
        orig = Elf(open(lib, "rb").read())
        check_play(elf, orig, path, host_va, entries, strings, host2_va, entries2, strings2)
        check_music(elf, orig, lib, path, insns2, host2_va, code2_end, entries2, lay2, strings2)
        check_statusbar(elf, path)
    if failures:
        sys.exit(f"{len(failures)} check(s) failed")
    print("all checks passed")


if __name__ == "__main__":
    main()
