import CoreLocation
import Foundation

// Deterministic external boundaries. No network, notifications, App Group
// preferences, widget daemon, or CLLocationManager is used by this harness.
enum FixtureError: Error { case unavailable }
enum Boundary {
    static var appFetches = 0
    static var widgetFetches = 0
    static var currentLocationCalls = 0
    static var fixedCityCalls = 0
    static var savedSnapshots = 0
    static var schedules = 0
    static var reloads = 0
    static var failFetch = false
    static var failResolve = false
    static var items: [ZmanItem] = []
    static var settings = UserSettings()
    static var snapshot: ZmanSnapshot?
    static var location = CLLocation(latitude: 31.778, longitude: 35.235)
    static var city = "Jerusalem"
    static var zone = TimeZone(identifier: "Asia/Jerusalem")!
    static var lastFetchLocation: CLLocation?
    static var lastFetchZone: TimeZone?
    static var onFetch: (() -> Void)?
}

enum AppGroupStore {
    static func loadSettings() -> UserSettings { Boundary.settings }
    static func saveSettings(_ settings: UserSettings) { Boundary.settings = settings }
    static func loadSnapshot() -> ZmanSnapshot? { Boundary.snapshot }
    static func saveSnapshot(_ value: ZmanSnapshot) { Boundary.savedSnapshots += 1; Boundary.snapshot = value }
}

@MainActor final class LocationService {
    var onLocation: ((CLLocation) -> Void)?
    func start() { Boundary.currentLocationCalls += 1 }
    func refresh() { Boundary.currentLocationCalls += 1 }
    func describe(_ location: CLLocation) async -> (city: String, timeZone: TimeZone) { (Boundary.city, Boundary.zone) }
    func resolve(city: String) async throws -> (location: CLLocation, city: String, timeZone: TimeZone) {
        Boundary.fixedCityCalls += 1
        if Boundary.failResolve { throw FixtureError.unavailable }
        return (Boundary.location, Boundary.city, Boundary.zone)
    }
}

enum HebcalService {
    static func fetchDays(location: CLLocation, timeZone: TimeZone, starting: Date = Date(), count: Int) async throws -> [ZmanItem] {
        Boundary.appFetches += 1
        Boundary.lastFetchLocation = location; Boundary.lastFetchZone = timeZone
        Boundary.onFetch?()
        if Boundary.failFetch { throw FixtureError.unavailable }
        return Boundary.items
    }
}

enum NotificationCoordinator {
    static let shared = Coordinator()
    struct Coordinator { func install() { } }
}
enum NotificationScheduler {
    static func rescheduleIfAuthorized(settings: UserSettings, items: [ZmanItem], timeZone: TimeZone) async { Boundary.schedules += 1 }
    static func requestAuthorization() async throws -> Bool { false }
    static func schedule(settings: UserSettings, items: [ZmanItem], timeZone: TimeZone) async { Boundary.schedules += 1 }
    static func sendTestNotification() async { }
}
struct WidgetCenter {
    static let shared = WidgetCenter()
    func reloadAllTimelines() { Boundary.reloads += 1 }
}
struct WidgetLocationLoader {
    func location() async -> CLLocation? { Boundary.currentLocationCalls += 1; return Boundary.location }
    static func load() async -> CLLocation? { Boundary.currentLocationCalls += 1; return Boundary.location }
    static func resolve(city: String) async throws -> (location: CLLocation, city: String, timeZone: TimeZone) {
        Boundary.fixedCityCalls += 1
        if Boundary.failResolve { throw FixtureError.unavailable }
        return (Boundary.location, Boundary.city, Boundary.zone)
    }
    static func describe(_ location: CLLocation) async throws -> (city: String, timeZone: TimeZone) { (Boundary.city, Boundary.zone) }
}
enum WidgetHebcal {
    static func fetch(location: CLLocation, timeZone: TimeZone) async throws -> [ZmanItem] {
        Boundary.widgetFetches += 1
        Boundary.lastFetchLocation = location; Boundary.lastFetchZone = timeZone
        Boundary.onFetch?()
        if Boundary.failFetch { throw FixtureError.unavailable }
        return Boundary.items
    }
}
struct IntegrityContext { var isPreview = false }

