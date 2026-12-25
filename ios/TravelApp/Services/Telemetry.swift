import Foundation
import UIKit

/// Anonim kullanım ölçümü (Oguz, 2026-12-25: yönetim paneli ve analiz).
///
/// Örnek alınanlar: TelemetryDeck ve Aptabase (gizlilik öncelikli uygulama
/// analizi). Telefonda rastgele bir kimlik üretilir; hesapla, Apple
/// kimliğiyle ya da reklam kimliğiyle bağlantısı yoktur. Gönderilenler:
/// olay adı ("trip_created" gibi), küçük özellikler (şehir adı, kaynak),
/// uygulama sürümü, iOS sürümü ve uygulamanın dili. Konum, yer koordinatı,
/// ad, e-posta, not gönderilmez.
///
/// Profil → "Anonim kullanım verisi" kapatılınca kuyruk silinir, sunucudaki
/// kayıtlar silinir (`forget_install`), kimlik unutulur.
///
/// Olaylar telefonda kuyrukta birikir; 20 olay olunca, 60 saniyede bir ya da
/// uygulama arka plana geçince tek istekte gönderilir (Supabase
/// `rpc/track`). İnternet yoksa sonra gönderilir.
@MainActor
final class Telemetry {
    static let shared = Telemetry()

    /// Olay özelliği: yazı ya da sayı.
    enum Value: Codable, Hashable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral {
        case text(String)
        case number(Int)

        init(stringLiteral value: String) { self = .text(value) }
        init(integerLiteral value: Int) { self = .number(value) }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Int.self) {
                self = .number(number)
            } else {
                self = .text(try container.decode(String.self))
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .text(let text): try container.encode(text)
            case .number(let number): try container.encode(number)
            }
        }
    }

    struct Event: Codable, Equatable {
        var name: String
        var at: Date
        var props: [String: Value]
    }

    nonisolated static let enabledKey = "telemetry.enabled"
    private static let installKey = "telemetry.installID"
    private static let queueKey = "telemetry.queue"
    private static let lastOpenKey = "telemetry.lastOpen"
    nonisolated static let maxQueue = 300
    nonisolated static let batchSize = 50

    private let defaults: UserDefaults
    private(set) var queue: [Event] = []
    private var flushTask: Task<Void, Never>?
    private var sending = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [Self.enabledKey: true])
        if let data = defaults.data(forKey: Self.queueKey),
           let saved = try? Self.coder.decoder.decode([Event].self, from: data) {
            queue = saved
        }
    }

    // MARK: - Açık mı

    /// Kullanıcı kapatmadıysa ve sunucu ayarlıysa. Geliştirme sürümünün
    /// ekran görüntüsü açılışları ve testler ölçülmez.
    nonisolated static var isActive: Bool {
        guard UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true else { return false }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return false }
        #if DEBUG
        if UserDefaults.standard.string(forKey: "screen") != nil { return false }
        #endif
        return Supabase.url != nil && Supabase.anonKey != nil
    }

    var isEnabled: Bool { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }

    /// Profil'deki anahtar. Kapatınca kuyruk ve sunucudaki kayıtlar silinir.
    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        defaults.set(enabled, forKey: Self.enabledKey)
        if enabled { return }
        let oldID = defaults.string(forKey: Self.installKey).flatMap(UUID.init)
        queue = []
        persist()
        defaults.removeObject(forKey: Self.installKey)
        UsageCounter.reset(defaults)
        guard let oldID, Supabase.url != nil else { return }
        Task.detached {
            if let request = try? Supabase.request("rest/v1/rpc/forget_install", method: "POST",
                                                   json: ["install_id": oldID.uuidString]) {
                _ = try? await Supabase.send(request)
            }
        }
    }

    /// Rastgele cihaz kimliği (ilk olayda üretilir).
    var installID: UUID {
        if let text = defaults.string(forKey: Self.installKey), let id = UUID(uuidString: text) { return id }
        let id = UUID()
        defaults.set(id.uuidString, forKey: Self.installKey)
        return id
    }

    // MARK: - Olay

    /// Her yerden çağrılabilir: `Telemetry.track("walk_started", ["city": "Tokyo"])`.
    nonisolated static func track(_ name: String, _ props: [String: Value] = [:]) {
        guard isActive else { return }
        let now = Date()
        Task { @MainActor in shared.record(name, props, at: now) }
    }

    /// Hata ölçümü (panelde "Hatalar"): hangi servis, hangi kod.
    nonisolated static func error(_ service: String, code: Int) {
        track("error", ["service": .text(service), "code": .text(String(code))])
    }

    func record(_ name: String, _ props: [String: Value], at date: Date) {
        guard let event = Self.sanitized(Event(name: name, at: date, props: props)) else { return }
        queue.append(event)
        if queue.count > Self.maxQueue { queue.removeFirst(queue.count - Self.maxQueue) }
        persist()
        if queue.count >= 20 {
            flush()
        } else if flushTask == nil {
            flushTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                self?.flushTask = nil
                self?.flush()
            }
        }
    }

    /// Olay adı küçük harf, rakam, "_" ve "."; özellik yazıları kısaltılır,
    /// en çok 12 özellik.
    nonisolated static func sanitized(_ event: Event) -> Event? {
        guard event.name.range(of: "^[a-z][a-z0-9_.]{1,39}$", options: .regularExpression) != nil else { return nil }
        var props: [String: Value] = [:]
        for (key, value) in event.props.sorted(by: { $0.key < $1.key }).prefix(12) {
            guard key.range(of: "^[a-z0-9_.]{1,40}$", options: .regularExpression) != nil else { continue }
            switch value {
            case .text(let text): props[key] = .text(String(text.prefix(80)))
            case .number: props[key] = value
            }
        }
        var clean = event
        clean.props = props
        return clean
    }

    // MARK: - Oturum

    /// Uygulama öne gelince: 30 dakikadan uzun aradan sonra "app_open";
    /// dünün kullanım sayaçları da gönderilir.
    func appBecameActive(now: Date = Date()) {
        // Uzaktan ayarlar ölçüm kapalıyken de okunur (servisleri kapatma düğmeleri).
        Task { await RemoteConfig.refresh() }
        guard Self.isActive else { return }
        let last = defaults.object(forKey: Self.lastOpenKey) as? Date ?? .distantPast
        if now.timeIntervalSince(last) > 30 * 60 {
            record("app_open", [:], at: now)
        }
        defaults.set(now, forKey: Self.lastOpenKey)
        for (day, counts) in UsageCounter.takePastDays(defaults, now: now) {
            record("usage", counts.mapValues(Value.number), at: day)
        }
        flush()
        Diagnostics.shared.retryPending()
    }

    func appWentToBackground() {
        defaults.set(Date(), forKey: Self.lastOpenKey)
        flush()
    }

    // MARK: - Gönderme

    func flush() {
        flushTask?.cancel()
        flushTask = nil
        guard Self.isActive, !sending, !queue.isEmpty else { return }
        let batch = Array(queue.prefix(Self.batchSize))
        guard let urlRequest = try? request(for: batch) else { return }
        sending = true
        Task { [weak self] in
            let outcome = await Self.send(urlRequest)
            guard let self else { return }
            self.sending = false
            // Gönderildi ya da sunucu paketi kabul etmedi (bir daha da etmez): kuyruktan çıkar.
            if outcome != .retryLater {
                self.queue.removeFirst(min(batch.count, self.queue.count))
                self.persist()
                if outcome == .sent, !self.queue.isEmpty { self.flush() }
            }
        }
    }

    func request(for batch: [Event]) throws -> URLRequest {
        let events = try JSONSerialization.jsonObject(with: Self.coder.encoder.encode(batch))
        return try Supabase.request("rest/v1/rpc/track", method: "POST", json: [
            "install_id": installID.uuidString,
            "app_version": Self.appVersion,
            "os_version": UIDevice.current.systemVersion,
            "lang": AppLanguage.current.rawValue,
            "events": events,
        ])
    }

    enum Outcome { case sent, rejected, retryLater }

    nonisolated private static func send(_ request: URLRequest) async -> Outcome {
        do {
            try await Supabase.send(request)
            return .sent
        } catch Supabase.Failure.http(let status, _) where (400..<500).contains(status) && status != 429 {
            return .rejected
        } catch {
            return .retryLater
        }
    }

    private func persist() {
        if let data = try? Self.coder.encoder.encode(queue) {
            defaults.set(data, forKey: Self.queueKey)
        }
    }

    nonisolated static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    nonisolated static let coder: (encoder: JSONEncoder, decoder: JSONDecoder) = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (encoder, decoder)
    }()
}

/// Ücretli olabilecek servislerin telefon başına günlük sayaçları
/// ("google.details", "voice.chars", "geoapify.credits"...). Ertesi gün
/// "usage" olayı olarak gönderilir; panel bunlardan aylık ücretsiz kotaya
/// ne kadar yaklaşıldığını gösterir.
enum UsageCounter {
    private static let prefix = "telemetry.usage|"
    private static let lock = NSLock()

    static func count(_ key: String, by amount: Int = 1, defaults: UserDefaults = .standard, now: Date = Date()) {
        guard amount > 0, Telemetry.isActive || defaults !== UserDefaults.standard else { return }
        lock.lock()
        defer { lock.unlock() }
        let storageKey = prefix + day(now)
        var counts = defaults.dictionary(forKey: storageKey) as? [String: Int] ?? [:]
        counts[key, default: 0] += amount
        defaults.set(counts, forKey: storageKey)
    }

    /// Bugünden önceki günlerin sayaçları (alınınca silinir).
    static func takePastDays(_ defaults: UserDefaults, now: Date = Date()) -> [(Date, [String: Int])] {
        lock.lock()
        defer { lock.unlock() }
        let today = day(now)
        var result: [(Date, [String: Int])] = []
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            let dayText = String(key.dropFirst(prefix.count))
            guard dayText < today else { continue }
            if let counts = defaults.dictionary(forKey: key) as? [String: Int], !counts.isEmpty,
               let date = noon(dayText) {
                result.append((date, counts))
            }
            defaults.removeObject(forKey: key)
        }
        return result.sorted { $0.0 < $1.0 }
    }

    static func reset(_ defaults: UserDefaults) {
        lock.lock()
        defer { lock.unlock() }
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            defaults.removeObject(forKey: key)
        }
    }

    /// Sunucuyla aynı gün: UTC.
    static func day(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func noon(_ day: String) -> Date? {
        ISO8601DateFormatter().date(from: day + "T12:00:00Z")
    }
}
