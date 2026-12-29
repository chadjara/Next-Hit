import Foundation

enum AlertMode: String, Codable, CaseIterable, Identifiable {
    case off, grouped, every

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: "Off"
        case .grouped: "Grouped Alerts"
        case .every: "Every New Request"
        }
    }
}

enum EventPhase: String, Codable {
    case draft, open, closed

    var label: String {
        switch self {
        case .draft: "Draft"
        case .open: "Requests open"
        case .closed: "Requests paused"
        }
    }
}

extension AlertMode {
    var icon: String {
        switch self {
        case .off: "bell.slash"
        case .grouped: "square.stack"
        case .every: "bell.badge"
        }
    }
}

struct DJProfile: Decodable {
    var apple: Bool? = nil
    let email: String
    var alerts: AlertMode
    var verificationDueAt: Date?
    var verificationDeadline: Date?

    var pendingConfirmation: EmailConfirmation? {
        guard let verificationDueAt, let verificationDeadline else { return nil }
        return EmailConfirmation(dueAt: verificationDueAt, deadline: verificationDeadline)
    }
}

struct EmailConfirmation: Equatable {
    enum Stage { case scheduled, ready, expired }
    let dueAt: Date
    let deadline: Date

    func stage(at now: Date) -> Stage {
        if now >= deadline { return .expired }
        return now < dueAt ? .scheduled : .ready
    }

    static func validCode(_ text: String) -> Bool {
        text.utf8.count == 8 && text.utf8.allSatisfy { (48...57).contains($0) }
    }
}

enum RequestWindow {
    static let options = [6, 12, 24, 48, 72, 120, 168, 240]

    static func label(_ hours: Int) -> String {
        if hours >= 48 && hours.isMultiple(of: 24) { return "\(hours / 24) days" }
        return hours == 1 ? "1 hour" : "\(hours) hours"
    }

    static func compactLabel(_ hours: Int) -> String {
        hours >= 48 && hours.isMultiple(of: 24) ? "\(hours / 24)d" : "\(hours)h"
    }
}

struct EventSummary: Decodable, Identifiable {
    let id: String
    let name: String
    let duration: Int
    var state: EventPhase
    let closesAt: Date?
    let guestURL: URL
    let alerts: AlertMode?
    let requestCount: Int

    var deletionWarning: String {
        "“\(name)” and all its song requests will be permanently deleted. Its QR code and guest link will stop working. This can’t be undone. Export songs you want to keep first."
    }
    var durationLabel: String { RequestWindow.label(duration) }
    var requestLabel: String { requestCount == 1 ? "1 request" : "\(requestCount) requests" }
}

enum SongStatus: String, Codable, CaseIterable, Identifiable {
    case pending, next, played, skipped
    var id: String { rawValue }

    var label: String {
        switch self {
        case .pending: "Pending"
        case .next: "Play Next"
        case .played: "Played"
        case .skipped: "Skipped"
        }
    }
}

enum QueueFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case pending = "Waiting"
    case next = "Next"
    case history = "History"

    var id: Self { self }

    func includes(_ status: SongStatus) -> Bool {
        switch self {
        case .all: true
        case .pending: status == .pending
        case .next: status == .next
        case .history: status == .played || status == .skipped
        }
    }
}

struct Song: Decodable, Identifiable, Equatable {
    let id: String
    let title: String?
    let artist: String?
    let count: Int
    let status: SongStatus
    let firstSequence: Int
    let lastSequence: Int

    // Older requests may have no song details. Their original number stays stable across filters.
    var displayTitle: String {
        nonempty(title) ?? "Request #\(firstSequence)"
    }

    var displaySubtitle: String? {
        nonempty(artist) ?? (nonempty(title) == nil ? "Song details unavailable" : nil)
    }

    var requestLabel: String { count == 1 ? "1 request" : "\(count) requests" }

    private func nonempty(_ text: String?) -> String? {
        guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

struct QueueSnapshot: Decodable {
    let event: EventSummary
    let songs: [Song]
    let updatedAt: Date
}

struct QueueContents {
    private(set) var songs: [Song] = []
    private(set) var newIDs: Set<String> = []
    private(set) var sequence: Int?

    mutating func receive(_ snapshot: [Song]) {
        if let sequence {
            for song in snapshot where song.lastSequence > sequence {
                newIDs.insert(song.id)
            }
        }
        sequence = max(sequence ?? 0, snapshot.map(\.lastSequence).max() ?? 0)

        let byID = Dictionary(uniqueKeysWithValues: snapshot.map { ($0.id, $0) })
        let previousIDs = Set(songs.map(\.id))
        let existing = songs.compactMap { byID[$0.id] }
        let additions = snapshot.filter { !previousIDs.contains($0.id) }
            .sorted { $0.firstSequence < $1.firstSequence }
        songs = existing + additions
        newIDs.formIntersection(byID.keys)
    }

    mutating func read(_ id: String) {
        newIDs.remove(id)
    }
}

enum AlertPresentation: Equatable {
    case ignore, quietRefresh, banner

    static func decide(eventID: String?, visibleEventID: String?, signedIn: Bool) -> Self {
        guard signedIn, let eventID, UUID(uuidString: eventID) != nil else { return .ignore }
        return eventID == visibleEventID ? .quietRefresh : .banner
    }

    static func destination(_ eventID: String?, signedIn: Bool) -> String? {
        guard signedIn, let eventID, UUID(uuidString: eventID) != nil else { return nil }
        return eventID.lowercased()
    }
}
