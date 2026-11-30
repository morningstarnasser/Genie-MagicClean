#!/bin/bash
# Creates a small disk image holding deleted files, for trying the app without a real drive.
# Usage: scripts/make-demo-image.sh [output.dmg] [filesystem]   (default: ExFAT)
set -euo pipefail

OUT="${1:-$PWD/build/demo.dmg}"
FS="${2:-ExFAT}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

python3 - "$WORK" <<'PY'
import struct, sys, zlib
out = sys.argv[1]
def png(width, height, seed):
    rows = b"".join(b"\x00" + bytes((x * seed + y * 7) % 256 for x in range(width * 3)) for y in range(height))
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))
for index, name in enumerate(["Strand", "Berge", "Familie", "Geburtstag"]):
    open(f"{out}/{name}.png", "wb").write(png(640, 420, 3 + index * 2))
open(f"{out}/Notizen.txt", "w").write("Einkaufsliste: Brot, Milch, Kaffee.\n" * 300)
PY
for name in Strand Berge; do sips -s format jpeg "$WORK/$name.png" --out "$WORK/$name.jpg" >/dev/null; done
sips -s format pdf "$WORK/Familie.png" --out "$WORK/Vertrag.pdf" >/dev/null
sips -s format gif "$WORK/Geburtstag.png" --out "$WORK/Animation.gif" >/dev/null
(cd "$WORK" && zip -q -X Unterlagen.zip Notizen.txt Vertrag.pdf)

mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
hdiutil create -size 64m -fs "$FS" -volname DEMO -layout NONE -o "$OUT" >/dev/null
DEVICE="$(hdiutil attach "$OUT" -nobrowse | head -1 | awk '{print $1}')"
MOUNT="$(hdiutil info | awk -v d="$DEVICE" '$1==d {print $NF}' | head -1)"
MOUNT="/Volumes/DEMO"
mkdir -p "$MOUNT/Ferien 2024"
cp "$WORK"/*.jpg "$MOUNT/Ferien 2024/"
cp "$WORK"/*.png "$WORK"/*.pdf "$WORK"/*.gif "$WORK"/*.zip "$WORK"/*.txt "$MOUNT/"
sync
rm -rf "$MOUNT/Ferien 2024"/*.jpg "$MOUNT"/*.png "$MOUNT"/*.pdf "$MOUNT"/*.gif "$MOUNT"/*.zip "$MOUNT"/*.txt
sync
hdiutil detach "$DEVICE" >/dev/null
echo "$OUT"
