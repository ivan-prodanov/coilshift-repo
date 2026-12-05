#!/usr/bin/env python3
"""Check the Quick Sounds rule set against a libQtCarGUI build.

    python3 -I quick-sounds/blob/verify.py [LIB]

Applies the change list `csdk rules test` derives to a temp copy of LIB, disassembles both
blobs (qs, qs2) and every patched site, and checks:
  - every branch and rip-relative operand in a blob's code lands inside that blob (a branch on
    an instruction start) or on an allowlisted PLT stub, GOT slot or captured address;
  - no blob has an indirect branch, and each fits its host function;
  - each site does what DESIGN.md and MUSIC-OUTSIDE-BETA.md say.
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
    # 1.1.0, qs2: Music outside (beta). The row starts Tesla's own Music outside and marks it with an
    # audiod stream (owner qs-music-beta, stream games); the package's service does the rest.
    "plt:_ZN5Audio17asyncStreamEnableERK7QStringS2_RKbRKNS_10StreamSinkEPvb",
    "got:GUI_audioReady",  # Tesla's guard before a stream call
    "sym:_ZN19TcpdumpDropDownMenu9dumpTraceEv",  # = jmp qs+menu_refresh: qs2 redraws the row labels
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
ROW_SLOTS = [  # row i's tapped() -> slot i, whose first bytes become `mov esi,i; jmp qs+play` (rows 1, 2: qs2)
    "_ZN19TcpdumpDropDownMenu28startAutoStopVariableTcpdumpEv",
    "_ZN19TcpdumpDropDownMenu24startStopVariableTcpdumpEv",
    "_ZN19TcpdumpDropDownMenu29startStopVariableTouchCaptureEv",
    "_ZN19TcpdumpDropDownMenu17togglePerfReadoutEv",
    "_ZN19TcpdumpDropDownMenu17frameMeterTopLeftEv",
    "_ZN19TcpdumpDropDownMenu20frameMeterBottomLeftEv",
    "_ZN19TcpdumpDropDownMenu21frameMeterBottomRightEv",
    "_ZN19TcpdumpDropDownMenu15frameMeterCloseEv",
    "_ZN19TcpdumpDropDownMenu17startStopFtracingEv",
]
MUSIC_ROWS = {1: "music_toggle", 2: "beta_toggle"}  # these rows' slots jump to qs2 instead
MENU_BETA = 0x9b0  # byte: 1 = the beta row started the music outside (stock initUIMLLayout's Ftrace button)
ROW8_FIELD = 0x9a8  # row 8's ButtonView* (stock initUIMLLayout's frame-meter button)
# The only memory each blob writes outside its own stack frame (AT&T operands):
STORES_ALLOWED = {
    "qs": {
        "(%rdi)",                 # lock dec of a QString's reference count
        "(%rcx)",                 # fart_command: the returned QString (the caller's sret slot), empty fallback
    },
    "qs2": {
        "(%rdi)",                 # lock dec of a QString's reference count
        "0x968(%rbx,%r12,8)",     # menu_init: the menu's row pointers
        f"{MENU_BETA:#x}(%rbx)",  # music_row: which row started the music outside
    },
}
BETA_CLIENT, BETA_STREAM = "qs-music-beta", "games"  # the marker the service acts on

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


def label_range(insns, host_va, code_end, lay, label):
    """The instructions of a global label's range (up to the next global label)."""
    start = lay.get(label)
    if start is None:
        return []
    stop = min([v for v in lay.values() if v > start] + [code_end - host_va])
    return [x for x in insns if host_va + start <= x[0] < host_va + stop]


def calls_in(insns, host_va, code_end, lay, label):
    """[(mnemonic, operands, branch target)] of the calls and movl's in a global label's range."""
    return [(mn, o, branch_target(o)) for va, mn, o, _ in label_range(insns, host_va, code_end, lay, label)
            if mn.startswith("call") or mn in ("movl", "xorl", "xorps")]


def level_zero_before_every(ins, dbv):
    """Every call to setExternalSpeakerDbValue in ins has xmm0 zeroed in the 3 instructions before it."""
    lvl = [j for j, x in enumerate(ins) if x[1].startswith("call") and branch_target(x[2]) == dbv]
    return len(lvl) >= 1 and all(any(x[1] in ("xorps", "pxor", "xorpd") and x[2] == "%xmm0, %xmm0"
                                     for x in ins[max(0, j - 3):j]) for j in lvl)


def check_qs(elf, insns, host_va, code_end, entries, lay):
    """qs's own checks: the play order, the fart command's level, update's refresh, the music labels."""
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
    check(level_zero_before_every(label_range(insns, host_va, code_end, lay, "fart_command"), dbv),
          "fart_command sets the outside level to 0 dB (Tesla's cap) for a menu sound (every call)")
    internal_calls = {branch_target(o) for _, mn, o, _ in insns
                      if mn.startswith("call") and host_va <= (branch_target(o) or -1) < code_end}
    check(host_va + entries.get("menu_refresh", -1) in internal_calls, "update refreshes the dropdown rows (calls menu_refresh)")
    # rows 1 and 2 share Tesla's preview state; the flag qs2 keeps says which of them started it
    rins = label_range(insns, host_va, code_end, lay, "menu_refresh")
    check(sum(x[1] == "cmpb" and x[2] == f"$0x0, {MENU_BETA:#x}(%rbx)" for x in rins) >= 1,
          f"menu_refresh: the Music outside rows' labels read menu+{MENU_BETA:#x} (which row started it)")
    check(host_va + lay.get("music_on", -1) in {branch_target(x[2]) for x in rins if x[1].startswith("call")},
          "menu_refresh: the Music outside rows' labels follow Tesla's preview state (music_on)")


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
        if i in MUSIC_ROWS:
            ok = bool(first) and first[0][1] == "jmp" and branch_target(first[0][2]) == host2_va + entries2.get(MUSIC_ROWS[i], -1)
            check(ok, f"row {i}: {sym} starts with jmp qs2's {MUSIC_ROWS[i]}")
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
    code_end = host_va + gen.layout(gen.SRC)["qs_data"]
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
    lay = gen.layout(gen.SRC)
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
    for want in ["Megaphone", "Stop megaphone", "Music outside", "Stop music outside", "Music outside (beta)",
                 "Stop music outside (beta)", "Fart", "2stateChanged()", "1dumpTrace()"]:
        check(want in strings, f"qs carries the string {want!r}")
    pc = {branch_target(x[2]) for x in ins if host_va + lay.get("play", -1) <= x[0] < host_va + min(
        [v for v in lay.values() if v > lay.get("play", 1 << 30)] + [code_end - host_va]) and x[1].startswith("call")}
    for fn in ("_ZN22ExternalSpeakerManager14startMegaphoneEv", "_ZN22ExternalSpeakerManager13stopMegaphoneEv"):
        check(elf.plt_of[fn] in pc, f"play calls Tesla's {fn} (the Megaphone toggle)")
    check(elf.plt_of["_ZN22ExternalSpeakerManager22previewSoundCollectionEPK23ExternalSoundCollection"] not in pc,
          "play no longer starts Tesla's Boombox music (both Music outside rows are qs2's music_row)")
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


MEGAPHONE_MAX_DB = "ExternalSpeakerMaxExternalDBMegaphone"
MEGAPHONE_MAX_KEY = b"externalsounds/max_external_db_megaphone\0"


def check_megaphone_level(elf, orig, path):
    """The megaphone's top level: the one registration of ExternalSpeakerMaxExternalDBMegaphone
    loads 0.0 instead of its -5.0 default, and the shared constant itself is untouched."""
    text = elf.sec[".text"]
    base, body = text[3], elf.read(text[3], text[5])
    tail = bytes.fromhex("ba01000000" "4c89e6" "488b3d")  # mov edx,1 (env); mov rsi,r12 (key); mov rdi,[GOT]
    sites = []
    for m in re.finditer(re.escape(tail), body):
        i = m.start()
        slot = base + i + 11 + struct.unpack_from("<i", body, i + 11)[0] + 4
        if elf.got.get(slot) == MEGAPHONE_MAX_DB and body[i - 20:i - 17] == bytes.fromhex("488d3d"):
            sites.append(base + i - 8)  # the 8-byte xmm0 load before it
    check(len(sites) == 1, f"one registration of {MEGAPHONE_MAX_DB} ({len(sites)})")
    if len(sites) != 1:
        return
    va = sites[0]
    lea = va - 12
    key = lea + 7 + struct.unpack_from("<i", elf.read(lea + 3, 4))[0]
    check(elf.read(key, len(MEGAPHONE_MAX_KEY)) == MEGAPHONE_MAX_KEY,
          "it is the externalsounds/max_external_db_megaphone registration")
    stock = orig.read(va, 8)
    const = va + 8 + struct.unpack_from("<i", stock, 4)[0]
    check(stock[:4] == bytes.fromhex("c5fb1005") and struct.unpack("<d", orig.read(const, 8))[0] == -5.0,
          "stock: it loads its default -5.0 dB from a shared .rodata constant")
    ins = disasm(path, va, va + 8)
    check([(x[1], x[2]) for x in ins] == [("vxorps", "%xmm0, %xmm0, %xmm0"), ("nopl", "(%rax)")],
          f"patched: the megaphone's top level is 0.0 dB (vxorps xmm0 + 4-byte nop): {[(x[1], x[2]) for x in ins]}")
    check(elf.read(const, 8) == orig.read(const, 8), "the shared -5.0 constant is unchanged")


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


MENU_CTOR = "_ZN19TcpdumpDropDownMenuC2EP10ButtonView17DropDownMenuStyle"
FTRACE_UPDATE = "_ZN19TcpdumpDropDownMenu25updateFtraceButtonDisplayEv"  # reads menu+0x9b0 as a ButtonView*
ROW8_SLOT_PROLOGUE = "41574156415541545553"
ASYNC_STREAM_ENABLE = "_ZN5Audio17asyncStreamEnableERK7QStringS2_RKbRKNS_10StreamSinkEPvb"


def cstring_va(elf, text):
    """The va of the NUL-terminated string text in a .rodata* section (.rodata.str1.1 and the like),
    that string itself, not a longer one's tail."""
    for name, sec in elf.sec.items():
        if name.startswith(".rodata"):
            i = elf.read(sec[3], sec[5]).find(b"\0" + text.encode() + b"\0")
            if i >= 0:
                return sec[3] + i + 1
    return None


def rip_lea_refs(elf, target):
    """The rip-relative lea's in .text that load target."""
    text = elf.sec[".text"]
    base, body = text[3], elf.read(text[3], text[5])
    return [base + m.start() for m in re.finditer(rb"[\x48\x4c]\x8d[\x05\x0d\x15\x1d\x25\x2d\x35\x3d]", body)
            if base + m.start() + 7 + struct.unpack_from("<i", body, m.start() + 3)[0] == target]


def func_of(elf, va, prefer=()):
    names = {n for n, sh, v, z in elf.syms if sh and z and v <= va < v + z}
    return next((n for n in prefer if n in names), min(names) if names else f"?{va:#x}")


def check_beta(elf, orig, lib, path, insns, host_va, code_end, lay, strings2, strings_all):
    """Music outside (beta) (qs2; design MUSIC-OUTSIDE-BETA.md): the row starts or stops Tesla's own
    Music outside and sets the marker the service acts on; nothing else."""
    plt = elf.plt_of
    at = lambda label: host_va + lay.get(label, -1)
    rng = lambda label: label_range(insns, host_va, code_end, lay, label)
    targets = lambda label: [branch_target(x[2]) for x in rng(label) if x[1].startswith("call")]
    dump = elf.by_name[REFRESH_SLOT][0]
    for name, want in (("music_toggle", "xorl %esi, %esi"), ("beta_toggle", "movl $0x1, %esi")):
        r = rng(name)
        check(len(r) >= 2 and f"{r[0][1]} {r[0][2]}" == want and r[1][1] == "jmp" and branch_target(r[1][2]) == at("music_row"),
              f"{name}: {want}; jmp music_row (0 = Music outside, 1 = Music outside (beta))")
    t = targets("music_row")
    for what, va in (("music_on", at("music_on")),
                     ("stopPreview", plt["_ZN22ExternalSpeakerManager11stopPreviewEv"]),
                     ("getSoundCollection", plt["_ZN22ExternalSpeakerManager18getSoundCollectionERK7QString"]),
                     ("previewSoundCollection", plt["_ZN22ExternalSpeakerManager22previewSoundCollectionEPK23ExternalSoundCollection"]),
                     ("stream_enable", at("stream_enable")),
                     ("dumpTrace (= menu_refresh, the labels)", dump),
                     ("DisclosureView::dismiss (the dropdown closes)", plt["_ZN14DisclosureView7dismissEv"])):
        check(va in t, f"music_row calls {what}")
    r = rng("music_row")
    check(any(x[1] == "movb" and x[2] == f"$0x0, {MENU_BETA:#x}(%rbx)" for x in r) and
          any(x[1] == "movb" and x[2] == f"%r12b, {MENU_BETA:#x}(%rbx)" for x in r),
          f"music_row keeps which row started the music in menu+{MENU_BETA:#x} (0 on a stop, the row otherwise)")
    calls = [(k, x) for k, x in enumerate(r) if x[1].startswith("call")]
    setters = {"xorl %edi, %edi", "movl $0x1, %edi", "movl %r12d, %edi"}
    se = [(j, k) for j, (k, x) in enumerate(calls) if branch_target(x[2]) == at("stream_enable")]
    check(bool(se) and all(any(f"{y[1]} {y[2]}" in setters for y in r[max(0, k - 3):k]) for _, k in se),
          "music_row: every stream_enable call is given on = 0, 1 or the row's own choice")
    sp = plt["_ZN22ExternalSpeakerManager11stopPreviewEv"]
    pv = plt["_ZN22ExternalSpeakerManager22previewSoundCollectionEPK23ExternalSoundCollection"]

    def next_call_is_enable(target, setter):
        for j, (k, x) in enumerate(calls):
            if branch_target(x[2]) == target and j + 1 < len(calls):
                k2, nxt = calls[j + 1]
                if branch_target(nxt[2]) == at("stream_enable") and any(f"{y[1]} {y[2]}" == setter for y in r[k + 1:k2]):
                    return True
        return False
    check(next_call_is_enable(sp, "xorl %edi, %edi"),
          "music_row: a beta stop turns Tesla's music off first, then the marker (stopPreview, then stream_enable(0))")
    check(next_call_is_enable(pv, "movl $0x1, %edi"),
          "music_row: a beta start turns Tesla's music on first, then the marker (previewSoundCollection, then stream_enable(1))")
    got = {n: a for a, n in elf.got.items()}
    m = rng("music_on")
    check(plt["_ZN22ExternalSpeakerManager14inPreviewStateEv"] in targets("music_on") and
          any(x[3] == got.get("GUI_megaphoneActive") for x in m),
          "qs2's music_on: Tesla's preview state, not the megaphone (the same test as qs's)")
    # the stream call
    e = rng("stream_enable")
    ase = [k for k, x in enumerate(e) if x[1].startswith("call") and branch_target(x[2]) == plt[ASYNC_STREAM_ENABLE]]
    check(len(ase) == 1, "stream_enable calls Audio::asyncStreamEnable once")
    check(any(x[1] == "movq" and x[2] == "0x10(%rbp), %rdi" for x in e),
          "stream_enable: on the manager's Audio (+0x10), as stopStaleTrickOrTreatAmbient() does")
    k = next((i for i, x in enumerate(e) if x[3] == got.get("GUI_audioReady")), None)
    check(k is not None and bool(ase) and k + 2 < ase[0] and e[k + 1][1] == "cmpb" and
          e[k + 1][2].startswith("$0x0, 0x49(") and e[k + 2][1] == "je" and branch_target(e[k + 2][2]) > e[ase[0]][0],
          "stream_enable: skipped while GUI_audioReady is false (Tesla's guard)")

    def slot_of(reg):
        offs = [x[2][:x[2].index("(")] for x in e if x[1] == "leaq" and x[2].endswith(f"(%rsp), {reg}")]
        return offs[0] if len(offs) == 1 else None
    r8, rcx = slot_of("%r8"), slot_of("%rcx")
    check(r8 is not None and any(x[1] == "movl" and x[2] == f"$0x2, {r8}(%rsp)" for x in e),
          "stream_enable: the sink is Audio::StreamSink 2 (Exterior), as ExternalSoundPlayer::playSound() passes it")
    check(rcx is not None and any(x[1] == "movb" and x[2] == f"%dil, {rcx}(%rsp)" for x in e),
          "stream_enable: the bool is the caller's edi (on/off)")
    check(any(x[1] == "xorl" and x[2] == "%r9d, %r9d" for x in e) and any(x[1] == "movq" and x[2] == "$0x0, (%rsp)" for x in e),
          "stream_enable: the last two arguments are null and false, as Tesla's calls pass them")
    check(BETA_CLIENT in strings2 and BETA_STREAM in strings2,
          f"qs2: the marker is stream {BETA_STREAM!r} owned by {BETA_CLIENT!r} (what the service looks for)")
    check(not {"tirefillassist", "external-speaker-manager"} & set(strings_all),
          "no blob names 1.0.5's relay stream or Tesla's own client (the beta never touches Tesla's streams)")
    check("BoomBox" in strings2, "qs2 carries 'BoomBox', the collection Tesla's Music outside previews")
    # the two menu fields: zeroed by the constructor, used by no stock code that still runs
    zero = {("xorps", "%xmm0, %xmm0"), ("pxor", "%xmm0, %xmm0"), ("vxorps", "%xmm0, %xmm0, %xmm0"),
            ("vpxor", "%xmm0, %xmm0, %xmm0")}
    cva, csz = orig.by_name[MENU_CTOR]
    ctor = disasm(lib, cva, cva + csz)

    def zeroed(field):
        st = [k for k, x in enumerate(ctor) if x[1] in ("movups", "vmovups", "movdqu", "vmovdqu")
              and x[2] == f"%xmm0, {field & ~0xf:#x}(%rbx)"]
        if len(st) != 1:
            return False
        last = next((x for x in reversed(ctor[:st[0]]) if operands(x[2])[-1:] == ["%xmm0"]), None)
        return last is not None and (last[1], last[2]) in zero
    for field in (ROW8_FIELD, MENU_BETA):
        check(zeroed(field), f"the menu's constructor zeroes menu+{field:#x} (a zeroed xmm0, 16 bytes)")
    users = {ROW8_FIELD: set(), MENU_BETA: set()}
    for n, sh, v, z in orig.syms:
        if sh and z and n.startswith(("_ZN19TcpdumpDropDownMenu", "_ZN20TcpdumpStatusBarItem")):
            ops = [o for _, _, o, _ in disasm(lib, v, v + z)]
            for field in users:
                if any(f"{field:#x}(" in o for o in ops):
                    users[field].add(n)
    ctors = {n for n, sh, v, z in orig.syms if sh and v == cva}
    check(users[ROW8_FIELD] <= {MENU_INIT},
          f"stock: only initUIMLLayout (now qs2) uses menu+{ROW8_FIELD:#x} ({sorted(users[ROW8_FIELD])})")
    check(users[MENU_BETA] <= {MENU_INIT, FTRACE_UPDATE} | ctors,
          f"stock: only initUIMLLayout, its Ftrace label update and the constructor use menu+{MENU_BETA:#x} ({sorted(users[MENU_BETA])})")
    for slot in ("1updateFtraceButtonDisplay()", "1startStopFtracing()"):
        sva = cstring_va(orig, slot)
        fns = {func_of(orig, a, (MENU_INIT,)) for a in rip_lea_refs(orig, sva)} if sva else set()
        check(fns == {MENU_INIT},
              f"stock: only initUIMLLayout (now qs2) connects {slot} ({sorted(fns)}), so nothing reads menu+{MENU_BETA:#x} as a button")
    va, _ = orig.by_name[ROW_SLOTS[8]]
    check(orig.read(va, 10).hex() == ROW8_SLOT_PROLOGUE, f"row 8: {ROW_SLOTS[8]}'s stock prologue is what its site finds")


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
        if sorted(blobs) != ["qs", "qs2"]:
            sys.exit(f"{len(failures)} check(s) failed")
        lay, lay2 = gen.layout(gen.SRC), gen.layout(gen.SRC2)
        host_va, code_end, insns, entries, strings = check_blob(
            elf, path, blobs["qs"], lay, "qs_data", caps, ("update", "menu_refresh", "play", "fart_command"))
        check_qs(elf, insns, host_va, code_end, entries, lay)
        host2_va, code2_end, insns2, entries2, strings2 = check_blob(
            elf, path, blobs["qs2"], lay2, "qs2_data", caps, ("menu_init", "music_toggle", "beta_toggle"))
        check_menu(elf, path, rules, host2_va, entries2, strings2)
        orig = Elf(open(lib, "rb").read())
        check_play(elf, orig, path, host_va, entries, strings, host2_va, entries2, strings2)
        check_beta(elf, orig, lib, path, insns2, host2_va, code2_end, lay2, strings2, strings + strings2)
        check_statusbar(elf, path)
        check_megaphone_level(elf, Elf(open(lib, "rb").read()), path)
    if failures:
        sys.exit(f"{len(failures)} check(s) failed")
    print("all checks passed")


if __name__ == "__main__":
    main()
