import Foundation
import TableForgeCore

public struct URLSessionAgentTransport: AgentChatTransport, Sendable {
    public init() {}

    public func complete(
        request: AgentChatRequest,
        config: AIConfiguration,
        apiKey: String?
    ) async throws -> AgentChatChoice {
        guard let url = URL(string: config.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw AIServiceError.invalidEndpoint
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 60
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty {
            urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        urlRequest.httpBody = try JSONEncoder().encode(request)

        let (data, response) = try await URLSession.shared.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else {
            throw AIServiceError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let errBody = String(data: data, encoding: .utf8) ?? ""
            throw AIServiceError.httpError(statusCode: http.statusCode, body: errBody)
        }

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
        maxSteps: Int = 8,
        onProgress: (@Sendable (AgentRunProgress) async -> Void)? = nil
    ) async throws -> AgentRunResult {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else {
            throw AIServiceError.emptyPrompt
        }

        var useNativeTools = true
        var messages: [AgentWireMessage] = [
            AgentWireMessage(role: "system", content: buildSystemPrompt(context: context, jsonFallback: false))
        ]
        for turn in history.suffix(8) {
            messages.append(AgentWireMessage(role: turn.role.rawValue, content: turn.content))
        }
        messages.append(AgentWireMessage(role: "user", content: trimmedPrompt))

        var recordedSteps: [AgentToolStep] = []
        var queryPreviews: [QueryResult] = []
        var proposals: [AgentMutationProposal] = []
        var lastSQL: String?

        for stepIdx in 0..<max(1, maxSteps) {
            try Task.checkCancellation()

            let choice: AgentChatChoice
            do {
                let req = AgentChatRequest(
                    model: config.model,
                    messages: messages,
                    tools: useNativeTools ? DatabaseAgentToolbox.toolDefinitions : nil,
                    temperature: 0.1
                )
                choice = try await transport.complete(request: req, config: config, apiKey: apiKey)
            } catch AIServiceError.httpError(let code, let body) where useNativeTools && (code == 400 || code == 422) && body.lowercased().contains("tool") {
                // Model or endpoint does not support native OpenAI `tools`; transparently retry in JSON-action mode.
                useNativeTools = false
                messages[0] = AgentWireMessage(role: "system", content: buildSystemPrompt(context: context, jsonFallback: true))
                let fallbackReq = AgentChatRequest(model: config.model, messages: messages, tools: nil, temperature: 0.1)
                choice = try await transport.complete(request: fallbackReq, config: config, apiKey: apiKey)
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

            if stepIdx == maxSteps - 1 {
                // Reached step budget; ask model for final synthesis without tools.
                let synthReq = AgentChatRequest(model: config.model, messages: messages, tools: nil, temperature: 0.1)
                if let synth = try? await transport.complete(request: synthReq, config: config, apiKey: apiKey),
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

        let summary = recordedSteps.last?.outputSummary ?? "Reached maximum step limit (\(maxSteps))."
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
