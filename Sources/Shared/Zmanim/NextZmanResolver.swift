import Foundation

public struct NextZmanResult: Equatable, Sendable {
    public let item: ZmanItem
    public let isTomorrow: Bool
    public let dayLabel: String?

    public init(item: ZmanItem, isTomorrow: Bool, dayLabel: String?) {
        self.item = item
        self.isTomorrow = isTomorrow
        self.dayLabel = dayLabel
    }
}

public enum NextZmanResolver {
    /// Finds the earliest upcoming zman from `allItems` after `now`.
    /// Labels future days in the selected location's time zone.
    public static func resolve(
        allItems: [ZmanItem],
        now: Date,
        timeZone: TimeZone,
        locale: Locale = .autoupdatingCurrent
    ) -> NextZmanResult? {
        let sorted = allItems.sorted { $0.date < $1.date }
        guard let nextItem = sorted.first(where: { $0.date > now }) else {
            return nil
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        let day = ZmanDayResolver.upcomingDay(for: nextItem.date, relativeTo: now, calendar: calendar, locale: locale)
        return NextZmanResult(item: nextItem, isTomorrow: day.isTomorrow, dayLabel: day.label)
    }
}
