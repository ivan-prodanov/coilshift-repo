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
 *
 * The speaker manager is read through its singleton pointer (capture `esm`, the pointer
 * ExternalSpeakerManager::instance() tests first). This code never calls instance(), so it
 * never creates the manager earlier than stock. While the manager doesn't exist yet the item
 * stays hidden and `update` re-runs itself in 2 s.
 *
 * Layout, as the stock code reads it:
 *   item+0x40  its DropDownMenu (stock shows/hides the menu's +0x8b0 view with the item)
 *   item+0x48  dark-view StatusIcon, item+0x50 light-view StatusIcon
 *   manager+0x38  QList<QFileInfo>: the USB Boombox files Tesla accepted (d: +8 begin, +0xc end)
 *
 * blob/gen.py assembles this file and writes the rule set; never hand-edit the hex.
 */
        .intel_syntax noprefix
        .text

#define QT_UNIQUE_CONNECTION 0x80
#define RETRY_MS 2000
#define MAX_USB_SOUNDS 5            /* externalsounds/pes_usb_max_sounds, Tesla's default */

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
        jz      1f
        movzx   esi, bpl
        call    _ZN11DisplayView4showEb
1:      add     rsp, 8
        pop     rbp
        pop     rbx
        ret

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
