#!/bin/bash
# End-to-end test of the built app.
#
#   arrange  build throwaway disk images holding deleted files (never a real drive)
#   act      drive the app through its window with XCUITest
#   assert   restored files match the originals; the formatted image reads back as formatted
#   cleanup  detach and delete everything, then prove nothing is left behind
#
# The app under test gets its own bundle identifier, so a run never quits a copy of the app
# that someone is using.
#
# The XCUITest runner is sandboxed and cannot call hdiutil or diskutil, so this script does
# the disk work around it and hands the test a manifest.
set -euo pipefail
cd "$(dirname "$0")/.."

WORK="$(mktemp -d /private/tmp/genie-magicclean-e2e.XXXXXX)"
BLANK_DEVICE=""
cleanup() {
  [ -n "$BLANK_DEVICE" ] && hdiutil detach "$BLANK_DEVICE" -force >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

echo "==> Arrange: fixtures in $WORK"
mkdir -p "$WORK/originals" "$WORK/restored"
python3 - "$WORK/originals" <<'PY'
import struct, sys, zlib
out = sys.argv[1]
def png(width, height, seed):
    rows = b"".join(b"\x00" + bytes((x * seed + y * 7) % 256 for x in range(width * 3)) for y in range(height))
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))
for index, name in enumerate(["Strand", "Familie", "berge-quelle", "hochzeit-quelle"]):
    open(f"{out}/{name}.png", "wb").write(png(560, 380, 3 + index * 2))
open(f"{out}/Notizen.txt", "w").write("Einkaufsliste: Brot, Milch, Kaffee.\n" * 300)
PY
sips -s format jpeg "$WORK/originals/berge-quelle.png" --out "$WORK/originals/Berge.jpg" >/dev/null
sips -s format jpeg "$WORK/originals/hochzeit-quelle.png" --out "$WORK/originals/Hochzeit.jpg" >/dev/null
rm "$WORK"/originals/*-quelle.png
swift scripts/make-video.swift "$WORK/originals/Clip.mp4"
# Two files carry old dates, to prove that dates survive deletion and drive the sorting.
touch -t 201907141030.00 "$WORK/originals/Strand.png"
touch -t 202112241815.00 "$WORK/originals/Berge.jpg"

# An exFAT image whose files were written and then deleted.
hdiutil create -size 48m -fs ExFAT -volname MCE2E -layout NONE -o "$WORK/deleted.dmg" >/dev/null
DEVICE="$(hdiutil attach "$WORK/deleted.dmg" -nobrowse | head -1 | awk '{print $1}')"
# One file lives in a folder, to prove the original folder structure is shown.
mkdir /Volumes/MCE2E/Ferien
cp -p "$WORK"/originals/Berge.jpg /Volumes/MCE2E/Ferien/
cp -p "$WORK"/originals/[!B]* /Volumes/MCE2E/
sync
rm /Volumes/MCE2E/Ferien/*.jpg /Volumes/MCE2E/*.png /Volumes/MCE2E/*.jpg /Volumes/MCE2E/*.txt /Volumes/MCE2E/*.mp4
sync
hdiutil detach "$DEVICE" >/dev/null

# A blank FAT32 image, attached, for the formatting test.
BLANK_NAME="MCBLANK"
hdiutil create -size 48m -fs "MS-DOS FAT32" -volname "$BLANK_NAME" -layout NONE -o "$WORK/blank.dmg" >/dev/null
BLANK_DEVICE="$(hdiutil attach "$WORK/blank.dmg" -nobrowse | head -1 | awk '{print $1}')"
BLANK_ID="${BLANK_DEVICE#/dev/}"

INTERNAL_ID="$(diskutil info -plist / | plutil -extract ParentWholeDisk raw - 2>/dev/null || true)"
# The startup volume sits in an APFS container; resolve it to the physical disk.
PHYSICAL="$(diskutil info -plist "$INTERNAL_ID" | plutil -extract APFSPhysicalStores.0.APFSPhysicalStore raw - 2>/dev/null || true)"
[ -n "$PHYSICAL" ] && INTERNAL_ID="$(echo "$PHYSICAL" | sed -E 's/s[0-9]+$//')"

python3 - "$WORK" "$BLANK_ID" "$BLANK_NAME" "$INTERNAL_ID" <<'PY'
import hashlib, json, os, sys, time
work, blank_id, blank_name, internal_id = sys.argv[1:5]
kinds = {"png": "Bilder", "jpg": "Bilder", "txt": "Dokumente", "mp4": "Videos"}
deleted, paths, stamps = {}, {}, {}
for name in sorted(os.listdir(f"{work}/originals")):
    source = f"{work}/originals/{name}"
    deleted[name] = hashlib.sha256(open(source, "rb").read()).hexdigest()
    modified = time.localtime(os.path.getmtime(source))
    # Restored files are sorted as Kategorie/Jahr/Jahr-Monat/Datei.
    paths[name] = f"{kinds[name.split('.')[-1]]}/{modified.tm_year:04d}/{modified.tm_year:04d}-{modified.tm_mon:02d}/{name}"
    stamps[name] = time.strftime("%Y-%m-%d %H:%M", modified)
json.dump({"image": f"{work}/deleted.dmg", "output": f"{work}/restored", "deleted": deleted,
           "paths": paths, "stamps": stamps,
           "blankDevice": blank_id, "blankName": blank_name, "internalDrive": internal_id},
          open(f"{work}/manifest.json", "w"), indent=2)
PY
echo "    image with ${BLANK_ID} blank, internal drive ${INTERNAL_ID}"

echo "==> Act: XCUITest"
command -v xcodegen >/dev/null || { echo "xcodegen missing: brew install xcodegen"; exit 1; }
xcodegen generate >/dev/null
# Build products go outside the project. The project may live in Desktop or Documents, and
# macOS then asks whether the test runner may read that folder, which stalls an unattended run.
BUILD="${GENIE_E2E_BUILD_DIR:-$HOME/Library/Caches/GenieMagicClean-e2e}"
mkdir -p "$BUILD"
rm -rf "$BUILD/e2e.xcresult"
set +e
TEST_RUNNER_MC_MANIFEST="$WORK/manifest.json" xcodebuild \
  -project GenieMagicClean.xcodeproj -scheme GenieMagicClean -derivedDataPath "$BUILD" \
  -resultBundlePath "$BUILD/e2e.xcresult" \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 180 \
  APP_BUNDLE_ID=io.github.morningstarnasser.genie-magicclean.e2e test \
  > "$WORK/xcodebuild.log" 2>&1
STATUS=$?
set -e
grep -E "Test Case .*(passed|failed)|error:|Executed [0-9]+ tests" "$WORK/xcodebuild.log" | sort -u || true
[ $STATUS -eq 0 ] || { echo "UI tests FAILED (log: $BUILD/e2e-last.log, recording: $BUILD/e2e.xcresult)"; cp "$WORK/xcodebuild.log" "$BUILD/e2e-last.log"; exit 1; }

echo "==> Assert: durable state"
FAILED=0
python3 - "$WORK" <<'PY' || FAILED=1
import hashlib, json, os, sys, time
work = sys.argv[1]
manifest = json.load(open(f"{work}/manifest.json"))
report = open(f"{work}/restored/Genie-MagicClean-Bericht.csv", encoding="utf-8-sig").read()
html = open(f"{work}/restored/Genie-MagicClean-Bericht.html", encoding="utf-8").read()
failed = False
for name, expected in manifest["deleted"].items():
    path = f"{work}/restored/{manifest['paths'][name]}"
    problems = []
    if not os.path.exists(path):
        problems.append("not at " + manifest["paths"][name])
    else:
        if hashlib.sha256(open(path, "rb").read()).hexdigest() != expected:
            problems.append("content differs")
        stamp = time.strftime("%Y-%m-%d %H:%M", time.localtime(os.path.getmtime(path)))
        if stamp != manifest["stamps"][name]:
            problems.append(f"date {stamp}, expected {manifest['stamps'][name]}")
    if expected not in report or name not in report:
        problems.append("missing from CSV report")
    if expected not in html:
        problems.append("missing from HTML report")
    if problems:
        failed = True
        print(f"    FAIL {name}: {'; '.join(problems)}")
    else:
        print(f"    ok   {manifest['paths'][name]}  identical, dated {manifest['stamps'][name]}, in both reports")
sys.exit(1 if failed else 0)
PY
VOLUME="$(diskutil info -plist "${BLANK_ID}s1" 2>/dev/null | plutil -extract VolumeName raw - 2>/dev/null || true)"
FILESYSTEM="$(diskutil info -plist "${BLANK_ID}s1" 2>/dev/null | plutil -extract FilesystemName raw - 2>/dev/null || true)"
if [ "$VOLUME" = "UNBENANNT" ] && [ "$FILESYSTEM" = "ExFAT" ]; then
  echo "    ok   ${BLANK_ID} reads back as $FILESYSTEM \"$VOLUME\""
else
  echo "    FAIL format read-back: \"$VOLUME\" / \"$FILESYSTEM\""; FAILED=1
fi

echo "==> Cleanup"
hdiutil detach "$BLANK_DEVICE" -force >/dev/null 2>&1 || true
BLANK_DEVICE=""
rm -rf "$WORK"
LEFT="$(hdiutil info | grep -c "genie-magicclean-e2e" || true)"
[ "$LEFT" = "0" ] && [ ! -e "$WORK" ] && echo "    ok   no images attached, work folder removed" || { echo "    FAIL leftovers"; FAILED=1; }

[ $FAILED -eq 0 ] && echo "E2E PASSED" || { echo "E2E FAILED"; exit 1; }
