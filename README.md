# SwipeClean

A native, dark-mode-first iOS photo and video cleaning app built with **SwiftUI**, **PhotoKit**, and **AVKit** (iOS 17.0+, Swift 5.9+, zero third-party Swift package dependencies).

## Key Features

- **4 Dedicated Swipe Sections:** **All Media**, **Videos**, **Photos** (excluding screenshots), and **Screenshots** (`smartAlbumScreenshots` with `.photoScreenshot` fallback), each showing live counts, reviewed progress, **Newest / Oldest** sort toggling, and progress reset.
- **120Hz ProMotion Performance & Pixel-Sharp Rendering:** Lazy `PHFetchResult<PHAsset>` indexing (never loads the whole library into memory), a 6–8 asset `PHCachingImageManager` sliding preheat window, pixel-exact (`size * displayScale`) `.opportunistic` + `.exact` + iCloud-enabled decoding, full-clarity `.fit` OLED canvas with pinch & double-tap zoom, and a pre-rendered 3-card `ZStack` deck with `UIImpactFeedbackGenerator` threshold haptics.
- **Inline Video Auto-Play:** Auto-plays muted via `AVPlayerLayer` with tap-to-unmute, playback progress bar, and immediate pause/release on swipe or view disappear.
- **Safe Batch Deletion & Persistent Resume:** Swiping left queues items locally without popups. Open **Trash Queue** to restore accidental swipes or delete everything in a single native `PHPhotoLibrary` batch request (moving items to iOS **Recently Deleted**). Session **Undo** and JSON progress persistence let you resume anywhere.

## Building an Unsigned `.ipa` from Windows (GitHub Actions)

This repository uses **XcodeGen** (`project.yml`) and a GitHub Actions workflow (`.github/workflows/build-ipa.yml`) running on `macos-15`, so you do not need a Mac.

### 1. Push to GitHub

From PowerShell inside the `SwipeClean` folder:

```powershell
git init -b main
git add .
git commit -m "Initial SwipeClean iOS app"
git remote add origin https://github.com/<your-username>/<your-repo>.git
git push -u origin main
```

### 2. Download `SwipeClean-unsigned.ipa`

1. Open your repository on GitHub and click the **Actions** tab.
2. Select the **Build Unsigned iOS IPA** workflow run (it starts automatically on every push to `main`, or trigger it manually via **Run workflow**).
3. Wait for the `macos-15` job to complete (~2–4 minutes).
4. Scroll down to **Artifacts** and download **SwipeClean-unsigned**, then extract `SwipeClean-unsigned.ipa`.

### 3. Sideloading onto iPhone

Sign and install `SwipeClean-unsigned.ipa` onto your iPhone using your preferred sideloading tool (such as **AltStore**, **SideStore**, **Sideloadly**, or a personal Apple Developer signing workflow).

> **Note:** Deleting photos in SwipeClean moves them to the **Recently Deleted** album in Apple Photos (retained for 30 days by iOS). Empty **Recently Deleted** in Apple Photos to reclaim device storage immediately.
