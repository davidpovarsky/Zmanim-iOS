import ActivityKit
import Foundation

@MainActor
enum LiveActivityManager {
    enum ActivityError: Error {
        case unavailable
        case expired
    }

    static var isTracking: Bool {
        !runningActivities.isEmpty
    }

    private static var runningActivities: [Activity<ZmanimActivityAttributes>] {
        Activity<ZmanimActivityAttributes>.activities.filter { activity in
            activity.activityState == .active || activity.activityState == .stale
        }
    }

    static func start(for item: ZmanItem, cityName: String) throws {
        guard !isTracking else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { throw ActivityError.unavailable }
        guard item.date > .now else { throw ActivityError.expired }

        let attributes = ZmanimActivityAttributes(cityName: cityName)
        let state = ZmanimActivityAttributes.ContentState(
            title: item.displayTitle,
            targetDate: item.date,
            icon: item.icon
        )
        _ = try Activity<ZmanimActivityAttributes>.request(
            attributes: attributes,
            content: ActivityContent(state: state, staleDate: item.date),
            pushType: nil
        )
    }

    static func endExpired(at date: Date) async {
        for activity in runningActivities where activity.content.state.targetDate <= date {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    static func endAll() async {
        for activity in runningActivities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
