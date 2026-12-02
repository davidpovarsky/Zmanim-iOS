import AppIntents
import Foundation
import UserNotifications
import WidgetKit

struct ToggleQuickReminderIntent: AppIntent {
    static var title: LocalizedStringResource = "widget.intent.toggle_reminder_title"
    static var isDiscoverable: Bool { false }

    @Parameter(title: "widget.intent.reminder_identifier")
    var notificationID: String

    @Parameter(title: "widget.intent.reminder_title")
    var notificationTitle: String

    @Parameter(title: "widget.intent.reminder_body")
    var notificationBody: String

    @Parameter(title: "widget.intent.reminder_date")
    var targetDate: Date

    @Parameter(title: "widget.intent.reminder_enabled")
    var shouldSchedule: Bool

    init() {}

    init(identifier: String, title: String, body: String, date: Date, shouldSchedule: Bool) {
        self.notificationID = identifier
        self.notificationTitle = title
        self.notificationBody = body
        self.targetDate = date
        self.shouldSchedule = shouldSchedule
    }

    private static let identifierPrefix = "zmanim.quick."

    static func identifier(for item: ZmanItem, locationKey: String) -> String {
        identifierPrefix + locationKey + "." + item.id
    }

    static func pendingIdentifiers() async -> Set<String> {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard isAuthorized(settings.authorizationStatus) else { return [] }
        let requests = await center.pendingNotificationRequests()
        return Set(requests.map(\.identifier).filter { $0.hasPrefix(identifierPrefix) })
    }

    func perform() async throws -> some IntentResult {
        defer { WidgetCenter.shared.reloadTimelines(ofKind: "ZmanimWidget") }
        guard notificationID.hasPrefix(Self.identifierPrefix) else { throw ReminderError.invalid }

        let center = UNUserNotificationCenter.current()
        if shouldSchedule {
            let settings = await center.notificationSettings()
            guard Self.isAuthorized(settings.authorizationStatus) else { throw ReminderError.permission }
            let request = try Self.makeRequest(
                identifier: notificationID,
                title: notificationTitle,
                body: notificationBody,
                date: targetDate,
                now: .now
            )
            do {
                try await center.add(request)
            } catch {
                throw ReminderError.failed
            }
        } else {
            center.removePendingNotificationRequests(withIdentifiers: [notificationID])
        }
        return .result()
    }

    static func makeRequest(
        identifier: String,
        title: String,
        body: String,
        date: Date,
        now: Date
    ) throws -> UNNotificationRequest {
        let interval = date.timeIntervalSince(now)
        guard interval >= 1 else { throw ReminderError.expired }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        return UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        )
    }

    private static func isAuthorized(_ status: UNAuthorizationStatus) -> Bool {
        status == .authorized || status == .provisional || status == .ephemeral
    }

    private enum ReminderError: LocalizedError {
        case invalid, expired, permission, failed

        var errorDescription: String? {
            switch self {
            case .invalid, .expired:
                NSLocalizedString("widget.reminder.expired", comment: "")
            case .permission:
                NSLocalizedString("widget.reminder.permission", comment: "")
            case .failed:
                NSLocalizedString("widget.reminder.failed", comment: "")
            }
        }
    }
}

struct OpenZmanimIntent: AppIntent {
    static var title: LocalizedStringResource = LocalizedStringResource("widget.intent.open_zmanim_title")
    static var openAppWhenRun = true
    func perform() async throws -> some IntentResult {
        .result()
    }
}
