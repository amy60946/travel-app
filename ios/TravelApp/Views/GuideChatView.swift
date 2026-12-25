import SwiftUI

/// "Rehbere sor" penceresi (ChatGPT ve Gemini'nin sesli sohbeti gibi):
/// büyük mikrofon düğmesi, konuşma bitince soru kendiliğinden gider; cevap
/// kulaklıkta okunur ve yazılı da görünür. Yazarak da sorulur. Rehber, açık
/// yerin (ya da yürüyüşteki durağın) Wikipedia özetini, konumu ve yakındaki
/// kayıtlı yerleri bilir.
struct GuideChatView: View {
    /// Bakılan yer ya da yürüyüşte sıradaki durak.
    var focus: Place?
    /// Bugünün durakları (yürüyüşte).
    var dayStops: [Place] = []
    /// Açılınca hemen dinlemeye başlasın (yürüyüşteki mikrofon düğmesi).
    var listensOnAppear = false

    @EnvironmentObject private var store: AppStore
    @ObservedObject private var guide = GuideAssistant.shared
    @ObservedObject private var voice = GuideAssistant.shared.voice
    @ObservedObject private var chatGPT = ChatGPTConnection.shared
    @ObservedObject private var narrator = Narrator.shared
    @StateObject private var tracker = LocationTracker()
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var summary: String?
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if guide.messages.isEmpty {
                            emptyState
                        }
                        ForEach(guide.messages) { message in
                            bubble(message).id(message.id)
                        }
                        if guide.isThinking {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("Düşünüyor…").font(Theme.font(14)).foregroundStyle(Theme.muted)
                            }
                            .id("thinking")
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: guide.messages.count) { _, _ in
                    guard let last = guide.messages.last?.id else { return }
                    withAnimation { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
            inputBar
        }
        .background(.white)
        .font(Theme.body)
        .foregroundStyle(Theme.ink)
        .onAppear {
            tracker.start()
            if listensOnAppear { listen() }
        }
        .onDisappear {
            tracker.stop()
            voice.stop()
        }
        .task(id: focus?.id) {
            guard let focus else { return }
            summary = await GuideAssistant.summary(for: focus, store: store)
        }
    }

    private var context: GuideBrain.Context {
        GuideAssistant.context(store: store, location: tracker.location, focus: focus, dayStops: dayStops,
                               summary: summary)
    }

    // MARK: - Başlık

    private var header: some View {
        VStack(spacing: 4) {
            ZStack {
                VStack(spacing: 2) {
                    Text("Rehbere sor").font(Theme.font(18, .bold))
                    Text(engineLine).font(Theme.font(12)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                HStack {
                    CircleIconButton(systemImage: "xmark") { dismiss() }
                        .accessibilityLabel(Text("Kapat"))
                    Spacer()
                    CircleIconButton(systemImage: guide.speaksAnswers ? "speaker.wave.2.fill" : "speaker.slash.fill") {
                        guide.speaksAnswers.toggle()
                        if !guide.speaksAnswers, narrator.currentTitle == GuideAssistant.narrationTitle { narrator.stop() }
                    }
                    .accessibilityLabel(Text(guide.speaksAnswers ? LocalizedStringKey("Cevapları sesli okuma") : LocalizedStringKey("Cevapları sesli oku")))
                }
            }
            if let focus {
                Label(focus.name, systemImage: focus.category.symbol)
                    .font(Theme.font(13, .semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Theme.surface, in: Capsule())
                    .padding(.top, 6)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 8)
    }

    /// Cevapları hangi yapay zekâ veriyor.
    private var engineLine: String {
        if case .connected = chatGPT.state { return String(localized: "ChatGPT üyeliğinle") }
        return GuideBrain.hasAnyEngine ? String(localized: "Ücretsiz yapay zekâ") : String(localized: "Rehber kapalı")
    }

    // MARK: - Boş sohbet

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "sparkles")
                .font(.system(size: 28, weight: .semibold))
                .frame(width: 56, height: 56)
                .background(Theme.surface, in: Circle())
                .padding(.top, 12)
            Text("Gezerken merak ettiğini sor").font(Theme.font(22, .bold))
            Text("Mikrofona dokun ve konuş; cevap kulaklığında okunur. Yazarak da sorabilirsin.")
                .font(Theme.font(15))
                .foregroundStyle(Theme.muted)
            FlowSuggestions(suggestions: suggestions) { ask($0) }
                .padding(.top, 4)
            Label("Telefon cebindeyken: \"Hey Siri, TravelApp rehberine sor\"", systemImage: "airpodspro")
                .font(Theme.font(13))
                .foregroundStyle(Theme.muted)
                .padding(.top, 6)
        }
    }

    private var suggestions: [String] {
        if let focus {
            return [
                String(localized: "\(focus.name) neden önemli?"),
                String(localized: "Burada neye dikkat etmeliyim?"),
                String(localized: "Bana kısa bir hikâye anlat"),
                String(localized: "Yakında ne yiyebilirim?"),
            ]
        }
        return [
            String(localized: "Şu an neredeyim, çevrede ne var?"),
            String(localized: "Yakında ne yiyebilirim?"),
            String(localized: "Bugünkü rotamı özetle"),
        ]
    }

    // MARK: - Mesajlar

    @ViewBuilder
    private func bubble(_ message: GuideAssistant.Message) -> some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 50)
                Text(message.text)
                    .font(Theme.font(16))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Theme.ink, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text(message.text)
                    .font(Theme.font(16))
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                HStack(spacing: 12) {
                    Button {
                        guide.speak(message.text, language: AppLanguage.current)
                    } label: {
                        Label("Dinle", systemImage: "play.fill").font(Theme.font(13, .semibold))
                    }
                    .buttonStyle(.plain)
                    if let engine = message.engine {
                        Text(verbatim: engine.title).font(Theme.font(12)).foregroundStyle(Theme.muted)
                    }
                }
                .padding(.leading, 6)
            }
            .padding(.trailing, 30)
        }
    }

    // MARK: - Soru alanı

    private var inputBar: some View {
        VStack(spacing: 10) {
            if voice.isListening {
                Text(voice.transcript.isEmpty ? String(localized: "Dinliyorum…") : voice.transcript)
                    .font(Theme.font(16, .semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 20)
            } else if let problem = voice.problem ?? chatGPT.lastProblem {
                Text(problem).font(Theme.font(13)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
            }
            HStack(spacing: 10) {
                TextField("Bir şey sor…", text: $draft, axis: .vertical)
                    .font(Theme.font(16))
                    .lineLimit(1...4)
                    .focused($typing)
                    .submitLabel(.send)
                    .onSubmit { send() }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                if !draft.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button(action: send) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(Theme.ink, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Gönder"))
                } else {
                    micButton
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(.white)
        .overlay(alignment: .top) { Divider() }
        .animation(.snappy, value: voice.isListening)
    }

    /// Dinlerken sesle büyüyen halka; dokununca dinleme biter.
    private var micButton: some View {
        Button {
            if voice.isListening { voice.finish() } else { listen() }
        } label: {
            ZStack {
                Circle()
                    .fill(Theme.ink.opacity(0.12))
                    .frame(width: 56, height: 56)
                    .scaleEffect(voice.isListening ? 1 + voice.level * 0.5 : 0.8)
                    .animation(.easeOut(duration: 0.12), value: voice.level)
                Image(systemName: voice.isListening ? "stop.fill" : "mic.fill")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(Theme.ink, in: Circle())
            }
            .frame(width: 56, height: 56)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(voice.isListening ? LocalizedStringKey("Dinlemeyi bitir") : LocalizedStringKey("Sesle sor")))
    }

    private func listen() {
        typing = false
        guide.askByVoice { context }
    }

    private func send() {
        let text = draft
        draft = ""
        ask(text)
    }

    private func ask(_ text: String) {
        guide.ask(text, context: context)
    }
}

/// Öneri soruları: satıra sığdıkça yan yana kapsüller.
private struct FlowSuggestions: View {
    let suggestions: [String]
    let onTap: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(suggestions, id: \.self) { suggestion in
                Button { onTap(suggestion) } label: {
                    Text(suggestion)
                        .font(Theme.font(15, .semibold))
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.hairline))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// "Rehbere sor" düğmesi (yer penceresi ve yürüyüş): siyah zemin, beyaz yazı.
struct AskGuideButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Rehbere sor", systemImage: "sparkles")
                .font(Theme.font(15, .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(height: 40)
                .background(Theme.ink, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Yer penceresinde "Rehbere sor" kartı.
struct AskGuideCard: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Theme.ink, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("Rehbere sor").font(Theme.font(16, .semibold))
                    Text("Bu yer hakkında sesli ya da yazılı soru sor")
                        .font(Theme.font(13))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                Image(systemName: "mic.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.muted)
            }
            .padding(12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Profil → "Yapay zekâ rehberi": cevapları hangi yapay zekâ veriyor ve
/// ChatGPT üyeliğine bağlanma. Bağlı değilken ücretsiz yapay zekâ cevaplar.
struct GuideSettingsSection: View {
    @ObservedObject private var chatGPT = ChatGPTConnection.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Yapay zekâ rehberi")
                .font(Theme.font(13, .semibold))
                .foregroundStyle(Theme.muted)
                .padding(.leading, 4)
                .padding(.top, 28)
                .padding(.bottom, 6)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    Image(systemName: "sparkles").font(.system(size: 17, weight: .semibold)).frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("ChatGPT").font(Theme.font(16, .semibold))
                        Text(status).font(Theme.font(13)).foregroundStyle(Theme.muted).lineLimit(2)
                    }
                    Spacer(minLength: 4)
                    actionButton
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            Text("ChatGPT Plus ya da Pro üyeliğin varsa bağlan: rehberin cevapları senin ChatGPT'nden gelir. Bağlı değilken ücretsiz yapay zekâ (Gemini, Groq; internet yoksa iPhone'un kendi yapay zekâsı) cevaplar. Sesin yazıya çevrilmesi telefonunda yapılır.")
                .font(Theme.font(13))
                .foregroundStyle(Theme.muted)
                .padding(.horizontal, 4)
                .padding(.top, 8)
        }
    }

    private var status: String {
        switch chatGPT.state {
        case .disconnected: String(localized: "Bağlı değil")
        case .connecting: String(localized: "Bağlanıyor…")
        case .connected(let email, let model):
            [email, model].compactMap { $0 }.joined(separator: " · ").isEmpty
                ? String(localized: "Bağlı")
                : String(localized: "Bağlı: \([email, model].compactMap { $0 }.joined(separator: " · "))")
        case .expired: String(localized: "Oturum süresi bitti; yeniden bağlan")
        case .failed(let message): message
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch chatGPT.state {
        case .connecting:
            ProgressView()
        case .connected:
            Button("Bağlantıyı kes") { chatGPT.disconnect() }
                .font(Theme.font(14, .semibold))
                .buttonStyle(.plain)
                .foregroundStyle(Theme.muted)
        default:
            Button {
                Task { await chatGPT.connect() }
            } label: {
                Text("Bağlan")
                    .font(Theme.font(14, .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(Theme.ink, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}
