import CoreLocation
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Yapay zekâ rehberinin beyni: soruyu, gezginin nerede olduğunu ve
/// baktığı yeri (Wikipedia özeti) bir yapay zekâya sorar, kulaklıkta
/// okunacak kısa bir cevap alır.
///
/// Hangi yapay zekâ (Oguz'un isteği, 2026-12-25: kullanıcının ücretli
/// üyeliği varsa o kullanılsın):
/// 1. Kullanıcı Profil'den ChatGPT'ye bağlandıysa kendi ChatGPT üyeliği
///    ("ChatGPT ile giriş", OpenAI'ın resmi yolu; `ChatGPTConnection`).
/// 2. Yoksa (ya da ChatGPT cevap vermezse) ücretsiz Gemini, olmazsa Groq
///    (anahtarlar GitHub Secrets'ta; bütün kullanıcılar ortak ücretsiz kota).
/// 3. İnternet yoksa iPhone'un kendi yapay zekâsı (iOS 26, Apple
///    Intelligence açık telefonlarda; ücretsiz, telefondan çıkmaz).
///
/// Claude ve Gemini üyelikleri başka uygulamalarda kullanılamıyor
/// (Anthropic 2026-02'de yasakladı; Google AI Pro yalnızca AI Studio'da).
enum GuideBrain {
    /// Cevabı veren yapay zekâ (sohbette küçük yazıyla görünür).
    enum Engine: String, Codable, Equatable {
        case chatGPT, gemini, groq, onDevice

        var title: String {
            switch self {
            case .chatGPT: "ChatGPT"
            case .gemini: "Google Gemini"
            case .groq: "Groq"
            case .onDevice: String(localized: "iPhone yapay zekâsı")
            }
        }
    }

    /// Sohbetteki bir mesaj.
    struct Turn: Equatable, Codable {
        enum Role: String, Codable { case user, guide }
        var role: Role
        var text: String
    }

    struct Answer: Equatable {
        var text: String
        var engine: Engine
    }

    /// Rehbere giden bilgi: gezginin konumu, baktığı yer, yakındaki ve
    /// bugünkü kayıtlı yerler. Kayıtlı yerlerin yalnızca adı ve türü gider.
    struct Context: Equatable {
        struct Spot: Equatable {
            var name: String
            var category: String
            /// Konuma uzaklık (metre); konum yoksa nil.
            var meters: Int?
        }

        var language: AppLanguage = .current
        var latitude: Double?
        var longitude: Double?
        var city: String?
        /// Baktığı ya da yürüyüşte sıradaki yer.
        var focus: Spot?
        /// Bu yerin Wikipedia özeti (kısaltılmış).
        var focusInfo: String?
        var nearby: [Spot] = []
        /// Bugünün durakları, sırayla.
        var dayStops: [String] = []
        var now = Date()
    }

    // MARK: - Soru

    /// Soruyu sırayla yapay zekâlara sorar; ilk cevabı döner. Hiçbiri cevap
    /// vermezse nil.
    @MainActor
    static func answer(_ question: String, history: [Turn], context: Context) async -> Answer? {
        let system = instructions(for: context)
        let turns = Array(history.suffix(8)) + [Turn(role: .user, text: question)]
        if ChatGPTConnection.shared.isConnected,
           let text = await ChatGPTConnection.shared.respond(instructions: system, turns: turns) {
            return Answer(text: cleaned(text), engine: .chatGPT)
        }
        for provider in PlaceAI.providers {
            if let text = await askFree(provider, system: system, turns: turns) {
                return Answer(text: cleaned(text), engine: provider == .gemini ? .gemini : .groq)
            }
        }
        if let text = await askOnDevice(system: system, turns: turns) {
            return Answer(text: cleaned(text), engine: .onDevice)
        }
        return nil
    }

    /// Hiçbir yapay zekâya ulaşılamıyorsa (anahtar yok, iPhone yapay
    /// zekâsı da yok) rehber düğmesi yine görünür; cevapta bunu söyler.
    static var hasAnyEngine: Bool {
        PlaceAI.isAvailable || onDeviceAvailable
    }

    // MARK: - Talimat

    /// Rehberin talimatı: kulaklıkta okunacağı için kısa, düz cümleler;
    /// bilmediğini uydurmaz; bağlam bilgisi altta.
    static func instructions(for context: Context) -> String {
        let turkish = context.language == .turkish
        var lines: [String] = []
        lines.append("""
        You are the walking tour guide inside the TravelApp travel app. The traveller is walking \
        with headphones and your answer will be read aloud by a voice.
        """)
        lines.append(turkish
            ? "Always answer in natural, warm Turkish (Türkçe), even if the question has other words."
            : "Always answer in natural, warm English.")
        lines.append("""
        Keep it short: 2 to 5 spoken sentences, unless the traveller asks for more detail or a story. \
        Use plain sentences only: no lists, no markdown, no emojis, no links, no headings. \
        Write numbers and distances the way a person would say them. \
        Use the context below when it helps, and your own knowledge of history, culture and food. \
        If you are not sure about a fact, especially opening hours, prices or events, say so briefly \
        and suggest checking on the spot. Never invent places. For directions, give the general \
        direction and say the app's route button gives turn-by-turn walking directions. \
        Stay on travel topics; for safety or health emergencies tell them to call local emergency services.
        """)
        var facts: [String] = []
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEEE HH:mm"
        facts.append("Local time on the phone: \(formatter.string(from: context.now)).")
        if let city = context.city { facts.append("City: \(city).") }
        if let latitude = context.latitude, let longitude = context.longitude {
            facts.append(String(format: "Traveller's position: latitude %.5f, longitude %.5f.", latitude, longitude))
        } else {
            facts.append("The traveller's exact position is unknown.")
        }
        if let focus = context.focus {
            var line = "The traveller is looking at or walking to: \(focus.name) (\(focus.category))"
            if let meters = focus.meters { line += ", \(spokenDistance(meters)) away" }
            facts.append(line + ".")
        }
        if let info = context.focusInfo, !info.isEmpty {
            facts.append("About it (Wikipedia): \(info.prefix(1500))")
        }
        if !context.nearby.isEmpty {
            let list = context.nearby.prefix(8).map { spot in
                spot.meters.map { "\(spot.name) (\(spot.category), \(spokenDistance($0)))" }
                    ?? "\(spot.name) (\(spot.category))"
            }
            facts.append("Places the traveller saved nearby: \(list.joined(separator: "; ")).")
        }
        if !context.dayStops.isEmpty {
            facts.append("Today's planned stops in order: \(context.dayStops.prefix(12).joined(separator: ", ")).")
        }
        lines.append("Context:\n" + facts.joined(separator: "\n"))
        return lines.joined(separator: "\n\n")
    }

    static func spokenDistance(_ meters: Int) -> String {
        meters < 1000 ? "\(max(10, (meters / 10) * 10)) m" : String(format: "%.1f km", Double(meters) / 1000)
    }

    /// Okunacak metin: düşünme bölümü, markdown işaretleri ve fazla boşluk
    /// atılır.
    static func cleaned(_ text: String) -> String {
        var text = text
        if let end = text.range(of: "</think>") { text = String(text[end.upperBound...]) }
        text = text.replacingOccurrences(of: #"\*\*|__|`|^#+\s*"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?m)^\s*[-*•]\s+"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Ücretsiz bulut (Gemini, Groq)

    /// Gemini için düz metin istek; sohbet geçmişi "user"/"model" sırasıyla.
    static func geminiBody(system: String, turns: [Turn]) -> [String: Any] {
        [
            "systemInstruction": ["parts": [["text": system]]],
            "contents": turns.map { turn in
                ["role": turn.role == .user ? "user" : "model", "parts": [["text": turn.text]]]
            },
            "generationConfig": ["temperature": 0.6, "maxOutputTokens": 700],
        ]
    }

    static func groqBody(system: String, turns: [Turn], model: String) -> [String: Any] {
        var messages: [[String: Any]] = [["role": "system", "content": system]]
        messages += turns.map { ["role": $0.role == .user ? "user" : "assistant", "content": $0.text] }
        return ["model": model, "messages": messages, "temperature": 0.6, "max_tokens": 700]
    }

    private static func askFree(_ provider: PlaceAI.Provider, system: String, turns: [Turn]) async -> String? {
        // Uzaktan ayarlarda yapay zekâ kapatıldıysa (yönetim paneli) sorulmaz.
        guard RemoteConfig.isEnabled("ai"), let key = PlaceAI.apiKey(for: provider) else { return nil }
        let urlString: String
        let body: [String: Any]
        switch provider {
        case .gemini:
            urlString = "https://generativelanguage.googleapis.com/v1beta/models/\(PlaceAI.geminiModel):generateContent"
            body = geminiBody(system: system, turns: turns)
        case .groq:
            urlString = "https://api.groq.com/openai/v1/chat/completions"
            body = groqBody(system: system, turns: turns, model: PlaceAI.groqModel)
        }
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Groq'un Cloudflare'i varsayılan tarayıcı adını engelliyor.
        request.setValue("TravelApp/1.0", forHTTPHeaderField: "User-Agent")
        switch provider {
        case .gemini: request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        case .groq: request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        for attempt in 1...2 {
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let status = (response as? HTTPURLResponse)?.statusCode else { return nil }
            if status == 200 {
                let text = provider == .gemini ? PlaceAI.text(geminiResponse: data) : PlaceAI.text(groqResponse: data)
                guard let text, !cleaned(text).isEmpty else { return nil }
                return text
            }
            // Dakikalık sınır: kısa bekleme makulse bir kez daha; yoksa sıradaki servis.
            let wait = PlaceAI.retryDelay(header: (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After"),
                                          body: data)
            guard status == 429, attempt == 1, wait <= 4 else {
                Telemetry.error(provider == .gemini ? "guide_gemini" : "guide_groq", code: status)
                return nil
            }
            try? await Task.sleep(for: .seconds(wait))
        }
        return nil
    }

    // MARK: - iPhone yapay zekâsı (iOS 26)

    static var onDeviceAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let model = SystemLanguageModel.default
            guard case .available = model.availability else { return false }
            return model.supportsLocale(AppLanguage.current.locale)
        }
        #endif
        return false
    }

    private static func askOnDevice(system: String, turns: [Turn]) async -> String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), onDeviceAvailable {
            // Küçük model: geçmiş tek bir isteğe yazılır.
            var prompt = ""
            for turn in turns.dropLast() {
                prompt += (turn.role == .user ? "Traveller: " : "Guide: ") + turn.text + "\n"
            }
            prompt += "Traveller: " + (turns.last?.text ?? "")
            let session = LanguageModelSession(instructions: system)
            return try? await session.respond(to: prompt).content
        }
        #endif
        return nil
    }
}
