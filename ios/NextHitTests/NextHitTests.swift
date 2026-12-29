import XCTest
@testable import NextHit

final class NextHitTests: XCTestCase {
    func testRequestWindowLabelsAndMaximum() {
        XCTAssertEqual(RequestWindow.options, [6, 12, 24, 48, 72, 120, 168, 240])
        XCTAssertEqual(RequestWindow.label(24), "24 hours")
        XCTAssertEqual(RequestWindow.label(48), "2 days")
        XCTAssertEqual(RequestWindow.label(240), "10 days")
        XCTAssertEqual(RequestWindow.compactLabel(240), "10d")
        let event = EventSummary(id: "long", name: "Advance requests", duration: 240, state: .draft,
                                 closesAt: nil, guestURL: URL(string: "https://next-hit.test/r/example")!,
                                 alerts: nil, requestCount: 0)
        XCTAssertEqual(event.durationLabel, "10 days")
    }

    func testDeleteWarningNamesEventAndIsExplicitlyPermanent() {
        let event = EventSummary(id: "sample", name: "Reception", duration: 24, state: .draft,
                                 closesAt: nil, guestURL: URL(string: "https://next-hit.test/r/example")!,
                                 alerts: nil, requestCount: 0)
        XCTAssertTrue(event.deletionWarning.contains("Reception"))
        XCTAssertTrue(event.deletionWarning.contains("permanently deleted"))
        XCTAssertTrue(event.deletionWarning.contains("can’t be undone"))
        XCTAssertTrue(event.deletionWarning.contains("QR code and guest link will stop working"))
    }

    func testDeleteEventSendsAuthenticatedDeleteAndPropagatesFailure() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [EventDeletionStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let api = NextHitAPI(origin: URL(string: "https://delete-event.test")!, session: session)
        try await api.deleteEvent(token: "fixture-token", eventID: "owned-event")
        do {
            try await api.deleteEvent(token: "fixture-token", eventID: "missing-event")
            XCTFail("A failed deletion must not be treated as successful.")
        } catch let error as APIError {
            XCTAssertEqual(error.status, 404)
        }
    }

    func testPausedStateRemainsCompatibleWithEarlierBuilds() throws {
        let state = try JSONDecoder().decode(EventPhase.self, from: Data(#""closed""#.utf8))
        XCTAssertEqual(state, .closed)
        XCTAssertEqual(state.label, "Requests paused")
    }

    func testReorderAcrossStatesAndReconcileAfterRefresh() {
        let ids = ["live", "draft", "closed"]
        let moved = EventOrder.moved(ids, from: 2, to: 0)
        XCTAssertEqual(moved, ["closed", "live", "draft"])
        XCTAssertEqual(EventOrder.moved(moved, from: 0, to: 2), ids)
        XCTAssertEqual(EventOrder.moved(ids, from: 0, to: 3), ids)
        XCTAssertEqual(EventOrder.reconcile(ids, saved: moved), moved)
        XCTAssertEqual(EventOrder.reconcile(["draft", "new", "closed"], saved: moved),
                       ["new", "closed", "draft"])
        XCTAssertEqual(EventOrder.reconcile(ids, saved: ["old", "draft", "draft"]), ["live", "closed", "draft"])
        XCTAssertTrue(EventOrder.reconcile([], saved: ids).isEmpty)
    }

    func testConfirmationWindowAndOldProfiles() throws {
        let start = Date(timeIntervalSince1970: 1_812_831_264)
        let deadline = start.addingTimeInterval(6 * 86_400)
        let profile = DJProfile(email: "dj@example.test", alerts: .off,
                                verificationDueAt: start, verificationDeadline: deadline)
        let pending = try XCTUnwrap(profile.pendingConfirmation)
        XCTAssertEqual(pending.stage(at: start.addingTimeInterval(-1)), .scheduled)
        XCTAssertEqual(pending.stage(at: start), .ready)
        XCTAssertEqual(pending.stage(at: deadline.addingTimeInterval(-1)), .ready)
        XCTAssertEqual(pending.stage(at: deadline), .expired)
        let data = Data(#"{"email":"dj@example.test","alerts":"off"}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(DJProfile.self, from: data).pendingConfirmation)
        XCTAssertTrue(EmailConfirmation.validCode("01234567"))
        XCTAssertFalse(EmailConfirmation.validCode("0123456"))
        XCTAssertFalse(EmailConfirmation.validCode("0123456a"))
    }

    private func song(_ id: String, first: Int, latest: Int, count: Int = 1) -> Song {
        Song(id: id, title: id, artist: "Artist", count: count, status: .pending,
             firstSequence: first, lastSequence: latest)
    }

    func testOldAndNewRequestsCanShareAQueue() throws {
        // Extra fields from older servers must never be required for a song to decode.
        let data = Data(#"""
        [
          {"id":"a","title":null,"artist":null,"count":2,"status":"played","firstSequence":1,"lastSequence":4,"links":[{}]},
          {"id":"b","title":"  ","artist":"The Band","count":1,"status":"next","firstSequence":2,"lastSequence":2},
          {"id":"c","title":"All **Stars** (Live)","count":1,"status":"pending","firstSequence":3,"lastSequence":3}
        ]
        """#.utf8)
        let songs = try JSONDecoder().decode([Song].self, from: data)
        var queue = QueueContents()
        queue.receive(songs)
        XCTAssertEqual(queue.songs.map(\.displayTitle), ["Request #1", "Request #2", "All **Stars** (Live)"])
        XCTAssertEqual(queue.songs.map(\.displaySubtitle), ["Song details unavailable", "The Band", nil])
        XCTAssertEqual(queue.songs.first?.count, 2)
        XCTAssertEqual(queue.songs.first?.status, .played)
        XCTAssertEqual(queue.songs.map(\.requestLabel), ["2 requests", "1 request", "1 request"])
    }

    func testQueueAppliesUpdatesWithoutMovingExistingRows() {
        var queue = QueueContents()
        queue.receive([song("A", first: 1, latest: 1), song("B", first: 2, latest: 2)])
        XCTAssertEqual(queue.songs.map(\.id), ["A", "B"])
        XCTAssertTrue(queue.newIDs.isEmpty)

        queue.receive([
            song("C", first: 3, latest: 3),
            song("B", first: 2, latest: 2),
            song("A", first: 1, latest: 4, count: 2)
        ])
        XCTAssertEqual(queue.songs.map(\.id), ["A", "B", "C"])
        XCTAssertEqual(queue.songs.first?.count, 2)
        XCTAssertEqual(queue.newIDs, ["A", "C"])
        queue.read("A")
        queue.receive(queue.songs)
        XCTAssertEqual(queue.newIDs, ["C"])
    }

    func testQueueFiltersPreserveOrderAndIncludeEveryStatus() {
        let statuses: [SongStatus] = [.played, .next, .pending, .skipped, .next]
        XCTAssertEqual(statuses.filter(QueueFilter.all.includes), statuses)
        XCTAssertEqual(statuses.filter(QueueFilter.pending.includes), [.pending])
        XCTAssertEqual(statuses.filter(QueueFilter.next.includes), [.next, .next])
        XCTAssertEqual(statuses.filter(QueueFilter.history.includes), [.played, .skipped])
    }

    func testAlertTapRoutesOnlyToAValidEventWhenSignedIn() {
        let event = UUID().uuidString
        XCTAssertEqual(AlertPresentation.destination(event, signedIn: true), event.lowercased())
        XCTAssertNil(AlertPresentation.destination(event, signedIn: false))
        XCTAssertNil(AlertPresentation.destination("wrong", signedIn: true))
    }

    func testVisibleEventSuppressesBannerAndOtherEventsPresent() {
        let visible = UUID().uuidString.lowercased()
        let other = UUID().uuidString.lowercased()
        XCTAssertEqual(AlertPresentation.decide(eventID: visible, visibleEventID: visible, signedIn: true), .quietRefresh)
        XCTAssertEqual(AlertPresentation.decide(eventID: other, visibleEventID: visible, signedIn: true), .banner)
        XCTAssertEqual(AlertPresentation.decide(eventID: visible, visibleEventID: nil, signedIn: true), .banner)
        XCTAssertEqual(AlertPresentation.decide(eventID: visible, visibleEventID: nil, signedIn: false), .ignore)
    }
}

// Restricted to the synthetic test host; never sends a live request.
private final class EventDeletionStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "delete-event.test"
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-token")
        XCTAssertTrue(url.path == "/api/dj/events/owned-event" || url.path == "/api/dj/events/missing-event")
        let success = url.lastPathComponent == "owned-event"
        let response = HTTPURLResponse(url: url, statusCode: success ? 200 : 404,
                                       httpVersion: "HTTP/1.1", headerFields: ["Content-Type":"application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((success ? #"{"ok":true}"# : #"{"message":"Event unavailable."}"#).utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit
import PDFKit

final class NextHitScreenTests: XCTestCase {
    @MainActor
    func testUniversalDeviceMetadataAndAdaptiveWidths() throws {
        // Bundle.object(forInfoDictionaryKey:) resolves device-qualified keys
        // for the current device, so read the actual packaged plist instead.
        let plistURL = Bundle.main.bundleURL.appendingPathComponent("Info.plist")
        let plistData = try Data(contentsOf: plistURL)
        let metadata = try XCTUnwrap(PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any])
        let families = try XCTUnwrap(metadata["UIDeviceFamily"] as? [Int])
        XCTAssertEqual(Set(families), Set([1, 2]))
        let orientations = try XCTUnwrap(metadata["UISupportedInterfaceOrientations~ipad"] as? [String])
        XCTAssertEqual(Set(orientations), Set([
            "UIInterfaceOrientationPortrait", "UIInterfaceOrientationPortraitUpsideDown",
            "UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight"
        ]))
        XCTAssertEqual(BoothLayout.eventWidth(.compact), 540)
        XCTAssertEqual(BoothLayout.eventWidth(.regular), 760)
        XCTAssertEqual(BoothLayout.queueWidth(.compact), CGFloat.infinity)
        XCTAssertEqual(BoothLayout.queueWidth(.regular), 820)
        XCTAssertEqual(BoothLayout.qrWidth(.compact), 280)
        XCTAssertEqual(BoothLayout.qrWidth(.regular), 360)
    }

    @MainActor
    func testAppearanceChoicesAndReadableColors() throws {
        XCTAssertEqual(AppearanceMode.allCases.map(\.title), ["System", "Light", "Dark"])
        XCTAssertNil(AppearanceMode.system.colorScheme)
        XCTAssertEqual(AppearanceMode.light.colorScheme, .light)
        XCTAssertEqual(AppearanceMode.dark.colorScheme, .dark)

        func luminance(_ color: Color, _ trait: UITraitCollection) throws -> CGFloat {
            // Resolve the real semantic color in each UIKit appearance.
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            let resolved = UIColor(color).resolvedColor(with: trait)
            XCTAssertTrue(resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
            func linear(_ value: CGFloat) -> CGFloat {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
        func contrast(_ first: Color, _ second: Color, _ trait: UITraitCollection) throws -> CGFloat {
            let a = try luminance(first, trait), b = try luminance(second, trait)
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
        let light = UITraitCollection(userInterfaceStyle: .light)
        let dark = UITraitCollection(userInterfaceStyle: .dark)
        XCTAssertGreaterThan(try luminance(Booth.background, light), 0.8)
        XCTAssertLessThan(try luminance(Booth.background, dark), 0.02)
        for style in [light, dark] {
            for text in [Booth.ink, Booth.muted, Booth.accent, Booth.violet, Booth.error] {
                for surface in [Booth.background, Booth.field, Booth.raised] {
                    XCTAssertGreaterThanOrEqual(try contrast(text, surface, style), 4.5)
                }
            }
            // Every selectable color must be legible against all app surfaces
            // and its matching button text, in both resolved appearances.
            XCTAssertEqual(AccentPalette.allCases.count, 12)
            XCTAssertEqual(Set(AccentPalette.allCases.map(\.id)).count, 12)
            XCTAssertEqual(AccentPalette.defaultValue, .teal)
            for color in AccentPalette.allCases {
                XCTAssertEqual(AccentPalette(rawValue: color.rawValue), color)
                for surface in [Booth.background, Booth.field, Booth.raised] {
                    XCTAssertGreaterThanOrEqual(try contrast(color.color, surface, style), 4.5, color.title)
                }
                XCTAssertGreaterThanOrEqual(try contrast(color.ink, color.color, style), 4.5, color.title)
            }
            XCTAssertGreaterThanOrEqual(try contrast(Booth.accentInk, Booth.accent, style), 4.5)
            XCTAssertGreaterThanOrEqual(try contrast(Booth.muted, Booth.disabledFill, style), 4.5)
            XCTAssertGreaterThanOrEqual(try contrast(Booth.border, Booth.background, style), 3)
            XCTAssertGreaterThanOrEqual(try contrast(Booth.border, Booth.field, style), 3)
        }
    }

    @MainActor
    func testAccentColorSettingsOnThisDevice() async throws {
        let defaults = UserDefaults.standard
        let savedAccent = defaults.object(forKey: AccentPalette.storageKey)
        let savedAppearance = defaults.object(forKey: AppearanceMode.storageKey)
        defer {
            if let savedAccent { defaults.set(savedAccent, forKey: AccentPalette.storageKey) }
            else { defaults.removeObject(forKey: AccentPalette.storageKey) }
            if let savedAppearance { defaults.set(savedAppearance, forKey: AppearanceMode.storageKey) }
            else { defaults.removeObject(forKey: AppearanceMode.storageKey) }
        }
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        let widthClass: UserInterfaceSizeClass = pad ? .regular : .compact
        let viewport = pad ? CGSize(width: 820, height: 1180) : CGSize(width: 375, height: 812)
        for (palette, mode) in [(AccentPalette.blue, AppearanceMode.light), (.amber, .dark)] {
            defaults.set(palette.rawValue, forKey: AccentPalette.storageKey)
            defaults.set(mode.rawValue, forKey: AppearanceMode.storageKey)
            XCTAssertEqual(defaults.string(forKey: AccentPalette.storageKey), palette.rawValue)
            let style: UIUserInterfaceStyle = mode == .light ? .light : .dark
            try await capture("accent-\(palette.rawValue)-\(mode.rawValue)", NavigationStack {
                AccentColorSettings()
            }, viewport: viewport, widthClass: widthClass, style: style, palette: palette)
            try await capture("accent-settings-\(palette.rawValue)", NotificationSettings(app: AppState(), events: []),
                              viewport: viewport, widthClass: widthClass, style: style, palette: palette)
            try await capture("accent-signin-\(palette.rawValue)", SignInScreen(app: AppState()),
                              viewport: viewport, widthClass: widthClass, style: style, palette: palette)
        }
        try await capture("accent-large-type", NavigationStack { AccentColorSettings() },
                          size: .accessibility1, viewport: viewport, widthClass: widthClass,
                          style: .dark, palette: .amber)
    }

    // Capture the same live, paused, signed-out and settings screens in both
    // appearances on the selected real iOS simulator family.
    @MainActor
    func testLightAndDarkScreensOnThisDevice() async throws {
        let now = Date()
        let url = try XCTUnwrap(URL(string: "https://example.test/r/0123456789abcdef0123456789abcdef"))
        let live = EventSummary(id: "live", name: "Evening reception", duration: 240, state: .open,
                                closesAt: now.addingTimeInterval(3600), guestURL: url, alerts: nil, requestCount: 1)
        let paused = EventSummary(id: "paused", name: "Break", duration: 240, state: .closed,
                                  closesAt: now.addingTimeInterval(3600), guestURL: url, alerts: nil, requestCount: 1)
        var contents = QueueContents()
        contents.receive([Song(id: "s", title: "Sample song", artist: "Sample artist", count: 1,
                               status: .pending, firstSequence: 1, lastSequence: 1)])
        let app = AppState()
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        let family = pad ? "ipad" : "iphone"
        let portrait = pad ? CGSize(width: 820, height: 1180) : CGSize(width: 375, height: 812)
        let landscape = pad ? CGSize(width: 1180, height: 820) : CGSize(width: 812, height: 375)
        let widthClass: UserInterfaceSizeClass = pad ? .regular : .compact
        // Restore the saved setting even when a test fails. Drive the shared
        // appearance preferences as a real user choice for presented views.
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: AppearanceMode.storageKey)
        defer {
            if let saved { defaults.set(saved, forKey: AppearanceMode.storageKey) }
            else { defaults.removeObject(forKey: AppearanceMode.storageKey) }
        }
        for mode in [AppearanceMode.light, .dark] {
            defaults.set(mode.rawValue, forKey: AppearanceMode.storageKey)
            let style: UIUserInterfaceStyle = mode == .light ? .light : .dark
            let prefix = "\(family)-\(mode.rawValue)"
            try await capture("\(prefix)-signin", SignInScreen(app: app),
                              viewport: portrait, widthClass: widthClass, style: style)
            try await capture("\(prefix)-events", NavigationStack {
                EventListContent(events: [live, paused], onCreate: {})
            }, viewport: portrait, widthClass: widthClass, style: style)
            try await capture("\(prefix)-live", NavigationStack {
                QueueContent(event: live, contents: contents, lastUpdate: now)
            }, viewport: landscape, widthClass: widthClass, style: style)
            try await capture("\(prefix)-paused", NavigationStack {
                QueueContent(event: paused, contents: contents, lastUpdate: now)
            }, size: .xxxLarge, viewport: portrait, widthClass: widthClass, style: style)
            try await capture("\(prefix)-qr", GuestShareView(event: live),
                              viewport: portrait, widthClass: widthClass, style: style)
            try await capture("\(prefix)-settings", NotificationSettings(app: app, events: [live, paused]),
                              viewport: portrait, widthClass: widthClass, style: style)
            try await capture("\(prefix)-create", CreateEventView(app: app, onCreated: { _ in }),
                              viewport: portrait, widthClass: widthClass, style: style)
            if pad {
                try await capture("\(prefix)-compact", NavigationStack {
                    QueueContent(event: paused, contents: contents, lastUpdate: now)
                }, size: .xxxLarge, viewport: CGSize(width: 390, height: 820),
                   widthClass: .compact, style: style)
            }
        }
    }

    // Run on a real iPad simulator, not just a phone resized in a screenshot.
    @MainActor
    func testIPadPortraitLandscapeAndCompactWindow() async throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("iPad-specific screen test; run on an iPad simulator.")
        }
        let now = Date()
        let guestURL = try XCTUnwrap(URL(string: "https://example.test/r/0123456789abcdef0123456789abcdef"))
        let live = EventSummary(id: "live", name: "Reception · Main Room", duration: 240, state: .open,
                                closesAt: now.addingTimeInterval(3600), guestURL: guestURL, alerts: nil, requestCount: 2)
        let paused = EventSummary(id: "paused", name: "Paused event", duration: 48, state: .closed,
                                  closesAt: now.addingTimeInterval(3600), guestURL: guestURL, alerts: nil, requestCount: 2)
        let song = Song(id: "track", title: "Sample guest request", artist: "Sample artist", count: 2,
                        status: .pending, firstSequence: 1, lastSequence: 2)
        var contents = QueueContents()
        contents.receive([song])
        let app = AppState()
        for (name, viewport, widthClass) in [
            ("portrait", CGSize(width: 820, height: 1180), UserInterfaceSizeClass.regular),
            ("landscape", CGSize(width: 1180, height: 820), UserInterfaceSizeClass.regular),
            ("compact-window", CGSize(width: 390, height: 820), UserInterfaceSizeClass.compact)
        ] {
            try await capture("ipad-events-\(name)", NavigationStack {
                EventListContent(events: [live, paused], onCreate: {})
            }, viewport: viewport, widthClass: widthClass)
            try await capture("ipad-queue-\(name)", NavigationStack {
                QueueContent(event: live, contents: contents, lastUpdate: now)
            }, viewport: viewport, widthClass: widthClass)
            try await capture("ipad-paused-\(name)", NavigationStack {
                QueueContent(event: paused, contents: contents, lastUpdate: now)
            }, size: .xxxLarge, viewport: viewport, widthClass: widthClass)
            try await capture("ipad-guest-qr-\(name)", GuestShareView(event: live),
                              viewport: viewport, widthClass: widthClass)
        }
        try await capture("ipad-settings", NotificationSettings(app: app, events: [live, paused]),
                          viewport: CGSize(width: 820, height: 1180), widthClass: .regular)
        try await capture("ipad-export", ExportSongsView(app: app, events: [live, paused]),
                          viewport: CGSize(width: 820, height: 1180), widthClass: .regular)
        try await capture("ipad-create", CreateEventView(app: app, onCreated: { _ in }),
                          viewport: CGSize(width: 1180, height: 820), widthClass: .regular)
        try await capture("ipad-sign-in", SignInScreen(app: app),
                          viewport: CGSize(width: 1180, height: 820), widthClass: .regular)
    }


    func testDismissalOnlyAppliesToCurrentDJAndVerificationWindow() throws {
        let name = UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let start = Date(timeIntervalSince1970: 1_812_831_264)
        var first = DJProfile(email: "dj@example.test", alerts: .off, verificationDueAt: start,
                              verificationDeadline: start.addingTimeInterval(6 * 86_400))
        let other = DJProfile(email: "other@example.test", alerts: .off, verificationDueAt: start,
                              verificationDeadline: first.verificationDeadline)
        XCTAssertNotNil(first.visibleConfirmation(in: store))
        store.set(first.verificationDeadline, forKey: first.reminderKey)
        XCTAssertNil(first.visibleConfirmation(in: store))
        XCTAssertNotNil(first.pendingConfirmation, "Verify Email must stay available in Settings")
        XCTAssertNotNil(other.visibleConfirmation(in: store))
        XCTAssertNotEqual(EventOrder.storageKey(first), EventOrder.storageKey(other))
        first.verificationDeadline = start.addingTimeInterval(16 * 86_400)
        XCTAssertNotNil(first.visibleConfirmation(in: store))
        first.verificationDueAt = nil
        first.verificationDeadline = nil
        XCTAssertNil(first.visibleConfirmation(in: store))
    }

    @MainActor
    func testSongPDFIncludesEachEventAndAllPagesWithoutLinks() throws {
        let date = Date()
        let url = try XCTUnwrap(URL(string: "https://example.test/r/private"))
        func queue(_ name: String, size: Int) -> QueueSnapshot {
            let event = EventSummary(id: name, name: name, duration: 6, state: .open,
                                     closesAt: date.addingTimeInterval(3600), guestURL: url, alerts: nil,
                                     requestCount: size * 2)
            let songs = (1...size).map { number in
                Song(id: "\(number)", title: "Track \(number)", artist: "Björk & Friends",
                     count: 2, status: .played, firstSequence: number, lastSequence: size + number)
            }
            return QueueSnapshot(event: event, songs: songs, updatedAt: date)
        }
        let first = queue("Main Stage", size: 48)
        let last = queue("Garden Set", size: 2)
        let full = try XCTUnwrap(PDFDocument(data: SongRequestPDF.render(queues: [first, last], includeStatus: true)))
        XCTAssertGreaterThan(full.pageCount, 2)
        let text = try XCTUnwrap(full.string)
        for expected in ["Main Stage", "Garden Set", "96 requests", "Played", "Track 48", "Continued"] {
            XCTAssertTrue(text.contains(expected), "Missing \(expected) from the PDF")
        }
        XCTAssertFalse(text.contains("example.test"))
        for index in 0..<full.pageCount {
            let page = try XCTUnwrap(full.page(at: index))
            XCTAssertTrue(page.annotations.isEmpty)
            XCTAssertTrue(page.string?.contains("Song requests") == true)
        }
        let single = try XCTUnwrap(PDFDocument(data: SongRequestPDF.render(queues: [last], includeStatus: false)))
        XCTAssertEqual(single.pageCount, 1)
        let shortText = try XCTUnwrap(single.string)
        XCTAssertTrue(shortText.contains("Garden Set"))
        XCTAssertFalse(shortText.contains("Main Stage"))
        XCTAssertFalse(shortText.contains("Status"))
        XCTAssertFalse(shortText.contains("Played"))
    }

    @MainActor
    func testPressFeedbackRespectsReduceMotionAndDisabledControls() throws {
        // Render the same record in each state, without relying on animation timing.
        let record = Vinyl(diameter: 56)
        let down = BoothPress(isPressed: true, scale: 0.9)
        let up = BoothPress(isPressed: false, scale: 0.9)
        func pixels<V: View>(_ view: V) throws -> Data {
            let image = try XCTUnwrap(ImageRenderer(content: view).uiImage)
            XCTAssertEqual(image.size, CGSize(width: 56, height: 56))
            return try XCTUnwrap(image.pngData())
        }

        let normal = try pixels(down.effect(on: record, enabled: true, reduceMotion: false))
        let reduced = try pixels(down.effect(on: record, enabled: true, reduceMotion: true))
        let disabled = try pixels(down.effect(on: record, enabled: false, reduceMotion: false))
        let released = try pixels(up.effect(on: record, enabled: true, reduceMotion: false))
        XCTAssertNotEqual(normal, reduced)
        XCTAssertNotEqual(reduced, released)
        XCTAssertEqual(reduced, try pixels(record.opacity(0.78)))
        XCTAssertEqual(disabled, released)
        XCTAssertEqual(released, try pixels(record))
    }

    // Render the presentation views directly. No device credentials, API calls or live QR links.
    @MainActor
    func testSmallPhoneLayouts() async throws {
        let updated = Date()
        let url = try XCTUnwrap(URL(string: "https://example.test/r/0123456789abcdef0123456789abcdef"))
        let live = EventSummary(id: "1", name: "Harper & Miles", duration: 6, state: .open,
                                closesAt: updated.addingTimeInterval(13_500), guestURL: url, alerts: nil, requestCount: 9)
        let draft = EventSummary(id: "2", name: "Rooftop Sessions", duration: 48, state: .draft,
                                 closesAt: nil, guestURL: url, alerts: nil, requestCount: 0)
        let closed = EventSummary(id: "3", name: "Summer Social", duration: 12, state: .closed,
                                  closesAt: updated.addingTimeInterval(3_600), guestURL: url, alerts: nil, requestCount: 38)
        let songs = [
            Song(id: "a", title: "September", artist: "Earth, Wind & Fire", count: 5, status: .next,
                 firstSequence: 1, lastSequence: 6),
            Song(id: "b", title: "Levitating", artist: "Dua Lipa", count: 2, status: .pending,
                 firstSequence: 2, lastSequence: 9),
            Song(id: "c", title: "I Wanna Dance with Somebody", artist: "Whitney Houston", count: 1,
                 status: .played, firstSequence: 7, lastSequence: 7),
            Song(id: "d", title: "Get Lucky", artist: "Daft Punk", count: 1, status: .skipped,
                 firstSequence: 8, lastSequence: 8)
        ]
        var contents = QueueContents()
        contents.receive([songs[0]])
        contents.receive(songs)
        contents.read("c")
        contents.read("d")

        let code = try XCTUnwrap(GuestQR.image(for: url))
        let posterURL = try GuestQR.printable(for: live, image: code)
        let page = try XCTUnwrap(PDFDocument(url: posterURL)?.page(at: 0))
        let poster = page.thumbnail(of: CGSize(width: 1224, height: 1584), for: .mediaBox)
        let printPreview = XCTAttachment(data: try XCTUnwrap(poster.pngData()), uniformTypeIdentifier: "public.png")
        printPreview.name = "NextHit-poster.png"
        printPreview.lifetime = .keepAlways
        add(printPreview)

        let sample = QueueSnapshot(event: live, songs: songs, updatedAt: updated)
        let pdf = SongRequestPDF.render(queues: [sample], includeStatus: true, generatedAt: updated)
        let requestPage = try XCTUnwrap(PDFDocument(data: pdf)?.page(at: 0))
        let image = requestPage.thumbnail(of: CGSize(width: 1224, height: 1584), for: .mediaBox)
        let requestPreview = XCTAttachment(data: try XCTUnwrap(image.pngData()), uniformTypeIdentifier: "public.png")
        requestPreview.name = "NextHit-song-report.png"
        requestPreview.lifetime = .keepAlways
        add(requestPreview)

        let app = AppState()
        try await capture("settings", NotificationSettings(app: app, events: [live, closed]))
        try await capture("export-songs", ExportSongsView(app: app, events: [live, draft, closed]))
        try await capture("export-empty", ExportSongsView(app: app, events: [draft]))
        try await capture("song", SongActions(song: songs[0], onStatus: { _ in }))
        try await capture("empty", NavigationStack { EventListContent(events: [], onCreate: {}) })
        try await capture("sign-in", SignInScreen(app: app))
        let address = "dj@example.test"
        let pending = EmailConfirmation(dueAt: updated, deadline: updated.addingTimeInterval(6 * 86_400))
        try await capture("verify-email", AccountSheet(app: app, action: .confirm(deadline: pending.deadline), email: address))
        try await capture("reset-password", AccountSheet(app: app, action: .reset, email: address))
        try await capture("delete-account", AccountSheet(app: app, action: .delete, email: address))
        try await capture("pending", NavigationStack {
            EventListContent(events: [], onCreate: {}, pendingConfirmation: pending, onHideConfirmation: {})
        })
        try await capture("events", NavigationStack {
            EventListContent(events: [live, draft, closed], onCreate: {})
                .navigationDestination(for: String.self) { _ in EmptyView() }
        })
        try await capture("draft", NavigationStack {
            QueueContent(event: draft, contents: QueueContents(), lastUpdate: updated)
        })
        for size in [DynamicTypeSize.large, .xxxLarge] {
            try await capture("register", AccountSheet(app: app, action: .register, email: ""), size: size)
            try await capture("create", CreateEventView(app: app, onCreated: { _ in }), size: size)
            try await capture("share", GuestShareView(event: live), size: size)
            try await capture("queue", NavigationStack {
                QueueContent(event: live, contents: contents, lastUpdate: updated)
            }, size: size)
            try await capture("paused-queue", NavigationStack {
                QueueContent(event: closed, contents: contents, lastUpdate: updated)
            }, size: size)
        }
    }

    @MainActor
    private func capture<Content: View>(_ name: String, _ content: Content, size: DynamicTypeSize = .large,
                                        viewport: CGSize? = nil, widthClass: UserInterfaceSizeClass = .compact,
                                        style: UIUserInterfaceStyle = .dark, palette: AccentPalette = .defaultValue) async throws {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("Screenshots require an iOS window scene.")
        }
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        window.overrideUserInterfaceStyle = style
        window.isHidden = false
        defer { window.isHidden = true }

        // Size the child independently of the particular simulator and model a
        // regular-width iPad or a compact multitasking window as appropriate.
        let dimensions = viewport ?? CGSize(width: 375, height: size == .large ? 812 : 667)
        let host = UIHostingController(rootView: content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Booth.background)
            .foregroundStyle(Booth.ink)
            .tint(palette.color)
            .environment(\.boothPalette, palette)
            .environment(\.dynamicTypeSize, size)
            .environment(\.horizontalSizeClass, widthClass)
            .environment(\.colorScheme, style == .dark ? .dark : .light))
        host.safeAreaRegions = []
        parent.addChild(host)
        parent.view.addSubview(host.view)
        host.view.frame = CGRect(origin: .zero, size: dimensions)
        host.didMove(toParent: parent)
        host.view.layoutIfNeeded()
        // Allow SwiftUI's initial tasks (including the QR renderer) to run before capturing.
        try await Task.sleep(for: .milliseconds(400))
        let bounds = host.view.bounds
        XCTAssertEqual(bounds.size, dimensions)
        let image = UIGraphicsImageRenderer(bounds: bounds).image { _ in
            _ = host.view.drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(data: try XCTUnwrap(image.pngData()), uniformTypeIdentifier: "public.png")
        attachment.name = "NextHit-\(name)\(size == .large ? "" : "-larger-text").png"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
