import CoreLocation
import MapKit
import Photos
import SwiftUI

private struct SendablePlacesFetchBox: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

private struct CoarseSpatialCluster: Sendable {
    let bucketKey: String
    let centroidLat: Double
    let centroidLon: Double
    let coverAssetID: String
    let assetIDs: [String]
}

private struct ResolvedPlaceCity: Identifiable, Hashable, Sendable {
    let cityName: String
    let itemCount: Int
    let coverAssetID: String

    var id: String { cityName }

    var mediaBucket: MediaBucket {
        MediaBucket.placeBucket(cityName: cityName, count: itemCount)
    }
}

/// Places Smart Find — rate-limit-safe ~0.05° spatial clustering + cached reverse geocoding
/// (`Documents/places_cache.json`), using iOS 26 `MKReverseGeocodingRequest` with `CLGeocoder` fallback.
/// Registers city asset IDs in `PhotoLibraryStore` so `NavigationLink(value:)` stays lightweight.
struct PlacesSniperView: View {
    let libraryStore: PhotoLibraryStore

    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var places: [ResolvedPlaceCity] = []
    @State private var isClustering = true
    @State private var isGeocoding = false
    @State private var geocodedCount = 0
    @State private var totalClustersToResolve = 0
    @State private var scanTask: Task<Void, Never>?

    var body: some View {
        let _ = languageManager.language
        ZStack {
            OLEDTheme.canvas.ignoresSafeArea()

            if isClustering {
                VStack(spacing: 14) {
                    ProgressView().tint(.white)
                    Text(L10n.pick("Grouping photos by location…", ar: "جارٍ تجميع الصور حسب الموقع…")).font(.subheadline).foregroundStyle(.white.opacity(0.65))
                }
            } else if places.isEmpty && !isGeocoding {
                ContentUnavailableView(
                    L10n.pick("No Locations Found", ar: "لم يُعثر على مواقع"),
                    systemImage: "mappin.slash",
                    description: Text(L10n.pick(
                        "Photos and videos with GPS location metadata will appear grouped by city here.",
                        ar: "الصور والفيديوهات التي تحتوي على بيانات الموقع الجغرافي ستظهر هنا مجمّعة حسب المدينة."
                    ))
                )
                .foregroundStyle(.white)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        if isGeocoding {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.mini).tint(OLEDTheme.emeraldAccent)
                                Text(L10n.pick(
                                    "Looking up city names (\(L10n.num(geocodedCount))/\(L10n.num(totalClustersToResolve)))…",
                                    ar: "جارٍ التعرّف على أسماء المدن (\(L10n.ltr("\(L10n.num(geocodedCount))/\(L10n.num(totalClustersToResolve))")))…"
                                ))
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.75))
                                Spacer()
                            }
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }

                        LazyVStack(spacing: 10) {
                            ForEach(places) { place in
                                NavigationLink(value: AppRoute.bucket(place.mediaBucket)) {
                                    HStack(spacing: 14) {
                                        SniperMiniThumbnail(assetID: place.coverAssetID, side: 54, cornerRadius: 12)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(place.cityName).font(.headline.weight(.bold)).foregroundStyle(.white).lineLimit(1)
                                            Label(L10n.countItems(place.itemCount), systemImage: "mappin.and.ellipse")
                                                .font(.caption.weight(.semibold).monospacedDigit())
                                                .foregroundStyle(OLEDTheme.emeraldAccent)
                                        }
                                        Spacer(minLength: 6)
                                        Image(systemName: "chevron.forward").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.32))
                                    }
                                    .padding(12)
                                    .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
        .navigationTitle(L10n.pick("Places", ar: "حسب الموقع"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .onAppear { if places.isEmpty { startPlacesScan() } }
        .onDisappear { scanTask?.cancel(); scanTask = nil }
    }

    private func startPlacesScan() {
        scanTask?.cancel()
        isClustering = true
        isGeocoding = false

        let allResult = libraryStore.fetchAssets(for: MediaBucket.allMediaBucket, sortOrder: .newestFirst, timeFilter: .allTime)
        let box = SendablePlacesFetchBox(fetchResult: allResult)
        let cacheStore = libraryStore.placesCacheStore

        scanTask = Task { @MainActor in
            let coarseClusters: [CoarseSpatialCluster] = await Task.detached(priority: .userInitiated) {
                struct Accumulator { var sumLat: Double = 0; var sumLon: Double = 0; var assetIDs: [String] = [] }
                var buckets: [String: Accumulator] = [:]
                let total = box.fetchResult.count
                var idx = 0
                while idx < total {
                    if Task.isCancelled { break }
                    let end = min(idx + 500, total)
                    autoreleasepool {
                        for i in idx..<end {
                            let asset = box.fetchResult.object(at: i)
                            guard let loc = asset.location else { continue }
                            let lat = loc.coordinate.latitude; let lon = loc.coordinate.longitude
                            guard lat.isFinite && lon.isFinite else { continue }
                            if abs(lat) < 0.0001 && abs(lon) < 0.0001 { continue }
                            let key = String(format: "%.2f,%.2f", (lat / 0.05).rounded() * 0.05, (lon / 0.05).rounded() * 0.05)
                            var acc = buckets[key] ?? Accumulator()
                            acc.sumLat += lat; acc.sumLon += lon; acc.assetIDs.append(asset.localIdentifier)
                            buckets[key] = acc
                        }
                    }
                    idx = end
                }
                return buckets.compactMap { key, acc -> CoarseSpatialCluster? in
                    guard let firstID = acc.assetIDs.first else { return nil }
                    let c = Double(acc.assetIDs.count)
                    return CoarseSpatialCluster(bucketKey: key, centroidLat: acc.sumLat / c, centroidLon: acc.sumLon / c, coverAssetID: firstID, assetIDs: acc.assetIDs)
                }
                .sorted { $0.assetIDs.count > $1.assetIDs.count }
            }.value

            guard !Task.isCancelled else { return }
            let topClusters = Array(coarseClusters.prefix(35))
            isClustering = false
            totalClustersToResolve = topClusters.count
            geocodedCount = 0

            guard !topClusters.isEmpty else { places = []; return }

            isGeocoding = true
            let preloadedCache = await cacheStore.loadAll()
            var mergedByCity: [String: (cover: String, ids: [String])] = [:]

            @MainActor
            func publishMerged() {
                for (city, payload) in mergedByCity {
                    libraryStore.registerAssetIDs(payload.ids, forBucketID: "place:\(city)")
                }
                places = mergedByCity.map { city, payload in
                    ResolvedPlaceCity(cityName: city, itemCount: payload.ids.count, coverAssetID: payload.cover)
                }
                .sorted { $0.itemCount > $1.itemCount }
            }

            var uncached: [CoarseSpatialCluster] = []
            for cluster in topClusters {
                if let cachedCity = preloadedCache[cluster.bucketKey] {
                    if var existing = mergedByCity[cachedCity] {
                        existing.ids.append(contentsOf: cluster.assetIDs)
                        mergedByCity[cachedCity] = existing
                    } else {
                        mergedByCity[cachedCity] = (cluster.coverAssetID, cluster.assetIDs)
                    }
                    geocodedCount += 1
                } else {
                    uncached.append(cluster)
                }
            }
            if !mergedByCity.isEmpty { publishMerged() }

            for (i, cluster) in uncached.enumerated() {
                if Task.isCancelled { break }
                if i > 0 { try? await Task.sleep(nanoseconds: 260_000_000) }
                if Task.isCancelled { break }
                let loc = CLLocation(latitude: cluster.centroidLat, longitude: cluster.centroidLon)
                let name = await Self.reverseGeocodeCity(for: loc) ?? L10n.ltr("\(L10n.decimal(cluster.centroidLat, places: 2))°, \(L10n.decimal(cluster.centroidLon, places: 2))°")
                await cacheStore.setName(name, for: cluster.bucketKey)
                if var existing = mergedByCity[name] {
                    existing.ids.append(contentsOf: cluster.assetIDs)
                    mergedByCity[name] = existing
                } else {
                    mergedByCity[name] = (cluster.coverAssetID, cluster.assetIDs)
                }
                geocodedCount += 1
                publishMerged()
            }
            isGeocoding = false
        }
    }

    private static func reverseGeocodeCity(for location: CLLocation) async -> String? {
        if #available(iOS 26.0, *) {
            guard let request = MKReverseGeocodingRequest(location: location) else { return nil }
            do {
                let items = try await request.mapItems
                guard let first = items.first else { return nil }
                if let city = first.addressRepresentations?.cityWithContext, !city.isEmpty { return city }
                if let cityOnly = first.addressRepresentations?.cityName, !cityOnly.isEmpty { return cityOnly }
                if let shortAddr = first.address?.shortAddress, !shortAddr.isEmpty { return shortAddr }
                return nil
            } catch { return nil }
        } else {
            return await reverseGeocodeLegacy(for: location)
        }
    }

    @available(iOS, deprecated: 26.0, message: "Fallback only for iOS 17–18")
    private static func reverseGeocodeLegacy(for location: CLLocation) async -> String? {
        do {
            let placemarks = try await CLGeocoder().reverseGeocodeLocation(location)
            guard let p = placemarks.first else { return nil }
            let loc = p.locality ?? p.subAdministrativeArea ?? p.administrativeArea
            let country = p.country
            if let loc, let country, loc != country { return "\(loc), \(country)" }
            return loc ?? country
        } catch { return nil }
    }
}
