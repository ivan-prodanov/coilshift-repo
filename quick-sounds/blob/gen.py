#!/usr/bin/env python3
"""Assemble blob/qs.S and blob/qs2.S and write the Quick Sounds byte rule set.

    python3 -I quick-sounds/blob/gen.py [--check]

The rule set's blob hex and fixups come only from here, so the assembly stays the reviewed
source. --check exits 1 if the rule set on disk differs from what this would write.
"""
import json
import os
import struct
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "qs.S")
SRC2 = os.path.join(HERE, "qs2.S")
PKG = os.path.join(HERE, "..", "coilshift", "io.github.ivan-prodanov.quick-sounds")
OUT = os.path.join(PKG, "rules", "quick_sounds.json")

HOST = "_ZN20TcpdumpStatusBarItem19updateButtonDisplayEv"  # 3320 bytes on 2026.38.6
HOST_SIZE = 3320
HOST_PROLOGUE = "41574156beffffffff41554154"  # push r15; push r14; mov esi,-1; push r13; push r12
STATUSBAR_CTOR = "_ZN9StatusBarC2EP11DisplayView"
ESM_INSTANCE = "_ZN22ExternalSpeakerManager8instanceEv"
RUNTIMEENV = "_ZN10RuntimeEnv8instanceEv"
NEW = "_Znwm"
SYSLOAD_CTOR = "_ZN23SystemLoadStatusBarItemC1EP11DisplayView"
ADD_ITEM = "_ZN13StatusBarView13addStatusItemEP13StatusBarItem"
TCPDUMP_CTOR = "_ZN20TcpdumpStatusBarItemC1EP11DisplayView17DropDownMenuStyle"

# The only outside functions the blob may call, each through its PLT stub.
PLT = {
    "_ZN10StatusIcon8setImageEPKcii",
    "_ZN13StatusBarItem4showEbb",
    "_ZN11DisplayView4showEb",
    "_ZN7QObject7connectEPKS_PKcS1_S3_N2Qt14ConnectionTypeE",
    "_ZN6QTimer10singleShotEiP7QObjectPKc",
    "_ZN11DisplayView24getSubViewByUIMarkupNameERK7QStringb",
    "__dynamic_cast",
    "_ZN7QString16fromAscii_helperEPKci",
    "_ZN7QString4freeEPNS_4DataE",
    "_ZNK9QFileInfo16completeBaseNameEv",
    "_ZN10ButtonView8setLabelERK7QString",
    "_ZN11DisplayView8setStyleERK7QString",
    "_ZN14DisclosureView7dismissEv",
    "_ZNK7QObject8propertyEPKc",
    "_ZN7QObject11setPropertyEPKcRK8QVariant",
    "_ZN8QVariantC1Ei",
    "_ZN8QVariantD2Ev",
    "_ZNK8QVariant5toIntEPb",
    "_ZNK22ExternalSpeakerManager14getSoundSourceERK7QString",
    "_ZNK13ExternalSound17getCurrentSoundIDEv",
    "_ZN22ExternalSpeakerManager19stopAllSoundPlayersEv",
    "_ZN22ExternalSpeakerManager17playSoundFromTypeENS_15SoundPlayerTypeE",
    "_ZNK7QString3argERKS_iRK5QChar",
    "_ZN22ExternalSpeakerManager25setExternalSpeakerDbValueEd",
    "_ZN22ExternalSpeakerManager14startMegaphoneEv",
    "_ZN22ExternalSpeakerManager13stopMegaphoneEv",
    "_ZN22ExternalSpeakerManager14inPreviewStateEv",
    "_ZN22ExternalSpeakerManager11stopPreviewEv",
    "_ZN22ExternalSpeakerManager22previewSoundCollectionEPK23ExternalSoundCollection",
    "_ZN22ExternalSpeakerManager18getSoundCollectionERK7QString",
    "_ZN7QString7replaceERKS_S1_N2Qt15CaseSensitivityE",
    # 1.0.5, qs2: Music outside through the chain (the relay: one gst-launch-1.0 on an outside stream)
    "_ZN5Audio17asyncStreamEnableERK7QStringS2_RKbRKNS_10StreamSinkEPvb",
    "_ZN22ExternalSpeakerManager32releaseExternalSpeakerAfterSoundEv",
    "_Znwm",
    "_ZN8QProcessC1EP7QObject",
    "_ZN19QProcessEnvironment17systemEnvironmentEv",
    "_ZN19QProcessEnvironment6insertERK7QStringS2_",
    "_ZN8QProcess21setProcessEnvironmentERK19QProcessEnvironment",
    "_ZN19QProcessEnvironmentD1Ev",
    "_ZN8QProcess5startERK7QString6QFlagsIN9QIODevice12OpenModeFlagEE",
    "_ZNK8QProcess5stateEv",
    "_ZN8QProcess4killEv",
    "_ZN7QObject11deleteLaterEv",
    "_ZN19TcpdumpDropDownMenu9dumpTraceEv",  # its first bytes are `jmp menu_refresh`: qs2 redraws the labels
}
FART_GET_COMMAND = "_ZN15FartSoundPlayer10getCommandEv"
FART_GET_COMMAND_HEAD = "415741564989ff"  # push r15; push r14; mov r15,rdi: replayed by fart_command
# Direct jumps into defined functions (sym: fixups): the trampoline back into getCommand()+7.
SYM = {FART_GET_COMMAND}
GOT = {"_ZTI10ButtonView", "_ZTI11DisplayView",  # typeinfo, for the stock-style __dynamic_cast
       "GUI_megaphoneActive"}                      # the Megaphone row's label and toggle
CAPTURES = {"qs_esm": "$esm"}  # undefined symbols in qs.S that a locator site captures
ENTRIES = ("update", "menu_refresh", "play", "fart_command")
ENTRIES2 = ("menu_init", "music_toggle", "music_tick")
# Row i's slot: its first bytes (a find, symbol-scoped) become `mov esi, i; jmp play` (10 bytes),
# except row 1 (Music outside), whose first 5 become `jmp qs2+music_toggle`.
MUSIC_ROW = 1
ROW_SLOTS = [
    ("_ZN19TcpdumpDropDownMenu28startAutoStopVariableTcpdumpEv", "534889fbe8????????4889c7"),
    ("_ZN19TcpdumpDropDownMenu24startStopVariableTcpdumpEv", "41554154beffffffff55"),
    ("_ZN19TcpdumpDropDownMenu29startStopVariableTouchCaptureEv", "415455534883ec204c8b"),
    ("_ZN19TcpdumpDropDownMenu17togglePerfReadoutEv", "41574156415541545553"),
    ("_ZN19TcpdumpDropDownMenu17frameMeterTopLeftEv", "534889fbe8????????4889c7"),
    ("_ZN19TcpdumpDropDownMenu20frameMeterBottomLeftEv", "534889fbe8????????4889c7"),
    ("_ZN19TcpdumpDropDownMenu21frameMeterBottomRightEv", "534889fbe8????????4889c7"),
    ("_ZN19TcpdumpDropDownMenu15frameMeterCloseEv", "534889fbe8????????4889c7"),
]
REFRESH_SLOT = ("_ZN19TcpdumpDropDownMenu9dumpTraceEv", "4155415455534883ec48")  # stateChanged -> menu_refresh
MENU_INIT = "_ZN19TcpdumpDropDownMenu14initUIMLLayoutEv"  # qs2's host
MENU_INIT_SIZE = 2580  # Ghidra's size on 2026.38.6 (.dynsym says 2803): the smaller one, as for qs
MENU_INIT_PROLOGUE = "41564155beffffffff"  # push r14; push r13; mov esi,-1
# The relay's 1 s tick: a menu slot only the stock initUIMLLayout connected (now qs2), so free.
TICK_SLOT = ("_ZN19TcpdumpDropDownMenu17startStopFtracingEv", "41574156415541545553")

R_X86_64_PC32, R_X86_64_PLT32 = 2, 4
R_X86_64_GOTPCREL, R_X86_64_GOTPCRELX, R_X86_64_REX_GOTPCRELX = 9, 41, 42


def assemble(src=SRC):
    with tempfile.TemporaryDirectory() as tmp:
        obj = os.path.join(tmp, "blob.o")
        subprocess.run(["clang", "-target", "x86_64-linux-gnu", "-c", src, "-o", obj], check=True)
        return open(obj, "rb").read()


def parse(elf):
    """(.text bytes, [(offset, type, symbol, addend)], {symbol: offset} for .text symbols)"""
    shoff, = struct.unpack_from("<Q", elf, 0x28)
    shentsize, shnum, shstrndx = struct.unpack_from("<HHH", elf, 0x3A)
    secs = [struct.unpack_from("<IIQQQQIIQQ", elf, shoff + i * shentsize) for i in range(shnum)]
    shstr = secs[shstrndx]

    def name(off, tab):
        end = elf.index(b"\0", tab[4] + off)
        return elf[tab[4] + off:end].decode()

    by_name = {name(s[0], shstr): s for s in secs}
    text_index = [name(s[0], shstr) for s in secs].index(".text")
    text = by_name[".text"]
    code = elf[text[4]:text[4] + text[5]]
    symtab, strtab = by_name[".symtab"], secs[by_name[".symtab"][6]]
    syms = []
    for i in range(symtab[5] // 24):
        st_name, _, _, st_shndx, st_value, _ = struct.unpack_from("<IBBHQQ", elf, symtab[4] + i * 24)
        syms.append((name(st_name, strtab), st_shndx, st_value))
    relocs = []
    rela = by_name.get(".rela.text")
    for i in range((rela[5] if rela else 0) // 24):
        r_off, r_info, r_add = struct.unpack_from("<QQq", elf, rela[4] + i * 24)
        relocs.append((r_off, r_info & 0xFFFFFFFF, syms[r_info >> 32][0], r_add))
    labels = {n: v for n, sh, v in syms if sh == text_index and n}
    return code, relocs, labels


def layout(src=SRC):
    """Offsets of a blob source's global labels: the entries and qs_data/qs2_data, where its strings begin."""
    return {n: v for n, v in parse(assemble(src))[2].items() if not n.startswith(".")}


def blob(name="qs", src=SRC, host=HOST, host_size=HOST_SIZE, prologue=HOST_PROLOGUE, entries=ENTRIES):
    code, relocs, labels = parse(assemble(src))
    if len(code) > host_size:
        sys.exit(f"blob {name} is {len(code)} bytes; {host} holds {host_size}")
    if labels.get(entries[0]) != 0:
        sys.exit(f"entry {entries[0]} must be at offset 0: the host's callers enter there")
    fixups = []
    for off, typ, sym, add in relocs:
        if typ in (R_X86_64_PLT32, R_X86_64_PC32) and sym in PLT:
            to = "plt:" + sym
        elif typ in (R_X86_64_PLT32, R_X86_64_PC32) and sym in SYM:
            to = "sym:" + sym
        elif typ in (R_X86_64_GOTPCREL, R_X86_64_GOTPCRELX, R_X86_64_REX_GOTPCRELX) and sym in GOT:
            to = "got:" + sym
        elif typ == R_X86_64_PC32 and sym in CAPTURES:
            to = CAPTURES[sym]
        else:
            sys.exit(f"unexpected relocation {typ} to {sym!r} at {off:#x}")
        fixups.append({"at": off, "kind": "pc32", "to": to, "addend": add})
    return {"name": name, "hex": code.hex(), "place": "symbol_start", "symbol": host,
            "prologue": prologue, "fixups": fixups,
            "entries": {e: labels[e] for e in entries}}


def blob2():
    return blob("qs2", SRC2, MENU_INIT, MENU_INIT_SIZE, MENU_INIT_PROLOGUE, ENTRIES2)


def rule_set():
    plt = lambda s: "{rel:plt:%s}" % s
    return {
        "schema": 2,
        "role": "browser-ui",
        "live": "restart",
        "requires_symbols": [HOST, STATUSBAR_CTOR, ESM_INSTANCE, MENU_INIT, FART_GET_COMMAND, REFRESH_SLOT[0],
                             TICK_SLOT[0]]
                            + [sym for sym, _ in ROW_SLOTS],
        "sites": [
            {"name": "locate ExternalSpeakerManager's singleton pointer (the first thing instance() tests), so the blob reads it without creating the manager",
             "scope": {"symbol": ESM_INSTANCE},
             "forms": [{"find": "488b05{cap:esm:rip!w} 4885c0 74??"}]},
            {"name": "blob/qs.S over TcpdumpStatusBarItem::updateButtonDisplay: the speaker item's update",
             "blob": "qs"},
            {"name": "create the Tcpdump status item on every car (StatusBar ctor: RuntimeEnv::instance()+9 test, je -> nop nop)",
             "scope": {"symbol": STATUSBAR_CTOR}, "patched": "refuse",
             "forms": [{"find": f"e8{plt(RUNTIMEENV)} 80780900 74??", "span": [9, 11], "replace": "9090"}]},
            {"name": "the speaker item's dropdown opens like the profile menu: its DropDownMenuStyle is rightHandDrive() as for the lock and profile items, not rightHandDrive() ^ 1 (xor edx,1 -> 3-byte nop)",
             "scope": {"symbol": STATUSBAR_CTOR}, "patched": "refuse",
             "forms": [{"find": f"4489e2 4889c7 48890424 83f201 0fb6d2 e8{plt(TCPDUMP_CTOR)}", "span": [10, 13], "replace": "0f1f00"}]},
            {"name": "skip the SystemLoad (CPU) status item created in the same branch: jmp over its new, constructor and addStatusItem",
             "scope": {"symbol": STATUSBAR_CTOR}, "patched": "refuse",
             "forms": [{"find": f"488983e8080000 e8{plt(NEW)} 488bb338090000 4889c7 48890424 e8{plt(SYSLOAD_CTOR)} 488b3424 4889df e8{plt(ADD_ITEM)}",
                        "span": [7, 12], "replace": "eb22909090"}]},
            {"name": "blob/qs2.S over TcpdumpDropDownMenu::initUIMLLayout: the dropdown's layout (menu_init, offset 0: debug buttons hidden, sound rows kept) and the Music outside relay",
             "blob": "qs2"},
            *({"name": f"row {i}: its slot {sym} -> mov esi,{i}; jmp play",
               "scope": {"symbol": sym, "match": "start"}, "patched": "refuse",
               "forms": [{"find": find, "span": [0, 10], "replace": f"be{i:02x}000000 e9{{rel:blob:qs+play}}"}]}
              if i != MUSIC_ROW else
              {"name": f"row {i} (Music outside): its slot {sym} -> jmp qs2's music_toggle",
               "scope": {"symbol": sym, "match": "start"}, "patched": "refuse",
               "forms": [{"find": find, "span": [0, 5], "replace": "e9{rel:blob:qs2+music_toggle}"}]}
              for i, (sym, find) in enumerate(ROW_SLOTS)),
            {"name": f"the music relay's tick: {TICK_SLOT[0]} (connected only by the stock initUIMLLayout, now qs2) -> jmp qs2's music_tick",
             "scope": {"symbol": TICK_SLOT[0], "match": "start"}, "patched": "refuse",
             "forms": [{"find": TICK_SLOT[1], "span": [0, 5], "replace": "e9{rel:blob:qs2+music_tick}"}]},
            {"name": f"refresh: {REFRESH_SLOT[0]} (now reached only through moc, from the manager's stateChanged()) -> jmp menu_refresh, so the Megaphone and Music-outside labels follow the speaker state",
             "scope": {"symbol": REFRESH_SLOT[0], "match": "start"}, "patched": "refuse",
             "forms": [{"find": REFRESH_SLOT[1], "span": [0, 5], "replace": "e9{rel:blob:qs+menu_refresh}"}]},
            {"name": "a menu sound plays through Tesla's outside-only fart player: FartSoundPlayer::getCommand()'s first 7 bytes -> jmp fart_command, which returns the fart pipeline for the tapped USB file when play armed it and otherwise replays these bytes and continues in the stock getCommand()",
             "scope": {"symbol": FART_GET_COMMAND, "match": "start"}, "patched": "refuse",
             "forms": [{"find": FART_GET_COMMAND_HEAD, "span": [0, 7], "replace": "e9{rel:blob:qs+fart_command} 9090"}]},
        ],
        "blobs": [blob(), blob2()],
    }


def main():
    text = json.dumps(rule_set(), indent=2) + "\n"
    if "--check" in sys.argv:
        same = os.path.exists(OUT) and open(OUT).read() == text
        print("rule set is current" if same else "rule set is stale: run gen.py")
        sys.exit(0 if same else 1)
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    open(OUT, "w").write(text)
    print("wrote", os.path.relpath(OUT))


if __name__ == "__main__":
    main()
