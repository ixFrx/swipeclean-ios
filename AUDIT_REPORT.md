# SwipeClean Full Codebase Logic Audit Report

**Audit Baseline:** `backup-pre-audit` (`f0898ac`)  
**Scope:** Line-by-line adversarial audit of all 57 Swift files in `Sources/` targeting iOS 17.0+, Swift 5.9+, Xcode 26 / iOS 26 SDK, zero third-party packages, and 100% backward compatibility with existing JSON files in `Documents/`.

---

## Part 1: Confirmed Bugs Fixed

### Bug A — Multi-Resource Savings Mismatch (`"Output (1.3 MB) stayed within 8% of 6.2 MB"`)
- **Files:** `Sources/Compression/PhotoCompressorService.swift`, `Sources/Compression/VideoCompressorService.swift`, `Sources/Compression/CompressionPlanner.swift`, `Sources/Deck/TrimAndShrinkView.swift`
- **Root Cause:**
  - On edited / multi-resource photos (e.g., `.photo` + `.fullSizePhoto` + `.adjustmentData` totaling `6.2 MB`, while rendered `imageData.count` was `1.35 MB`), `PhotoCompressorService.compressAndSave` checked the 8% threshold against `max(actualStillBytes, specs.stillResourceBytes)` (`1.35 MB`) while returning `originalBytes: assetOriginalBytes` (`6.2 MB`) and `attemptedBytes: compressedBytes` (`1.3 MB`).
  - `encodeDataToHEICAdaptive` also computed Pass-1 savings against `imageData.count` (`1.35 MB`) instead of `reclaimableOriginalBytes` (`6.2 MB`), unnecessarily degrading quality on Passes 2 & 3 even though Pass 1 already saved 79% (`4.9 MB`).
  - Pre-download / post-fetch lean checks in `PhotoCompressorService` and `CompressionPlanner.planPhoto` checked `stillResourceBytes <= leanThreshold` instead of total reclaimable bytes, falsely pre-skipping edited multi-resource photos.
  - `VideoCompressorService.executeCompression` omitted `LibraryIndexEngine.computeAssetByteSize(phAsset)` whenever `knownOriginalBytes == 0 && actualAVFileBytes > 0`, missing multi-resource video bloat (`.video` + `.fullSizeVideo` + `.adjustmentData`).
- **Fix:**
  - Unified a single ground-truth `reclaimableOriginalBytes` denominator across pre-encode checks, adaptive quality step-down (`>= 12%` Pass-1 savings accepts Pass 1 immediately with zero quality degradation), minimum savings guards (`>= 8%` photos, `>= 5%` videos), `netSavedBytes`, diagnostics logs, and UI strings.
  - Added `CompressionPlanner.meetsMinimumSavings(reclaimableOriginalBytes:outputBytes:minFraction:)` and enforced it across both services and `TrimAndShrinkView` (`PhotoCompressSheet.skippedBox` & `VideoCompressSheet.skippedView`), making it structurally impossible to report `"Output (X) stayed within N% of Y"` unless `Double(Y - X) / Double(Y) < N%` is literally true.
  - In `VideoCompressorService`, kept `streamBitrateBasisBytes` strictly for measuring the rendered stream's bitrate (avoiding inflated target bitrates on edited clips) while using `reclaimableOriginalBytes` for multi-resource skip checks, retry guards, savings math, and diagnostics.

### Bug B — Overnight `"Shrinking Paused by iOS"` (Auto-Lock Keep-Awake + Auto OLED Blackout + Misleading Copy)
- **Files:** `Sources/Waves/ChunkedBatchEngine.swift`, `Sources/Waves/ActiveWaveRunnerView.swift`, `Sources/Waves/BatchBackgroundManager.swift`, `Sources/Settings/SettingsView.swift`, `Sources/App/RootView.swift`
- **Root Cause:**
  - `ChunkedBatchEngine.runLoop` lacked a `defer`-guaranteed teardown and run-token guard, allowing a cancelled superseded task to clobber `UIApplication.shared.isIdleTimerDisabled` and `libraryStore.setBatchRunning` on a newly launched batch.
  - Active batches lacked an automatic OLED screen blackout timer for overnight foreground runs.
  - `ActiveWaveRunnerView.pausedDescription(for: .pausedBySystem)` hardcoded `"iOS paused background video encoding..."` even during **Shrink Photos** or **Shrink Screenshots** batches.
- **Fix:**
  - Added `activeRunToken` + `defer` teardown in `ChunkedBatchEngine.runLoop` and synced `UIApplication.shared.isIdleTimerDisabled = engine.isRunning` across `ChunkedBatchEngine`, `ActiveWaveRunnerView`, and `RootView`.
  - Added persisted `autoOLEDBlackoutEnabled` (**ON** by default, `UserDefaults` key `"swipeclean_autoOLEDBlackoutEnabled"`) on `BatchBackgroundManager`, exposed in `SettingsView` (`Auto OLED Blackout (30s)`), with a 30-second foreground inactivity timer in `ActiveWaveRunnerView` that fades smoothly to `#000000` OLED Blackout Mode (tap anywhere to wake) and resets on any interaction.
  - Made `pausedDescription(for: .pausedBySystem)` strictly media-type-aware (`video encoding`, `screen recording compression`, `screenshot compression`, `photo compression`, `media compression`).

---

## Part 2: Additional Codebase Logic, Race-Condition & Edge-Case Bugs Found & Fixed

1. **`VideoCompressorService.swift` — Non-Finite (`NaN`/`Infinity`) Crash Vector & Corrupt `naturalSize` Guard:**
   - Added `finitePositive(_:)` sanitization for `estimatedDataRate`, `nominalFrameRate`, `duration`, `mSampleRate`, and `naturalSize` (preventing `Int(Double.infinity.rounded())` fatal crashes and `2×2` degenerate encodes).
2. **`VideoCompressorService.swift` & `CompressionPlanner.swift` — Target Bitrate >= Source Bitrate & Ultra Sharp Headroom:**
   - Fixed lean H.264/HEVC edge cases where `smartTargetBitrate` clamped UP to `floorBps > sourceBitrateBps`, previously causing wasted encodes and false `-5%` X-Ray forecasts. Both `planVideo` and `executeCompression` now cleanly pre-skip non-downscaled, non-FPS-capped, non-bloated-audio, non-multi-resource-bloated clips whenever `targetBps >= sourceBitrateBps * 0.95`.
   - Scaled `Ultra Sharp` relative multipliers above `Balanced OLED`, lowered `DataRateLimits` floor to `64_000` B/s for compact clips, and capped Live Photo paired-video target bitrate so lean paired clips are never inflated.
3. **`VideoCompressorService.swift` — 10-Bit HDR / Display P3 Preservation, Aspect-Fill Scaling & Spatial Audio Downmix:**
   - Detected 10-bit HLG / PQ HDR and Display P3 tracks via `CMFormatDescriptionGetExtensions`; reads HDR into `kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange` and encodes with `kVTProfileLevel_HEVC_Main10_AutoLevel` + `AVVideoColorPropertiesKey` (validated via `writer.canApply` with 8-bit fallback) so iPhone HDR videos do not wash out.
   - Switched `AVVideoScalingModeKey` to `AVVideoScalingModeResizeAspectFill` to eliminate 1px black borders from even-dimension rounding.
   - Added explicit `AVChannelLayoutKey` (Mono/Stereo) and clamped AAC sample rates (`8–48 kHz`) for reliable 4-channel Spatial Audio / multi-channel downmix.
4. **`VideoCompressorService.swift` — Live Photo `still-image-time` Readiness & Real Sample Verification:**
   - Spin-waits for `metaAdaptor.assetWriterInput.isReadyForMoreMediaData` before appending the `still-image-time` timed metadata group (and fails explicitly if append fails), and updated `verifyLivePhotoVideoMetadata` to verify an actual `still-image-time` sample exists instead of merely checking `!metaTracks.isEmpty`.
5. **`PhotoCompressorService.swift` — HDR Gain Map Preservation, ProRAW Routing & Early Disk-Error Cancel:**
   - Enabled `kCGImageDestinationPreserveGainMap: true` in `ImageIO` HEIC options.
   - Routed `isRAW` images through `CIRAWFilter` Display-P3 pipeline first (with `ImageIO` fallback) to avoid low-res DNG preview flattening.
   - Immediately cancels `PHAssetResourceManager` download on `FileHandle.write` failure in `exportAssetResourceToFile`.
6. **`PhotoAlbumPreserver.swift` — Concurrent Duplicate Auto-Albums & Album-Attach Fallback:**
   - Serialized `findOrCreateUserAlbum` through a private `AlbumCreationCoordinator` actor to prevent concurrent duplicate `"Shrunk Screenshots"` / `"Shrunk Recordings"` album creation.
   - Added single fallback save without album links in `saveMediaToLibrary` and `saveLivePhotoToLibrary` if a user album rejects `addAssets`, ensuring compressed outputs are never lost.
7. **`LibraryIndexEngine.swift` — Edited Photo Format Classification & v5.2 Cache Backfill:**
   - Resolved `isPNG` / `isHEIC` strictly from the active primary still resource (`.fullSizePhoto ?? .photo ?? first`), preventing edited PNG/HEIC photos from setting both `isPNG` and `isHEIC`.
   - Backfills `stillPhotoBytes` and `pairedVideoBytes` on pre-v5.3 cached photo records during `runFullIndexPass`, and guards `estimatedReclaimableBytes` against un-enriched records.
8. **`PhotoLibraryStore.swift` — RAM Fast Path Hiding Newly Added/Shrunk Assets, Zero-Savings ID Persistence & Telemetry Safety:**
   - Added `hasUnindexedLibraryChanges` tracking so `loadBucketDetailSnapshot`'s RAM fast path never hides newly shot or newly compressed assets, and kicks off background indexing after structural changes.
   - Persists `compressedOutputAssetIDs` even when a trimmed video yields `0` net saved bytes; switched `resolveVideoFPS` to `.highQualityFormat` + `OSAllocatedUnfairLock` resume-once + `.isFinite`; prunes externally deleted IDs from `shrunkOriginalAssetIDs` and `compressedOutputAssetIDs`.
9. **`ChunkedBatchEngine.swift`, `ShrinkHubSheet.swift`, `WavePlan.swift`, `WavePlannerView.swift`, `GridBrowserView.swift` — Batch & Wave Integrity:**
   - Excluded already-trashed originals (`trashQueueSet`) from Quick Shrink, Wave Builder, Grid Shrink, and `ChunkedBatchEngine` pre-skip gate so running consecutive batches before flushing Trash never re-compresses the same originals twice.
   - Guarded `CompressionPlanner.plan(record:)` calls against un-enriched (`!isEnriched`) legacy records so videos are never misrouted into `planPhoto`.
   - Fixed `ShrinkHubSheet` and `WavePlannerView` initial `.task` hydration triggering `.onChange` and wiping saved wave completion checkmarks.
   - Restored `respectSkipAlreadyShrunk` from `BatchProgressCursor` on load, prevented permanent corrupt-file errors (`missingVideoTrack`, `unavailableImageData`) from triggering background system pause loops, prevented duplicate ledger entries, and ensured partial-work queue clears still record their `CleanupLedgerEntry`.
10. **`BatchBackgroundManager.swift` & `MainTabView.swift` — BGTask Session Token & Deep-Link Deduplication:**
    - Added `activeSessionToken` so delayed `BGContinuedProcessingTask` callbacks from an ended session cannot hijack a newer batch; required `BGTaskSchedulerPermittedIdentifiers` via `guard let`; tracked `isRunnerVisible` to avoid duplicate runner presentation on notification deep links.
11. **`CompressionTuningSheet.swift`, `MediaXRayInspectorView.swift`, `TrimAndShrinkView.swift`, `BucketDetailView.swift`, `StorageCommandCenterView.swift`, `DuplicateFinderView.swift`, `FilesCleanerView.swift` — UI & Tool Edge Cases:**
    - Scoped `"Defaults"` reset in `CompressionTuningSheet` strictly to `mediaScope` and aligned Screen Recording bitrate copy (`1.2–3.2 Mbps / 0.7–2.0 Mbps`).
    - Passed `.screenRecordingsOnly` scope in `MediaXRayInspectorView`, upgraded local video probe to `.highQualityFormat` with `OSAllocatedUnfairLock` + `.isFinite`, and accurately displayed multi-channel (`4ch`) audio.
    - Re-validated `selectedPreset` on Reset Trim in `VideoCompressSheet` and honored `effectiveVideoCapShortEdge`.
    - Refreshed `BucketDetailView` when `TrashReviewSheet` dismisses.
    - Hardened `StorageCommandCenterView` manual baseline parsing against comma decimals and non-finite/overflowing inputs.
    - Promoted the top remaining shot to `isBestShot` when deleting the Best Shot from a 3+ cluster in `DuplicateFinderView` and labeled ledger entries `"Duplicate Cleanup"`.
    - Added `defer { isLoading = false }`, `isDeleting` guard, and user-facing failure reporting for permanent file deletions in `FilesCleanerView`.
