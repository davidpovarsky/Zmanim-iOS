import Foundation

/// Pure logic selector for day items and 5-item page partitions in widgets.
public struct WidgetDaySelector: Sendable {
    public let dayItems: [ZmanItem]
    public let pageSize: Int
    public let pageCount: Int
    public let sunrise: Date?
    public let sunset: Date?

    public init(
        allItems: [ZmanItem],
        referenceDate: Date,
        timeZone: TimeZone,
        pageSize: Int = 5
    ) {
        let items = ZmanDayResolver.itemsForDay(from: allItems, date: referenceDate, timeZone: timeZone)
        self.dayItems = items
        self.pageSize = max(1, pageSize)
        let count = items.count
        self.pageCount = count == 0 ? 1 : 1 + (count - 1) / self.pageSize
        self.sunrise = items.first { $0.key == "sunrise" }?.date
        self.sunset = items.first { $0.key == "sunset" }?.date
    }

    /// A time is still upcoming at its exact timestamp. Refresh the timeline just after it.
    static func timelineDates(
        for items: [ZmanItem],
        now: Date,
        nextDayStart: Date?,
        pageExpiration: Date?
    ) -> [Date] {
        var dates = Set(items.lazy.filter { $0.date >= now }.map { $0.date.addingTimeInterval(1) })
        dates.insert(now)
        if let nextDayStart, nextDayStart > now {
            dates.insert(nextDayStart)
        }
        if let pageExpiration, pageExpiration > now {
            dates.insert(pageExpiration)
        }
        return dates.sorted()
    }

    /// Returns the items belonging to `pageIndex` (0-indexed).
    public func items(for pageIndex: Int) -> [ZmanItem] {
        guard !dayItems.isEmpty, pageIndex >= 0, pageIndex < pageCount else { return [] }
        let start = pageIndex * pageSize
        let end = min(start + pageSize, dayItems.count)
        guard start < dayItems.count else { return [] }
        return Array(dayItems[start..<end])
    }
}
