import UserNotifications
import XCTest
@testable import Zmanim

final class QuickReminderTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testIdentifierIsStableAndScopedToTheDisplayedLocationAndEvent() {
        let item = sunrise(at: now.addingTimeInterval(60))
        let identifier = ToggleQuickReminderIntent.identifier(for: item, locationKey: "jerusalem")

        XCTAssertEqual(identifier, ToggleQuickReminderIntent.identifier(for: item, locationKey: "jerusalem"))
        XCTAssertNotEqual(identifier, ToggleQuickReminderIntent.identifier(for: item, locationKey: "london"))
        XCTAssertNotEqual(identifier, ToggleQuickReminderIntent.identifier(
            for: sunrise(at: now.addingTimeInterval(120)),
            locationKey: "jerusalem"
        ))
    }

    func testReminderUsesTheDisplayedTimeAndDoesNotRepeat() throws {
        let item = sunrise(at: now.addingTimeInterval(90))
        let identifier = ToggleQuickReminderIntent.identifier(for: item, locationKey: "jerusalem")
        let request = try ToggleQuickReminderIntent.makeRequest(
            identifier: identifier,
            title: item.englishTitle,
            body: "Jerusalem",
            date: item.date,
            now: now
        )

        XCTAssertEqual(request.identifier, identifier)
        XCTAssertEqual(request.content.title, item.englishTitle)
        XCTAssertEqual(request.content.body, "Jerusalem")
        let trigger = try XCTUnwrap(request.trigger as? UNTimeIntervalNotificationTrigger)
        XCTAssertEqual(trigger.timeInterval, 90)
        XCTAssertFalse(trigger.repeats)
    }

    func testExpiredOrTooCloseReminderIsRejected() {
        for seconds in [-30.0, 0, 0.5] {
            let item = sunrise(at: now.addingTimeInterval(seconds))
            XCTAssertThrowsError(try ToggleQuickReminderIntent.makeRequest(
                identifier: ToggleQuickReminderIntent.identifier(for: item, locationKey: "jerusalem"),
                title: item.englishTitle,
                body: "Jerusalem",
                date: item.date,
                now: now
            ))
        }
    }

    private func sunrise(at date: Date) -> ZmanItem {
        ZmanItem(key: "sunrise", hebrewTitle: "הנץ החמה", englishTitle: "Sunrise", icon: "sunrise", date: date)
    }
}
