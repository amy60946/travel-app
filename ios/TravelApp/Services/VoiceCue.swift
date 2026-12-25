import AVFoundation
import UIKit

/// Yürüyüşte kısa sesli uyarı ("Rotadan çıktın"), kulaklıkta duyulsun
/// diye; anlatım çalarken konuşmaz (yalnızca titreşim), anlatımın üstüne
/// binmez. Uygulamanın dilinde, iPhone sesiyle (internet gerekmez).
@MainActor
final class VoiceCue {
    static let shared = VoiceCue()
    private let synthesizer = AVSpeechSynthesizer()

    func warn(_ text: String) {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        say(text)
    }

    func confirm(_ text: String) {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        say(text)
    }

    private func say(_ text: String) {
        guard !Narrator.shared.isSpeaking else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: WikipediaService.narrationLanguage == "tr" ? "tr-TR" : "en-US")
        synthesizer.speak(utterance)
    }
}
