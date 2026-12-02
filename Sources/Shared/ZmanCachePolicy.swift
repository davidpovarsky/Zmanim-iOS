import Foundation

/// Cache identity is the selected location and its Gregorian calendar day.
/// A day may be shorter or longer than 24 hours at a daylight-saving change.
enum ZmanCachePolicy {
    enum RefreshError: LocalizedError {
        case noCurrentDayData
        var errorDescription: String? { "לא התקבלו זמנים מעודכנים להיום. נסה לרענן שוב." }
    }

    static func normalizedCity(_ city: String) -> String {
        city.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func matchesSelection(_ snapshot: ZmanSnapshot, settings: UserSettings) -> Bool {
        // Older snapshots remain decodable, but do not identify which location
        // setting produced them. Resolve the selected location before reuse.
        guard snapshot.locationMode == settings.locationMode else { return false }
        if settings.locationMode == .fixed {
            let query = normalizedCity(settings.fixedCity)
            return !query.isEmpty && snapshot.fixedCity.map(normalizedCity) == query
        }
        return true
    }

    static func itemsForDay(_ items: [ZmanItem], timeZone: TimeZone, now: Date) -> [ZmanItem] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return items.filter { calendar.isDate($0.date, inSameDayAs: now) }
    }

    static func isFresh(_ snapshot: ZmanSnapshot, now: Date) -> Bool {
        guard let zone = TimeZone(identifier: snapshot.timeZoneID), !snapshot.items.isEmpty else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.isDate(snapshot.updatedAt, inSameDayAs: now)
            && snapshot.items.allSatisfy { calendar.isDate($0.date, inSameDayAs: now) }
    }

    static func hasValidCoordinates(_ snapshot: ZmanSnapshot) -> Bool {
        snapshot.latitude.isFinite && snapshot.longitude.isFinite
            && (-90...90).contains(snapshot.latitude) && (-180...180).contains(snapshot.longitude)
    }

    static func nextRefresh(now: Date, timeZone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let nextDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        return min(now.addingTimeInterval(900), nextDay)
    }
}

