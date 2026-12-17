# Papilio Retrocade C64 splash

`papilio_splash.bas` is a plain-text Commodore 64 BASIC V2 listing that prints
"PAPILIO RETROCADE BOARD" / "WWW.PAPILIOWORKS.COM" and cycles the border color.

## Build (tokenize to .prg)

C64Nano's "PRG BASIC:" file selector loads a tokenized `.prg`, not the plain
text listing. Tokenize it with `petcat` (part of the open-source VICE emulator
suite, cross-platform):

```powershell
petcat -w2 -o papilio_splash.prg -- papilio_splash.bas
```

(`-w2` targets the C64 BASIC V2 tokenizer.) VICE is available at
https://vice-emu.sourceforge.io/ or via `winget install VICE-Team.VICE`.

## Test

Load `papilio_splash.prg` in VICE (`x64sc papilio_splash.prg`) or any C64
emulator to confirm it runs before flashing hardware.

## Deploy to C64Nano

1. Copy `papilio_splash.prg` to the SD card used by the core.
2. In the OSD, Storage > "PRG BASIC:" > select the file. With "Run PRG: On"
   (the default), it auto-runs immediately.
3. Storage/Settings > "Save settings" to persist the selection to the on-disk
   `.ini` so it reloads automatically on next boot — no bitstream rebuild
   needed.

For the Papilio Loader's bundled default-files set, ship `papilio_splash.prg`
alongside the saved `.ini` that references it.
