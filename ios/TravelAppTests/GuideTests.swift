import CoreLocation
import XCTest
@testable import TravelApp

@MainActor
final class GuideTests: XCTestCase {
    // MARK: - Talimat ve bağlam

    func testInstructionsCarryLanguageAndContext() {
        var context = GuideBrain.Context()
        context.language = .turkish
        context.latitude = 41.00837
        context.longitude = 28.97953
        context.city = "İstanbul"
        context.focus = .init(name: "Ayasofya", category: "Müze", meters: 120)
        context.focusInfo = "Ayasofya, İstanbul'da bir camidir."
        context.nearby = [.init(name: "Sultanahmet Camii", category: "İbadet", meters: 430)]
        context.dayStops = ["Ayasofya", "Yerebatan Sarnıcı"]
        let text = GuideBrain.instructions(for: context)
        XCTAssertTrue(text.contains("Turkish"))
        XCTAssertTrue(text.contains("Ayasofya (Müze), 120 m away"))
        XCTAssertTrue(text.contains("Sultanahmet Camii (İbadet, 430 m)"))
        XCTAssertTrue(text.contains("Yerebatan Sarnıcı"))
        XCTAssertTrue(text.contains("41.00837"))
        XCTAssertTrue(text.contains("City: İstanbul."))
    }

    func testEnglishInstructionsAndUnknownPosition() {
        var context = GuideBrain.Context()
        context.language = .english
        let text = GuideBrain.instructions(for: context)
        XCTAssertTrue(text.contains("natural, warm English"))
        XCTAssertTrue(text.contains("position is unknown"))
    }

    func testSpokenDistance() {
        XCTAssertEqual(GuideBrain.spokenDistance(4), "10 m")
        XCTAssertEqual(GuideBrain.spokenDistance(437), "430 m")
        XCTAssertEqual(GuideBrain.spokenDistance(1530), "1.5 km")
    }

    func testCleanedRemovesMarkdownAndThinking() {
        let raw = "<think>hmm</think>\n**Ayasofya** 537'de açıldı.\n- Kubbe çok büyük.\n[Bak](https://x.y)"
        XCTAssertEqual(GuideBrain.cleaned(raw), "Ayasofya 537'de açıldı.\nKubbe çok büyük.\nBak")
    }

    func testGeminiBodyAlternatesRoles() throws {
        let turns: [GuideBrain.Turn] = [
            .init(role: .user, text: "Merhaba"), .init(role: .guide, text: "Selam"), .init(role: .user, text: "Burası ne?"),
        ]
        let body = GuideBrain.geminiBody(system: "S", turns: turns)
        let contents = try XCTUnwrap(body["contents"] as? [[String: Any]])
        XCTAssertEqual(contents.compactMap { $0["role"] as? String }, ["user", "model", "user"])
        let groq = GuideBrain.groqBody(system: "S", turns: turns, model: "m")
        let messages = try XCTUnwrap(groq["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.compactMap { $0["role"] as? String }, ["system", "user", "assistant", "user"])
    }

    func testContextListsNearbySavedPlaces() {
        let store = AppStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("state.json"))
        let near = Place(name: "Yakın Kafe", city: "İstanbul", latitude: 41.0086, longitude: 28.9800,
                         category: .cafe, source: .manual)
        let far = Place(name: "Uzak Park", city: "İstanbul", latitude: 41.10, longitude: 29.10,
                        category: .park, source: .manual)
        store.add(near)
        store.add(far)
        let here = CLLocation(latitude: 41.0084, longitude: 28.9795)
        let context = GuideAssistant.context(store: store, location: here, focus: nil)
        XCTAssertEqual(context.nearby.map(\.name), ["Yakın Kafe"])
        XCTAssertEqual(context.city, "İstanbul")
    }

    // MARK: - ChatGPT ile giriş

    private func attempt(clientID: String? = nil) -> ChatGPTConnection.Attempt {
        .init(state: "st", nonce: "no", verifier: "dBjftJeZ4CVP-mJ92K9mjo7cFtakGIDMCEa6OYLw3Uk",
              hostID: "urn:uuid:1234", clientID: clientID)
    }

    func testCodeChallengeIsBase64URLSHA256() {
        XCTAssertEqual(ChatGPTConnection.codeChallenge(for: "dBjftJeZ4CVP-mJ92K9mjo7cFtakGIDMCEa6OYLw3Uk"),
                       "gHw9q8jwzLuSaI7jj_11iA0h_Z-BziFHgfc2yAKtE3k")
    }

    func testFirstAuthorizationRegistersDynamicClient() throws {
        let url = try XCTUnwrap(ChatGPTConnection.authorizationURL(
            attempt: attempt(), redirect: "http://127.0.0.1:1455/auth/callback", idTokenHint: nil))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        XCTAssertEqual(url.host, "auth.openai.com")
        XCTAssertEqual(value("client_id"), "dynamic_agent_client")
        XCTAssertEqual(value("agent_name_hint"), "TravelApp")
        XCTAssertEqual(value("ext_agent_host_id"), "urn:uuid:1234")
        XCTAssertEqual(value("redirect_uri"), "http://127.0.0.1:1455/auth/callback")
        XCTAssertEqual(value("resource"), "https://api.openai.com/v1")
        XCTAssertEqual(value("code_challenge_method"), "S256")
        XCTAssertTrue(value("scope")?.contains("chatgpt.tokens.use.direct") == true)
    }

    func testReauthorizationReusesClient() throws {
        let url = try XCTUnwrap(ChatGPTConnection.authorizationURL(
            attempt: attempt(clientID: "cid"), redirect: "http://127.0.0.1:1456/auth/callback", idTokenHint: "tok"))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "client_id" }?.value, "cid")
        XCTAssertNil(items.first { $0.name == "agent_name_hint" })
        XCTAssertEqual(items.first { $0.name == "id_token_hint" }?.value, "tok")
    }

    func testCallbackValidation() throws {
        let ok = try XCTUnwrap(URLComponents(string: "http://127.0.0.1/auth/callback?code=abc&state=st&client_id=new"))
        XCTAssertEqual(try ChatGPTConnection.validate(callback: ok, attempt: attempt()), .init(code: "abc", clientID: "new"))
        let wrongState = try XCTUnwrap(URLComponents(string: "http://127.0.0.1/auth/callback?code=abc&state=x&client_id=new"))
        XCTAssertThrowsError(try ChatGPTConnection.validate(callback: wrongState, attempt: attempt()))
        let denied = try XCTUnwrap(URLComponents(string: "http://127.0.0.1/auth/callback?error=access_denied&state=st"))
        XCTAssertThrowsError(try ChatGPTConnection.validate(callback: denied, attempt: attempt()))
        let noClient = try XCTUnwrap(URLComponents(string: "http://127.0.0.1/auth/callback?code=abc&state=st"))
        XCTAssertThrowsError(try ChatGPTConnection.validate(callback: noClient, attempt: attempt()))
        XCTAssertEqual(try ChatGPTConnection.validate(callback: noClient, attempt: attempt(clientID: "old")),
                       .init(code: "abc", clientID: "old"))
        let otherClient = try XCTUnwrap(URLComponents(string: "http://127.0.0.1/auth/callback?code=abc&state=st&client_id=zzz"))
        XCTAssertThrowsError(try ChatGPTConnection.validate(callback: otherClient, attempt: attempt(clientID: "old")))
    }

    func testRequestTargetFromLoopbackRequest() {
        XCTAssertEqual(LoopbackListener.requestTarget("GET /auth/callback?code=1&state=2 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"),
                       "/auth/callback?code=1&state=2")
        XCTAssertNil(LoopbackListener.requestTarget("POST /x HTTP/1.1\r\n"))
    }

    func testIDTokenClaims() {
        let payload = ChatGPTConnection.base64URL(Data(#"{"nonce":"no","email":"a@b.c","sub":"1"}"#.utf8))
        let claims = ChatGPTConnection.claims(of: "x.\(payload).y")
        XCTAssertEqual(claims?.nonce, "no")
        XCTAssertEqual(claims?.email, "a@b.c")
    }

    func testFormEncoding() {
        XCTAssertEqual(ChatGPTConnection.formEncoded(["b": "1 2", "a": "http://x/y"]), "a=http%3A%2F%2Fx%2Fy&b=1%202")
    }

    // MARK: - Responses API

    func testResponseStreamJoinsDeltas() {
        var stream = ChatGPTConnection.ResponseStream()
        for line in [
            "event: response.created", #"data: {"type":"response.created"}"#, "",
            #"data: {"type":"response.output_text.delta","delta":"Merhaba, "}"#,
            #"data: {"type":"response.output_text.delta","delta":"burası Ayasofya."}"#,
            #"data: {"type":"response.completed","response":{}}"#,
        ] { stream.consume(line) }
        XCTAssertTrue(stream.isFinished)
        XCTAssertNil(stream.error)
        XCTAssertEqual(stream.text, "Merhaba, burası Ayasofya.")
    }

    func testResponseStreamReportsFailure() {
        var stream = ChatGPTConnection.ResponseStream()
        stream.consume(#"data: {"type":"response.failed","response":{"error":{"message":"usage limit"}}}"#)
        XCTAssertTrue(stream.isFinished)
        XCTAssertEqual(stream.error, "ChatGPT: usage limit")
    }

    func testResponsesBodyRequirements() throws {
        let body = ChatGPTConnection.responsesBody(model: "gpt-mini", instructions: "I",
                                                   turns: [.init(role: .user, text: "Q"), .init(role: .guide, text: "A")])
        XCTAssertEqual(body["store"] as? Bool, false)
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertNil(body["temperature"])
        let input = try XCTUnwrap(body["input"] as? [[String: Any]])
        XCTAssertEqual(input.compactMap { $0["role"] as? String }, ["user", "assistant"])
    }

    func testPreferredModelPicksFastListedModel() {
        let json = #"{"data":[{"id":"gpt-big","visibility":"list"},{"id":"gpt-hidden-mini","visibility":"hide"},{"id":"gpt-small-mini","visibility":"list"},{"id":"codex-mini","visibility":"list"}]}"#
        XCTAssertEqual(ChatGPTConnection.preferredModel(in: Data(json.utf8)), "gpt-small-mini")
    }
}
