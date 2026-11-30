import Foundation
import TableForgeCore

public struct URLSessionAgentTransport: AgentChatTransport, Sendable {
    public init() {}

    static func shouldOmitTemperatureProactively(model: String) -> Bool {
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let bare = lower.split(separator: "/").last.map(String.init) ?? lower
        return lower == "copilot/auto"
            || bare == "auto"
            || bare.hasPrefix("o1")
            || bare.hasPrefix("o3")
            || bare.hasPrefix("o4")
            || bare.hasPrefix("gpt-5")
    }

    public func complete(
        request: AgentChatRequest,
        profile: AIModelProfile,
        apiKey: String?
    ) async throws -> AgentChatChoice {
        try await completeWithTemperatureFallback(request: request, profile: profile, apiKey: apiKey, streaming: false, onTextDelta: nil)
    }

    public func completeStreaming(
        request: AgentChatRequest,
        profile: AIModelProfile,
        apiKey: String?,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> AgentChatChoice {
        let streamRequest = AgentChatRequest(
            model: request.model,
            messages: request.messages,
            tools: request.tools,
            temperature: request.temperature,
            stream: true
        )
        return try await completeWithTemperatureFallback(
            request: streamRequest,
            profile: profile,
            apiKey: apiKey,
            streaming: true,
            onTextDelta: onTextDelta
        )
    }

    private func completeWithTemperatureFallback(
        request: AgentChatRequest,
        profile: AIModelProfile,
        apiKey: String?,
        streaming: Bool,
        onTextDelta: (@Sendable (String) async -> Void)?
    ) async throws -> AgentChatChoice {
        let initialRequest: AgentChatRequest
        if request.temperature != nil && Self.shouldOmitTemperatureProactively(model: request.model) {
            initialRequest = AgentChatRequest(
                model: request.model,
                messages: request.messages,
                tools: request.tools,
                temperature: nil,
                stream: request.stream
            )
        } else {
            initialRequest = request
        }

        do {
            return try await performComplete(request: initialRequest, profile: profile, apiKey: apiKey, streaming: streaming, onTextDelta: onTextDelta)
        } catch AIServiceError.httpError(let statusCode, let body)
            where initialRequest.temperature != nil
                && (statusCode == 400 || statusCode == 422)
                && body.lowercased().contains("temperature") {
            let fallbackRequest = AgentChatRequest(
                model: initialRequest.model,
                messages: initialRequest.messages,
                tools: initialRequest.tools,
                temperature: nil,
                stream: initialRequest.stream
            )
            return try await performComplete(request: fallbackRequest, profile: profile, apiKey: apiKey, streaming: streaming, onTextDelta: onTextDelta)
        }
    }

    private func performComplete(
        request: AgentChatRequest,
        profile: AIModelProfile,
        apiKey: String?,
        streaming: Bool,
        onTextDelta: (@Sendable (String) async -> Void)?
    ) async throws -> AgentChatChoice {
        guard let url = AIEndpointHelper.normalizeCompletionURL(profile.endpointURL, protocolKind: profile.protocolKind) else {
            throw AIServiceError.invalidEndpoint
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 90
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")

        switch profile.protocolKind {
        case .openAIChatCompletions:
            if let apiKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty {
                urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
            for (k, v) in profile.customHeaders where !k.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                urlRequest.setValue(v, forHTTPHeaderField: k)
            }
            urlRequest.httpBody = try JSONEncoder().encode(request)

            if streaming {
                return try await performOpenAIStreaming(urlRequest: urlRequest, onTextDelta: onTextDelta)
            }

            let (data, response) = try await URLSession.shared.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else {
                throw AIServiceError.invalidResponse
            }
            guard (200...299).contains(http.statusCode) else {
                let errBody = String(data: data, encoding: .utf8) ?? ""
                throw AIServiceError.httpError(statusCode: http.statusCode, body: errBody)
            }
            return try Self.decodeOpenAIChoice(from: data)

        case .anthropicMessages:
            if let apiKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty {
                urlRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            }
            urlRequest.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            for (k, v) in profile.customHeaders where !k.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                urlRequest.setValue(v, forHTTPHeaderField: k)
            }
            urlRequest.httpBody = try Self.encodeAnthropicRequest(from: request)

            if streaming {
                return try await performAnthropicStreaming(urlRequest: urlRequest, onTextDelta: onTextDelta)
            }

            let (data, response) = try await URLSession.shared.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else {
                throw AIServiceError.invalidResponse
            }
            guard (200...299).contains(http.statusCode) else {
                let errBody = String(data: data, encoding: .utf8) ?? ""
                throw AIServiceError.httpError(statusCode: http.statusCode, body: errBody)
            }
            return try Self.decodeAnthropicChoice(from: data)
        }
    }

    private func performOpenAIStreaming(
        urlRequest: URLRequest,
        onTextDelta: (@Sendable (String) async -> Void)?
    ) async throws -> AgentChatChoice {
        let (bytes, response) = try await URLSession.shared.bytes(for: urlRequest)
        guard let http = response as? HTTPURLResponse else {
            throw AIServiceError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            var errData = Data()
            for try await b in bytes { errData.append(b) }
            let errBody = String(data: errData, encoding: .utf8) ?? ""
            throw AIServiceError.httpError(statusCode: http.statusCode, body: errBody)
        }

        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if !contentType.contains("text/event-stream") && contentType.contains("json") {
            var jsonData = Data()
            for try await b in bytes { jsonData.append(b) }
            let choice = try Self.decodeOpenAIChoice(from: jsonData)
            if let text = choice.content, !text.isEmpty {
                await onTextDelta?(text)
            }
            return choice
        }

        var accumulatedText = ""
        var toolAccByIndex: [Int: (id: String, name: String, args: String)] = [:]

        for try await rawLine in bytes.lines {
            try Task.checkCancellation()
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("data:") else { continue }
            let payloadStr = line.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
            if payloadStr == "[DONE]" { break }
            guard let data = payloadStr.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = root["choices"] as? [[String: Any]],
                  let first = choices.first else {
                continue
            }
            if let delta = first["delta"] as? [String: Any] {
                if let textChunk = delta["content"] as? String, !textChunk.isEmpty {
                    accumulatedText.append(textChunk)
                    await onTextDelta?(textChunk)
                }
                if let toolCalls = delta["tool_calls"] as? [[String: Any]] {
                    for tc in toolCalls {
                        let idx = (tc["index"] as? Int) ?? 0
                        var entry = toolAccByIndex[idx] ?? (id: UUID().uuidString, name: "", args: "")
                        if let id = tc["id"] as? String, !id.isEmpty {
                            entry.id = id
                        }
                        if let fn = tc["function"] as? [String: Any] {
                            if let name = fn["name"] as? String, !name.isEmpty {
                                entry.name = name
                            }
                            if let argPart = fn["arguments"] as? String {
                                entry.args.append(argPart)
                            }
                        }
                        toolAccByIndex[idx] = entry
                    }
                }
            }
        }

        let resolvedCalls: [AgentWireToolCall] = toolAccByIndex.keys.sorted().compactMap { idx in
            guard let entry = toolAccByIndex[idx], !entry.name.isEmpty else { return nil }
            return AgentWireToolCall(
                id: entry.id,
                type: "function",
                function: AgentWireToolCall.FunctionCall(
                    name: entry.name,
                    arguments: entry.args.isEmpty ? "{}" : entry.args
                )
            )
        }

        return AgentChatChoice(
            content: accumulatedText.isEmpty ? nil : accumulatedText,
            toolCalls: resolvedCalls
        )
    }

    private func performAnthropicStreaming(
        urlRequest: URLRequest,
        onTextDelta: (@Sendable (String) async -> Void)?
    ) async throws -> AgentChatChoice {
        let (bytes, response) = try await URLSession.shared.bytes(for: urlRequest)
        guard let http = response as? HTTPURLResponse else {
            throw AIServiceError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            var errData = Data()
            for try await b in bytes { errData.append(b) }
            let errBody = String(data: errData, encoding: .utf8) ?? ""
            throw AIServiceError.httpError(statusCode: http.statusCode, body: errBody)
        }

        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if !contentType.contains("text/event-stream") && contentType.contains("json") {
            var jsonData = Data()
            for try await b in bytes { jsonData.append(b) }
            let choice = try Self.decodeAnthropicChoice(from: jsonData)
            if let text = choice.content, !text.isEmpty {
                await onTextDelta?(text)
            }
            return choice
        }

        var accumulatedText = ""
        var toolAccByIndex: [Int: (id: String, name: String, args: String)] = [:]

        for try await rawLine in bytes.lines {
            try Task.checkCancellation()
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("data:") else { continue }
            let payloadStr = line.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let data = payloadStr.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let eventType = root["type"] as? String else {
                continue
            }

            if eventType == "content_block_start",
               let idx = root["index"] as? Int,
               let block = root["content_block"] as? [String: Any],
               (block["type"] as? String) == "tool_use",
               let id = block["id"] as? String,
               let name = block["name"] as? String {
                toolAccByIndex[idx] = (id: id, name: name, args: "")
            } else if eventType == "content_block_delta",
                      let idx = root["index"] as? Int,
                      let delta = root["delta"] as? [String: Any],
                      let deltaType = delta["type"] as? String {
                if deltaType == "text_delta", let chunk = delta["text"] as? String, !chunk.isEmpty {
                    accumulatedText.append(chunk)
                    await onTextDelta?(chunk)
                } else if deltaType == "input_json_delta", let partial = delta["partial_json"] as? String {
                    if var entry = toolAccByIndex[idx] {
                        entry.args.append(partial)
                        toolAccByIndex[idx] = entry
                    }
                }
            }
        }

        let resolvedCalls: [AgentWireToolCall] = toolAccByIndex.keys.sorted().compactMap { idx in
            guard let entry = toolAccByIndex[idx], !entry.name.isEmpty else { return nil }
            return AgentWireToolCall(
                id: entry.id,
                type: "function",
                function: AgentWireToolCall.FunctionCall(
                    name: entry.name,
                    arguments: entry.args.isEmpty ? "{}" : entry.args
                )
            )
        }

        return AgentChatChoice(
            content: accumulatedText.isEmpty ? nil : accumulatedText,
            toolCalls: resolvedCalls
        )
    }

    // MARK: - Protocol Codecs

    static func decodeOpenAIChoice(from data: Data) throws -> AgentChatChoice {
        let decoded = try JSONDecoder().decode(WireChatCompletionResponse.self, from: data)
        guard let message = decoded.choices.first?.message else {
            throw AIServiceError.invalidResponse
        }
        let toolCalls = (message.toolCalls ?? []).map { tc in
            AgentWireToolCall(
                id: tc.id ?? UUID().uuidString,
                type: tc.type ?? "function",
                function: AgentWireToolCall.FunctionCall(
                    name: tc.function.name,
                    arguments: tc.function.arguments ?? "{}"
                )
            )
        }
        return AgentChatChoice(content: message.content, toolCalls: toolCalls)
    }

    static func encodeAnthropicRequest(from request: AgentChatRequest) throws -> Data {
        let systemPrompts = request.messages
            .filter { $0.role == "system" }
            .compactMap(\.content)
            .joined(separator: "\n\n")

        var anthropicMessages: [[String: Any]] = []
        var pendingToolResults: [[String: Any]] = []

        func flushPendingToolResults() {
            guard !pendingToolResults.isEmpty else { return }
            anthropicMessages.append([
                "role": "user",
                "content": pendingToolResults
            ])
            pendingToolResults.removeAll()
        }

        for msg in request.messages where msg.role != "system" {
            if msg.role == "tool" {
                pendingToolResults.append([
                    "type": "tool_result",
                    "tool_use_id": msg.toolCallId ?? "",
                    "content": msg.content ?? ""
                ])
                continue
            }

            flushPendingToolResults()

            if msg.role == "assistant", let calls = msg.toolCalls, !calls.isEmpty {
                var blocks: [[String: Any]] = []
                if let text = msg.content, !text.isEmpty {
                    blocks.append(["type": "text", "text": text])
                }
                for call in calls {
                    let inputDict: [String: Any] = {
                        if let d = call.function.arguments.data(using: .utf8),
                           let parsed = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                            return parsed
                        }
                        return [:]
                    }()
                    blocks.append([
                        "type": "tool_use",
                        "id": call.id,
                        "name": call.function.name,
                        "input": inputDict
                    ])
                }
                anthropicMessages.append([
                    "role": "assistant",
                    "content": blocks
                ])
            } else {
                anthropicMessages.append([
                    "role": msg.role == "assistant" ? "assistant" : "user",
                    "content": msg.content ?? ""
                ])
            }
        }
        flushPendingToolResults()

        var payload: [String: Any] = [
            "model": request.model,
            "max_tokens": 4096,
            "messages": anthropicMessages
        ]
        if let temp = request.temperature {
            payload["temperature"] = temp
        }
        if let stream = request.stream {
            payload["stream"] = stream
        }
        if !systemPrompts.isEmpty {
            payload["system"] = systemPrompts
        }
        if let tools = request.tools, !tools.isEmpty {
            payload["tools"] = tools.map { tool in
                var props: [String: Any] = [:]
                for (k, prop) in tool.function.parameters.properties {
                    props[k] = ["type": prop.type, "description": prop.description]
                }
                return [
                    "name": tool.function.name,
                    "description": tool.function.description,
                    "input_schema": [
                        "type": "object",
                        "properties": props,
                        "required": tool.function.parameters.required
                    ]
                ]
            }
        }
        return try JSONSerialization.data(withJSONObject: payload)
    }

    static func decodeAnthropicChoice(from data: Data) throws -> AgentChatChoice {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let blocks = root["content"] as? [[String: Any]] else {
            throw AIServiceError.invalidResponse
        }
        var texts: [String] = []
        var calls: [AgentWireToolCall] = []
        for block in blocks {
            guard let type = block["type"] as? String else { continue }
            if type == "text", let t = block["text"] as? String {
                texts.append(t)
            } else if type == "tool_use",
                      let id = block["id"] as? String,
                      let name = block["name"] as? String {
                let inputObj = block["input"] ?? [:]
                let argsStr = (try? JSONSerialization.data(withJSONObject: inputObj))
                    .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                calls.append(
                    AgentWireToolCall(
                        id: id,
                        function: AgentWireToolCall.FunctionCall(name: name, arguments: argsStr)
                    )
                )
            }
        }
        let joinedText = texts.isEmpty ? nil : texts.joined(separator: "\n")
        return AgentChatChoice(content: joinedText, toolCalls: calls)
    }
}

public actor AgentRunner {
    private let transport: any AgentChatTransport

    public init(transport: any AgentChatTransport = URLSessionAgentTransport()) {
        self.transport = transport
    }

    public func run(
        prompt: String,
        history: [AgentConversationTurn] = [],
        context: AgentRuntimeContext,
        toolbox: DatabaseAgentToolbox,
        config: AIConfiguration,
        apiKey: String?,
        maxSteps: Int? = nil,
        onProgress: (@Sendable (AgentRunProgress) async -> Void)? = nil
    ) async throws -> AgentRunResult {
        try await run(
            prompt: prompt,
            history: history,
            context: context,
            toolbox: toolbox,
            profile: config.activeProfile,
            apiKey: apiKey,
            maxSteps: maxSteps,
            onProgress: onProgress
        )
    }

    public func run(
        prompt: String,
        history: [AgentConversationTurn] = [],
        context: AgentRuntimeContext,
        toolbox: DatabaseAgentToolbox,
        profile: AIModelProfile,
        apiKey: String?,
        maxSteps: Int? = nil,
        onProgress: (@Sendable (AgentRunProgress) async -> Void)? = nil
    ) async throws -> AgentRunResult {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else {
            throw AIServiceError.emptyPrompt
        }

        let effectiveSteps = max(1, min(maxSteps ?? profile.maxSteps, 20))
        var useNativeTools = profile.supportsNativeTools
        var messages: [AgentWireMessage] = [
            AgentWireMessage(role: "system", content: buildSystemPrompt(context: context, jsonFallback: !useNativeTools))
        ]
        for turn in history.suffix(8) {
            messages.append(AgentWireMessage(role: turn.role.rawValue, content: turn.content))
        }
        messages.append(AgentWireMessage(role: "user", content: trimmedPrompt))

        var recordedSteps: [AgentToolStep] = []
        var queryPreviews: [QueryResult] = []
        var proposals: [AgentMutationProposal] = []
        var lastSQL: String?

        for stepIdx in 0..<effectiveSteps {
            try Task.checkCancellation()

            let choice: AgentChatChoice
            do {
                let req = AgentChatRequest(
                    model: profile.model,
                    messages: messages,
                    tools: useNativeTools ? DatabaseAgentToolbox.toolDefinitions : nil,
                    temperature: profile.temperature
                )
                choice = try await transport.completeStreaming(
                    request: req,
                    profile: profile,
                    apiKey: apiKey,
                    onTextDelta: { delta in
                        await onProgress?(.tokenDelta(delta))
                    }
                )
            } catch AIServiceError.httpError(let code, let body) where useNativeTools && (code == 400 || code == 422) && body.lowercased().contains("tool") {
                // Model or endpoint does not support native `tools`; transparently retry in JSON-action mode.
                useNativeTools = false
                messages[0] = AgentWireMessage(role: "system", content: buildSystemPrompt(context: context, jsonFallback: true))
                let fallbackReq = AgentChatRequest(
                    model: profile.model,
                    messages: messages,
                    tools: nil,
                    temperature: profile.temperature
                )
                choice = try await transport.completeStreaming(
                    request: fallbackReq,
                    profile: profile,
                    apiKey: apiKey,
                    onTextDelta: { delta in
                        await onProgress?(.tokenDelta(delta))
                    }
                )
            }

            try Task.checkCancellation()

            var resolvedCalls = choice.toolCalls
            if resolvedCalls.isEmpty, let content = choice.content,
               let parsedCall = Self.parseJSONFallbackToolCall(from: content) {
                resolvedCalls = [parsedCall]
            }

            if resolvedCalls.isEmpty {
                let finalText = (choice.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let fallbackAnswer = finalText.isEmpty ? "Completed database inspection." : finalText
                let extracted = Self.extractFencedSQLIfPresent(fallbackAnswer) ?? lastSQL
                return AgentRunResult(
                    answer: fallbackAnswer,
                    toolSteps: recordedSteps,
                    extractedSQL: extracted,
                    queryPreviews: queryPreviews,
                    proposals: proposals
                )
            }

            if useNativeTools && !choice.toolCalls.isEmpty {
                messages.append(AgentWireMessage(role: "assistant", content: choice.content, toolCalls: resolvedCalls))
            } else {
                messages.append(AgentWireMessage(role: "assistant", content: choice.content ?? ""))
            }

            for call in resolvedCalls {
                try Task.checkCancellation()
                await onProgress?(.stepStarted(toolName: call.function.name, summary: call.function.arguments))
                let exec = await toolbox.execute(toolName: call.function.name, argumentsJSON: call.function.arguments)
                recordedSteps.append(exec.step)
                if let preview = exec.queryPreview {
                    queryPreviews.append(preview)
                }
                if let proposal = exec.proposal {
                    proposals.append(proposal)
                }
                if let sql = exec.executedSQLForReuse {
                    lastSQL = sql
                }
                await onProgress?(.stepCompleted(exec.step))

                if useNativeTools && !choice.toolCalls.isEmpty {
                    messages.append(
                        AgentWireMessage(
                            role: "tool",
                            content: exec.step.rawOutput,
                            toolCalls: nil,
                            toolCallId: call.id
                        )
                    )
                } else {
                    messages.append(
                        AgentWireMessage(
                            role: "user",
                            content: "Tool '\(call.function.name)' result:\n\(exec.step.rawOutput)\n\nContinue with another tool call JSON or provide your final answer in plain text/markdown."
                        )
                    )
                }
            }

            if stepIdx == effectiveSteps - 1 {
                // Reached step budget; ask model for final synthesis without tools.
                let synthReq = AgentChatRequest(
                    model: profile.model,
                    messages: messages,
                    tools: nil,
                    temperature: profile.temperature
                )
                if let synth = try? await transport.complete(request: synthReq, profile: profile, apiKey: apiKey),
                   let answer = synth.content?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !answer.isEmpty {
                    let extracted = Self.extractFencedSQLIfPresent(answer) ?? lastSQL
                    return AgentRunResult(
                        answer: answer,
                        toolSteps: recordedSteps,
                        extractedSQL: extracted,
                        queryPreviews: queryPreviews,
                        proposals: proposals
                    )
                }
            }
        }

        let summary = recordedSteps.last?.outputSummary ?? "Reached maximum step limit (\(effectiveSteps))."
        return AgentRunResult(
            answer: "Stopped after \(recordedSteps.count) tool step(s). Latest observation: \(summary)",
            toolSteps: recordedSteps,
            extractedSQL: lastSQL,
            queryPreviews: queryPreviews,
            proposals: proposals
        )
    }

    private func buildSystemPrompt(context: AgentRuntimeContext, jsonFallback: Bool) -> String {
        var lines: [String] = []
        lines.append("You are TableForge AI Database Agent, an expert DBA and SQL engineer inside a native macOS database IDE.")
        lines.append("Target SQL Dialect: \(context.dialectKind.displayName)")
        if !context.activeDatabases.isEmpty {
            lines.append("Mounted Databases: \(context.activeDatabases.joined(separator: ", "))")
        } else if let db = context.databaseName {
            lines.append("Active Database: \(db)")
        }
        lines.append("Execution Mode: \(context.mode.rawValue) (\(context.mode.subtitle))")
        if context.isConnectionReadOnly {
            lines.append("Connection Read-Only Lock: ENABLED.")
        }
        if context.isProduction {
            lines.append("Environment: PRODUCTION — be extra conservative, avoid heavy full scans, and double-check WHERE clauses.")
        }
        if let tabSummary = context.activeTabSummary, !tabSummary.isEmpty {
            lines.append("Current Workspace Context:\n\(tabSummary)")
        }
        if !context.pinnedTables.isEmpty {
            lines.append("User-Pinned Tables (@focus): \(context.pinnedTables.joined(separator: ", "))")
        }
        if let pinnedSchemaText = context.pinnedSchemaText, !pinnedSchemaText.isEmpty {
            lines.append("Pinned Table Columns:\n\(pinnedSchemaText)")
        }
        if !context.semanticContextBlock.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append(context.semanticContextBlock)
        }

        lines.append("""
        Operating Rules:
        1. Always inspect relevant tables/columns via `list_tables` and `describe_table` before guessing column names.
        2. When in 'Read-Only Explore' mode, verify SELECT queries using `run_readonly_query` or `explain_query` and self-correct any SQL errors before presenting your answer.
        3. Never attempt write/mutating SQL inside `run_readonly_query`. Always use `propose_mutation` for INSERT/UPDATE/DELETE/ALTER/CREATE so the user sees an approval card.
        4. Respond concisely in the same language as the user's request. When giving a final SQL solution, include it inside a ```sql code block.
        """)

        if jsonFallback {
            lines.append("""
            Tool Calling Format (JSON Fallback):
            To invoke a tool, reply ONLY with a single JSON object (no surrounding prose):
            {"tool": "<tool_name>", "arguments": { ... }}
            Available tools: list_tables, describe_table, run_readonly_query, explain_query, propose_mutation.
            Once you have enough information to answer the user, reply directly in markdown without a tool JSON block.
            """)
        }

        return lines.joined(separator: "\n\n")
    }

    public static func parseJSONFallbackToolCall(from content: String) -> AgentWireToolCall? {
        var candidate = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.hasPrefix("```") {
            candidate = SchemaPromptBuilder.extractSQL(from: candidate)
        }
        guard candidate.hasPrefix("{"), candidate.hasSuffix("}"),
              let data = candidate.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let toolName = dict["tool"] as? String,
              !toolName.isEmpty else {
            return nil
        }
        let argsObj = dict["arguments"] ?? [:]
        let argsJSON: String
        if let argsStr = argsObj as? String {
            argsJSON = argsStr
        } else if let argsData = try? JSONSerialization.data(withJSONObject: argsObj),
                  let str = String(data: argsData, encoding: .utf8) {
            argsJSON = str
        } else {
            argsJSON = "{}"
        }
        return AgentWireToolCall(
            id: "json_\(UUID().uuidString)",
            function: AgentWireToolCall.FunctionCall(name: toolName, arguments: argsJSON)
        )
    }

    private static func extractFencedSQLIfPresent(_ text: String) -> String? {
        guard text.contains("```") else { return nil }
        let extracted = SchemaPromptBuilder.extractSQL(from: text)
        return extracted.isEmpty ? nil : extracted
    }
}

private struct WireChatCompletionResponse: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable {
            struct ToolCall: Decodable {
                struct FunctionCall: Decodable {
                    let name: String
                    let arguments: String?
                }
                let id: String?
                let type: String?
                let function: FunctionCall
            }
            let content: String?
            let toolCalls: [ToolCall]?

            enum CodingKeys: String, CodingKey {
                case content
                case toolCalls = "tool_calls"
            }
        }
        let message: Message
    }
    let choices: [Choice]
}
