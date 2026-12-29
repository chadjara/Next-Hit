import Combine
import CryptoKit
import SwiftUI
import UserNotifications

extension DJProfile {
    // Preferences stay on this device, isolated by account without storing the email.
    var preferencesID: String {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return Data(SHA256.hash(data: Data(address.utf8))).base64EncodedString()
    }

    var reminderKey: String { "dismissedEmailReminder.\(preferencesID)" }

    func visibleConfirmation(in defaults: UserDefaults) -> EmailConfirmation? {
        guard let pending = pendingConfirmation else { return nil }
        // A later signup with the same address has a new verification window.
        return defaults.object(forKey: reminderKey) as? Date == pending.deadline ? nil : pending
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published private(set) var profile: DJProfile? {
        didSet {
            if let profile, profile.pendingConfirmation == nil {
                UserDefaults.standard.removeObject(forKey: profile.reminderKey)
            }
        }
    }
    @Published private(set) var starting = true
    @Published private(set) var restoreError: String?
    @Published var path: [String] = []
    @Published private(set) var lastDeletedEventID: String?

    let api: NextHitAPI
    private(set) var token: String?
    private var uploadedDevice: String?

    init(api: NextHitAPI = .configured) {
        self.api = api
    }

    var visibleConfirmation: EmailConfirmation? { profile?.visibleConfirmation(in: .standard) }

    func hideConfirmation() {
        guard let profile, let pending = profile.pendingConfirmation else { return }
        objectWillChange.send()
        UserDefaults.standard.set(pending.deadline, forKey: profile.reminderKey)
    }

    func restore() async {
        starting = true
        restoreError = nil
        defer { starting = false }
        do {
            guard let saved = try SessionKeychain.load() else { return }
            let account = try await api.profile(token: saved)
            setSession(saved, profile: account)
        } catch let error as APIError where error.status == 401 {
            try? SessionKeychain.clear()
        } catch {
            restoreError = "Couldn’t reconnect to Next Hit. Check your connection and try again."
        }
    }

    func signIn(email: String, key: String) async throws {
        let result = try await api.signIn(email: email, accessKey: key)
        try accept(result)
    }

    func confirmAccount(code: String) async throws {
        let session = try requireToken()
        let confirmed = try await api.confirmAccount(token: session, code: code)
        guard session == token else { return }
        profile = confirmed
    }

    // A DJ can also finish confirmation on another device while the app is away.
    func refreshPendingAccount() async {
        guard let session = token, let pending = profile?.pendingConfirmation else { return }
        do {
            let current = try await api.profile(token: session)
            guard !Task.isCancelled, session == token, profile?.pendingConfirmation == pending else { return }
            profile = current
        } catch {
            guard !Task.isCancelled, session == token else { return }
            handleAuthError(error)
        }
    }

    func deleteAccount(proof: [String: String]) async throws {
        let session = try requireToken()
        let owner = profile
        try await api.deleteAccount(token: session, proof: proof)
        if let owner {
            UserDefaults.standard.removeObject(forKey: owner.reminderKey)
            UserDefaults.standard.removeObject(forKey: EventOrder.storageKey(owner))
        }
        guard token == session else { return }
        clearSession()
        try? SessionKeychain.clear()
    }

    func accept(_ result: SignInResult) throws {
        try SessionKeychain.save(result.token)
        setSession(result.token, profile: result.dj)
    }

    func signOut() async throws {
        if let token {
            do { try await api.signOut(token: token) }
            catch let error as APIError where error.status == 401 { }
        }
        try SessionKeychain.clear()
        clearSession()
    }

    func requireToken() throws -> String {
        guard let token else { throw APIError(status: 401, message: "Sign in to continue.") }
        return token
    }

    func handleAuthError(_ error: Error) {
        guard (error as? APIError)?.status == 401 else { return }
        try? SessionKeychain.clear()
        clearSession()
    }

    func setDefaultAlerts(_ mode: AlertMode) async throws {
        let session = try requireToken()
        let updated = try await api.preferences(token: session, alerts: mode)
        guard session == token else { return }
        // A delayed alert response must never undo a newer email confirmation.
        if profile?.pendingConfirmation == nil { profile?.alerts = updated.alerts }
        else { profile = updated }
        if mode != .off { await enableAlerts() }
    }

    func enableAlerts() async {
        await PushCenter.shared.enable()
        await uploadDeviceIfNeeded(PushCenter.shared.deviceToken)
    }

    func uploadDeviceIfNeeded(_ device: String?) async {
        guard let device, let token, uploadedDevice != device else { return }
        guard [.authorized, .provisional, .ephemeral].contains(PushCenter.shared.authorization) else { return }
        do {
            try await api.register(token: token, device: device)
            if self.token == token { uploadedDevice = device }
        } catch {
            PushCenter.shared.uploadFailed()
            handleAuthError(error)
        }
    }

    func eventDeleted(_ eventID: String) {
        lastDeletedEventID = eventID
        if path.last == eventID { path.removeLast() }
    }

    func openAlert(_ eventID: String?) {
        guard let destination = AlertPresentation.destination(eventID, signedIn: profile != nil) else { return }
        if path.last != destination { path = [destination] }
        PushCenter.shared.clearRoute()
    }

    private func setSession(_ token: String, profile: DJProfile) {
        self.token = token
        self.profile = profile
        PushCenter.shared.signedIn = true
        openAlert(PushCenter.shared.route)
    }

    private func clearSession() {
        path = []
        lastDeletedEventID = nil
        token = nil
        profile = nil
        uploadedDevice = nil
        PushCenter.shared.signedIn = false
        PushCenter.shared.visibleEventID = nil
        PushCenter.shared.clearRoute()
    }
}

@MainActor
final class QueueModel: ObservableObject {
    @Published private(set) var event: EventSummary?
    @Published private(set) var contents = QueueContents()
    @Published private(set) var lastUpdate: Date?
    @Published private(set) var stale = false
    @Published private(set) var unavailable = false
    @Published private(set) var loading = false
    @Published private(set) var saving = false
    @Published var failure: String?

    let eventID: String
    private var clockOffset: TimeInterval = 0
    private var revision = 0

    init(eventID: String) {
        self.eventID = eventID
    }

    var secondsToExpiry: TimeInterval? {
        event?.closesAt?.timeIntervalSince(Date().addingTimeInterval(clockOffset))
    }

    func hideExpired() -> Bool {
        guard let interval = secondsToExpiry, interval <= 0 else { return false }
        expire()
        return true
    }

    func refresh(using app: AppState, afterMutation: Bool = false, replacing: Bool = false) async {
        guard !saving || afterMutation, !unavailable, !hideExpired() else { return }
        if loading {
            guard replacing || afterMutation else { return }
            revision += 1
        }
        loading = true
        let readRevision = revision
        defer {
            if readRevision == revision { loading = false }
        }
        do {
            let snapshot = try await app.api.queue(token: app.requireToken(), eventID: eventID)
            try Task.checkCancellation()
            guard readRevision == revision else { return }
            clockOffset = snapshot.updatedAt.timeIntervalSinceNow
            event = snapshot.event
            lastUpdate = snapshot.updatedAt
            stale = false
            failure = nil
            withTransaction(Transaction(animation: nil)) {
                contents.receive(snapshot.songs)
            }
        } catch {
            guard !Task.isCancelled, readRevision == revision else { return }
            app.handleAuthError(error)
            if (error as? APIError)?.status == 404 {
                expire()
                return
            }
            stale = true
        }
    }

    func markRead(_ id: String) {
        contents.read(id)
    }

    func mutate(using app: AppState, action: (NextHitAPI, String) async throws -> EventSummary?) async {
        guard !saving, !unavailable, !hideExpired() else { return }
        revision += 1
        loading = false
        saving = true
        failure = nil
        defer { saving = false }
        do {
            if let updated = try await action(app.api, app.requireToken()) {
                event = updated
            }
            await refresh(using: app, afterMutation: true)
        } catch {
            app.handleAuthError(error)
            if (error as? APIError)?.status == 404 { expire() }
            else { failure = error.localizedDescription }
        }
    }

    func deleteEvent(using app: AppState) async {
        guard !saving, !unavailable, event != nil else { return }
        revision += 1
        loading = false
        saving = true
        failure = nil
        defer { saving = false }
        do {
            let session = try app.requireToken()
            try await app.api.deleteEvent(token: session, eventID: eventID)
            guard app.token == session else { return }
            expire()
            app.eventDeleted(eventID)
        } catch {
            app.handleAuthError(error)
            // A stale or already deleted event is not a confirmed deletion.
            if (error as? APIError)?.status == 404 { expire() }
            else { failure = error.localizedDescription }
        }
    }

    private func expire() {
        revision += 1
        loading = false
        event = nil
        contents = QueueContents()
        lastUpdate = nil
        unavailable = true
    }
}
