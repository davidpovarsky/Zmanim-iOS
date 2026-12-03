import XCTest
@testable import Zmanim

final class ZmanimSettingsBackupTests: XCTestCase {
    func testPortableBackupMergesCitiesAndPreservesStableLegacyID() throws {
        let legacyCity = SavedCity(id: "legacy_abc", name: "Jerusalem", latitude: 31.78, longitude: 35.22,
                                   timeZoneID: "Asia/Jerusalem")
        let existingCity = SavedCity(id: "other", name: "New York", latitude: 40.71, longitude: -74.01,
                                     timeZoneID: "America/New_York")
        let sourceRule = NotificationRule(id: "source", zmanKey: "sunrise", title: "Morning", isEnabled: true)
        let localRule = NotificationRule(id: "local", zmanKey: "sunset", title: "Evening", isEnabled: true)
        let source = ZmanimSettingsBackup(
            settings: UserSettings(specialDaysMasterEnabled: true, shabbatEnabled: true, rules: [sourceRule]),
            locations: LocationPreferences(
                defaultChoice: .savedCity(id: legacyCity.id), savedCities: [legacyCity], removedCityIDs: ["removed"]
            ),
            quickReminderEnabled: true
        )
        let imported = try ZmanimSettingsBackup.decode(JSONEncoder().encode(source))
        let local = LocationPreferences(savedCities: [existingCity], removedCityIDs: [legacyCity.id])
        let merged = imported.mergingLocations(into: local)

        XCTAssertEqual(merged.savedCities.map(\.id), [existingCity.id, legacyCity.id])
        XCTAssertEqual(merged.savedCities.map(\.order), [0, 1])
        XCTAssertEqual(merged.defaultChoice, .savedCity(id: legacyCity.id))
        XCTAssertEqual(merged.removedCityIDs, ["removed"])
        XCTAssertEqual(imported.mergingLocations(into: merged), merged)
        XCTAssertTrue(imported.quickReminderEnabled)
        let settings = imported.mergingSettings(into: UserSettings(rules: [localRule]))
        XCTAssertTrue(settings.shabbatMasterEnabled)
        XCTAssertEqual(settings.rules, [sourceRule, localRule])
    }

    func testBackupWithMissingDefaultCityOrInvalidReminderOffsetIsRejected() throws {
        let missingCity = ZmanimSettingsBackup(
            settings: UserSettings(), locations: LocationPreferences(defaultChoice: .savedCity(id: "missing")),
            quickReminderEnabled: false
        )
        let invalidRule = NotificationRule(zmanKey: "sunset", title: "Evening", offsetMinutes: .max)
        let invalidOffset = ZmanimSettingsBackup(
            settings: UserSettings(rules: [invalidRule]), locations: LocationPreferences(), quickReminderEnabled: false
        )

        XCTAssertThrowsError(try ZmanimSettingsBackup.decode(JSONEncoder().encode(missingCity)))
        XCTAssertThrowsError(try ZmanimSettingsBackup.decode(JSONEncoder().encode(invalidOffset)))
    }
}
