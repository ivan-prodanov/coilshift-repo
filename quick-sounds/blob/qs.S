/*
 * quick-sounds: the code blob the rule set places in libQtCarGUI (2026.38.6).
 *
 * Where it lives: over TcpdumpStatusBarItem::updateButtonDisplay() (3320 bytes). The package
 * turns Tesla's hidden developer status item into the speaker button, so the item's own
 * debug-state code is dead and holds this blob. The library has no int3 padding.
 *
 * Entries (the rule set's sites jump or call here):
 *   update (offset 0)  the item's updateButtonDisplay(): rdi = TcpdumpStatusBarItem*.
 *                      Called by the item's constructor, by the DataValues it already
 *                      watches, and by ExternalSpeakerManager::collectionSoundsUpdated().
 *                      Shows the item once the speaker manager exists (hidden, with a 2 s
 *                      retry, before that), then refreshes its dropdown's rows.
 *   menu_init          TcpdumpDropDownMenu::initUIMLLayout() jumps here: rdi = the menu.
 *                      Hides all 11 debug buttons of TcpdumpDropdownContent and keeps the
 *                      first ROWS as the rows, styled like the profile dropdown's rows.
 *   menu_refresh       rdi = the menu (from update, and from the menu's dumpTrace() slot on the
 *                      manager's stateChanged()): rows 0-2 are Megaphone, Music outside and Fart,
 *                      the toggles' labels following the speaker state; rows 3-7 show USB sound
 *                      i's name, unused rows hide.
 *   play               row i's tapped() reaches slot i, whose first bytes are now
 *                      `mov esi, i; jmp play`: rdi = the menu, esi = the row.
 *   fart_command       FartSoundPlayer::getCommand() jumps here: rdi = the QString to return
 *                      (sret), rsi = the player.
 *
 * How a tap plays (owner rulings 2026-11-29: "Leave horn path alone", then "Yes, outside only"):
 *   Tesla's Boombox plays USB sounds through the media player, which puts them on the cabin
 *   speakers at the media volume and mirrors that level outside. Tesla's outside-only player is
 *   ExternalSoundPlayer (fart, lock, Summon sounds): playSound() enables the exterior stream, sets
 *   the outside level, and runs getCommand()'s gst-launch pipeline into ALSA device "fart" with
 *   QProcess. A tap reuses the fart player: play stops every sound player (stopSound() drops the
 *   process at once, so nothing is deferred), arms the manager's dynamic property
 *   qsPendingUsbSound = row + 1, calls playSoundFromType(fart) and disarms. Inside that call
 *   fart_command consumes the arm, returns the same pipeline for the USB file, and sets the level to
 *   0 dB, Tesla's cap (the megaphone tops out at -5 dB). Unarmed, fart_command replays the replaced
 *   bytes and continues in the stock getCommand(). The honk path and the Boombox screen's previews
 *   are Tesla's bytes. In Drive the fart player needs the installed fart-in-drive (its gate 3 lifts
 *   ExternalSoundPlayer::playSound()'s inDrivingGear check).
 *   The Fart row takes the same route, armed FART_ARM: fart_command runs Tesla's own getCommand()
 *   and splices the loudness chain into its pipeline. The Megaphone and Music outside rows call
 *   Tesla's own ExternalSpeakerManager toggles (start/stopMegaphone, previewSoundCollection(BoomBox)
 *   / stopPreview); they don't use the fart player.

 * The speaker manager is read through its singleton pointer (capture `esm`, the pointer
 * ExternalSpeakerManager::instance() tests first). This code never calls instance(), so it
 * never creates the manager earlier than stock. While the manager doesn't exist yet the item
 * stays hidden and `update` re-runs itself in 2 s.
 *
 * Layout, as the stock code reads it:
 *   item+0x40  its DropDownMenu (stock shows/hides the menu's +0x8b0 view with the item)
 *   item+0x48  dark-view StatusIcon, item+0x50 light-view StatusIcon
 *   menu+0x968 .. +0x9a0  the ROWS rows' ButtonView* (the menu's constructor zeroes +0x960..+0x9bf;
 *                         the menu is 0x9e0 bytes, its SingleShotTimer at +0x9c0)
 *   ExternalSound+0x18  its type; 0x20 = a USB file
 *   manager+0x38  QList<QFileInfo>: the USB Boombox files Tesla accepted (d: +8 begin, +0xc end)
 *
 * blob/gen.py assembles this file and writes the rule set; never hand-edit the hex.
 */
        .intel_syntax noprefix
        .text

#define QT_UNIQUE_CONNECTION 0x80
#define RETRY_MS 2000
#define MAX_USB_SOUNDS 5            /* externalsounds/pes_usb_max_sounds, Tesla's default */
#define ROWS 8                      /* Megaphone, Music outside, Fart, then 5 USB sounds */
#define FIRST_USB_ROW 3
#define FART_ARM 0x100              /* the arm value of the Fart row (USB rows arm 1..5) */
#define QT_CASE_SENSITIVE 1
#define CHAIN "audiocheblimit mode=high-pass cutoff=150 poles=4 ! audiodynamic characteristics=soft-knee mode=compressor threshold=0.0625 ratio=0.2 ! volume volume=8 ! rglimiter"
#define MENU_ROWS 0x968
#define SLOT_STRIDE 40              /* .Lrow_slots entries are padded to this */
#define USB_SOUND 0x20              /* ExternalSound type of a USB Boombox file */
#define SOUND_PLAYER_FART 5         /* ExternalSpeakerManager::SoundPlayerType of the fart player */

/* entry "update": show the item once the speaker manager exists, then refresh the rows */
        .globl  update
update:
        push    rbx
        push    rbp
        sub     rsp, 8                                  /* calls below see a 16-byte aligned rsp */
        mov     rbx, rdi

        mov     rdi, qword ptr [rbx + 0x50]             /* light-view icon */
        call    .Lset_icon
        mov     rdi, qword ptr [rbx + 0x48]             /* dark-view icon */
        call    .Lset_icon

        mov     rax, qword ptr [rip + qs_esm]           /* the manager, if it exists */
        test    rax, rax
        jz      .Lno_manager
        mov     rdi, rax                                /* follow USB changes; no-op once connected */
        lea     rsi, [rip + .Lsig_sounds_updated]
        mov     rdx, rbx
        lea     rcx, [rip + .Lslot_update]
        mov     r8d, QT_UNIQUE_CONNECTION
        call    _ZN7QObject7connectEPKS_PKcS1_S3_N2Qt14ConnectionTypeE
        mov     ebp, 1                                  /* shown whenever the manager exists: Megaphone, */
        jmp     .Lshow                                  /* Music outside and Fart need no USB stick */

.Lno_manager:
        xor     ebp, ebp
        mov     edi, RETRY_MS
        mov     rsi, rbx
        lea     rdx, [rip + .Lslot_update]
        call    _ZN6QTimer10singleShotEiP7QObjectPKc

.Lshow:
        mov     rdi, rbx
        movzx   esi, bpl
        xor     edx, edx
        call    _ZN13StatusBarItem4showEbb
        mov     rax, qword ptr [rbx + 0x40]             /* the dropdown's view follows the item */
        test    rax, rax
        jz      1f
        mov     rdi, qword ptr [rax + 0x8b0]
        test    rdi, rdi
        jz      2f
        movzx   esi, bpl
        call    _ZN11DisplayView4showEb
2:      mov     rdi, qword ptr [rbx + 0x40]             /* its rows follow the USB list and the speaker state */
        call    .Lmenu_refresh
1:      add     rsp, 8
        pop     rbp
        pop     rbx
        ret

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

/* entry "menu_refresh": rdi = the menu (from update, through the item's +0x40, and from the menu's
 * dumpTrace() slot on the manager's stateChanged()). Rows 0-2: Megaphone, Music outside, Fart, with
 * the toggles' labels following the speaker state; rows 3-7: USB sound i, else hidden. */
        .globl  menu_refresh
menu_refresh:
.Lmenu_refresh:
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 16                                 /* [rsp] the label QString */
        mov     rbx, rdi
        test    rbx, rbx
        jz      .Lrefresh_out
        mov     r14, qword ptr [rip + qs_esm]
        test    r14, r14
        jz      1f
        mov     rdi, r14                                /* the toggles follow the speaker state; */
        lea     rsi, [rip + .Lsig_state_changed]        /* a no-op once connected */
        mov     rdx, rbx
        lea     rcx, [rip + .Lslot_refresh]
        mov     r8d, QT_UNIQUE_CONNECTION
        call    _ZN7QObject7connectEPKS_PKcS1_S3_N2Qt14ConnectionTypeE
1:      mov     r15, qword ptr [rbx + MENU_ROWS]        /* row 0: Megaphone / Stop megaphone */
        test    r15, r15
        jz      2f
        call    .Lmegaphone_on
        lea     rsi, [rip + .Llbl_megaphone]
        lea     rcx, [rip + .Llbl_stop_megaphone]
        test    al, al
        cmovnz  rsi, rcx
        mov     rdi, r15
        call    .Lrow_label
2:      mov     r15, qword ptr [rbx + MENU_ROWS + 8]    /* row 1: Music outside / Stop music outside */
        test    r15, r15
        jz      3f
        call    .Lmusic_on
        lea     rsi, [rip + .Llbl_music]
        lea     rcx, [rip + .Llbl_stop_music]
        test    al, al
        cmovnz  rsi, rcx
        mov     rdi, r15
        call    .Lrow_label
3:      mov     r15, qword ptr [rbx + MENU_ROWS + 16]   /* row 2: Fart */
        test    r15, r15
        jz      4f
        lea     rsi, [rip + .Llbl_fart]
        mov     rdi, r15
        call    .Lrow_label
4:      call    .Lusb_count
        mov     r13d, eax                               /* > 0 only with a manager and a list */
        mov     rax, qword ptr [rip + qs_esm]
        xor     r14d, r14d
        test    rax, rax
        jz      5f
        mov     r14, qword ptr [rax + 0x38]             /* QList<QFileInfo> d */
5:      mov     r12d, FIRST_USB_ROW
.Lrefresh_next:
        mov     r15, qword ptr [rbx + MENU_ROWS + r12*8]
        test    r15, r15
        jz      .Lrefresh_advance
        lea     eax, [r12 - FIRST_USB_ROW]              /* the USB sound of this row */
        cmp     eax, r13d
        jae     .Lrefresh_hide
        movsxd  rcx, dword ptr [r14 + 8]                /* begin */
        add     rcx, rax
        lea     rsi, [r14 + 0x18 + rcx*8]               /* QFileInfo i, stored in place */
        mov     rdi, rsp
        call    _ZNK9QFileInfo16completeBaseNameEv      /* "Bruh" for Boombox/Bruh.wav */
        mov     rdi, r15
        mov     rsi, rsp
        call    _ZN10ButtonView8setLabelERK7QString
        mov     rdi, qword ptr [rsp]
        call    .Lqstring_release
        mov     esi, 1
        jmp     .Lrefresh_show
.Lrefresh_hide:
        xor     esi, esi
.Lrefresh_show:
        mov     rdi, r15
        call    _ZN11DisplayView4showEb
.Lrefresh_advance:
        inc     r12d
        cmp     r12d, ROWS
        jb      .Lrefresh_next
.Lrefresh_out:
        add     rsp, 16
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

/* rdi = a row's ButtonView, rsi = a C string: label it and show it */
.Lrow_label:
        push    rbx
        push    r12
        sub     rsp, 8                                  /* [rsp] the QString; aligned */
        mov     rbx, rdi
        mov     rdi, rsi
        mov     esi, -1
        call    _ZN7QString16fromAscii_helperEPKci
        mov     qword ptr [rsp], rax
        mov     rdi, rbx
        mov     rsi, rsp
        call    _ZN10ButtonView8setLabelERK7QString
        mov     rdi, qword ptr [rsp]
        call    .Lqstring_release
        mov     rdi, rbx
        mov     esi, 1
        call    _ZN11DisplayView4showEb
        add     rsp, 8
        pop     r12
        pop     rbx
        ret

/* al = the megaphone is on (GUI_megaphoneActive, set by ESMicrophone::enter, cleared by leave) */
.Lmegaphone_on:
        mov     rax, qword ptr [rip + GUI_megaphoneActive@GOTPCREL]
        movzx   eax, byte ptr [rax + 0x49]
        ret

/* al = Tesla's Boombox music is playing outside: a preview state (inPreviewState covers 1-3)
 * that is not the megaphone (state 2). Menu sounds use the fart player, not a preview state. */
.Lmusic_on:
        push    rbx                                     /* aligned */
        mov     rdi, qword ptr [rip + qs_esm]
        xor     eax, eax
        test    rdi, rdi
        jz      1f
        call    _ZN22ExternalSpeakerManager14inPreviewStateEv
        test    al, al
        jz      1f
        call    .Lmegaphone_on
        xor     al, 1
1:      pop     rbx
        ret

/* entry "play": rdi = the menu, esi = the tapped row.
 *   row 0 Megaphone:      Tesla's startMegaphone() / stopMegaphone() (the Boombox screen's own calls)
 *   row 1 Music outside:  Tesla's Boombox music outside: previewSoundCollection(BoomBox) / stopPreview()
 *   row 2 Fart:           the fart player, armed FART_ARM: Tesla's own fart command plus the chain
 *   rows 3-7 USB i:       the fart player, armed i + 1: the USB file plus the chain */
        .globl  play
play:
        push    rbx
        push    rbp
        push    r12
        sub     rsp, 16                                 /* [rsp] a QString, [rsp+8] a collection; aligned */
        mov     rbx, rdi
        mov     r12d, esi
        mov     rbp, qword ptr [rip + qs_esm]
        test    rbp, rbp
        jz      .Lplay_close
        test    r12d, r12d
        jz      .Lplay_megaphone
        cmp     r12d, 1
        je      .Lplay_music
        cmp     r12d, 2
        je      .Lplay_fart
        sub     r12d, FIRST_USB_ROW                     /* the USB sound */
        call    .Lusb_count                             /* the list may have changed since it was drawn */
        cmp     r12d, eax
        jae     .Lplay_close
        lea     esi, [r12 + 1]                          /* arm: sound + 1 */
        jmp     .Lplay_armed
.Lplay_fart:
        mov     esi, FART_ARM
.Lplay_armed:
        mov     r12d, esi
        mov     rdi, rbp                                /* a new tap replaces what plays: stopSound() drops */
        call    _ZN22ExternalSpeakerManager19stopAllSoundPlayersEv  /* each player's process now, so the */
        mov     rdi, rbp                                /* fart player below starts fresh, synchronously */
        mov     esi, r12d
        call    .Lset_pending
        mov     rdi, rbp                                /* Tesla's outside-only player: playSound() enables */
        mov     esi, SOUND_PLAYER_FART                  /* the exterior stream, sets the level, then asks */
        call    _ZN22ExternalSpeakerManager17playSoundFromTypeENS_15SoundPlayerTypeE  /* getCommand() */
        mov     rdi, rbp                                /* disarm: getCommand() ran inside that call, or */
        xor     esi, esi                                /* never will (audio not ready, Boombox not allowed) */
        call    .Lset_pending
        jmp     .Lplay_close
.Lplay_megaphone:
        call    .Lmegaphone_on
        mov     rdi, rbp
        test    al, al
        jz      1f
        call    _ZN22ExternalSpeakerManager13stopMegaphoneEv
        jmp     .Lplay_close
1:      call    _ZN22ExternalSpeakerManager14startMegaphoneEv
        jmp     .Lplay_close
.Lplay_music:
        call    .Lmusic_on
        test    al, al
        jz      1f
        mov     rdi, rbp
        call    _ZN22ExternalSpeakerManager11stopPreviewEv
        jmp     .Lplay_close
1:      lea     rdi, [rip + .Lboombox]                  /* the BoomBox collection: looping CurrentMedia, */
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
        jz      .Lplay_close
        mov     rdi, rbp
        call    _ZN22ExternalSpeakerManager22previewSoundCollectionEPK23ExternalSoundCollection
.Lplay_close:
        mov     rdi, rbx                                /* the dropdown closes after a tap */
        call    _ZN14DisclosureView7dismissEv
        add     rsp, 16
        pop     r12
        pop     rbp
        pop     rbx
        ret

/* rdi = manager, esi = value: its dynamic property qsPendingUsbSound = value */
        .globl  set_pending
set_pending:
.Lset_pending:
        push    rbx
        sub     rsp, 16                                 /* [rsp] the QVariant; aligned */
        mov     rbx, rdi
        mov     rdi, rsp
        call    _ZN8QVariantC1Ei
        mov     rdi, rbx
        lea     rsi, [rip + .Lprop_pending]
        mov     rdx, rsp
        call    _ZN7QObject11setPropertyEPKcRK8QVariant
        mov     rdi, rsp
        call    _ZN8QVariantD2Ev
        add     rsp, 16
        pop     rbx
        ret

/* entry "fart_command": FartSoundPlayer::getCommand()'s first 7 bytes are now `jmp fart_command;
 * nop; nop`. rdi = the QString to return (sret), rsi = the player. ExternalSoundPlayer::playSound()
 * calls it after enabling the exterior stream and setting the level, and runs the result with
 * QProcess::start(). Armed by play: return Tesla's own fart pipeline for USB sound <row> and set
 * the outside level to Tesla's cap (0 dB). Not armed: restore every register the check used,
 * replay the 7 replaced bytes and continue in the stock getCommand(), so fart sounds are unchanged. */
        .globl  fart_command
fart_command:
        push    rdi
        push    rsi
        push    rbx
        push    r12
        sub     rsp, 40                                 /* [rsp] QVariant/format, [rsp+8] key, [rsp+16] QChar; aligned */
        mov     rbx, qword ptr [rip + qs_esm]
        test    rbx, rbx
        jz      .Lfart_stock
        mov     rdi, rsp                                /* armed? */
        mov     rsi, rbx
        lea     rdx, [rip + .Lprop_pending]
        call    _ZNK7QObject8propertyEPKc
        mov     rdi, rsp
        xor     esi, esi
        call    _ZNK8QVariant5toIntEPb
        mov     r12d, eax
        mov     rdi, rsp
        call    _ZN8QVariantD2Ev
        test    r12d, r12d
        jz      .Lfart_stock
        mov     rdi, rbx                                /* consume: one tap, one command */
        xor     esi, esi
        call    .Lset_pending
        cmp     r12d, FART_ARM
        je      .Lfart_tesla
        dec     r12d                                    /* the USB sound */
        call    .Lusb_count
        cmp     r12d, eax
        jae     .Lfart_empty
        lea     rdi, [rip + .Lusb_keys]                 /* "USB<row>": Tesla's sound for that file */
        lea     eax, [r12 + r12*4]
        add     rdi, rax
        mov     esi, -1
        call    _ZN7QString16fromAscii_helperEPKci
        mov     qword ptr [rsp + 8], rax
        mov     rdi, rbx
        lea     rsi, [rsp + 8]
        call    _ZNK22ExternalSpeakerManager14getSoundSourceERK7QString
        mov     r12, rax
        mov     rdi, qword ptr [rsp + 8]
        call    .Lqstring_release
        test    r12, r12
        jz      .Lfart_empty
        cmp     dword ptr [r12 + 0x18], USB_SOUND
        jne     .Lfart_empty
        mov     rdi, r12
        call    _ZNK13ExternalSound17getCurrentSoundIDEv /* the file's path */
        test    rax, rax
        jz      .Lfart_empty
        mov     r12, rax
        lea     rdi, [rip + .Lfart_cmd]
        mov     esi, -1
        call    _ZN7QString16fromAscii_helperEPKci
        mov     qword ptr [rsp], rax                    /* the format */
        mov     word ptr [rsp + 16], 0x20               /* QChar(' '): arg()'s fill */
        mov     rdi, qword ptr [rsp + 64]               /* the caller's QString (pushed rdi) */
        mov     rsi, rsp
        mov     rdx, r12
        xor     ecx, ecx
        lea     r8, [rsp + 16]
        call    _ZNK7QString3argERKS_iRK5QChar          /* builds the command in place */
        mov     rdi, qword ptr [rsp]
        call    .Lqstring_release
        mov     rdi, rbx                                /* the outside level: 0 dB, Tesla's cap */
        xorps   xmm0, xmm0
        call    _ZN22ExternalSpeakerManager25setExternalSpeakerDbValueEd
        jmp     .Lfart_done
.Lfart_tesla:                                           /* the Fart row: Tesla's own fart command */
        mov     rdi, qword ptr [rsp + 64]               /* (its saved or random fart, setEmissionsIdx and */
        mov     rsi, qword ptr [rsp + 56]               /* all) built in the caller's QString, then the */
        call    .Lstock_getcommand                      /* chain spliced in before its resample/sink */
        lea     rdi, [rip + .Lfart_before]
        mov     esi, -1
        call    _ZN7QString16fromAscii_helperEPKci
        mov     qword ptr [rsp], rax
        lea     rdi, [rip + .Lfart_after]
        mov     esi, -1
        call    _ZN7QString16fromAscii_helperEPKci
        mov     qword ptr [rsp + 8], rax
        mov     rdi, qword ptr [rsp + 64]
        mov     rsi, rsp
        lea     rdx, [rsp + 8]
        mov     ecx, QT_CASE_SENSITIVE
        call    _ZN7QString7replaceERKS_S1_N2Qt15CaseSensitivityE
        mov     rdi, qword ptr [rsp]
        call    .Lqstring_release
        mov     rdi, qword ptr [rsp + 8]
        call    .Lqstring_release
        mov     rdi, rbx                                /* the outside level: 0 dB, Tesla's cap */
        xorps   xmm0, xmm0
        call    _ZN22ExternalSpeakerManager25setExternalSpeakerDbValueEd
        jmp     .Lfart_done
.Lfart_empty:                                           /* armed but the file is gone: an empty */
        lea     rdi, [rip + .Lempty]                    /* command, which QProcess cannot start; the */
        mov     esi, -1                                 /* player resets on its error() signal */
        call    _ZN7QString16fromAscii_helperEPKci
        mov     rcx, qword ptr [rsp + 64]
        mov     qword ptr [rcx], rax
.Lfart_done:
        mov     rax, qword ptr [rsp + 64]               /* return the caller's QString */
        add     rsp, 40
        pop     r12
        pop     rbx
        pop     rsi
        pop     rdi
        ret
.Lfart_stock:                                           /* not ours: Tesla's fart, untouched */
        add     rsp, 40
        pop     r12
        pop     rbx
        pop     rsi
        pop     rdi
        jmp     .Lstock_getcommand
/* Tesla's getCommand(), callable: rdi = the QString to return, rsi = the player. The 7 bytes the
 * jump replaced, then the rest of the stock function, which returns to our caller. */
.Lstock_getcommand:
        push    r15
        push    r14
        mov     r15, rdi
        jmp     _ZN15FartSoundPlayer10getCommandEv + 7

/* rdi = QString::Data*: drop one reference, the way the stock code releases a QString */
.Lqstring_release:
        lock dec dword ptr [rdi]
        jnz     1f
        sub     rsp, 8
        call    _ZN7QString4freeEPNS_4DataE
        add     rsp, 8
1:      ret

/* rdi = StatusIcon* or null: show Tesla's speaker glyph */
.Lset_icon:
        test    rdi, rdi
        jz      1f
        sub     rsp, 8
        lea     rsi, [rip + .Licon]
        mov     edx, 1
        xor     ecx, ecx
        call    _ZN10StatusIcon8setImageEPKcii
        add     rsp, 8
1:      ret

/* eax = how many USB Boombox sounds Tesla lists, 0..MAX_USB_SOUNDS; 0 without a manager.
 * Clobbers rax, rcx only. (Global label so verify.py can find it; called through .Lusb_count.) */
        .globl  usb_count
usb_count:
.Lusb_count:
        mov     rax, qword ptr [rip + qs_esm]
        test    rax, rax
        jz      2f
        mov     rax, qword ptr [rax + 0x38]
        test    rax, rax
        jz      2f
        mov     ecx, dword ptr [rax + 0xc]
        sub     ecx, dword ptr [rax + 0x8]
        jle     2f
        mov     eax, MAX_USB_SOUNDS
        cmp     ecx, eax
        cmovl   eax, ecx
        ret
2:      xor     eax, eax
        ret

/* strings: everything from here on is data */
        .globl  qs_data
qs_data:
.Licon:                 .asciz "volume/speaker_icon.png"
.Lsig_sounds_updated:   .asciz "2collectionSoundsUpdated()"
.Lslot_update:          .asciz "1updateButtonDisplay()"
/* the profile dropdown's own button rows, text 30 px in like its name rows. ButtonView's label rect
 * is the button rect minus LabelPadding, so -30 insets it (as ProfileDropdown/ProfileSettings does) */
.Lrow_style:            .asciz "ProfileDropdown/FooterButton; LabelPadding:-30,0,0,0;"
.Lprop_pending:         .asciz "qsPendingUsbSound"
/* FartSoundPlayer::getCommand()'s own pipeline (alsasink device "fart" = the exterior PES node), with
 * the path quoted because Tesla allows spaces in USB sound names, plus a loudness chain: the car
 * already gives this stream the top exterior level (sink_volume.exterior 0 dB; the megaphone runs at
 * -5/-25 dB and still sounds louder, because a mic voice is dense), so the signal is the lever.
 * High-pass at 150 Hz (bass the small horn speaker can't play only eats headroom), 5:1 compressor
 * above -24 dBFS, +18 dB make-up gain, then rglimiter's soft limit so peaks don't hard-clip.
 * Measured on the car: +5.7 dB average loudness on Bruh, +8 on Dixie, +10 on SadTrombone. */
.Lfart_cmd:             .ascii "gst-launch-1.0 filesrc location=\"%1\" ! queue ! decodebin ! audioconvert ! audio/x-raw,format=F32LE ! "
                        .ascii CHAIN
                        .asciz " ! audioconvert ! audioresample ! alsasink device=\"fart\""
/* the Fart row: QString::replace(before, after) on Tesla's own fart command
 * ("gst-launch-1.0 filesrc location=%1 ! queue ! decodebin ! audioconvert ! audioresample ! alsasink device=\"fart\"") */
.Lfart_before:          .asciz " ! audioconvert ! audioresample ! "
.Lfart_after:           .ascii " ! audioconvert ! audio/x-raw,format=F32LE ! "
                        .ascii CHAIN
                        .asciz " ! audioconvert ! audioresample ! "
.Llbl_megaphone:        .asciz "Megaphone"
.Llbl_stop_megaphone:   .asciz "Stop megaphone"
.Llbl_music:            .asciz "Music outside"
.Llbl_stop_music:       .asciz "Stop music outside"
.Llbl_fart:             .asciz "Fart"
.Lboombox:              .asciz "BoomBox"
.Lsig_state_changed:    .asciz "2stateChanged()"
.Lslot_refresh:         .asciz "1dumpTrace()"
.Lempty:                .asciz ""
.Lsig_tapped:           .asciz "2tapped(ControlBase*)"
.Lusb_keys:             .ascii "USB0\0USB1\0USB2\0USB3\0USB4\0"
/* row i's slot, SLOT_STRIDE bytes apart; the rule set points each slot at play(i) */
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
