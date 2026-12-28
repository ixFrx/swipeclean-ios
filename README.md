# SwipeClean v3

A native, dark-mode-first iOS photo, video, and file cleaning app built with **SwiftUI**, **PhotoKit**, **AVKit**, **AVFoundation**, **Vision**, **QuickLook**, **MapKit**, and **CoreLocation** (iOS 17.0+, Swift 5.9+, zero third-party Swift package dependencies).

## What's New in v3

- **Stable Locked Shuffle & Opt-In Duplicates:** Shuffle mode locks its shuffled `[Int]` order and current card on screen (immune to iCloud download notifications and cache updates) until you explicitly swipe or tap Re-Shuffle. Vision Duplicate scans start with 0 pre-selected items, per-cluster **Select Duplicates** toggles, and optional toolbar bulk actions.
- **Persistent Sticky Video Audio + Settings Sheet:** Videos default to **Unmuted** (`AVAudioSession.Category.playback`), stay synced across cards when you toggle Mute/Unmute, and include a Home Settings sheet for default audio and local cache clearing.
- **Unmistakable Shrink Button + Single-Pass Trim & 60fps Shrink:** Prominent 46pt+ **Shrink Video** button right in the primary action controls on video cards, plus an interactive filmstrip **Trim Range Bar** with preview playback that trims, resizes, and HEVC-encodes in a single `AVAssetReader` + `AVAssetWriter` pass (`startSession(atSourceTime: firstVideoSamplePTS)`) with zero black lead-in and exact native FPS preservation.
- **Batch 60fps Smart-Cap Video Shrink:** Multi-select queue sorted Largest First with **Select All 4K** / **Top 10 Largest** helpers and strict no-upscale Smart Cap presets (**Max 2K**, **Max 1080p**, **Max 720p**), 5% skip-if-optimal protection, screen-awake guard, sequential processing, and safe queueing of originals into Trash Queue.
- **5 Smart Snipers Hooked Directly into the Full 120Hz Swipe Deck:**
  - **Apps & Albums:** Categorizes WhatsApp, Snapchat, Instagram, Telegram, TikTok, CapCut, and more separately from custom albums.
  - **Saved / No-GPS Junk:** Off-main-thread `location == nil` filter with `All No-GPS`, `Exclude Screenshots`, and `Videos Only` chips.
  - **Heavy Days:** Ranks camera-spam days (≥5 items) by item count or size with 3-photo preview strips.
  - **Places:** Rate-limit-safe ~0.05° spatial clustering + cached reverse geocoding (`Documents/places_cache.json`, using iOS 26 `MKReverseGeocodingRequest` with `CLGeocoder` fallback on iOS 17–18).
  - **Space Hogs Hub:** Native smart albums for **Screen Recordings**, **RAW / ProRAW**, and **Slo-Mo Videos**.
- **100% Upgrade Safe:** `Documents/swipeclean_state.json` and `Documents/file_size_cache.json` remain strictly backward-compatible with v1 and v2 via `decodeIfPresent`.

## Building an Unsigned `.ipa` from Windows (GitHub Actions)

The GitHub Actions workflow ([.github/workflows/build-ipa.yml](.github/workflows/build-ipa.yml)) compiles on `macos-26` via XcodeGen (`project.yml`) and uploads `SwipeClean-unsigned.ipa` as a downloadable artifact on every push to `main`.
