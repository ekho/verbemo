import Foundation
import CallIntegrations

/// Everything verbemo knows about a meeting at the moment it starts recording:
/// what the calendar calls it, who else is invited, and which app is holding
/// the microphone.
///
/// It exists to answer the question you actually have three weeks later, which
/// is never "what happened at 20:39" but "where's that call with the client".
/// So the folder gets a name — `2026.08.17-2039 Integration sync (zoom.us)` —
/// and meta.json gets the rest, including the attendee list, which then goes
/// into the summarizer's prompt where knowing the participants measurably
/// improves what comes back.
///
/// Everything here is optional. A manual recording with no calendar entry and
/// no recognizable app is still a perfectly good recording; it just gets a
/// folder named after the time, exactly as before.
struct MeetingContext {
    var callObservation: CallObservation?

    mutating func applyCall(_ observation: CallObservation?) {
        guard let observation else { return }
        callObservation = observation
        app = observation.application.name
        if !appFamilies.contains(observation.application.bundleID) { appFamilies.append(observation.application.bundleID) }
        // Calendar identities remain calendar identities; observed names are not invitees.
    }
    /// The calendar event's title.
    var title: String?
    /// Display name of the app holding the mic — "zoom.us", "Google Chrome",
    /// "Telegram". The one piece of context that's available even when the
    /// calendar is empty or switched off.
    var app: String?
    /// Bundle-id families of the call app, for pointing the system-audio tap
    /// at the call rather than at everything the Mac plays.
    var appFamilies: [String] = []
    var attendees: [String] = []
    /// Conference link or location from the calendar event.
    var link: String?
    var scheduledStart: Date?
    var scheduledEnd: Date?
    var calendarEventID: String?
    var externalID: String?
    var occurrence: Date?
    var recurring: Bool?
    var detached: Bool?
    var calendarAssociation: String?
    var calendarTitle: String?
    var calendarTimeZoneIdentifier: String?
    var agenda: String?
    var participants: [CalendarParticipant] = []

    static let empty = MeetingContext()

    init(
        title: String? = nil,
        app: String? = nil,
        appFamilies: [String] = [],
        attendees: [String] = [],
        link: String? = nil,
        scheduledStart: Date? = nil,
        scheduledEnd: Date? = nil
    ) {
        self.title = title
        self.app = app
        self.appFamilies = appFamilies
        self.attendees = attendees
        self.link = link
        self.scheduledStart = scheduledStart
        self.scheduledEnd = scheduledEnd
    }

    init(meeting: CalendarWatcher.Meeting?, app: String?, appFamilies: [String] = []) {
        self.init(
            title: meeting?.title,
            // An unnameable process is better left out than turned into
            // something meaningless in a folder name.
            app: (app?.isEmpty ?? true) ? nil : app,
            appFamilies: appFamilies,
            attendees: meeting?.attendees ?? [],
            link: meeting?.link,
            scheduledStart: meeting?.start,
            scheduledEnd: meeting?.end
        )
        if let meeting {
            calendarEventID = meeting.hasPersistentID ? meeting.id : ""
            calendarAssociation = meeting.hasPersistentID && !meeting.id.isEmpty ? "confirmed" : nil
            calendarTitle = meeting.calendarTitle
            externalID = meeting.externalID
            occurrence = meeting.occurrence
            recurring = meeting.recurring
            detached = meeting.detached
            calendarTimeZoneIdentifier = meeting.timeZoneIdentifier
            agenda = meeting.agenda
            participants = meeting.participants
        }
    }

    /// The part of a session folder's name that follows the timestamp, or nil
    /// when nothing is known. Title first because that's what you scan for;
    /// the app in brackets after it, and on its own when there's no title —
    /// "which app was this" beats a bare timestamp every time.
    var folderSuffix: String? {
        let name = Self.sanitize(title ?? callObservation?.call?.title, limit: 60)
        let app = Self.sanitize(self.app, limit: 24)
        switch (name, app) {
        case let (name?, app?): return "\(name) (\(app))"
        case let (name?, nil): return name
        case let (nil, app?): return app
        case (nil, nil): return nil
        }
    }

    /// The fields meta.json carries, so a folder can be understood without the
    /// calendar it came from — which may since have changed or been deleted.
    var metaFields: [String: Any] {
        var fields: [String: Any] = [:]
        if let callObservation {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.keyEncodingStrategy = .convertToSnakeCase
            if let bytes = try? encoder.encode(callObservation),
               let object = try? JSONSerialization.jsonObject(with: bytes) { fields["call"] = object }
        }
        if let app { fields["app"] = app }

        var calendar: [String: Any] = [:]
        if let calendarEventID {
            calendar["schema_version"] = 2
            calendar["event_id"] = calendarEventID
            calendar["association"] = calendarAssociation
            calendar["event_id_source"] = "eventkit"
            calendar["eventkit_external_id"] = externalID
            calendar["occurrence_date"] = occurrence.map { ISO8601DateFormatter().string(from: $0) }
            calendar["recurring"] = recurring
            calendar["detached"] = detached
        }
        if let calendarTitle { calendar["calendar_title"] = calendarTitle }
        if let calendarTimeZoneIdentifier { calendar["time_zone"] = calendarTimeZoneIdentifier }
        if let agenda { calendar["agenda"] = agenda }
        if !participants.isEmpty, let data = try? JSONEncoder().encode(participants),
           let values = try? JSONSerialization.jsonObject(with: data) { calendar["participants"] = values }
        if let title { calendar["title"] = title }
        if !attendees.isEmpty { calendar["attendees"] = attendees }
        if let link { calendar["link"] = link }
        let iso = ISO8601DateFormatter()
        if let scheduledStart { calendar["scheduled_start"] = iso.string(from: scheduledStart) }
        if let scheduledEnd { calendar["scheduled_end"] = iso.string(from: scheduledEnd) }
        if !calendar.isEmpty { fields["calendar"] = calendar }

        return fields
    }

    /// Folder-safe and short: no path separators, no colons (Finder renders
    /// them as slashes), no newlines out of a calendar note, and cut to
    /// something that still reads in a list.
    private static func sanitize(_ value: String?, limit: Int) -> String? {
        guard let value else { return nil }
        let cleaned = value
            .components(separatedBy: CharacterSet(charactersIn: "/:\\\n\r\t"))
            .joined(separator: " ")
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !cleaned.isEmpty else { return nil }
        guard cleaned.count > limit else { return cleaned }
        return String(cleaned.prefix(limit)).trimmingCharacters(in: .whitespaces)
    }
}
