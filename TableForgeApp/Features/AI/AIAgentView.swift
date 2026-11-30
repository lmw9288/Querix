import SwiftUI
import AppKit
import AIAssistant
import TableForgeCore

struct AIAgentView: View {
    @Environment(AppState.self) private var appState

    @State private var inputText: String = ""
    @State private var includeTabContext: Bool = true
    @State private var showSettingsSheet: Bool = false
    @State private var expandedStepGroups: Set<UUID> = []
    @State private var expandedStepDetails: Set<UUID> = []
    @State private var editingProposalSQL: [UUID: String] = [:]

    private let quickPrompts: [String] = [
        "梳理当前数据库核心表与业务关系",
        "统计各表数据量并检查是否有异常或空表",
        "诊断当前 SQL 报错或优化慢查询执行计划"
    ]

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            headerBar(state: $state)
            Divider()
            chatTimeline
            if appState.isAgentRunning {
                Divider()
                runningBanner
            }
            Divider()
            composerBar
        }
        .frame(minWidth: 340, idealWidth: 390, maxWidth: 460)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $showSettingsSheet) {
            AISettingsSheet()
        }
    }

    private func headerBar(state: Bindable<AppState>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Label("AI Agent", systemImage: "sparkles")
                    .font(.headline)

                Menu {
                    Section("Active Model") {
                        ForEach(appState.aiConfig.profiles) { prof in
                            Button {
                                Task { await appState.selectAIModelProfile(prof.id) }
                            } label: {
                                HStack {
                                    Text("\(prof.name) (\(prof.model))")
                                    if prof.id == appState.aiConfig.activeProfile.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                    Divider()
                    Button("Manage / Add Custom Model...") {
                        showSettingsSheet = true
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(appState.aiConfig.activeProfile.model)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.12))
                    .foregroundStyle(Color.accentColor)
                    .clipShape(Capsule())
                }
                .menuStyle(.borderlessButton)
                .help("Switch Model or Add Custom Endpoint")

                Spacer()

                Button {
                    appState.clearAgentChat()
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .buttonStyle(.borderless)
                .help("New Agent Conversation")

                Button {
                    showSettingsSheet = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
                .help("Configure AI Endpoint & Model")

                Button {
                    appState.showAIAgentPanel = false
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .help("Hide AI Agent (⌘I)")
            }

            HStack(spacing: 6) {
                Picker("Mode", selection: state.agentMode) {
                    ForEach(AgentExecutionMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .help(appState.agentMode.subtitle)
            }

            Text(appState.agentMode.subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var chatTimeline: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if appState.agentMessages.isEmpty && !appState.isAgentRunning {
                        emptyWelcomeState
                    } else {
                        ForEach(appState.agentMessages) { msg in
                            messageCard(msg)
                                .id(msg.id)
                        }
                    }
                    Color.clear.frame(height: 1).id("__bottom__")
                }
                .padding(12)
            }
            .onChange(of: appState.agentMessages.count) { _, _ in
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo("__bottom__", anchor: .bottom)
                }
            }
            .onChange(of: appState.agentLiveSteps.count) { _, _ in
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo("__bottom__", anchor: .bottom)
                }
            }
        }
    }

    private var emptyWelcomeState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Autonomous Database Agent")
                .font(.subheadline.weight(.semibold))
            Text("Can inspect tables, describe schemas, execute verified read-only queries, analyze EXPLAIN plans, and propose write SQL for your approval.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider().padding(.vertical, 2)

            Text("Quick Prompts")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(quickPrompts, id: \.self) { prompt in
                Button {
                    appState.sendAgentMessage(prompt, includeTabContext: includeTabContext)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.caption2)
                            .foregroundStyle(Color.accentColor)
                        Text(prompt)
                            .font(.caption)
                            .multilineTextAlignment(.leading)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func messageCard(_ msg: AgentChatMessage) -> some View {
        switch msg.role {
        case .user:
            HStack {
                Spacer(minLength: 28)
                Text(msg.content)
                    .font(.callout)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.accentColor.opacity(0.16))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }

        case .error:
            VStack(alignment: .leading, spacing: 6) {
                if !msg.toolSteps.isEmpty {
                    toolStepsAccordion(messageID: msg.id, steps: msg.toolSteps)
                }
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(msg.content)
                        .font(.caption)
                        .textSelection(.enabled)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                if !msg.toolSteps.isEmpty {
                    toolStepsAccordion(messageID: msg.id, steps: msg.toolSteps)
                }

                Text(msg.content)
                    .font(.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                ForEach(msg.queryPreviews.indices, id: \.self) { idx in
                    inlineResultPreview(msg.queryPreviews[idx])
                }

                if let sql = msg.extractedSQL, !sql.isEmpty {
                    HStack(spacing: 8) {
                        Button {
                            appState.openNewSQLConsole(
                                database: appState.activeDatabases.first,
                                initialTitle: "Agent Query",
                                initialSQL: sql
                            )
                        } label: {
                            Label("Open in SQL Console", systemImage: "terminal")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(sql, forType: .string)
                            appState.statusMessage = "Copied Agent SQL"
                        } label: {
                            Label("Copy SQL", systemImage: "doc.on.doc")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                ForEach(msg.proposals) { proposal in
                    proposalCard(messageID: msg.id, proposal: proposal)
                }
            }
        }
    }

    private func toolStepsAccordion(messageID: UUID, steps: [AgentToolStep]) -> some View {
        let isExpanded = expandedStepGroups.contains(messageID)
        let totalMs = steps.reduce(0) { $0 + $1.durationMs }

        return VStack(alignment: .leading, spacing: 4) {
            Button {
                if isExpanded { expandedStepGroups.remove(messageID) }
                else { expandedStepGroups.insert(messageID) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                    Image(systemName: "wrench.and.screwdriver")
                        .font(.caption2)
                    Text("\(steps.count) tool step(s) · \(String(format: "%.0f ms", totalMs))")
                        .font(.caption.weight(.medium))
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.secondary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)

            if isExpanded {
                ForEach(steps) { step in
                    VStack(alignment: .leading, spacing: 3) {
                        Button {
                            if expandedStepDetails.contains(step.id) { expandedStepDetails.remove(step.id) }
                            else { expandedStepDetails.insert(step.id) }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: step.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(step.succeeded ? .green : .red)
                                Text(step.toolName)
                                    .font(.system(.caption2, design: .monospaced).weight(.semibold))
                                if !step.argumentsSummary.isEmpty {
                                    Text("(\(step.argumentsSummary))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(step.outputSummary)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if expandedStepDetails.contains(step.id) {
                            if let sql = step.sqlExecuted {
                                Text(sql)
                                    .font(.system(size: 10, design: .monospaced))
                                    .textSelection(.enabled)
                                    .padding(6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color(nsColor: .textBackgroundColor))
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                            }
                            Text(step.rawOutput)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .lineLimit(12)
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(nsColor: .textBackgroundColor))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                }
            }
        }
    }

    private func inlineResultPreview(_ result: QueryResult) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Result Preview (\(result.rows.count) rows)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !result.executedSQL.isEmpty {
                    Button("Open Query") {
                        appState.openNewSQLConsole(
                            database: appState.activeDatabases.first,
                            initialTitle: "Agent Result",
                            initialSQL: result.executedSQL
                        )
                    }
                    .font(.caption2)
                    .buttonStyle(.borderless)
                }
            }

            if !result.columns.isEmpty && !result.rows.isEmpty {
                ScrollView(.horizontal, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            ForEach(result.columns.prefix(6)) { col in
                                Text(col.name)
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .frame(width: 90, alignment: .leading)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.bottom, 2)
                        Divider()
                        ForEach(Array(result.rows.prefix(6).enumerated()), id: \.offset) { _, row in
                            HStack(spacing: 8) {
                                ForEach(0..<min(result.columns.count, 6), id: \.self) { cIdx in
                                    let val = cIdx < row.count ? row[cIdx].displayText : ""
                                    Text(val)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(cIdx < row.count && row[cIdx].isNull ? .tertiary : .primary)
                                        .frame(width: 90, alignment: .leading)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .padding(6)
                }
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }

    @ViewBuilder
    private func proposalCard(messageID: UUID, proposal: AgentMutationProposal) -> some View {
        let draftBinding = Binding<String>(
            get: { editingProposalSQL[proposal.id] ?? proposal.sql },
            set: { editingProposalSQL[proposal.id] = $0 }
        )

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "shield.lefthalf.filled")
                    .foregroundStyle(proposal.isDestructive ? .red : .orange)
                Text("Proposed Write SQL")
                    .font(.caption.weight(.bold))
                Spacer()
                Text(proposal.riskLabel)
                    .font(.system(size: 9, weight: .bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background((proposal.isDestructive ? Color.red : Color.orange).opacity(0.16))
                    .foregroundStyle(proposal.isDestructive ? .red : .orange)
                    .clipShape(Capsule())
            }

            Text(proposal.reason)
                .font(.caption)
                .foregroundStyle(.secondary)

            if case .pending = proposal.status {
                TextEditor(text: draftBinding)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(minHeight: 56, maxHeight: 110)
                    .padding(4)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            } else {
                Text(proposal.sql)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }

            switch proposal.status {
            case .pending:
                if appState.isReadOnlyEffective {
                    Text("Read-Only lock is active on this connection. Unlock to execute.")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                HStack(spacing: 8) {
                    Button("Approve & Execute") {
                        let sql = editingProposalSQL[proposal.id] ?? proposal.sql
                        Task {
                            await appState.approveMutationProposal(
                                messageID: messageID,
                                proposalID: proposal.id,
                                editedSQL: sql
                            )
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(proposal.isDestructive ? .red : .accentColor)
                    .controlSize(.small)
                    .disabled(appState.isReadOnlyEffective)

                    Button("Open in SQL") {
                        appState.openNewSQLConsole(
                            database: proposal.database ?? appState.activeDatabases.first,
                            initialTitle: "Proposed SQL",
                            initialSQL: editingProposalSQL[proposal.id] ?? proposal.sql
                        )
                    }
                    .controlSize(.small)

                    Spacer()

                    Button("Reject") {
                        appState.rejectMutationProposal(messageID: messageID, proposalID: proposal.id)
                    }
                    .controlSize(.small)
                }
            case .executed(let rows):
                Label("Executed (\(rows) affected row(s))", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
            case .rejected:
                Label("Rejected by user", systemImage: "xmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .failed(let err):
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(10)
        .background((proposal.isDestructive ? Color.red : Color.orange).opacity(0.08))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke((proposal.isDestructive ? Color.red : Color.orange).opacity(0.35), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var runningBanner: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text(appState.agentCurrentStepText ?? "Running agent...")
                    .font(.caption)
                    .lineLimit(1)
                if !appState.agentLiveSteps.isEmpty {
                    Text("\(appState.agentLiveSteps.count) step(s) completed")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Stop") {
                appState.stopAgentRun()
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var composerBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle(isOn: $includeTabContext) {
                    Label("Attach Active Tab Context", systemImage: "paperclip")
                        .font(.caption2)
                }
                .toggleStyle(.checkbox)
                Spacer()
            }

            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask AI Agent to inspect schema, query, diagnose, or propose SQL...", text: $inputText, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(2...5)
                    .onSubmit {
                        submitPrompt()
                    }

                Button {
                    submitPrompt()
                } label: {
                    Image(systemName: "paperplane.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(appState.isAgentRunning || inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || appState.activeConnection == nil)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(10)
    }

    private func submitPrompt() {
        let prompt = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !appState.isAgentRunning, appState.activeConnection != nil else { return }
        inputText = ""
        appState.sendAgentMessage(prompt, includeTabContext: includeTabContext)
    }
}
