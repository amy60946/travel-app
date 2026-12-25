import Foundation

/// Uzaktan ayarlar (Firebase Remote Config gibi, ama Supabase'te):
/// yönetim panelinden ücretli olabilecek servisler kapatılır ya da telefon
/// başı sınırları değiştirilir; uygulama bir sonraki açılışta uyar.
///
/// Supabase `app_config` tablosu: `google`, `cloud_voice`, `geoapify`, `ai`.
/// Her biri `{"enabled": true, ...sınırlar}`. Ayar gelmezse (internet yok,
/// sunucu yok) son bilinen değer, o da yoksa uygulamadaki varsayılan geçerli.
enum RemoteConfig {
    private static let storageKey = "remoteConfig.values"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: [String: Any]]?

    /// Servis açık mı (ayar yoksa açık).
    static func isEnabled(_ service: String) -> Bool {
        values()[service]?["enabled"] as? Bool ?? true
    }

    /// Sayısal sınır; ayar yoksa ya da geçersizse `fallback`.
    static func int(_ service: String, _ key: String, default fallback: Int) -> Int {
        guard let number = values()[service]?[key] as? NSNumber else { return fallback }
        let value = number.intValue
        return value >= 0 ? value : fallback
    }

    static func values() -> [String: [String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        if let cache { return cache }
        let stored = UserDefaults.standard.data(forKey: storageKey).flatMap(parse) ?? [:]
        cache = stored
        return stored
    }

    /// Sunucudan okur (uygulama öne gelince).
    static func refresh() async {
        guard Supabase.url != nil, Supabase.anonKey != nil,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              let request = try? Supabase.request("rest/v1/app_config",
                                                  query: [URLQueryItem(name: "select", value: "key,value")]),
              let data = try? await Supabase.send(request),
              let parsed = parse(data) else { return }
        store(parsed, data: data)
    }

    static func store(_ parsed: [String: [String: Any]], data: Data) {
        lock.lock()
        defer { lock.unlock() }
        cache = parsed
        UserDefaults.standard.set(data, forKey: storageKey)
    }

    /// `[{"key": "google", "value": {"enabled": false}}]` → `["google": ["enabled": false]]`.
    static func parse(_ data: Data) -> [String: [String: Any]]? {
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        var result: [String: [String: Any]] = [:]
        for row in rows {
            if let key = row["key"] as? String, let value = row["value"] as? [String: Any] {
                result[key] = value
            }
        }
        return result
    }

    #if DEBUG
    /// Yalnızca testler için.
    static func override(_ values: [String: [String: Any]]?) {
        lock.lock()
        defer { lock.unlock() }
        cache = values
    }
    #endif
}
