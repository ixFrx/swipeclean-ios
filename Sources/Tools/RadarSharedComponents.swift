import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Photos
import SwiftUI
import UIKit
import os

// MARK: - Shared Year-Range Sniper

/// Shared fast year-range filter used by every Smart Clutter Radar to snipe specific eras
/// via native `PHFetchOptions.predicate` BEFORE running any Vision or AVFoundation work.
enum RadarYearFilter: Equatable, Hashable, Sendable {
    case allYears
    case era2020To2022
    case era2023To2026
    case custom(startYear: Int, endYear: Int)

    var normalizedRange: (start: Int, end: Int)? {
        switch self {
        case .allYears:
            return nil
        case .era2020To2022:
            return (2020, 2022)
        case .era2023To2026:
            return (2023, 2026)
        case .custom(let startYear, let endYear):
            return (min(startYear, endYear), max(startYear, endYear))
        }
    }

    var chipTitle: String {
        switch self {
        case .allYears:
            return L10n.pick("All Years", ar: "كل السنوات")
        case .era2020To2022:
            return L10n.ltr("2020–2022")
        case .era2023To2026:
            return L10n.ltr("2023–2026")
        case .custom(let startYear, let endYear):
            let lo = min(startYear, endYear)
            let hi = max(startYear, endYear)
            return lo == hi ? L10n.year(lo) : L10n.ltr("\(lo)–\(hi)")
        }
    }

    var subtitleHint: String {
        switch self {
        case .allYears:
            return L10n.pick("Entire library", ar: "المكتبة بالكامل")
        case .era2020To2022:
            return L10n.pick("High school / Madrasati era", ar: "فترة الثانوي / مدرستي")
        case .era2023To2026:
            return L10n.pick("University / Moodle era", ar: "فترة الجامعة / مودل")
        case .custom:
            return L10n.pick("Custom year range", ar: "نطاق سنوات مخصص")
        }
    }

    var isCustom: Bool {
        if case .custom = self { return true }
        return false
    }

    /// Builds a native PhotoKit `creationDate` range predicate (`[Jan 1 start, Jan 1 end+1)`).
    func makeDatePredicate(calendar: Calendar = .current) -> NSPredicate? {
        guard let range = normalizedRange else { return nil }
        var startComps = DateComponents()
        startComps.year = range.start
        startComps.month = 1
        startComps.day = 1

        var endComps = DateComponents()
        endComps.year = range.end + 1
        endComps.month = 1
        endComps.day = 1

        guard let startDate = calendar.date(from: startComps),
              let endDate = calendar.date(from: endComps)
        else { return nil }

        return NSPredicate(
            format: "creationDate >= %@ AND creationDate < %@",
            startDate as NSDate,
            endDate as NSDate
        )
    }

    func matches(date: Date?, calendar: Calendar = .current) -> Bool {
        guard let range = normalizedRange else { return true }
        guard let date else { return false }
        let year = calendar.component(.year, from: date)
        return year >= range.start && year <= range.end
    }
}

// MARK: - Shared Year-Range Sniper Chip Bar & Custom Picker Sheet

struct RadarYearFilterBar: View {
    @Binding var selection: RadarYearFilter
    let accent: Color

    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var showCustomPicker = false
    @State private var customStartYear: Int = 2019
    @State private var customEndYear: Int = Calendar.current.component(.year, from: Date())

    private var selectableYears: [Int] {
        let current = max(2026, Calendar.current.component(.year, from: Date()))
        return Array((2012...current).reversed())
    }

    var body: some View {
        let _ = languageManager.language
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(L10n.pick("Year-Range Sniper", ar: "تصفية حسب السنوات"), systemImage: "calendar.badge.clock")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.68))
                Spacer()
                Text(selection.subtitleHint)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    yearChip(
                        title: L10n.pick("All Years", ar: "كل السنوات"),
                        isSelected: selection == .allYears
                    ) {
                        HapticsManager.shared.buttonTap()
                        selection = .allYears
                    }

                    yearChip(
                        title: L10n.ltr("2020–2022"),
                        isSelected: selection == .era2020To2022
                    ) {
                        HapticsManager.shared.buttonTap()
                        selection = .era2020To2022
                    }

                    yearChip(
                        title: L10n.ltr("2023–2026"),
                        isSelected: selection == .era2023To2026
                    ) {
                        HapticsManager.shared.buttonTap()
                        selection = .era2023To2026
                    }

                    yearChip(
                        title: selection.isCustom ? selection.chipTitle : L10n.pick("Custom…", ar: "مخصص…"),
                        icon: "slider.horizontal.3",
                        isSelected: selection.isCustom
                    ) {
                        HapticsManager.shared.buttonTap()
                        if case .custom(let s, let e) = selection {
                            customStartYear = min(s, e)
                            customEndYear = max(s, e)
                        }
                        showCustomPicker = true
                    }
                }
            }
        }
        .sheet(isPresented: $showCustomPicker) {
            customYearRangeSheet
                .applyAppLanguage()
        }
    }

    private func yearChip(
        title: String,
        icon: String? = nil,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 10, weight: .bold))
                }
                Text(title)
                    .font(.caption.weight(.bold).monospacedDigit())
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? .black : .white.opacity(0.86))
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(
                isSelected ? accent : OLEDTheme.elevatedSurface,
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(isSelected ? Color.clear : OLEDTheme.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var customYearRangeSheet: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                VStack(spacing: 20) {
                    Text(L10n.pick(
                        "Snipe a specific year range before scanning so you skip unrelated eras.",
                        ar: "اختر نطاق سنوات محدد قبل الفحص لتتجاهل الفترات غير المهمة."
                    ))
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.65))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)

                    HStack(spacing: 14) {
                        VStack(spacing: 6) {
                            Text(L10n.pick("START YEAR", ar: "من سنة"))
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white.opacity(0.55))
                            Picker(L10n.pick("Start Year", ar: "سنة البداية"), selection: $customStartYear) {
                                ForEach(selectableYears, id: \.self) { year in
                                    Text(L10n.year(year)).tag(year)
                                }
                            }
                            .pickerStyle(.wheel)
                            .frame(height: 150)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(10)
                        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                        VStack(spacing: 6) {
                            Text(L10n.pick("END YEAR", ar: "إلى سنة"))
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white.opacity(0.55))
                            Picker(L10n.pick("End Year", ar: "سنة النهاية"), selection: $customEndYear) {
                                ForEach(selectableYears, id: \.self) { year in
                                    Text(L10n.year(year)).tag(year)
                                }
                            }
                            .pickerStyle(.wheel)
                            .frame(height: 150)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(10)
                        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }

                    let lo = min(customStartYear, customEndYear)
                    let hi = max(customStartYear, customEndYear)
                    Button {
                        HapticsManager.shared.buttonTap()
                        selection = .custom(startYear: lo, endYear: hi)
                        showCustomPicker = false
                    } label: {
                        Text(
                            lo == hi
                                ? L10n.pick("Apply Year \(L10n.year(lo))", ar: "تطبيق سنة \(L10n.year(lo))")
                                : L10n.pick("Apply \(L10n.ltr("\(lo)–\(hi)"))", ar: "تطبيق \(L10n.ltr("\(lo)–\(hi)"))")
                        )
                            .font(.headline.weight(.bold).monospacedDigit())
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 15)
                            .background(accent, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Spacer()
                }
                .padding(18)
            }
            .navigationTitle(L10n.pick("Custom Year Range", ar: "نطاق سنوات مخصص"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Cancel")) { showCustomPicker = false }
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Shared Cancellation-Safe, Resume-Once AVAsset Loader

struct SendableRadarAVBox: @unchecked Sendable {
    let avAsset: AVAsset
}

private struct SendableRadarPHAssetBox: @unchecked Sendable {
    let asset: PHAsset
}

/// Deadlock-free, leak-free `PHImageManager.requestAVAsset` wrapper using a single `OSAllocatedUnfairLock`
/// that coordinates both `CheckedContinuation` and `PHImageRequestID` so task cancellation resumes immediately
/// and PhotoKit callbacks can NEVER double-resume or hang.
enum RadarAVAssetLoader {
    private final class RequestGate: @unchecked Sendable {
        struct State: Sendable {
            var continuation: CheckedContinuation<(avBox: SendableRadarAVBox?, isInCloud: Bool, hadOtherError: Bool), Never>?
            var requestID: PHImageRequestID = PHInvalidImageRequestID
            var isFinished: Bool = false
        }

        private let lock = OSAllocatedUnfairLock(initialState: State())

        func installContinuation(
            _ continuation: CheckedContinuation<(avBox: SendableRadarAVBox?, isInCloud: Bool, hadOtherError: Bool), Never>
        ) -> Bool {
            let alreadyFinished: Bool = lock.withLock { state in
                if state.isFinished { return true }
                state.continuation = continuation
                return false
            }
            if alreadyFinished {
                continuation.resume(returning: (nil, false, false))
                return false
            }
            return true
        }

        func installRequestID(_ id: PHImageRequestID) {
            let shouldCancelImmediately: Bool = lock.withLock { state in
                if state.isFinished { return true }
                state.requestID = id
                return false
            }
            if shouldCancelImmediately && id != PHInvalidImageRequestID {
                PHImageManager.default().cancelImageRequest(id)
            }
        }

        func finish(avBox: SendableRadarAVBox?, isInCloud: Bool, hadOtherError: Bool) {
            let cont: CheckedContinuation<(avBox: SendableRadarAVBox?, isInCloud: Bool, hadOtherError: Bool), Never>? = lock.withLock { state in
                guard !state.isFinished else { return nil }
                state.isFinished = true
                state.requestID = PHInvalidImageRequestID
                let c = state.continuation
                state.continuation = nil
                return c
            }
            cont?.resume(returning: (avBox, isInCloud, hadOtherError))
        }

        func cancel() {
            let (cont, reqID): (
                CheckedContinuation<(avBox: SendableRadarAVBox?, isInCloud: Bool, hadOtherError: Bool), Never>?,
                PHImageRequestID
            ) = lock.withLock { state in
                let id = state.requestID
                state.requestID = PHInvalidImageRequestID
                guard !state.isFinished else { return (nil, id) }
                state.isFinished = true
                let c = state.continuation
                state.continuation = nil
                return (c, id)
            }
            if reqID != PHInvalidImageRequestID {
                PHImageManager.default().cancelImageRequest(reqID)
            }
            cont?.resume(returning: (nil, false, false))
        }
    }

    static func requestAVAsset(
        for asset: PHAsset,
        includeCloud: Bool
    ) async -> (avBox: SendableRadarAVBox?, isInCloud: Bool, hadOtherError: Bool) {
        let assetBox = SendableRadarPHAssetBox(asset: asset)
        let gate = RequestGate()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard gate.installContinuation(continuation) else { return }

                let options = PHVideoRequestOptions()
                options.isNetworkAccessAllowed = includeCloud
                options.deliveryMode = .fastFormat
                options.version = .current

                let requestID = PHImageManager.default().requestAVAsset(
                    forVideo: assetBox.asset,
                    options: options
                ) { avAsset, _, info in
                    let inCloud = (info?[PHImageResultIsInCloudKey] as? Bool) ?? false
                    let hasError = info?[PHImageErrorKey] != nil
                    if let avAsset {
                        gate.finish(avBox: SendableRadarAVBox(avAsset: avAsset), isInCloud: inCloud, hadOtherError: false)
                    } else {
                        gate.finish(avBox: nil, isInCloud: inCloud, hadOtherError: hasError && !inCloud)
                    }
                }
                gate.installRequestID(requestID)
            }
        } onCancel: {
            gate.cancel()
        }
    }
}

// MARK: - Shared Thermal Breather Helper (Respects Device Thermal State Off-Main)

enum RadarThermalPacer {
    /// Applies a tiny cooperative breather if the iPhone warms up during long 23k+ scans.
    /// Returns `true` if a thermal cooldown pause was needed.
    @discardableResult
    static func breatheIfNeeded(
        heavyWork: Bool = false,
        onThermalCooling: (@Sendable (Bool) -> Void)? = nil
    ) async -> Bool {
        let state = ProcessInfo.processInfo.thermalState
        switch state {
        case .nominal:
            await Task.yield()
            return false
        case .fair:
            let ns: UInt64 = heavyWork ? 120_000_000 : 35_000_000
            try? await Task.sleep(nanoseconds: ns)
            return false
        case .serious, .critical:
            onThermalCooling?(true)
            defer { onThermalCooling?(false) }
            let maxSlices = state == .critical ? 20 : 8
            for _ in 0..<maxSlices {
                if Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                let current = ProcessInfo.processInfo.thermalState
                if current == .nominal || current == .fair {
                    break
                }
            }
            return true
        @unknown default:
            await Task.yield()
            return false
        }
    }
}

// MARK: - Shared Fast Bitmap Stats (Background & Crisp Edge Analysis)

struct FastImageContrastStats: Sendable {
    let whiteBackgroundFraction: Double
    let darkBackgroundFraction: Double
    let crispEdgeFraction: Double
    let meanLuminance: Double
    let luminanceStdDev: Double
    let meanChroma: Double

    var looksLikeWhiteDocument: Bool {
        whiteBackgroundFraction >= 0.45 && crispEdgeFraction >= 0.018
    }

    var looksLikeDarkDocument: Bool {
        darkBackgroundFraction >= 0.45 && crispEdgeFraction >= 0.018
    }

    var looksLikeStudyOrSlideSurface: Bool {
        looksLikeWhiteDocument || looksLikeDarkDocument
    }
}

enum RadarBitmapAnalyzer {
    /// Converts `UIImage.Orientation` (returned by `PHImageManager.requestImage`) into
    /// `CGImagePropertyOrientation` so Vision OCR, Aesthetics, and Face Quality always see upright pixels.
    nonisolated static func cgImagePropertyOrientation(
        for orientation: UIImage.Orientation
    ) -> CGImagePropertyOrientation {
        switch orientation {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }

    /// Fast deterministic 96×96 RGBA8 pixel-stats analysis (<0.3 ms, zero Metal/CoreImage cache churn).
    nonisolated static func analyzeContrastStats(cgImage: CGImage) -> FastImageContrastStats? {
        let width = 96
        let height = 96
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: width * height * 4)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: &buffer,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              )
        else { return nil }

        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let totalPixels = width * height
        var lumaGrid = [Double](repeating: 0, count: totalPixels)

        var whiteCount = 0
        var darkCount = 0
        var lumaSum = 0.0
        var lumaSqSum = 0.0
        var chromaSum = 0.0

        for idx in 0..<totalPixels {
            let offset = idx * 4
            let r = Double(buffer[offset]) / 255.0
            let g = Double(buffer[offset + 1]) / 255.0
            let b = Double(buffer[offset + 2]) / 255.0

            let luma = (0.299 * r) + (0.587 * g) + (0.114 * b)
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let chroma = maxC - minC

            lumaGrid[idx] = luma
            lumaSum += luma
            lumaSqSum += luma * luma
            chromaSum += chroma

            if luma >= 0.84 && chroma <= 0.13 {
                whiteCount += 1
            } else if luma <= 0.18 && chroma <= 0.14 {
                darkCount += 1
            }
        }

        // Measure crisp text/UI-like high-contrast edge density
        var crispEdgeCount = 0
        let interiorCount = (width - 1) * (height - 1)
        for y in 1..<height {
            let rowStart = y * width
            let prevRowStart = (y - 1) * width
            for x in 1..<width {
                let c = lumaGrid[rowStart + x]
                let gx = abs(c - lumaGrid[rowStart + x - 1])
                let gy = abs(c - lumaGrid[prevRowStart + x])
                if (gx + gy) >= 0.22 {
                    crispEdgeCount += 1
                }
            }
        }

        let denom = Double(max(1, totalPixels))
        let meanLuma = lumaSum / denom
        let variance = max(0.0, (lumaSqSum / denom) - (meanLuma * meanLuma))
        let stdDev = variance.isFinite ? sqrt(variance) : 0.0

        let safeWhite = Double(whiteCount) / denom
        let safeDark = Double(darkCount) / denom
        let safeEdge = Double(crispEdgeCount) / Double(max(1, interiorCount))
        let safeChroma = chromaSum / denom

        guard meanLuma.isFinite, stdDev.isFinite, safeWhite.isFinite, safeDark.isFinite, safeEdge.isFinite else {
            return nil
        }

        return FastImageContrastStats(
            whiteBackgroundFraction: safeWhite,
            darkBackgroundFraction: safeDark,
            crispEdgeFraction: safeEdge,
            meanLuminance: meanLuma,
            luminanceStdDev: stdDev,
            meanChroma: safeChroma
        )
    }

    /// Downsamples a `CGImage` into a compact 32×32 RGBA8 byte array for deterministic frame-to-frame comparison.
    nonisolated static func downsampleRGB32(cgImage: CGImage) -> [UInt8]? {
        let side = 32
        let bytesPerRow = side * 4
        var buffer = [UInt8](repeating: 0, count: side * side * 4)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: &buffer,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              )
        else { return nil }

        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        return buffer
    }

    /// Normalized mean absolute RGB difference in `[0.0, 1.0]` between two 32×32 RGBA8 buffers.
    nonisolated static func normalizedRGBDelta(_ a: [UInt8], _ b: [UInt8]) -> Double {
        let count = min(a.count, b.count)
        guard count >= 4 else { return 1.0 }
        let pixels = count / 4
        var sum: Double = 0
        for i in 0..<pixels {
            let o = i * 4
            let dr = abs(Int(a[o]) - Int(b[o]))
            let dg = abs(Int(a[o + 1]) - Int(b[o + 1]))
            let db = abs(Int(a[o + 2]) - Int(b[o + 2]))
            sum += Double(dr + dg + db) / (3.0 * 255.0)
        }
        let result = sum / Double(max(1, pixels))
        return result.isFinite ? max(0.0, min(1.0, result)) : 1.0
    }
}

// MARK: - Shared Full-Screen Radar Inspection Sheet (Zoomable Photo + Playable Video + Keep Safe / Queue to Trash)

struct RadarPreviewContext: Identifiable, Hashable, Sendable {
    let id: String
    let assetIDs: [String]
    let initialIndex: Int
    let badgeByAssetID: [String: String]
    let detailByAssetID: [String: String]

    init(
        assetID: String,
        badge: String? = nil,
        detail: String? = nil
    ) {
        self.id = assetID
        self.assetIDs = [assetID]
        self.initialIndex = 0
        self.badgeByAssetID = badge.map { [assetID: $0] } ?? [:]
        self.detailByAssetID = detail.map { [assetID: $0] } ?? [:]
    }

    init(
        id: String,
        assetIDs: [String],
        initialIndex: Int = 0,
        badgeByAssetID: [String: String] = [:],
        detailByAssetID: [String: String] = [:]
    ) {
        self.id = id
        self.assetIDs = assetIDs
        self.initialIndex = max(0, min(initialIndex, max(0, assetIDs.count - 1)))
        self.badgeByAssetID = badgeByAssetID
        self.detailByAssetID = detailByAssetID
    }
}

@MainActor
struct RadarAssetPreviewSheet: View {
    let context: RadarPreviewContext
    let libraryStore: PhotoLibraryStore
    let onKeepSafe: ((String) -> Void)?
    let onQueueToTrash: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var remainingIDs: [String]
    @State private var currentIndex: Int
    @State private var loadedAsset: PHAsset?
    @State private var isZoomed = false
    @State private var isInteracting = false
    @State private var xrayAsset: PHAsset?

    init(
        context: RadarPreviewContext,
        libraryStore: PhotoLibraryStore,
        onKeepSafe: ((String) -> Void)? = nil,
        onQueueToTrash: ((String) -> Void)? = nil
    ) {
        self.context = context
        self.libraryStore = libraryStore
        self.onKeepSafe = onKeepSafe
        self.onQueueToTrash = onQueueToTrash
        _remainingIDs = State(initialValue: context.assetIDs)
        _currentIndex = State(initialValue: context.initialIndex)
        let initialID = (!context.assetIDs.isEmpty && context.initialIndex >= 0 && context.initialIndex < context.assetIDs.count)
            ? context.assetIDs[context.initialIndex]
            : nil
        let initialAsset = initialID.flatMap {
            PHAsset.fetchAssets(withLocalIdentifiers: [$0], options: nil).firstObject
        }
        _loadedAsset = State(initialValue: initialAsset)
    }

    private var activeAssetID: String? {
        guard !remainingIDs.isEmpty, currentIndex >= 0, currentIndex < remainingIDs.count else { return nil }
        return remainingIDs[currentIndex]
    }

    private func reloadActiveAsset() {
        isZoomed = false
        isInteracting = false
        guard let id = activeAssetID else {
            loadedAsset = nil
            return
        }
        loadedAsset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    var body: some View {
        let _ = languageManager.language
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if let asset = loadedAsset, let assetID = activeAssetID {
                    VStack(spacing: 10) {
                        if context.badgeByAssetID[assetID] != nil || context.detailByAssetID[assetID] != nil {
                            VStack(alignment: .leading, spacing: 3) {
                                if let b = context.badgeByAssetID[assetID], !b.isEmpty {
                                    Text(b)
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(OLEDTheme.cyanAccent)
                                }
                                if let d = context.detailByAssetID[assetID], !d.isEmpty {
                                    Text(d)
                                        .font(.caption2)
                                        .foregroundStyle(.white.opacity(0.68))
                                        .lineLimit(2)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(OLEDTheme.hairline, lineWidth: 1)
                            )
                            .padding(.horizontal, 12)
                        }

                        GeometryReader { geo in
                            MediaCardView(
                                asset: asset,
                                cardSize: geo.size,
                                isActive: true,
                                isVideoPaused: xrayAsset != nil || scenePhase != .active,
                                libraryStore: libraryStore,
                                isZoomed: $isZoomed,
                                isInteracting: $isInteracting,
                                onInspectXRay: {
                                    xrayAsset = asset
                                }
                            )
                            .id(assetID)
                        }
                        .padding(.horizontal, 10)

                        if remainingIDs.count > 1 {
                            HStack(spacing: 16) {
                                Button {
                                    HapticsManager.shared.buttonTap()
                                    if currentIndex > 0 { currentIndex -= 1 }
                                } label: {
                                    Image(systemName: "chevron.backward.circle.fill")
                                        .font(.title2)
                                        .foregroundStyle(currentIndex > 0 ? .white : .white.opacity(0.25))
                                }
                                .buttonStyle(.plain)
                                .disabled(currentIndex <= 0)

                                Text(L10n.pick(
                                    "\(L10n.num(currentIndex + 1)) of \(L10n.num(remainingIDs.count))",
                                    ar: "\(L10n.num(currentIndex + 1)) من \(L10n.num(remainingIDs.count))"
                                ))
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.75))

                                Button {
                                    HapticsManager.shared.buttonTap()
                                    if currentIndex < remainingIDs.count - 1 { currentIndex += 1 }
                                } label: {
                                    Image(systemName: "chevron.forward.circle.fill")
                                        .font(.title2)
                                        .foregroundStyle(currentIndex < remainingIDs.count - 1 ? .white : .white.opacity(0.25))
                                }
                                .buttonStyle(.plain)
                                .disabled(currentIndex >= remainingIDs.count - 1)
                            }
                        }

                        if onKeepSafe != nil || onQueueToTrash != nil {
                            HStack(spacing: 10) {
                                if let onKeepSafe {
                                    Button {
                                        HapticsManager.shared.swipeCommitted(.keep)
                                        onKeepSafe(assetID)
                                        advanceAfterDecision(removedID: assetID)
                                    } label: {
                                        Label(L10n.t("Keep Safe"), systemImage: "lock.shield.fill")
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(.black)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 14)
                                            .background(OLEDTheme.emeraldAccent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }

                                if let onQueueToTrash {
                                    Button {
                                        HapticsManager.shared.swipeCommitted(.trash)
                                        onQueueToTrash(assetID)
                                        advanceAfterDecision(removedID: assetID)
                                    } label: {
                                        Label(L10n.pick("Queue to Trash", ar: "نقل للسلة"), systemImage: "trash.fill")
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(.white)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 14)
                                            .background(OLEDTheme.coralAccent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.bottom, 10)
                        }
                    }
                    .padding(.top, 6)
                } else {
                    ContentUnavailableView(L10n.pick("Media Unavailable", ar: "الوسائط غير متوفرة"), systemImage: "photo")
                        .foregroundStyle(.white)
                }
            }
            .navigationTitle(
                loadedAsset?.mediaType == .video
                    ? L10n.pick("Preview Video", ar: "معاينة الفيديو")
                    : L10n.pick("Preview Photo", ar: "معاينة الصورة")
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Done")) { dismiss() }
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: activeAssetID) { _, _ in reloadActiveAsset() }
        .sheet(
            isPresented: Binding(
                get: { xrayAsset != nil },
                set: { if !$0 { xrayAsset = nil } }
            )
        ) {
            if let asset = xrayAsset {
                MediaXRayInspectorView(asset: asset, libraryStore: libraryStore)
                    .applyAppLanguage()
            }
        }
    }

    private func advanceAfterDecision(removedID: String) {
        remainingIDs.removeAll { $0 == removedID }
        if remainingIDs.isEmpty {
            dismiss()
        } else if currentIndex >= remainingIDs.count {
            currentIndex = remainingIDs.count - 1
        }
    }
}

// MARK: - Protected Items ("Keep Safe") Management Sheet

@MainActor
struct ProtectedItemsSheet: View {
    let libraryStore: PhotoLibraryStore

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var assets: [PHAsset] = []
    @State private var previewContext: RadarPreviewContext?
    @State private var showUnprotectAllConfirm = false

    var body: some View {
        let _ = languageManager.language
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if assets.isEmpty {
                    VStack(spacing: 14) {
                        ContentUnavailableView(
                            L10n.pick("No Locked Items Yet", ar: "لا توجد عناصر محمية بعد"),
                            systemImage: "lock.shield.fill",
                            description: Text(L10n.pick(
                                "Tap Keep Safe on any item in Study, Static Video, or Junk Radars to lock it out of future clutter scans. Apple Photos Favorites are always protected automatically.",
                                ar: "اضغط «حماية» على أي عنصر في الرادارات لاستبعاده من الفحوصات القادمة. صورك المفضلة في Apple محمية تلقائياً دائماً."
                            ))
                        )
                        .foregroundStyle(.white)
                    }
                    .padding(20)
                } else {
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 10) {
                                Image(systemName: "checkmark.shield.fill")
                                    .foregroundStyle(OLEDTheme.emeraldAccent)
                                Text(L10n.pick(
                                    "These \(L10n.num(assets.count)) items—plus all Apple Photos Favorites—are automatically skipped by every Smart Clutter Radar.",
                                    ar: "يتم تخطي هذه العناصر (\(L10n.num(assets.count))) — بالإضافة إلى مفضلات Apple — تلقائياً في جميع الرادارات."
                                ))
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.68))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(OLEDTheme.emeraldAccent.opacity(0.30), lineWidth: 1)
                            )

                            LazyVStack(spacing: 10) {
                                ForEach(assets, id: \.localIdentifier) { asset in
                                    protectedRow(asset)
                                }
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .navigationTitle(L10n.pick("Protected Items (\(L10n.num(assets.count)))", ar: "العناصر المحمية (\(L10n.num(assets.count)))"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !assets.isEmpty {
                        Button(L10n.pick("Unlock All", ar: "إلغاء حماية الكل"), role: .destructive) {
                            HapticsManager.shared.buttonTap()
                            showUnprotectAllConfirm = true
                        }
                        .foregroundStyle(OLEDTheme.coralAccent)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Done")) { dismiss() }
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                }
            }
            .onAppear { reloadProtected() }
            .onChange(of: libraryStore.protectedAssetIDs) { _, _ in reloadProtected() }
            .sheet(item: $previewContext) { ctx in
                RadarAssetPreviewSheet(
                    context: ctx,
                    libraryStore: libraryStore,
                    onKeepSafe: nil,
                    onQueueToTrash: nil
                )
                .applyAppLanguage()
            }
            .confirmationDialog(
                L10n.pick(
                    "Remove all \(L10n.num(assets.count)) items from Keep Safe?",
                    ar: "إزالة حماية جميع العناصر (\(L10n.num(assets.count)))؟"
                ),
                isPresented: $showUnprotectAllConfirm,
                titleVisibility: .visible
            ) {
                Button(L10n.pick("Unlock All Items", ar: "إلغاء حماية الكل"), role: .destructive) {
                    libraryStore.unprotectAssets(Array(libraryStore.protectedAssetIDs))
                    reloadProtected()
                }
                Button(L10n.t("Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.pick(
                    "Nothing is deleted. These items can appear in future clutter radar scans again. Apple Photos Favorites remain protected.",
                    ar: "لن يتم حذف أي شيء. ستعود هذه العناصر للظهور في فحوصات الرادار القادمة، وتبقى مفضلات Apple محمية."
                ))
            }
        }
        .preferredColorScheme(.dark)
    }

    private func protectedRow(_ asset: PHAsset) -> some View {
        let id = asset.localIdentifier
        let sizeBytes = libraryStore.cachedFileSize(for: id) ?? 0
        let dateText = asset.creationDate.map { L10n.formatDate($0, dateStyle: .medium, timeStyle: .none) }
            ?? L10n.pick("Unknown date", ar: "تاريخ غير معروف")

        return HStack(spacing: 12) {
            Button {
                HapticsManager.shared.buttonTap()
                previewContext = RadarPreviewContext(
                    assetID: id,
                    badge: L10n.pick("Protected • Keep Safe", ar: "محمي")
                )
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    SniperMiniThumbnail(assetID: id, side: 54, cornerRadius: 11)
                    if asset.mediaType == .video {
                        Image(systemName: "video.fill")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(Color.black.opacity(0.75), in: Circle())
                            .padding(3)
                    }
                }
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(
                        asset.mediaType == .video
                            ? L10n.pick("Video", ar: "فيديو")
                            : (asset.mediaSubtypes.contains(.photoScreenshot)
                                ? L10n.pick("Screenshot", ar: "لقطة شاشة")
                                : L10n.pick("Photo", ar: "صورة"))
                    )
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    if sizeBytes > 0 {
                        Text("• \(ByteSizeFormatter.format(sizeBytes))")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(OLEDTheme.cyanAccent)
                    }
                }

                HStack(spacing: 5) {
                    Text(dateText)
                    if asset.mediaType == .video && asset.duration > 0 {
                        Text("•")
                        Text(ByteSizeFormatter.formatDuration(asset.duration))
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
            }

            Spacer(minLength: 6)

            Button {
                HapticsManager.shared.buttonTap()
                withAnimation(.easeInOut(duration: 0.18)) {
                    libraryStore.unprotectAssets([id])
                    assets.removeAll { $0.localIdentifier == id }
                }
            } label: {
                Text(L10n.pick("Unprotect", ar: "إلغاء الحماية"))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(OLEDTheme.amberAccent)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(OLEDTheme.amberAccent.opacity(0.16), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(OLEDTheme.hairline, lineWidth: 1)
        )
    }

    private func reloadProtected() {
        assets = libraryStore.fetchProtectedAssets()
    }
}
