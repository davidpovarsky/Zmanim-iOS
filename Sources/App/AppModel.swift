import Combine
import CoreLocation
import Foundation
import WidgetKit

@MainActor final class AppModel: ObservableObject {
    @Published var cityName = "מאתר מיקום…"
    @Published var timeZone = TimeZone.current
    @Published var todayItems: [ZmanItem] = []
    @Published var allItems: [ZmanItem] = []
    @Published var settings = AppGroupStore.loadSettings()
    @Published var isLoading = false
    @Published var errorMessage: String?

    let locationService = LocationService()
    private var currentLocation: CLLocation?
    private var currentSnapshot: ZmanSnapshot?
    private let now: () -> Date

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
        NotificationCoordinator.shared.install()
        locationService.onLocation = { [weak self] location in
            Task { @MainActor in await self?.load(location: location) }
        }
    }

    func start() {
        if settings.locationMode == .fixed && !settings.fixedCity.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Task { await refreshFixedCity() }
        } else { locationService.start() }
    }

    func refresh() {
        if settings.locationMode == .fixed { Task { await refreshFixedCity() } }
        else { locationService.refresh() }
    }

    func refreshFixedCity() async {
        let query = settings.fixedCity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            errorMessage = "הקלד עיר קבועה או בחר במיקום הנוכחי."
            clearInvalidVisibleItems()
            return
        }
        do {
            let resolved = try await locationService.resolve(city: query)
            await load(location: resolved.location, preferredCity: resolved.city, preferredTimeZone: resolved.timeZone, force: true)
        } catch {
            errorMessage = "לא הצלחנו למצוא את העיר שבחרת."
            clearInvalidVisibleItems()
        }
    }

    func load(location: CLLocation, preferredCity: String? = nil, preferredTimeZone: TimeZone? = nil, force: Bool = false) async {
        let requestDate = now()
        if !force, let currentLocation, currentLocation.distance(from: location) < 100,
           let currentSnapshot, !todayItems.isEmpty,
           preferredTimeZone.map({ $0.identifier == currentSnapshot.timeZoneID }) ?? true,
           ZmanCachePolicy.matchesSelection(currentSnapshot, settings: settings),
           ZmanCachePolicy.isFresh(currentSnapshot, now: requestDate) { return }

        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        let selectedSettings = settings
        let description = await locationService.describe(location)
        let city = preferredCity ?? description.city
        let zone = preferredTimeZone ?? description.timeZone
        do {
            let items = try await HebcalService.fetchDays(location: location, timeZone: zone, starting: requestDate, count: 8)
            let completedAt = now()
            let today = ZmanCachePolicy.itemsForDay(items, timeZone: zone, now: completedAt)
            guard !today.isEmpty else { throw ZmanCachePolicy.RefreshError.noCurrentDayData }
            let snapshot = ZmanSnapshot(cityName: city, timeZoneID: zone.identifier,
                latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                updatedAt: completedAt, items: today, locationMode: selectedSettings.locationMode,
                fixedCity: selectedSettings.locationMode == .fixed ? selectedSettings.fixedCity : nil)
            cityName = city
            timeZone = zone
            allItems = items
            todayItems = today
            currentLocation = location
            currentSnapshot = snapshot
            AppGroupStore.saveSnapshot(snapshot)
            WidgetCenter.shared.reloadAllTimelines()
            await NotificationScheduler.rescheduleIfAuthorized(settings: settings, items: allItems, timeZone: zone)
        } catch {
            errorMessage = error.localizedDescription
            // Retain the last saved snapshot for diagnostics/retry, without
            // presenting a previous day's rows as today's successful refresh.
            clearInvalidVisibleItems()
        }
    }

    private func clearInvalidVisibleItems() {
        guard let currentSnapshot, ZmanCachePolicy.matchesSelection(currentSnapshot, settings: settings),
              ZmanCachePolicy.isFresh(currentSnapshot, now: now()) else { todayItems = []; return }
    }

    func saveSettings() async {
        AppGroupStore.saveSettings(settings)
        if settings.locationMode == .fixed { await refreshFixedCity() }
        else if let currentLocation { await load(location: currentLocation, force: true) }
        else { locationService.start() }
        if settings.rules.contains(where: \.isEnabled) {
            if (try? await NotificationScheduler.requestAuthorization()) == true {
                await NotificationScheduler.schedule(settings: settings, items: allItems, timeZone: timeZone)
            }
        }
    }

    func sendTestNotification() async {
        if (try? await NotificationScheduler.requestAuthorization()) == true { await NotificationScheduler.sendTestNotification() }
    }
}
