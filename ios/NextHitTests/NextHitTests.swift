import XCTest
@testable import NextHit

final class NextHitTests: XCTestCase {
    private func song(_ id: String, first: Int, latest: Int, count: Int = 1) -> Song {
        Song(id: id, title: id, artist: "Artist", count: count, status: .pending,
             firstSequence: first, lastSequence: latest, links: [])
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
