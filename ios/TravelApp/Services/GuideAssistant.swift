import CoreLocation
import Foundation

/// "Rehbere sor": gezerken kulaklıkla sesli ya da yazılı soru; cevap
/// uygulamanın içinde, anlatımla aynı sesle (Google Aoede, olmazsa iPhone
/// sesi) okunur ve sohbette yazılı da görünür. Sohbet uygulama açıkken
/// sürer (son 8 mesaj bağlam olarak gider); telefonda saklanmaz.
@MainActor
final class GuideAssistant: ObservableObject {
    static let shared = GuideAssistant()

    struct Message: Identifiable, Equatable {
        let id = UUID()
        var role: GuideBrain.Turn.Role
        var text: String
        var engine: GuideBrain.Engine?
    }

    @Published private(set) var messages: [Message] = []
    @Published private(set) var isThinking = false
    /// Cevaplar sesli okunsun mu (kapalıysa yalnızca yazı).
    @Published var speaksAnswers: Bool {
        didSet { UserDefaults.standard.set(speaksAnswers, forKey: "guideSpeaksAnswers") }
    }

    let voice = VoiceInput()
    private var asking: Task<Void, Never>?

    private init() {
        speaksAnswers = UserDefaults.standard.object(forKey: "guideSpeaksAnswers") as? Bool ?? true
    }

    /// Sohbet başlığı (oynatıcı çubuğunda görünen ad).
    static var narrationTitle: String { String(localized: "Rehber") }

    /// Soruyu sorar, cevabı sohbete ekler ve okur.
    func ask(_ question: String, context: GuideBrain.Context) {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        asking?.cancel()
        let history = messages.map { GuideBrain.Turn(role: $0.role, text: $0.text) }
        messages.append(Message(role: .user, text: question))
        isThinking = true
        asking = Task {
            let answer = await GuideBrain.answer(question, history: history, context: context)
            guard !Task.isCancelled else { return }
            isThinking = false
            guard let answer else {
                let text = GuideBrain.hasAnyEngine
                    ? String(localized: "Şu an cevap veremiyorum; internet bağlantını kontrol edip yeniden dener misin?")
                    : String(localized: "Rehber bu sürümde kapalı (yapay zekâ anahtarı yok).")
                messages.append(Message(role: .guide, text: text))
                return
            }
            messages.append(Message(role: .guide, text: answer.text, engine: answer.engine))
            // Panelde: rehber ne kadar kullanılıyor, hangi yapay zekâ cevaplıyor (soru gitmez).
            Telemetry.track("guide_answer", ["engine": .text(answer.engine.rawValue)])
            if speaksAnswers { speak(answer.text, language: context.language) }
        }
    }

    /// Mikrofonla sorar: konuşma bitince soru kendiliğinden gider.
    func askByVoice(context: @escaping @MainActor () -> GuideBrain.Context) {
        asking?.cancel()
        isThinking = false
        Task {
            let language = AppLanguage.current
            let question = await voice.listen(language: language)
            guard !question.isEmpty else { return }
            ask(question, context: context())
        }
    }

    func speak(_ text: String, language: AppLanguage) {
        Narrator.shared.speak(text, title: Self.narrationTitle, language: language.rawValue)
    }

    func clear() {
        asking?.cancel()
        isThinking = false
        voice.stop()
        messages = []
        if Narrator.shared.currentTitle == Self.narrationTitle { Narrator.shared.stop() }
    }

    // MARK: - Bağlam

    /// Rehberin bilgisi: konum, baktığı yer (Wikipedia özeti), konuma 1,5 km
    /// içindeki kayıtlı yerler ve bugünün durakları.
    static func context(store: AppStore, location: CLLocation?, focus: Place?, dayStops: [Place] = [],
                        summary: String? = nil) -> GuideBrain.Context {
        var context = GuideBrain.Context()
        context.latitude = location?.coordinate.latitude
        context.longitude = location?.coordinate.longitude
        func meters(_ place: Place) -> Int? { location.map { Int($0.distance(from: place.location)) } }
        if let focus {
            context.focus = .init(name: focus.name, category: focus.category.title, meters: meters(focus))
            context.city = focus.city
        }
        context.focusInfo = summary
        if let location {
            // Xcode uzun zincirlerde tür denetiminde zaman aşımına uğruyor; adım adım.
            var close: [(place: Place, meters: Double)] = []
            for place in store.places where place.id != focus?.id {
                let meters = location.distance(from: place.location)
                if meters < 1500 { close.append((place, meters)) }
            }
            close.sort { $0.meters < $1.meters }
            context.nearby = close.prefix(8).map { item -> GuideBrain.Context.Spot in
                GuideBrain.Context.Spot(name: item.place.name, category: item.place.category.title,
                                        meters: Int(item.meters))
            }
            if context.city == nil {
                var nearest: (city: String, meters: Double)?
                for place in store.places {
                    let meters = location.distance(from: place.location)
                    if meters < (nearest?.meters ?? 30_000) { nearest = (place.city, meters) }
                }
                context.city = nearest?.city
            }
        }
        context.dayStops = dayStops.map(\.name)
        return context
    }

    /// Yerin Wikipedia özeti (önbellekten; yoksa getirilir).
    static func summary(for place: Place, store: AppStore) async -> String? {
        guard let title = await store.wikipediaTitle(for: place) else { return nil }
        return await WikipediaService.shared.summary(englishTitle: title)?.extract
    }

    #if DEBUG
    /// Ekran görüntüsü için örnek sohbet.
    func demo(place: String) {
        messages = [
            Message(role: .user, text: String(localized: "\(place) neden önemli?")),
            Message(role: .guide, text: "\(place), Tokyo'nun en eski tapınağı; 628 yılında iki balıkçı kardeşin nehirde bulduğu küçük bir Kannon heykeli için kurulmuş. Kaminarimon kapısındaki dev kırmızı fener şehrin simgelerinden biri. Ana salona giden Nakamise sokağı da yüzyıllardır hacılara hizmet veren dükkânlarla dolu.", engine: .gemini),
            Message(role: .user, text: String(localized: "Yakında ne yiyebilirim?")),
            Message(role: .guide, text: "Nakamise'de sıcak ningyo-yaki ve kibi dango tadabilirsin. Doyurucu bir şey istersen kayıtlı yerlerinden Afuri ramen yaklaşık on dakika yürüme mesafesinde. Saatlerini gitmeden önce kontrol etmeni öneririm.", engine: .gemini),
        ]
    }
    #endif
}
