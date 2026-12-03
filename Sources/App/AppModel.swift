import Combine
import CoreLocation
import Foundation
import UIKit
import WidgetKit
import os

@MainActor
public final class AppModel: ObservableObject {
    private static let logger = Logger(subsystem: "com.davidpovarsky.Zmanim", category: "AppModel")

    @Published public var cityName: String = ""
    @Published public var timeZone = TimeZone.current
    @Published public var todayItems: [ZmanItem] = []
    @Published public var allItems: [ZmanItem] = []
    @Published public var calendarEvents: [JewishCalendarEvent] = []
    @Published public var settings = AppGroupStore.loadSettings()
    @Published public var locationPreferences = LocationPreferencesStore.loadPreferences()
    @Published public var activeChoice: LocationChoice = .current
    @Published public var isGPSActive: Bool = true
    @Published public var isLoading = false
    @Published public var errorMessage: String?
    @Published public var weatherModel = WeatherSceneModel()

    let locationService = LocationService()
    public private(set) var currentLocation: CLLocation?
    public private(set) var loadGeneration: Int = 0
    private var activeLoadTask: Task<Void, Never>?

    // Dedicated weather coordination to eliminate races and avoid blocking on Hebcal
    private var activeWeatherTask: Task<Void, Never>?
    private var weatherGeneration: UInt64 = 0

    public init() {
        let prefs = LocationPreferencesStore.loadPreferences()
        locationPreferences = prefs
        activeChoice = prefs.defaultChoice
        isGPSActive = prefs.defaultChoice.isCurrent

        // Populate initial display strictly from validated stored snapshot for the default choice
        let initialTarget = prefs.defaultChoice.identity
        if let snapshot = LocationSnapshotStore.loadSnapshot(for: initialTarget),
           !snapshot.items.isEmpty,
           let validZone = snapshot.validTimeZone {
            cityName = snapshot.cityName
            timeZone = validZone
            allItems = snapshot.items.filter { HebcalService.isPrimaryZman($0.key) }
            calendarEvents = snapshot.calendarEvents
            todayItems = ZmanDayResolver.itemsForDay(from: allItems, date: Date(), timeZone: validZone)
            currentLocation = CLLocation(latitude: snapshot.latitude, longitude: snapshot.longitude)
        } else {
            cityName = ""
        }

        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestMode") {
            cityName = "ירושלים"
            timeZone = TimeZone(identifier: "Asia/Jerusalem") ?? .current
            if todayItems.isEmpty {
                let now = Date()
                let cal = Calendar(identifier: .gregorian)
                let startOfDay = cal.startOfDay(for: now)
                let mockItems = [
                    ZmanItem(key: "sunrise", hebrewTitle: "זריחה", englishTitle: "Sunrise", icon: "sunrise.fill", date: startOfDay.addingTimeInterval(6 * 3600)),
                    ZmanItem(key: "sofZmanShma", hebrewTitle: "סוף זמן ק״ש", englishTitle: "Sof Zman Shma", icon: "sun.max", date: startOfDay.addingTimeInterval(9 * 3600)),
                    ZmanItem(key: "chatzot", hebrewTitle: "חצות היום", englishTitle: "Midday", icon: "sun.max.fill", date: startOfDay.addingTimeInterval(12.5 * 3600)),
                    ZmanItem(key: "sunset", hebrewTitle: "שקיעה", englishTitle: "Sunset", icon: "sunset.fill", date: startOfDay.addingTimeInterval(18.5 * 3600)),
                    ZmanItem(key: "tzeit7083deg", hebrewTitle: "צאת הכוכבים", englishTitle: "Nightfall", icon: "moon.stars.fill", date: startOfDay.addingTimeInterval(19.2 * 3600))
                ]
                todayItems = mockItems
                allItems = mockItems
            }
        }
        #endif

        NotificationCoordinator.shared.install()

        // Initiate diagnostics handshake with Widget extension via App Group
        AppGroupDiagnostics.initiateAppHandshake()

        #if DEBUG
        if !ProcessInfo.processInfo.arguments.contains("-UITestMode") {
            locationService.onLocation = { [weak self] location in
                Task { @MainActor in
                    guard let self, self.activeChoice.isCurrent else { return }
                    await self.load(location: location, isGPS: true)
                }
            }
        }
        #else
        locationService.onLocation = { [weak self] location in
            Task { @MainActor in
                guard let self, self.activeChoice.isCurrent else { return }
                await self.load(location: location, isGPS: true)
            }
        }
        #endif
    }

    public func start() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestMode") {
            Task {
                _ = try? await NotificationScheduler.requestAuthorization()
            }
            if !todayItems.isEmpty {
                cityName = "ירושלים"
                timeZone = TimeZone(identifier: "Asia/Jerusalem") ?? .current
                return
            }
            let jerusalem = CLLocation(latitude: 31.778, longitude: 35.235)
            Task {
                await load(
                    location: jerusalem,
                    preferredCity: "ירושלים",
                    preferredTimeZone: TimeZone(identifier: "Asia/Jerusalem"),
                    force: true,
                    isGPS: true
                )
            }
            return
        }
        #endif

        switch activeChoice {
        case .current:
            isGPSActive = true
            if let loc = currentLocation {
                startWeatherTask(location: loc.coordinate, cityName: cityName, timeZone: timeZone, force: false)
            }
            locationService.start()
        case .savedCity(let id):
            isGPSActive = false
            if let city = locationPreferences.city(for: id) {
                activeLoadTask?.cancel()
                loadGeneration += 1
                let gen = loadGeneration
                // Start weather fetch immediately on start
                let coord = CLLocationCoordinate2D(latitude: city.latitude, longitude: city.longitude)
                startWeatherTask(location: coord, cityName: city.name, timeZone: city.timeZone, force: false)
                activeLoadTask = Task { await loadSavedCity(city, force: false, gen: gen) }
            } else {
                activeChoice = .current
                isGPSActive = true
                locationService.start()
            }
        }

        // Reschedule notifications strictly for the persistent default choice
        Task {
            await rescheduleNotificationsForDefaultLocation()
        }
    }

    public func refresh() {
        switch activeChoice {
        case .current:
            locationService.refresh()
            Task {
                await refreshWeather(force: true)
            }
        case .savedCity(let id):
            if let city = locationPreferences.city(for: id) {
                activeLoadTask?.cancel()
                loadGeneration += 1
                let gen = loadGeneration
                let coord = CLLocationCoordinate2D(latitude: city.latitude, longitude: city.longitude)
                startWeatherTask(location: coord, cityName: city.name, timeZone: city.timeZone, force: true)
                activeLoadTask = Task { await loadSavedCity(city, force: true, gen: gen) }
            }
        }
    }

    // MARK: - Switching Locations

    /// Temporarily selects a location choice for viewing on the Home screen.
    /// Immediately cancels pending tasks, updates generation, and decouples default choice.
    public func selectActiveChoice(_ choice: LocationChoice) async {
        if choice == activeChoice {
            // If the same choice was tapped and weather is missing or unavailable, re-trigger
            if !weatherModel.isAvailable, let loc = currentLocation {
                startWeatherTask(location: loc.coordinate, cityName: cityName, timeZone: timeZone, force: false)
            }
            return
        }

        loadGeneration += 1
        let gen = loadGeneration
        activeLoadTask?.cancel()
        cancelWeatherTask()

        activeChoice = choice
        errorMessage = nil

        switch choice {
        case .current:
            isGPSActive = true
            weatherModel.resetForLocationChange()
            currentLocation = nil
            calendarEvents = []
            cityName = ""
            todayItems = []
            allItems = []

            // Check if valid cached GPS snapshot exists
            if let cached = LocationSnapshotStore.loadSnapshot(for: .gps),
               SnapshotValidator.isFresh(snapshot: cached, for: .gps, now: Date()) {
                cityName = cached.cityName
                timeZone = cached.timeZone
                allItems = cached.items.filter { HebcalService.isPrimaryZman($0.key) }
                calendarEvents = cached.calendarEvents
                todayItems = ZmanDayResolver.itemsForDay(from: allItems, date: Date(), timeZone: cached.timeZone)
                let loc = CLLocation(latitude: cached.latitude, longitude: cached.longitude)
                currentLocation = loc
                startWeatherTask(location: loc.coordinate, cityName: cached.cityName, timeZone: cached.timeZone, force: false)
            }

            locationService.start()

        case .savedCity(let id):
            isGPSActive = false
            guard let city = locationPreferences.city(for: id) else { return }
            cityName = city.name
            timeZone = city.timeZone
            calendarEvents = []
            weatherModel.resetForLocationChange()
            let coord = CLLocationCoordinate2D(latitude: city.latitude, longitude: city.longitude)
            currentLocation = CLLocation(latitude: city.latitude, longitude: city.longitude)

            // CRITICAL: Immediately launch weather task for the new target without waiting for Hebcal
            startWeatherTask(location: coord, cityName: city.name, timeZone: city.timeZone, force: false)

            let identity = LocationIdentity.savedCity(id: city.id)
            if let cached = LocationSnapshotStore.loadSnapshot(for: identity),
               SnapshotValidator.isFresh(snapshot: cached, for: identity, now: Date()) {
                allItems = cached.items.filter { HebcalService.isPrimaryZman($0.key) }
                calendarEvents = cached.calendarEvents
                todayItems = ZmanDayResolver.itemsForDay(from: allItems, date: Date(), timeZone: city.timeZone)
            } else {
                todayItems = []
                allItems = []
            }

            activeLoadTask = Task {
                await loadSavedCity(city, force: false, gen: gen)
            }
        }
    }

    /// Sets the persistent default location choice in Settings.
    /// Updates preferences immediately, reschedules notifications, and reloads widgets.
    public func setDefaultLocationChoice(_ choice: LocationChoice) async {
        locationPreferences = LocationPreferencesStore.setDefaultChoice(choice)
        WidgetCenter.shared.reloadAllTimelines()
        await rescheduleNotificationsForDefaultLocation()
    }

    public func addSavedCityThrowing(
        name: String,
        latitude: Double,
        longitude: Double,
        timeZoneID: String
    ) async throws -> SavedCity {
        let (updatedPrefs, newCity) = try LocationPreferencesStore.addCityThrowing(
            name: name,
            latitude: latitude,
            longitude: longitude,
            timeZoneID: timeZoneID
        )
        locationPreferences = updatedPrefs

        // Priority fetch: retrieve today and tomorrow immediately for instant widget responsiveness
        let cityLoc = CLLocation(latitude: latitude, longitude: longitude)
        let zone = TimeZone(identifier: timeZoneID) ?? .current
        let identity = LocationIdentity.savedCity(id: newCity.id)

        do {
            let priorityItems = try await HebcalService.fetchTodayAndTomorrow(location: cityLoc, timeZone: zone)
            if !priorityItems.isEmpty {
                let snap = ZmanSnapshot(
                    cityName: newCity.name,
                    timeZoneID: timeZoneID,
                    latitude: latitude,
                    longitude: longitude,
                    updatedAt: Date(),
                    items: priorityItems,
                    locationSignature: "\(newCity.name)-\(timeZoneID)",
                    sourceIdentity: identity
                )
                try LocationSnapshotStore.saveSnapshotThrowing(snap, for: identity)
            }
        } catch {
            Self.logger.warning("Priority snapshot fetch failed for new city \(newCity.name): \(error.localizedDescription, privacy: .public)")
        }

        // Only after preferences and snapshot are persisted do we reload timelines
        WidgetCenter.shared.reloadAllTimelines()

        // Background expansion to full 8-day dataset without blocking caller
        Task { [weak self] in
            guard let self else { return }
            if let fullItems = try? await HebcalService.fetchDays(location: cityLoc, timeZone: zone, count: 8) {
                let fullSnap = ZmanSnapshot(
                    cityName: newCity.name,
                    timeZoneID: timeZoneID,
                    latitude: latitude,
                    longitude: longitude,
                    updatedAt: Date(),
                    items: fullItems,
                    locationSignature: "\(newCity.name)-\(timeZoneID)",
                    sourceIdentity: identity
                )
                if LocationSnapshotStore.saveSnapshot(fullSnap, for: identity) {
                    // The full dataset may arrive after the first timeline
                    // refresh, so wake saved-city widgets a second time.
                    WidgetCenter.shared.reloadAllTimelines()
                } else {
                    Self.logger.error("Failed to persist complete saved-city widget snapshot")
                }
            }
        }

        return newCity
    }

    @discardableResult
    public func addSavedCity(
        name: String,
        latitude: Double,
        longitude: Double,
        timeZoneID: String
    ) async -> SavedCity {
        do {
            return try await addSavedCityThrowing(name: name, latitude: latitude, longitude: longitude, timeZoneID: timeZoneID)
        } catch {
            Self.logger.error("Failed to add saved city: \(error.localizedDescription, privacy: .public)")
            if let existing = locationPreferences.savedCities.first(where: { $0.name == name }) {
                return existing
            }
            return SavedCity(id: "", name: name, latitude: latitude, longitude: longitude, timeZoneID: timeZoneID)
        }
    }

    public func removeSavedCity(id: String) async {
        locationPreferences = LocationPreferencesStore.removeCity(id: id)
        LocationSnapshotStore.removeSnapshot(for: .savedCity(id: id))

        // If the removed city was active, revert active choice to current default
        if case .savedCity(let activeId) = activeChoice, activeId == id {
            await selectActiveChoice(locationPreferences.defaultChoice)
        }

        WidgetCenter.shared.reloadAllTimelines()
        await rescheduleNotificationsForDefaultLocation()
    }

    private func loadSavedCity(_ city: SavedCity, force: Bool, gen: Int) async {
        let identity = LocationIdentity.savedCity(id: city.id)
        if !force, let cached = LocationSnapshotStore.loadSnapshot(for: identity),
           SnapshotValidator.isFresh(snapshot: cached, for: identity, now: Date()) {
            guard gen == loadGeneration else { return }
            cityName = city.name
            timeZone = city.timeZone
            allItems = cached.items.filter { HebcalService.isPrimaryZman($0.key) }
            calendarEvents = cached.calendarEvents
            todayItems = ZmanDayResolver.itemsForDay(from: allItems, date: Date(), timeZone: city.timeZone)
            currentLocation = CLLocation(latitude: city.latitude, longitude: city.longitude)
            refreshJewishCalendar(location: currentLocation!, zone: city.timeZone, generation: gen)

            // Recompute solar context for sky if weather is already present
            let rise = ZmanDayResolver.sunrise(from: todayItems, date: Date(), timeZone: city.timeZone)
            let set = ZmanDayResolver.sunset(from: todayItems, date: Date(), timeZone: city.timeZone)
            if weatherModel.isAvailable {
                weatherModel.recomputeSkyContext(sunrise: rise, sunset: set)
            } else {
                await refreshWeather(force: force)
            }
            return
        }

        isLoading = true
        defer {
            if gen == loadGeneration {
                isLoading = false
            }
        }

        let loc = CLLocation(latitude: city.latitude, longitude: city.longitude)
        do {
            let items = try await HebcalService.fetchTodayAndTomorrow(location: loc, timeZone: city.timeZone)
            guard gen == loadGeneration else { return }

            cityName = city.name
            timeZone = city.timeZone
            allItems = items
            todayItems = ZmanDayResolver.itemsForDay(from: items, date: Date(), timeZone: city.timeZone)
            currentLocation = loc
            refreshJewishCalendar(location: loc, zone: city.timeZone, generation: gen)
            errorMessage = nil

            let snapshot = ZmanSnapshot(
                cityName: city.name,
                timeZoneID: city.timeZone.identifier,
                latitude: city.latitude,
                longitude: city.longitude,
                updatedAt: Date(),
                items: items,
                locationSignature: "\(city.name)-\(city.timeZone.identifier)",
                sourceIdentity: identity
            )
            if LocationSnapshotStore.saveSnapshot(snapshot, for: identity) {
                WidgetCenter.shared.reloadAllTimelines()
            } else {
                Self.logger.error("Saved-city snapshot persistence failed; widget cache not updated")
            }
            expandZmanimInBackground(location: loc, zone: city.timeZone, generation: gen, identity: identity)

            // If this is default location, reschedule notifications
            if case .savedCity(let defaultId) = locationPreferences.defaultChoice, defaultId == city.id {
                await NotificationScheduler.rescheduleIfAuthorized(settings: settings, items: allItems, timeZone: city.timeZone)
            }

            // Align sky context once sunrise and sunset are authentically known
            let rise = ZmanDayResolver.sunrise(from: todayItems, date: Date(), timeZone: city.timeZone)
            let set = ZmanDayResolver.sunset(from: todayItems, date: Date(), timeZone: city.timeZone)
            if weatherModel.isAvailable {
                weatherModel.recomputeSkyContext(sunrise: rise, sunset: set)
            } else {
                startWeatherTask(location: loc.coordinate, cityName: city.name, timeZone: city.timeZone, force: force)
            }
        } catch {
            guard gen == loadGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func expandZmanimInBackground(location: CLLocation, zone: TimeZone, generation: Int, identity: LocationIdentity) {
        Task { [weak self] in
            guard let self else { return }
            guard let expanded = try? await HebcalService.fetchDays(location: location, timeZone: zone, count: 8),
                  generation == self.loadGeneration else { return }
            self.allItems = expanded
            self.todayItems = ZmanDayResolver.itemsForDay(from: expanded, date: Date(), timeZone: zone)
            if var snapshot = LocationSnapshotStore.loadSnapshot(for: identity) {
                snapshot.items = expanded
                snapshot.updatedAt = Date()
                if LocationSnapshotStore.saveSnapshot(snapshot, for: identity) {
                    WidgetCenter.shared.reloadAllTimelines()
                }
            }
            if self.activeChoice == self.locationPreferences.defaultChoice {
                await NotificationScheduler.rescheduleIfAuthorized(settings: self.settings, items: expanded, timeZone: zone)
            }
        }
    }

    private func refreshJewishCalendar(location: CLLocation, zone: TimeZone, generation: Int) {
        let israel = (29.0...34.0).contains(location.coordinate.latitude)
            && (34.0...36.0).contains(location.coordinate.longitude)
        Task { [weak self] in
            guard let self else { return }
            do {
                let events = try await JewishCalendarService.fetch(location: location, timeZone: zone, israel: israel)
                guard generation == self.loadGeneration else { return }
                self.calendarEvents = events
                // Keep the main zmanim timeline stable. Calendar events are presented
                // separately and must not become arbitrary next-zman candidates.
                let identity = self.activeChoice.identity
                if var snapshot = LocationSnapshotStore.loadSnapshot(for: identity) {
                    snapshot.calendarEvents = events
                    if LocationSnapshotStore.saveSnapshot(snapshot, for: identity) {
                        WidgetCenter.shared.reloadAllTimelines()
                    }
                }
            } catch {
                Self.logger.warning("Jewish calendar fetch failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: - Weather Coordination

    public func cancelWeatherTask() {
        activeWeatherTask?.cancel()
        activeWeatherTask = nil
    }

    public func startWeatherTask(
        location: CLLocationCoordinate2D,
        cityName: String,
        timeZone: TimeZone,
        force: Bool = false
    ) {
        weatherGeneration &+= 1
        let gen = weatherGeneration
        activeWeatherTask?.cancel()

        activeWeatherTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let rise = ZmanDayResolver.sunrise(from: self.todayItems, date: Date(), timeZone: timeZone)
            let set = ZmanDayResolver.sunset(from: self.todayItems, date: Date(), timeZone: timeZone)
            await self.weatherModel.update(
                location: location,
                cityName: cityName,
                timeZone: timeZone,
                now: Date(),
                sunrise: rise,
                sunset: set,
                force: force
            )
            guard gen == self.weatherGeneration else { return }
            if self.weatherModel.isAvailable, let condition = self.weatherModel.condition {
                NotificationSkyState(
                    condition: String(describing: condition.skyCondition),
                    cloudCover: self.weatherModel.cloudCover,
                    latitude: location.latitude,
                    longitude: location.longitude,
                    updatedAt: Date()
                ).save()
            }
        }
    }

    public func refreshWeather(force: Bool = false) async {
        guard let location = currentLocation else { return }
        startWeatherTask(
            location: location.coordinate,
            cityName: cityName,
            timeZone: timeZone,
            force: force
        )
    }

    /// Selects a location from search. Only sets activeChoice, does NOT alter defaultChoice.
    public func selectFixedLocation(_ resolved: ResolvedLocation) async {
        let city = await addSavedCity(
            name: resolved.displayName,
            latitude: resolved.latitude,
            longitude: resolved.longitude,
            timeZoneID: resolved.timeZoneID
        )
        if !city.id.isEmpty {
            await selectActiveChoice(.savedCity(id: city.id))
        }
    }

    public func load(
        location: CLLocation,
        preferredCity: String? = nil,
        preferredTimeZone: TimeZone? = nil,
        force: Bool = false,
        isGPS: Bool = true,
        sourceKey: String? = nil
    ) async {
        loadGeneration += 1
        let gen = loadGeneration

        if !force, let currentLocation, currentLocation.distance(from: location) < 100 {
            var cal = Calendar(identifier: .gregorian)
            let checkZone = preferredTimeZone ?? timeZone
            cal.timeZone = checkZone
            let isCurrentDay = todayItems.first.map { cal.isDate($0.date, inSameDayAs: Date()) } ?? false
            if isCurrentDay && !todayItems.isEmpty {
                await refreshWeather(force: force)
                return
            }
        }

        isLoading = true
        defer {
            if gen == loadGeneration {
                isLoading = false
            }
        }

        var resolvedLocality: String? = preferredCity
        var resolvedZone: TimeZone? = preferredTimeZone

        if isGPS {
            let description = await locationService.describe(location)
            guard gen == loadGeneration else { return }
            if let city = description.city, !city.isEmpty {
                resolvedLocality = city
                let localityInfo = VerifiedLocality(
                    name: city,
                    latitude: location.coordinate.latitude,
                    longitude: location.coordinate.longitude,
                    timeZoneID: (description.timeZone ?? timeZone).identifier,
                    localeIdentifier: Locale.autoupdatingCurrent.identifier
                )
                VerifiedLocalityStore.save(localityInfo)
            } else {
                resolvedLocality = VerifiedLocalityStore.load(for: location.coordinate)?.name
            }
            resolvedZone = description.timeZone ?? preferredTimeZone ?? timeZone
        }

        let city = resolvedLocality ?? ""
        let zone = resolvedZone ?? timeZone

        // Launch weather task immediately as soon as coordinates and zone are determined
        startWeatherTask(location: location.coordinate, cityName: city, timeZone: zone, force: force)

        do {
            let items = try await HebcalService.fetchTodayAndTomorrow(location: location, timeZone: zone)
            guard gen == loadGeneration else { return }

            cityName = city
            timeZone = zone
            allItems = items
            currentLocation = location
            refreshJewishCalendar(location: location, zone: zone, generation: gen)
            isGPSActive = isGPS
            errorMessage = nil

            todayItems = ZmanDayResolver.itemsForDay(from: items, date: Date(), timeZone: zone)

            let identity: LocationIdentity = isGPS ? .gps : (sourceKey.flatMap { $0.hasPrefix("city_") ? .savedCity(id: String($0.dropFirst("city_".count))) : nil } ?? .gps)
            let snapshot = ZmanSnapshot(
                cityName: city,
                timeZoneID: zone.identifier,
                latitude: location.coordinate.latitude,
                longitude: location.coordinate.longitude,
                updatedAt: Date(),
                items: items,
                locationSignature: isGPS ? "current" : "\(city)-\(zone.identifier)",
                sourceIdentity: identity
            )
            LocationSnapshotStore.saveSnapshot(snapshot, for: identity)
            WidgetCenter.shared.reloadAllTimelines()
            expandZmanimInBackground(location: location, zone: zone, generation: gen, identity: identity)

            // If the loaded location is the persistent default location, reschedule notifications
            let isDefaultLocation: Bool
            switch locationPreferences.defaultChoice {
            case .current:
                isDefaultLocation = isGPS
            case .savedCity(let id):
                isDefaultLocation = (identity == .savedCity(id: id))
            }
            if isDefaultLocation {
                await NotificationScheduler.rescheduleIfAuthorized(settings: settings, items: allItems, timeZone: zone)
            }

            // Recompute solar context for sky once authentic sunrise/sunset arrive
            let rise = ZmanDayResolver.sunrise(from: todayItems, date: Date(), timeZone: zone)
            let set = ZmanDayResolver.sunset(from: todayItems, date: Date(), timeZone: zone)
            if weatherModel.isAvailable {
                weatherModel.recomputeSkyContext(sunrise: rise, sunset: set)
            }
        } catch {
            guard gen == loadGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    public func checkDayRollover(now: Date = Date()) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone

        let currentDayItems = ZmanDayResolver.itemsForDay(from: allItems, date: now, timeZone: timeZone)

        let isTodayCurrent: Bool
        if let firstToday = todayItems.first {
            isTodayCurrent = cal.isDate(firstToday.date, inSameDayAs: now)
        } else {
            isTodayCurrent = false
        }

        if !isTodayCurrent || todayItems.count != currentDayItems.count {
            todayItems = currentDayItems

            let futureCount = allItems.filter { $0.date > now }.count
            if futureCount < 15, let currentLocation {
                Task {
                    await load(
                        location: currentLocation,
                        preferredCity: cityName.isEmpty ? nil : cityName,
                        preferredTimeZone: timeZone,
                        force: true,
                        isGPS: isGPSActive,
                        sourceKey: activeChoice.storageKey
                    )
                }
            } else {
                WidgetCenter.shared.reloadAllTimelines()
                let rise = ZmanDayResolver.sunrise(from: todayItems, date: now, timeZone: timeZone)
                let set = ZmanDayResolver.sunset(from: todayItems, date: now, timeZone: timeZone)
                if let loc = currentLocation?.coordinate {
                    startWeatherTask(location: loc, cityName: cityName, timeZone: timeZone, force: false)
                }
            }
        }
    }

    public func rescheduleNotificationsForDefaultLocation() async {
        guard settings.rules.contains(where: \.isEnabled) || settings.specialDaysMasterEnabled else { return }
        guard (try? await NotificationScheduler.requestAuthorization()) == true else { return }

        let defaultIdentity = locationPreferences.defaultChoice.identity
        if let defaultSnapshot = LocationSnapshotStore.loadSnapshot(for: defaultIdentity),
           !defaultSnapshot.items.isEmpty,
           let defaultZone = defaultSnapshot.validTimeZone {
            await NotificationScheduler.schedule(
                settings: settings,
                items: defaultSnapshot.items,
                timeZone: defaultZone
            )
        } else if case .current = locationPreferences.defaultChoice, isGPSActive, !allItems.isEmpty {
            await NotificationScheduler.schedule(
                settings: settings,
                items: allItems,
                timeZone: timeZone
            )
        }
    }

    func settingsBackup() -> ZmanimSettingsBackup {
        ZmanimSettingsBackup(
            settings: settings,
            locations: locationPreferences,
            quickReminderEnabled: AppGroupStore.quickReminderEnabled
        )
    }

    func importSettingsBackup(_ backup: ZmanimSettingsBackup) async throws {
        let current: LocationPreferences
        switch LocationPreferencesStore.loadPreferencesResult() {
        case .loaded(let preferences):
            current = preferences
        case .noPreferencesYet:
            current = LocationPreferences()
        case .storeUnavailable:
            throw LocationStoreError.storeUnavailable
        case .corruptData(let reason):
            throw LocationStoreError.corruptData(reason)
        }

        let preferences = backup.mergingLocations(into: current)
        try LocationPreferencesStore.savePreferencesThrowing(
            preferences, updating: backup.mergingSettings(into: settings)
        )
        AppGroupStore.quickReminderEnabled = backup.quickReminderEnabled
        settings = AppGroupStore.loadSettings()
        locationPreferences = preferences
        WidgetCenter.shared.reloadAllTimelines()
        await selectActiveChoice(preferences.defaultChoice)
        await rescheduleNotificationsForDefaultLocation()
    }

    public func saveSettings() async {
        AppGroupStore.saveSettings(settings)
        await rescheduleNotificationsForDefaultLocation()
    }

    public func sendTestNotification() async {
        var bgTask: UIBackgroundTaskIdentifier = .invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "sendTestNotification") {
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
                bgTask = .invalid
            }
        }
        defer {
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
                bgTask = .invalid
            }
        }
        if (try? await NotificationScheduler.requestAuthorization()) == true {
            await NotificationScheduler.sendTestNotification()
        }
    }
}
