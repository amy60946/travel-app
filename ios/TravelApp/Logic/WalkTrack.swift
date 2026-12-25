import CoreLocation

/// Yürüyüşün kaydı (AllTrails'in kayıt ve rota takibi gibi): yürünen iz
/// (haritada çizilir), yürünen mesafe ve süre, rotadan çıkınca uyarı.
///
/// - İz: belirsiz konumlar (30 m'den kötü) ve yerinde titreme (5 m'den
///   kısa adım) alınmaz; bir anda 50 m/sn'den hızlı sıçrama da alınmaz.
/// - Rotadan çıkma: AllTrails gibi planlanan yoldan 50 m uzaklaşınca
///   (art arda iki konumda) bir kez uyarır; yola 30 m yaklaşınca "rotaya
///   döndün" der ve uyarı yeniden kurulur. Yürüyüş rotanın dışından
///   (otelden, metrodan) başlayabildiği için uyarı ancak rotaya bir kez
///   girildikten sonra çalışır.
struct WalkTrack {
    enum Event: Equatable {
        /// Rotadan çıktın; rotaya en yakın uzaklık (metre).
        case leftRoute(meters: Double)
        case backOnRoute
    }

    private(set) var points: [CLLocationCoordinate2D] = []
    private(set) var meters: Double = 0
    private(set) var startedAt: Date?
    private(set) var lastAt: Date?
    /// Rotadan çıkmış mı (uyarı verildi, yola dönmedi).
    private(set) var isOffRoute = false
    /// Rotaya bir kez girildi mi (uyarı ancak ondan sonra).
    private(set) var joinedRoute = false

    private var last: CLLocation?
    private var farCount = 0

    static let worstAccuracy: CLLocationAccuracy = 30
    static let minStep: CLLocationDistance = 5
    static let offRouteMeters: Double = 50
    static let backOnRouteMeters: Double = 30

    /// Geçen süre (saniye), ilk konumdan son konuma.
    var seconds: TimeInterval {
        guard let startedAt, let lastAt else { return 0 }
        return max(0, lastAt.timeIntervalSince(startedAt))
    }

    /// Yeni konum. `route`: planlanan yürüme yolu (bacaklar). Uyarı ya da
    /// dönüş olduysa onu verir.
    mutating func add(_ location: CLLocation, route: [[CLLocationCoordinate2D]]) -> Event? {
        guard location.horizontalAccuracy >= 0, location.horizontalAccuracy <= Self.worstAccuracy else { return nil }
        if startedAt == nil { startedAt = location.timestamp }
        lastAt = location.timestamp
        if let last {
            let step = location.distance(from: last)
            let time = location.timestamp.timeIntervalSince(last.timestamp)
            if step >= Self.minStep, time <= 0 || step / time < 50 {
                meters += step
                points.append(location.coordinate)
                self.last = location
            }
        } else {
            points.append(location.coordinate)
            last = location
        }
        return checkRoute(location.coordinate, route: route)
    }

    private mutating func checkRoute(_ point: CLLocationCoordinate2D, route: [[CLLocationCoordinate2D]]) -> Event? {
        guard let distance = Self.distance(from: point, to: route) else { return nil }
        if distance <= Self.backOnRouteMeters {
            joinedRoute = true
            farCount = 0
            if isOffRoute {
                isOffRoute = false
                return .backOnRoute
            }
            return nil
        }
        guard joinedRoute, !isOffRoute else { return nil }
        if distance > Self.offRouteMeters {
            farCount += 1
            if farCount >= 2 {
                isOffRoute = true
                return .leftRoute(meters: distance)
            }
        } else {
            farCount = 0
        }
        return nil
    }

    /// Noktanın çizgilere en yakın uzaklığı (metre); çizgi yoksa nil.
    static func distance(from point: CLLocationCoordinate2D, to lines: [[CLLocationCoordinate2D]]) -> Double? {
        var best: Double?
        // Kısa mesafede düz düzlem yeterli: enlem/boylam metreye çevrilir.
        let metersPerDegree = 111_320.0
        let scale = cos(point.latitude * .pi / 180)
        func project(_ c: CLLocationCoordinate2D) -> (x: Double, y: Double) {
            ((c.longitude - point.longitude) * metersPerDegree * scale, (c.latitude - point.latitude) * metersPerDegree)
        }
        for line in lines {
            if line.count == 1 {
                let p = project(line[0])
                best = min(best ?? .infinity, (p.x * p.x + p.y * p.y).squareRoot())
                continue
            }
            for (a, b) in zip(line, line.dropFirst()) {
                let p = project(a), q = project(b)
                let dx = q.x - p.x, dy = q.y - p.y
                let lengthSquared = dx * dx + dy * dy
                var t = lengthSquared > 0 ? -(p.x * dx + p.y * dy) / lengthSquared : 0
                t = min(max(t, 0), 1)
                let x = p.x + t * dx, y = p.y + t * dy
                best = min(best ?? .infinity, (x * x + y * y).squareRoot())
            }
        }
        return best
    }

    /// Çizginin uzunluğu (metre).
    static func length(of line: [CLLocationCoordinate2D]) -> Double {
        zip(line, line.dropFirst()).reduce(0) { total, pair in
            total + CLLocation(latitude: pair.0.latitude, longitude: pair.0.longitude)
                .distance(from: CLLocation(latitude: pair.1.latitude, longitude: pair.1.longitude))
        }
    }

    /// "1:05:12" ya da "24:08" gibi süre.
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600, minutes = total % 3600 / 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}
