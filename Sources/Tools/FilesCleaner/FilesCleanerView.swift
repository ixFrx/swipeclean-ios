import SwiftUI

/// Entry view for Power Tool B: saved bookmarked folders (Downloads, On My iPhone, iCloud Drive)
/// with native `UIDocumentPickerViewController` folder onboarding.
struct FilesCleanerView: View {
    @EnvironmentObject private var languageManager: AppLanguageManager
    let libraryStore: PhotoLibraryStore

    @State private var showFolderPicker = false
    @State private var errorMessage: String?

    var body: some View {
        let _ = languageManager.language
        ZStack {
            Color.black.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    // Header card
                    HStack(spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color(red: 1.0, green: 0.64, blue: 0.24).opacity(0.16))
                                .frame(width: 48, height: 48)
                            Image(systemName: "folder.fill.badge.gearshape")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(Color(red: 1.0, green: 0.64, blue: 0.24))
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(L10n.pick("Files & Downloads Cleaner", ar: "منظف الملفات والتنزيلات"))
                                .font(.headline)
                                .foregroundStyle(.white)
                            Text(L10n.pick("Clean large PDFs, ZIPs, videos, and Downloads using Swipe Deck or Quick List with native QuickLook.", ar: "نظّف ملفات PDF وZIP والفيديوهات والتنزيلات الكبيرة بالتمرير أو القائمة السريعة مع معاينة فورية."))
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.62))
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                    )

                    Button {
                        HapticsManager.shared.buttonTap()
                        showFolderPicker = true
                    } label: {
                        Label(L10n.pick("Add Folder (Downloads, iCloud Drive…)", ar: "إضافة مجلد (التنزيلات، iCloud Drive…)"), systemImage: "folder.badge.plus")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.black)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 15)
                            .padding(.horizontal, 12)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    if libraryStore.savedFolderBookmarks.isEmpty {
                        ContentUnavailableView(
                            L10n.pick("No Saved Folders", ar: "لا توجد مجلدات محفوظة"),
                            systemImage: "folder",
                            description: Text(L10n.pick("Add your Downloads folder or any directory from On My iPhone or iCloud Drive to start cleaning.", ar: "أضف مجلد التنزيلات أو أي مجلد من «على الـ iPhone» أو iCloud Drive لبدء التنظيف."))
                        )
                        .foregroundStyle(.white)
                        .padding(.top, 24)
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(L10n.pick("Saved Folders", ar: "المجلدات المحفوظة"))
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.58))

                            ForEach(libraryStore.savedFolderBookmarks) { bookmark in
                                NavigationLink {
                                    FolderCleanerSessionView(
                                        bookmark: bookmark,
                                        libraryStore: libraryStore
                                    )
                                } label: {
                                    HStack(spacing: 14) {
                                        Image(systemName: "folder.fill")
                                            .font(.title3)
                                            .foregroundStyle(Color(red: 1.0, green: 0.68, blue: 0.28))
                                            .frame(width: 40, height: 40)
                                            .background(Color(red: 1.0, green: 0.64, blue: 0.24).opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(bookmark.name)
                                                .font(.headline.weight(.semibold))
                                                .foregroundStyle(.white)
                                                .lineLimit(1)
                                            Text(
                                                L10n.pick(
                                                    "Added \(L10n.formatDate(bookmark.dateAdded, dateStyle: .medium, timeStyle: .none))",
                                                    ar: "أُضيف في \(L10n.formatDate(bookmark.dateAdded, dateStyle: .medium, timeStyle: .none))"
                                                )
                                            )
                                                .font(.caption)
                                                .foregroundStyle(.white.opacity(0.52))
                                        }

                                        Spacer()

                                        Image(systemName: "chevron.forward")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.white.opacity(0.32))
                                    }
                                    .padding(14)
                                    .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        libraryStore.removeFolderBookmark(id: bookmark.id)
                                    } label: {
                                        Label(L10n.pick("Remove Saved Folder", ar: "إزالة المجلد المحفوظ"), systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(18)
            }
        }
        .navigationTitle(L10n.t("Files Cleaner"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .sheet(isPresented: $showFolderPicker) {
            FolderPickerSheet(
                onFolderPicked: { bookmark in
                    libraryStore.addFolderBookmark(bookmark)
                    showFolderPicker = false
                },
                onError: { msg in
                    showFolderPicker = false
                    errorMessage = msg
                }
            )
            .ignoresSafeArea()
            .applyAppLanguage()
        }
        .alert(
            L10n.pick("Folder Access Error", ar: "خطأ في الوصول للمجلد"),
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button(L10n.t("OK"), role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? L10n.pick("Unable to access this folder.", ar: "تعذّر الوصول إلى هذا المجلد."))
        }
    }
}

// MARK: - Opened Folder Session (Swipe Deck + Quick List + QuickLook + File Trash Queue)

private struct FolderCleanerSessionView: View {
    @EnvironmentObject private var languageManager: AppLanguageManager
    let bookmark: SavedFolderBookmark
    let libraryStore: PhotoLibraryStore

    @State private var accessedFolderURL: URL?
    @State private var allFiles: [ScannedFileItem] = []
    @State private var orderedFiles: [ScannedFileItem] = []
    @State private var reviewedIDs: Set<String> = []
    @State private var trashQueueIDs: Set<String> = []
    @State private var undoStack: [FileUndoEntry] = []

    @State private var sortOrder: FileSortOrder = .largestFirst
    @State private var viewMode: FileCleanerViewMode = .swipe
    @State private var isLoading = true
    @State private var accessError: String?

    @State private var previewURL: URL?
    @State private var showTrashSheet = false
    @State private var isDeleting = false
    @State private var pendingPermanentItems: [ScannedFileItem] = []
    @State private var showPermanentDeleteAlert = false

    // Swipe card gesture state
    @State private var dragOffset: CGSize = .zero
    @State private var hasCrossedThreshold = false
    @State private var isAnimatingCard = false

    private let swipeThreshold: CGFloat = 104

    private var totalFolderBytes: Int64 {
        allFiles.reduce(0) { $0 + $1.byteSize }
    }

    private var queuedTrashItems: [ScannedFileItem] {
        allFiles.filter { trashQueueIDs.contains($0.id) }
    }

    private var queuedTrashBytes: Int64 {
        queuedTrashItems.reduce(0) { $0 + $1.byteSize }
    }

    private var remainingDeckItems: [ScannedFileItem] {
        orderedFiles.filter { !reviewedIDs.contains($0.id) && !trashQueueIDs.contains($0.id) }
    }

    var body: some View {
        let _ = languageManager.language
        ZStack {
            Color.black.ignoresSafeArea()

            if isLoading {
                VStack(spacing: 14) {
                    ProgressView().tint(.white)
                    Text(L10n.pick("Indexing \(bookmark.name)…", ar: "جاري فهرسة \(bookmark.name)…"))
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.65))
                }
            } else if let accessError {
                ContentUnavailableView(
                    L10n.pick("Folder Unavailable", ar: "المجلد غير متاح"),
                    systemImage: "folder.badge.questionmark",
                    description: Text(accessError)
                )
                .foregroundStyle(.white)
            } else {
                VStack(spacing: 0) {
                    sessionControlsBar

                    if allFiles.isEmpty {
                        ContentUnavailableView(
                            L10n.pick("Folder Is Empty", ar: "المجلد فارغ"),
                            systemImage: "doc",
                            description: Text(L10n.pick("No regular files were found in \(bookmark.name).", ar: "لم يتم العثور على ملفات في \(bookmark.name)."))
                        )
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if viewMode == .swipe {
                        swipeDeckModeView
                    } else {
                        quickListModeView
                    }
                }
            }
        }
        .navigationTitle(bookmark.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    HapticsManager.shared.buttonTap()
                    showTrashSheet = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "trash.fill")
                            .font(.caption.weight(.bold))
                        Text(trashPillLabel)
                            .font(.caption.weight(.bold).monospacedDigit())
                    }
                    .foregroundStyle(trashQueueIDs.isEmpty ? .white.opacity(0.65) : .white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        trashQueueIDs.isEmpty
                            ? Color.white.opacity(0.10)
                            : Color(red: 0.90, green: 0.22, blue: 0.28),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .task {
            await openAndIndexFolder()
        }
        .onDisappear {
            if let url = accessedFolderURL {
                url.stopAccessingSecurityScopedResource()
                accessedFolderURL = nil
            }
        }
        .sheet(
            isPresented: Binding(
                get: { previewURL != nil },
                set: { if !$0 { previewURL = nil } }
            )
        ) {
            if let url = previewURL {
                QuickLookPreviewSheet(fileURL: url)
                    .ignoresSafeArea()
                    .applyAppLanguage()
            }
        }
        .sheet(isPresented: $showTrashSheet) {
            fileTrashQueueSheet
                .applyAppLanguage()
        }
        .alert(
            L10n.pick("Permanent Removal Required", ar: "مطلوب حذف نهائي"),
            isPresented: $showPermanentDeleteAlert
        ) {
            Button(
                L10n.pick(
                    "Permanently Delete \(L10n.countFiles(pendingPermanentItems.count))",
                    ar: "حذف \(L10n.countFiles(pendingPermanentItems.count)) نهائياً"
                ),
                role: .destructive
            ) {
                executePermanentFallback()
            }
            Button(L10n.t("Cancel"), role: .cancel) {
                pendingPermanentItems = []
            }
        } message: {
            Text(
                L10n.pick(
                    "\(L10n.countFiles(pendingPermanentItems.count)) could not be moved to Trash on this storage provider. Permanently deleting them cannot be undone.",
                    ar: "تعذّر نقل \(L10n.countFiles(pendingPermanentItems.count)) إلى سلة المحذوفات على مزوّد التخزين هذا. لا يمكن التراجع عن الحذف النهائي."
                )
            )
        }
    }

    private var trashPillLabel: String {
        if trashQueueIDs.isEmpty { return "0" }
        return "\(L10n.num(trashQueueIDs.count)) • \(ByteSizeFormatter.format(queuedTrashBytes))"
    }

    // MARK: - Top Controls Bar

    private var sessionControlsBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(L10n.countFiles(allFiles.count)) • \(ByteSizeFormatter.format(totalFolderBytes))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }

                Spacer()

                // Sort Picker
                Menu {
                    ForEach(FileSortOrder.allCases) { order in
                        Button {
                            applySort(order)
                        } label: {
                            if sortOrder == order {
                                Label(order.title, systemImage: "checkmark")
                            } else {
                                Label(order.title, systemImage: order.systemImage)
                            }
                        }
                    }

                    if sortOrder == .randomized {
                        Divider()
                        Button {
                            applySort(.randomized, forceReshuffle: true)
                        } label: {
                            Label(L10n.pick("Re-Shuffle Now", ar: "إعادة الخلط الآن"), systemImage: "shuffle")
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: sortOrder.systemImage)
                            .font(.caption2.weight(.bold))
                        Text(sortOrder.shortTitle)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.11), in: Capsule())
                }

                // Swipe / List Mode Toggle
                Picker(L10n.pick("View Mode", ar: "طريقة العرض"), selection: $viewMode) {
                    ForEach(FileCleanerViewMode.allCases) { mode in
                        Image(systemName: mode.systemImage).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 96)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(red: 0.06, green: 0.06, blue: 0.07))
        }
    }

    // MARK: - Swipe Deck Mode

    private var swipeDeckModeView: some View {
        let visible = Array(remainingDeckItems.prefix(3))

        return VStack(spacing: 14) {
            if visible.isEmpty {
                VStack(spacing: 18) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))

                    Text(L10n.pick("All Files Reviewed!", ar: "تمت مراجعة جميع الملفات!"))
                        .font(.title3.bold())
                        .foregroundStyle(.white)

                    if !trashQueueIDs.isEmpty {
                        Button {
                            showTrashSheet = true
                        } label: {
                            Label(
                                L10n.pick(
                                    "Review Trash (\(L10n.num(trashQueueIDs.count)) • \(ByteSizeFormatter.format(queuedTrashBytes)))",
                                    ar: "مراجعة السلة (\(L10n.num(trashQueueIDs.count)) • \(ByteSizeFormatter.format(queuedTrashBytes)))"
                                ),
                                systemImage: "trash.fill"
                            )
                            .font(.headline)
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 14)
                            .background(Color(red: 0.92, green: 0.22, blue: 0.28), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        reviewedIDs.removeAll()
                        undoStack.removeAll()
                    } label: {
                        Text(L10n.pick("Review Again", ar: "مراجعة مرة أخرى"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.82))
                            .padding(.horizontal, 20)
                            .padding(.vertical, 11)
                            .background(Color.white.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geo in
                    let progress = min(1.0, abs(dragOffset.width) / swipeThreshold)
                    ZStack {
                        ForEach(Array(visible.enumerated().reversed()), id: \.element.id) { idx, item in
                            let isTop = (idx == 0)
                            fileSwipeCard(item: item, size: geo.size, isTop: isTop, swipeProgress: progress)
                                .scaleEffect(isTop ? 1.0 : (idx == 1 ? 0.95 + 0.05 * progress : 0.90))
                                .offset(
                                    x: isTop ? dragOffset.width : 0,
                                    y: isTop ? dragOffset.height * 0.2 : CGFloat(idx) * 10
                                )
                                .rotationEffect(isTop ? .degrees(Double(dragOffset.width) / 24.0) : .zero)
                                .allowsHitTesting(isTop && !isAnimatingCard)
                                .gesture(
                                    DragGesture(minimumDistance: 6)
                                        .onChanged { value in
                                            if !hasCrossedThreshold && dragOffset == .zero {
                                                HapticsManager.shared.prepareForSwipe()
                                            }
                                            dragOffset = value.translation
                                            let crossed = abs(value.translation.width) >= swipeThreshold
                                            if crossed && !hasCrossedThreshold {
                                                hasCrossedThreshold = true
                                                HapticsManager.shared.swipeThresholdCrossed()
                                            } else if !crossed && hasCrossedThreshold {
                                                hasCrossedThreshold = false
                                            }
                                        }
                                        .onEnded { value in
                                            let tx = value.translation.width
                                            let predicted = value.predictedEndTranslation.width
                                            if abs(tx) >= swipeThreshold || (abs(predicted) > swipeThreshold * 2 && abs(tx) > 35) {
                                                let decision: SwipeDecision = tx < 0 ? .trash : .keep
                                                animateFileSwipe(decision, item: item, width: geo.size.width)
                                            } else {
                                                hasCrossedThreshold = false
                                                withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.78)) {
                                                    dragOffset = .zero
                                                }
                                            }
                                        },
                                    including: isTop ? .all : .none
                                )
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)

                // Bottom quick actions
                HStack(spacing: 18) {
                    Button {
                        undoFileSwipe()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(undoStack.isEmpty ? .white.opacity(0.28) : .white)
                            .frame(width: 50, height: 50)
                            .background(Color(red: 0.12, green: 0.12, blue: 0.14), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(undoStack.isEmpty)

                    Button {
                        if let top = visible.first {
                            HapticsManager.shared.buttonTap()
                            animateFileSwipe(.trash, item: top, width: 420)
                        }
                    } label: {
                        Image(systemName: "trash.fill")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(Color(red: 1.0, green: 0.30, blue: 0.36))
                            .frame(width: 62, height: 62)
                            .background(Color(red: 1.0, green: 0.25, blue: 0.31).opacity(0.16), in: Circle())
                            .overlay(Circle().strokeBorder(Color(red: 1.0, green: 0.28, blue: 0.34).opacity(0.45), lineWidth: 1.2))
                    }
                    .buttonStyle(.plain)

                    Button {
                        if let top = visible.first {
                            HapticsManager.shared.buttonTap()
                            animateFileSwipe(.keep, item: top, width: 420)
                        }
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 23, weight: .bold))
                            .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))
                            .frame(width: 62, height: 62)
                            .background(Color(red: 0.20, green: 0.86, blue: 0.48).opacity(0.16), in: Circle())
                            .overlay(Circle().strokeBorder(Color(red: 0.20, green: 0.86, blue: 0.48).opacity(0.45), lineWidth: 1.2))
                    }
                    .buttonStyle(.plain)

                    Button {
                        if let top = visible.first {
                            HapticsManager.shared.buttonTap()
                            previewURL = top.url
                        }
                    } label: {
                        Image(systemName: "eye.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 50, height: 50)
                            .background(Color(red: 0.12, green: 0.12, blue: 0.14), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.pick("Preview file in QuickLook", ar: "معاينة الملف"))
                }
                .environment(\.layoutDirection, .leftToRight)
                .padding(.bottom, 16)
            }
        }
    }

    private func fileSwipeCard(
        item: ScannedFileItem,
        size: CGSize,
        isTop: Bool,
        swipeProgress: CGFloat
    ) -> some View {
        let thumbHeight = max(160, size.height - 170)

        return ZStack {
            VStack(spacing: 14) {
                FileThumbnailView(
                    item: item,
                    size: CGSize(width: max(120, size.width - 36), height: thumbHeight),
                    cornerRadius: 16
                )
                .onTapGesture {
                    previewURL = item.url
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 8) {
                        Text(item.name)
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)

                        Spacer(minLength: 6)

                        Text(ByteSizeFormatter.format(item.byteSize))
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(item.badgeColor.opacity(0.24), in: Capsule())
                    }

                    HStack(spacing: 8) {
                        Text(item.categoryBadge)
                            .font(.caption2.weight(.bold).monospaced())
                            .foregroundStyle(item.badgeColor)

                        if let date = item.modificationDate {
                            Text("•")
                                .foregroundStyle(.white.opacity(0.3))
                            Text(L10n.formatDate(date, dateStyle: .medium, timeStyle: .short))
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.6))
                        }

                        Spacer()

                        Button {
                            previewURL = item.url
                        } label: {
                            Label(L10n.pick("QuickLook", ar: "معاينة"), systemImage: "eye")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color(red: 0.35, green: 0.62, blue: 1.0))
                        }
                        .buttonStyle(.plain)
                    }

                    if !item.relativeSubpath.isEmpty {
                        Text(item.relativeSubpath)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.42))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 6)
            }
            .padding(16)
            .frame(width: size.width, height: size.height)
            .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(
                        isTop && swipeProgress > 0.05
                            ? (dragOffset.width < 0
                                ? Color(red: 1.0, green: 0.27, blue: 0.33).opacity(Double(swipeProgress))
                                : Color(red: 0.20, green: 0.86, blue: 0.48).opacity(Double(swipeProgress)))
                            : Color.white.opacity(0.09),
                        lineWidth: isTop && swipeProgress > 0.05 ? 2.5 : 1
                    )
            )
        }
    }

    // MARK: - Quick List Mode

    private var quickListModeView: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(orderedFiles) { item in
                    let isQueued = trashQueueIDs.contains(item.id)
                    HStack(spacing: 12) {
                        FileThumbnailView(
                            item: item,
                            size: CGSize(width: 48, height: 48),
                            cornerRadius: 10
                        )

                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(isQueued ? .white.opacity(0.45) : .white)
                                .strikethrough(isQueued)
                                .lineLimit(1)

                            HStack(spacing: 6) {
                                Text(ByteSizeFormatter.format(item.byteSize))
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(item.badgeColor)
                                if let date = item.modificationDate {
                                    Text("•")
                                        .foregroundStyle(.white.opacity(0.3))
                                    Text(L10n.formatDate(date, dateStyle: .medium, timeStyle: .none))
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.55))
                                }
                            }
                        }

                        Spacer(minLength: 6)

                        Button {
                            HapticsManager.shared.buttonTap()
                            if isQueued {
                                trashQueueIDs.remove(item.id)
                            } else {
                                trashQueueIDs.insert(item.id)
                            }
                        } label: {
                            Image(systemName: isQueued ? "arrow.uturn.backward.circle.fill" : "trash.circle.fill")
                                .font(.title2)
                                .foregroundStyle(
                                    isQueued
                                        ? Color.white.opacity(0.75)
                                        : Color(red: 1.0, green: 0.30, blue: 0.36)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(12)
                    .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(
                                isQueued ? Color(red: 1.0, green: 0.28, blue: 0.34).opacity(0.4) : Color.white.opacity(0.07),
                                lineWidth: 1
                            )
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        previewURL = item.url
                    }
                }
            }
            .padding(14)
        }
    }

    // MARK: - File Trash Queue Sheet

    private var fileTrashQueueSheet: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if queuedTrashItems.isEmpty {
                    ContentUnavailableView(
                        L10n.pick("File Trash Queue Empty", ar: "سلة محذوفات الملفات فارغة"),
                        systemImage: "trash",
                        description: Text(L10n.pick("Swipe left or tap Trash on any file to queue it for batch deletion.", ar: "اسحب لليسار أو اضغط على حذف لإضافة أي ملف إلى قائمة الحذف الجماعي."))
                    )
                    .foregroundStyle(.white)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(queuedTrashItems) { item in
                                HStack(spacing: 12) {
                                    FileThumbnailView(
                                        item: item,
                                        size: CGSize(width: 44, height: 44),
                                        cornerRadius: 10
                                    )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text(ByteSizeFormatter.format(item.byteSize))
                                            .font(.caption.weight(.bold).monospacedDigit())
                                            .foregroundStyle(.white.opacity(0.65))
                                    }
                                    Spacer()
                                    Button(L10n.t("Keep")) {
                                        HapticsManager.shared.buttonTap()
                                        trashQueueIDs.remove(item.id)
                                    }
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(Color.white.opacity(0.12), in: Capsule())
                                    .buttonStyle(.plain)
                                }
                                .padding(12)
                                .background(Color(red: 0.09, green: 0.09, blue: 0.11), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                        }
                        .padding(16)
                    }
                    .safeAreaInset(edge: .bottom) {
                        VStack(spacing: 8) {
                            Button {
                                executeTrashFiles()
                            } label: {
                                HStack(spacing: 8) {
                                    if isDeleting {
                                        ProgressView().tint(.white)
                                    } else {
                                        Image(systemName: "trash.fill")
                                    }
                                    let count = queuedTrashItems.count
                                    Text(
                                        isDeleting
                                            ? L10n.t("Deleting…")
                                            : L10n.pick(
                                                "Delete \(L10n.countFiles(count)) • Free \(ByteSizeFormatter.format(queuedTrashBytes))",
                                                ar: "حذف \(L10n.countFiles(count)) • توفير \(ByteSizeFormatter.format(queuedTrashBytes))"
                                            )
                                    )
                                    .font(.headline.weight(.bold).monospacedDigit())
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                }
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 16)
                                .padding(.horizontal, 12)
                                .background(Color(red: 0.92, green: 0.22, blue: 0.28), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(isDeleting)

                            Text(L10n.pick("Attempts to move files to Files Recently Deleted first.", ar: "يحاول نقل الملفات إلى «المحذوفة مؤخراً» في تطبيق الملفات أولاً."))
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.5))
                                .multilineTextAlignment(.center)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 10)
                        .background(Color.black.opacity(0.92).background(.ultraThinMaterial).ignoresSafeArea(edges: .bottom))
                    }
                }
            }
            .navigationTitle(L10n.pick("File Trash Queue", ar: "سلة محذوفات الملفات"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Done")) { showTrashSheet = false }
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Actions & Logic

    private func openAndIndexFolder() async {
        isLoading = true
        accessError = nil
        defer { isLoading = false }

        do {
            let resolved = try FilesCleanerService.openBookmarkedFolder(bookmark)
            accessedFolderURL = resolved.url

            if let refreshed = resolved.refreshedBookmarkData {
                var updated = bookmark
                updated.bookmarkData = refreshed
                libraryStore.updateFolderBookmark(updated)
            }

            let indexed = await FilesCleanerService.indexFiles(in: resolved.url)
            guard !Task.isCancelled else { return }
            allFiles = indexed
            applySort(sortOrder, forceReshuffle: true)
        } catch {
            accessError = error.localizedDescription
        }
    }

    private func applySort(_ newOrder: FileSortOrder, forceReshuffle: Bool = false) {
        if sortOrder != newOrder {
            HapticsManager.shared.buttonTap()
        } else if forceReshuffle && newOrder == .randomized {
            HapticsManager.shared.buttonTap()
        }
        sortOrder = newOrder

        switch newOrder {
        case .largestFirst:
            orderedFiles = allFiles.sorted { $0.byteSize > $1.byteSize }
        case .smallestFirst:
            orderedFiles = allFiles.sorted { $0.byteSize < $1.byteSize }
        case .newestFirst:
            orderedFiles = allFiles.sorted { ($0.modificationDate ?? .distantPast) > ($1.modificationDate ?? .distantPast) }
        case .oldestFirst:
            orderedFiles = allFiles.sorted { ($0.modificationDate ?? .distantFuture) < ($1.modificationDate ?? .distantFuture) }
        case .randomized:
            orderedFiles = allFiles.shuffled()
        }
    }

    private func animateFileSwipe(_ decision: SwipeDecision, item: ScannedFileItem, width: CGFloat) {
        guard !isAnimatingCard else { return }
        isAnimatingCard = true
        hasCrossedThreshold = false

        let targetX: CGFloat = (decision == .trash ? -1 : 1) * max(width * 1.4, 480)
        withAnimation(.easeOut(duration: 0.2)) {
            dragOffset = CGSize(width: targetX, height: dragOffset.height * 0.35)
        }

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 205_000_000)
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                dragOffset = .zero
                reviewedIDs.insert(item.id)
                if decision == .trash {
                    trashQueueIDs.insert(item.id)
                }
                undoStack.append(FileUndoEntry(item: item, decision: decision))
                isAnimatingCard = false
            }
        }
    }

    private func undoFileSwipe() {
        guard let last = undoStack.popLast() else { return }
        HapticsManager.shared.undo()
        reviewedIDs.remove(last.item.id)
        if last.decision == .trash {
            trashQueueIDs.remove(last.item.id)
        }
    }

    private func executeTrashFiles() {
        let targets = queuedTrashItems
        guard !targets.isEmpty, !isDeleting else { return }
        isDeleting = true

        Task {
            let report = await FilesCleanerService.trashFiles(targets)
            isDeleting = false

            if !report.deletedIDs.isEmpty {
                applyDeletedFiles(ids: report.deletedIDs, freedBytes: report.freedBytes)
                HapticsManager.shared.deletionSucceeded()
                libraryStore.showDeletionBanner(
                    L10n.pick(
                        "Cleaned \(L10n.countFiles(report.deletedIDs.count)) (\(ByteSizeFormatter.format(report.freedBytes)) freed).",
                        ar: "تم حذف \(L10n.countFiles(report.deletedIDs.count)) (تم توفير \(ByteSizeFormatter.format(report.freedBytes)))."
                    )
                )
            }

            if !report.itemsRequiringPermanentDelete.isEmpty {
                pendingPermanentItems = report.itemsRequiringPermanentDelete
                showTrashSheet = false
                showPermanentDeleteAlert = true
            } else {
                showTrashSheet = false
            }
        }
    }

    private func executePermanentFallback() {
        let targets = pendingPermanentItems
        pendingPermanentItems = []
        guard !targets.isEmpty, !isDeleting else { return }
        isDeleting = true

        Task {
            let result = await FilesCleanerService.permanentlyRemoveFiles(targets)
            isDeleting = false
            if !result.deletedIDs.isEmpty {
                applyDeletedFiles(ids: result.deletedIDs, freedBytes: result.freedBytes)
                HapticsManager.shared.deletionSucceeded()
                let suffix = result.failedCount > 0
                    ? L10n.pick(" (\(L10n.num(result.failedCount)) could not be deleted)", ar: " (تعذّر حذف \(L10n.num(result.failedCount)))")
                    : ""
                libraryStore.showDeletionBanner(
                    L10n.pick(
                        "Permanently deleted \(L10n.countFiles(result.deletedIDs.count)) (\(ByteSizeFormatter.format(result.freedBytes)) freed)\(suffix).",
                        ar: "تم حذف \(L10n.countFiles(result.deletedIDs.count)) نهائياً (تم توفير \(ByteSizeFormatter.format(result.freedBytes)))\(suffix)."
                    )
                )
            } else if result.failedCount > 0 {
                HapticsManager.shared.deletionFailed()
                libraryStore.showDeletionBanner(
                    L10n.pick(
                        "Could not delete \(L10n.countFiles(result.failedCount)). Check folder permissions in Files.",
                        ar: "تعذّر حذف \(L10n.countFiles(result.failedCount)). تحقق من أذونات المجلد في تطبيق الملفات."
                    )
                )
            }
        }
    }

    private func applyDeletedFiles(ids: Set<String>, freedBytes: Int64) {
        allFiles.removeAll { ids.contains($0.id) }
        orderedFiles.removeAll { ids.contains($0.id) }
        trashQueueIDs.subtract(ids)
        reviewedIDs.subtract(ids)
        undoStack.removeAll { ids.contains($0.item.id) }
        libraryStore.recordFilesCleanerDeletion(count: ids.count, bytesFreed: freedBytes)
    }
}
