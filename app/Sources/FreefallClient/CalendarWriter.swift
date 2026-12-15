import EventKit
import Foundation
import FreefallCore

/// Adds `event` lines to the calendar through EventKit, so a calendar request
/// takes one acknowledgement instead of driving Calendar's window. Asks only
/// for write-only access: Freefall can add to the default calendar but never
/// read, change or delete what is already there.
public protocol CalendarAdding: AnyObject {
    /// Ask once (the macOS prompt), then report whether adding is allowed.
    func requestAccess(_ done: @escaping (Bool) -> Void)
    func save(_ spec: EventSpec, _ done: @escaping (Result<CalendarSaved, CalendarFailure>) -> Void)
}

public struct CalendarSaved: Equatable, Sendable {
    public var eventID: String?
}

public enum CalendarFailure: Error, Equatable, Sendable {
    case denied
    case badDate
    case failed(String)

    /// What the brain gets (never the user's calendar names).
    public var code: String {
        switch self {
        case .denied: return "calendar_denied: Freefall may not add calendar events (System Settings > Privacy & Security > Calendars)"
        case .badDate: return "bad_command: no such local date or time"
        case .failed(let why): return "calendar_failed: \(why)"
        }
    }
}

public final class CalendarWriter: CalendarAdding {
    public static let shared = CalendarWriter()

    private let queue = DispatchQueue(label: "freefall.calendar")
    private var store = EKEventStore()

    public func requestAccess(_ done: @escaping (Bool) -> Void) {
        queue.async {
            switch EKEventStore.authorizationStatus(for: .event) {
            case .writeOnly, .fullAccess:
                done(true)
            case .notDetermined:
                self.store.requestWriteOnlyAccessToEvents { granted, _ in
                    self.queue.async {
                        if granted { self.store = EKEventStore() }  // one made before the grant may stay without access
                        done(granted)
                    }
                }
            default:
                done(false)
            }
        }
    }

    public func save(_ spec: EventSpec, _ done: @escaping (Result<CalendarSaved, CalendarFailure>) -> Void) {
        queue.async { done(self.add(spec)) }
    }

    func add(_ spec: EventSpec) -> Result<CalendarSaved, CalendarFailure> {
        guard let start = spec.start() else { return .failure(.badDate) }
        guard let calendar = store.defaultCalendarForNewEvents else { return .failure(.failed("no default calendar")) }
        let e = EKEvent(eventStore: store)
        e.calendar = calendar
        e.title = spec.title
        e.location = spec.location
        e.isAllDay = spec.allDay
        e.startDate = start
        e.endDate = spec.allDay ? start : start.addingTimeInterval(TimeInterval(spec.minutes * 60))
        do {
            try store.save(e, span: .thisEvent, commit: true)
        } catch {
            return .failure(.failed(error.localizedDescription))
        }
        return .success(CalendarSaved(eventID: e.eventIdentifier))
    }
}
