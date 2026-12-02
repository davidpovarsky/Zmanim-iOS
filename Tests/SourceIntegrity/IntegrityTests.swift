import CoreLocation
import Foundation
import WidgetKit

struct CheckFailure: Error, CustomStringConvertible { let description: String }
func expect(_ value: Bool, _ description: String) throws { if !value { throw CheckFailure(description: description) } }
func item(_ date: Date) -> ZmanItem { .init(key: "sunrise", hebrewTitle: "Synthetic", englishTitle: "Synthetic", icon: "sunrise", date: date) }
func snapshot(_ date: Date, zone: TimeZone = Boundary.zone) -> ZmanSnapshot {
    .init(cityName: Boundary.city, timeZoneID: zone.identifier, latitude: Boundary.location.coordinate.latitude,
          longitude: Boundary.location.coordinate.longitude, updatedAt: date, items: [item(date)])
}
func timeline(_ provider: ZmanProvider = ZmanProvider()) async -> Timeline<ZmanEntry> {
    await withCheckedContinuation { continuation in provider.getTimeline(in: IntegrityContext()) { continuation.resume(returning: $0) } }
}

#if FIXED
final class Clock { var date: Date; init(_ date: Date) { self.date = date } }
func date(_ string: String) -> Date { ISO8601DateFormatter().date(from: string)! }
func cached(_ at: Date, zone: TimeZone = Boundary.zone) -> ZmanSnapshot {
    var value = snapshot(at, zone: zone)
    value.locationMode = Boundary.settings.locationMode
    value.fixedCity = Boundary.settings.locationMode == .fixed ? Boundary.settings.fixedCity : nil
    return value
}
func preview(_ provider: ZmanProvider, isPreview: Bool) async -> ZmanEntry {
    await withCheckedContinuation { continuation in provider.getSnapshot(in: IntegrityContext(isPreview: isPreview)) { continuation.resume(returning: $0) } }
}
@MainActor func fixedCheck(_ name: String) async throws {
    let firstDay = date("2026-12-02T12:00:00Z")
    let nextDay = date("2026-12-03T12:00:00Z")
    let clock = Clock(firstDay)
    let dateCases: [String: (String, String, String, Bool)] = [
        "next-day": ("2026-12-02T12:00:00Z", "2026-12-03T12:00:00Z", "Asia/Jerusalem", true),
        "same-day": ("2026-12-02T12:00:00Z", "2026-12-02T16:00:00Z", "Asia/Jerusalem", false),
        "selected-midnight": ("2026-12-02T21:59:00Z", "2026-12-02T22:01:00Z", "Asia/Jerusalem", true),
        "device-midnight": ("2026-12-02T23:59:00Z", "2026-12-03T00:01:00Z", "America/New_York", false),
        "dst-short-day": ("2026-03-08T04:30:00Z", "2026-03-08T07:30:00Z", "America/New_York", true),
        "dst-long-day": ("2026-11-01T04:10:00Z", "2026-11-02T04:30:00Z", "America/New_York", false)
    ]
    let parts = name.split(separator: "-", maxSplits: 1).map(String.init)
    if parts.count == 2, let values = dateCases[parts[1]] {
        let start = date(values.0), end = date(values.1), refresh = values.3
        Boundary.zone = TimeZone(identifier: values.2)!
        try expect(TimeZone.current.secondsFromGMT(for: start) == 0, "fixture device time zone must be UTC")
        if parts[0] == "app" {
            clock.date = start; Boundary.items = [item(start)]
            let model = AppModel(now: { clock.date })
            await model.load(location: Boundary.location)
            clock.date = end; Boundary.items = [item(end)]
            await model.load(location: Boundary.location)
            try expect(Boundary.appFetches == (refresh ? 2 : 1), "app calendar-day decision incorrect")
            try expect(model.todayItems.first?.date == (refresh ? end : start), "app returned wrong day")
        } else {
            Boundary.snapshot = cached(start); Boundary.items = [item(end)]; clock.date = end
            let provider = ZmanProvider(now: { clock.date })
            let first = await timeline(provider), second = await timeline(provider)
            try expect(Boundary.widgetFetches == (refresh ? 1 : 0), "widget calendar-day decision incorrect or repeated stale success")
            try expect(first.entries.first?.snapshot?.items.first?.date == (refresh ? end : start)
                && second.entries.first?.snapshot?.items.first?.date == (refresh ? end : start), "widget returned wrong day")
        }
        return
    }

    switch name {
    case "app-empty-cache":
        Boundary.items = [item(firstDay)]
        let model = AppModel(now: { clock.date }); await model.load(location: Boundary.location)
        model.todayItems = []; await model.load(location: Boundary.location)
        try expect(Boundary.appFetches == 2 && model.todayItems.count == 1, "empty app cache did not refresh")
    case "app-fetch-failure":
        Boundary.items = [item(firstDay)]
        let model = AppModel(now: { clock.date }); await model.load(location: Boundary.location)
        let previous = Boundary.snapshot; clock.date = nextDay; Boundary.failFetch = true
        await model.load(location: Boundary.location)
        try expect(model.todayItems.isEmpty && model.errorMessage != nil, "failed app refresh still presents old rows")
        try expect(Boundary.snapshot == previous && Boundary.savedSnapshots == 1 && Boundary.schedules == 1, "failed app refresh published or scheduled")
    case "app-empty-response", "app-midnight-during-fetch":
        if name == "app-midnight-during-fetch" {
            clock.date = date("2026-12-02T21:59:00Z"); Boundary.items = [item(clock.date)]
            Boundary.onFetch = { clock.date = date("2026-12-02T22:01:00Z") }
        }
        let model = AppModel(now: { clock.date }); await model.load(location: Boundary.location)
        try expect(model.todayItems.isEmpty && model.errorMessage != nil && Boundary.savedSnapshots == 0 && Boundary.schedules == 0,
                   "app marked missing current-day data as success")
    case "app-fixed-city":
        Boundary.settings.locationMode = .fixed; Boundary.settings.fixedCity = "New York"
        Boundary.zone = TimeZone(identifier: "America/New_York")!; Boundary.city = "New York"
        Boundary.location = CLLocation(latitude: 40.7128, longitude: -74.006); Boundary.items = [item(firstDay)]
        let model = AppModel(now: { clock.date }); await model.refreshFixedCity()
        try expect(Boundary.fixedCityCalls == 1 && Boundary.currentLocationCalls == 0, "app fixed selection requested device location")
        try expect(Boundary.snapshot?.timeZoneID == Boundary.zone.identifier && Boundary.snapshot?.latitude == 40.7128
            && Boundary.snapshot?.locationMode == .fixed && Boundary.snapshot?.fixedCity == "New York", "app selected provenance lost")
    case "app-fixed-resolve-failure":
        Boundary.items = [item(firstDay)]
        let model = AppModel(now: { clock.date }); await model.load(location: Boundary.location)
        let old = Boundary.snapshot; model.settings.locationMode = .fixed; model.settings.fixedCity = "Unresolved city"
        Boundary.failResolve = true; await model.refreshFixedCity()
        try expect(model.todayItems.isEmpty && model.errorMessage != nil && Boundary.snapshot == old
            && Boundary.savedSnapshots == 1, "unresolved app fixed city kept unrelated visible rows")
    case "widget-fixed-preserved", "widget-fixed-changed", "widget-legacy-fixed", "widget-fixed-resolve-failure", "widget-fixed-empty-query":
        Boundary.settings.locationMode = .fixed; Boundary.settings.fixedCity = "New York"
        Boundary.zone = TimeZone(identifier: "America/New_York")!; Boundary.city = "New York"
        Boundary.location = CLLocation(latitude: 40.7128, longitude: -74.006)
        var old = cached(firstDay)
        if name == "widget-legacy-fixed" {
            var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
            object.removeValue(forKey: "locationMode"); object.removeValue(forKey: "fixedCity")
            old = try JSONDecoder().decode(ZmanSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
            try expect(old.locationMode == nil && old.fixedCity == nil, "legacy snapshot decode changed")
        }
        Boundary.snapshot = old; clock.date = nextDay; Boundary.items = [item(nextDay)]
        if name == "widget-fixed-preserved" {
            // Current device and resolver intentionally describe another city.
            Boundary.location = CLLocation(latitude: 31.778, longitude: 35.235); Boundary.zone = TimeZone(identifier: "Asia/Jerusalem")!
        } else if name == "widget-fixed-changed" || name == "widget-fixed-resolve-failure" {
            Boundary.settings.fixedCity = "London"; Boundary.city = "London"
            Boundary.location = CLLocation(latitude: 51.5074, longitude: -0.1278); Boundary.zone = TimeZone(identifier: "Europe/London")!
            Boundary.failResolve = name == "widget-fixed-resolve-failure"
        } else if name == "widget-fixed-empty-query" { Boundary.settings.fixedCity = "  " }
        let result = await timeline(ZmanProvider(now: { clock.date }))
        try expect(Boundary.currentLocationCalls == 0, "fixed city fell back to device location")
        if name == "widget-fixed-resolve-failure" || name == "widget-fixed-empty-query" {
            try expect(result.entries.first?.snapshot == nil && result.entries.first?.state != nil
                && Boundary.snapshot == old && Boundary.savedSnapshots == 0, "unresolved fixed city presented success")
        } else {
            let expectedLatitude = name == "widget-fixed-changed" ? 51.5074 : 40.7128
            let expectedZone = name == "widget-fixed-changed" ? "Europe/London" : "America/New_York"
            try expect(Boundary.lastFetchLocation?.coordinate.latitude == expectedLatitude && Boundary.lastFetchZone?.identifier == expectedZone,
                       "widget changed selected coordinates/time zone")
            try expect(result.entries.first?.snapshot?.locationMode == .fixed && result.entries.first?.state == nil, "fixed provenance missing")
            try expect(Boundary.fixedCityCalls == (name == "widget-fixed-preserved" ? 0 : 1), "fixed resolver selection incorrect")
        }
    case "widget-fetch-failure-retry":
        let old = cached(firstDay); Boundary.snapshot = old; clock.date = nextDay; Boundary.failFetch = true
        let provider = ZmanProvider(now: { clock.date }); let failed = await timeline(provider)
        try expect(failed.entries.first?.snapshot == nil && failed.entries.first?.state != nil && Boundary.snapshot == old
            && Boundary.savedSnapshots == 0, "failed widget refresh relabeled stale data")
        Boundary.failFetch = false; Boundary.items = [item(nextDay)]; let retried = await timeline(provider)
        try expect(Boundary.widgetFetches == 2 && retried.entries.first?.snapshot?.updatedAt == nextDay && Boundary.savedSnapshots == 1,
                   "widget did not retry failure")
    case "widget-empty-response", "widget-stale-response", "widget-midnight-during-fetch":
        let old = cached(firstDay); Boundary.snapshot = old; clock.date = nextDay
        if name == "widget-stale-response" { Boundary.items = [item(firstDay)] }
        if name == "widget-midnight-during-fetch" {
            clock.date = date("2026-12-03T21:59:00Z"); Boundary.items = [item(clock.date)]
            Boundary.onFetch = { clock.date = date("2026-12-03T22:01:00Z") }
        }
        let result = await timeline(ZmanProvider(now: { clock.date }))
        try expect(result.entries.first?.snapshot == nil && result.entries.first?.state != nil && Boundary.snapshot == old
            && Boundary.savedSnapshots == 0, "invalid current-day response marked fresh")
    case "widget-mixed-response":
        Boundary.snapshot = cached(firstDay); clock.date = nextDay
        Boundary.items = [item(firstDay), item(nextDay), item(nextDay.addingTimeInterval(86400))]
        let result = await timeline(ZmanProvider(now: { clock.date }))
        try expect(result.entries.first?.snapshot?.items == [item(nextDay)], "widget published wrong-day response rows")
    case "widget-new-current-zone", "widget-invalid-zone", "widget-empty-cache":
        Boundary.zone = TimeZone(identifier: "America/New_York")!; Boundary.city = "New York"
        clock.date = date("2026-12-03T00:01:00Z"); Boundary.items = [item(clock.date)]
        if name == "widget-invalid-zone" { var old = cached(clock.date); old.timeZoneID = "Invalid/Zone"; Boundary.snapshot = old }
        if name == "widget-empty-cache" { var old = cached(clock.date); old.items = []; Boundary.snapshot = old }
        let result = await timeline(ZmanProvider(now: { clock.date }))
        try expect(Boundary.widgetFetches == 1 && result.entries.first?.snapshot?.timeZoneID == "America/New_York",
                   "widget used device zone or reused empty/invalid cache")
        if name != "widget-empty-cache" { try expect(Boundary.currentLocationCalls == 1, "missing provenance did not resolve current location") }
    case "widget-stale-preview":
        Boundary.snapshot = cached(firstDay); clock.date = nextDay
        let provider = ZmanProvider(now: { clock.date }); let real = await preview(provider, isPreview: false)
        let demo = await preview(provider, isPreview: true)
        try expect(real.snapshot == nil && real.state != nil && demo.snapshot != nil && Boundary.savedSnapshots == 0,
                   "snapshot entrypoint presented stale cache/demo as live data")
    case "widget-location-unavailable":
        let result = await timeline(ZmanProvider(now: { clock.date }, currentLocation: { nil }))
        try expect(result.entries.first?.snapshot == nil && result.entries.first?.state != nil && Boundary.savedSnapshots == 0,
                   "unavailable location presented success")
    case "refresh-midnight-deadline":
        let zone = TimeZone(identifier: "Asia/Jerusalem")!, before = date("2026-12-02T21:59:00Z")
        try expect(ZmanCachePolicy.nextRefresh(now: before, timeZone: zone) == date("2026-12-02T22:00:00Z"),
                   "refresh deadline missed selected-zone midnight")
    default: throw CheckFailure(description: "unknown fixed check")
    }
}
#endif

@main struct IntegrityTests {
    @MainActor static func main() async {
        do {
            let name = CommandLine.arguments[1]
#if FIXED
            try await fixedCheck(name)
#else
            let now = Date()
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = Boundary.zone
            let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!
            switch name {
            case "app-next-day":
                Boundary.items = [item(now)]
                let model = AppModel()
                await model.load(location: Boundary.location)
                // Model state retained from yesterday at the same coordinates.
                model.todayItems = [item(yesterday)]; model.allItems = model.todayItems
                await model.load(location: Boundary.location)
                try expect(Boundary.appFetches == 2 && model.todayItems.first?.date == now,
                           "same-location stale day remained cached")
            case "widget-next-day":
                Boundary.snapshot = snapshot(yesterday); Boundary.items = [item(now)]
                let first = await timeline(); let second = await timeline()
                try expect(Boundary.widgetFetches > 0 && first.entries.first?.snapshot?.items.first?.date == now && second.entries.first?.snapshot?.items.first?.date == now,
                           "stale widget snapshot repeatedly returned success")
            default: throw CheckFailure(description: "unknown test")
            }
#endif
            print("PASS \(name)")
        } catch { fputs("FAIL: \(error)\n", stderr); exit(2) }
    }
}

