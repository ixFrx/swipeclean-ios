# SwipeClean v2

A native, dark-mode-first iOS photo, video, and file cleaning app built with **SwiftUI**, **PhotoKit**, **AVFoundation**, **Vision**, and **QuickLook** (iOS 17.0+, Swift 5.9+, zero third-party Swift package dependencies).

## What's New in v2

- **Exact File Size Display & Persistent Size Cache:** Every swipe card displays its exact file size (`5.2 MB`, `1.24 GB`) or a clean `iCloud` badge for un-downloaded iCloud stubs, backed by `Documents/file_size_cache.json`.
- **5 Sort Modes & Lag-Free Shuffle:** Every section supports **Newest First**, **Oldest First**, **Largest First**, **Smallest First** (with cancellable background size scanning), and **Randomize (Shuffle)** with one-tap **Re-Shuffle** using lightweight integer index shuffling.
- **Live Storage Reclaimed Counter:** Displays live queued size (`14 • 1.84 GB`) on the Trash button and Trash Review sheet, plus a persistent **Total Storage Freed** hero card on the Home screen.
- **True 60fps-Preserving HEVC Video Compressor:** Hardware-accelerated `AVAssetReader` + `AVAssetWriter` HEVC transcoder (`2K 1440p`, `1080p`, `720p`) that preserves exact source frame rates (60fps stays 60fps) and orientation (`preferredTransform`), compares before/after savings, preserves original capture date & location, and safely queues the original for Trash review.
- **Time-Machine Jump Scrubber:** Jump directly to `All Time`, `This Month`, `On This Day`, `Throwback (3+ yrs)`, or any expandable **Year → Month** tile with live reviewed progress bars—composing seamlessly with all 5 sort modes.
- **Power Tools (Loaded Lazily):**
  - **Apple Vision Near-Duplicate Finder:** On-device `VNGenerateImageFeaturePrintRequest` (Revision 2) + Core Image sharpness scoring to rank the **Best Shot** per cluster across bounded scopes.
  - **Files Cleaner:** Bookmark **Downloads**, **On My iPhone**, or **iCloud Drive** folders via `UIDocumentPickerViewController`, inspect with native `QLThumbnailGenerator` & `QLPreviewController`, and clean in **Swipe Deck** or **Quick List** mode.
- **100% v1 Upgrade Safe:** `PersistenceStore` decodes all v2 fields with `decodeIfPresent` defaults so upgrading over v1 preserves existing reviewed progress and Trash Queue items.

## Building an Unsigned `.ipa` from Windows (GitHub Actions)

1. Push to `main` (or trigger **Run workflow** in the **Actions** tab).
2. Wait for the `macos-15` workflow (`HOMEBREW_NO_AUTO_UPDATE=1` optimized) to finish.
3. Download the **SwipeClean-unsigned** artifact and extract `SwipeClean-unsigned.ipa`.
