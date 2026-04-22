import EventKit

@Observable
class RemindersService {
    private let store = EKEventStore()
    private(set) var hasAccess = false

    func requestAccess() async {
        hasAccess = (try? await store.requestFullAccessToReminders()) ?? false
    }

    func sync(tickets: [ZammadTicket]) async throws -> (created: Int, updated: Int) {
        guard hasAccess else { throw SyncError.noRemindersAccess }

        let list = findOrCreateList()
        let predicate = store.predicateForReminders(in: [list])

        let existing: [EKReminder] = await withCheckedContinuation { cont in
            store.fetchReminders(matching: predicate) { reminders in
                cont.resume(returning: reminders ?? [])
            }
        }

        var created = 0
        var updated = 0

        for ticket in tickets {
            let tag = "zammad-id:\(ticket.id)"
            if let reminder = existing.first(where: { $0.notes?.contains(tag) == true }) {
                reminder.title = "[\(ticket.number)] \(ticket.title)"
                reminder.isCompleted = false
                try store.save(reminder, commit: false)
                updated += 1
            } else {
                let reminder = EKReminder(eventStore: store)
                reminder.title = "[\(ticket.number)] \(ticket.title)"
                reminder.calendar = list
                reminder.notes = "\(tag)\n\(ticket.ticketURL)"
                try store.save(reminder, commit: false)
                created += 1
            }
        }

        try store.commit()
        return (created, updated)
    }

    private func findOrCreateList() -> EKCalendar {
        let lists = store.calendars(for: .reminder)
        // Zoek bestaande lijst "Taken", anders gebruik de standaard lijst
        if let taken = lists.first(where: { $0.title == "Taken" }) {
            return taken
        }
        return store.defaultCalendarForNewReminders() ?? lists[0]
    }
}
