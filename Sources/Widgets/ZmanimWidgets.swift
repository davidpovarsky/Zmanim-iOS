import ActivityKit
import AppIntents
import CoreLocation
import SwiftUI
import WidgetKit

struct ZmanEntry: TimelineEntry {
    let date: Date
    let snapshot: ZmanSnapshot?
    let state: String?

    var next: ZmanItem? {
        snapshot?.items.first(where: { $0.date > date })
    }
}

final class WidgetLocationLoader: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation?, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }


    @MainActor static func load() async -> CLLocation? {
        let loader = WidgetLocationLoader()
        return await loader.location()
    }

    @MainActor static func resolve(city: String) async throws -> (location: CLLocation, city: String, timeZone: TimeZone) {
        let places = try await CLGeocoder().geocodeAddressString(city, in: nil, preferredLocale: Locale(identifier: "he_IL"))
        guard let place = places.first, let location = place.location, let zone = place.timeZone else {
            throw CLError(.geocodeFoundNoResult)
        }
        return (location, place.locality ?? place.name ?? city, zone)
    }

    @MainActor static func describe(_ location: CLLocation) async throws -> (city: String, timeZone: TimeZone) {
        let places = try await CLGeocoder().reverseGeocodeLocation(location, preferredLocale: Locale(identifier: "he_IL"))
        guard let place = places.first, let zone = place.timeZone else { throw CLError(.geocodeFoundNoResult) }
        return (place.locality ?? place.subLocality ?? place.administrativeArea ?? "המיקום הנוכחי", zone)
    }

    func location() async -> CLLocation? {
        guard CLLocationManager.locationServicesEnabled() else { return nil }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            manager.requestLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        continuation?.resume(returning: locations.last)
        continuation = nil
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        continuation?.resume(returning: nil)
        continuation = nil
    }
}

struct ZmanProvider: TimelineProvider {
    var now: () -> Date = Date.init
    var currentLocation: () async -> CLLocation? = { await WidgetLocationLoader.load() }
    var resolveFixedCity: (String) async throws -> (location: CLLocation, city: String, timeZone: TimeZone) = {
        try await WidgetLocationLoader.resolve(city: $0)
    }
    var describeLocation: (CLLocation) async throws -> (city: String, timeZone: TimeZone) = {
        try await WidgetLocationLoader.describe($0)
    }
    var fetchItems: (CLLocation, TimeZone) async throws -> [ZmanItem] = {
        try await WidgetHebcal.fetch(location: $0, timeZone: $1)
    }

    func placeholder(in context: Context) -> ZmanEntry {
        ZmanEntry(date: now(), snapshot: demoSnapshot, state: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (ZmanEntry) -> Void) {
        let date = now()
        let settings = AppGroupStore.loadSettings()
        if let cached = AppGroupStore.loadSnapshot(),
           ZmanCachePolicy.matchesSelection(cached, settings: settings),
           ZmanCachePolicy.hasValidCoordinates(cached), ZmanCachePolicy.isFresh(cached, now: date) {
            completion(ZmanEntry(date: date, snapshot: cached, state: nil))
        } else if context.isPreview {
            completion(ZmanEntry(date: date, snapshot: demoSnapshot, state: nil))
        } else {
            completion(ZmanEntry(date: date, snapshot: nil, state: "פתח את האפליקציה לרענון"))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ZmanEntry>) -> Void) {
        Task {
            let requestDate = now()
            let settings = AppGroupStore.loadSettings()
            let cached = AppGroupStore.loadSnapshot()
            if let cached, ZmanCachePolicy.matchesSelection(cached, settings: settings),
               ZmanCachePolicy.hasValidCoordinates(cached), ZmanCachePolicy.isFresh(cached, now: requestDate) {
                completion(freshTimeline(cached, date: requestDate))
                return
            }

            do {
                let location: CLLocation
                let city: String
                let zone: TimeZone
                if let cached, ZmanCachePolicy.matchesSelection(cached, settings: settings),
                   ZmanCachePolicy.hasValidCoordinates(cached), let cachedZone = TimeZone(identifier: cached.timeZoneID) {
                    // Refresh the selected city at its original coordinates and
                    // time zone. A fixed-city cache must never become device-local.
                    location = CLLocation(latitude: cached.latitude, longitude: cached.longitude)
                    city = cached.cityName
                    zone = cachedZone
                } else if settings.locationMode == .fixed {
                    let query = settings.fixedCity.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !query.isEmpty else { throw ZmanCachePolicy.RefreshError.noCurrentDayData }
                    let selected = try await resolveFixedCity(query)
                    location = selected.location
                    city = selected.city
                    zone = selected.timeZone
                } else {
                    guard let current = await currentLocation() else { throw ZmanCachePolicy.RefreshError.noCurrentDayData }
                    let description = try await describeLocation(current)
                    location = current
                    city = description.city
                    zone = description.timeZone
                }

                let items = try await fetchItems(location, zone)
                let completedAt = now()
                let today = ZmanCachePolicy.itemsForDay(items, timeZone: zone, now: completedAt)
                guard !today.isEmpty else { throw ZmanCachePolicy.RefreshError.noCurrentDayData }
                let snapshot = ZmanSnapshot(cityName: city, timeZoneID: zone.identifier,
                    latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                    updatedAt: completedAt, items: today, locationMode: settings.locationMode,
                    fixedCity: settings.locationMode == .fixed ? settings.fixedCity : nil)
                AppGroupStore.saveSnapshot(snapshot)
                completion(freshTimeline(snapshot, date: completedAt))
            } catch {
                // Keep the stored cache untouched. Failure cannot relabel its
                // old rows/updatedAt as today's successful timeline.
                let failedAt = now()
                completion(Timeline(entries: [ZmanEntry(date: failedAt, snapshot: nil,
                    state: "זמני היום אינם מעודכנים. פתח את האפליקציה לרענון")],
                    policy: .after(failedAt.addingTimeInterval(600))))
            }
        }
    }

    private func freshTimeline(_ snapshot: ZmanSnapshot, date: Date) -> Timeline<ZmanEntry> {
        Timeline(entries: [ZmanEntry(date: date, snapshot: snapshot, state: nil)],
                 policy: .after(ZmanCachePolicy.nextRefresh(now: date, timeZone: snapshot.timeZone)))
    }

    private var demoSnapshot: ZmanSnapshot {
        let date = now()
        return ZmanSnapshot(
            cityName: "זמנים",
            timeZoneID: TimeZone.current.identifier,
            latitude: 0,
            longitude: 0,
            updatedAt: date,
            items: [
                ZmanItem(key: "sunrise", hebrewTitle: "הנץ החמה", englishTitle: "Sunrise", icon: "sunrise.fill", date: date.addingTimeInterval(-7200)),
                ZmanItem(key: "sunset", hebrewTitle: "שקיעה", englishTitle: "Sunset", icon: "sunset.fill", date: date.addingTimeInterval(7200))
            ]
        )
    }
}

enum WidgetHebcal {
    private struct Response: Decodable { let times: [String: String] }
    private static let definitions: [ZmanDefinition] = [
        .init(key: "alotHaShachar", hebrewTitle: "עלות השחר", englishTitle: "Alot HaShachar", icon: "moon.stars.fill"),
        .init(key: "sunrise", hebrewTitle: "הנץ החמה", englishTitle: "Sunrise", icon: "sunrise.fill"),
        .init(key: "sofZmanShma", hebrewTitle: "סוף זמן ק״ש", englishTitle: "Latest Shema", icon: "book.closed.fill"),
        .init(key: "sofZmanTfilla", hebrewTitle: "סוף זמן תפילה", englishTitle: "Latest Shacharit", icon: "clock.fill"),
        .init(key: "chatzot", hebrewTitle: "חצות היום", englishTitle: "Chatzot", icon: "sun.max.fill"),
        .init(key: "minchaGedola", hebrewTitle: "מנחה גדולה", englishTitle: "Mincha Gedola", icon: "sun.haze.fill"),
        .init(key: "minchaKetana", hebrewTitle: "מנחה קטנה", englishTitle: "Mincha Ketana", icon: "sun.haze.fill"),
        .init(key: "plagHaMincha", hebrewTitle: "פלג המנחה", englishTitle: "Plag HaMincha", icon: "sunset.fill"),
        .init(key: "sunset", hebrewTitle: "שקיעה", englishTitle: "Sunset", icon: "sunset.fill"),
        .init(key: "tzeit7083deg", hebrewTitle: "צאת הכוכבים", englishTitle: "Tzeit", icon: "moon.fill")
    ]

    static func fetch(location: CLLocation, timeZone: TimeZone) async throws -> [ZmanItem] {
        var components = URLComponents(string: "https://www.hebcal.com/zmanim")!
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        components.queryItems = [
            .init(name: "cfg", value: "json"),
            .init(name: "latitude", value: String(format: "%.6f", location.coordinate.latitude)),
            .init(name: "longitude", value: String(format: "%.6f", location.coordinate.longitude)),
            .init(name: "tzid", value: timeZone.identifier),
            .init(name: "date", value: formatter.string(from: .now)),
            .init(name: "sec", value: "1")
        ]
        let (data, _) = try await URLSession.shared.data(from: components.url!)
        let response = try JSONDecoder().decode(Response.self, from: data)
        let parser = ISO8601DateFormatter()
        return definitions.compactMap { definition in
            guard let raw = response.times[definition.key], let date = parser.date(from: raw) else { return nil }
            return ZmanItem(key: definition.key, hebrewTitle: definition.hebrewTitle, englishTitle: definition.englishTitle, icon: definition.icon, date: date)
        }.sorted { $0.date < $1.date }
    }
}

struct ZmanimWidget: Widget {
    let kind = "ZmanimWidget"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ZmanProvider()) { entry in
            ZmanWidgetView(entry: entry)
                .containerBackground(Color(red: 0.972, green: 0.966, blue: 0.936), for: .widget)
        }
        .configurationDisplayName("זמני היום")
        .description("הזמן הבא ומסלול השמש.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge, .accessoryInline, .accessoryCircular, .accessoryRectangular])
    }
}

struct ZmanWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ZmanEntry

    var body: some View {
        switch family {
        case .accessoryInline:
            Text(inlineText)
        case .accessoryCircular:
            Gauge(value: progress) { Image(systemName: "sun.max.fill") }
                .gaugeStyle(.accessoryCircularCapacity)
        case .accessoryRectangular:
            VStack(alignment: .leading) {
                Text(entry.next?.hebrewTitle ?? "זמנים").bold()
                Text(nextTime).monospacedDigit()
                if let next = entry.next { Text(next.date, style: .relative).font(.caption2) }
            }
        case .systemSmall:
            small
        case .systemMedium:
            medium
        default:
            large
        }
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("זמני היום").font(.headline)
            Spacer()
            Image(systemName: entry.next?.icon ?? "sun.max.fill").font(.title2).foregroundStyle(.orange)
            Text(entry.next?.hebrewTitle ?? entry.state ?? "טוען…").font(.headline)
            Text(nextTime).font(.title.monospacedDigit().bold())
            Button(intent: ToggleQuickReminderIntent()) {
                Image(systemName: AppGroupStore.quickReminderEnabled ? "bell.fill" : "bell")
            }
        }
    }

    private var medium: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.snapshot?.cityName ?? "זמני היום").font(.caption).foregroundStyle(.secondary)
                Text(entry.next?.hebrewTitle ?? entry.state ?? "טוען…").font(.title3.bold())
                Text(nextTime).font(.title.monospacedDigit().bold())
                if let next = entry.next { Text(next.date, style: .relative).font(.caption).foregroundStyle(.orange) }
            }
            Spacer()
            SolarMini(snapshot: entry.snapshot, now: entry.date).frame(width: 150, height: 90)
        }
    }

    private var large: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("זמני היום").font(.title2.bold())
                Spacer()
                Text(entry.snapshot?.cityName ?? "").foregroundStyle(.secondary)
            }
            SolarMini(snapshot: entry.snapshot, now: entry.date).frame(height: 110)
            if let snapshot = entry.snapshot {
                ForEach(Array(snapshot.items.filter { $0.date > entry.date }.prefix(5))) { item in
                    HStack {
                        Image(systemName: item.icon).frame(width: 25)
                        Text(item.hebrewTitle)
                        Spacer()
                        Text(time(item.date)).monospacedDigit()
                    }
                }
            } else {
                ContentUnavailableView("אין עדיין נתונים", systemImage: "location.slash", description: Text(entry.state ?? "פתח את האפליקציה לרענון"))
            }
            Spacer()
        }
    }

    private var inlineText: String { "\(entry.next?.hebrewTitle ?? "זמנים") \(nextTime)" }
    private var nextTime: String { entry.next.map { time($0.date) } ?? "--:--" }

    private func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = entry.snapshot?.timeZone ?? .current
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private var progress: Double {
        guard let sunrise = entry.snapshot?.items.first(where: { $0.key == "sunrise" })?.date,
              let sunset = entry.snapshot?.items.first(where: { $0.key == "sunset" })?.date,
              sunset > sunrise else { return 0 }
        return min(max(entry.date.timeIntervalSince(sunrise) / sunset.timeIntervalSince(sunrise), 0), 1)
    }
}

private struct SolarMini: View {
    let snapshot: ZmanSnapshot?
    let now: Date

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: geometry.size.width - 8, y: geometry.size.height - 8))
                    path.addQuadCurve(
                        to: CGPoint(x: 8, y: geometry.size.height - 8),
                        control: CGPoint(x: geometry.size.width / 2, y: -geometry.size.height / 2)
                    )
                }
                .stroke(.secondary.opacity(0.25), lineWidth: 2)

                Circle()
                    .fill(.orange)
                    .frame(width: 18, height: 18)
                    .position(
                        x: geometry.size.width * (1 - CGFloat(progress)),
                        y: max(10, geometry.size.height - 8 - sin(.pi * progress) * (geometry.size.height - 20))
                    )
            }
        }
    }

    private var progress: Double {
        guard let sunrise = snapshot?.items.first(where: { $0.key == "sunrise" })?.date,
              let sunset = snapshot?.items.first(where: { $0.key == "sunset" })?.date,
              sunset > sunrise else { return 0 }
        return min(max(now.timeIntervalSince(sunrise) / sunset.timeIntervalSince(sunrise), 0), 1)
    }
}

struct ZmanimLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ZmanimActivityAttributes.self) { context in
            HStack {
                Image(systemName: context.state.icon).foregroundStyle(.orange)
                VStack(alignment: .leading) {
                    Text(context.state.title).bold()
                    Text(timerInterval: Date()...context.state.targetDate, countsDown: true).monospacedDigit()
                }
                Spacer()
                Text(context.attributes.cityName).font(.caption).foregroundStyle(.secondary)
            }
            .padding()
            .activityBackgroundTint(.zmanBackground)
            .activitySystemActionForegroundColor(.zmanIndigo)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: context.state.icon).foregroundStyle(.orange) }
                DynamicIslandExpandedRegion(.center) { Text(context.state.title).bold() }
                DynamicIslandExpandedRegion(.trailing) { Text(timerInterval: Date()...context.state.targetDate, countsDown: true).monospacedDigit() }
                DynamicIslandExpandedRegion(.bottom) { Text(context.attributes.cityName).font(.caption) }
            } compactLeading: {
                Image(systemName: context.state.icon)
            } compactTrailing: {
                Text(timerInterval: Date()...context.state.targetDate, countsDown: true).monospacedDigit().frame(width: 48)
            } minimal: {
                Image(systemName: "sun.max.fill")
            }
        }
    }
}

@main
struct ZmanimWidgetBundle: WidgetBundle {
    var body: some Widget {
        ZmanimWidget()
        ZmanimLiveActivityWidget()
    }
}
