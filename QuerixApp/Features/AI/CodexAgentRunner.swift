import Foundation
import AIAssistant
import QuerixCore

enum AgentEngine: String, CaseIterable, Identifiable {
    case codexCLI
    case configuredModel

    var id: String { rawValue }

    static func loadPersisted() -> AgentEngine {
        if let raw = UserDefaults.standard.string(forKey: "querix.ai_agent_engine"),
           let engine = AgentEngine(rawValue: raw),
           engine != .codexCLI || CodexAgentRunner.executableURL() != nil {
            return engine
        }
        return CodexAgentRunner.executableURL() == nil ? .configuredModel : .codexCLI
    }
}

enum CodexAgentError: LocalizedError {
    case executableNotFound
    case appExecutableUnavailable
    case processLaunchFailed(String)
    case processFailed(String)
    case noResponse

    var errorDescription: String? {
        switch self {
        case .executableNotFound:
            return "Codex CLI was not found. Install and sign in to Codex CLI, or switch the agent engine to the configured model."
        case .appExecutableUnavailable:
            return "Querix could not locate an executable for its read-only MCP server. Checked the installed app and current app bundle."
        case .processLaunchFailed(let message):
            return "Could not start the Codex agent: \(message)"
        case .processFailed(let message):
            return "Codex agent failed: \(message)"
        case .noResponse:
            return "Codex agent finished without a response."
        }
    }
}

actor CodexAgentRunner {
    private var activeSession: CodexSubprocessSession?

    static func mcpServerExecutableURL() -> URL? {
        let installed = URL(fileURLWithPath: "/Applications/Querix.app/Contents/MacOS/Querix")
        let candidates = [installed, Bundle.main.executableURL].compactMap { $0 }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func executableURL() -> URL? {
        let environment = ProcessInfo.processInfo.environment
        let home = environment["HOME"] ?? NSHomeDirectory()
        let fixedCandidates = [
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "\(home)/.local/bin/codex",
            "\(home)/.npm-global/bin/codex"
        ]
        let pathCandidates = (environment["PATH"] ?? "")
            .split(separator: ":")
            .map { "\($0)/codex" }
        var seen: Set<String> = []
        for candidate in fixedCandidates + pathCandidates where seen.insert(candidate).inserted {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        return nil
    }

    func cancelCurrentRun() {
        activeSession?.terminate()
    }

    func run(
        prompt: String,
        history: [AgentConversationTurn],
        context: AgentRuntimeContext,
        connectionProfile: ConnectionProfile,
        onProgress: (@Sendable (AgentRunProgress) async -> Void)? = nil
    ) async throws -> AgentRunResult {
        guard let codexURL = Self.executableURL() else {
            throw CodexAgentError.executableNotFound
        }
        guard let querixExecutable = Self.mcpServerExecutableURL() else {
            throw CodexAgentError.appExecutableUnavailable
        }

        let runDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuerixCodex-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: runDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: runDirectory) }

        let arguments = [
            "exec", "--json", "--ephemeral", "--ignore-user-config", "--skip-git-repo-check",
            "--sandbox", "read-only", "--disable", "shell_tool",
            "--cd", runDirectory.path,
            "-c", "approval_policy=\"never\"",
            "-c", "features.shell_tool=false",
            "-c", "features.apps=false",
            "-c", "features.multi_agent=false",
            "-c", "web_search=\"disabled\"",
            "-c", "mcp_servers.querix.command=\(Self.tomlString(querixExecutable.path))",
            "-c", "mcp_servers.querix.args=[\"--mcp\"]",
            "-c", "mcp_servers.querix.startup_timeout_sec=20",
            "-c", "mcp_servers.querix.required=true",
            "-c", "mcp_servers.querix.enabled_tools=[\"list_connections\",\"list_tables\",\"describe_table\",\"run_readonly_query\"]",
            "-"
        ]

        var environment = ProcessInfo.processInfo.environment
        environment["QUERIX_MCP_PROFILE_ID"] = connectionProfile.id.uuidString
        environment["QUERIX_MCP_SCHEMA_ONLY"] = context.mode == .schemaOnly ? "1" : "0"
        let processEnvironment = environment

        let session = CodexSubprocessSession()
        activeSession = session
        let startedAt = Date()
        AppLogger.shared.info(
            "CodexAgent",
            "Starting Codex CLI (codex=\(codexURL.path), mcp=\(querixExecutable.path), mode=\(context.mode.rawValue))"
        )
        defer {
            if activeSession === session {
                activeSession = nil
            }
        }

        let processOutput = try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                try session.run(
                    executableURL: codexURL,
                    arguments: arguments,
                    environment: processEnvironment,
                    workingDirectory: runDirectory,
                    input: Self.makePrompt(prompt: prompt, history: history, context: context, profile: connectionProfile)
                )
            }.value
        } onCancel: {
            session.terminate()
        }
        try Task.checkCancellation()

        let parsed = Self.parseOutput(processOutput.output)
        let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1_000)
        AppLogger.shared.info(
            "CodexAgent",
            "Codex CLI exited (status=\(processOutput.exitCode), durationMs=\(elapsedMs), outputBytes=\(processOutput.output.count))"
        )
        guard processOutput.exitCode == 0 else {
            let details = parsed.errorMessage ?? Self.plainTextDiagnostic(from: processOutput.output)
            let diagnostic = details ?? "No diagnostic output."
            AppLogger.shared.error(
                "CodexAgent",
                "Codex CLI failed with status \(processOutput.exitCode): \(diagnostic.prefix(1_200))"
            )
            throw CodexAgentError.processFailed(details ?? "Codex CLI exited with status \(processOutput.exitCode).")
        }
        guard let answer = parsed.answer?.trimmingCharacters(in: .whitespacesAndNewlines), !answer.isEmpty else {
            let diagnostic = parsed.errorMessage ?? CodexAgentError.noResponse.localizedDescription
            AppLogger.shared.error("CodexAgent", "Codex CLI returned no answer: \(diagnostic.prefix(1_200))")
            throw CodexAgentError.processFailed(diagnostic)
        }

        for step in parsed.toolSteps {
            await onProgress?(.stepStarted(toolName: step.toolName, summary: step.argumentsSummary))
            await onProgress?(.stepCompleted(step))
        }
        await onProgress?(.tokenDelta(answer))

        let sqlBlocks = Self.extractSQLBlocks(from: answer)
        AppLogger.shared.info(
            "CodexAgent",
            "Codex agent completed (toolSteps=\(parsed.toolSteps.count), durationMs=\(elapsedMs))"
        )
        let extractedSQL = sqlBlocks.first
        let proposals = sqlBlocks.compactMap { sql -> AgentMutationProposal? in
            let risk = SQLSafetyAnalyzer.analyze(sql)
            guard risk.isMutating else { return nil }
            return AgentMutationProposal(
                sql: sql,
                database: context.databaseName,
                reason: "Proposed by Codex Agent. Review the SQL and affected rows before applying it.",
                risk: risk
            )
        }

        return AgentRunResult(
            answer: answer,
            toolSteps: parsed.toolSteps,
            extractedSQL: extractedSQL,
            queryPreviews: [],
            proposals: proposals
        )
    }

    private static func makePrompt(
        prompt: String,
        history: [AgentConversationTurn],
        context: AgentRuntimeContext,
        profile: ConnectionProfile
    ) -> String {
        var sections = [
            "You are Querix's database agent. Work carefully, inspect before concluding, and answer in the user's language.",
            "Available database access: only the Querix MCP server and only the saved connection named \(profile.name). Always pass that exact connection name to every tool. Do not use any tools outside Querix MCP.",
            "Target dialect: \(context.dialectKind.displayName). Execution mode: \(context.mode.rawValue).",
            "The MCP connection is read-only, returns at most 200 rows, and masks configured sensitive columns. Never claim that a write was executed. Put any suggested write SQL in a fenced sql block so Querix can show it for human approval."
        ]
        if let database = context.databaseName, !database.isEmpty {
            sections.append("Active database: \(database).")
        }
        if context.isProduction {
            sections.append("This is a production connection. Avoid broad scans and be conservative with any proposed changes.")
        }
        if context.mode == .schemaOnly {
            sections.append("Schema Only mode: use metadata tools only; do not query table rows. The run_readonly_query tool is unavailable.")
        } else {
            sections.append("Read-Only Explore mode: inspect relevant schema, run bounded read-only queries when useful, and verify query results before answering.")
        }
        if !context.pinnedTables.isEmpty {
            sections.append("Tables the user mentioned or pinned: \(context.pinnedTables.joined(separator: ", ")).")
        }
        if let schema = context.pinnedSchemaText, !schema.isEmpty {
            sections.append("Known columns for pinned tables:\n\(schema)")
        }
        if let tab = context.activeTabSummary, !tab.isEmpty {
            sections.append("Current workspace context:\n\(tab)")
        }
        if !context.semanticContextBlock.isEmpty {
            sections.append(context.semanticContextBlock)
        }
        let recentHistory = history.suffix(8).map { turn in
            let role: String
            switch turn.role {
            case .user: role = "User"
            case .assistant: role = "Assistant"
            }
            return "\(role): \(turn.content)"
        }
        if !recentHistory.isEmpty {
            sections.append("Recent conversation:\n\(recentHistory.joined(separator: "\n\n"))")
        }
        sections.append("Current user request:\n\(prompt)")
        sections.append("For nontrivial requests, state the investigation briefly, use the database tools to verify facts, and clearly separate observed results from recommendations.")
        return sections.joined(separator: "\n\n")
    }

    private static func tomlString(_ value: String) -> String {
        let data = try? JSONEncoder().encode(value)
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "\"\(value)\""
    }

    private static func parseOutput(_ data: Data) -> ParsedCodexOutput {
        guard let output = String(data: data, encoding: .utf8) else {
            return ParsedCodexOutput(answer: nil, toolSteps: [], errorMessage: "Codex CLI returned non-UTF-8 output.")
        }
        var answer: String?
        var steps: [AgentToolStep] = []
        var errorMessage: String?

        for line in output.split(whereSeparator: \.isNewline) {
            guard let lineData = String(line).data(using: .utf8),
                  let event = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any] else {
                continue
            }
            let type = event["type"] as? String ?? ""
            if type == "error" || type == "turn.failed" {
                errorMessage = (event["message"] as? String)
                    ?? (event["error"] as? [String: Any])?["message"] as? String
                    ?? errorMessage
            }

            if type == "item.completed" || type == "item.updated",
               let item = event["item"] as? [String: Any] {
                switch item["type"] as? String {
                case "agent_message":
                    if let text = item["text"] as? String, !text.isEmpty { answer = text }
                case "mcp_tool_call":
                    let name = (item["tool"] as? String)
                        ?? (item["name"] as? String)
                        ?? "Querix MCP tool"
                    let arguments = item["arguments"] as? [String: Any] ?? [:]
                    let argumentSummary = Self.jsonString(arguments)
                    let result = item["result"] as? [String: Any]
                    let rawOutput = Self.toolOutput(from: result ?? item)
                    let status = (item["status"] as? String)?.lowercased()
                    let isError = result?["isError"] as? Bool ?? false
                    let sql = arguments["sql"] as? String
                    steps.append(
                        AgentToolStep(
                            toolName: name,
                            argumentsSummary: argumentSummary,
                            sqlExecuted: sql,
                            outputSummary: rawOutput.split(separator: "\n").first.map(String.init) ?? rawOutput,
                            rawOutput: rawOutput,
                            durationMs: item["duration_ms"] as? Double ?? 0,
                            succeeded: !isError && status != "failed" && status != "error"
                        )
                    )
                default:
                    break
                }
            }
            if type == "turn.completed" {
                let turn = event["turn"] as? [String: Any]
                answer = answer
                    ?? (event["last_agent_message"] as? String)
                    ?? (turn?["last_agent_message"] as? String)
                    ?? (event["final_output"] as? String)
            }
        }
        return ParsedCodexOutput(answer: answer, toolSteps: steps, errorMessage: errorMessage)
    }

    private static func plainTextDiagnostic(from data: Data) -> String? {
        guard let output = String(data: data, encoding: .utf8) else { return nil }
        let lines = output.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let text = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let lineData = Data(text.utf8)
            return (try? JSONSerialization.jsonObject(with: lineData)) == nil ? text : nil
        }
        guard !lines.isEmpty else { return nil }
        return String(lines.suffix(4).joined(separator: "\n").suffix(800))
    }

    private static func jsonString(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return String(describing: value)
        }
        return text
    }

    private static func toolOutput(from result: [String: Any]) -> String {
        if let content = result["content"] as? [[String: Any]] {
            let texts = content.compactMap { $0["text"] as? String }
            if !texts.isEmpty { return texts.joined(separator: "\n") }
        }
        if let text = result["text"] as? String { return text }
        if let output = result["output"] as? String { return output }
        return Self.jsonString(result)
    }

    private static func extractSQLBlocks(from text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "```(?:sql)?\\s*([\\s\\S]*?)```", options: [.caseInsensitive]) else {
            return []
        }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        return matches.compactMap { match in
            guard match.numberOfRanges > 1 else { return nil }
            let sql = nsText.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            return sql.isEmpty ? nil : sql
        }
    }
}

private struct ParsedCodexOutput {
    let answer: String?
    let toolSteps: [AgentToolStep]
    let errorMessage: String?
}

private struct CodexProcessOutput: Sendable {
    let output: Data
    let exitCode: Int32
}

private final class CodexSubprocessSession: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var cancellationRequested = false
    private var didStart = false

    func run(
        executableURL: URL,
        arguments: [String],
        environment: [String: String],
        workingDirectory: URL,
        input: String
    ) throws -> CodexProcessOutput {
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        process.executableURL = executableURL
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = workingDirectory
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = outputPipe

        do {
            try process.run()
        } catch {
            AppLogger.shared.error(
                "CodexAgent",
                "Failed to launch Codex CLI at \(executableURL.path): \(error.localizedDescription)"
            )
            throw CodexAgentError.processLaunchFailed(error.localizedDescription)
        }

        lock.lock()
        didStart = true
        if cancellationRequested, process.isRunning { process.terminate() }
        lock.unlock()

        try? inputPipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try? inputPipe.fileHandleForWriting.close()
        let output = outputPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return CodexProcessOutput(output: output, exitCode: process.terminationStatus)
    }

    func terminate() {
        lock.lock()
        cancellationRequested = true
        let shouldTerminate = didStart && process.isRunning
        lock.unlock()
        if shouldTerminate {
            process.terminate()
        }
    }
}
