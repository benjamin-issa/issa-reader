import Foundation
import Testing

@testable import IssaAsk

/// A provider that answers from a script, recording what it was sent.
///
/// Keyed by a header the test's own session adds, so suites running side by
/// side never read each other's replies. Bodies are read from the stream
/// `URLSession` turns them into, which is the only place a URLProtocol sees
/// them.
final class StubProvider: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status: Int = 200
        var body: String
        var contentType = "text/event-stream"
    }

    struct Sent: Sendable {
        var url: URL
        var headers: [String: String]
        var body: [String: Any] {
            (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any] ?? [:]
        }
        var bodyData: Data
        var bodyText: String { String(decoding: bodyData, as: UTF8.self) }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var scripts: [String: [Reply]] = [:]
    nonisolated(unsafe) private static var sent: [String: [Sent]] = [:]

    /// A session whose requests go to this script.
    static func session(_ replies: [Reply]) -> (URLSession, String) {
        let id = UUID().uuidString
        lock.withLock { scripts[id] = replies; sent[id] = [] }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProvider.self]
        configuration.httpAdditionalHeaders = ["X-Stub": id]
        return (URLSession(configuration: configuration), id)
    }

    static func requests(_ id: String) -> [Sent] { lock.withLock { sent[id] ?? [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-Stub") ?? ""
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            stream.close()
        }
        let reply: Reply? = Self.lock.withLock {
            Self.sent[id, default: []].append(Sent(
                url: request.url!, headers: request.allHTTPHeaderFields ?? [:], bodyData: data,
            ))
            guard var queue = Self.scripts[id], !queue.isEmpty else { return nil }
            let next = queue.count > 1 ? queue.removeFirst() : queue[0]
            Self.scripts[id] = queue
            return next
        }
        guard let reply else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": reply.contentType],
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // In uneven pieces, so an event split across two reads is parsed whole.
        let bytes = Array(reply.body.utf8)
        var offset = 0
        var size = 7
        while offset < bytes.count {
            let end = min(offset + size, bytes.count)
            client?.urlProtocol(self, didLoad: Data(bytes[offset..<end]))
            offset = end
            size = size == 7 ? 31 : 7
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Server-sent events, written the way each provider writes them.
enum SSE {
    static func anthropic(_ events: [[String: Any]]) -> String {
        events.map { event in
            let data = try! JSONSerialization.data(withJSONObject: event, options: [.sortedKeys])
            return "event: \(event["type"] as! String)\ndata: \(String(decoding: data, as: UTF8.self))\n\n"
        }.joined()
    }

    static func openAI(_ events: [[String: Any]]) -> String {
        events.map { event in
            let data = try! JSONSerialization.data(withJSONObject: event, options: [.sortedKeys])
            return "event: \(event["type"] as! String)\r\ndata: \(String(decoding: data, as: UTF8.self))\r\n\r\n"
        }.joined()
    }

    static func anthropicText(_ pieces: [String], stop: String = "end_turn") -> String {
        var events: [[String: Any]] = [
            ["type": "message_start", "message": ["model": "claude-test", "usage": ["input_tokens": 10]]],
            ["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]],
        ]
        events += pieces.map { ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": $0]] }
        events += [
            ["type": "content_block_stop", "index": 0],
            ["type": "message_delta", "delta": ["stop_reason": stop], "usage": ["output_tokens": 5]],
            ["type": "message_stop"],
        ]
        return anthropic(events)
    }

    static func openAIText(_ pieces: [String]) -> String {
        var events: [[String: Any]] = [["type": "response.created", "response": ["id": "resp_1"]]]
        events += pieces.map { ["type": "response.output_text.delta", "delta": $0] }
        events += [
            ["type": "response.output_item.done", "item": [
                "type": "message", "role": "assistant", "id": "msg_1",
                "content": [["type": "output_text", "text": pieces.joined()]],
            ]],
            ["type": "response.completed", "response": ["id": "resp_1", "usage": ["input_tokens": 9, "output_tokens": 4]]],
        ]
        return openAI(events)
    }

    static func error(_ type: String, _ message: String, code: String? = nil) -> String {
        var error: [String: Any] = ["type": type, "message": message]
        if let code { error["code"] = code }
        let data = try! JSONSerialization.data(withJSONObject: ["type": "error", "error": error])
        return String(decoding: data, as: UTF8.self)
    }
}

/// A tool that records what it was asked, standing in for the book's search.
final class RecordingTool: AskTool, @unchecked Sendable {
    let name = "searchBook"
    let toolDescription = "Search the book."
    let callLimit = 2
    private let lock = NSLock()
    private var queries: [String] = []
    var asked: [String] { lock.withLock { queries } }
    var parametersJSONSchema: String? { BookSearchTool.parametersJSONSchema }
    func call(query: String) async -> String {
        lock.withLock { queries.append(query) }
        return "[9] (Section 3) The rabbit hurried by."
    }
}

private let claude = ProviderModel(
    id: "claude-test", displayName: "Claude Test", contextSize: 200_000, supportsEffort: true,
)
private let gpt = ProviderModel(
    id: "gpt-6.2-sol", displayName: "GPT-6.2 Sol", contextSize: 1_000_000, supportsEffort: true,
)

private func collect(_ stream: AsyncThrowingStream<String, any Error>) async throws -> [String] {
    var snapshots: [String] = []
    for try await snapshot in stream { snapshots.append(snapshot) }
    return snapshots
}

private func failure(_ stream: AsyncThrowingStream<String, any Error>) async -> (any Error)? {
    do {
        _ = try await collect(stream)
        return nil
    } catch {
        return error
    }
}

@Suite("Server-sent events")
struct ServerSentEventTests {
    @Test("CRLF, multi-line data, comments and a last event with no blank line")
    func parsesEveryLineEnding() {
        var parser = ServerSentEventParser()
        let text = ": keep-alive\r\nevent: a\r\ndata: one\r\ndata: two\r\n\r\ndata: three\n\nevent: b\ndata: four"
        var events: [ServerSentEvent] = []
        for byte in text.utf8 { if let event = parser.feed(byte) { events.append(event) } }
        if let last = parser.finish() { events.append(last) }
        #expect(events == [
            ServerSentEvent(event: "a", data: "one\ntwo"),
            ServerSentEvent(event: nil, data: "three"),
            ServerSentEvent(event: "b", data: "four"),
        ])
    }
}

@Suite("Anthropic wire")
struct AnthropicWireTests {
    @Test("streams the answer so far, and sends no sampling parameters")
    func streamsCumulativeSnapshots() async throws {
        let (session, id) = StubProvider.session([.init(body: SSE.anthropicText(["Alice ", "fell."]))])
        let model = ProviderAnswerModel(kind: .anthropic, model: claude, key: "sk-ant-test-1", session: session)
        let snapshots = try await collect(model.answer(
            instructions: "Rules.", prompt: "Excerpts:\n[1] text\n\nQuestion: q\n\nAnswer:",
            tools: [], options: AskGenerationOptions(temperature: 0),
        ))
        #expect(snapshots == ["Alice ", "Alice fell."])
        let sent = try #require(StubProvider.requests(id).first)
        #expect(sent.headers["x-api-key"] == "sk-ant-test-1")
        #expect(sent.headers["anthropic-version"] == "2026-10-21")
        #expect(sent.url.absoluteString == "https://api.anthropic.com/v1/messages")
        let body = sent.body
        #expect(body["temperature"] == nil && body["top_p"] == nil && body["top_k"] == nil)
        #expect(body["thinking"] == nil)
        #expect((body["output_config"] as? [String: Any])?["effort"] as? String == "low")
        #expect(body["system"] as? String == "Rules.")
        #expect(body["stream"] as? Bool == true)
    }

    @Test("no effort for a model that does not take it")
    func noEffortWithoutSupport() async throws {
        let (session, id) = StubProvider.session([.init(body: SSE.anthropicText(["Yes."]))])
        var plain = claude
        plain.supportsEffort = false
        let model = ProviderAnswerModel(kind: .anthropic, model: plain, key: "k", session: session)
        _ = try await collect(model.answer(instructions: "R", prompt: "P", tools: [], options: .init()))
        #expect(StubProvider.requests(id).first?.body["output_config"] == nil)
    }

    @Test("a search sends the thinking block and its signature back unchanged, one call per turn")
    func toolTurnReplaysThinking() async throws {
        let first = SSE.anthropic([
            ["type": "message_start", "message": ["model": "claude-test", "usage": ["input_tokens": 10]]],
            ["type": "content_block_start", "index": 0, "content_block": ["type": "thinking", "thinking": ""]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "thinking_delta", "thinking": ""]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "signature_delta", "signature": "sig-abc"]],
            ["type": "content_block_stop", "index": 0],
            ["type": "content_block_start", "index": 1, "content_block": [
                "type": "tool_use", "id": "toolu_1", "name": "searchBook", "input": [String: Any](),
            ]],
            ["type": "content_block_delta", "index": 1, "delta": ["type": "input_json_delta", "partial_json": "{\"query\":"]],
            ["type": "content_block_delta", "index": 1, "delta": ["type": "input_json_delta", "partial_json": "\"rabbit\"}"]],
            ["type": "content_block_stop", "index": 1],
            ["type": "message_delta", "delta": ["stop_reason": "tool_use"], "usage": ["output_tokens": 5]],
            ["type": "message_stop"],
        ])
        let (session, id) = StubProvider.session([
            .init(body: first), .init(body: SSE.anthropicText(["The rabbit ", "hurried.\nSources: 9"])),
        ])
        let tool = RecordingTool()
        let model = ProviderAnswerModel(kind: .anthropic, model: claude, key: "k", session: session)
        let snapshots = try await collect(model.answer(instructions: "R", prompt: "P", tools: [tool], options: .init()))
        #expect(snapshots.last == "The rabbit hurried.\nSources: 9")
        #expect(tool.asked == ["rabbit"])

        let requests = StubProvider.requests(id)
        try #require(requests.count == 2)
        let choice = requests[0].body["tool_choice"] as? [String: Any]
        #expect(choice?["disable_parallel_tool_use"] as? Bool == true)
        let messages = try #require(requests[1].body["messages"] as? [[String: Any]])
        #expect(messages.count == 3)
        let assistant = try #require(messages[1]["content"] as? [[String: Any]])
        #expect(assistant[0]["type"] as? String == "thinking")
        #expect(assistant[0]["signature"] as? String == "sig-abc")
        #expect(assistant[1]["type"] as? String == "tool_use")
        #expect((assistant[1]["input"] as? [String: Any])?["query"] as? String == "rabbit")
        let result = try #require((messages[2]["content"] as? [[String: Any]])?.first)
        #expect(result["type"] as? String == "tool_result")
        #expect(result["tool_use_id"] as? String == "toolu_1")
        // The tools and the system prompt are byte-for-byte the first turn's.
        #expect(requests[0].body["system"] as? String == requests[1].body["system"] as? String)
    }

    @Test(
        "each error response means what it says",
        arguments: [
            (401, "authentication_error", "invalid x-api-key", AskFailure.keyRefused),
            (403, "permission_error", "nope", .keyRefused),
            (402, "billing_error", "pay", .outOfCredit),
            (400, "invalid_request_error", "Your credit balance is too low", .outOfCredit),
            (429, "rate_limit_error", "slow", .rateLimited),
            (404, "not_found_error", "model: claude-x", .modelUnavailable),
            (400, "invalid_request_error", "prompt is too long: 300000 tokens > 200000 maximum", .tooMuchContext),
            (
                400, "invalid_request_error",
                "input length and `max_tokens` exceed context limit: 995000 + 8000 > 1000000", .tooMuchContext,
            ),
            (413, "request_too_large", "big", .tooMuchContext),
            (529, "overloaded_error", "busy", .busy),
            (500, "api_error", "oops", .providerUnreachable),
        ],
    )
    func errorTable(status: Int, type: String, message: String, expected: AskFailure) async {
        let (session, _) = StubProvider.session([
            .init(status: status, body: SSE.error(type, message), contentType: "application/json"),
        ])
        let model = ProviderAnswerModel(kind: .anthropic, model: claude, key: "k", session: session)
        let error = await failure(model.answer(instructions: "R", prompt: "P", tools: [], options: .init()))
        #expect(error as? AskFailure == expected)
    }

    @Test("a refusal is a decline, a cut-off answer is a failure, and a stream that dies is unreachable")
    func stopReasons() async {
        for (body, expected) in [
            (SSE.anthropicText([], stop: "refusal"), AskFailure.declined),
            (SSE.anthropicText(["Half an"], stop: "max_tokens"), .other(AskFailure.couldNotAnswer)),
            (SSE.anthropic([
                ["type": "message_start", "message": ["model": "m"]],
                ["type": "error", "error": ["type": "api_error", "message": "x"]],
            ]), .providerUnreachable),
        ] {
            let (session, _) = StubProvider.session([.init(body: body)])
            let model = ProviderAnswerModel(kind: .anthropic, model: claude, key: "k", session: session)
            let error = await failure(model.answer(instructions: "R", prompt: "P", tools: [], options: .init()))
            #expect(error as? AskFailure == expected)
        }
    }

    @Test("the cacheable part of the prompt is its own block, marked for the cache")
    func cacheBreakpoint() async throws {
        let (session, id) = StubProvider.session([.init(body: SSE.anthropicText(["Ok."]))])
        let model = ProviderAnswerModel(kind: .anthropic, model: claude, key: "k", session: session)
        let prompt = "Excerpts:\n[1] old chapter\n\n[2] this chapter\n\nQuestion: q\n\nAnswer:"
        let cut = "Excerpts:\n[1] old chapter".utf16.count
        _ = try await collect(model.answer(
            instructions: "R", prompt: prompt, tools: [], options: .init(cacheablePrefix: cut),
        ))
        let messages = try #require(StubProvider.requests(id).first?.body["messages"] as? [[String: Any]])
        let blocks = try #require(messages[0]["content"] as? [[String: Any]])
        #expect(blocks.count == 2)
        #expect(blocks[0]["text"] as? String == "Excerpts:\n[1] old chapter")
        #expect(blocks[0]["cache_control"] != nil)
        #expect((blocks[0]["text"] as? String ?? "") + (blocks[1]["text"] as? String ?? "") == prompt)
    }

    @Test("a warm-up sends nothing")
    func prewarmSendsNothing() async {
        let (session, id) = StubProvider.session([.init(body: SSE.anthropicText(["x"]))])
        let model = ProviderAnswerModel(kind: .anthropic, model: claude, key: "k", session: session)
        await model.prewarm()
        #expect(StubProvider.requests(id).isEmpty)
    }
}

@Suite("OpenAI wire")
struct OpenAIWireTests {
    @Test("streams the answer so far, stores nothing, and sends no sampling parameters")
    func streams() async throws {
        let (session, id) = StubProvider.session([.init(body: SSE.openAIText(["The ", "Queen."]))])
        let model = ProviderAnswerModel(kind: .openAI, model: gpt, key: "sk-proj-test", session: session)
        let snapshots = try await collect(model.answer(instructions: "Rules.", prompt: "P", tools: [], options: .init()))
        #expect(snapshots == ["The ", "The Queen."])
        let sent = try #require(StubProvider.requests(id).first)
        #expect(sent.headers["Authorization"] == "Bearer sk-proj-test")
        #expect(sent.url.absoluteString == "https://api.openai.com/v1/responses")
        #expect(sent.body["store"] as? Bool == false)
        #expect(sent.body["temperature"] == nil && sent.body["top_p"] == nil)
        #expect((sent.body["reasoning"] as? [String: Any])?["effort"] as? String == "low")
        #expect(sent.body["instructions"] == nil, "the rules go first in the input, not after it")
        let first = (sent.body["input"] as? [[String: Any]])?.first
        #expect(first?["role"] as? String == "developer")
        #expect(first?["content"] as? String == "Rules.")
    }

    @Test("asks once more without reasoning when the model turns it down")
    func retriesWithoutReasoning() async throws {
        let refusal = """
        {"error":{"message":"Unsupported parameter: 'reasoning.effort' is not supported with this model.","type":"invalid_request_error","param":"reasoning.effort","code":"unsupported_parameter"}}
        """
        let (session, id) = StubProvider.session([
            .init(status: 400, body: refusal, contentType: "application/json"),
            .init(body: SSE.openAIText(["Fine."])),
        ])
        let model = ProviderAnswerModel(kind: .openAI, model: gpt, key: "k", session: session)
        let snapshots = try await collect(model.answer(instructions: "R", prompt: "P", tools: [], options: .init()))
        #expect(snapshots.last == "Fine.")
        let requests = StubProvider.requests(id)
        #expect(requests.count == 2)
        #expect(requests[1].body["reasoning"] == nil)
    }

    @Test("a search sends the model's items back, then the result, one call per turn")
    func toolTurn() async throws {
        let first = SSE.openAI([
            ["type": "response.created", "response": ["id": "r1"]],
            ["type": "response.output_item.done", "item": [
                "type": "reasoning", "id": "rs_1", "summary": [Any](), "encrypted_content": "enc-xyz",
            ]],
            ["type": "response.output_item.done", "item": [
                "type": "function_call", "id": "fc_1", "call_id": "call_1", "name": "searchBook",
                "arguments": "{\"query\":\"queen\"}",
            ]],
            ["type": "response.completed", "response": ["id": "r1"]],
        ])
        let (session, id) = StubProvider.session([.init(body: first), .init(body: SSE.openAIText(["She shouts."]))])
        let tool = RecordingTool()
        let model = ProviderAnswerModel(kind: .openAI, model: gpt, key: "k", session: session)
        let snapshots = try await collect(model.answer(instructions: "R", prompt: "P", tools: [tool], options: .init()))
        #expect(snapshots.last == "She shouts.")
        #expect(tool.asked == ["queen"])
        let requests = StubProvider.requests(id)
        try #require(requests.count == 2)
        #expect(requests[0].body["parallel_tool_calls"] as? Bool == false)
        let tools = try #require(requests[0].body["tools"] as? [[String: Any]])
        #expect(tools.first?["type"] as? String == "function")
        #expect(tools.first?["name"] as? String == "searchBook")
        let input = try #require(requests[1].body["input"] as? [[String: Any]])
        #expect(input.map { $0["type"] as? String ?? "message" }
            == ["message", "message", "reasoning", "function_call", "function_call_output"])
        #expect(input[0]["role"] as? String == "developer")
        #expect(input[2]["encrypted_content"] as? String == "enc-xyz")
        #expect(input[4]["call_id"] as? String == "call_1")
        #expect(requests[1].body["store"] as? Bool == false)
    }

    @Test("the book read so far carries a cache breakpoint, so the next question at this place reuses it")
    func openAICacheBreakpoint() async throws {
        let (session, id) = StubProvider.session([.init(body: SSE.openAIText(["Ok."]))])
        let model = ProviderAnswerModel(kind: .openAI, model: gpt, key: "k", session: session)
        let prompt = "<excerpts>\n<doc id='1'>old</doc>\n<doc id='2'>this chapter</doc>\n</excerpts>\n\nQuestion: q"
        let cut = "<excerpts>\n<doc id='1'>old</doc>".utf16.count
        _ = try await collect(model.answer(instructions: "R", prompt: prompt, tools: [], options: .init(cacheablePrefix: cut)))
        let input = try #require(StubProvider.requests(id).first?.body["input"] as? [[String: Any]])
        let blocks = try #require(input[1]["content"] as? [[String: Any]])
        #expect(blocks.count == 2)
        #expect((blocks[0]["prompt_cache_breakpoint"] as? [String: Any])?["mode"] as? String == "explicit")
        #expect((blocks[0]["text"] as? String ?? "") + (blocks[1]["text"] as? String ?? "") == prompt)
    }

    @Test("a reasoning model is asked for its encrypted reasoning, so a search's follow-up can send it back")
    func asksForEncryptedReasoning() async throws {
        let (session, id) = StubProvider.session([.init(body: SSE.openAIText(["Ok."]))])
        let model = ProviderAnswerModel(kind: .openAI, model: gpt, key: "k", session: session)
        _ = try await collect(model.answer(instructions: "R", prompt: "P", tools: [], options: .init()))
        let include = StubProvider.requests(id).first?.body["include"] as? [String]
        #expect(include == ["reasoning.encrypted_content"])
    }

    @Test("once the searches are spent the model is told it may not search, and another call is answered, not failed")
    func spentSearchesDoNotFail() async throws {
        func call(_ id: String) -> String {
            SSE.openAI([
                ["type": "response.output_item.done", "item": [
                    "type": "function_call", "id": "fc_\(id)", "call_id": "call_\(id)", "name": "searchBook",
                    "arguments": "{\"query\":\"q\(id)\"}",
                ]],
                ["type": "response.completed", "response": ["id": "r\(id)"]],
            ])
        }
        let (session, id) = StubProvider.session([
            .init(body: call("1")), .init(body: call("2")), .init(body: call("3")),
            .init(body: SSE.openAIText(["Answered."])),
        ])
        let tool = RecordingTool()
        let model = ProviderAnswerModel(kind: .openAI, model: gpt, key: "k", session: session)
        let snapshots = try await collect(model.answer(instructions: "R", prompt: "P", tools: [tool], options: .init()))
        #expect(snapshots.last == "Answered.")
        let requests = StubProvider.requests(id)
        #expect(requests.count == 4)
        #expect(requests[0].body["tool_choice"] == nil)
        #expect(requests[2].body["tool_choice"] as? String == "none", "the third turn may not search")
    }

    @Test(
        "each error response means what it says, the code read before the status",
        arguments: [
            (401, nil as String?, "invalid_request_error", AskFailure.keyRefused),
            (429, "insufficient_quota", "insufficient_quota", .outOfCredit),
            (429, "credit_balance_exhausted", "billing", .outOfCredit),
            (429, "project_spend_limit_exceeded", "billing", .outOfCredit),
            (429, nil, "requests", .rateLimited),
            (400, "context_length_exceeded", "invalid_request_error", .tooMuchContext),
            (404, "model_not_found", "invalid_request_error", .modelUnavailable),
            (503, "server_is_overloaded", "service_unavailable_error", .busy),
        ],
    )
    func errorTable(status: Int, code: String?, type: String, expected: AskFailure) async {
        var error: [String: Any] = ["type": type, "message": "m"]
        if let code { error["code"] = code }
        let body = String(decoding: try! JSONSerialization.data(withJSONObject: ["error": error]), as: UTF8.self)
        let (session, _) = StubProvider.session([.init(status: status, body: body, contentType: "application/json")])
        let model = ProviderAnswerModel(kind: .openAI, model: gpt, key: "k", session: session)
        let thrown = await failure(model.answer(instructions: "R", prompt: "P", tools: [], options: .init()))
        #expect(thrown as? AskFailure == expected)
    }

    @Test("a refusal and a content filter are declines; a length cut is a failure")
    func endings() async {
        for (body, expected) in [
            (SSE.openAI([
                ["type": "response.refusal.delta", "delta": "I can't"],
                ["type": "response.completed", "response": ["id": "r"]],
            ]), AskFailure.declined),
            (SSE.openAI([
                ["type": "response.incomplete", "response": ["incomplete_details": ["reason": "content_filter"]]],
            ]), .declined),
            (SSE.openAI([
                ["type": "response.output_text.delta", "delta": "Half"],
                ["type": "response.incomplete", "response": ["incomplete_details": ["reason": "max_output_tokens"]]],
            ]), .other(AskFailure.couldNotAnswer)),
        ] {
            let (session, _) = StubProvider.session([.init(body: body)])
            let model = ProviderAnswerModel(kind: .openAI, model: gpt, key: "k", session: session)
            let thrown = await failure(model.answer(instructions: "R", prompt: "P", tools: [], options: .init()))
            #expect(thrown as? AskFailure == expected)
        }
    }

    @Test("a ChatGPT plan's limit reached part-way through an answer says so, as it does before one")
    func usageLimitMidAnswer() async {
        let limit = "subscription_sharing_usage_limit_exceeded"
        for body in [
            SSE.openAI([
                ["type": "response.output_text.delta", "delta": "Half"],
                ["type": "response.failed", "response": ["error": ["code": limit, "message": "limit reached"]]],
            ]),
            SSE.openAI([["type": "error", "code": limit, "message": "limit reached"]]),
        ] {
            let (session, _) = StubProvider.session([.init(body: body)])
            let model = ProviderAnswerModel(kind: .openAI, model: gpt, key: "k", session: session)
            let thrown = await failure(model.answer(instructions: "R", prompt: "P", tools: [], options: .init()))
            guard case let .other(said)? = thrown as? AskFailure else {
                Issue.record("expected the plan's own sentence, got \(String(describing: thrown))")
                continue
            }
            #expect(said.contains("ChatGPT plan"))
            #expect(said.contains("usage limit"))
            // The same sentence the reader gets when the limit is met up front.
            let upFront = ProviderHTTP.failure(.openAI, ProviderHTTP.APIError(
                status: 429, body: Data("{\"error\":{\"code\":\"\(limit)\",\"message\":\"limit reached\"}}".utf8),
            ))
            #expect(upFront == .other(said))
        }
    }
}

@Suite("Provider plumbing")
struct ProviderPlumbingTests {
    @Test("no connection is 'couldn't reach', and a cancel is a cancel")
    func transport() {
        #expect(ProviderHTTP.failure(.anthropic, transport: URLError(.notConnectedToInternet)) as? AskFailure
            == .providerUnreachable)
        #expect(ProviderHTTP.failure(.openAI, transport: URLError(.timedOut)) as? AskFailure == .timedOut)
        #expect(ProviderHTTP.failure(.openAI, transport: URLError(.cancelled)) is CancellationError)
    }

    @Test("an unreachable provider fails the answer as unreachable")
    func unreachable() async {
        let (session, _) = StubProvider.session([])
        let model = ProviderAnswerModel(kind: .anthropic, model: claude, key: "k", session: session)
        let error = await failure(model.answer(instructions: "R", prompt: "P", tools: [], options: .init()))
        #expect(error as? AskFailure == .providerUnreachable)
    }

    @Test("Anthropic's catalog pages, and keeps what each model says it supports")
    func anthropicCatalog() async throws {
        let page1 = """
        {"data":[{"type":"model","id":"claude-old","display_name":"Claude Old","created_at":"2025-01-01T00:00:00Z","max_input_tokens":200000,"capabilities":{"effort":{"supported":false,"low":{"supported":false}}}}],"has_more":true,"last_id":"claude-old"}
        """
        let page2 = """
        {"data":[{"type":"model","id":"claude-opus-5-5","display_name":"Claude Opus 5.5","created_at":"2026-09-01T00:00:00Z","max_input_tokens":1000000,"capabilities":{"effort":{"supported":true,"low":{"supported":true}}}}],"has_more":false}
        """
        let (session, id) = StubProvider.session([
            .init(body: page1, contentType: "application/json"), .init(body: page2, contentType: "application/json"),
        ])
        let models = try await ProviderCatalog.models(.anthropic, key: "k", session: session)
        #expect(models.map(\.id) == ["claude-opus-5-5", "claude-old"])
        #expect(models[0].supportsEffort && !models[1].supportsEffort)
        #expect(models[0].contextSize == 1_000_000)
        let urls = StubProvider.requests(id).map(\.url.absoluteString)
        #expect(urls.count == 2)
        #expect(urls[1].contains("after_id=claude-old"))
    }

    @Test("OpenAI's catalog keeps only models that answer in text")
    func openAICatalog() async throws {
        let list = """
        {"object":"list","data":[
          {"id":"gpt-6.2-sol","object":"model","created":1790000000,"owned_by":"openai"},
          {"id":"gpt-6-luna","object":"model","created":1780000000,"owned_by":"openai"},
          {"id":"text-embedding-3-large","object":"model","created":1700000000,"owned_by":"openai"},
          {"id":"gpt-realtime-2.1-mini","object":"model","created":1790000001,"owned_by":"openai"},
          {"id":"tts-1","object":"model","created":1700000000,"owned_by":"openai"},
          {"id":"gpt-image-2","object":"model","created":1790000002,"owned_by":"openai"},
          {"id":"gpt-4.1-mini","object":"model","created":1740000000,"owned_by":"openai"},
          {"id":"gpt-4o","object":"model","created":1715000000,"owned_by":"openai"},
          {"id":"gpt-4","object":"model","created":1690000000,"owned_by":"openai"},
          {"id":"gpt-4-0613","object":"model","created":1690000000,"owned_by":"openai"},
          {"id":"gpt-3.5-turbo","object":"model","created":1680000000,"owned_by":"openai"},
          {"id":"chatgpt-4o-latest","object":"model","created":1720000000,"owned_by":"openai"}
        ]}
        """
        let (session, _) = StubProvider.session([.init(body: list, contentType: "application/json")])
        let models = try await ProviderCatalog.models(.openAI, key: "k", session: session)
        // No model older than Ask can use, and no alias that takes no tools.
        // This key lists no Terra, so Sol leads as it always did.
        #expect(models.map(\.id) == ["gpt-6.2-sol", "gpt-6-luna", "gpt-4.1-mini", "gpt-4o"])
        #expect(models[0].displayName == "GPT-6.2 Sol")
        #expect(models[0].supportsEffort && !models[2].supportsEffort)
    }

    /// Sol was the model a new OpenAI key started on, and led the list. The
    /// newest Terra does now: older than Sol here, and listed after it, and
    /// first all the same, with the rest newest first behind it.
    @Test("a key's list leads with the newest Terra, then the rest newest first")
    func openAICatalogLeadsWithTerra() async throws {
        let list = """
        {"object":"list","data":[
          {"id":"gpt-4o","object":"model","created":1715000000,"owned_by":"openai"},
          {"id":"gpt-6.2-sol","object":"model","created":1790000000,"owned_by":"openai"},
          {"id":"gpt-5.6-terra","object":"model","created":1760000000,"owned_by":"openai"},
          {"id":"gpt-6.2-astra","object":"model","created":1790000005,"owned_by":"openai"},
          {"id":"gpt-6.1-terra","object":"model","created":1785000000,"owned_by":"openai"},
          {"id":"gpt-6-luna","object":"model","created":1780000000,"owned_by":"openai"}
        ]}
        """
        let (session, _) = StubProvider.session([.init(body: list, contentType: "application/json")])
        let models = try await ProviderCatalog.models(.openAI, key: "k", session: session)
        #expect(models.map(\.id) == [
            "gpt-6.1-terra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6-luna", "gpt-5.6-terra", "gpt-4o",
        ])
        // What the page ticks is what the list leads with.
        #expect(ProviderKind.openAI.preferredModel(among: models) == models[0])
    }

    @Test("a key that may not list models is told apart from a refused one")
    func restrictedKey() async {
        let body = #"{"error":{"message":"Missing scopes: api.model.read","type":"invalid_request_error"}}"#
        let (session, _) = StubProvider.session([.init(status: 403, body: body, contentType: "application/json")])
        await #expect(throws: ProviderCatalog.Failure.cannotListModels) {
            try await ProviderCatalog.models(.openAI, key: "k", session: session)
        }
    }

    @Test("a refused key says so")
    func refusedKey() async {
        let (session, _) = StubProvider.session([
            .init(status: 401, body: SSE.error("authentication_error", "bad"), contentType: "application/json"),
        ])
        await #expect(throws: ProviderCatalog.Failure.keyRefused) {
            try await ProviderCatalog.models(.anthropic, key: "k", session: session)
        }
    }
}

@Suite("Counting the way each provider counts")
struct ProviderCountingTests {
    @Test("Claude's count is asked of messages/count_tokens with the same system, message and tools")
    func anthropicCount() async throws {
        let (session, id) = StubProvider.session([.init(body: #"{"input_tokens": 123456}"#, contentType: "application/json")])
        let model = ProviderAnswerModel(kind: .anthropic, model: claude, key: "k", session: session)
        let count = await model.exactTokenCount(instructions: "Rules.", prompt: "The book.", tools: [RecordingTool()])
        #expect(count == 123_456)
        let sent = try #require(StubProvider.requests(id).first)
        #expect(sent.url.absoluteString == "https://api.anthropic.com/v1/messages/count_tokens")
        #expect(sent.body["system"] as? String == "Rules.")
        #expect((sent.body["tools"] as? [[String: Any]])?.first?["name"] as? String == "searchBook")
        #expect(sent.body["stream"] == nil && sent.body["max_tokens"] == nil)
    }

    @Test("GPT's count is asked of responses/input_tokens with the rules as the developer message")
    func openAICount() async throws {
        let (session, id) = StubProvider.session([
            .init(body: #"{"object": "response.input_tokens", "input_tokens": 98765}"#, contentType: "application/json"),
        ])
        let model = ProviderAnswerModel(kind: .openAI, model: gpt, key: "k", session: session)
        let count = await model.exactTokenCount(instructions: "Rules.", prompt: "The book.", tools: [])
        #expect(count == 98_765)
        let sent = try #require(StubProvider.requests(id).first)
        #expect(sent.url.absoluteString == "https://api.openai.com/v1/responses/input_tokens")
        let input = try #require(sent.body["input"] as? [[String: Any]])
        #expect(input.first?["role"] as? String == "developer")
    }

    @Test("a count that fails is no count, and the estimate stands")
    func failedCount() async {
        let (session, _) = StubProvider.session([.init(status: 500, body: "{}", contentType: "application/json")])
        let model = ProviderAnswerModel(kind: .anthropic, model: claude, key: "k", session: session)
        #expect(await model.exactTokenCount(instructions: "R", prompt: "P", tools: []) == nil)
    }

    @Test("the whole window is the budget, in the provider's own tokens")
    func wholeWindow() {
        let window = ProviderModel(id: "claude-sonnet-5-5", displayName: "S", contextSize: 1_000_000)
        #expect(AskProfile.provider(for: window, kind: .anthropic).everythingReadCeiling == 1_000_000)
        #expect(AskProfile.provider(for: window, kind: .openAI).reasoning == .moderate, "medium effort, the study's pick")
        #expect(AnthropicWire.effort(.moderate) == "medium" && OpenAIWire.effort(.moderate) == "medium")
        let model = ProviderAnswerModel(kind: .anthropic, model: window, key: "k")
        #expect(model.contextSize == 1_000_000)
        #expect(model.tokenScale > 1.4)
    }

    /// A model whose provider counts far more than the estimate: the engine
    /// must pack again to what the count says fits, and say the beginning
    /// was left out.
    final class OverCounting: AnswerModel, @unchecked Sendable {
        let base = ScriptedAnswerModel(contextSize: 1_000_000)
        private let lock = NSLock()
        private var counts = 0
        var countsAsked: Int { lock.withLock { counts } }
        var contextSize: Int { 1_000_000 }
        var tokenScale: Double { 10 }
        var runsItsOwnToolLoop: Bool { true }
        func tokenCount(for text: String) async throws -> Int { AskPromptBuilder.conservativeTokens(text) }
        func prewarm() async {}
        func exactTokenCount(instructions: String, prompt: String, tools: [any AskTool]) async -> Int? {
            lock.withLock { counts += 1 }
            // A hundred times the estimate: ten times the scale the builder
            // assumed, so the book cannot fit the window as first packed.
            return AskPromptBuilder.conservativeTokens(prompt) * 100
        }
        func answer(
            instructions: String, prompt: String, tools: [any AskTool], options: AskGenerationOptions,
        ) -> AsyncThrowingStream<String, any Error> {
            base.answer(instructions: instructions, prompt: prompt, tools: tools, options: options)
        }
    }

    @Test("a prompt the provider counts over the window is packed again to fit, with the search and the note")
    func repacksToTheCount() async throws {
        let (store, source, directory) = try await AskFixture.alice.preparedStore()
        defer { AskFixture.remove(directory) }
        let package = try AskFixture.alice.package()
        let boundary = try AskFixture.alice.endOf(spine: package.spine.count - 2)
        let model = OverCounting()
        let engine = AskEngine.forQuestion(
            model: model, store: store, bookUUID: source.bookUUID, boundary: boundary,
            profile: .provider(kind: .anthropic, shape: .everythingRead, ceiling: 1_000_000, usesSearchTool: true),
            package: package,
        )
        for try await _ in engine.ask(question: "What has happened so far?", source: source, boundary: boundary) {}
        #expect(model.countsAsked >= 1, "a large prompt is counted by the provider")
        let received = try #require(await model.base.received.first)
        #expect(received.prompt.contains(AskPromptBuilder.cutNote), "the model is told the beginning was left out")
        #expect(received.toolNames == ["searchBook"], "and is given the search to reach it")
    }
}

@Suite("What a model says before it searches")
struct ToolTurnTextTests {
    @Test("Claude's words before a search are taken back, and the answer is the last turn's alone")
    func anthropicPreamble() async throws {
        let first = SSE.anthropic([
            ["type": "message_start", "message": ["model": "claude-test", "usage": ["input_tokens": 10]]],
            ["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]],
            ["type": "content_block_delta", "index": 0, "delta": [
                "type": "text_delta", "text": "I'll search the earlier part of the book.",
            ]],
            ["type": "content_block_stop", "index": 0],
            ["type": "content_block_start", "index": 1, "content_block": [
                "type": "tool_use", "id": "toolu_1", "name": "searchBook", "input": [String: Any](),
            ]],
            ["type": "content_block_delta", "index": 1, "delta": ["type": "input_json_delta", "partial_json": "{\"query\":\"rabbit\"}"]],
            ["type": "content_block_stop", "index": 1],
            ["type": "message_delta", "delta": ["stop_reason": "tool_use"], "usage": ["output_tokens": 5]],
            ["type": "message_stop"],
        ])
        let (session, _) = StubProvider.session([
            .init(body: first), .init(body: SSE.anthropicText(["The story hasn't ", "revealed that yet."])),
        ])
        let model = ProviderAnswerModel(kind: .anthropic, model: claude, key: "k", session: session)
        let snapshots = try await collect(model.answer(
            instructions: "R", prompt: "P", tools: [RecordingTool()], options: .init(),
        ))
        #expect(snapshots.contains(""), "the words shown before the search are taken back")
        #expect(snapshots.last == "The story hasn't revealed that yet.")
    }

    @Test("GPT's words before a search are taken back, and the answer is the last turn's alone")
    func openAIPreamble() async throws {
        let first = SSE.openAI([
            ["type": "response.created", "response": ["id": "r1"]],
            ["type": "response.output_text.delta", "delta": "Let me look further back."],
            ["type": "response.output_item.done", "item": [
                "type": "message", "role": "assistant", "id": "msg_0",
                "content": [["type": "output_text", "text": "Let me look further back."]],
            ]],
            ["type": "response.output_item.done", "item": [
                "type": "function_call", "id": "fc_1", "call_id": "call_1", "name": "searchBook",
                "arguments": "{\"query\":\"rabbit\"}",
            ]],
            ["type": "response.completed", "response": ["id": "r1"]],
        ])
        let (session, _) = StubProvider.session([
            .init(body: first), .init(body: SSE.openAIText(["The story hasn't revealed that yet."])),
        ])
        let model = ProviderAnswerModel(kind: .openAI, model: gpt, key: "k", session: session)
        let snapshots = try await collect(model.answer(
            instructions: "R", prompt: "P", tools: [RecordingTool()], options: .init(),
        ))
        #expect(snapshots.contains(""))
        #expect(snapshots.last == "The story hasn't revealed that yet.")
    }

    @Test("a provider request never follows a redirect, so the key never goes with one")
    func noRedirects() {
        #expect(ProviderHTTP.defaultSession.delegate is ProviderHTTP.RefusesRedirects)
    }

    /// Of the ids the app ships as tested today: an account that lists all
    /// of them is started on one of them, so the row ticked as the page opens
    /// is in the short list and says "Tested with Issa Reader".
    @Test("each provider's preselected model is one the study marked Tested")
    func preferredIsTested() throws {
        for kind in ProviderKind.allCases where !kind.testedModelIDs.isEmpty {
            let listed = kind.testedModelIDs.sorted().map {
                ProviderModel(id: $0, displayName: $0, contextSize: 1_000_000)
            }
            let preferred = try #require(kind.preferredModel(among: listed))
            #expect(kind.testedModelIDs.contains(preferred.id))
        }
        #expect(ProviderKind.openAI.preferredModel(among: ProviderKind.openAI.testedModelIDs.sorted().map {
            ProviderModel(id: $0, displayName: $0, contextSize: 1_000_000)
        })?.id == "gpt-6.1-terra")
    }

    @Test("a book that does not fit leaves room in the window for the searches it is told to make")
    func roomForSearches() async throws {
        let (store, source, directory) = try await AskFixture.alice.preparedStore()
        defer { AskFixture.remove(directory) }
        let package = try AskFixture.alice.package()
        let boundary = try AskFixture.alice.endOf(spine: package.spine.count - 2)
        // A window far smaller than the book, so it must be cut.
        let model = ScriptedAnswerModel(contextSize: 60_000)
        let engine = AskEngine.forQuestion(
            model: SmallProvider(base: model), store: store, bookUUID: source.bookUUID, boundary: boundary,
            profile: .provider(kind: .anthropic, shape: .everythingRead, ceiling: 1_000_000, usesSearchTool: true),
            package: package,
        )
        for try await _ in engine.ask(question: "What has happened so far?", source: source, boundary: boundary) {}
        let received = try #require(await model.received.first)
        let size = BookSearchTool.providerSizing
        let room = size.calls * (size.tokens + AskEngine.thinkingPerTurn)
        #expect(received.prompt.contains(AskPromptBuilder.cutNote))
        #expect(AskPromptBuilder.conservativeTokens(received.prompt) <= 60_000 - 8_000 - room)
    }

    /// A provider-shaped stand-in: runs its own tool loop, counts as the
    /// builder does, and has the window it is given.
    final class SmallProvider: AnswerModel, @unchecked Sendable {
        let base: ScriptedAnswerModel
        init(base: ScriptedAnswerModel) { self.base = base }
        var contextSize: Int { base.contextSize }
        var runsItsOwnToolLoop: Bool { true }
        func tokenCount(for text: String) async throws -> Int { AskPromptBuilder.conservativeTokens(text) }
        func prewarm() async {}
        func answer(
            instructions: String, prompt: String, tools: [any AskTool], options: AskGenerationOptions,
        ) -> AsyncThrowingStream<String, any Error> {
            base.answer(instructions: instructions, prompt: prompt, tools: tools, options: options)
        }
    }
}

@Suite("OpenAI-compatible wire")
struct ChatCompletionsWireTests {
    private static let localURL = URL(string: "http://127.0.0.1:11434/v1/")!
    private static let qwen = ProviderModel(
        id: "qwen4-35b", displayName: "Qwen4 35B", contextSize: 131_072, supportsEffort: false,
    )

    private static func sse(_ payloads: [String]) -> String {
        payloads.map { "data: \($0)\n\n" }.joined()
    }

    private static func chunk(_ object: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    @Test("streams delta.content, ignores reasoning_content & empty keepalives, and omits Authorization when keyless")
    func streamsAndIgnoresReasoning() async throws {
        let body = Self.sse([
            // Empty keepalive chunk (as oMLX emits during prefill/thinking)
            Self.chunk(["choices": [["index": 0, "delta": ["role": "assistant", "content": ""]]]]),
            // Reasoning chunks must never reach visible output
            Self.chunk(["choices": [["index": 0, "delta": ["reasoning_content": "Let me think..."]]]]),
            Self.chunk(["choices": [["index": 0, "delta": ["reasoning": "More hidden thought"]]]]),
            // Visible answer
            Self.chunk(["choices": [["index": 0, "delta": ["content": "Alice "]]]]),
            Self.chunk(["choices": [["index": 0, "delta": ["content": "fell."], "finish_reason": "stop"]]]),
            // Final usage-only chunk with empty choices array
            Self.chunk([
                "choices": [] as [[String: Any]],
                "usage": [
                    "prompt_tokens": 120,
                    "completion_tokens": 14,
                    "prompt_tokens_details": ["cached_tokens": 80],
                    "completion_tokens_details": ["reasoning_tokens": 10],
                ],
            ]),
            "[DONE]",
        ])
        let (session, id) = StubProvider.session([.init(body: body)])
        let usageBox = UsageCapture()
        let model = ProviderAnswerModel(
            kind: .openAICompatible, model: Self.qwen, key: "", baseURL: Self.localURL,
            session: session, onUsage: { usageBox.record($0) },
        )
        let snapshots = try await collect(model.answer(
            instructions: "Rules.", prompt: "Question: q", tools: [], options: AskGenerationOptions(maximumResponseTokens: 4_000),
        ))
        #expect(snapshots == ["Alice ", "Alice fell."])
        let sent = try #require(StubProvider.requests(id).first)
        #expect(sent.url.absoluteString == "http://127.0.0.1:11434/v1/chat/completions")
        #expect(sent.headers["Authorization"] == nil)
        let reqBody = sent.body
        #expect(reqBody["temperature"] == nil && reqBody["top_p"] == nil && reqBody["reasoning_effort"] == nil)
        #expect(reqBody["max_tokens"] as? Int == 4_000)
        let messages = try #require(reqBody["messages"] as? [[String: Any]])
        #expect(messages.first?["role"] as? String == "system")
        let recorded = try #require(usageBox.last)
        #expect(recorded["input_tokens"] == "120")
        #expect(recorded["output_tokens"] == "14")
        #expect(recorded["cached_tokens"] == "80")
        #expect(recorded["reasoning_tokens"] == "10")
    }

    @Test("strips leading <think>...</think> and implicit-open reasoning...</think> blocks")
    func stripsInlineThinkBlock() async throws {
        let body = Self.sse([
            Self.chunk(["choices": [["index": 0, "delta": ["content": "<thi"]]]]),
            Self.chunk(["choices": [["index": 0, "delta": ["content": "nk>secret chain"]]]]),
            Self.chunk(["choices": [["index": 0, "delta": ["content": " of thought</th"]]]]),
            Self.chunk(["choices": [["index": 0, "delta": ["content": "ink>\n\nThe rabbit "]]]]),
            Self.chunk(["choices": [["index": 0, "delta": ["content": "ran."], "finish_reason": "stop"]]]),
            "[DONE]",
        ])
        let (session, _) = StubProvider.session([.init(body: body)])
        let model = ProviderAnswerModel(
            kind: .openAICompatible, model: Self.qwen, key: "sk-local", baseURL: Self.localURL, session: session,
        )
        let snapshots = try await collect(model.answer(
            instructions: "R", prompt: "P", tools: [], options: .init(),
        ))
        #expect(snapshots == ["The rabbit ", "The rabbit ran."])

        // Template-injected opening <think>: server only streams `reasoning...</think>answer`.
        let implicitBody = Self.sse([
            Self.chunk(["choices": [["index": 0, "delta": ["content": "hidden chain of thought"]]]]),
            Self.chunk(["choices": [["index": 0, "delta": ["content": "</think>\nThe rabbit ran."], "finish_reason": "stop"]]]),
            "[DONE]",
        ])
        let (session2, _) = StubProvider.session([.init(body: implicitBody)])
        let model2 = ProviderAnswerModel(
            kind: .openAICompatible, model: Self.qwen, key: "sk-local", baseURL: Self.localURL, session: session2,
        )
        let snapshots2 = try await collect(model2.answer(
            instructions: "R", prompt: "P", tools: [], options: .init(),
        ))
        #expect(snapshots2.last == "The rabbit ran.")
    }

    @Test("runs searchBook tool calls across char-by-char deltas and keeps tools defined when tool history exists")
    func toolLoopAndKeepsToolsWithHistory() async throws {
        let toolTurn = Self.sse([
            Self.chunk(["choices": [["index": 0, "delta": ["tool_calls": [[
                "index": 0, "id": "call_abc", "type": "function",
                "function": ["name": "searchBo", "arguments": "{\"query\":"],
            ]]]]]]),
            // Repeated 'o' character must NOT be dropped ("searchBook", never "searchBok")!
            Self.chunk(["choices": [["index": 0, "delta": ["tool_calls": [[
                "index": 0, "function": ["name": "o", "arguments": "\"rabbit\"}"],
            ]]]]]]),
            Self.chunk(["choices": [["index": 0, "delta": ["tool_calls": [[
                "index": 0, "function": ["name": "k"],
            ]]], "finish_reason": "tool_calls"]]]),
            "[DONE]",
        ])
        let answerTurn = Self.sse([
            Self.chunk(["choices": [["index": 0, "delta": ["content": "It hurried.\nSources: 9"], "finish_reason": "stop"]]]),
            "[DONE]",
        ])
        let (session, id) = StubProvider.session([.init(body: toolTurn), .init(body: answerTurn)])
        let tool = OneCallTool()
        let model = ProviderAnswerModel(
            kind: .openAICompatible, model: Self.qwen, key: "secret-key", baseURL: Self.localURL, session: session,
        )
        let snapshots = try await collect(model.answer(
            instructions: "R", prompt: "P", tools: [tool], options: .init(),
        ))
        #expect(snapshots.last == "It hurried.\nSources: 9")
        #expect(tool.asked == ["rabbit"])

        let requests = StubProvider.requests(id)
        try #require(requests.count == 2)
        #expect(requests[0].headers["Authorization"] == "Bearer secret-key")
        #expect(requests[0].body["tools"] != nil)
        // Strict servers require `tools` to stay defined whenever `messages` has tool history.
        #expect(requests[1].body["tools"] != nil)
        let messages = try #require(requests[1].body["messages"] as? [[String: Any]])
        let assistant = messages[2]
        #expect(assistant["role"] as? String == "assistant")
        #expect(assistant["content"] as? String == "")
        let toolReply = messages[3]
        #expect(toolReply["role"] as? String == "tool")
        #expect(toolReply["tool_call_id"] as? String == "call_abc")
    }

    @Test("retries without tools on 400 while preserving stream_options usage reporting")
    func retriesWithoutToolsOn400() async throws {
        let error400 = "{\"error\":\"This model does not support tools\"}"
        let okTurn = Self.sse([
            Self.chunk(["choices": [["index": 0, "delta": ["content": "Answered cleanly."], "finish_reason": "stop"]]]),
            "[DONE]",
        ])
        let (session, id) = StubProvider.session([
            .init(status: 400, body: error400, contentType: "application/json"),
            .init(body: okTurn),
        ])
        let model = ProviderAnswerModel(
            kind: .openAICompatible, model: Self.qwen, key: "", baseURL: Self.localURL, session: session,
        )
        let snapshots = try await collect(model.answer(
            instructions: "R", prompt: "P", tools: [RecordingTool()], options: .init(),
        ))
        #expect(snapshots == ["Answered cleanly."])
        let requests = StubProvider.requests(id)
        try #require(requests.count == 2)
        #expect(requests[0].body["tools"] != nil)
        #expect(requests[1].body["tools"] == nil)
        #expect(requests[1].body["stream_options"] != nil)
    }

    @Test("detects silent prompt truncation via usage.prompt_tokens without flashing text, and avoids CJK false positives")
    func detectsSilentTruncation() async throws {
        let hugePrompt = String(repeating: "The rabbit ran across the field. ", count: 1_200) // ~8K+ floor
        let truncatedTurn = Self.sse([
            Self.chunk(["choices": [["index": 0, "delta": ["content": "Half-blind answer."], "finish_reason": "stop"]]]),
            Self.chunk(["choices": [], "usage": ["prompt_tokens": 4_096, "completion_tokens": 20]]),
            "[DONE]",
        ])
        let (session, id) = StubProvider.session([.init(body: truncatedTurn)])
        let unknownCtxModel = ProviderModel(
            id: "ollama-llama", displayName: "ollama-llama",
            contextSize: ProviderCatalog.defaultOpenAICompatibleContextSize,
            hasReportedContextSize: false,
        )
        let model = ProviderAnswerModel(
            kind: .openAICompatible, model: unknownCtxModel, key: "", baseURL: Self.localURL, session: session,
        )
        let thread = AskThread()
        var emittedDuringTruncation: [String] = []
        await #expect(throws: AskFailure.tooMuchContext) {
            for try await snap in model.answer(
                instructions: "R", prompt: hugePrompt, tools: [], options: .init(thread: thread),
            ) {
                emittedDuringTruncation.append(snap)
            }
        }
        // Unreported-context Turn 1 buffers until usage passes, so nothing flashes live.
        #expect(emittedDuringTruncation.isEmpty)
        // Unknown-window servers omit max_tokens so reasoning models aren't cut off.
        #expect(StubProvider.requests(id).first?.body["max_tokens"] == nil)
        #expect(thread.isFull)
        #expect(thread.items == nil)

        // Healthy CJK book (~0.55 tokens/Han char) must NOT false-positive.
        let cjkPrompt = String(repeating: "兔子跑过了田野。", count: 1_000) // 8,000 CJK chars
        let healthyCJK = Self.sse([
            Self.chunk(["choices": [["index": 0, "delta": ["content": "兔子跑了。"], "finish_reason": "stop"]]]),
            Self.chunk(["choices": [], "usage": ["prompt_tokens": 4_400, "completion_tokens": 10]]),
            "[DONE]",
        ])
        let (session2, _) = StubProvider.session([.init(body: healthyCJK)])
        let model2 = ProviderAnswerModel(
            kind: .openAICompatible, model: unknownCtxModel, key: "", baseURL: Self.localURL, session: session2,
        )
        let cjkSnapshots = try await collect(model2.answer(
            instructions: "R", prompt: cjkPrompt, tools: [], options: .init(),
        ))
        #expect(cjkSnapshots == ["兔子跑了。"])
    }

    @Test("echoes reasoning_content and extra_content across tool calls, handles OpenRouter 404/402, EOF, and implicit </think>")
    func reasoningToolEchoOpenRouterAndEOF() async throws {
        // 1. DeepSeek reasoning_content + Gemini extra_content thought_signature echoed in tool loop,
        //    and reasoning_content stripped from saved thread history.
        let toolTurn = Self.sse([
            Self.chunk(["choices": [["index": 0, "delta": ["reasoning_content": "Let me search."]]]]),
            Self.chunk(["choices": [["index": 0, "delta": ["tool_calls": [[
                "index": 0, "id": "call_sig", "type": "function",
                "extra_content": ["google": ["thought_signature": "sig_xyz"]],
                "function": ["name": "searchBook", "arguments": "{\"query\":\"rabbit\"}"],
            ]]], "finish_reason": "tool_calls"]]]),
            "[DONE]",
        ])
        let finalTurn = Self.sse([
            Self.chunk(["choices": [["index": 0, "delta": ["content": "Found it."], "finish_reason": "stop"]]]),
            "[DONE]",
        ])
        let (session1, id1) = StubProvider.session([.init(body: toolTurn), .init(body: finalTurn)])
        let model1 = ProviderAnswerModel(
            kind: .openAICompatible, model: Self.qwen, key: "k", baseURL: Self.localURL, session: session1,
        )
        let thread = AskThread()
        let snaps = try await collect(model1.answer(
            instructions: "R", prompt: "P", tools: [OneCallTool()], options: .init(thread: thread),
        ))
        #expect(snaps.last == "Found it.")
        let secondReq = try #require(StubProvider.requests(id1).last)
        let sentMsgs = try #require(secondReq.body["messages"] as? [[String: Any]])
        let assistantMsg = sentMsgs[2]
        #expect(assistantMsg["reasoning_content"] as? String == "Let me search.")
        let sentCalls = try #require(assistantMsg["tool_calls"] as? [[String: Any]])
        let extra = sentCalls.first?["extra_content"] as? [String: Any]
        #expect((extra?["google"] as? [String: Any])?["thought_signature"] as? String == "sig_xyz")
        thread.keep()
        let savedMsgs = try #require(thread.decoded)
        #expect(savedMsgs[1]["reasoning_content"] == nil)

        // 2. OpenRouter 404 "No endpoints found that support tool use" retries without tools.
        let err404 = "{\"error\":{\"code\":404,\"message\":\"No endpoints found that support tool use\"}}"
        let (session2, id2) = StubProvider.session([
            .init(status: 404, body: err404, contentType: "application/json"),
            .init(body: finalTurn),
        ])
        let model2 = ProviderAnswerModel(
            kind: .openAICompatible, model: Self.qwen, key: "k", baseURL: Self.localURL, session: session2,
        )
        let snaps2 = try await collect(model2.answer(
            instructions: "R", prompt: "P", tools: [RecordingTool()], options: .init(),
        ))
        #expect(snaps2 == ["Found it."])
        #expect(StubProvider.requests(id2).count == 2)
        #expect(StubProvider.requests(id2)[1].body["tools"] == nil)

        // 3. OpenRouter mid-stream SSE integer error.code 402 maps to outOfCredit.
        let sse402 = Self.sse([
            Self.chunk(["error": ["code": 402, "message": "Insufficient credits"]]),
        ])
        let (session3, _) = StubProvider.session([.init(body: sse402)])
        let model3 = ProviderAnswerModel(
            kind: .openAICompatible, model: Self.qwen, key: "k", baseURL: Self.localURL, session: session3,
        )
        await #expect(throws: AskFailure.outOfCredit) {
            _ = try await collect(model3.answer(instructions: "R", prompt: "P", tools: [], options: .init()))
        }

        // 4. Mid-stream EOF after partial text (no finish_reason, no [DONE]) throws providerUnreachable.
        let cutStream = Self.sse([
            Self.chunk(["choices": [["index": 0, "delta": ["content": "Half a sent"]]]]),
        ])
        let (session4, _) = StubProvider.session([.init(body: cutStream)])
        let model4 = ProviderAnswerModel(
            kind: .openAICompatible, model: Self.qwen, key: "k", baseURL: Self.localURL, session: session4,
        )
        await #expect(throws: AskFailure.providerUnreachable) {
            _ = try await collect(model4.answer(instructions: "R", prompt: "P", tools: [], options: .init()))
        }

        // 5. Explicit reasoning_effort is sent when set, and automatically dropped on 400 rejection.
        let badEffort = "{\"error\":{\"message\":\"Unsupported parameter: reasoning_effort\"}}"
        let (session5, id5) = StubProvider.session([
            .init(status: 400, body: badEffort, contentType: "application/json"),
            .init(body: finalTurn),
        ])
        let model5 = ProviderAnswerModel(
            kind: .openAICompatible, model: Self.qwen, key: "k", baseURL: Self.localURL, session: session5,
        )
        let snaps5 = try await collect(model5.answer(
            instructions: "R", prompt: "P", tools: [RecordingTool()],
            options: .init(reasoningEffort: "xhigh"),
        ))
        #expect(snaps5 == ["Found it."])
        let reqs5 = StubProvider.requests(id5)
        try #require(reqs5.count == 2)
        #expect(reqs5[0].body["reasoning_effort"] as? String == "xhigh")
        #expect(reqs5[1].body["reasoning_effort"] == nil)
        #expect(reqs5[1].body["tools"] != nil)
        #expect(reqs5[1].body["stream_options"] != nil)
    }

    @Test("maps mid-stream SSE context overflow and excludes reasoning_tokens from committedTokens")
    func sseOverflowAndReasoningAccounting() async throws {
        let sseOverflow = Self.sse([
            Self.chunk(["error": ["message": "request exceeds n_ctx", "code": 400, "type": "exceed_context_size_error"]]),
        ])
        let (session1, _) = StubProvider.session([.init(body: sseOverflow)])
        let model1 = ProviderAnswerModel(
            kind: .openAICompatible, model: Self.qwen, key: "", baseURL: Self.localURL, session: session1,
        )
        await #expect(throws: AskFailure.tooMuchContext) {
            _ = try await collect(model1.answer(instructions: "R", prompt: "P", tools: [], options: .init()))
        }

        // Reasoning tokens (1500) must not inflate committedTokens beyond visible answer (20).
        let thinkTurn = Self.sse([
            Self.chunk(["choices": [["index": 0, "delta": ["reasoning_content": "lots of thinking"]]]]),
            Self.chunk(["choices": [["index": 0, "delta": ["content": "Short answer."], "finish_reason": "stop"]]]),
            Self.chunk(["choices": [], "usage": [
                "prompt_tokens": 1_000,
                "completion_tokens": 1_520,
                "completion_tokens_details": ["reasoning_tokens": 1_500],
            ]]),
            "[DONE]",
        ])
        let (session2, _) = StubProvider.session([.init(body: thinkTurn)])
        let model2 = ProviderAnswerModel(
            kind: .openAICompatible, model: Self.qwen, key: "", baseURL: Self.localURL, session: session2,
        )
        let thread = AskThread()
        _ = try await collect(model2.answer(instructions: "R", prompt: "P", tools: [], options: .init(thread: thread)))
        thread.keep()
        #expect(thread.committedTokens == 1_020)
    }

    @Test("replays plain messages[] across follow-ups via AskThread")
    func threadReplay() async throws {
        let first = Self.sse([
            Self.chunk(["choices": [["index": 0, "delta": ["content": "First answer."], "finish_reason": "stop"]]]),
            "[DONE]",
        ])
        let second = Self.sse([
            Self.chunk(["choices": [["index": 0, "delta": ["content": "Second answer."], "finish_reason": "stop"]]]),
            "[DONE]",
        ])
        let (session, id) = StubProvider.session([.init(body: first), .init(body: second)])
        let model = ProviderAnswerModel(
            kind: .openAICompatible, model: Self.qwen, key: "", baseURL: Self.localURL, session: session,
        )
        let thread = AskThread()
        _ = try await collect(model.answer(instructions: "R", prompt: "Q1", tools: [], options: .init(thread: thread)))
        thread.keep()
        _ = try await collect(model.answer(instructions: "R", prompt: "Q2", tools: [], options: .init(thread: thread)))
        let requests = StubProvider.requests(id)
        try #require(requests.count == 2)
        let secondMessages = try #require(requests[1].body["messages"] as? [[String: Any]])
        #expect(secondMessages.map { $0["role"] as? String } == ["system", "user", "assistant", "user"])
        #expect(secondMessages[1]["content"] as? String == "Q1")
        #expect(secondMessages[2]["content"] as? String == "First answer.")
        #expect(secondMessages[3]["content"] as? String == "Q2")
    }

    @Test("normalises OpenAI-compatible base URLs and rejects embedded credentials")
    func urlNormalization() {
        #expect(ProviderKind.normalizeOpenAICompatibleBaseURL("http://localhost:11434")?.absoluteString
            == "http://localhost:11434/v1/")
        #expect(ProviderKind.normalizeOpenAICompatibleBaseURL("http://127.0.0.1:8800/v1")?.absoluteString
            == "http://127.0.0.1:8800/v1/")
        #expect(ProviderKind.normalizeOpenAICompatibleBaseURL("https://openrouter.ai/api/v1/")?.absoluteString
            == "https://openrouter.ai/api/v1/")
        #expect(ProviderKind.normalizeOpenAICompatibleBaseURL("http://192.168.1.5:1234/v1/chat/completions")?.absoluteString
            == "http://192.168.1.5:1234/v1/")
        #expect(ProviderKind.normalizeOpenAICompatibleBaseURL("https://user:pass@example.com/v1") == nil)
        #expect(ProviderKind.normalizeOpenAICompatibleBaseURL("ftp://example.com/v1") == nil)
        #expect(ProviderKind.normalizeOpenAICompatibleBaseURL("not a url") == nil)
        #expect(ProviderKind.isLoopbackHost(URL(string: "http://127.0.0.1:8800/v1/")!))
        #expect(ProviderKind.isLoopbackHost(URL(string: "http://localhost:11434/v1/")!))
        #expect(!ProviderKind.isLoopbackHost(URL(string: "http://192.168.1.20:11434/v1/")!))
    }

    @Test("parses /v1/models (object or bare array), ignores n_ctx_train, and sorts embeddings last")
    func catalogAndErrors() async throws {
        let json = """
        {"data":[
            {"id":"nomic-embed-text","context_length":8192},
            {"id":"Qwen4-35B-A3B-oQ6e-mtp","max_model_len":524288},
            {"id":"llama3.2:latest"},
            {"id":"deepseek/deepseek-r1","context_length":131072},
            {"id":"local-gguf","meta":{"n_ctx_train":131072}}
        ]}
        """
        let (session, id) = StubProvider.session([.init(body: json, contentType: "application/json")])
        let models = try await ProviderCatalog.models(.openAICompatible, key: "", baseURL: Self.localURL, session: session)
        let byID = Dictionary(uniqueKeysWithValues: models.map { ($0.id, $0) })
        #expect(models.last?.id == "nomic-embed-text")
        #expect(byID["Qwen4-35B-A3B-oQ6e-mtp"]?.contextSize == 524_288)
        #expect(byID["Qwen4-35B-A3B-oQ6e-mtp"]?.hasReportedContextSize == true)
        #expect(byID["llama3.2:latest"]?.contextSize == ProviderCatalog.defaultOpenAICompatibleContextSize)
        #expect(byID["llama3.2:latest"]?.hasReportedContextSize == false)
        #expect(byID["deepseek/deepseek-r1"]?.contextSize == 131_072)
        // n_ctx_train is training max, not runtime loaded window, so it must NOT be trusted.
        #expect(byID["local-gguf"]?.hasReportedContextSize == false)
        #expect(StubProvider.requests(id).first?.headers["Authorization"] == nil)

        // Together AI bare-array `/v1/models`
        let bareArray = """
        [{"id":"meta-llama/Llama-3.3-70B-Instruct-Turbo","context_length":131072}]
        """
        let (session2, _) = StubProvider.session([.init(body: bareArray, contentType: "application/json")])
        let togetherModels = try await ProviderCatalog.models(.openAICompatible, key: "tok", baseURL: Self.localURL, session: session2)
        #expect(togetherModels.first?.id == "meta-llama/Llama-3.3-70B-Instruct-Turbo")
        #expect(togetherModels.first?.contextSize == 131_072)

        // llama-server overflow & LM Studio string error mapping
        let overflow = ProviderHTTP.APIError(
            status: 400,
            body: Data("{\"error\":{\"code\":400,\"type\":\"exceed_context_size_error\",\"message\":\"request exceeds the available context size\"}}".utf8),
        )
        #expect(ProviderHTTP.failure(.openAICompatible, overflow) == .tooMuchContext)

        let lmStudioErr = ProviderHTTP.APIError(
            status: 400,
            body: Data("{\"error\":\"The prompt exceeds context length\"}".utf8),
        )
        #expect(ProviderHTTP.failure(.openAICompatible, lmStudioErr) == .tooMuchContext)

        let noLoadedModel = ProviderHTTP.APIError(
            status: 400,
            body: Data("{\"error\":\"No models loaded\"}".utf8),
        )
        #expect(ProviderHTTP.failure(.openAICompatible, noLoadedModel) == .modelUnavailable)
    }

    @Test("gives every OpenAI-compatible model full frontier passages retrieval without excerpt downgrades")
    func fullFrontierOpenAICompatibleProfile() {
        let small = ProviderModel(id: "llama-8b", displayName: "Llama 8B", contextSize: 32_768)
        let smallProfile = AskProfile.provider(for: small, kind: .openAICompatible)
        #expect(smallProfile.shape == .passages)
        #expect(smallProfile.usesSearchTool)
        #expect(smallProfile.excerptLimit == 60)
        #expect(smallProfile.recencyPassages == 40)
        #expect(smallProfile.passageCeiling == 20_000)
        #expect(smallProfile.responseTokens == 8_000)

        let large = ProviderModel(id: "qwen4", displayName: "Qwen4", contextSize: 524_288)
        let largeProfile = AskProfile.provider(for: large, kind: .openAICompatible)
        #expect(largeProfile.shape == .passages)
        #expect(largeProfile.usesSearchTool)
        #expect(largeProfile.excerptLimit == 60)
        #expect(largeProfile.passageCeiling == 20_000)

        let openAI = ProviderModel(id: "gpt-6.2-sol", displayName: "GPT-6.2 Sol", contextSize: 1_050_000)
        #expect(AskProfile.provider(for: openAI, kind: .openAI).shape == .everythingRead)
    }

    private final class UsageCapture: @unchecked Sendable {
        private let lock = NSLock()
        private var latest: [String: String]?
        var last: [String: String]? { lock.withLock { latest } }
        func record(_ usage: [String: String]) { lock.withLock { latest = usage } }
    }

    private final class OneCallTool: AskTool, @unchecked Sendable {
        let name = "searchBook"
        let toolDescription = "Search the book."
        let callLimit = 1
        private let lock = NSLock()
        private var queries: [String] = []
        var asked: [String] { lock.withLock { queries } }
        var parametersJSONSchema: String? { BookSearchTool.parametersJSONSchema }
        func call(query: String) async -> String {
            lock.withLock { queries.append(query) }
            return "[9] (Section 3) The rabbit hurried by."
        }
    }
}
