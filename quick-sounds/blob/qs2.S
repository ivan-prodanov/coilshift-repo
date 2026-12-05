/*
 * quick-sounds: the second code blob (2026.38.6), over TcpdumpDropDownMenu::initUIMLLayout() (2580
 * bytes by Ghidra's count). The blob replaces that function: its first entry is the menu's layout itself.
 *
 * Entries:
 *   menu_init (offset 0)  the menu's initUIMLLayout(): rdi = the menu. Hides all 11 debug buttons of
 *                         TcpdumpDropdownContent and keeps the first ROWS as the sound rows, styled like
 *                         the profile dropdown's rows. Row i's tapped() goes to the menu's slot i.
 *   music_toggle          row 1's slot (startStopVariableTcpdump) jumps here: rdi = the menu.
 *   beta_toggle           row 2's slot (startStopVariableTouchCapture) jumps here: rdi = the menu.
 *
 * Music outside (beta) (owner 2026-12-05, "Yes, build it"; design MUSIC-OUTSIDE-BETA.md): both rows
 * start and stop Tesla's own Music outside, previewSoundCollection(BoomBox) / stopPreview(), which keeps
 * the cabin music at its volume and gives the scroll wheel to the outside level. The beta row also
 * enables an audiod stream, "games" owned by "qs-music-beta", on the exterior: the marker the
 * package's service acts on (it moves the music to the cabin only and plays a copy through the loudness
 * chain on that stream). menu+MENU_BETA says which row started the music, for the labels and for a
 * tap on the other row while it plays (a hand-over: the music keeps playing, only the marker changes).
 *
 * blob/gen.py assembles this file and writes the rule set; never hand-edit the hex.
 */
        .intel_syntax noprefix
        .text

#include "common.h"

#define STREAM_SINK_EXTERIOR 2      /* Audio::StreamSink, as ExternalSoundPlayer::playSound() passes it */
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
        mov     rdi, rax                                /* row i's tap -> slot i */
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

/* entry "music_toggle": rdi = the menu. Row 1, Music outside */
        .globl  music_toggle
music_toggle:
        xor     esi, esi
        jmp     .Lmusic_row

/* entry "beta_toggle": rdi = the menu. Row 2, Music outside (beta) */
        .globl  beta_toggle
beta_toggle:
        mov     esi, 1
        jmp     .Lmusic_row

/* rdi = the menu, esi = the row's choice (0 Music outside, 1 Music outside (beta)). Tesla's Music
 * outside playing and started by this row: stop it. Playing, started by the other row: hand it over
 * (the marker follows, the music keeps playing). Not playing: start it. The dropdown closes. */
        .globl  music_row
music_row:
.Lmusic_row:
        push    rbx
        push    rbp
        push    r12
        sub     rsp, 16                                 /* [rsp] a QString, [rsp+8] a collection; aligned */
        mov     rbx, rdi
        mov     r12d, esi
        mov     rbp, qword ptr [rip + qs_esm]
        test    rbp, rbp
        jz      .Lrow_close
        call    .Lmusic_on
        test    al, al
        jz      .Lrow_start
        movzx   eax, byte ptr [rbx + MENU_BETA]
        cmp     eax, r12d
        jne     .Lrow_switch
        mov     byte ptr [rbx + MENU_BETA], 0           /* this row's music: stop it */
        mov     rdi, rbp
        call    _ZN22ExternalSpeakerManager11stopPreviewEv
        test    r12d, r12d
        jz      .Lrow_close
        xor     edi, edi                                /* the marker last, so the service puts the music */
        call    .Lstream_enable                         /* back on the sink QtCar has just chosen (cabin) */
        jmp     .Lrow_close
.Lrow_switch:                                           /* the other row's music: hand it over */
        mov     byte ptr [rbx + MENU_BETA], r12b
        mov     edi, r12d
        call    .Lstream_enable
        mov     rdi, rbx                                /* Tesla's state doesn't change, so no stateChanged() */
        call    _ZN19TcpdumpDropDownMenu9dumpTraceEv    /* redraws the labels: dumpTrace() is menu_refresh */
        jmp     .Lrow_close
.Lrow_start:
        mov     byte ptr [rbx + MENU_BETA], r12b        /* before the call: its stateChanged() redraws */
        lea     rdi, [rip + .Lboombox]                  /* the BoomBox collection: looping CurrentMedia, */
        mov     esi, -1                                 /* what the Boombox screen's own Boombox button */
        call    _ZN7QString16fromAscii_helperEPKci      /* previews */
        mov     qword ptr [rsp], rax
        mov     rdi, rbp
        mov     rsi, rsp
        call    _ZN22ExternalSpeakerManager18getSoundCollectionERK7QString
        mov     qword ptr [rsp + 8], rax
        mov     rdi, qword ptr [rsp]
        call    .Lqstring_release
        mov     rsi, qword ptr [rsp + 8]
        test    rsi, rsi
        jz      .Lrow_close
        mov     rdi, rbp
        call    _ZN22ExternalSpeakerManager22previewSoundCollectionEPK23ExternalSoundCollection
        test    r12d, r12d
        jz      .Lrow_close
        mov     edi, 1                                  /* the beta: Tesla's music first, then the marker */
        call    .Lstream_enable
.Lrow_close:
        mov     rdi, rbx                                /* the dropdown closes after a tap */
        call    _ZN14DisclosureView7dismissEv
        add     rsp, 16
        pop     r12
        pop     rbp
        pop     rbx
        ret

/* al = Tesla's Boombox music is playing outside: a preview state (inPreviewState covers 1-3) that
 * is not the megaphone (state 2). The same test as qs's music_on. */
        .globl  music_on
music_on:
.Lmusic_on:
        push    rbx                                     /* aligned */
        mov     rdi, qword ptr [rip + qs_esm]
        xor     eax, eax
        test    rdi, rdi
        jz      1f
        call    _ZN22ExternalSpeakerManager14inPreviewStateEv
        test    al, al
        jz      1f
        mov     rax, qword ptr [rip + GUI_megaphoneActive@GOTPCREL]
        movzx   eax, byte ptr [rax + 0x49]
        xor     al, 1
1:      pop     rbx
        ret

/* rbp = the manager, edi = on: the marker. Audio::asyncStreamEnable("qs-music-beta", "games", on,
 * Exterior, 0, false) on the manager's Audio (+0x10), as Tesla's sound players call it, and not
 * before audio is up (GUI_audioReady, their guard). */
        .globl  stream_enable
stream_enable:
.Lstream_enable:
        push    rbx
        sub     rsp, 32                                 /* [rsp] the 7th argument, [rsp+8] client, [rsp+16] stream, */
        mov     rax, qword ptr [rip + GUI_audioReady@GOTPCREL]  /* [rsp+24] on, [rsp+28] sink; aligned */
        cmp     byte ptr [rax + 0x49], 0
        je      1f
        mov     byte ptr [rsp + 24], dil
        mov     dword ptr [rsp + 28], STREAM_SINK_EXTERIOR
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
1:      add     rsp, 32
        pop     rbx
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
.Lclient:               .asciz "qs-music-beta"
.Lstream:               .asciz "games"
.Lboombox:              .asciz "BoomBox"
/* the profile dropdown's own button rows, text 30 px in like its name rows. ButtonView's label rect
 * is the button rect minus LabelPadding, so -30 insets it (as ProfileDropdown/ProfileSettings does) */
.Lrow_style:            .asciz "ProfileDropdown/FooterButton; LabelPadding:-30,0,0,0;"
.Lsig_tapped:           .asciz "2tapped(ControlBase*)"
/* row i's slot, SLOT_STRIDE bytes apart; the rule set points slots 1 and 2 at music_toggle and
 * beta_toggle, the others at qs's play(i) */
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
1:      .asciz "1startStopFtracing()"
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
