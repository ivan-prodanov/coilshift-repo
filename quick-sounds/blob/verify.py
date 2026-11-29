#!/usr/bin/env python3
"""Check the Quick Sounds rule set against a libQtCarGUI build.

    python3 -I quick-sounds/blob/verify.py [LIB]

Applies the change list `csdk rules test` derives to a temp copy of LIB, disassembles the
blob and every patched site, and checks:
  - every branch and rip-relative operand in the blob's code lands inside the blob (a branch on
    an instruction start) or on an allowlisted PLT stub, GOT slot or captured address;
  - the blob has no indirect branch, and it fits its host function;
  - each site does what DESIGN.md says.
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
    # Task 3: a tap arms the pending sound and starts Tesla's preview; the preview start plays it
    "plt:_ZN22ExternalSpeakerManager18getSoundCollectionERK7QString",
    "plt:_ZN22ExternalSpeakerManager11stopPreviewEv",
    "plt:_ZN22ExternalSpeakerManager22previewSoundCollectionEPK23ExternalSoundCollection",
    "plt:_ZN14DisclosureView7dismissEv",
    "plt:_ZNK7QObject8propertyEPKc",
    "plt:_ZN7QObject11setPropertyEPKcRK8QVariant",
    "plt:_ZN8QVariantC1Ei",
    "plt:_ZN8QVariantD2Ev",
    "plt:_ZNK8QVariant5toIntEPb",
    "plt:_ZNK22ExternalSpeakerManager14getSoundSourceERK7QString",
    "plt:_ZN22ExternalSpeakerManager23setCurrentPlayingSourceEPK23ExternalSoundCollection",
    "plt:_ZN22ExternalSpeakerManager17setCurrentSoundIDEi",
    "plt:_ZN22ExternalSpeakerManager18idForExternalSoundEPK13ExternalSound",
    "plt:_ZN14TypedDataValueI19BoolDataValueHolderE8setValueERKb",
    "got:GUI_externalSpeakerMediaActive",  # runtime "outside media playing" flag Tesla sets on every play
    "plt:_ZNK13ExternalSound17getCurrentSoundIDEv",
    "plt:_ZN22ExternalSpeakerManager12playUSBAudioERK7QStringb",
    "plt:_ZN22ExternalSpeakerManager19playSoundCollectionEPK23ExternalSoundCollectioni",  # stock preview
    # Review fix C1: a tap while the speaker is busy stops what plays and retries once
    "sym:_ZN22ExternalSpeakerManager13inNormalStateEv",  # no PLT stub: a direct call
    "plt:_ZN22ExternalSpeakerManager14inPreviewStateEv",
}
IN_NORMAL_STATE = "sym:_ZN22ExternalSpeakerManager13inNormalStateEv"
RETRY_SLOT = "_ZN19TcpdumpDropDownMenu20frameMeterBottomLeftEv"  # first bytes become `jmp qs+retry`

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
PREVIEW_ENTER = "_ZN14ESPreviewSound5enterEv"
ROW_SLOTS = [  # row i's tapped() -> slot i, whose first bytes become `mov esi,i; jmp qs+play`
    "_ZN19TcpdumpDropDownMenu28startAutoStopVariableTcpdumpEv",
    "_ZN19TcpdumpDropDownMenu24startStopVariableTcpdumpEv",
    "_ZN19TcpdumpDropDownMenu29startStopVariableTouchCaptureEv",
    "_ZN19TcpdumpDropDownMenu17togglePerfReadoutEv",
    "_ZN19TcpdumpDropDownMenu17frameMeterTopLeftEv",
]
# The only memory the blob writes outside its own stack frame (AT&T operands):
STORES_ALLOWED = {
    "(%rdi)",                 # lock dec of a QString's reference count
    "0x968(%rbx,%r12,8)",     # menu_init: the menu's row pointers
    "0xb0(%rbx)",             # preview_play: the manager's playing-sound id, as tryPlayCurrentSource sets it
    "0xa8(%rbx)",             # preview_play: the manager's "waiting for media confirmation" flag, likewise
    "0x990(%rbx)",            # play/retry: the row waiting for its retry (a menu field the ctor zeroes)
}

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
    return f"?{va:#x}"


def check_blob(elf, path, rules, caps):
    import gen  # quick-sounds/blob/gen.py: where the blob's code ends and its strings begin
    blob = rules["blobs"][0]
    host_va, host_size = elf.by_name[blob["symbol"]]
    size = len(blob["hex"]) // 2
    code_end = host_va + gen.layout()["qs_data"]
    check(size <= host_size, f"blob is {size} bytes, host {blob['symbol']} holds {host_size}")
    insns = disasm(path, host_va, code_end)
    starts = {i[0] for i in insns}
    reached = set()
    for va, mn, ops, rip in insns:
        if mn.startswith(("j", "call")) and "*" in ops:
            check(False, f"{va:#x}: indirect branch {mn} {ops}")
            continue
        if mn.startswith(("j", "call")):
            t = branch_target(ops)
            if host_va <= t < code_end:
                if t not in starts:
                    check(False, f"{va:#x}: {mn} into the middle of an instruction at {t:#x}")
            else:
                reached.add(name_of(elf, t, caps))
        if rip is not None and not (host_va <= rip < host_va + size):
            reached.add(name_of(elf, rip, caps))
    print("blob reaches:", ", ".join(sorted(reached)))
    for r in sorted(reached - ALLOWED):
        check(False, f"blob reaches {r}, which is not allowlisted")
    check(not (reached - ALLOWED), "every outside target of the blob is allowlisted")
    entries = blob.get("entries", {})
    for name, off in entries.items():
        check(host_va + off in starts, f"entry {name} (+{off:#x}) starts an instruction")
    internal_calls = {branch_target(o) for _, mn, o, _ in insns
                      if mn.startswith("call") and host_va <= (branch_target(o) or -1) < code_end}
    for _, mn, ops, _ in insns:
        ops_list = operands(ops)
        dest = ops_list[-1] if len(ops_list) > 1 or mn.startswith(("inc", "dec", "not", "neg")) else ""
        if "(" in dest and not mn.startswith(("call", "j", "cmp", "test", "push", "lea", "nop")) \
                and "%rsp" not in dest and "%rip" not in dest:
            check(dest in STORES_ALLOWED, f"blob writes memory only where the design says: {mn} {ops}")
    for name in ("menu_init", "menu_refresh", "play", "preview_play", "retry"):
        check(name in entries, f"entry {name} exists")
    check(IN_NORMAL_STATE in reached, "the blob asks inNormalState() before previewing")
    qv, sp = (elf.plt_of["_ZN8QVariantC1Ei"], elf.plt_of["_ZN7QObject11setPropertyEPKcRK8QVariant"])
    psc = elf.plt_of["_ZN22ExternalSpeakerManager22previewSoundCollectionEPK23ExternalSoundCollection"]
    for k, (va, mn, ops, _) in enumerate(insns):
        if mn.startswith("call") and branch_target(ops) == psc:
            after = insns[k + 1:k + 10]
            cleared = any(after[j][1].startswith("call") and branch_target(after[j][2]) == qv
                          and after[j - 1][1] == "xorl" and after[j - 1][2] == "%esi, %esi"
                          and any(x[1].startswith("call") and branch_target(x[2]) == sp for x in after[j:])
                          for j in range(1, len(after)))
            check(cleared, f"{va:#x}: the arm is cleared (setProperty(QVariant(0))) right after previewSoundCollection")
    lay = gen.layout()
    ends = sorted(v for v in lay.values())
    start = lay.get("preview_play")
    usb = lay.get("usb_count")
    if start is None or usb is None:
        check(False, "preview_play re-checks the row against usb_count (labels preview_play/usb_count exist)")
    else:
        stop = next((v for v in ends if v > start), code_end - host_va)
        calls_in = {branch_target(o) for va, mn, o, _ in insns
                    if host_va + start <= va < host_va + stop and mn.startswith("call")}
        check(host_va + usb in calls_in, "preview_play re-checks the row against usb_count")
    check(host_va + entries.get("menu_refresh", -1) in internal_calls, "update refreshes the dropdown rows (calls menu_refresh)")
    data = bytes.fromhex(blob["hex"])[code_end - host_va:]
    return host_va, entries, [x.decode() for x in data.split(b"\0") if x]


def check_play(elf, orig, path, host_va, entries, strings):
    for sym in HONK_PATH:
        va, size = elf.by_name[sym]
        check(elf.read(va, size) == orig.read(va, size), f"honk path unchanged: {sym}")
    va, size = elf.by_name[PREVIEW_ENTER]
    psc = elf.plt_of["_ZN22ExternalSpeakerManager19playSoundCollectionEPK23ExternalSoundCollectioni"]
    calls = [branch_target(o) for _, mn, o, _ in disasm(path, va, va + size) if mn.startswith("call")]
    check(psc not in calls and host_va + entries.get("preview_play", -1) in calls,
          "hook: ESPreviewSound::enter calls the blob's preview_play instead of playSoundCollection")
    orig_calls = [branch_target(o) for _, mn, o, _ in disasm_bytes(orig, va, size) if mn.startswith("call")]
    check(orig_calls.count(psc) == 1, "hook: stock ESPreviewSound::enter had exactly one playSoundCollection call")
    for i, sym in enumerate(ROW_SLOTS):
        va, _ = elf.by_name[sym]
        first = disasm(path, va, va + 10)
        ok = (len(first) >= 2 and first[0][1] == "movl" and first[0][2] == f"${i:#x}, %esi"
              and first[1][1] == "jmp" and branch_target(first[1][2]) == host_va + entries.get("play", -1))
        check(ok, f"row {i}: {sym} starts with mov ${i},%esi; jmp play")
    va, _ = elf.by_name[RETRY_SLOT]
    first = disasm(path, va, va + 5)
    check(bool(first) and first[0][1] == "jmp" and branch_target(first[0][2]) == host_va + entries.get("retry", -1),
          f"retry: {RETRY_SLOT} starts with jmp retry")
    for want in ["2tapped(ControlBase*)", "Horn", "qsPendingUsbSound", "1frameMeterBottomLeft()"] + \
            ["1" + re.sub(r"^_ZN19TcpdumpDropDownMenu\d+", "", s)[:-2] + "()" for s in ROW_SLOTS]:
        check(want in strings, f"the blob carries the string {want!r}")


def disasm_bytes(elf, va, size):
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "orig.so")
        open(path, "wb").write(elf.data)
        return disasm(path, va, va + size)


def check_menu(elf, path, host_va, entries, strings):
    va, size = elf.by_name[MENU_INIT]
    first = disasm(path, va, va + 5)[0]
    check(first[1] == "jmp" and branch_target(first[2]) == host_va + entries.get("menu_init", -1),
          "init: TcpdumpDropDownMenu::initUIMLLayout() jumps to the blob's menu_init")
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
        host_va, entries, strings = check_blob(elf, path, rules, caps)
        check_menu(elf, path, host_va, entries, strings)
        check_play(elf, Elf(open(lib, "rb").read()), path, host_va, entries, strings)
        check_statusbar(elf, path)
    if failures:
        sys.exit(f"{len(failures)} check(s) failed")
    print("all checks passed")


if __name__ == "__main__":
    main()
