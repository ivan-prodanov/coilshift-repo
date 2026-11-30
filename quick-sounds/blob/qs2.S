/*
 * quick-sounds: the second code blob (2026.38.6), over TcpdumpDropDownMenu::initUIMLLayout() (2580
 * bytes by Ghidra's count). The blob replaces that function: its first entry is the menu's layout itself.
 *
 * Entries:
 *   menu_init (offset 0)  the menu's initUIMLLayout(): rdi = the menu. Hides all 11 debug buttons of
 *                         TcpdumpDropdownContent and keeps the first ROWS as the sound rows, styled like
 *                         the profile dropdown's rows. Row i's tapped() goes to the menu's slot i.
 *   music_toggle          row 1's slot (startStopVariableTcpdump) jumps here: rdi = the menu.
 *   music_tick            the menu's startStopFtracing() slot jumps here: rdi = the menu. A 1 s
 *                         single-shot timer, re-armed while the relay runs.
 *
 * Music outside through the loudness chain (owner 2026-11-30, "Build it now"; design MUSIC-OUTSIDE.md):
 *   Every music source writes into a PipeWire null sink (chromium-app, mediaserver, spotify, a2dp,
 *   browser-fullscreen), and each has monitor ports: a full-scale tap before the volume knob, which the
 *   amplifier DSP applies. The relay is ONE gst-launch-1.0, the program Tesla's own fart player runs from
 *   this process, with a branch per source:
 *     alsasrc device=pipewire:NODE=<sink> ! (to F32) ! chain ! alsasink device=tirefillassist
 *   PIPEWIRE_ALSA='{ stream.capture.sink=true ... }' makes each capture stream target the sink's monitor
 *   (the PipeWire ALSA plugin copies it into the stream's properties; WirePlumber then links a capture
 *   stream to a sink's monitor ports). PipeWire mixes the branches into the tirefillassist null sink.
 *   "tirefillassist" is an outside-capable stream of audiod's (class 4, like fart and megaphone) with no
 *   auto-stop (fart stops after 15 s), and nothing in this firmware's UI uses it.
 *   On: Tesla's Boombox music off (so the music is not outside twice), the stream enabled Exterior the
 *   way ExternalSoundPlayer::playSound() does, the level at 0 dB, the relay started, the tick armed.
 *   Off: the relay killed, the stream disabled, the level back to Tesla's own policy
 *   (releaseExternalSpeakerAfterSound(), what every outside sound's end calls).
 *   While it runs the tick holds 0 dB (a Tesla sound ending drops the level to the parked minimum without
 *   any signal) and notices a relay that exited on its own.
 *
 * blob/gen.py assembles this file and writes the rule set; never hand-edit the hex.
 */
        .intel_syntax noprefix
        .text

#include "common.h"

#define TICK_MS 1000
#define STREAM_SINK_EXTERIOR 2      /* Audio::StreamSink, as ExternalSoundPlayer::playSound() passes it */
#define SIZEOF_QPROCESS 0x10        /* what ExternalSoundPlayer::playSound() allocates */
#define OPEN_READ_WRITE 3           /* QIODevice::ReadWrite, QProcess::start()'s default */
#define SLOT_STRIDE 40              /* .Lrow_slots entries are padded to this */

/* entry "menu_init": the dropdown's layout. Every slot is hidden; slots 0..ROWS-1 become rows */
        .globl  menu_init
menu_init:
        push    rbx
        push    r12
        push    r13
        sub     rsp, 16                                 /* [rsp] a QString, [rsp+8] the view */
        mov     rbx, rdi
        xor     r12d, r12d                              /* slot index */
        lea     r13, [rip + .Lslot_names]
.Linit_next:
        cmp     byte ptr [r13], 0
        je      .Linit_done
        mov     rdi, r13                                /* find the slot the way the stock code does */
        mov     esi, -1
        call    _ZN7QString16fromAscii_helperEPKci
        mov     qword ptr [rsp], rax
        mov     rdi, rbx
        mov     rsi, rsp
        mov     edx, 1
        call    _ZN11DisplayView24getSubViewByUIMarkupNameERK7QStringb
        mov     qword ptr [rsp + 8], rax
        mov     rdi, qword ptr [rsp]
        call    .Lqstring_release
        mov     rdi, qword ptr [rsp + 8]
        test    rdi, rdi
        jz      .Linit_advance
        mov     rsi, qword ptr [rip + _ZTI11DisplayView@GOTPCREL]
        mov     rdx, qword ptr [rip + _ZTI10ButtonView@GOTPCREL]
        xor     ecx, ecx
        call    __dynamic_cast
        test    rax, rax
        jz      .Linit_advance
        mov     qword ptr [rsp + 8], rax
        mov     rdi, rax                                /* hidden until menu_refresh labels it */
        xor     esi, esi
        call    _ZN11DisplayView4showEb
        cmp     r12d, ROWS
        jae     .Linit_advance
        mov     rax, qword ptr [rsp + 8]
        mov     qword ptr [rbx + MENU_ROWS + r12*8], rax
        mov     rdi, rax                                /* row i's tap -> slot i -> play(i) */
        lea     rsi, [rip + .Lsig_tapped]
        mov     rdx, rbx
        imul    ecx, r12d, SLOT_STRIDE
        lea     rax, [rip + .Lrow_slots]
        add     rcx, rax
        xor     r8d, r8d
        call    _ZN7QObject7connectEPKS_PKcS1_S3_N2Qt14ConnectionTypeE
        lea     rdi, [rip + .Lrow_style]
        mov     esi, -1
        call    _ZN7QString16fromAscii_helperEPKci
        mov     qword ptr [rsp], rax
        mov     rdi, qword ptr [rsp + 8]
        mov     rsi, rsp
        call    _ZN11DisplayView8setStyleERK7QString
        mov     rdi, qword ptr [rsp]
        call    .Lqstring_release
.Linit_advance:
        inc     r12d
1:      inc     r13                                     /* past this name's NUL */
        cmp     byte ptr [r13 - 1], 0
        jne     1b
        jmp     .Linit_next
.Linit_done:
        add     rsp, 16
        pop     r13
        pop     r12
        pop     rbx
        ret

/* entry "music_toggle": rdi = the menu. Start or stop the relay, close the dropdown, redraw the labels */
        .globl  music_toggle
music_toggle:
        push    rbx
        push    rbp
        sub     rsp, 8                                  /* aligned */
        mov     rbx, rdi
        mov     rbp, qword ptr [rip + qs_esm]
        test    rbp, rbp
        jz      1f
        cmp     qword ptr [rbx + MENU_MUSIC], 0
        jne     2f
        call    .Lmusic_start
        jmp     1f
2:      call    .Lmusic_stop
1:      mov     rdi, rbx                                /* the dropdown closes after a tap */
        call    _ZN14DisclosureView7dismissEv
        mov     rdi, rbx                                /* dumpTrace() is menu_refresh now: the Music row */
        call    _ZN19TcpdumpDropDownMenu9dumpTraceEv    /* reads "Stop music outside" while the relay runs */
        add     rsp, 8
        pop     rbp
        pop     rbx
        ret

/* entry "music_tick": rdi = the menu. While the relay runs: hold 0 dB, re-arm. Once it has exited on
 * its own (or never started): clean up as a stop does and redraw the labels; the chain ends. */
        .globl  music_tick
music_tick:
        push    rbx
        push    rbp
        sub     rsp, 8                                  /* aligned */
        mov     rbx, rdi
        mov     rbp, qword ptr [rip + qs_esm]
        mov     rdi, qword ptr [rbx + MENU_MUSIC]
        test    rdi, rdi
        jz      1f                                      /* stopped: the chain ends */
        test    rbp, rbp
        jz      1f
        call    _ZNK8QProcess5stateEv
        test    eax, eax                                /* QProcess::NotRunning */
        jnz     2f
        call    .Lmusic_stop
        mov     rdi, rbx
        call    _ZN19TcpdumpDropDownMenu9dumpTraceEv
        jmp     1f
2:      mov     rdi, rbp                                /* a Tesla sound ending set the parked minimum: */
        xorps   xmm0, xmm0                              /* back to 0 dB (a no-op when it is already 0) */
        call    _ZN22ExternalSpeakerManager25setExternalSpeakerDbValueEd
        mov     rdi, rbx
        call    .Ltick_arm
1:      add     rsp, 8
        pop     rbp
        pop     rbx
        ret

/* rbx = the menu, rbp = the manager: start the relay. (Global labels so verify.py can find them;
 * called through their .L aliases.) */
        .globl  music_start
music_start:
.Lmusic_start:
        push    r12
        push    r13
        sub     rsp, 24                                 /* [rsp] env, [rsp+8] a QString, [rsp+16] a QString; aligned */
        mov     rdi, rbp                                /* Tesla's Boombox music off first (a preview that is */
        call    _ZN22ExternalSpeakerManager14inPreviewStateEv  /* not the megaphone), so the music is not */
        test    al, al                                  /* outside twice */
        jz      1f
        mov     rax, qword ptr [rip + GUI_megaphoneActive@GOTPCREL]
        cmp     byte ptr [rax + 0x49], 0
        jne     1f
        mov     rdi, rbp
        call    _ZN22ExternalSpeakerManager11stopPreviewEv
1:      mov     edi, 1                                  /* the stream on, outside: playSound()'s own call */
        mov     esi, STREAM_SINK_EXTERIOR
        call    .Lstream_enable
        mov     rdi, rbp                                /* the outside level: 0 dB, Tesla's cap */
        xorps   xmm0, xmm0
        call    _ZN22ExternalSpeakerManager25setExternalSpeakerDbValueEd
        mov     edi, SIZEOF_QPROCESS
        call    _Znwm
        mov     r12, rax
        mov     rdi, rax
        mov     rsi, rbx                                /* parented to the menu, which lives as long as the UI */
        call    _ZN8QProcessC1EP7QObject
        mov     qword ptr [rbx + MENU_MUSIC], r12
        mov     rdi, rsp                                /* the UI's environment plus PIPEWIRE_ALSA */
        call    _ZN19QProcessEnvironment17systemEnvironmentEv
        lea     rdi, [rip + .Lenv_name]
        mov     esi, -1
        call    _ZN7QString16fromAscii_helperEPKci
        mov     qword ptr [rsp + 8], rax
        lea     rdi, [rip + .Lenv_value]
        mov     esi, -1
        call    _ZN7QString16fromAscii_helperEPKci
        mov     qword ptr [rsp + 16], rax
        mov     rdi, rsp
        lea     rsi, [rsp + 8]
        lea     rdx, [rsp + 16]
        call    _ZN19QProcessEnvironment6insertERK7QStringS2_
        mov     rdi, qword ptr [rsp + 8]
        call    .Lqstring_release
        mov     rdi, qword ptr [rsp + 16]
        call    .Lqstring_release
        mov     rdi, r12
        mov     rsi, rsp
        call    _ZN8QProcess21setProcessEnvironmentERK19QProcessEnvironment
        mov     rdi, rsp
        call    _ZN19QProcessEnvironmentD1Ev
        lea     rdi, [rip + .Lmusic_cmd]                /* the command: "gst-launch-1.0 -q %1", then per */
        mov     esi, -1                                 /* source arg(branch) and arg(name): the branch's %1 */
        call    _ZN7QString16fromAscii_helperEPKci      /* takes the name, its %2 the next branch */
        mov     qword ptr [rsp + 8], rax
        lea     r13, [rip + .Lmusic_sources]
2:      cmp     byte ptr [r13], 0
        je      4f
        lea     rdi, [rip + .Lmusic_branch]
        mov     rsi, qword ptr [rsp + 8]
        call    .Larg_ascii
        mov     qword ptr [rsp + 8], rax
        mov     rdi, r13
        mov     rsi, qword ptr [rsp + 8]
        call    .Larg_ascii
        mov     qword ptr [rsp + 8], rax
3:      inc     r13                                     /* past this name's NUL */
        cmp     byte ptr [r13 - 1], 0
        jne     3b
        jmp     2b
4:      lea     rdi, [rip + .Lempty]                    /* the last branch's %2 */
        mov     rsi, qword ptr [rsp + 8]
        call    .Larg_ascii
        mov     qword ptr [rsp + 8], rax
        mov     rdi, r12
        lea     rsi, [rsp + 8]
        mov     edx, OPEN_READ_WRITE
        call    _ZN8QProcess5startERK7QString6QFlagsIN9QIODevice12OpenModeFlagEE
        mov     rdi, qword ptr [rsp + 8]
        call    .Lqstring_release
        mov     rdi, rbx
        call    .Ltick_arm
        add     rsp, 24
        pop     r13
        pop     r12
        ret

/* rbx = the menu, rbp = the manager: stop the relay (or clean up after it) */
        .globl  music_stop
music_stop:
.Lmusic_stop:
        push    r12                                     /* aligned */
        mov     r12, qword ptr [rbx + MENU_MUSIC]
        mov     qword ptr [rbx + MENU_MUSIC], 0
        test    r12, r12
        jz      1f
        mov     rdi, r12
        call    _ZN8QProcess4killEv
        mov     rdi, r12
        call    _ZN7QObject11deleteLaterEv
1:      xor     edi, edi                                /* the stream off, as Tesla's */
        xor     esi, esi                                /* stopStaleTrickOrTreatAmbient() turns one off */
        call    .Lstream_enable
        mov     rdi, rbp                                /* the level back to Tesla's own policy: what */
        call    _ZN22ExternalSpeakerManager32releaseExternalSpeakerAfterSoundEv  /* a sound's end calls */
        pop     r12
        ret

/* rbp = the manager, edi = on, esi = Audio::StreamSink: Audio::asyncStreamEnable("external-speaker-manager",
 * "tirefillassist", on, sink, 0, false) on the manager's Audio (+0x10), as Tesla's sound players call it */
        .globl  stream_enable
stream_enable:
.Lstream_enable:
        push    rbx
        sub     rsp, 32                                 /* [rsp] the 7th argument, [rsp+8] client, [rsp+16] stream, */
        mov     byte ptr [rsp + 24], dil                /* [rsp+24] on, [rsp+28] sink; aligned */
        mov     dword ptr [rsp + 28], esi
        lea     rdi, [rip + .Lclient]
        mov     esi, -1
        call    _ZN7QString16fromAscii_helperEPKci
        mov     qword ptr [rsp + 8], rax
        lea     rdi, [rip + .Lstream]
        mov     esi, -1
        call    _ZN7QString16fromAscii_helperEPKci
        mov     qword ptr [rsp + 16], rax
        mov     qword ptr [rsp], 0
        mov     rdi, qword ptr [rbp + 0x10]
        lea     rsi, [rsp + 8]
        lea     rdx, [rsp + 16]
        lea     rcx, [rsp + 24]
        lea     r8, [rsp + 28]
        xor     r9d, r9d
        call    _ZN5Audio17asyncStreamEnableERK7QStringS2_RKbRKNS_10StreamSinkEPvb
        mov     rdi, qword ptr [rsp + 8]
        call    .Lqstring_release
        mov     rdi, qword ptr [rsp + 16]
        call    .Lqstring_release
        add     rsp, 32
        pop     rbx
        ret

/* rdi = a C string, rsi = a QString's data: returns the data of that QString.arg(the C string), and
 * releases the old one */
        .globl  arg_ascii
arg_ascii:
.Larg_ascii:
        sub     rsp, 40                                 /* [rsp] the argument, [rsp+8] the string, [rsp+16] QChar, */
        mov     qword ptr [rsp + 8], rsi                /* [rsp+24] the result; aligned */
        mov     esi, -1
        call    _ZN7QString16fromAscii_helperEPKci
        mov     qword ptr [rsp], rax
        mov     word ptr [rsp + 16], 0x20               /* QChar(' '): arg()'s fill */
        lea     rdi, [rsp + 24]
        lea     rsi, [rsp + 8]
        mov     rdx, rsp
        xor     ecx, ecx
        lea     r8, [rsp + 16]
        call    _ZNK7QString3argERKS_iRK5QChar
        mov     rdi, qword ptr [rsp]
        call    .Lqstring_release
        mov     rdi, qword ptr [rsp + 8]
        call    .Lqstring_release
        mov     rax, qword ptr [rsp + 24]
        add     rsp, 40
        ret

/* rdi = the menu: music_tick in TICK_MS */
        .globl  tick_arm
tick_arm:
.Ltick_arm:
        sub     rsp, 8
        mov     rsi, rdi
        mov     edi, TICK_MS
        lea     rdx, [rip + .Lslot_tick]
        call    _ZN6QTimer10singleShotEiP7QObjectPKc
        add     rsp, 8
        ret

/* rdi = QString::Data*: drop one reference, the way the stock code releases a QString */
.Lqstring_release:
        lock dec dword ptr [rdi]
        jnz     1f
        sub     rsp, 8
        call    _ZN7QString4freeEPNS_4DataE
        add     rsp, 8
1:      ret

/* strings: everything from here on is data */
        .globl  qs2_data
qs2_data:
.Lmusic_cmd:            .asciz "gst-launch-1.0 -q %1"
/* one source's branch: its sink's monitor, to F32, the chain, into the outside stream; %2 = the next */
.Lmusic_branch:         .ascii "alsasrc device=pipewire:NODE=%1 ! audioconvert ! audio/x-raw,format=F32LE ! "
                        .ascii CHAIN
                        .asciz " ! audioconvert ! audioresample ! alsasink device=tirefillassist %2"
/* the music null sinks (etc/pipewire/pipewire.conf.d/tesla-pipewire.conf): web apps, Tesla media and
 * USB, Spotify, Bluetooth, the theater browser. Radio has no PipeWire node. */
.Lmusic_sources:        .asciz "chromium-app"
                        .asciz "mediaserver"
                        .asciz "spotify"
                        .asciz "a2dp"
                        .asciz "browser-fullscreen"
                        .byte  0
.Lenv_name:             .asciz "PIPEWIRE_ALSA"
/* capture the target sink's monitor; never fall back to another node if one is missing */
.Lenv_value:            .asciz "{ stream.capture.sink=true node.dont-fallback=true }"
.Lclient:               .asciz "external-speaker-manager"
.Lstream:               .asciz "tirefillassist"
.Lslot_tick:            .asciz "1startStopFtracing()"
.Lempty:                .asciz ""
/* the profile dropdown's own button rows, text 30 px in like its name rows. ButtonView's label rect
 * is the button rect minus LabelPadding, so -30 insets it (as ProfileDropdown/ProfileSettings does) */
.Lrow_style:            .asciz "ProfileDropdown/FooterButton; LabelPadding:-30,0,0,0;"
.Lsig_tapped:           .asciz "2tapped(ControlBase*)"
/* row i's slot, SLOT_STRIDE bytes apart; the rule set points slot 1 at music_toggle, the others at play(i) */
.Lrow_slots:
1:      .asciz "1startAutoStopVariableTcpdump()"
        .space  SLOT_STRIDE - (. - 1b)
1:      .asciz "1startStopVariableTcpdump()"
        .space  SLOT_STRIDE - (. - 1b)
1:      .asciz "1startStopVariableTouchCapture()"
        .space  SLOT_STRIDE - (. - 1b)
1:      .asciz "1togglePerfReadout()"
        .space  SLOT_STRIDE - (. - 1b)
1:      .asciz "1frameMeterTopLeft()"
        .space  SLOT_STRIDE - (. - 1b)
1:      .asciz "1frameMeterBottomLeft()"
        .space  SLOT_STRIDE - (. - 1b)
1:      .asciz "1frameMeterBottomRight()"
        .space  SLOT_STRIDE - (. - 1b)
1:      .asciz "1frameMeterClose()"
        .space  SLOT_STRIDE - (. - 1b)
/* TcpdumpDropdownContent's 11 slots, in template order; the first ROWS are the rows */
.Lslot_names:
        .asciz "CaptureStartAutoStopButton"
        .asciz "CaptureStartStopButton"
        .asciz "TouchCaptureStartStopButton"
        .asciz "SnifferButton"
        .asciz "FtraceStartStopButton"
        .asciz "uiPerfReadoutsToggle"
        .asciz "uiFrameMeterButtonShowTopLeft"
        .asciz "uiFrameMeterButtonShowBottomLeft"
        .asciz "uiFrameMeterButtonShowBottomRight"
        .asciz "uiFrameMeterButtonClose"
        .asciz "DumpTraceButton"
        .byte  0
