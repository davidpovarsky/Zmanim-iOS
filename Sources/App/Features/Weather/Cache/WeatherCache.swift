import CoreLocation
import Foundation

public actor WeatherCache {
    public static let shared = WeatherCache(
        cacheFile: URL.cachesDirectory.appendingPathComponent("zmanim-met-forecast.json")
    )

    private struct CacheEntry: Codable {
        var snapshot: WeatherSnapshot
        let timeZoneID: String
    }

    private let cacheFile: URL?
    private var entries: [String: CacheEntry]

    public init(cacheFile: URL? = nil) {
        self.cacheFile = cacheFile
        if let cacheFile, let data = try? Data(contentsOf: cacheFile),
           let saved = try? JSONDecoder().decode([String: CacheEntry].self, from: data) {
            self.entries = saved
        } else {
            self.entries = [:]
        }
    }

    static func requestCoordinate(_ value: Double) -> String {
        String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), value == 0 ? 0 : value)
    }

    private func locationKey(latitude: Double, longitude: Double, timeZoneID: String) -> String {
        "\(Self.requestCoordinate(latitude)),\(Self.requestCoordinate(longitude)),\(timeZoneID)"
    }

    /// Retrieves a valid, unexpired cached snapshot for the given coordinate and time zone.
    /// Strictly prefers the closest authentic point when multiple entries exist.
    public func getCached(
        latitude: Double,
        longitude: Double,
        timeZoneID: String,
        now: Date = Date()
    ) -> WeatherSnapshot? {
        let queryLoc = CLLocation(latitude: latitude, longitude: longitude)
        var bestMatch: (snapshot: WeatherSnapshot, distance: CLLocationDistance)? = nil

        for entry in entries.values {
            guard entry.timeZoneID == timeZoneID else { continue }
            let snap = entry.snapshot
            if let expires = snap.expiresAt, now >= expires {
                continue
            }
            let cachedLoc = CLLocation(latitude: snap.locationLatitude, longitude: snap.locationLongitude)
            let distance = cachedLoc.distance(from: queryLoc)
            if distance < 5000 {
                if let currentBest = bestMatch {
                    if distance < currentBest.distance {
                        bestMatch = (snap, distance)
                    }
                } else {
                    bestMatch = (snap, distance)
                }
            }
        }
        return bestMatch?.snapshot
    }

    /// Stores a new snapshot along with its time zone.
    public func save(snapshot: WeatherSnapshot, timeZoneID: String) {
        let key = locationKey(
            latitude: snapshot.locationLatitude, longitude: snapshot.locationLongitude, timeZoneID: timeZoneID
        )
        entries[key] = CacheEntry(snapshot: snapshot, timeZoneID: timeZoneID)
        let maximumEntries = 16
        if entries.count > maximumEntries {
            let oldestKeys = entries
                .sorted { $0.value.snapshot.retrievedAt < $1.value.snapshot.retrievedAt }
                .prefix(entries.count - maximumEntries)
                .map(\.key)
            for key in oldestKeys { entries.removeValue(forKey: key) }
        }
        persist()
    }

    // A Last-Modified validator applies to one request URL, even when a nearby
    // forecast is useful for displaying weather.
    func getLastModified(latitude: Double, longitude: Double, timeZoneID: String) -> String? {
        entries[locationKey(latitude: latitude, longitude: longitude, timeZoneID: timeZoneID)]?.snapshot.lastModified
    }

    public func refreshExpiration(
        latitude: Double? = nil,
        longitude: Double? = nil,
        timeZoneID: String? = nil,
        newExpiresAt: Date?
    ) {
        let key: String?
        if let latitude, let longitude, let timeZoneID {
            key = locationKey(latitude: latitude, longitude: longitude, timeZoneID: timeZoneID)
        } else if latitude == nil, longitude == nil, timeZoneID == nil, entries.count == 1 {
            key = entries.keys.first
        } else {
            return
        }

        guard let key, let entry = entries[key] else { return }
        let snapshot = entry.snapshot
        entries[key]?.snapshot = WeatherSnapshot(
            hours: snapshot.hours,
            retrievedAt: Date(),
            locationLatitude: snapshot.locationLatitude,
            locationLongitude: snapshot.locationLongitude,
            expiresAt: newExpiresAt ?? snapshot.expiresAt,
            lastModified: snapshot.lastModified
        )
        persist()
    }

    public func clear() {
        entries.removeAll()
        persist()
    }

    private func persist() {
        guard let cacheFile, let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: cacheFile, options: .atomic)
    }
}
