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
 *                      Shows or hides the item, then refreshes its dropdown's rows.
 *   menu_init          TcpdumpDropDownMenu::initUIMLLayout() jumps here: rdi = the menu.
 *                      Hides all 11 debug buttons of TcpdumpDropdownContent and keeps the
 *                      first ROWS as the sound rows, styled like the profile dropdown's rows.
 *   menu_refresh       rdi = the menu: row i shows USB sound i's name, unused rows hide.
 *   play               row i's tapped() reaches slot i, whose first bytes are now
 *                      `mov esi, i; jmp play`: rdi = the menu, esi = the row.
 *   retry              TcpdumpDropDownMenu::frameMeterBottomLeft() jumps here: rdi = the menu.
 *                      play's one-shot 250 ms timer, after a tap that found the speaker busy.
 *   preview_play       ESPreviewSound::enter() calls this instead of playSoundCollection():
 *                      rdi = manager, rsi = the previewed collection, edx = -1.
 *
 * How a tap plays (owner ruling 2026-11-29: the honk path stays Tesla's bytes):
 *   With the speaker state machine in ESNormal (state 0), play arms the manager's dynamic
 *   property "qsPendingUsbSound" = row + 1, asks for a preview of the Horn collection and
 *   disarms again: ESNormal::preview enters ESPreviewSound synchronously, so the arm is used up
 *   inside that call and never outlives it. Otherwise something is playing: play stops a
 *   preview (states 1-3, as the Boombox screen's preview button does; stopPreview goes through
 *   ESStoppingMedia, whose preview() is unhandled, and stopMedia() returns to ESNormal 150 ms
 *   later), keeps row + 1 in menu+0x990 and retries once after 250 ms; a retry that still finds
 *   the speaker busy (a honk, the megaphone) gives up quietly.
 *   When the preview state starts, preview_play finds the property set,
 *   clears it, and runs Tesla's playSoundCollection() steps itself with sound "USB<row>" in
 *   place of the collection's saved sound: setCurrentPlayingSource, setCurrentSoundID(-1),
 *   then tryPlayCurrentSource()'s USB branch (id into manager+0xb0, GUI_externalSpeakerMediaActive
 *   = true, manager+0xa8 = 1, playUSBAudio(path, once)). Unarmed, preview_play tail-jumps to the
 *   stock playSoundCollection(), so Boombox-screen previews are unchanged. The honk goes
 *   ESHornSound::enter -> playHorn -> playSoundCollection and never reaches this code.
 *   The Horn collection gives the sound the horn's loudness (a set level rising with speed).
 *   No saved selection is read-modified-written: the horn's saved sound is never touched.
 *
 * The speaker manager is read through its singleton pointer (capture `esm`, the pointer
 * ExternalSpeakerManager::instance() tests first). This code never calls instance(), so it
 * never creates the manager earlier than stock. While the manager doesn't exist yet the item
 * stays hidden and `update` re-runs itself in 2 s.
 *
 * Layout, as the stock code reads it:
 *   item+0x40  its DropDownMenu (stock shows/hides the menu's +0x8b0 view with the item)
 *   item+0x48  dark-view StatusIcon, item+0x50 light-view StatusIcon
 *   menu+0x968 .. +0x988  the rows' ButtonView* (zeroed by the menu's constructor)
 *   menu+0x990  (dword) row + 1 waiting for play's retry (the old 6th row slot; zeroed likewise)
 *   manager+0xa8 (byte) / +0xb0 (QString id)  as tryPlayCurrentSource() sets them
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
#define ROWS 5                      /* one row per USB sound Tesla can list */
#define MENU_ROWS 0x968
#define SLOT_STRIDE 40              /* .Lrow_slots entries are padded to this */
#define USB_SOUND 0x20              /* ExternalSound type of a USB Boombox file */
#define MENU_RETRY_ROW 0x990        /* row + 1 waiting for its retry; a menu field the ctor zeroes */
#define RETRY_PLAY_MS 250           /* stopMedia() returns to ESNormal 150 ms after a stop */

/* entry "update": show the item while Tesla lists at least one USB sound */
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
        call    .Lusb_count
        test    eax, eax
        setnz   bpl
        jmp     .Lshow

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
2:      mov     rdi, qword ptr [rbx + 0x40]             /* its rows follow the USB list */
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
        mov     rdi, rax                                /* hidden until a USB sound fills it */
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

/* entry "menu_refresh": rdi = the menu (or the item's +0x40). Row i: USB sound i, else hidden */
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
        call    .Lusb_count
        mov     r13d, eax                               /* > 0 only with a manager and a list */
        mov     rax, qword ptr [rip + qs_esm]
        xor     r14d, r14d
        test    rax, rax
        jz      1f
        mov     r14, qword ptr [rax + 0x38]             /* QList<QFileInfo> d */
1:      xor     r12d, r12d
.Lrefresh_next:
        mov     r15, qword ptr [rbx + MENU_ROWS + r12*8]
        test    r15, r15
        jz      .Lrefresh_advance
        cmp     r12d, r13d
        jae     .Lrefresh_hide
        movsxd  rax, dword ptr [r14 + 8]                /* begin */
        add     rax, r12
        lea     rsi, [r14 + 0x18 + rax*8]               /* QFileInfo i, stored in place */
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
        add     rsp, 16
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

/* entry "play": rdi = the menu, esi = the tapped row */
        .globl  play
play:
        push    rbx
        push    rbp
        push    r12
        sub     rsp, 16                                 /* calls see a 16-byte aligned rsp */
        mov     rbx, rdi
        mov     r12d, esi
        call    .Lusb_count                             /* the list may have changed since it was drawn */
        cmp     r12d, eax
        jae     .Lplay_close
        mov     rbp, qword ptr [rip + qs_esm]           /* usb_count > 0 means the manager exists */
        mov     rdi, rbp
        call    _ZN22ExternalSpeakerManager13inNormalStateEv
        test    al, al
        jz      .Lplay_busy
        mov     rdi, rbp                                /* idle: preview it now */
        mov     esi, r12d
        call    .Lpreview_row
        jmp     .Lplay_close
.Lplay_busy:                                            /* something plays: stop a preview (a new tap */
        mov     rdi, rbp                                /* replaces it), then retry once when the state */
        call    _ZN22ExternalSpeakerManager14inPreviewStateEv   /* machine is back in ESNormal */
        test    al, al
        jz      1f
        mov     rdi, rbp
        call    _ZN22ExternalSpeakerManager11stopPreviewEv
1:      lea     eax, [r12 + 1]
        mov     dword ptr [rbx + MENU_RETRY_ROW], eax
        mov     edi, RETRY_PLAY_MS
        mov     rsi, rbx
        lea     rdx, [rip + .Lslot_retry]
        call    _ZN6QTimer10singleShotEiP7QObjectPKc
.Lplay_close:
        mov     rdi, rbx                                /* the dropdown closes after a tap */
        call    _ZN14DisclosureView7dismissEv
        add     rsp, 16
        pop     r12
        pop     rbp
        pop     rbx
        ret

/* entry "retry": rdi = the menu (its frameMeterBottomLeft() slot, fired once by play's timer) */
        .globl  retry
retry:
        push    rbx
        push    rbp
        push    r12                                     /* calls see a 16-byte aligned rsp */
        mov     rbx, rdi
        mov     r12d, dword ptr [rbx + MENU_RETRY_ROW]
        mov     dword ptr [rbx + MENU_RETRY_ROW], 0
        test    r12d, r12d
        jz      1f
        dec     r12d                                    /* the row */
        call    .Lusb_count
        cmp     r12d, eax
        jae     1f
        mov     rbp, qword ptr [rip + qs_esm]
        mov     rdi, rbp
        call    _ZN22ExternalSpeakerManager13inNormalStateEv
        test    al, al                                  /* still busy (a honk, the megaphone...): */
        jz      1f                                      /* give up quietly */
        mov     rdi, rbp
        mov     esi, r12d
        call    .Lpreview_row
1:      pop     r12
        pop     rbp
        pop     rbx
        ret

/* rdi = manager in ESNormal, esi = row: arm, preview the Horn collection, disarm. ESNormal::preview
 * enters ESPreviewSound synchronously, so preview_play has consumed the arm (or never will) by the
 * time previewSoundCollection returns: no arm outlives this call. */
.Lpreview_row:
        push    rbx
        push    rbp
        push    r12
        sub     rsp, 32                                 /* [rsp] QVariant, [rsp+16] Horn, [rsp+24] QString */
        mov     rbx, rdi
        mov     r12d, esi
        lea     rdi, [rip + .Lhorn]
        mov     esi, -1
        call    _ZN7QString16fromAscii_helperEPKci
        mov     qword ptr [rsp + 24], rax
        mov     rdi, rbx
        lea     rsi, [rsp + 24]
        call    _ZN22ExternalSpeakerManager18getSoundCollectionERK7QString
        mov     qword ptr [rsp + 16], rax
        mov     rdi, qword ptr [rsp + 24]
        call    .Lqstring_release
        cmp     qword ptr [rsp + 16], 0
        je      1f
        mov     rdi, rsp                                /* arm: row + 1 */
        lea     esi, [r12 + 1]
        call    _ZN8QVariantC1Ei
        mov     rdi, rbx
        lea     rsi, [rip + .Lprop_pending]
        mov     rdx, rsp
        call    _ZN7QObject11setPropertyEPKcRK8QVariant
        mov     rdi, rsp
        call    _ZN8QVariantD2Ev
        mov     rdi, rbx
        mov     rsi, qword ptr [rsp + 16]
        call    _ZN22ExternalSpeakerManager22previewSoundCollectionEPK23ExternalSoundCollection
        mov     rdi, rsp                                /* disarm, whatever happened */
        xor     esi, esi
        call    _ZN8QVariantC1Ei
        mov     rdi, rbx
        lea     rsi, [rip + .Lprop_pending]
        mov     rdx, rsp
        call    _ZN7QObject11setPropertyEPKcRK8QVariant
        mov     rdi, rsp
        call    _ZN8QVariantD2Ev
1:      add     rsp, 32
        pop     r12
        pop     rbp
        pop     rbx
        ret

/* entry "preview_play": rdi = manager, rsi = collection, edx = -1 (ESPreviewSound::enter) */
        .globl  preview_play
preview_play:
        push    rbx
        push    rbp
        push    r12
        push    r13
        push    r14
        sub     rsp, 32                                 /* [rsp] QVariant, [rsp+16] QString, [rsp+24] bool */
        mov     rbx, rdi
        mov     rbp, rsi
        mov     r12d, edx
        mov     rdi, rsp                                /* armed by a tap? */
        mov     rsi, rbx
        lea     rdx, [rip + .Lprop_pending]
        call    _ZNK7QObject8propertyEPKc
        mov     rdi, rsp
        xor     esi, esi
        call    _ZNK8QVariant5toIntEPb
        mov     r13d, eax
        mov     rdi, rsp
        call    _ZN8QVariantD2Ev
        test    r13d, r13d
        jz      .Lstock_preview
        mov     rdi, rsp                                /* consume: one tap, one play */
        xor     esi, esi
        call    _ZN8QVariantC1Ei
        mov     rdi, rbx
        lea     rsi, [rip + .Lprop_pending]
        mov     rdx, rsp
        call    _ZN7QObject11setPropertyEPKcRK8QVariant
        mov     rdi, rsp
        call    _ZN8QVariantD2Ev
        dec     r13d                                    /* the row, re-checked against the list */
        call    .Lusb_count                             /* (also keeps .Lusb_keys in bounds) */
        cmp     r13d, eax
        jae     .Lpreview_done
        lea     rdi, [rip + .Lusb_keys]                 /* "USB<row>", the key Tesla gives that file */
        lea     eax, [r13 + r13*4]
        add     rdi, rax
        mov     esi, -1
        call    _ZN7QString16fromAscii_helperEPKci
        mov     qword ptr [rsp + 16], rax
        mov     rdi, rbx
        lea     rsi, [rsp + 16]
        call    _ZNK22ExternalSpeakerManager14getSoundSourceERK7QString
        mov     r14, rax
        mov     rdi, qword ptr [rsp + 16]
        call    .Lqstring_release
        test    r14, r14                                /* never misses in practice: updateUSBSounds */
        jz      .Lpreview_done                          /* keeps USB0..USB4 (type 0x20) even when empty */
        cmp     dword ptr [r14 + 0x18], USB_SOUND       /* belt and braces: a USB file sound */
        jne     .Lpreview_done
        mov     rdi, rbx                                /* playSoundCollection(collection, -1) ... */
        mov     rsi, rbp
        call    _ZN22ExternalSpeakerManager23setCurrentPlayingSourceEPK23ExternalSoundCollection
        mov     rdi, rbx
        mov     esi, r12d
        call    _ZN22ExternalSpeakerManager17setCurrentSoundIDEi
        lea     rdi, [rsp + 16]                         /* ... then tryPlayCurrentSource's USB branch */
        mov     rsi, r14
        call    _ZN22ExternalSpeakerManager18idForExternalSoundEPK13ExternalSound
        mov     rdi, qword ptr [rbx + 0xb0]
        mov     rax, qword ptr [rsp + 16]
        mov     qword ptr [rbx + 0xb0], rax
        call    .Lqstring_release
        mov     byte ptr [rsp + 24], 1
        mov     rdi, qword ptr [rip + GUI_externalSpeakerMediaActive@GOTPCREL]
        lea     rsi, [rsp + 24]
        call    _ZN14TypedDataValueI19BoolDataValueHolderE8setValueERKb
        mov     byte ptr [rbx + 0xa8], 1
        mov     rdi, r14
        call    _ZNK13ExternalSound17getCurrentSoundIDEv
        test    rax, rax
        jz      .Lpreview_done
        mov     rdi, rbx
        mov     rsi, rax
        xor     edx, edx                                /* once, never looped */
        call    _ZN22ExternalSpeakerManager12playUSBAudioERK7QStringb
.Lpreview_done:
        add     rsp, 32
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        ret
.Lstock_preview:                                        /* not ours: Tesla's preview, untouched */
        mov     rdi, rbx
        mov     rsi, rbp
        mov     edx, r12d
        add     rsp, 32
        pop     r14
        pop     r13
        pop     r12
        pop     rbp
        pop     rbx
        jmp     _ZN22ExternalSpeakerManager19playSoundCollectionEPK23ExternalSoundCollectioni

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
.Lhorn:                 .asciz "Horn"
.Lprop_pending:         .asciz "qsPendingUsbSound"
.Lslot_retry:           .asciz "1frameMeterBottomLeft()"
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
