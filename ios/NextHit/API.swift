import Foundation
import Security

struct SignInResult: Decodable {
    let token: String
    let dj: DJProfile
}

struct APIError: LocalizedError {
    let status: Int
    let message: String

    var errorDescription: String? { message }
}

private struct ErrorBody: Decodable {
    let message: String
}

private struct Confirmation: Decodable {
    let ok: Bool
}

struct NextHitAPI {
    let origin: URL
    private let session: URLSession

    init(origin: URL, session: URLSession = .shared) {
        self.origin = origin
        self.session = session
    }

    static var configured: NextHitAPI {
        let value = Bundle.main.object(forInfoDictionaryKey: "NextHitAPIOrigin") as? String
        let url = value.flatMap(URL.init(string:))
        let fallback = URL(string: "http://localhost:3000")!
        return NextHitAPI(origin: url.flatMap { $0.host == nil ? nil : $0 } ?? fallback)
    }

    private func request<T: Decodable>(
        _ path: String, method: String = "GET", token: String? = nil,
        body: [String: Any]? = nil
    ) async throws -> T {
        let url = path.split(separator: "/").reduce(origin.appending(path: "api").appending(path: "dj")) { url, component in
            url.appending(path: String(component))
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw APIError(status: 0, message: "Next Hit did not respond. Try again.")
        }
        guard (200..<300).contains(http.statusCode) else {
            let message = try? JSONDecoder().decode(ErrorBody.self, from: data).message
            throw APIError(status: http.statusCode, message: message ?? "This action couldn’t be completed. Try again.")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: value) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            if let date = formatter.date(from: value) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid server timestamp.")
        }
        return try decoder.decode(T.self, from: data)
    }

    func signIn(email: String, accessKey: String) async throws -> SignInResult {
        try await request("sign-in", method: "POST", body: ["email": email, "accessKey": accessKey])
    }

    func createAccount(email: String, password: String) async throws -> SignInResult {
        try await request("account/register", method: "POST", body: ["email": email, "password": password])
    }

    func confirmAccount(token: String, code: String) async throws -> DJProfile {
        try await request("account/confirm", method: "POST", token: token, body: ["code": code])
    }

    func resendConfirmation(token: String) async throws {
        let _: Confirmation = try await request("account/resend", method: "POST", token: token, body: [:])
    }

    func sendResetCode(email: String) async throws {
        let _: Confirmation = try await request("account/code", method: "POST", body: ["email": email, "purpose": "reset"])
    }

    func verifyAccount(_ fields: [String: String], apple: Bool = false) async throws -> SignInResult {
        try await request(apple ? "account/apple" : "account/verify", method: "POST", body: fields)
    }

    func deleteAccount(token: String, proof: [String: String]) async throws {
        let _: Confirmation = try await request("account/delete", method: "POST", token: token, body: proof)
    }

    func signOut(token: String) async throws {
        let _: Confirmation = try await request("sign-out", method: "POST", token: token)
    }

    func profile(token: String) async throws -> DJProfile {
        try await request("me", token: token)
    }

    func preferences(token: String, alerts: AlertMode) async throws -> DJProfile {
        try await request("me", method: "PATCH", token: token, body: ["alerts": alerts.rawValue])
    }

    func register(token: String, device: String) async throws {
        let _: Confirmation = try await request("device", method: "PUT", token: token, body: ["token": device])
    }

    func events(token: String) async throws -> [EventSummary] {
        struct EventList: Decodable { let events: [EventSummary] }
        let result: EventList = try await request("events", token: token)
        return result.events
    }

    func create(token: String, name: String, duration: Int) async throws -> EventSummary {
        try await request("events", method: "POST", token: token, body: ["name": name, "duration": duration])
    }

    func queue(token: String, eventID: String) async throws -> QueueSnapshot {
        try await request("events/\(eventID)/queue", token: token)
    }

    func setOpen(token: String, eventID: String, open: Bool) async throws -> EventSummary {
        try await request("events/\(eventID)/\(open ? "open" : "close")", method: "POST", token: token)
    }

    func resume(token: String, eventID: String) async throws -> EventSummary {
        try await request("events/\(eventID)/resume", method: "POST", token: token)
    }

    func deleteEvent(token: String, eventID: String) async throws {
        let _: Confirmation = try await request("events/\(eventID)", method: "DELETE", token: token)
    }

    func override(token: String, eventID: String, mode: AlertMode?) async throws -> EventSummary {
        let selection: Any = mode.map { $0.rawValue as Any } ?? NSNull()
        return try await request("events/\(eventID)/alerts", method: "PATCH", token: token, body: ["alerts": selection])
    }

    func mark(token: String, eventID: String, songID: String, status: SongStatus) async throws {
        let _: Confirmation = try await request(
            "events/\(eventID)/songs/\(songID)", method: "PATCH", token: token, body: ["status": status.rawValue]
        )
    }
}

enum SessionKeychain {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Bundle.main.bundleIdentifier ?? "com.cjaratech.nexthit",
            kSecAttrAccount as String: "next-hit-session"
        ]
    }

    struct Failure: LocalizedError {
        var errorDescription: String? { "Next Hit couldn’t access your saved sign-in." }
    }

    static func load() throws -> String? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw Failure() }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ token: String) throws {
        let data = Data(token.utf8)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw Failure() }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw Failure() }
    }

    static func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure() }
    }
}
