import AuthenticationServices
import CryptoKit
import Foundation
import Network
import UIKit

/// Kullanıcının kendi ChatGPT üyeliğiyle rehber ("ChatGPT ile giriş",
/// OpenAI, 2026). ChatGPT Plus/Pro üyesi Profil'den bir kez bağlanır;
/// rehberin cevapları onun ChatGPT kotasından gelir (OpenAI'da uygulama
/// başına haftalık sınır kullanıcı tarafından seçilir). Uygulamada anahtar
/// yok; giriş, OpenAI'ın açık kaynak uygulamalar için kendi kendine kayıt
/// akışıyla (dinamik istemci, PKCE, 127.0.0.1 dönüşü) yapılır:
/// https://developers.openai.com/siwc/token-sharing-open-source/sign-in
///
/// Sınırlar (OpenAI'ın ön izleme notları): yalnızca yazı (ses gönderilmez;
/// konuşmayı iPhone yazıya çevirir, cevabı uygulamanın sesi okur),
/// `store: false` ve `stream: true` zorunlu, `temperature` gibi alanlar yok.
/// App Store'a çıkmadan önce OpenAI'ın ticari uygulama formu doldurulmalı
/// (docs/PLAN.md).
@MainActor
final class ChatGPTConnection: ObservableObject {
    static let shared = ChatGPTConnection()

    enum State: Equatable {
        case disconnected
        case connecting
        case connected(email: String?, model: String?)
        /// Bağlantı koptu (oturum süresi bitti ya da izin kaldırıldı).
        case expired
        case failed(String)
    }

    @Published private(set) var state: State = .disconnected
    /// Son istekte ChatGPT'nin söylediği sorun (ör. haftalık sınır doldu).
    @Published private(set) var lastProblem: String?

    var isConnected: Bool {
        if case .connected = state { return true }
        return false
    }

    struct Credentials: Codable, Equatable {
        var clientID: String
        var hostID: String
        var accessToken: String
        var refreshToken: String?
        var idToken: String?
        var expiresAt: Date
        var scopes: [String]
        var email: String?
        var model: String?
    }

    static let issuer = "https://auth.openai.com"
    static let authorizeURL = "https://auth.openai.com/api/accounts/authorize"
    static let tokenURL = "https://auth.openai.com/api/accounts/oauth/token"
    static let resource = "https://api.openai.com/v1"
    static let scopes = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    static let callbackPath = "/auth/callback"
    /// İlk kayıttaki port; doluysa sonrakiler (yalnızca port değişebilir).
    static let ports: [UInt16] = [1455, 1456, 1457, 1458, 1459]

    private var credentials: Credentials?
    private var authSession: ASWebAuthenticationSession?
    private var listener: LoopbackListener?
    private let presentation = PresentationAnchor()

    init() {
        // Çıkış yapılmışsa kasada yalnızca istemci kimliği kalır (anahtar boş).
        if let saved = Vault.load(), !saved.accessToken.isEmpty, saved.refreshToken != nil {
            credentials = saved
        }
        if let credentials {
            state = .connected(email: credentials.email, model: credentials.model)
        }
    }

    // MARK: - Bağlan / çık

    /// ChatGPT'nin giriş sayfasını uygulama içinde açar; kullanıcı izin
    /// verince anahtarlar telefonun kasasında (Keychain) saklanır.
    func connect() async {
        guard state != .connecting else { return }
        state = .connecting
        lastProblem = nil
        do {
            let saved = Vault.load()
            let hostID = saved?.hostID ?? Self.hostID()
            let verifier = Self.randomString(48)
            let attempt = Attempt(state: Self.randomString(24), nonce: Self.randomString(24),
                                  verifier: verifier, hostID: hostID, clientID: saved?.clientID)
            let (listener, port) = try await LoopbackListener.start(ports: Self.ports, path: Self.callbackPath)
            self.listener = listener
            defer { listener.stop() }
            let redirect = "http://127.0.0.1:\(port)\(Self.callbackPath)"
            guard let url = Self.authorizationURL(attempt: attempt, redirect: redirect, idTokenHint: saved?.idToken) else {
                throw Failure(String(localized: "Giriş adresi kurulamadı"))
            }
            openBrowser(url)
            let callback = try await listener.waitForCallback()
            authSession?.cancel()
            authSession = nil
            let code = try Self.validate(callback: callback, attempt: attempt)
            var credentials = try await exchange(code: code.code, clientID: code.clientID, verifier: verifier,
                                                 redirect: redirect, hostID: hostID)
            guard credentials.scopes.contains("chatgpt.tokens.use.direct") else {
                throw Failure(String(localized: "ChatGPT üyeliğini kullanma izni verilmedi"))
            }
            if let token = credentials.idToken, let claims = Self.claims(of: token) {
                guard claims.nonce == attempt.nonce else { throw Failure(String(localized: "Giriş doğrulanamadı")) }
                credentials.email = claims.email
            }
            credentials.model = await chooseModel(token: credentials.accessToken)
            self.credentials = credentials
            Vault.save(credentials)
            state = .connected(email: credentials.email, model: credentials.model)
        } catch is CancellationError {
            authSession?.cancel()
            state = credentials == nil ? .disconnected : .connected(email: credentials?.email, model: credentials?.model)
        } catch let failure as Failure {
            authSession?.cancel()
            state = .failed(failure.message)
        } catch {
            authSession?.cancel()
            state = .failed(String(localized: "ChatGPT'ye bağlanılamadı"))
        }
        authSession = nil
        listener = nil
    }

    /// Bağlantıyı keser: anahtarlar silinir; istemci kimliği bir sonraki
    /// bağlanmada yeniden kullanılsın diye saklanır.
    func disconnect() {
        if let credentials {
            Vault.save(Credentials(clientID: credentials.clientID, hostID: credentials.hostID, accessToken: "",
                                   refreshToken: nil, idToken: credentials.idToken, expiresAt: .distantPast,
                                   scopes: [], email: nil, model: nil))
        }
        credentials = nil
        state = .disconnected
        lastProblem = nil
    }

    private func openBrowser(_ url: URL) {
        // Uygulama içi tarayıcı (OpenAI'ın önerdiği ASWebAuthenticationSession):
        // Safari'de ChatGPT'ye girişliyse şifre sorulmaz. Dönüş 127.0.0.1'deki
        // küçük dinleyiciye gelir; tarayıcıyı biz kapatırız.
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "travelapp-chatgpt") { [weak self] _, error in
            guard let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin else { return }
            Task { @MainActor in self?.listener?.cancel() }
        }
        session.presentationContextProvider = presentation
        session.prefersEphemeralWebBrowserSession = false
        authSession = session
        session.start()
    }

    // MARK: - Cevap

    /// Rehberin cevabı ChatGPT'den (Responses API, akışla). Olmazsa nil;
    /// rehber ücretsiz yapay zekâya geçer.
    func respond(instructions: String, turns: [GuideBrain.Turn]) async -> String? {
        guard var credentials else { return nil }
        if credentials.expiresAt < Date().addingTimeInterval(60) {
            guard let refreshed = await refresh(credentials) else { return nil }
            credentials = refreshed
        }
        for attempt in 1...2 {
            switch await send(instructions: instructions, turns: turns, credentials: credentials) {
            case .text(let text):
                lastProblem = nil
                return text
            case .unauthorized where attempt == 1:
                guard let refreshed = await refresh(credentials) else { return nil }
                credentials = refreshed
            case .problem(let message):
                lastProblem = message
                return nil
            default:
                return nil
            }
        }
        return nil
    }

    private enum SendResult {
        case text(String)
        case unauthorized
        case problem(String)
    }

    private func send(instructions: String, turns: [GuideBrain.Turn], credentials: Credentials) async -> SendResult {
        guard let url = URL(string: "\(Self.resource)/responses") else { return .problem("URL") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        request.httpBody = try? JSONSerialization.data(withJSONObject: Self.responsesBody(
            model: credentials.model, instructions: instructions, turns: turns))
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 || status == 403 { return .unauthorized }
            guard status == 200 else {
                var body = ""
                for try await line in bytes.lines { body += line; if body.count > 2000 { break } }
                return .problem(Self.problem(status: status, body: body))
            }
            var stream = ResponseStream()
            for try await line in bytes.lines {
                stream.consume(line)
                if stream.isFinished { break }
            }
            if let error = stream.error { return .problem(error) }
            let text = stream.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? .problem(String(localized: "ChatGPT boş cevap verdi")) : .text(text)
        } catch {
            return .problem(String(localized: "ChatGPT'ye ulaşılamadı"))
        }
    }

    static func responsesBody(model: String?, instructions: String, turns: [GuideBrain.Turn]) -> [String: Any] {
        var body: [String: Any] = [
            "instructions": instructions,
            "input": turns.map { turn -> [String: Any] in
                turn.role == .user
                    ? ["role": "user", "content": [["type": "input_text", "text": turn.text]]]
                    : ["role": "assistant", "content": [["type": "output_text", "text": turn.text]]]
            },
            "store": false,
            "stream": true,
        ]
        if let model { body["model"] = model }
        return body
    }

    static func problem(status: Int, body: String) -> String {
        if status == 429 {
            return String(localized: "ChatGPT sınırın doldu; ücretsiz rehber cevaplıyor")
        }
        if let data = body.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = json["error"] as? [String: Any], let message = error["message"] as? String {
            return "ChatGPT: \(message.prefix(140))"
        }
        return "ChatGPT: HTTP \(status)"
    }

    /// Responses API akışını (server-sent events) okur: yazı parçaları
    /// birleştirilir; "response.completed" gelince biter.
    struct ResponseStream {
        private(set) var text = ""
        private(set) var isFinished = false
        private(set) var error: String?

        mutating func consume(_ line: String) {
            guard line.hasPrefix("data:") else { return }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { isFinished = true; return }
            guard let data = payload.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = event["type"] as? String else { return }
            switch type {
            case "response.output_text.delta":
                text += event["delta"] as? String ?? ""
            case "response.output_text.done":
                // Parçalar kaçtıysa bütün yazı burada da var.
                if text.isEmpty { text = event["text"] as? String ?? "" }
            case "response.completed", "response.incomplete":
                isFinished = true
            case "response.failed", "error":
                isFinished = true
                let response = event["response"] as? [String: Any]
                let detail = (response?["error"] as? [String: Any]) ?? (event["error"] as? [String: Any]) ?? event
                error = "ChatGPT: \((detail["message"] as? String ?? type).prefix(140))"
            default:
                break
            }
        }
    }

    // MARK: - Anahtarlar

    private func exchange(code: String, clientID: String, verifier: String, redirect: String,
                          hostID: String) async throws -> Credentials {
        let fields = [
            "grant_type": "authorization_code", "client_id": clientID, "code": code,
            "code_verifier": verifier, "redirect_uri": redirect, "resource": Self.resource,
        ]
        guard let token = await Self.tokenRequest(fields) else {
            throw Failure(String(localized: "ChatGPT girişi tamamlanamadı"))
        }
        return Credentials(clientID: clientID, hostID: hostID, accessToken: token.access_token,
                           refreshToken: token.refresh_token, idToken: token.id_token,
                           expiresAt: Date().addingTimeInterval(Double(token.expires_in ?? 3600)),
                           scopes: (token.scope ?? Self.scopes).split(separator: " ").map(String.init))
    }

    /// Erişim anahtarı 1 saat geçerli; yenileme anahtarı her yenilemede değişir.
    private func refresh(_ old: Credentials) async -> Credentials? {
        guard let refreshToken = old.refreshToken,
              let token = await Self.tokenRequest([
                  "grant_type": "refresh_token", "client_id": old.clientID,
                  "refresh_token": refreshToken, "resource": Self.resource,
              ]) else {
            credentials = nil
            state = .expired
            return nil
        }
        var updated = old
        updated.accessToken = token.access_token
        updated.refreshToken = token.refresh_token ?? old.refreshToken
        updated.idToken = token.id_token ?? old.idToken
        updated.expiresAt = Date().addingTimeInterval(Double(token.expires_in ?? 3600))
        if let scope = token.scope { updated.scopes = scope.split(separator: " ").map(String.init) }
        credentials = updated
        Vault.save(updated)
        return updated
    }

    private struct TokenResponse: Decodable {
        var access_token: String
        var refresh_token: String?
        var id_token: String?
        var expires_in: Int?
        var scope: String?
    }

    private static func tokenRequest(_ fields: [String: String]) async -> TokenResponse? {
        guard let url = URL(string: tokenURL) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(formEncoded(fields).utf8)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(TokenResponse.self, from: data)
    }

    /// Hesabın kullanabildiği modellerden biri: sesli rehber hızlı olsun
    /// diye adında "mini" geçen öne alınır.
    private func chooseModel(token: String) async -> String? {
        guard let url = URL(string: "\(Self.resource)/models") else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return Self.preferredModel(in: data)
    }

    static func preferredModel(in data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]] else { return nil }
        let ids = list.filter { ($0["visibility"] as? String ?? "list") == "list" }.compactMap { $0["id"] as? String }
        let chat = ids.filter { !$0.contains("codex") && !$0.contains("image") && !$0.contains("audio") }
        return chat.first { $0.contains("mini") } ?? chat.first ?? ids.first
    }

    // MARK: - Giriş adımları (test edilebilir)

    struct Attempt {
        var state: String
        var nonce: String
        var verifier: String
        var hostID: String
        /// Daha önce verilmiş istemci kimliği; yoksa ilk kayıt.
        var clientID: String?
    }

    static func authorizationURL(attempt: Attempt, redirect: String, idTokenHint: String?) -> URL? {
        var components = URLComponents(string: authorizeURL)
        var items = [
            URLQueryItem(name: "client_id", value: attempt.clientID ?? "dynamic_agent_client"),
            URLQueryItem(name: "ext_agent_host_id", value: attempt.hostID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "scope", value: scopes),
            URLQueryItem(name: "resource", value: resource),
            URLQueryItem(name: "state", value: attempt.state),
            URLQueryItem(name: "nonce", value: attempt.nonce),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: codeChallenge(for: attempt.verifier)),
        ]
        if attempt.clientID == nil {
            items.append(URLQueryItem(name: "agent_name_hint", value: "TravelApp"))
        } else if let idTokenHint {
            items.append(URLQueryItem(name: "id_token_hint", value: idTokenHint))
        }
        components?.queryItems = items
        return components?.url
    }

    struct Code: Equatable {
        var code: String
        var clientID: String
    }

    static func validate(callback: URLComponents, attempt: Attempt) throws -> Code {
        let items = callback.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == attempt.state else { throw Failure(String(localized: "Giriş doğrulanamadı")) }
        if value("error") != nil {
            throw Failure(String(localized: "ChatGPT'ye izin verilmedi"))
        }
        guard let code = value("code"), !code.isEmpty else { throw Failure(String(localized: "Giriş tamamlanamadı")) }
        let returned = value("client_id")
        if let known = attempt.clientID {
            if let returned, returned != known { throw Failure(String(localized: "Giriş doğrulanamadı")) }
            return Code(code: code, clientID: known)
        }
        guard let returned, !returned.isEmpty else { throw Failure(String(localized: "ChatGPT kaydı tamamlanamadı")) }
        return Code(code: code, clientID: returned)
    }

    static func codeChallenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func randomString(_ bytes: Int) -> String {
        var data = Data(count: bytes)
        _ = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        return base64URL(data)
    }

    /// Telefona özgü, kişiyi tanıtmayan kimlik (OpenAI: urn:uuid biçimi).
    static func hostID() -> String { "urn:uuid:\(UUID().uuidString.lowercased())" }

    struct Claims: Decodable {
        var nonce: String?
        var email: String?
    }

    /// Kimlik anahtarının içindeki bilgiler. Anahtar doğrudan OpenAI'dan
    /// (TLS ile) geldiği için imzası ayrıca denetlenmez; nonce denetlenir.
    static func claims(of idToken: String) -> Claims? {
        let parts = idToken.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var base64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return try? JSONDecoder().decode(Claims.self, from: data)
    }

    static func formEncoded(_ fields: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields.sorted { $0.key < $1.key }.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&")
    }

    struct Failure: Error {
        var message: String
        init(_ message: String) { self.message = message }
    }

    private final class PresentationAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            MainActor.assumeIsolated {
                UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .flatMap(\.windows).first { $0.isKeyWindow } ?? ASPresentationAnchor()
            }
        }
    }
}

// MARK: - 127.0.0.1 dinleyicisi

/// ChatGPT girişinin dönüşünü (http://127.0.0.1:PORT/auth/callback) alan
/// küçük yerel sunucu. Yalnızca giriş sırasında açıktır.
final class LoopbackListener: @unchecked Sendable {
    private let listener: NWListener
    private let path: String
    private let queue = DispatchQueue(label: "io.travelapp.chatgpt-callback")
    private var continuation: CheckedContinuation<URLComponents, Error>?
    private var pending: Result<URLComponents, Error>?

    private init(listener: NWListener, path: String) {
        self.listener = listener
        self.path = path
    }

    /// Listedeki ilk boş portta dinlemeye başlar.
    static func start(ports: [UInt16], path: String) async throws -> (LoopbackListener, UInt16) {
        for port in ports {
            guard let nwPort = NWEndpoint.Port(rawValue: port) else { continue }
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: nwPort)
            parameters.allowLocalEndpointReuse = true
            guard let listener = try? NWListener(using: parameters) else { continue }
            let server = LoopbackListener(listener: listener, path: path)
            if await server.begin() { return (server, port) }
        }
        throw ChatGPTConnection.Failure(String(localized: "Giriş için yerel bağlantı açılamadı"))
    }

    private func begin() async -> Bool {
        await withCheckedContinuation { (ready: CheckedContinuation<Bool, Never>) in
            // Durum geri çağrıları hep aynı kuyrukta gelir; bir kez cevap verilir.
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { ready.resume(returning: true) }
                case .failed, .cancelled:
                    if once.claim() { ready.resume(returning: false) }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
            listener.start(queue: queue)
        }
    }

    func waitForCallback() async throws -> URLComponents {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    if let pending = self.pending {
                        continuation.resume(with: pending)
                    } else {
                        self.continuation = continuation
                    }
                }
            }
        } onCancel: {
            self.cancel()
        }
    }

    /// Kullanıcı tarayıcıyı kapattı.
    func cancel() { finish(.failure(CancellationError())) }

    func stop() {
        listener.cancel()
        cancel()
    }

    private func finish(_ result: Result<URLComponents, Error>) {
        queue.async {
            if let continuation = self.continuation {
                self.continuation = nil
                continuation.resume(with: result)
            } else if self.pending == nil {
                self.pending = result
            }
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self else { return }
            let request = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
            let target = Self.requestTarget(request)
            let components = target.flatMap { URLComponents(string: "http://127.0.0.1\($0)") }
            let matches = components?.path == self.path
            let body = matches
                ? "<html><body style=\"font-family:-apple-system;text-align:center;padding:60px\"><h2>TravelApp</h2><p>ChatGPT bağlandı. Uygulamaya dönebilirsin. / Connected, you can return to the app.</p></body></html>"
                : "Not found"
            let response = "HTTP/1.1 \(matches ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            if matches, let components { self.finish(.success(components)) }
        }
    }

    /// "GET /auth/callback?code=... HTTP/1.1" → "/auth/callback?code=...".
    static func requestTarget(_ request: String) -> String? {
        guard let line = request.split(separator: "\r\n", maxSplits: 1).first ?? request.split(separator: "\n").first
        else { return nil }
        let parts = line.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" else { return nil }
        return String(parts[1])
    }
}

/// Bir kez true döner (aynı kuyrukta çağrılır).
private final class Once: @unchecked Sendable {
    private var used = false
    func claim() -> Bool {
        if used { return false }
        used = true
        return true
    }
}

/// ChatGPT anahtarlarının iPhone'daki kasası (Keychain, yalnızca bu telefon).
private enum Vault {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "io.travelapp.chatgpt",
        kSecAttrAccount as String: "credentials",
    ]

    static func save(_ value: ChatGPTConnection.Credentials) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    /// Kayıtlı bağlantı; çıkış yapıldıysa (anahtar boş) yalnızca istemci
    /// kimliği için döner, bağlı sayılmaz.
    static func load() -> ChatGPTConnection.Credentials? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(ChatGPTConnection.Credentials.self, from: data)
    }
}
