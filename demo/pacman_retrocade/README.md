# Papilio Retrocade C64 splash (Pac-Man demo)

Modified copy of the [midicdj1000/pacman](https://github.com/midicdj1000/pacman)
C64 game (cc65), with a Papilio Retrocade splash screen (`drawretrocade()` in
`pacman.c`) shown before the game's own intro/credits screen.

## Build

Paste `pacman.c` / `common.c` / `common.h` into
[8bitworkshop.com](https://8bitworkshop.com/redir.html?platform=c64) (platform
`c64`, cc65 C compiler), then use Menu → Download → **Download ROM Image** to
get the compiled `.prg`.

## Deploy to C64Nano

`c64prg.prg` is checked into this folder — copy it to the SD card root as
`c64prg.prg`. This matches the core's default PRG mount name
(`src/misc/c64.xml`, `fileselector ... default="c64prg.prg"`, with
"Run PRG: On" default), so it autoloads and autoruns with no bitstream
rebuild required.
