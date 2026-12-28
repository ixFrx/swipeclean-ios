# SwipeClean v4

A native, dark-mode-first iOS photo, video, ProRAW, and file cleaning app built with **SwiftUI**, **PhotoKit**, **AVKit**, **AVFoundation**, **ImageIO**, **CoreImage**, **Vision**, **QuickLook**, **MapKit**, **CoreLocation**, **BackgroundTasks**, and **UserNotifications** (iOS 17.0+, Swift 5.9+, zero third-party Swift package dependencies).

## What's New in v4

- **Accurate Net Storage Freed (Zero Double-Counting) & Stats Reset:** Separates `deletedBytes` from `compressionSavedBytes` and tracks `shrunkOriginalAssetIDs` so deleting a shrunk original from Trash Queue never double-counts storage reclaimed. Shows **`X.XX GB Freed`** with **`Y.YY GB deleted • Z.ZZ GB shrunk • N items cleaned`** on Home and adds a **Reset Storage Stats** option in Settings.
- **Photo & ProRAW Hardware HEIC Compressor:** Fast `ImageIO` + `CIRAWFilter` Display-P3 HEIC compression with 3 strict no-upscale Smart Cap presets (**Visual Match**, **Balanced 12 MP**, **Space Saver 2.5K**), fast pre-encode skip for already-lean HEICs, 10% minimum savings guard, Live Photo safety protection, and a prominent **Shrink** button on photo & ProRAW swipe cards.
- **Album & Metadata Preservation:** Every shrunk photo or video atomically preserves `creationDate`, `location`, `isFavorite`, and membership in all user-modifiable albums containing the original asset.
- **Unified Mass Batch Media Shrink (Videos, Photos & RAW, Per-Album Mixed Media):**
  - Quick-select chips (**Top 10**, **Top 50**, **Top 100**, **Top 500**, **All**, **Custom…**) sorted Largest First.
  - Per-album mass shrink right from **Apps & Albums** (trailing action button, context menu, and album deck toolbar) with **All Media / Photos / Videos** filters, plus a 1-tap **Batch Shrink All RAW** CTA inside **Space Hogs**.
  - Background keep-alive (`.mixWithOthers` silent audio + best-effort iOS 26 `BGContinuedProcessingTask`), persisted auto-resuming queue (`Documents/batch_shrink_queue.json`), completion/pause notifications, and OLED Blackout Mode.
- **SweepBot Cleanup Visuals:** Pure-SwiftUI 120Hz `Canvas` OLED Robo-Sweeper mascot with active vacuuming shards during Trash deletion, victory confetti + rolling numeric reclaimed counter + 3-tap celebratory haptics, mini active avatar in Batch Runner, and Reduce Motion support.
- **100% Upgrade Safe:** `Documents/swipeclean_state.json`, `Documents/file_size_cache.json`, `Documents/places_cache.json`, and `Documents/batch_shrink_queue.json` remain strictly backward-compatible via `decodeIfPresent`.

## Building an Unsigned `.ipa` from Windows (GitHub Actions)

The GitHub Actions workflow ([.github/workflows/build-ipa.yml](.github/workflows/build-ipa.yml)) compiles on `macos-26-intel` via XcodeGen (`project.yml`) and uploads `SwipeClean-unsigned.ipa` as a downloadable artifact on every push to `main`.
