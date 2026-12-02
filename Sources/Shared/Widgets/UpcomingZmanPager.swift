import Foundation

/// An upcoming zman with a localized label when it falls on a later day.
public struct UpcomingZmanItem: Identifiable, Sendable, Equatable {
    public let item: ZmanItem
    public let isTomorrow: Bool
    public let dayLabel: String?

    public var id: String {
        "\(item.id)-\(isTomorrow ? "tomorrow" : "today")"
    }

    public init(item: ZmanItem, isTomorrow: Bool, dayLabel: String?) {
        self.item = item
        self.isTomorrow = isTomorrow
        self.dayLabel = dayLabel
    }
}

/// Pure logic pager that partitions upcoming zmanim starting strictly from `referenceDate` (now).
/// Past morning zmanim are excluded from the initial page.
/// If fewer than 5 zmanim remain today, continues seamlessly to tomorrow's zmanim with a localized "מחר" / "Tomorrow" label.
public struct UpcomingZmanPager: Sendable {
    public let allUpcomingItems: [UpcomingZmanItem]
    public let pageSize: Int
    public let pageCount: Int
    public let referenceDate: Date
    public let timeZone: TimeZone
    public let sunrise: Date?
    public let sunset: Date?

    public init(
        allItems: [ZmanItem],
        referenceDate: Date,
        timeZone: TimeZone,
        pageSize: Int = 5,
        locale: Locale = .autoupdatingCurrent
    ) {
        self.pageSize = max(1, pageSize)
        self.referenceDate = referenceDate
        self.timeZone = timeZone

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        let todayItems = ZmanDayResolver.itemsForDay(from: allItems, date: referenceDate, timeZone: timeZone)
        self.sunrise = todayItems.first { $0.key == "sunrise" }?.date
        self.sunset = todayItems.first { $0.key == "sunset" }?.date

        var nearbyItems = todayItems.filter { $0.date >= referenceDate }
        if let tomorrow = calendar.dateInterval(of: .day, for: referenceDate)?.end {
            nearbyItems += ZmanDayResolver.itemsForDay(from: allItems, date: tomorrow, timeZone: timeZone)
        }

        let upcomingItems = nearbyItems.isEmpty
            ? allItems.filter { $0.date >= referenceDate }.sorted { $0.date < $1.date }
            : nearbyItems
        self.allUpcomingItems = upcomingItems.map { item in
            let day = ZmanDayResolver.upcomingDay(for: item.date, relativeTo: referenceDate, calendar: calendar, locale: locale)
            return UpcomingZmanItem(item: item, isTomorrow: day.isTomorrow, dayLabel: day.label)
        }
        let count = upcomingItems.count
        self.pageCount = count == 0 ? 1 : 1 + (count - 1) / self.pageSize
    }

    /// Returns the 5 items for `pageIndex` with cyclic wrap-around.
    public func items(for pageIndex: Int) -> [UpcomingZmanItem] {
        guard !allUpcomingItems.isEmpty, pageCount > 0 else { return [] }
        let safeIndex = ((pageIndex % pageCount) + pageCount) % pageCount
        let start = safeIndex * pageSize
        let end = min(start + pageSize, allUpcomingItems.count)
        guard start < allUpcomingItems.count else { return [] }
        return Array(allUpcomingItems[start..<end])
    }
}
