import XCTest
@testable import TravelApp

/// Yönetim paneli ve analiz (2026-12-25): anonim olaylar, günlük kullanım
/// sayaçları, uzaktan ayarlar, çökme raporunun kısaltılması.
@MainActor
final class TelemetryTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "TelemetryTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        RemoteConfig.override(nil)
        super.tearDown()
    }

    func testEventNamesAndPropsAreCleaned() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(Telemetry.sanitized(.init(name: "Bad Name", at: date, props: [:])))
        XCTAssertNil(Telemetry.sanitized(.init(name: "x", at: date, props: [:])))
        let long = String(repeating: "a", count: 200)
        let event = Telemetry.sanitized(.init(name: "place_added", at: date,
                                              props: ["city": .text(long), "Bad Key": "x", "count": 3]))
        XCTAssertEqual(event?.props["city"], .text(String(repeating: "a", count: 80)))
        XCTAssertNil(event?.props["Bad Key"])
        XCTAssertEqual(event?.props["count"], .number(3))
    }

    func testEventsEncodeAsServerExpects() throws {
        let event = Telemetry.Event(name: "usage", at: Date(timeIntervalSince1970: 0),
                                    props: ["google.details": 5, "city": "Tokyo"])
        let data = try Telemetry.coder.encoder.encode([event])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(object.first?["name"] as? String, "usage")
        XCTAssertEqual(object.first?["at"] as? String, "1970-01-01T00:00:00Z")
        let props = try XCTUnwrap(object.first?["props"] as? [String: Any])
        XCTAssertEqual(props["google.details"] as? Int, 5)
        XCTAssertEqual(props["city"] as? String, "Tokyo")
        let decoded = try Telemetry.coder.decoder.decode([Telemetry.Event].self, from: data)
        XCTAssertEqual(decoded, [event])
    }

    func testUsageCountersAreReportedOnceForPastDays() {
        let day1 = ISO8601DateFormatter().date(from: "2026-12-24T10:00:00Z")!
        let day2 = ISO8601DateFormatter().date(from: "2026-12-25T10:00:00Z")!
        UsageCounter.count("google.details", defaults: defaults, now: day1)
        UsageCounter.count("google.details", by: 2, defaults: defaults, now: day1)
        UsageCounter.count("voice.chars", by: 1200, defaults: defaults, now: day1)
        UsageCounter.count("google.details", defaults: defaults, now: day2)

        let past = UsageCounter.takePastDays(defaults, now: day2)
        XCTAssertEqual(past.count, 1)
        XCTAssertEqual(past.first?.1, ["google.details": 3, "voice.chars": 1200])
        XCTAssertEqual(UsageCounter.day(past.first!.0), "2026-12-24")
        // Bir kez alınır; bugünün sayacı yarına kalır.
        XCTAssertTrue(UsageCounter.takePastDays(defaults, now: day2).isEmpty)
        let next = ISO8601DateFormatter().date(from: "2026-12-26T01:00:00Z")!
        XCTAssertEqual(UsageCounter.takePastDays(defaults, now: next).first?.1, ["google.details": 1])
    }

    func testRemoteConfigSwitchesAndLimits() {
        let json = #"[{"key":"google","value":{"enabled":false,"nearby_daily":10}},{"key":"geoapify","value":{"enabled":true,"daily_credits":-5}}]"#
        let parsed = RemoteConfig.parse(Data(json.utf8))
        XCTAssertEqual(parsed?.count, 2)
        RemoteConfig.override(parsed)
        XCTAssertFalse(RemoteConfig.isEnabled("google"))
        XCTAssertTrue(RemoteConfig.isEnabled("geoapify"))
        XCTAssertTrue(RemoteConfig.isEnabled("ai"), "ayar yoksa açık")
        XCTAssertEqual(RemoteConfig.int("google", "nearby_daily", default: 40), 10)
        XCTAssertEqual(RemoteConfig.int("geoapify", "daily_credits", default: 1000), 1000, "eksi değer geçersiz")
        XCTAssertEqual(RemoteConfig.int("cloud_voice", "daily_chars", default: 60000), 60000)
        XCTAssertNil(RemoteConfig.parse(Data("bozuk".utf8)))
    }

    func testVoiceAllowanceFollowsRemoteLimit() {
        RemoteConfig.override(["cloud_voice": ["enabled": true, "daily_chars": 100, "monthly_chars": 1000]])
        let allowance = VoiceAllowance(defaults: defaults)
        XCTAssertEqual(allowance.remaining(now: Date()), 100)
    }

    func testGoogleUsageKeys() {
        XCTAssertEqual(GoogleAPI.usageKey(URL(string: "https://places.googleapis.com/v1/places:searchText")), "google.search")
        XCTAssertEqual(GoogleAPI.usageKey(URL(string: "https://places.googleapis.com/v1/places:searchNearby")), "google.nearby")
        XCTAssertEqual(GoogleAPI.usageKey(URL(string: "https://places.googleapis.com/v1/places/abc/photos/x/media")), "google.photo")
        XCTAssertEqual(GoogleAPI.usageKey(URL(string: "https://places.googleapis.com/v1/places/abc")), "google.details")
        XCTAssertEqual(GoogleAPI.usageKey(URL(string: "https://routes.googleapis.com/directions/v2:computeRoutes")), "google.routes")
        XCTAssertEqual(GoogleAPI.usageKey(URL(string: "https://texttospeech.googleapis.com/v1/text:synthesize")), "voice.requests")
    }

    func testLargeDiagnosticIsTrimmed() throws {
        let small = Data(#"{"callStackTree":{}}"#.utf8)
        XCTAssertEqual(Diagnostics.trimmed(small), small)
        let big = Data(("{\"x\":\"" + String(repeating: "a", count: 100_000) + "\"}").utf8)
        let trimmed = Diagnostics.trimmed(big)
        XCTAssertLessThan(trimmed.count, 60_000)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: trimmed) as? [String: Any])
        XCTAssertEqual(object["truncated"] as? Bool, true)
    }

    func testBlockedTravelersAreRemembered() {
        let owner = UUID()
        Moderation.setBlocked(owner, true)
        XCTAssertTrue(Moderation.blockedTravelers.contains(owner))
        Moderation.setBlocked(owner, false)
        XCTAssertFalse(Moderation.blockedTravelers.contains(owner))
    }
}
