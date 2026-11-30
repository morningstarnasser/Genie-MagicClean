<p align="center"><img src="docs/icon.png" width="128" alt=""></p>

# Genie MagicClean

A native macOS app for getting deleted files back from USB sticks, SD cards, external
drives and disk images. It also makes byte-for-byte backups, frees up disk space, checks
drive health and speed, and formats or securely erases external drives.

The interface is in German. Written in Swift and SwiftUI, with no third-party dependencies.

![Scan results with dates, categories and file details](docs/results.png)

## What it does

| Area | What happens |
| --- | --- |
| **Datenrettung** | Quick scan reads deleted directory entries on FAT12/16/32 and exFAT and keeps the original names, folders and timestamps. Deep scan also searches for file signatures, either in free space only or in every sector, so it finds files after a format too. |
| **Backup** | Copies a drive sector by sector into an image file. Unreadable blocks are written as zeros and counted, so a failing drive still yields an image you can scan instead of the drive. |
| **Aufräumen** | Lists caches, logs, Xcode build data, large files and exact duplicates. Chosen items go to the Trash, nothing is deleted outright. |
| **Zustand & Tempo** | Shows S.M.A.R.T. status and drive facts, and measures sequential read and write speed with a temporary file that bypasses the system cache. |
| **Formatieren & Löschen** | Formats or overwrites external drives and disk images. Internal drives are locked. |

### Results while the scan runs

Found files appear in the list as soon as they are found. They can be searched, filtered,
previewed and ticked while the scan continues. Stopping a scan keeps everything found so far.

Highlighting a file shows it in the inspector: the picture, the document, or the video with
playback controls. Large files are fetched on request, because copying them off a slow card
takes a while.

Where a directory entry survived, the original folder structure is shown as a tree next to
the list. Picking a folder narrows the list to it.

### Recovered files are sorted and documented

Each found file carries whatever can still be learned about it: creation and modification
time from the file system, and from the file itself the capture date, camera, pixel size
and GPS position (EXIF), PDF title and creation date, and audio or video duration.

Restoring sorts files into `Kategorie/Jahr/Jahr-Monat/`, for example
`Bilder/2019/2019-07/Strand.png`, and gives every file its original dates back. A CSV and an
HTML report next to the files list all of the above plus a SHA-256 checksum per file.

![Restore summary](docs/finished.png)

### How long a deep scan takes

A deep scan is limited by how fast the card or drive can be read, not by the Mac. Two things
keep the amount of reading down:

- **Free space only** (the default) reads just the clusters the file system marks as free.
  Deleted files live there. On a card that is nearly full this is a small fraction of the
  card. Choose **whole drive** after a format or when the file system is damaged.
- Each sector is read from the device once. Candidates are parsed from memory.

While scanning, the app shows read speed and the time remaining. A slow card reader (USB 2.0)
or a worn or counterfeit card shows up there as a low rate.

### Formats the deep scan recognises

JPEG, PNG, GIF, BMP, HEIC/AVIF, WebP, PDF, ZIP, DOCX, XLSX, PPTX, EPUB, ODT, MP4, MOV, M4V,
M4A, 3GP, WAV, AVI and MP3 (with an ID3v2 tag). A file counts as found only when its
structure parses cleanly from start to end, which keeps false positives out.

## What it cannot do

- **Internal Apple SSDs.** macOS releases deleted blocks immediately (TRIM) and the drive is
  encrypted. After a delete there is usually nothing left to find. No tool changes that, and
  the app says so instead of showing made-up results.
- **Fragmented files.** The deep scan assumes a file's data is contiguous. Fragmented files
  come back incomplete.
- **Short FAT names.** Deleting a file with an 8.3 name overwrites its first character on
  disk. It is shown as `_`, for example `_oto.jpg`.
- **APFS, HFS+ and NTFS directory entries** are not parsed. Files on those volumes are found
  by signature only, without names.
- **Secure erase on flash media** cannot be guaranteed to reach every cell, because of wear
  levelling.

## Failing drives

Drives that need recovery are often the ones that misbehave. A read from failing flash can
block for minutes without an error, and a process blocked there cannot be interrupted or
quit. So the app never reads a device itself: a helper process does, and the app waits on a
socket. The scan can sit out a long pause, shows when the drive has gone silent, can be
stopped at any moment, and keeps what it found if the drive fails or is pulled.

The command-line tool `genie-scan` runs the same engine and prints timings:

```sh
cd Packages/GenieMagicCleanCore && swift run -c release genie-scan disk4 --quick
```

## Safety

Reading is always read-only. To read a physical drive, the app asks macOS for a read-only
file descriptor through the system helper `authopen`, which shows the administrator password
prompt. The app never runs as root and never gets write access to a raw device.

Everything that destroys data goes through one type, `SafetyPolicy`. A drive can be
formatted or erased only if all of this holds:

- it is external, removable media (a card in the built-in reader counts), or a disk image
- none of its volumes is mounted outside `/Volumes`
- it is writable
- you typed its name
- right before acting, the device behind the identifier is still the same one

Recovered files are refused if the destination is on the drive being scanned.

![Typed confirmation before formatting](docs/confirm.png)

## Build

Requires macOS 14 or later, Xcode with Swift 6.2 or later, and
[XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
scripts/release.sh            # build into build/release/, signed ad hoc
scripts/release.sh --install  # also copy to /Applications
```

Set `GENIE_MAGICCLEAN_SIGN_IDENTITY` to a Developer ID identity, or its SHA-1 fingerprint, to
sign for distribution. The app is not sandboxed, because it reads raw devices.

To try it without a real drive, create an image that holds deleted files and open it with
"Disk-Image öffnen":

```sh
scripts/make-demo-image.sh
```

## Tests

No test touches a real drive. Each one creates its own disk image with `hdiutil`, works on
it, and removes it again.

```sh
cd Packages/GenieMagicCleanCore && swift test   # engine: unit and end-to-end
scripts/e2e.sh                             # the built app, through its window
```

The end-to-end run gives the app under test its own bundle identifier, so it never quits a
copy of the app that is in use.

`swift test` writes real files to FAT32 and exFAT images, deletes them, recovers them from
the raw image and compares SHA-256 checksums with the originals. It also formats and
securely erases an image and reads the result back.

`scripts/e2e.sh` drives the app with XCUITest: scan, select, restore, then checks on disk
that every file is byte-identical, sits in the right category and date folder, has its
original date, and appears in both reports. It also formats an attached image through the
interface and asks `diskutil` what is on it afterwards.

## Layout

```
App/                      SwiftUI app, one folder per area
Packages/GenieMagicCleanCore/  engine without UI: drives, safety, recovery, imaging, cleanup, tools
UITests/                  XCUITest
scripts/                  release, end-to-end run, demo image, icon
```

## License

MIT, see [LICENSE](LICENSE).
