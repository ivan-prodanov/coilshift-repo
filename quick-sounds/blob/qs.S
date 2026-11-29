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

/* eax = how many USB Boombox sounds Tesla lists, 0..MAX_USB_SOUNDS; 0 without a manager */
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
/* the profile dropdown's own button rows, text 30 px in like its name rows (ProfileDropdown/LeftMargin) */
.Lrow_style:            .asciz "ProfileDropdown/FooterButton; LabelPadding:30,0,0,0;"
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
