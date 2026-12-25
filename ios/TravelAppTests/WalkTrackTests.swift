import CoreLocation
import XCTest
@testable import TravelApp

/// Yürüyüş kaydı ve rota takibi (AllTrails gibi): iz ve mesafe, belirsiz
/// konum alınmaz, rotadan 50 m çıkınca bir kez uyarı, 30 m'ye dönünce
/// "rotaya döndün"; rotaya hiç girilmeden uyarı yok.
final class WalkTrackTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let base = CLLocationCoordinate2D(latitude: 35.7148, longitude: 139.7967)

    private func coordinate(north: Double, east: Double = 0) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: base.latitude + north / 111_320,
                               longitude: base.longitude + east / (111_320 * cos(base.latitude * .pi / 180)))
    }

    private func sample(north: Double, east: Double = 0, after seconds: TimeInterval,
                        accuracy: CLLocationAccuracy = 8) -> CLLocation {
        CLLocation(coordinate: coordinate(north: north, east: east), altitude: 0, horizontalAccuracy: accuracy,
                   verticalAccuracy: 10, timestamp: start.addingTimeInterval(seconds))
    }

    /// Kuzeye giden 1 km'lik düz yol.
    private var route: [[CLLocationCoordinate2D]] { [[coordinate(north: 0), coordinate(north: 1000)]] }

    func testDistanceAndTime() {
        var track = WalkTrack()
        for step in 0...10 {
            _ = track.add(sample(north: Double(step) * 20, after: Double(step) * 15), route: route)
        }
        XCTAssertEqual(track.meters, 200, accuracy: 2)
        XCTAssertEqual(track.seconds, 150)
        XCTAssertEqual(track.points.count, 11)
    }

    func testIgnoresJitterAndBadFixes() {
        var track = WalkTrack()
        _ = track.add(sample(north: 0, after: 0), route: route)
        _ = track.add(sample(north: 2, after: 5), route: route) // titreme
        _ = track.add(sample(north: 300, after: 10, accuracy: 80), route: route) // belirsiz
        _ = track.add(sample(north: 900, after: 12), route: route) // sıçrama
        XCTAssertEqual(track.meters, 0)
        _ = track.add(sample(north: 30, after: 30), route: route)
        XCTAssertEqual(track.meters, 30, accuracy: 1)
    }

    func testOffRouteWarnsOnceAndComesBack() {
        var track = WalkTrack()
        var events: [WalkTrack.Event] = []
        let path: [(Double, Double)] = [(0, 0), (50, 5), (100, 40), (150, 70), (200, 90), (250, 120), (300, 20), (350, 5)]
        for (index, point) in path.enumerated() {
            if let event = track.add(sample(north: point.0, east: point.1, after: Double(index) * 40), route: route) {
                events.append(event)
            }
        }
        XCTAssertEqual(events.count, 2)
        if case .leftRoute(let meters) = events.first { XCTAssertEqual(meters, 90, accuracy: 2) } else { XCTFail() }
        XCTAssertEqual(events.last, .backOnRoute)
        XCTAssertFalse(track.isOffRoute)
    }

    func testOneStrayFixDoesNotWarn() {
        var track = WalkTrack()
        let path: [(Double, Double)] = [(0, 0), (50, 0), (100, 80), (150, 0), (200, 0)]
        let events = path.enumerated().compactMap { index, point in
            track.add(sample(north: point.0, east: point.1, after: Double(index) * 40), route: route)
        }
        XCTAssertTrue(events.isEmpty)
    }

    func testNoWarningBeforeJoiningRoute() {
        var track = WalkTrack()
        // Otelden rotaya doğru yürüyor (rotanın 300 m doğusundan).
        let path: [(Double, Double)] = [(0, 300), (0, 250), (0, 200), (0, 150), (0, 100)]
        let events = path.enumerated().compactMap { index, point in
            track.add(sample(north: point.0, east: point.1, after: Double(index) * 40), route: route)
        }
        XCTAssertTrue(events.isEmpty)
        XCTAssertFalse(track.joinedRoute)
    }

    func testDistanceToLine() {
        let distance = WalkTrack.distance(from: coordinate(north: 500, east: 40), to: route)
        XCTAssertEqual(distance ?? 0, 40, accuracy: 1)
        XCTAssertNil(WalkTrack.distance(from: base, to: []))
        // Test noktaları küre yaklaşıyla, uzunluk Apple'ın elipsoidiyle: binde birkaç fark.
        XCTAssertEqual(WalkTrack.length(of: route[0]), 1000, accuracy: 10)
    }

    func testClock() {
        XCTAssertEqual(WalkTrack.clock(65), "1:05")
        XCTAssertEqual(WalkTrack.clock(3725), "1:02:05")
    }
}
