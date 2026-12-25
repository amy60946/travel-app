import AVFoundation
import Foundation
import Speech

/// Sesle soru: mikrofonu dinler, iPhone'un konuşma tanımasıyla yazıya
/// çevirir (ücretsiz; destekleniyorsa telefonun içinde, ses dışarı
/// gitmez). Konuşma bitip 1,5 sn sessiz kalınca kendiliğinden durur.
/// Kulaklık (AirPods dahil) takılıysa kulaklığın mikrofonu kullanılır.
@MainActor
final class VoiceInput: ObservableObject {
    @Published private(set) var isListening = false
    @Published private(set) var transcript = ""
    /// 0...1, mikrofon düğmesinin dalgası için.
    @Published private(set) var level: Double = 0
    @Published private(set) var problem: String?

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silence: Task<Void, Never>?
    private var continuation: CheckedContinuation<String, Never>?
    private var lastChange = Date()

    /// Konuşma bitince söylenen yazı (boşsa hiçbir şey anlaşılmadı).
    func listen(language: AppLanguage) async -> String {
        stop()
        problem = nil
        transcript = ""
        guard await Self.authorize() else {
            problem = String(localized: "Mikrofon ya da konuşma tanıma izni kapalı. Ayarlar'dan izin ver.")
            return ""
        }
        guard let recognizer = SFSpeechRecognizer(locale: language.locale), recognizer.isAvailable else {
            problem = String(localized: "Konuşma tanıma şu an kullanılamıyor")
            return ""
        }
        // Anlatım duraklar; kulaklığın mikrofonu ve sesi birlikte açık.
        Narrator.shared.stop()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .measurement,
                                    options: [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker, .duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            problem = String(localized: "Mikrofon açılamadı")
            return ""
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .search
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        self.request = request
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else {
            problem = String(localized: "Mikrofon açılamadı")
            return ""
        }
        input.removeTap(onBus: 0)
        Self.installTap(on: input, format: format, request: request) { [weak self] level in
            Task { @MainActor in self?.level = level }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            problem = String(localized: "Mikrofon açılamadı")
            return ""
        }
        isListening = true
        lastChange = Date()
        task = Self.recognize(with: recognizer, request: request) { [weak self] text, isFinal, failed in
            Task { @MainActor in
                guard let self else { return }
                if let text, text != self.transcript {
                    self.transcript = text
                    self.lastChange = Date()
                }
                if isFinal || failed { self.finish() }
            }
        }
        // Konuşma bitti mi: söz başladıktan sonra 1,5 sn değişmezse; hiç
        // konuşulmazsa 8 sn; en uzun 45 sn.
        let started = Date()
        silence = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self else { return }
                let quiet = Date().timeIntervalSince(self.lastChange)
                let total = Date().timeIntervalSince(started)
                if (!self.transcript.isEmpty && quiet > 1.5) || (self.transcript.isEmpty && total > 8) || total > 45 {
                    self.finish()
                    return
                }
            }
        }
        return await withCheckedContinuation { self.continuation = $0 }
    }

    /// Dinlemeyi hemen bitirir (düğmeye yeniden basınca); o ana kadar
    /// söyleneni döner.
    func finish() {
        guard isListening else { return }
        isListening = false
        level = 0
        silence?.cancel()
        silence = nil
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        // Cevap yüksek kalitede (A2DP) çalsın: oynatma moduna dön.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        continuation?.resume(returning: text)
        continuation = nil
    }

    /// Dinlemeyi bırakır; söylenen kullanılmaz.
    func stop() {
        transcript = ""
        finish()
    }

    private static func authorize() async -> Bool {
        let speech: Bool = await withCheckedContinuation { continuation in
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized: continuation.resume(returning: true)
            case .notDetermined:
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
            default: continuation.resume(returning: false)
            }
        }
        guard speech else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }

    /// Ses dinleme ve tanıma geri çağrıları ses iş parçacığında çalışır
    /// (ana iş parçacığına bağlı değil).
    nonisolated private static func installTap(on input: AVAudioInputNode, format: AVAudioFormat,
                                               request: SFSpeechAudioBufferRecognitionRequest,
                                               level: @escaping @Sendable (Double) -> Void) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
            level(Self.level(of: buffer))
        }
    }

    nonisolated private static func recognize(with recognizer: SFSpeechRecognizer,
                                              request: SFSpeechAudioBufferRecognitionRequest,
                                              update: @escaping @Sendable (String?, Bool, Bool) -> Void)
        -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            update(result?.bestTranscription.formattedString, result?.isFinal ?? false, error != nil)
        }
    }

    nonisolated private static func level(of buffer: AVAudioPCMBuffer) -> Double {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<Int(buffer.frameLength) { sum += channel[index] * channel[index] }
        let rms = sqrt(sum / Float(buffer.frameLength))
        // -50 dB ... 0 dB → 0...1
        let decibels = 20 * log10(max(rms, 0.000_01))
        return Double(min(max((decibels + 50) / 50, 0), 1))
    }
}
