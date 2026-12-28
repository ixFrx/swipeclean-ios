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
    let assetIDs: [String]

    var id: String { cityName }
}

/// Smart Sniper D: Rate-limit-safe spatial clustering (~0.05° grid) + throttled reverse geocoding
/// cached permanently in `Documents/places_cache.json`, using iOS 26 `MKReverseGeocodingRequest`
/// with automatic `CLGeocoder` fallback on iOS 17–18.
struct PlacesSniperView: View {
    let libraryStore: PhotoLibraryStore

    @State private var places: [ResolvedPlaceCity] = []
    @State private var isClustering = true
    @State private var isGeocoding = false
    @State private var geocodedCount = 0
    @State private var totalClustersToResolve = 0
    @State private var scanTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if isClustering {
                VStack(spacing: 14) {
                    ProgressView().tint(.white)
                    Text("Clustering geotagged library…")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.65))
                }
            } else if places.isEmpty && !isGeocoding {
                ContentUnavailableView(
                    "No Geotagged Places Found",
                    systemImage: "mappin.slash",
                    description: Text("Photos and videos with GPS location metadata will appear grouped by city here.")
                )
                .foregroundStyle(.white)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        if isGeocoding {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.mini).tint(Color(red: 0.22, green: 0.84, blue: 0.68))
                                Text("Resolving city names (\(geocodedCount)/\(totalClustersToResolve))…")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.75))
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }

                        LazyVStack(spacing: 10) {
                            ForEach(places) { place in
                                NavigationLink(value: SwipeDeckSource.place(cityName: place.cityName)) {
                                    placeRow(place)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
        .navigationTitle("Places")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .onAppear {
            if places.isEmpty {
                startPlacesScan()
            }
        }
        .onDisappear {
            scanTask?.cancel()
            scanTask = nil
        }
    }

    private func placeRow(_ place: ResolvedPlaceCity) -> some View {
        HStack(spacing: 14) {
            SniperMiniThumbnail(assetID: place.coverAssetID, side: 54, cornerRadius: 12)

            VStack(alignment: .leading, spacing: 4) {
                Text(place.cityName)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Label(
                    "\(place.itemCount.formatted()) \(place.itemCount == 1 ? "item" : "items")",
                    systemImage: "mappin.and.ellipse"
                )
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(Color(red: 0.22, green: 0.84, blue: 0.68))
            }

            Spacer(minLength: 6)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white.opacity(0.32))
        }
        .padding(12)
        .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Spatial Bucketing + Throttled Cached Reverse Geocoding

    private func startPlacesScan() {
        scanTask?.cancel()
        isClustering = true
        isGeocoding = false

        let allResult = libraryStore.fetchAssets(for: .allMedia, sortOrder: .newestFirst, timeFilter: .allTime)
        let box = SendablePlacesFetchBox(fetchResult: allResult)
        let cacheStore = libraryStore.placesCacheStore

        scanTask = Task { @MainActor in
            // Step 1: Fast coarse spatial bucketing (~0.05° grid ≈ ~5 km) off the main thread.
            let coarseClusters: [CoarseSpatialCluster] = await Task.detached(priority: .userInitiated) {
                struct Accumulator {
                    var sumLat: Double = 0
                    var sumLon: Double = 0
                    var assetIDs: [String] = []
                }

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
                            let lat = loc.coordinate.latitude
                            let lon = loc.coordinate.longitude
                            guard lat.isFinite && lon.isFinite else { continue }
                            if abs(lat) < 0.0001 && abs(lon) < 0.0001 { continue }

                            let gridLat = (lat / 0.05).rounded() * 0.05
                            let gridLon = (lon / 0.05).rounded() * 0.05
                            let key = String(format: "%.2f,%.2f", gridLat, gridLon)

                            var acc = buckets[key] ?? Accumulator()
                            acc.sumLat += lat
                            acc.sumLon += lon
                            acc.assetIDs.append(asset.localIdentifier)
                            buckets[key] = acc
                        }
                    }
                    idx = end
                }

                return buckets.compactMap { key, acc -> CoarseSpatialCluster? in
                    guard let firstID = acc.assetIDs.first, !acc.assetIDs.isEmpty else { return nil }
                    let count = Double(acc.assetIDs.count)
                    return CoarseSpatialCluster(
                        bucketKey: key,
                        centroidLat: acc.sumLat / count,
                        centroidLon: acc.sumLon / count,
                        coverAssetID: firstID,
                        assetIDs: acc.assetIDs
                    )
                }
                .sorted { $0.assetIDs.count > $1.assetIDs.count }
            }.value

            guard !Task.isCancelled else { return }

            // Focus on top 35 unique spatial clusters so geocoding stays fast & rate-limit safe.
            let topClusters = Array(coarseClusters.prefix(35))
            isClustering = false
            totalClustersToResolve = topClusters.count
            geocodedCount = 0

            guard !topClusters.isEmpty else {
                places = []
                return
            }

            isGeocoding = true
            let preloadedCache = await cacheStore.loadAll()

            // Track city -> merged (coverAssetID, assetIDs)
            var mergedByCity: [String: (cover: String, ids: [String])] = [:]

            @MainActor
            func publishMergedPlaces() {
                var cityIDMap: [String: [String]] = [:]
                let list = mergedByCity.map { city, payload -> ResolvedPlaceCity in
                    cityIDMap[city] = payload.ids
                    return ResolvedPlaceCity(
                        cityName: city,
                        itemCount: payload.ids.count,
                        coverAssetID: payload.cover,
                        assetIDs: payload.ids
                    )
                }
                .sorted { $0.itemCount > $1.itemCount }

                libraryStore.registerPlaceAssetIDs(cityIDMap)
                places = list
            }

            // First merge any already-cached clusters instantly (0ms, zero network calls).
            var uncachedClusters: [CoarseSpatialCluster] = []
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
                    uncachedClusters.append(cluster)
                }
            }
            if !mergedByCity.isEmpty {
                publishMergedPlaces()
            }

            // Sequentially reverse-geocode ONLY uncached centroids with ~260ms spacing.
            for (idx, cluster) in uncachedClusters.enumerated() {
                if Task.isCancelled { break }
                if idx > 0 {
                    try? await Task.sleep(nanoseconds: 260_000_000)
                }
                if Task.isCancelled { break }

                let location = CLLocation(latitude: cluster.centroidLat, longitude: cluster.centroidLon)
                let resolvedName = await Self.reverseGeocodeCity(for: location)
                    ?? String(format: "%.2f°, %.2f°", cluster.centroidLat, cluster.centroidLon)

                await cacheStore.setName(resolvedName, for: cluster.bucketKey)

                if var existing = mergedByCity[resolvedName] {
                    existing.ids.append(contentsOf: cluster.assetIDs)
                    mergedByCity[resolvedName] = existing
                } else {
                    mergedByCity[resolvedName] = (cluster.coverAssetID, cluster.assetIDs)
                }

                geocodedCount += 1
                publishMergedPlaces()
            }

            isGeocoding = false
        }
    }

    /// iOS 26 / Xcode 26 zero-warning reverse geocoding via `MKReverseGeocodingRequest`,
    /// falling back cleanly to `CLGeocoder` on iOS 17–18.
    private static func reverseGeocodeCity(for location: CLLocation) async -> String? {
        if #available(iOS 26.0, *) {
            guard let request = MKReverseGeocodingRequest(location: location) else {
                return nil
            }
            do {
                let mapItems = try await request.mapItems
                guard let firstItem = mapItems.first else { return nil }
                if let city = firstItem.addressRepresentations?.cityWithContext, !city.isEmpty {
                    return city
                }
                if let cityOnly = firstItem.addressRepresentations?.cityName, !cityOnly.isEmpty {
                    return cityOnly
                }
                if let shortAddress = firstItem.address?.shortAddress, !shortAddress.isEmpty {
                    return shortAddress
                }
                return nil
            } catch {
                return nil
            }
        } else {
            return await reverseGeocodeLegacy(for: location)
        }
    }

    @available(iOS, deprecated: 26.0, message: "Fallback only for iOS 17–18")
    private static func reverseGeocodeLegacy(for location: CLLocation) async -> String? {
        let geocoder = CLGeocoder()
        do {
            let placemarks = try await geocoder.reverseGeocodeLocation(location)
            guard let placemark = placemarks.first else { return nil }
            let locality = placemark.locality ?? placemark.subAdministrativeArea ?? placemark.administrativeArea
            let country = placemark.country
            if let locality, let country, locality != country {
                return "\(locality), \(country)"
            }
            return locality ?? country
        } catch {
            return nil
        }
    }
}
