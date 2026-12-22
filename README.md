# OpenFF680W

A small Mac app that scans photos on the Epson FastFoto FF-680W and adds them to Apple Photos. It needs no Epson
driver, FastFoto app or Epson Scan 2: it talks to the scanner over USB itself.

- **Add-only Photos access.** The app can add photos, but it can't see, change or delete anything already in your
  library.
- **True to the print.** 600 dpi, with no enhancement, sharpening or red-eye fix.
- **Ready to use.** Each photo is straightened, cropped, turned upright and cleaned of scan lines, with its date,
  caption and keywords already set.

Requires macOS 15 (Sequoia) or later on Apple silicon, and the scanner connected by USB. Wi-Fi isn't supported.

## Using the app

1. **Set up the next scan** in the left panel. Everything here applies to every photo in the batch, and any field
   can be left empty:
   - **Date and Time:** day, month and year can each be left out (for example, just a year).
   - **Location:** search for a place.
   - **Caption** and **Keywords.** Every photo is also tagged `scanned`, and photos without a full date are tagged
     `date-unknown` or `date-approx`.
2. **Scan** (⌘N). Put the photos in the feeder and press Scan. Thumbnails appear as each photo finishes.
3. **Review.** Select a photo to see its details on the right: its date, caption and keywords, and a picture of
   its back. Rotate or remove photos, and fix anything flagged.
4. **Add to Photos** (⌘↩). Nothing is added until you press this. The first time, macOS asks for permission to add
   photos.

Scans are kept until they are added, so quitting the app or a crash doesn't lose a batch.

## Settings (⌘,)

Choose one of two outputs:

- **Optimised Output** (the default): HEIC files.
  - **Quality:** 80% (about 1 MB per photo), 90% (about 2–2.5 MB, the default) or 100% (about 9–10 MB).
  - **Straighten crooked photos:** the scanner straightens and crops each photo; the edges of a crooked photo may
    be cut slightly.
  - **Turn photos upright:** uses the faces in the photo.
  - **Remove scan lines:** takes out thin lines caused by dust on the scanner glass.
- **Raw Output:** the scanner's own JPEG at quality 100, about 7–8 MB per photo. Nothing is straightened,
  filtered or re-compressed.

**Autodetect Metadata** (off by default): reads each photo's date from the front or back of the print, and adds
the writing on the back to its caption. While it's on, "Auto" shows next to Date and Time and Caption in the left
panel. A date you type takes precedence over one read from a photo.

Settings apply to the next scan.

## Building

You need the Xcode Command Line Tools (or Xcode) and [Homebrew](https://brew.sh).

```bash
brew install boost libusb
```

Optional, once per Mac: create a local signing certificate, so macOS remembers the app's Photos permission
between builds. Without it, the app is signed ad hoc and asks again after every build.

```bash
scripts/make-signing-identity.sh
```

Build the app:

```bash
scripts/build-app.sh
```

The app is written to `dist/OpenFF680W.app`. libusb is copied into the app, so it runs on Macs without Homebrew.

Building with the macOS 26 SDK (Xcode 26 or later) adds the newer macOS look, dragging several photos at once, and
proofreading of the writing on the back with Apple Intelligence. With an older SDK, the app builds without them and
works the same otherwise.

Other targets in the package: `osscan` (`osscan status`, `osscan scan FOLDER`) tests the scanner from the command
line, and `ospipe` runs the photo processing on saved scans. Run the tests with `swift test`.

## License

GPL-3.0-or-later (see `LICENSE`). The scanner code is Epson's ES2Command under LGPL-2.1-or-later, patched for macOS
(see `Sources/ScannerCore/epson/CHANGES.md`).
