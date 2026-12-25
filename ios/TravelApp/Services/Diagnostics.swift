import Foundation
import MetricKit
import UIKit

/// Çökme ve donma raporları (Firebase Crashlytics yerine Apple'ın ücretsiz
/// MetricKit'i; ek kütüphane yok). iPhone raporu en geç bir gün sonra
/// uygulamaya verir; uygulama onu kısaltıp Supabase'e gönderir
/// (`rpc/report_diagnostic`), yönetim panelinde "Hatalar"da görünür.
/// Raporda yalnızca teknik bilgi vardır (hangi kod satırında, hangi iOS ve
/// cihaz türünde); kişisel bilgi yoktur. "Anonim kullanım verisi"
/// kapalıyken gönderilmez.
@MainActor
final class Diagnostics: NSObject, MXMetricManagerSubscriber {
    static let shared = Diagnostics()

    struct Report: Codable, Equatable {
        var kind: String
        var summary: String
        var appVersion: String
        var osVersion: String
        var device: String
        /// MetricKit'in JSON'u (çok büyükse kısaltılmış yazı).
        var payload: Data
    }

    private static let pendingKey = "diagnostics.pending"
    nonisolated static let maxPayload = 48_000

    func start() {
        MXMetricManager.shared.add(self)
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let reports = payloads.flatMap(Self.reports)
        guard !reports.isEmpty else { return }
        Task { @MainActor in
            self.enqueue(reports)
            self.retryPending()
        }
    }

    nonisolated static func reports(from payload: MXDiagnosticPayload) -> [Report] {
        var result: [Report] = []
        for crash in payload.crashDiagnostics ?? [] {
            var parts: [String] = []
            if let reason = crash.exceptionReason {
                parts.append("\(reason.className): \(reason.composedMessage)")
            }
            if let type = crash.exceptionType { parts.append("exception \(type)") }
            if let signal = crash.signal { parts.append("signal \(signal)") }
            if let termination = crash.terminationReason { parts.append(termination) }
            result.append(report("crash", parts.joined(separator: " · "), crash))
        }
        for hang in payload.hangDiagnostics ?? [] {
            result.append(report("hang", "donma \(hang.hangDuration.formatted())", hang))
        }
        for cpu in payload.cpuExceptionDiagnostics ?? [] {
            result.append(report("cpu", "işlemci \(cpu.totalCPUTime.formatted())", cpu))
        }
        for disk in payload.diskWriteExceptionDiagnostics ?? [] {
            result.append(report("disk", "disk yazma \(disk.totalWritesCaused.formatted())", disk))
        }
        for launch in payload.appLaunchDiagnostics ?? [] {
            result.append(report("launch", "yavaş açılış \(launch.launchDuration.formatted())", launch))
        }
        return result
    }

    nonisolated private static func report(_ kind: String, _ summary: String, _ diagnostic: MXDiagnostic) -> Report {
        let meta = diagnostic.metaData
        return Report(kind: kind, summary: String(summary.prefix(300)),
                      appVersion: "\(diagnostic.applicationVersion) (\(meta.applicationBuildVersion))",
                      osVersion: meta.osVersion, device: meta.deviceType,
                      payload: trimmed(diagnostic.jsonRepresentation()))
    }

    /// Sunucu en çok 64 KB alır; büyükse yazı olarak kısaltılır.
    nonisolated static func trimmed(_ json: Data) -> Data {
        if json.count <= maxPayload, (try? JSONSerialization.jsonObject(with: json)) is [String: Any] { return json }
        let text = String(decoding: json.prefix(maxPayload / 2), as: UTF8.self)
        return (try? JSONSerialization.data(withJSONObject: ["truncated": true, "text": text])) ?? Data("{}".utf8)
    }

    // MARK: - Gönderme (olmazsa sonraki açılışta yeniden)

    private func enqueue(_ reports: [Report]) {
        var pending = load()
        pending.append(contentsOf: reports)
        save(Array(pending.suffix(10)))
    }

    func retryPending() {
        guard Telemetry.isActive else { return }
        let pending = load()
        guard !pending.isEmpty else { return }
        let installID = Telemetry.shared.installID
        Task {
            var failed: [Report] = []
            for report in pending {
                let payload = (try? JSONSerialization.jsonObject(with: report.payload)) ?? [:]
                guard let request = try? Supabase.request("rest/v1/rpc/report_diagnostic", method: "POST", json: [
                    "install_id": installID.uuidString, "kind": report.kind, "summary": report.summary,
                    "app_version": report.appVersion, "os_version": report.osVersion, "device": report.device,
                    "payload": payload,
                ]) else { continue }
                do {
                    try await Supabase.send(request)
                } catch Supabase.Failure.http(let status, _) where (400..<500).contains(status) {
                    continue
                } catch {
                    failed.append(report)
                }
            }
            save(failed)
        }
    }

    private func load() -> [Report] {
        guard let data = UserDefaults.standard.data(forKey: Self.pendingKey) else { return [] }
        return (try? JSONDecoder().decode([Report].self, from: data)) ?? []
    }

    private func save(_ reports: [Report]) {
        if reports.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.pendingKey)
        } else if let data = try? JSONEncoder().encode(reports) {
            UserDefaults.standard.set(data, forKey: Self.pendingKey)
        }
    }
}
