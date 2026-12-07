import Foundation
import IssaCore

/// The OpenAI Chat Completions API (`POST /v1/chat/completions`), streamed,
/// with the book's search tool — for any OpenAI-compatible server (Ollama,
/// LM Studio, llama.cpp / llama-server, oMLX, mlx_lm.server, vLLM, LiteLLM,
/// OpenRouter, DeepSeek, Groq, Together, Gemini compatibility, etc.).
///
/// Designed for broad cross-server compatibility without server-specific
/// branches:
/// - **Always uses `"role": "system"`** (never `"developer"`).
/// - **Omits non-universal parameters by default**: no `temperature`, `top_p`,
///   `strict`, `parallel_tool_calls`, or `store`; `reasoning_effort` is omitted
///   unless the reader explicitly chooses a Thinking level (and automatically
///   dropped on 400/422 rejection).
/// - **Never leaks reasoning into the answer**: ignores `reasoning_content` /
///   `reasoning` fields in visible output and strips any `<think>…</think>` or
///   implicit-open `… </think>` reasoning prefix inside `delta.content`, while
///   echoing required reasoning / thought-signature metadata across in-loop
///   tool calls (DeepSeek thinking mode, Gemini thought signatures).
/// - **Dynamic headroom & safe tool loop**: only sends `max_tokens` when the
///   server reports its context window (trimmed to remaining room), re-checks
///   remaining room before every tool call, and keeps `tools` defined once
///   tool history exists in `messages`.
/// - **Passive silent-truncation guard**: if a server reports fewer
///   `prompt_tokens` than a strict lower bound of the text we sent (e.g.
///   Ollama / LM Studio on a 4K–16K default silently dropping the prompt),
///   discards the answer and fails cleanly with `.tooMuchContext`.
enum ChatCompletionsWire {
    /// Conservative real-token estimate for `instructions` + `messages` used for
    /// dynamic `max_tokens`, per-call tool headroom gating, and fallback
    /// follow-up accounting.
    static func estimatedTokens(
        instructions: String, messages: [[String: Any]], tokenScale: Double,
    ) -> Int {
        var total = AskPromptBuilder.conservativeTokens(instructions)
        for message in messages {
            if let content = message["content"] as? String, !content.isEmpty {
                total += AskPromptBuilder.conservativeTokens(content)
            }
        }
        return Int((Double(total) * tokenScale).rounded(.up)) + messages.count * 12 + 64
    }

    /// Strict lower bound on real prompt tokens across modern BPE tokenizers
    /// (English prose ~3.8–4.4 chars/token → floor at 4.8; CJK ~0.55–1.0
    /// tokens/char → floor at 0.45) so healthy servers never false-positive
    /// on any script while silent prompt truncation is caught reliably.
    static func minimumExpectedPromptTokens(instructions: String, messages: [[String: Any]]) -> Int {
        func lowerBound(_ text: String) -> Int {
            var dense = 0
            var other = 0
            for scalar in text.unicodeScalars {
                if isDenseScript(scalar) { dense += 1 } else { other += 1 }
            }
            return Int((Double(dense) * 0.45 + Double(other) / 4.8).rounded(.down))
        }
        var total = lowerBound(instructions)
        for message in messages {
            if let content = message["content"] as? String, !content.isEmpty {
                total += lowerBound(content)
            }
        }
        return total
    }

    private static func isDenseScript(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isIdeographic { return true }
        switch scalar.value {
        case 0x3040...0x30FF,  // hiragana and katakana
             0x31F0...0x31FF,  // katakana extensions
             0xFF66...0xFF9F,  // half-width katakana
             0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF:  // Hangul
            return true
        default:
            return false
        }
    }

    /// Strips any inline chain-of-thought prefix from the accumulated raw text:
    /// handles both `<think>…</think>answer` and templates that inject `<think>`
    /// in the prompt so output arrives as `reasoning…</think>answer`.
    static func visibleContent(from raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        if let close = raw.range(of: "</think>", options: [.caseInsensitive, .backwards]) {
            let after = raw[close.upperBound...].drop { $0.isWhitespace }
            return String(after)
        }
        let trimmed = raw.drop { $0.isWhitespace }
        let lowered = trimmed.lowercased()
        if lowered.hasPrefix("<think>") || "<think>".hasPrefix(lowered) {
            return ""
        }
        return raw
    }

    private static func hasThinkClose(_ raw: String) -> Bool {
        raw.range(of: "</think>", options: .caseInsensitive) != nil
    }

    private static func hasImplicitThinkClose(_ raw: String) -> Bool {
        guard hasThinkClose(raw) else { return false }
        let trimmed = raw.drop { $0.isWhitespace }
        return !trimmed.lowercased().hasPrefix("<think>")
    }

    /// Whether `messages` already contains any tool-call or tool-result history.
    /// Strict servers (vLLM, Mistral, OpenRouter) reject HTTP 400 if `tools` is
    /// omitted while tool history is present in `messages`.
    private static func hasToolHistory(_ messages: [[String: Any]]) -> Bool {
        messages.contains { msg in
            (msg["role"] as? String) == "tool" || msg["tool_calls"] != nil
        }
    }

    static func body(
        model: ProviderModel,
        instructions: String,
        messages: [[String: Any]],
        tools: [any AskTool],
        maxTokens: Int?,
        reasoningEffort: String? = nil,
        includeTools: Bool = true,
        includeUsage: Bool = true,
    ) throws -> Data {
        var body: [String: Any] = [
            "model": model.id,
            "messages": [["role": "system", "content": instructions]] + messages,
            "stream": true,
        ]
        if let maxTokens {
            body["max_tokens"] = maxTokens
        }
        if let reasoningEffort, !reasoningEffort.isEmpty {
            body["reasoning_effort"] = reasoningEffort
        }
        if includeUsage {
            body["stream_options"] = ["include_usage": true]
        }
        if includeTools {
            let callable = tools.compactMap { tool -> [String: Any]? in
                guard let schema = tool.parametersJSONSchema,
                      let data = schema.data(using: .utf8),
                      let parsed = try? JSONSerialization.jsonObject(with: data)
                else { return nil }
                return [
                    "type": "function",
                    "function": [
                        "name": tool.name,
                        "description": tool.toolDescription,
                        "parameters": parsed,
                    ],
                ]
            }
            if !callable.isEmpty {
                body["tools"] = callable
            }
        }
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    static func run(
        model: ProviderModel,
        baseURL: URL,
        key: String,
        session: URLSession,
        instructions: String,
        prompt: String,
        tools: [any AskTool],
        options: AskGenerationOptions,
        tokenScale: Double = 1.25,
        holdsUntilThinkClose: Bool = false,
        onImplicitThinkClose: () -> Void = {},
        emit: (String) -> Void,
        usage report: ([String: String]) -> Void = { _ in },
    ) async throws {
        var messages = options.thread?.decoded ?? []
        messages.append(["role": "user", "content": prompt])
        let callable = tools.filter { $0.parametersJSONSchema != nil }
        let callLimit = callable.map(\.callLimit).max() ?? 0
        let toolResultTokens = Int((Double(BookSearchTool.providerSizing.tokens) * tokenScale).rounded(.up))
        var toolsAllowed = !callable.isEmpty
        var includeUsage = true
        var includeMaxTokens = true
        var reasoningEffort = options.reasoningEffort
        var retriedMinimal = false
        var calls = 0
        var turns = 0
        var lastReportedPromptTokens: Int?
        var expectImplicitThinkClose = holdsUntilThinkClose

        func searchResultFits(_ currentMessages: [[String: Any]]) -> Bool {
            guard model.hasReportedContextSize else { return true }
            let est = max(
                lastReportedPromptTokens ?? 0,
                estimatedTokens(instructions: instructions, messages: currentMessages, tokenScale: tokenScale),
            )
            return est + toolResultTokens + 1_536 <= model.contextSize
        }

        // The searches, one turn to answer in, plus up to three parameter-fallback retries.
        while turns < callLimit + 5 {
            turns += 1
            var rawContent = ""
            var lastEmitted = ""
            var turn = Turn()

            let promptEstimate = max(
                lastReportedPromptTokens ?? 0,
                estimatedTokens(instructions: instructions, messages: messages, tokenScale: tokenScale),
            )
            // Send `max_tokens` only when the server reports a fixed window,
            // trimmed to remaining room so strict servers never 400. When the
            // window is unreported, omit `max_tokens` so reasoning models are
            // not artificially cut off mid-thought.
            let requestedMaxTokens: Int?
            if includeMaxTokens, model.hasReportedContextSize {
                let remaining = model.contextSize - promptEstimate - 512
                requestedMaxTokens = max(512, min(options.maximumResponseTokens, remaining))
            } else {
                requestedMaxTokens = nil
            }

            // Offer tools on a fresh turn only when a search result actually fits
            // in a reported window; once tool history is already in `messages`,
            // keep `tools` defined so strict servers never 400 and reply with
            // `BookSearchTool.exhausted` if a later call wouldn't fit.
            let sendTools = toolsAllowed && (hasToolHistory(messages) || (calls < callLimit && searchResultFits(messages)))

            // On unknown-context servers, withhold live streaming on the first
            // turn until the final `usage` confirms the prompt wasn't silently
            // truncated — preventing an uninstructed answer from flashing live.
            let bufferUntilUsage = !model.hasReportedContextSize && lastReportedPromptTokens == nil

            do {
                let body = try Self.body(
                    model: model,
                    instructions: instructions,
                    messages: messages,
                    tools: callable,
                    maxTokens: requestedMaxTokens,
                    reasoningEffort: reasoningEffort,
                    includeTools: sendTools,
                    includeUsage: includeUsage,
                )
                let request = ProviderHTTP.request(
                    root: baseURL, kind: .openAICompatible, path: "chat/completions",
                    key: key, method: "POST", body: body,
                )
                try await ProviderStream.events(.openAICompatible, request: request, session: session) { event in
                    if let delta = turn.apply(event), !delta.isEmpty {
                        rawContent += delta
                        if !bufferUntilUsage, !(expectImplicitThinkClose && !hasThinkClose(rawContent)) {
                            let visible = visibleContent(from: rawContent)
                            if visible != lastEmitted {
                                lastEmitted = visible
                                emit(visible)
                            }
                        }
                    }
                }
            } catch let ProviderStreamError.http(error) {
                let isRejection = error.status == 400 || error.status == 422
                let mentionsTools = error.lowered.contains("tool") || error.lowered.contains("function")
                let isNoToolEndpoint = error.status == 404 && mentionsTools
                let isOverflow = ProviderHTTP.isContextOverflow(
                    code: error.code, type: error.type, message: error.message,
                )
                if rawContent.isEmpty, !isOverflow {
                    if toolsAllowed, sendTools, !hasToolHistory(messages),
                       (isRejection || isNoToolEndpoint), mentionsTools {
                        toolsAllowed = false
                        continue
                    }
                    if isRejection {
                        if reasoningEffort != nil,
                           error.lowered.contains("reasoning") || error.lowered.contains("think") {
                            reasoningEffort = nil
                            continue
                        }
                        if includeMaxTokens, requestedMaxTokens != nil,
                           error.lowered.contains("max_tokens") || error.lowered.contains("max_completion_tokens") {
                            includeMaxTokens = false
                            continue
                        }
                        if includeUsage, error.lowered.contains("stream_options") {
                            includeUsage = false
                            continue
                        }
                        if !retriedMinimal, sendTools || includeUsage || requestedMaxTokens != nil || reasoningEffort != nil {
                            retriedMinimal = true
                            if !hasToolHistory(messages) { toolsAllowed = false }
                            includeUsage = false
                            includeMaxTokens = false
                            reasoningEffort = nil
                            continue
                        }
                    }
                }
                throw ProviderHTTP.failure(.openAICompatible, error)
            }

            if let streamError = turn.streamError {
                throw ProviderHTTP.failure(.openAICompatible, streamError)
            }

            if let usage = turn.usage {
                IssaLog.debug(
                    "ask provider usage",
                    usage.merging(["provider": ProviderKind.openAICompatible.rawValue]) { a, _ in a },
                )
                report(usage)
            }

            // Passive silent-truncation guard: if the server reports fewer
            // prompt tokens than our strict lower bound (e.g. Ollama / LM Studio
            // silently dropping the prompt on a small default window), discard
            // the answer and fail cleanly. Ignore zero reports and sharp drops
            // from cache-delta servers after Turn 1 already passed.
            if let reportedInput = turn.usage?["input_tokens"].flatMap(Int.init), reportedInput > 0 {
                let priorInput = lastReportedPromptTokens
                lastReportedPromptTokens = max(priorInput ?? 0, reportedInput)
                let sentFloor = minimumExpectedPromptTokens(instructions: instructions, messages: messages)
                let isPlausibleFullPrompt = priorInput.map { reportedInput >= $0 } ?? true
                if isPlausibleFullPrompt, sentFloor >= 2_500, reportedInput < sentFloor {
                    IssaLog.warning("ask server truncated prompt", [
                        "sentFloor": String(sentFloor),
                        "reportedInput": String(reportedInput),
                    ])
                    options.thread?.markFull()
                    throw AskFailure.tooMuchContext
                }
            }

            if hasImplicitThinkClose(rawContent) {
                expectImplicitThinkClose = true
                onImplicitThinkClose()
            }

            let toolCalls = turn.completedToolCalls(turnNumber: turns)
            if !toolCalls.isEmpty {
                let wireCalls: [[String: Any]] = toolCalls.map { call in
                    var item: [String: Any] = [
                        "id": call.id,
                        "type": "function",
                        "function": [
                            "name": call.name,
                            "arguments": call.arguments,
                        ],
                    ]
                    if let extra = call.extraContent {
                        item["extra_content"] = extra
                    }
                    return item
                }
                // Empty string rather than null avoids Jinja template errors on
                // local chat-completions servers. Echo reasoning / thought-signature
                // fields within the active tool loop so DeepSeek and Gemini accept
                // the next turn.
                var assistantTurn: [String: Any] = [
                    "role": "assistant",
                    "content": "",
                    "tool_calls": wireCalls,
                ]
                if !turn.reasoningContent.isEmpty {
                    assistantTurn["reasoning_content"] = turn.reasoningContent
                }
                if !turn.reasoningDetails.isEmpty {
                    assistantTurn["reasoning_details"] = turn.reasoningDetails
                }
                messages.append(assistantTurn)
                for call in toolCalls {
                    let output: String
                    if calls < callLimit, searchResultFits(messages) {
                        calls += 1
                        output = await callable.first { $0.name == call.name }?.call(query: call.query)
                            ?? BookSearchTool.exhausted
                    } else {
                        output = BookSearchTool.exhausted
                    }
                    messages.append([
                        "role": "tool",
                        "tool_call_id": call.id,
                        "content": output,
                    ])
                }
                if !lastEmitted.isEmpty { emit("") }
                continue
            }

            if turn.finishReason == "content_filter" {
                throw AskFailure.declined
            }
            if turn.finishReason == "length" {
                let reportedOutput = turn.usage?["output_tokens"].flatMap(Int.init)
                if let reportedOutput, let cap = requestedMaxTokens, reportedOutput < cap / 2 {
                    // Server stopped early for length well below `max_tokens`:
                    // context window ran out mid-generation (e.g. llama-server).
                    options.thread?.markFull()
                    throw AskFailure.tooMuchContext
                }
                throw AskFailure.other(AskFailure.couldNotAnswer)
            }
            if turn.finishReason == nil, !turn.sawDone {
                throw AskFailure.providerUnreachable
            }

            let text = visibleContent(from: rawContent)
            if text != lastEmitted {
                lastEmitted = text
                emit(text)
            }

            if let thread = options.thread {
                // Strip ephemeral reasoning fields from saved history so
                // follow-ups only replay visible prose and tool exchanges.
                let sanitized = messages.map { message -> [String: Any] in
                    var copy = message
                    copy.removeValue(forKey: "reasoning_content")
                    copy.removeValue(forKey: "reasoning_details")
                    return copy
                }
                let finalMessages = sanitized + [["role": "assistant", "content": text]]
                let updated = try JSONSerialization.data(
                    withJSONObject: finalMessages,
                    options: [.sortedKeys],
                )
                // Only count visible assistant tokens that will actually be
                // replayed (never stripped reasoning tokens); fall back to our
                // scaled estimate when the server omits `usage`.
                let visibleOut = Int((Double(AskPromptBuilder.conservativeTokens(text)) * tokenScale).rounded(.up))
                let totalTokens: Int
                if let inp = turn.usage?["input_tokens"].flatMap(Int.init), inp > 0 {
                    if let out = turn.usage?["output_tokens"].flatMap(Int.init),
                       let reasoning = turn.usage?["reasoning_tokens"].flatMap(Int.init) {
                        totalTokens = inp + max(0, out - reasoning)
                    } else {
                        totalTokens = inp + visibleOut
                    }
                } else {
                    totalTokens = estimatedTokens(
                        instructions: instructions, messages: finalMessages, tokenScale: tokenScale,
                    )
                }
                thread.propose(updated, totalTokens: totalTokens)
            }
            return
        }
        throw AskFailure.other(AskFailure.couldNotAnswer)
    }

    // MARK: - Streaming state

    struct Turn {
        struct ToolCall {
            var id: String
            var name: String
            var arguments: String
            var extraContent: [String: Any]?

            var query: String {
                guard let data = arguments.data(using: .utf8),
                      let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                else { return "" }
                return parsed["query"] as? String ?? ""
            }
        }

        private struct PartialToolCall {
            var id: String = ""
            var name: String = ""
            var arguments: String = ""
            var extraContent: [String: Any]?
        }

        private var partialToolCalls: [Int: PartialToolCall] = [:]
        private var activeSlotWithoutIndex: Int = 0
        private(set) var finishReason: String?
        private(set) var sawDone = false
        private(set) var usage: [String: String]?
        private(set) var streamError: ProviderHTTP.APIError?
        private(set) var reasoningContent = ""
        private(set) var reasoningDetails: [[String: Any]] = []

        func completedToolCalls(turnNumber: Int) -> [ToolCall] {
            partialToolCalls.keys.sorted().compactMap { index -> ToolCall? in
                guard let call = partialToolCalls[index], !call.name.isEmpty else { return nil }
                let id = call.id.isEmpty ? "call_\(turnNumber)_\(index)" : call.id
                return ToolCall(
                    id: id,
                    name: call.name,
                    arguments: call.arguments,
                    extraContent: call.extraContent,
                )
            }
        }

        mutating func apply(_ event: ServerSentEvent) -> String? {
            let trimmed = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "[DONE]" {
                sawDone = true
                return nil
            }
            guard let json = event.json else { return nil }

            if let errorDict = json["error"] as? [String: Any] {
                let intCode = errorDict["code"] as? Int
                let status = (errorDict["status"] as? Int)
                    ?? intCode.flatMap { (400..<600).contains($0) ? $0 : nil }
                    ?? 500
                let code: String?
                if let s = errorDict["code"] as? String {
                    code = s
                } else if let n = intCode {
                    code = String(n)
                } else {
                    code = nil
                }
                streamError = ProviderHTTP.APIError(
                    status: status,
                    type: errorDict["type"] as? String,
                    code: code,
                    param: errorDict["param"] as? String,
                    message: errorDict["message"] as? String,
                )
                return nil
            }
            if let errorText = json["error"] as? String {
                streamError = ProviderHTTP.APIError(status: 500, message: errorText)
                return nil
            }

            if let reported = json["usage"] as? [String: Any] {
                readUsage(reported)
            }

            guard let choices = json["choices"] as? [[String: Any]], let first = choices.first else {
                return nil
            }
            if let reason = first["finish_reason"] as? String, !reason.isEmpty {
                finishReason = reason
            }

            // Streaming responses carry `delta`; tolerate a non-streaming `message`
            // fallback if a server ever emits one in SSE.
            let delta = (first["delta"] as? [String: Any]) ?? (first["message"] as? [String: Any])
            guard let delta else { return nil }

            // Capture reasoning metadata strictly for in-loop tool-call echo
            // (never emitted as visible answer prose).
            if let rc = delta["reasoning_content"] as? String, !rc.isEmpty {
                reasoningContent += rc
            }
            if let details = delta["reasoning_details"] as? [[String: Any]] {
                for detail in details {
                    if let text = detail["text"] as? String,
                       let last = reasoningDetails.last,
                       last["type"] as? String == detail["type"] as? String,
                       last["index"] as? Int == detail["index"] as? Int,
                       let existingText = last["text"] as? String {
                        var merged = last
                        merged["text"] = existingText + text
                        reasoningDetails[reasoningDetails.count - 1] = merged
                    } else {
                        reasoningDetails.append(detail)
                    }
                }
            }

            if let toolCallDeltas = delta["tool_calls"] as? [[String: Any]] {
                for (offset, item) in toolCallDeltas.enumerated() {
                    let index: Int
                    if let explicit = item["index"] as? Int {
                        index = explicit
                    } else if let id = item["id"] as? String, !id.isEmpty {
                        if let existing = partialToolCalls.first(where: { $0.value.id == id })?.key {
                            index = existing
                        } else {
                            let next = partialToolCalls.keys.max().map { $0 + 1 } ?? offset
                            activeSlotWithoutIndex = next
                            index = next
                        }
                    } else {
                        index = toolCallDeltas.count > 1 ? offset : activeSlotWithoutIndex
                    }

                    var entry = partialToolCalls[index, default: PartialToolCall()]
                    if let id = item["id"] as? String, !id.isEmpty {
                        entry.id = id
                    }
                    if let extra = item["extra_content"] as? [String: Any] {
                        entry.extraContent = extra
                    }
                    if let fn = item["function"] as? [String: Any] {
                        if let name = fn["name"] as? String, !name.isEmpty {
                            if entry.name.isEmpty {
                                entry.name = name
                            } else if entry.name != name {
                                entry.name += name
                            }
                        }
                        if let args = fn["arguments"] as? String {
                            entry.arguments += args
                        } else if let dictArgs = fn["arguments"] as? [String: Any],
                                  let data = try? JSONSerialization.data(withJSONObject: dictArgs, options: [.sortedKeys]),
                                  let encoded = String(data: data, encoding: .utf8) {
                            entry.arguments = encoded
                        }
                    }
                    partialToolCalls[index] = entry
                }
            }

            // Explicitly return ONLY `content` — never `reasoning_content` or `reasoning`.
            if let piece = delta["content"] as? String, !piece.isEmpty {
                return piece
            }
            return nil
        }

        private mutating func readUsage(_ reported: [String: Any]) {
            var counts = usage ?? [:]
            if let value = reported["prompt_tokens"] as? Int {
                counts["input_tokens"] = String(value)
            } else if let value = reported["input_tokens"] as? Int {
                counts["input_tokens"] = String(value)
            }
            if let value = reported["completion_tokens"] as? Int {
                counts["output_tokens"] = String(value)
            } else if let value = reported["output_tokens"] as? Int {
                counts["output_tokens"] = String(value)
            }
            if let details = reported["prompt_tokens_details"] as? [String: Any],
               let cached = details["cached_tokens"] as? Int {
                counts["cached_tokens"] = String(cached)
            }
            if let details = reported["completion_tokens_details"] as? [String: Any],
               let reasoning = details["reasoning_tokens"] as? Int {
                counts["reasoning_tokens"] = String(reasoning)
            }
            if !counts.isEmpty { usage = counts }
        }
    }
}
