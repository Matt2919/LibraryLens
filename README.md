# LibraryLens

A macOS app that analyzes your Photos library: sizes, sync health, devices, and what never uploaded. It also has an **experimental (beta)** SD card importer.

The **Library analyzer is the stable, tested part.** The importer is a proof of concept: it imports in batches sized to your free disk space and waits for each batch to upload, but it is not reliable yet (see Status).

## What works and what is experimental

| Part | Status |
|---|---|
| **Library tab** (report, sync health, devices, makeup, never-uploaded list, thumbnails) | **Works well.** Read-only, tested against a real 100k-photo library. |
| **Photography tab** (lenses, settings, habits) | **Works.** Read-only, new. Settings are only as good as what each camera recorded. |
| **Ratings tab** (Photos' own quality scores) | **Works.** Read-only, new. Shown as Apple stores them; Apple doesn't document what they mean. |
| **Import tab** (SD card importer) | **Experimental (beta).** A proof of concept, not reliable yet. |

Why the importer is experimental:
- Duplicate detection can miss. Photos' own content fingerprint cannot be reproduced, so it matches on EXIF capture time, dimensions and file size. Close cases are marked *Uncertain* and are not imported.
- It has only been run end to end on a 5-photo import, not at scale.
- It cannot make an import use less disk. Photos decides when to free uploaded originals, and no API forces it. The importer only keeps batches inside your free space.

Use the Library tab freely. Check the importer's results in Photos before relying on it.

## What it does

**Library tab** (read-only)
- Photo/video counts, originals in iCloud vs on this Mac, free disk space (plain and including purgeable)
- Sync health: files uploading now, files that never uploaded, "Shared with You" copies, future-dated items
- Library package breakdown (thumbnails, search index, database, originals)
- Devices (by camera make/model, by count or storage), library makeup (Live Photos, RAW, screenshots, favorites, …), photos by year
- Per-photo thumbnails with *Open* (a copy) and *Show in Finder*

**Photography tab** (read-only)
- Most used lenses, and focal length, ISO, aperture and shutter speed distributions
- Calendar heatmap, hours, weekdays, longest streak and busiest day
- Cameras used over time
- Filter everything by camera and year

**Ratings tab** (read-only)
- The scores Photos stores for each picture: one overall aesthetic score and 21 detailed ones, under Apple's own names and with no interpretation added
- For any score: how your photos spread, averages by camera, lens, year, focal length, ISO, aperture and hour (groups under 100 photos with scores are left out), and the highest and lowest photos
- A list of photos with scores, highest or lowest first, 30 at a time
- Click a photo to see all its scores, or pick any picture from your Photos library (iCloud Photos included) to look up its scores and, if you want, its place in the list. Nothing is imported or changed
- Uses the same camera and year filter as the Photography tab

**Import tab (beta, experimental)**
- Scans a card's `DCIM`, groups RAW+JPEG pairs, and compares against the library (EXIF capture time + dimensions + size)
- Anything ambiguous is marked *Uncertain* instead of being skipped; a size-only match is never trusted
- Keeps its own ledger so photos you deleted on purpose are not re-imported
- Imports with PhotoKit in batches within `free space − reserve`, polls Photos' own upload flag, then continues
- Logs the lowest free space seen per batch (`~/Library/Application Support/LibraryLens/freespace-log.jsonl`)
- Never writes to or deletes anything on the card

## How it works

- `LibDB` reads `Photos.sqlite` **read-only**. An original file is a `ZINTERNALRESOURCE` row with `ZRECIPEID = 0`; "uploaded" is `ZREMOTEAVAILABILITY = 1`; "on disk" is `ZLOCALAVAILABILITY = 1`.
- These fields are undocumented. The app checks the schema at startup and refuses to run if it looks different.
- Ratings come from `ZASSET.ZOVERALLAESTHETICSCORE` and `ZCOMPUTEDASSETATTRIBUTES`. Photos stores exactly 0.5 with no detailed row (or all zeros) for a photo it has not analyzed, so those count as having no scores. An overall 0 with detailed scores is kept as a score.
- Apple doesn't document these scores. If the detailed columns are missing, only the ratings are affected.
- Importing goes through `PHAssetCreationRequest`; `ZUUID` equals the PhotoKit `localIdentifier` prefix, which links an import to its database rows.

## Status

- **Library analyzer: works well.** **Importer: beta.** Duplicate detection can miss, only a 5-photo import has been run end to end, and it cannot make an import use less disk.
- Library report, matcher and batch logging are tested against a real 100k-photo library.
- The matcher is tested with a fake card; the full throttled import loop has only been exercised on a 5-photo test import, not at scale.
- Open question: Photos decides when to evict uploaded originals, and there is no API to force it. The app can guarantee it never overfills the disk, but it cannot make an import use less space.

## Build

Requires macOS 14+, Xcode command line tools.

```bash
./build.sh            # builds build/LibraryLens.app
./build.sh --install  # also copies it to /Applications
```

Grant **Full Disk Access** (to read `Photos.sqlite`) and **Photos → Full Access** on first launch. Set `CODESIGN_ID` to choose a signing identity; with none, a stable identity keeps those grants across rebuilds.

Headless check: `LibraryLens --selftest [--root <fake card folder>]` prints a report.

## Safety

Reads the Photos database in read-only mode, never touches the card, and only writes through PhotoKit's public import API.

## License

MIT, see [LICENSE](LICENSE).
