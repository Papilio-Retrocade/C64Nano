#!/bin/sh
# usage: overlay/make_overlay_text.sh <version>   (run from C64Nano/src)
# Writes overlay/overlay_text.hex with the build hash on debug line 0.
python "${PAPILIO_OVERLAY:-../../papilio_overlay}/tools/make_text_hex.py" -o overlay/overlay_text.hex \
  --line0 "C64Nano $1 $(git rev-parse --short HEAD)" \
  --status "C64Nano" \
  --labels "PL,FL,RS,PO,LD,CR,TP,DL,SB,IA,IC,ID,DZ,EX,PA,IM"
