actor NotificationScheduleQueue {
    private var tail: Task<Void, Never>?

    // The notification center suspends while reading and adding requests.
    // Queue the whole replacement so no earlier settings can be restored by an overlapping edit.
    func enqueue(_ replacement: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        let previous = tail
        let next = Task {
            await previous?.value
            await replacement()
        }
        tail = next
        return next
    }
}
