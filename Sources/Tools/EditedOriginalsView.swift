import Photos
import SwiftUI

private enum EditedOriginalsFilter: String, CaseIterable, Identifiable {
    case all
    case videos
    case photos

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return L10n.t("All")
        case .videos: return L10n.pick("Videos", ar: "الفيديوهات")
        case .photos: return L10n.pick("Photos", ar: "الصور")
        }
    }
}

/// Power Utility: **Flatten Edited Originals**.
/// Finds edited photos & videos still keeping bloated original files in Apple Photos,
/// losslessly exports the current edited render (Passthrough for video), preserves metadata/albums,
/// and queues the bloated original bundle to Trash without ever double-counting savings.
struct EditedOriginalsView: View {
    let libraryStore: PhotoLibraryStore

    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var allItems: [EditedOriginalItem] = []
    @State private var selectedFilter: EditedOriginalsFilter = .all
    @State private var selectedIDs: Set<String> = []
    @State private var isScanning = true
    @State private var scanCompleted = 0
    @State private var scanTotal = 0

    // Active flatten run state
    @State private var isFlattening = false
    @State private var flattenProcessed = 0
    @State private var flattenTotal = 0
    @State private var flattenSucceeded = 0
    @State private var flattenSkipped = 0
    @State private var flattenFailed = 0
    @State private var flattenNetSavedBytes: Int64 = 0
    @State private var activeTask: Task<Void, Never>?
    @State private var completionSummary: String?

    @State private var previewAsset: PHAsset?
    @State private var showTrashSheet = false

    private var filteredItems: [EditedOriginalItem] {
        switch selectedFilter {
        case .all: return allItems
        case .videos: return allItems.filter { $0.kind == .video }
        case .photos: return allItems.filter { $0.kind == .photo }
        }
    }

    private var totalReclaimableBytes: Int64 {
        allItems.reduce(0) { $0 + $1.estimatedSavingsBytes }
    }

    private var selectedVisibleItems: [EditedOriginalItem] {
        filteredItems.filter { selectedIDs.contains($0.assetID) }
    }

    private var selectedSavingsBytes: Int64 {
        selectedVisibleItems.reduce(0) { $0 + $1.estimatedSavingsBytes }
    }

    private var videoCount: Int { allItems.filter { $0.kind == .video }.count }
    private var photoCount: Int { allItems.filter { $0.kind == .photo }.count }

    var body: some View {
        let _ = languageManager.language
        ZStack {
            OLEDTheme.canvas.ignoresSafeArea()

            if isScanning {
                scanningView
            } else if allItems.isEmpty {
                emptyStateView
            } else {
                VStack(spacing: 0) {
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 14) {
                            summaryHeaderCard

                            if let summary = completionSummary {
                                completionBanner(summary)
                            }

                            if isFlattening {
                                activeProgressCard
                            }

                            filterAndSelectBar

                            if filteredItems.isEmpty {
                                Text(L10n.pick(
                                    "No edited \(selectedFilter.title.lowercased()) found with removable original bloat.",
                                    ar: "لا توجد عناصر معدّلة في «\(selectedFilter.title)» تحتوي على نسخ أصلية ضخمة."
                                ))
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(0.6))
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .padding(.vertical, 36)
                            } else {
                                LazyVStack(spacing: 10) {
                                    ForEach(filteredItems) { item in
                                        editedOriginalRow(item)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 124)
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if !filteredItems.isEmpty && !isFlattening {
                        bottomActionBar
                    }
                }
            }
        }
        .navigationTitle(L10n.t("Flatten Edited Originals"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    HapticsManager.shared.buttonTap()
                    showTrashSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "trash.fill")
                            .font(.caption2.weight(.bold))
                        Text(L10n.num(libraryStore.trashCount))
                            .font(.caption.weight(.bold).monospacedDigit())
                    }
                    .foregroundStyle(libraryStore.trashCount > 0 ? .white : .white.opacity(0.60))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        libraryStore.trashCount > 0 ? OLEDTheme.coralAccent : OLEDTheme.elevatedSurface,
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .sheet(
            isPresented: Binding(
                get: { previewAsset != nil },
                set: { if !$0 { previewAsset = nil } }
            )
        ) {
            if let asset = previewAsset {
                MediaXRayInspectorView(asset: asset, libraryStore: libraryStore)
                    .applyAppLanguage()
            }
        }
        .sheet(isPresented: $showTrashSheet) {
            TrashReviewSheet(libraryStore: libraryStore)
                .applyAppLanguage()
        }
        .task {
            await runScan()
        }
        .onDisappear {
            activeTask?.cancel()
            activeTask = nil
        }
    }

    // MARK: - States

    private var scanningView: some View {
        VStack(spacing: 14) {
            ProgressView().tint(OLEDTheme.emeraldAccent)
            Text(L10n.pick("Scanning edited originals…", ar: "جارٍ فحص النسخ المعدّلة…"))
                .font(.headline)
                .foregroundStyle(.white)
            if scanTotal > 0 {
                Text(L10n.pick(
                    "\(L10n.num(scanCompleted)) / \(L10n.num(scanTotal)) items inspected",
                    ar: "تم فحص \(L10n.ltr("\(L10n.num(scanCompleted)) / \(L10n.num(scanTotal))"))"
                ))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.6))
                ProgressView(value: min(1.0, Double(scanCompleted) / Double(max(1, scanTotal))))
                    .tint(OLEDTheme.emeraldAccent)
                    .frame(maxWidth: 240)
            }
        }
        .padding(24)
    }

    private var emptyStateView: some View {
        VStack(spacing: 18) {
            ContentUnavailableView(
                L10n.pick("No Bloated Edited Originals", ar: "لا توجد نسخ أصلية معدّلة ضخمة"),
                systemImage: "checkmark.seal.fill",
                description: Text(L10n.pick(
                    "None of your edited photos or videos are holding significantly larger unedited original files right now.",
                    ar: "لا توجد حالياً صور أو فيديوهات معدّلة تحتفظ بملفات أصلية أكبر حجماً."
                ))
            )
            .foregroundStyle(.white)

            if let summary = completionSummary {
                completionBanner(summary)
                    .padding(.horizontal, 20)
            }

            Button {
                HapticsManager.shared.buttonTap()
                Task { await runScan() }
            } label: {
                Label(L10n.pick("Rescan Library", ar: "إعادة الفحص"), systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(Color.white, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Cards & Controls

    private var summaryHeaderCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.pick("RECLAIMABLE FROM EDITED ORIGINALS", ar: "المساحة القابلة للاسترجاع من النسخ المعدّلة"))
                        .font(.system(size: 10, weight: .bold))
                        .tracking(L10n.isArabic ? 0 : 0.8)
                        .foregroundStyle(OLEDTheme.emeraldAccent)
                    Text(ByteSizeFormatter.formatGigabytes(totalReclaimableBytes))
                        .font(.system(size: 30, weight: .heavy, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                    Text(L10n.pick(
                        "\(L10n.num(allItems.count)) edited items • \(L10n.countVideos(videoCount)) • \(L10n.countPhotos(photoCount))",
                        ar: "\(L10n.num(allItems.count)) عنصر معدّل • \(L10n.countVideos(videoCount)) • \(L10n.countPhotos(photoCount))"
                    ))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.62))
                }

                Spacer()

                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(OLEDTheme.emeraldAccent.opacity(0.18))
                        .frame(width: 48, height: 48)
                    Image(systemName: "square.stack.3d.down.right.fill")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(OLEDTheme.emeraldAccent)
                }
            }

            Text(L10n.pick(
                "Exports your exact edited result losslessly (video passthrough, zero re-encode), keeps date, GPS, favorites & albums, and sends the oversized original to Trash.",
                ar: "يحفظ نتيجتك المعدّلة بجودة كاملة دون إعادة ترميز، مع الإبقاء على التاريخ والموقع والمفضلة والألبومات، ونقل الأصل الضخم إلى سلة المحذوفات."
            ))
                .font(.caption)
                .foregroundStyle(.white.opacity(0.64))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(OLEDTheme.emeraldAccent.opacity(0.28), lineWidth: 1)
        )
    }

    private func completionBanner(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(OLEDTheme.emeraldAccent)
                Text(message)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if libraryStore.trashCount > 0 {
                Button {
                    HapticsManager.shared.buttonTap()
                    showTrashSheet = true
                } label: {
                    Label(
                        L10n.pick("Review & Flush Trash (\(L10n.num(libraryStore.trashCount)))", ar: "مراجعة سلة المحذوفات (\(L10n.num(libraryStore.trashCount)))"),
                        systemImage: "trash.fill"
                    )
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(OLEDTheme.coralAccent, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.08, green: 0.12, blue: 0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(OLEDTheme.emeraldAccent.opacity(0.35), lineWidth: 1)
        )
    }

    private var activeProgressCard: some View {
        let fraction = flattenTotal > 0 ? min(1.0, Double(flattenProcessed) / Double(flattenTotal)) : 0
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.pick("Flattening Edited Originals…", ar: "جارٍ تنظيف النسخ المعدّلة…"))
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    Text(L10n.pick(
                        "\(L10n.num(flattenProcessed)) of \(L10n.num(flattenTotal)) • Saved \(ByteSizeFormatter.format(flattenNetSavedBytes))",
                        ar: "\(L10n.num(flattenProcessed)) من \(L10n.num(flattenTotal)) • تم توفير \(ByteSizeFormatter.format(flattenNetSavedBytes))"
                    ))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(OLEDTheme.emeraldAccent)
                }
                Spacer()
                Button(L10n.t("Cancel")) {
                    HapticsManager.shared.buttonTap()
                    activeTask?.cancel()
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(OLEDTheme.coralAccent)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(OLEDTheme.coralAccent.opacity(0.16), in: Capsule())
                .buttonStyle(.plain)
            }

            ProgressView(value: fraction)
                .tint(OLEDTheme.emeraldAccent)
        }
        .padding(14)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(OLEDTheme.cyanAccent.opacity(0.38), lineWidth: 1)
        )
    }

    private var filterAndSelectBar: some View {
        HStack(spacing: 8) {
            ForEach(EditedOriginalsFilter.allCases) { filter in
                let isSelected = (selectedFilter == filter)
                let count: Int = {
                    switch filter {
                    case .all: return allItems.count
                    case .videos: return videoCount
                    case .photos: return photoCount
                    }
                }()
                Button {
                    HapticsManager.shared.buttonTap()
                    selectedFilter = filter
                } label: {
                    Text("\(filter.title) (\(L10n.num(count)))")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                        .foregroundStyle(isSelected ? .black : .white.opacity(0.85))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(isSelected ? Color.white : OLEDTheme.cardSurface, in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(isSelected ? Color.clear : OLEDTheme.hairline, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 4)

            if !filteredItems.isEmpty && !isFlattening {
                let allVisibleSelected = filteredItems.allSatisfy { selectedIDs.contains($0.assetID) }
                Button(allVisibleSelected ? L10n.pick("Clear", ar: "إلغاء") : L10n.t("Select All")) {
                    HapticsManager.shared.buttonTap()
                    if allVisibleSelected {
                        for item in filteredItems { selectedIDs.remove(item.assetID) }
                    } else {
                        for item in filteredItems { selectedIDs.insert(item.assetID) }
                    }
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(OLEDTheme.cyanAccent)
                .buttonStyle(.plain)
            }
        }
    }

    private func editedOriginalRow(_ item: EditedOriginalItem) -> some View {
        let isSelected = selectedIDs.contains(item.assetID)
        return HStack(spacing: 12) {
            // Selection checkbox
            Button {
                guard !isFlattening else { return }
                HapticsManager.shared.buttonTap()
                if isSelected {
                    selectedIDs.remove(item.assetID)
                } else {
                    selectedIDs.insert(item.assetID)
                }
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? OLEDTheme.cyanAccent : .white.opacity(0.32))
            }
            .buttonStyle(.plain)
            .disabled(isFlattening)

            // Tappable thumbnail opens Media X-Ray Preview
            Button {
                openPreview(for: item.assetID)
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    SniperMiniThumbnail(assetID: item.assetID, side: 56, cornerRadius: 12)
                    Image(systemName: item.kind.systemImage)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(Color.black.opacity(0.74), in: Circle())
                        .padding(3)
                }
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(L10n.sizeArrow(before: item.totalOriginalAssetBytes, after: item.renderedEditBytes))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }

                Text(L10n.pick("Save \(ByteSizeFormatter.format(item.estimatedSavingsBytes))", ar: "توفير \(ByteSizeFormatter.format(item.estimatedSavingsBytes))"))
                    .font(.caption.weight(.heavy).monospacedDigit())
                    .foregroundStyle(OLEDTheme.emeraldAccent)

                HStack(spacing: 5) {
                    Text(item.kind.label)
                    Text("•")
                    Text(item.resolutionLabel)
                    if item.kind == .video && item.duration > 0 {
                        Text("•")
                        Text(ByteSizeFormatter.formatDuration(item.duration))
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                openPreview(for: item.assetID)
            } label: {
                Image(systemName: "eye.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.72))
                    .padding(8)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.pick("Preview edited item", ar: "معاينة العنصر المعدّل"))
        }
        .padding(12)
        .background(
            isSelected ? OLEDTheme.cyanAccent.opacity(0.10) : OLEDTheme.cardSurface,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(isSelected ? OLEDTheme.cyanAccent.opacity(0.5) : OLEDTheme.hairline, lineWidth: 1)
        )
    }

    private var bottomActionBar: some View {
        VStack(spacing: 8) {
            if !selectedVisibleItems.isEmpty {
                HStack {
                    Text(L10n.pick("\(L10n.num(selectedVisibleItems.count)) selected", ar: "تم تحديد \(L10n.num(selectedVisibleItems.count))"))
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                    Spacer()
                    Text(L10n.pick("Save ~\(ByteSizeFormatter.format(selectedSavingsBytes))", ar: "توفير ~\(ByteSizeFormatter.format(selectedSavingsBytes))"))
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(OLEDTheme.emeraldAccent)
                }
            }

            HStack(spacing: 10) {
                Button {
                    startFlatten(items: selectedVisibleItems)
                } label: {
                    Text(
                        selectedVisibleItems.isEmpty
                            ? L10n.pick("Flatten Selected", ar: "تنظيف المحدد")
                            : L10n.pick("Flatten Selected (\(L10n.num(selectedVisibleItems.count)))", ar: "تنظيف المحدد (\(L10n.num(selectedVisibleItems.count)))")
                    )
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                        .foregroundStyle(selectedVisibleItems.isEmpty ? .white.opacity(0.42) : .black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(
                            selectedVisibleItems.isEmpty ? OLEDTheme.elevatedSurface : OLEDTheme.cyanAccent,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .disabled(selectedVisibleItems.isEmpty)

                Button {
                    startFlatten(items: filteredItems)
                } label: {
                    Text(L10n.pick("Flatten All (\(L10n.num(filteredItems.count)))", ar: "تنظيف الكل (\(L10n.num(filteredItems.count)))"))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(
                            OLEDTheme.emeraldAccent,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .disabled(filteredItems.isEmpty)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(Color.black.opacity(0.92).background(.ultraThinMaterial).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(OLEDTheme.hairline).frame(height: 0.75) }
    }

    // MARK: - Actions

    private func openPreview(for assetID: String) {
        HapticsManager.shared.buttonTap()
        if let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject {
            previewAsset = asset
        }
    }

    private func runScan() async {
        isScanning = true
        scanCompleted = 0
        scanTotal = 0
        let excluded = libraryStore.trashQueueSet.union(libraryStore.recentlyDeletedAssetIDs)
        let results = await EditedOriginalsService.scanEditedOriginals(excludingAssetIDs: excluded) { done, total in
            Task { @MainActor in
                scanCompleted = done
                scanTotal = total
            }
        }
        guard !Task.isCancelled else { return }
        allItems = results
        let validSet = Set(results.map(\.assetID))
        selectedIDs.formIntersection(validSet)
        isScanning = false
    }

    private func startFlatten(items: [EditedOriginalItem]) {
        guard !isFlattening, !items.isEmpty else { return }
        HapticsManager.shared.buttonTap()

        isFlattening = true
        completionSummary = nil
        flattenProcessed = 0
        flattenTotal = items.count
        flattenSucceeded = 0
        flattenSkipped = 0
        flattenFailed = 0
        flattenNetSavedBytes = 0

        let preserveAlbums = libraryStore.compressionSettings.preserveExistingUserAlbums

        activeTask = Task { @MainActor in
            var totalBeforeBytes: Int64 = 0
            var totalAfterBytes: Int64 = 0
            var categorySavings: [StorageCategory: Int64] = [:]
            var removedIDs = Set<String>()

            defer {
                if flattenSucceeded > 0 && totalBeforeBytes > totalAfterBytes {
                    let dominantCategory = categorySavings.max(by: { $0.value < $1.value })?.key ?? .videos
                    libraryStore.recordBatchWaveLedgerEntry(
                        title: "Flatten Edited Originals",
                        category: dominantCategory,
                        itemCount: flattenSucceeded,
                        beforeBytes: totalBeforeBytes,
                        afterBytes: totalAfterBytes
                    )
                }

                if !removedIDs.isEmpty {
                    allItems.removeAll { removedIDs.contains($0.assetID) }
                    selectedIDs.subtract(removedIDs)
                }

                if flattenSucceeded > 0 {
                    completionSummary = L10n.pick(
                        "Flattened \(L10n.countItems(flattenSucceeded)) • Reclaimed \(ByteSizeFormatter.format(flattenNetSavedBytes)) net. Bloated originals are queued in Trash.",
                        ar: "تم تنظيف \(L10n.countItems(flattenSucceeded)) • تم توفير \(ByteSizeFormatter.format(flattenNetSavedBytes)). نُقلت الأصول الضخمة إلى سلة المحذوفات."
                    )
                    HapticsManager.shared.celebrationSequence()
                } else if flattenSkipped > 0 || flattenFailed > 0 {
                    completionSummary = L10n.pick(
                        "No items saved space (\(L10n.num(flattenSkipped)) skipped, \(L10n.num(flattenFailed)) failed).",
                        ar: "لم يوفّر أي عنصر مساحة (\(L10n.num(flattenSkipped)) متخطّى، \(L10n.num(flattenFailed)) فشل)."
                    )
                }

                isFlattening = false
                activeTask = nil
            }

            for item in items {
                if Task.isCancelled { break }
                do {
                    let outcome = try await EditedOriginalsService.flatten(
                        item: item,
                        preserveExistingUserAlbums: preserveAlbums
                    )
                    switch outcome {
                    case .flattened(let origBytes, let outBytes, let netSaved, let createdID, _):
                        // Strict zero double-counting: record via verified shrunk path FIRST, then queue original to Trash.
                        libraryStore.recordCompressionSaved(
                            originalAssetID: item.assetID,
                            createdAssetID: createdID,
                            category: item.storageCategory,
                            originalBytes: origBytes,
                            compressedBytes: outBytes,
                            recordLedgerNow: false,
                            ledgerTitle: "Flatten Edited Originals"
                        )
                        libraryStore.queueAssetsForTrash([item.assetID])

                        flattenSucceeded += 1
                        flattenNetSavedBytes += netSaved
                        totalBeforeBytes += origBytes
                        totalAfterBytes += outBytes
                        categorySavings[item.storageCategory, default: 0] += netSaved
                        removedIDs.insert(item.assetID)

                    case .skipped:
                        flattenSkipped += 1
                    }
                } catch is CancellationError {
                    break
                } catch {
                    flattenFailed += 1
                }
                flattenProcessed += 1
            }
        }
    }
}
