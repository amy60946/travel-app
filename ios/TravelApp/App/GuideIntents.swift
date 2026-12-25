import AppIntents
import CoreLocation

/// "Hey Siri, TravelApp rehberine sor": telefon cepte, kulaklık takılıyken
/// ekrana bakmadan soru. Siri soruyu sorar, rehber cevaplar, Siri cevabı
/// kulaklıkta okur. Uygulama açılmaz; rehber son bilinen konumu ve
/// yakındaki kayıtlı yerleri bilir.
struct AskGuideIntent: AppIntent {
    static let title: LocalizedStringResource = "Rehbere sor"
    static let description = IntentDescription("Gezerken TravelApp rehberine sesli soru sor.")
    static let openAppWhenRun = false

    @Parameter(title: "Soru", requestValueDialog: IntentDialog("Ne sormak istersin?"))
    var question: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let store = AppStore.current ?? AppStore()
        // Son bilinen konum (yeni konum istemez; izin yoksa nil).
        let location = CLLocationManager().location
        let focus = location.flatMap { here in
            store.places.filter { here.distance(from: $0.location) < 150 }
                .min { here.distance(from: $0.location) < here.distance(from: $1.location) }
        }
        var summary: String?
        if let focus { summary = await GuideAssistant.summary(for: focus, store: store) }
        let context = GuideAssistant.context(store: store, location: location, focus: focus, summary: summary)
        let answer = await GuideBrain.answer(question, history: [], context: context)
        let text = answer?.text ?? String(localized: "Şu an cevap veremiyorum; internet bağlantını kontrol edip yeniden dener misin?")
        return .result(value: text, dialog: "\(text)")
    }
}

struct TravelAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskGuideIntent(),
            phrases: [
                "\(.applicationName) rehberine sor",
                "\(.applicationName) rehberi",
                "\(.applicationName) ile soru sor",
                "Ask \(.applicationName) guide",
                "Ask the \(.applicationName) guide",
            ],
            shortTitle: "Rehbere sor",
            systemImageName: "sparkles"
        )
    }
}
