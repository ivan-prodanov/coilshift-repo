/* quick-sounds: definitions shared by qs.S and qs2.S (both blobs read the same menu and chain). */

#define QT_UNIQUE_CONNECTION 0x80
#define ROWS 8                      /* Megaphone, Music outside, Fart, then 5 USB sounds */
#define MENU_ROWS 0x968             /* the rows' ButtonView*, ROWS of them (menu_init stores them) */
/* The music relay's QProcess*, or 0. A TcpdumpDropDownMenu field that its constructor zeroes and only
 * the stock initUIMLLayout() wrote (that function is now qs2 itself, so the field is free). */
#define MENU_MUSIC 0x9a8
/* The loudness chain every outside sound of this package runs through (measured on the car,
 * 2026-11-29: +5.7..+10 dB average loudness on the menu sounds): high-pass at 150 Hz (bass the small
 * horn speaker can't play only eats headroom), 5:1 compressor above -24 dBFS, +18 dB make-up gain,
 * then rglimiter's soft limit so peaks don't hard-clip. */
#define CHAIN "audiocheblimit mode=high-pass cutoff=150 poles=4 ! audiodynamic characteristics=soft-knee mode=compressor threshold=0.0625 ratio=0.2 ! volume volume=8 ! rglimiter"
