import SwiftUI

/// Uygulamadan sunucuya giden kullanıcı istekleri: geri bildirim, gezi
/// bildirme ve gezgini gizleme (App Store kuralı 1.2: kullanıcı içeriğinde
/// bildir ve engelle). Hepsi yönetim panelinde görünür.
enum Moderation {
    enum FeedbackKind: String, CaseIterable, Identifiable {
        case idea, bug, other
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .idea: "Öneri"
            case .bug: "Hata"
            case .other: "Diğer"
            }
        }
    }

    enum ReportReason: String, CaseIterable, Identifiable {
        case spam, offensive, `private`, other
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .spam: "Reklam ya da istenmeyen içerik"
            case .offensive: "Rahatsız edici içerik"
            case .private: "Kişisel bilgi içeriyor"
            case .other: "Başka bir sorun"
            }
        }
    }

    @MainActor
    static func sendFeedback(kind: FeedbackKind, message: String) async throws {
        let request = try Supabase.request("rest/v1/rpc/send_feedback", method: "POST", json: [
            "install_id": Telemetry.shared.installID.uuidString, "kind": kind.rawValue,
            "message": String(message.prefix(2000)), "app_version": Telemetry.appVersion,
            "os_version": UIDevice.current.systemVersion, "lang": AppLanguage.current.rawValue,
        ], token: try? await Account.shared.validToken())
        try await Supabase.send(request)
        Telemetry.track("feedback_sent", ["kind": .text(kind.rawValue)])
    }

    @MainActor
    static func report(trip: UUID, reason: ReportReason, note: String) async throws {
        let request = try Supabase.request("rest/v1/rpc/report_trip", method: "POST", json: [
            "trip_id": trip.uuidString, "reason": reason.rawValue, "note": String(note.prefix(500)),
            "install_id": Telemetry.shared.installID.uuidString,
        ], token: try? await Account.shared.validToken())
        try await Supabase.send(request)
        Telemetry.track("trip_reported", ["reason": .text(reason.rawValue)])
    }

    // MARK: - Gizlenen gezginler (yalnızca bu telefonda)

    private static let blockedKey = "moderation.blockedTravelers"

    static var blockedTravelers: Set<UUID> {
        Set((UserDefaults.standard.stringArray(forKey: blockedKey) ?? []).compactMap(UUID.init))
    }

    static func setBlocked(_ owner: UUID, _ blocked: Bool) {
        var set = blockedTravelers
        if blocked { set.insert(owner) } else { set.remove(owner) }
        UserDefaults.standard.set(set.map(\.uuidString).sorted(), forKey: blockedKey)
    }
}

/// Profil → "Geri bildirim gönder".
struct FeedbackSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var kind = Moderation.FeedbackKind.idea
    @State private var message = ""
    @State private var sending = false
    @State private var sent = false
    @State private var failure: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(title: "Geri bildirim") { dismiss() }
            if sent {
                VStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(Theme.visited)
                    Text("Teşekkürler! Mesajın bize ulaştı.").font(Theme.font(17, .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
                Spacer()
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    Picker("Tür", selection: $kind) {
                        ForEach(Moderation.FeedbackKind.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    TextField("Ne düşünüyorsun? Bir hata gördüysen nerede olduğunu yaz.", text: $message,
                              axis: .vertical)
                        .lineLimit(6...12)
                        .focused($focused)
                        .padding(14)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                    Text("Mesajınla birlikte yalnızca uygulama ve iOS sürümü gider. Cevap istiyorsan e-posta adresini mesaja yazabilirsin.")
                        .font(Theme.font(13))
                        .foregroundStyle(Theme.muted)
                    if let failure {
                        Text(verbatim: failure).font(Theme.font(13)).foregroundStyle(Theme.accent)
                    }
                    PrimaryButton(title: sending ? "Gönderiliyor…" : "Gönder", systemImage: "paperplane") { send() }
                        .disabled(sending || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .opacity(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
                }
                .padding(.horizontal, 20)
                Spacer()
            }
        }
        .font(Theme.body)
        .foregroundStyle(Theme.ink)
        .onAppear { focused = true }
    }

    private func send() {
        sending = true
        failure = nil
        Task {
            do {
                try await Moderation.sendFeedback(kind: kind, message: message)
                sent = true
            } catch {
                failure = error.localizedDescription
            }
            sending = false
        }
    }
}

/// Paylaşılan gezide "Bildir": neden seçilir, isteğe bağlı not.
struct TripReportSheet: View {
    let tripID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var reason = Moderation.ReportReason.spam
    @State private var note = ""
    @State private var sending = false
    @State private var sent = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(title: "Geziyi bildir") { dismiss() }
            if sent {
                VStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(Theme.visited)
                    Text("Bildirimin alındı, inceleyeceğiz.").font(Theme.font(17, .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
                Spacer()
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Moderation.ReportReason.allCases) { option in
                        Button { reason = option } label: {
                            HStack {
                                Text(option.title).font(Theme.font(16, .semibold))
                                Spacer()
                                Image(systemName: reason == option ? "largecircle.fill.circle" : "circle")
                                    .font(.system(size: 18))
                            }
                            .frame(height: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                    TextField("Not (isteğe bağlı)", text: $note, axis: .vertical)
                        .lineLimit(2...5)
                        .padding(14)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                        .padding(.top, 16)
                    if let failure {
                        Text(verbatim: failure).font(Theme.font(13)).foregroundStyle(Theme.accent).padding(.top, 8)
                    }
                    PrimaryButton(title: sending ? "Gönderiliyor…" : "Bildir", systemImage: "flag") { send() }
                        .disabled(sending)
                        .padding(.top, 16)
                }
                .padding(.horizontal, 20)
                Spacer()
            }
        }
        .font(Theme.body)
        .foregroundStyle(Theme.ink)
    }

    private func send() {
        sending = true
        failure = nil
        Task {
            do {
                try await Moderation.report(trip: tripID, reason: reason, note: note)
                sent = true
            } catch {
                failure = error.localizedDescription
            }
            sending = false
        }
    }
}
