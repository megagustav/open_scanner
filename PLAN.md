# open_scanner: plan

A small Mac app that scans photos on the Epson FastFoto FF-680W and adds them to Apple Photos. It replaces the Epson Software folder: no Epson driver, no FastFoto app, no Epson Scan 2.

## Goals

- **Add to Photos only.** The app asks for add-only Photos access, so it cannot read, change or delete anything already in the library.
- **True to the print.** 600 dpi, no auto-enhance, no red-eye fix, no sharpening, no contrast boost. Light edits are done in Photos afterwards.
- **Small files.** About 1 MB per photo, 3 MB at most.
- **Ready to use.** Straight, cropped, rotated the right way up, lines removed.
- **Metadata at import time.** Date (exact, month only, year only, or none), description, and the handwriting from the back. Anything missing or unsure is flagged before import.
- **Fast.** About 3 s per photo for both sides, plus about 0.5 s of processing (or 2–4 s with "Read backs" on).

## Non-goals

- 300 or 1200 dpi, quality presets, or any of FastFoto's enhancement options.
- Wi-Fi scanning. It needs Epson's closed network plugin, so the app is USB only.
- Editing or organising photos already in Photos.

## How it talks to the scanner

Tested and working: the app talks to the scanner directly over USB using ESCI/2, Epson's scanner command protocol, with no driver installed.

- Code: the `ES2Command` layer from **Epson Scan 2 for Linux 6.7.70.0**, built for macOS with a handful of patches, on top of **libusb**.
- Device: FF-680W = model `ES0170`, USB `04b8:016b`.
- **Licences:**
  - Epson's code is **LGPL-2.1-or-later**, and so is libusb. They stay replaceable libraries, and our changes to them are published (`Sources/ScannerCore/epson/CHANGES.md`).
  - open_scanner itself is open source under **GPL-3.0-or-later** (`LICENSE`).
- Required patches (all tested):
  - macOS build fixes: `TARGET_OS_EMBEDDED` checks, `semun`, pthread calls, `arc4random_buf`, and removing the IPC interface.
  - USB fixes:
    - On connect, clear halts, drain stale data and send `FIN` to end any session the scanner is still stuck in.
    - Read only whole USB packets (1024 bytes) and buffer the rest, otherwise reads stall for 20 s.
- The scanner's `ModelInfo` resources for ES0170 are bundled inside the app.

Why not Image Capture (Apple's scanner framework): Epson's driver applies a tone curve in software that clips the darkest ~15% of tones to pure black. That cost about 40% of the pixels in the test photo: the blue sweater came out black. Talking USB directly gives 0% clipped pixels.

### Scanner settings (fixed, not user options)

| Setting | Value |
|---|---|
| Resolution | 600 × 600 dpi |
| Colour | 24-bit RGB |
| Gamma | 1.8 (fixed curve in the scanner, no auto-exposure) |
| Output | JPEG, quality 100 (the scanner only outputs JPEG) |
| Duplex | On (both sides in one pass, same speed) |
| Auto crop, skew correction | On (done by the scanner) |
| Scanning mode | Normal (high-speed gave the same lines and quality) |

## Processing chain (per photo)

All steps have been tested on real scans; times are for one 15 × 10 cm photo on this Mac.

1. **Pick the photo side.** The scanner labels sides by feed direction, not content. The photo side is the one with more colour and detail; the back is mostly white or paper colour with ink.
2. **Remove scan lines.** The scanner adds faint horizontal lines about every 2.42 px. The app measures the exact spacing on each scan and removes just that frequency with a zero-phase vertical notch filter (Q = 3). This removes ~96% of the lines and keeps ~92% of fine detail, in 0.06 s. If no clear line pattern is found, the image is left untouched.
3. **Trim 1 mm per side.** Removes the 0.1–0.5 mm backdrop strip the scanner's crop leaves, plus worn corners.
4. **Rotate.** Apple's face detection (Vision) reports each face's tilt; the app rotates by the confidence-weighted average, snapped to 90°. 3/3 correct in tests, 0.2 s. No faces: leave as scanned and flag "check rotation".
5. **Read the back** (only with "Read backs" on):
   - Keep only dark ink, which removes the pale paper-brand logos (Agfa, Kodak…).
   - If no ink is left, the back is "blank" and is not flagged.
   - Otherwise run Vision text recognition (German, English, French) at several rotations, group similar readings, and take the best as a suggestion. Diagonal marker writing is only partly read ("te Maxime" for "Ste Maxime"), so **the suggestion always goes to review**, next to a picture of the back.
6. **Save once as HEIC**, quality 85 (about 1 MB, looks the same as the source at 200%). With "Lossless" on: keep the scanner's JPEG 100 unchanged except for orientation (about 7–8 MB). The line filter and trim are skipped in that mode.
7. **Add to Photos** with date, description and keywords (see below).

## Dates and metadata

| You know | Date saved | Keyword added |
|---|---|---|
| Exact day | That day, 12:00 | none |
| Month and year | 15th of the month, 12:00 | `date-approx`, `date-month` |
| Year only | 1 July, 12:00 | `date-approx`, `date-year` |
| Nothing | Scan date | `date-unknown`, flagged |

- Description = batch description + the back text (once confirmed in review).
- Keywords: `scanned`, plus the date keywords above, plus `back-unreadable` where it applies.
- **Captions and keywords go in the file (tested, milestone 1).** PhotoKit's add-only access has no API for captions or keywords, but Photos reads them from the HEIC on import. Written with ImageIO's IPTC dictionary (which ImageIO mirrors into XMP), Photos showed all of them, with German umlauts intact:
  - IPTC `Caption/Abstract` → caption
  - IPTC `Keywords` → keywords
  - IPTC `ObjectName` → title
  - EXIF `DateTimeOriginal` → date
- **Dates:** without `creationDate`, Photos used the file's EXIF date as local time (12:00 stayed 12:00). If `creationDate` is set, it wins, so it must be built in the local time zone: a UTC noon showed as 14:00. Simplest rule: write the EXIF date and don't set `creationDate`.
- Don't write partial dates into XMP (`photoshop:DateCreated = "1998-07"`): ImageIO turned it into a wrong EXIF date (1 July, 19:00). Partial dates are handled only by the date rules above.
- Photos access needs a real app bundle with `NSPhotoLibraryAddUsageDescription`. A bare command-line tool is refused without a prompt.
- Add-only access cannot create albums. Batches are grouped by keyword instead, e.g. `batch-2026-12-16-1`, or albums are left to the user.

## The app: OpenFF680W

Swift and SwiftUI, macOS 15 or later (with the newer look and features on macOS 26 and later), built into `dist/OpenFF680W.app` by `scripts/build-app.sh`. One window:

1. **Batch panel** (set before feeding):
   - Date: day / month / year fields, any can be left empty.
   - Description, optional keywords.
   - Toggle: **Read backs**.
   - Settings window: **Optimised** (HEIC, quality 80/90/100, default 90; switches for straightening, auto-rotate and line removal, all on) or **Raw** (the scanner's JPEG 100, untouched apart from metadata and a rotation tag).
   - Scanner status: connected, paper loaded, busy, jam.
2. **Scan.** Press Scan in the app (later: also the scanner's own button). The batch feeds through; thumbnails appear as each photo finishes.
3. **Review grid.** Each photo shows its flags:
   - check rotation (no faces found)
   - back text suggestion (editable, picture of the back beside it)
   - back unreadable
   - no date

   Rotate, edit, or remove a photo with one click each.
4. **Add to Photos.** Only on this button. Nothing is imported automatically, and a removed photo never leaves the app.

Scans are kept in a temporary folder until they are added, so a crash or closing the app doesn't lose a batch.

## Project layout

```
open_scanner/
  App/                SwiftUI app, review UI, Photos import
  Pipeline/           Swift: side detection, line filter, trim, rotate, back reading, HEIC
  Package.swift       Swift package; needs `brew install boost libusb` to build
  Sources/ScannerCore/          C interface (include/ScannerCore.h) over Epson's code
  Sources/ScannerCore/epson/    Epson ES2Command, LGPL-2.1+, patched (CHANGES.md)
  Sources/ScannerCore/thirdparty/  rapidjson (MIT), sha1
  Sources/Scanner/    Swift interface: FastFotoScanner, ScannedSide, ScannerError
  Sources/osscan/     command-line test tool: osscan status | osscan scan FOLDER
  Sources/Pipeline/   per-photo processing (Swift)
  Sources/ospipe/     command-line tool: run the processing on saved scans
  Sources/OpenFF680W/ the app (SwiftUI)
  App/Info.plist, scripts/build-app.sh   app bundle
  LICENSE             GPL-3.0-or-later
```

- `ScannerCore` exposes a small C API to Swift: `open`, `close`, `status`, `scan(settings, callback per image)`, `cancel`.
- libusb is bundled with the app. Homebrew is not needed on other Macs.
- The app is signed and notarised. No driver or system extension is needed: plain USB access from a normal app works.

## Milestones

1. ~~**Photos metadata check.**~~ Done: caption, keywords, title and date all come through from the file's IPTC/EXIF metadata with add-only access (see Dates and metadata).
2. ~~**ScannerCore.**~~ Done: Swift package with Epson's trimmed code, a C interface, the `Scanner` Swift module and the `osscan` tool. Tested on the FF-680W:
   - two photos, both sides, paired correctly (13 s)
   - empty feeder → "No photo in the feeder."
   - second program at the same time → "busy"
   - cancel mid-batch → clean stop, no partial files, scanner reopens at once, remaining photo stays in the feeder
   - scanner left mid-session by a crashed program → reopens normally

   Not tested yet: unplugging mid-scan, paper jam, double feed (mapped to messages, never triggered). The first photo of a batch takes ~10 s to arrive, later ones ~3 s each.
3. ~~**Pipeline.**~~ Done: `Pipeline` Swift module, `ospipe` tool and 15 tests with small fixtures cut from real scans (2.4 MB). On the two test photos: 0.3 s per photo, or 1.6 s with back reading; about 1.0–1.2 MB HEIC.
   - Line detection now averages 8 strips across the width: line-free scans score ~3–4, scans with lines 23–95, cut-off 10. Some prints show no lines at all (the door photo).
   - Lossless mode copies the scanner's JPEG without re-compressing; rotation is only an orientation tag.
   - Vision's text recognition needs about a minute of one-time setup per newly installed program. The app should warm it up in the background at launch.
4. ~~**App.**~~ Done: OpenFF680W scans, processes, shows flags and the review panel (back picture, editable back text, per-photo date, preview of caption and keywords), removes and rotates photos in the review, adds them to Photos, and brings back unsaved scans after a restart.
5. **Polish** (open). Scanner button support, remembering the last batch settings, app icon, notarised build.

## Test results

All fine in use on the scanner, over more than 1,000 photos scanned with the app:

- **Crooked photos:** skew correction and the 1 mm trim give clean corners.
- **Bright photos:** no clipped highlights so far.
- **Print sizes:** panoramas and very small photos both work.
- **Glossy and matte prints:** both scan well.
- **Handwriting:** hit or miss, but acceptable; the back text stays editable in the review.
- **Rotation:** photos with no faces, and group photos, often come out upside down. Feeding them the right way up
  avoids it.
