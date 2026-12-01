import SwiftUI
import AppKit
import QuerixCore

struct ConnectionSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let existingProfile: ConnectionProfile?
    let initialGroupName: String?

    @State private var name: String = ""
    @State private var kind: DatabaseKind = .sqlite
    @State private var environment: ConnectionEnvironment = .development
    @State private var isReadOnly: Bool = false
    @State private var filePath: String = ""
    @State private var host: String = "localhost"
    @State private var port: String = "5432"
    @State private var selectedDatabases: [String] = []
    @State private var manualDatabaseInput: String = ""
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var useSSL: Bool = false
    @State private var sslMode: SSLMode = .disable
    @State private var sslRootCertPath: String = ""
    @State private var sslClientCertPath: String = ""
    @State private var sslClientKeyPath: String = ""
    @State private var useSSHTunnel: Bool = false
    @State private var sshHost: String = ""
    @State private var sshPort: String = "22"
    @State private var sshUsername: String = ""
    @State private var sshKeyPath: String = ""
    @State private var sshProxyJump: String = ""
    @State private var sshSecret: String = ""
    @State private var queryTimeoutSeconds: String = ""
    @State private var sshConfigHosts: [SSHConfigHostEntry] = []
    @State private var groupName: String = ""
    @State private var tags: [String] = []
    @State private var tagInput: String = ""
    @State private var connectionURIInput: String = ""

    @State private var testResultMessage: String?
    @State private var testSucceeded: Bool = false
    @State private var isTesting: Bool = false
    @State private var availableDatabases: [String] = []
    @State private var isFetchingDatabases: Bool = false

    init(existingProfile: ConnectionProfile? = nil, initialGroupName: String? = nil) {
        self.existingProfile = existingProfile
        self.initialGroupName = initialGroupName
        if let p = existingProfile {
            _name = State(initialValue: p.name)
            _kind = State(initialValue: p.kind)
            _environment = State(initialValue: p.environment)
            _isReadOnly = State(initialValue: p.isReadOnly)
            _filePath = State(initialValue: p.filePath ?? "")
            _host = State(initialValue: p.host ?? "localhost")
            _port = State(initialValue: p.port.map(String.init) ?? "")
            _selectedDatabases = State(initialValue: p.effectiveDatabases)
            _username = State(initialValue: p.username ?? "")
            _useSSL = State(initialValue: p.useSSL)
            _sslMode = State(initialValue: p.effectiveSSLMode)
            _sslRootCertPath = State(initialValue: p.sslRootCertPath ?? "")
            _sslClientCertPath = State(initialValue: p.sslClientCertPath ?? "")
            _sslClientKeyPath = State(initialValue: p.sslClientKeyPath ?? "")
            _useSSHTunnel = State(initialValue: p.sshTunnel?.isEnabled ?? false)
            _sshHost = State(initialValue: p.sshTunnel?.host ?? "")
            _sshPort = State(initialValue: p.sshTunnel.map { String($0.port) } ?? "22")
            _sshUsername = State(initialValue: p.sshTunnel?.username ?? "")
            _sshKeyPath = State(initialValue: p.sshTunnel?.privateKeyPath ?? "")
            _sshProxyJump = State(initialValue: p.sshTunnel?.proxyJump ?? "")
            _queryTimeoutSeconds = State(initialValue: p.queryTimeoutSeconds.map(String.init) ?? "")
            _groupName = State(initialValue: p.groupName ?? "")
            _tags = State(initialValue: p.tags)
        } else {
            _groupName = State(initialValue: initialGroupName ?? "")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(existingProfile == nil ? appState.t("新建连接", "New Connection") : appState.t("编辑连接", "Edit Connection"))
                    .font(.headline)
                Spacer()
                Button(appState.t("取消", "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()

            Divider()

            Form {
                if existingProfile == nil {
                    Section(appState.t("快速导入（可选）", "Quick Import (Optional)")) {
                        VStack(alignment: .leading, spacing: 8) {
                            TextField(
                                "",
                                text: $connectionURIInput,
                                prompt: Text("postgresql://user:password@host:5432/database")
                            )
                                .font(.system(.callout, design: .monospaced))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { applyConnectionURI() }

                            HStack(spacing: 8) {
                                Text(appState.t(
                                    "粘贴 MySQL、PostgreSQL 等连接串，或 SQLite / DuckDB 文件路径。",
                                    "Paste a MySQL, PostgreSQL, or other connection URI, or a SQLite / DuckDB file path."
                                ))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                Spacer(minLength: 0)
                                Button(appState.t("解析 URI", "Parse URI")) {
                                    applyConnectionURI()
                                }
                                .disabled(connectionURIInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                    }
                }

                Section(appState.t("常规设置", "General")) {
                    TextField(appState.t("连接名称", "Connection Name"), text: $name, prompt: Text(appState.t("本地 SQLite", "Local SQLite")))
                    Picker(appState.t("数据库类型", "Database Type"), selection: Binding(
                        get: { kind },
                        set: { newKind in
                            guard newKind != kind else { return }
                            kind = newKind
                            if let defaultPort = newKind.defaultPort {
                                port = String(defaultPort)
                            }
                            availableDatabases = []
                            selectedDatabases = []
                            testResultMessage = nil
                        }
                    )) {
                        ForEach(DatabaseKind.allCases) { dbKind in
                            Text(dbKind.displayName).tag(dbKind)
                        }
                    }

                    Picker(appState.t("环境标签", "Environment"), selection: $environment) {
                        ForEach(ConnectionEnvironment.allCases, id: \.self) { env in
                            Text(localizedEnvironmentName(env)).tag(env)
                        }
                    }

                    Toggle(appState.t("只读模式（拦截 INSERT / UPDATE / DELETE / DDL）", "Read-Only Mode (Blocks INSERT/UPDATE/DELETE/DDL)"), isOn: $isReadOnly)

                    HStack(spacing: 8) {
                        TextField(appState.t("所属分组（可选）", "Group (Optional)"), text: $groupName, prompt: Text(appState.t("例如：工作 / 生产 / 本地", "Work / Production / Local")))
                        if !appState.allConnectionGroups.isEmpty {
                            Menu {
                                ForEach(appState.allConnectionGroups, id: \.self) { grp in
                                    Button(grp) { groupName = grp }
                                }
                                if !groupName.isEmpty {
                                    Divider()
                                    Button(appState.t("设为未分组", "Clear Group"), role: .destructive) {
                                        groupName = ""
                                    }
                                }
                            } label: {
                                Label(appState.t("选择分组", "Pick"), systemImage: "folder")
                            }
                            .fixedSize()
                        }
                    }
                }

                Section(appState.t("标签（可选）", "Tags (Optional)")) {
                    if !tags.isEmpty {
                        TagFlowLayout(spacing: 6) {
                            ForEach(tags, id: \.self) { tag in
                                ConnectionTagBadge(tag: tag) {
                                    tags.removeAll { $0.caseInsensitiveCompare(tag) == .orderedSame }
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    HStack(spacing: 8) {
                        TextField(appState.t("输入标签（回车或逗号添加）...", "Add tag (press Enter or comma)..."), text: $tagInput)
                            .onSubmit { addTagsFromInput() }
                        Button(appState.t("添加", "Add")) {
                            addTagsFromInput()
                        }
                        .disabled(tagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    let suggestions = suggestedTags
                    if !suggestions.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(appState.t("快速标签：", "Quick Tags:"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            TagFlowLayout(spacing: 5) {
                                ForEach(suggestions, id: \.self) { sug in
                                    let selected = tags.contains { $0.caseInsensitiveCompare(sug) == .orderedSame }
                                    Button {
                                        toggleTag(sug)
                                    } label: {
                                        HStack(spacing: 3) {
                                            Image(systemName: selected ? "checkmark" : "plus")
                                                .font(.system(size: 8, weight: .bold))
                                            Text(sug)
                                                .font(.caption2)
                                        }
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(selected ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.1))
                                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                                        .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                if kind.isFileBased {
                    Section(kind == .duckdb
                            ? appState.t("DuckDB / Parquet / CSV 文件", "DuckDB / Parquet / CSV File")
                            : appState.t("SQLite 文件", "SQLite File")) {
                        HStack {
                            TextField(
                                appState.t("文件路径（DuckDB 可填 :memory:）", "File Path (:memory: for in-memory DuckDB)"),
                                text: $filePath,
                                prompt: Text(kind == .duckdb ? "/path/to/data.parquet or :memory:" : "/path/to/database.sqlite")
                            )
                            Button(appState.t("选择...", "Open...")) { pickExistingSQLiteFile() }
                            Button(appState.t("新建...", "New...")) { pickNewSQLiteFile() }
                        }
                    }
                } else {
                    Section(appState.t("服务器配置", "Server Configuration")) {
                        TextField(appState.t("主机地址", "Host"), text: $host)
                        TextField(appState.t("端口", "Port"), text: $port)
                        TextField(kind == .redis ? appState.t("用户名（可选 ACL）", "Username (Optional ACL)") : appState.t("用户名", "Username"), text: $username)
                        SecureField(appState.t("密码（加密保存）", "Password (Saved in Encrypted Vault)"), text: $password)
                        Picker(appState.t("SSL/TLS 模式", "SSL/TLS Mode"), selection: $sslMode) {
                            ForEach(SSLMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .onChange(of: sslMode) { _, next in
                            useSSL = next != .disable
                        }

                        if sslMode == .verifyCA || sslMode == .verifyFull || sslMode == .require {
                            HStack {
                                TextField(appState.t("CA 根证书路径（可选 .pem）", "CA Root Cert (.pem, optional)"), text: $sslRootCertPath)
                                Button("...") { pickFileInto($sslRootCertPath) }
                            }
                            HStack {
                                TextField(appState.t("客户端证书（可选 .pem）", "Client Cert (.pem, optional)"), text: $sslClientCertPath)
                                Button("...") { pickFileInto($sslClientCertPath) }
                            }
                            HStack {
                                TextField(appState.t("客户端私钥（可选 .pem）", "Client Key (.pem, optional)"), text: $sslClientKeyPath)
                                Button("...") { pickFileInto($sslClientKeyPath) }
                            }
                        }

                        TextField(appState.t("查询超时秒数（可选，如 30）", "Query Timeout Seconds (optional, e.g. 30)"), text: $queryTimeoutSeconds)
                    }

                    Section(appState.t("数据库（可选 • 支持多选）", "Databases (Optional • Multi-Select)")) {
                        HStack(spacing: 8) {
                            Text(selectedDatabases.isEmpty
                                 ? appState.t("未指定（连接后浏览全部数据库）", "None selected (browse all after connect)")
                                 : appState.t("已选 \(selectedDatabases.count) 个：\(selectedDatabases.joined(separator: ", "))", "\(selectedDatabases.count) selected: \(selectedDatabases.joined(separator: ", "))"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            Spacer()
                            Button {
                                Task { await fetchDatabaseList() }
                            } label: {
                                if isFetchingDatabases {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Label(appState.t("获取库列表", "Fetch Databases"), systemImage: "arrow.clockwise")
                                }
                            }
                            .disabled(isFetchingDatabases || !canSubmit)
                        }

                        if !selectableDatabases.isEmpty {
                            HStack {
                                Button(appState.t("仅选业务库", "Select User DBs")) {
                                    selectedDatabases = selectableDatabases.filter {
                                        !["information_schema", "mysql", "performance_schema", "sys", "template0", "template1"].contains($0.lowercased())
                                    }
                                }
                                .controlSize(.small)
                                Button(appState.t("清空", "Clear")) {
                                    selectedDatabases = []
                                }
                                .controlSize(.small)
                                Spacer()
                            }

                            ScrollView {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(selectableDatabases, id: \.self) { db in
                                        let isChecked = selectedDatabases.contains(db)
                                        HStack(spacing: 8) {
                                            Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                                                .foregroundStyle(isChecked ? Color.accentColor : .secondary)
                                            Text(db)
                                                .font(.system(.callout, design: .monospaced))
                                            Spacer()
                                        }
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            toggleDatabaseSelection(db)
                                        }
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                            .frame(maxHeight: 130)
                        }

                        HStack(spacing: 6) {
                            TextField(appState.t("可选：手动输入数据库名...", "Optional: add DB name manually..."), text: $manualDatabaseInput)
                            Button(appState.t("添加", "Add")) {
                                let trimmed = manualDatabaseInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !trimmed.isEmpty && !selectedDatabases.contains(trimmed) {
                                    selectedDatabases.append(trimmed)
                                }
                                manualDatabaseInput = ""
                            }
                            .disabled(manualDatabaseInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }

                    Section(appState.t("SSH 隧道", "SSH Tunnel")) {
                        HStack {
                            Toggle(appState.t("通过 SSH 隧道连接", "Connect via SSH Tunnel"), isOn: $useSSHTunnel)
                            if useSSHTunnel && !sshConfigHosts.isEmpty {
                                Spacer()
                                Menu {
                                    ForEach(sshConfigHosts) { entry in
                                        Button("\(entry.alias) (\(entry.username.isEmpty ? "user" : entry.username)@\(entry.hostName):\(entry.port))") {
                                            sshHost = entry.hostName
                                            sshPort = String(entry.port)
                                            if !entry.username.isEmpty { sshUsername = entry.username }
                                            if let key = entry.identityFile { sshKeyPath = key }
                                            if let jump = entry.proxyJump { sshProxyJump = jump }
                                        }
                                    }
                                } label: {
                                    Label(appState.t("从 ~/.ssh/config 导入", "From ~/.ssh/config"), systemImage: "doc.text")
                                        .font(.caption)
                                }
                                .fixedSize()
                            }
                        }
                        if useSSHTunnel {
                            TextField(appState.t("SSH 主机", "SSH Host"), text: $sshHost, prompt: Text("bastion.example.com"))
                            TextField(appState.t("SSH 端口", "SSH Port"), text: $sshPort)
                            TextField(appState.t("SSH 用户名", "SSH Username"), text: $sshUsername, prompt: Text("ubuntu"))
                            HStack {
                                TextField(appState.t("私钥路径（可选）", "Private Key (Optional)"), text: $sshKeyPath, prompt: Text("~/.ssh/id_ed25519"))
                                Button(appState.t("浏览...", "Browse...")) { pickSSHKeyFile() }
                            }
                            TextField(appState.t("ProxyJump 多跳跳板（可选）", "ProxyJump Bastion (Optional, user@jump)"), text: $sshProxyJump)
                            SecureField(appState.t("SSH 密码 / 私钥密码短语（可选，加密保存）", "SSH Password / Passphrase (Optional, Encrypted)"), text: $sshSecret)
                        }
                    }
                }

                if let testResultMessage {
                    HStack(spacing: 8) {
                        Image(systemName: testSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(testSucceeded ? .green : .red)
                        Text(testResultMessage)
                            .font(.callout)
                            .foregroundStyle(testSucceeded ? Color.primary : Color.red)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Button {
                    Task { await runTest() }
                } label: {
                    if isTesting {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(appState.t("测试连接", "Test Connection"))
                    }
                }
                .disabled(isTesting || !canSubmit)

                Spacer()

                Button(appState.t("保存", "Save")) {
                    Task {
                        let profile = buildProfile()
                        await appState.saveProfile(
                            profile,
                            password: password.isEmpty ? nil : password,
                            sshSecret: sshSecret
                        )
                        dismiss()
                    }
                }
                .disabled(!canSubmit)

                Button(appState.t("保存并连接", "Save & Connect")) {
                    Task {
                        let profile = buildProfile()
                        await appState.saveProfile(
                            profile,
                            password: password.isEmpty ? nil : password,
                            sshSecret: sshSecret
                        )
                        dismiss()
                        await appState.connect(to: profile)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSubmit)
                .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 560, height: 640)
        .onAppear {
            if let existingProfile {
                if password.isEmpty {
                    password = appState.savedPassword(for: existingProfile) ?? ""
                }
                if sshSecret.isEmpty {
                    sshSecret = appState.savedSSHSecret(for: existingProfile) ?? ""
                }
            }
            if sshConfigHosts.isEmpty {
                sshConfigHosts = SSHConfigParser.loadDefaultEntries()
            }
        }
    }

    private func applyConnectionURI() {
        guard let parsed = ParsedConnectionURI.parse(connectionURIInput) else {
            testSucceeded = false
            testResultMessage = appState.t("无法识别的连接 URI，应为 mysql://、postgresql:// 或 SQLite 路径。", "Unrecognized URI. Expected mysql://, postgresql://, or sqlite path.")
            return
        }
        kind = parsed.kind
        if parsed.kind.isFileBased {
            filePath = parsed.filePath ?? ""
            if name.isEmpty, let f = parsed.filePath {
                name = URL(fileURLWithPath: f).lastPathComponent
            }
        } else {
            host = parsed.host ?? "localhost"
            port = (parsed.port ?? parsed.kind.defaultPort).map(String.init) ?? ""
            username = parsed.username ?? ""
            password = parsed.password ?? ""
            useSSL = parsed.useSSL
            sslMode = parsed.useSSL ? .require : .disable
            if let db = parsed.database, !db.isEmpty {
                selectedDatabases = [db]
            }
            if name.isEmpty {
                name = "\(parsed.kind.displayName) (\(host))"
            }
        }
        testSucceeded = true
        testResultMessage = appState.t("已从连接 URI 导入配置。", "Imported fields from connection URI.")
    }

    private var canSubmit: Bool {
        if kind.isFileBased {
            return !filePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let hasHost = !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let userOptional = (kind == .redis || kind == .clickhouse || kind == .mongodb)
        let hasUser = userOptional || !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if useSSHTunnel {
            return hasHost && hasUser
                && !sshHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !sshUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return hasHost && hasUser
    }

    private func buildProfile() -> ConnectionProfile {
        let resolvedName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (kind.isFileBased ? URL(fileURLWithPath: filePath).lastPathComponent : host)
            : name.trimmingCharacters(in: .whitespacesAndNewlines)

        let tunnelConfig: SSHTunnelConfig? = (!kind.isFileBased && useSSHTunnel)
            ? SSHTunnelConfig(
                isEnabled: true,
                host: sshHost.trimmingCharacters(in: .whitespacesAndNewlines),
                port: Int(sshPort) ?? 22,
                username: sshUsername.trimmingCharacters(in: .whitespacesAndNewlines),
                privateKeyPath: sshKeyPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : sshKeyPath.trimmingCharacters(in: .whitespacesAndNewlines),
                usesPassphraseOrPassword: !sshSecret.trimmingCharacters(in: .newlines).isEmpty,
                proxyJump: sshProxyJump.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : sshProxyJump.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            : nil

        return ConnectionProfile(
            id: existingProfile?.id ?? UUID(),
            name: resolvedName,
            kind: kind,
            environment: environment,
            isReadOnly: isReadOnly,
            filePath: kind.isFileBased ? filePath.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
            host: kind.isFileBased ? nil : host.trimmingCharacters(in: .whitespacesAndNewlines),
            port: Int(port),
            databaseName: kind.isFileBased ? nil : selectedDatabases.first,
            selectedDatabases: kind.isFileBased ? [] : selectedDatabases,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : username.trimmingCharacters(in: .whitespacesAndNewlines),
            useSSL: sslMode != .disable,
            sslMode: sslMode,
            sslRootCertPath: sslRootCertPath,
            sslClientCertPath: sslClientCertPath,
            sslClientKeyPath: sslClientKeyPath,
            sshTunnel: tunnelConfig,
            queryTimeoutSeconds: Int(queryTimeoutSeconds.trimmingCharacters(in: .whitespacesAndNewlines)),
            groupName: groupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : groupName,
            tags: tags,
            createdAt: existingProfile?.createdAt ?? Date(),
            updatedAt: Date()
        )
    }

    private func localizedEnvironmentName(_ env: ConnectionEnvironment) -> String {
        switch env {
        case .development: return appState.t("测试 / 开发 (DEV)", "Development (DEV)")
        case .staging: return appState.t("预发 / 灰度 (STG)", "Staging (STG)")
        case .production: return appState.t("生产环境 (PROD)", "Production (PROD)")
        }
    }

    private var suggestedTags: [String] {
        let defaults = appState.language == .zhHans
            ? ["核心业务", "只读", "数据分析", "备份", "本地"]
            : ["Core", "Read-Only", "Analytics", "Backup", "Local"]
        return ConnectionProfile.normalizeTags(appState.allConnectionTags + defaults)
    }

    private func addTagsFromInput() {
        let normalizedSeparators = tagInput.replacingOccurrences(of: "，", with: ",")
        let parts = normalizedSeparators.split(separator: ",").map(String.init)
        tags = ConnectionProfile.normalizeTags(tags + parts)
        tagInput = ""
    }

    private func toggleTag(_ tag: String) {
        if let idx = tags.firstIndex(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
            tags.remove(at: idx)
        } else {
            tags = ConnectionProfile.normalizeTags(tags + [tag])
        }
    }

    private var selectableDatabases: [String] {
        var list = availableDatabases
        for db in selectedDatabases where !list.contains(db) {
            list.append(db)
        }
        return list
    }

    private func toggleDatabaseSelection(_ db: String) {
        if let idx = selectedDatabases.firstIndex(of: db) {
            selectedDatabases.remove(at: idx)
        } else {
            selectedDatabases.append(db)
        }
    }

    private func runTest() async {
        isTesting = true
        defer { isTesting = false }
        let profile = buildProfile()
        let pwd = password.isEmpty ? nil : password
        let sshPwd = sshSecret.isEmpty ? nil : sshSecret
        if profile.kind.isFileBased {
            let result = await appState.testConnection(profile: profile, password: pwd, sshSecret: sshPwd)
            switch result {
            case .success:
                testSucceeded = true
                testResultMessage = appState.t("连接成功。", "Connection succeeded.")
            case .failure(let error):
                testSucceeded = false
                testResultMessage = error.localizedDescription
            }
            return
        }

        let result = await appState.fetchDatabases(profile: profile, password: pwd, sshSecret: sshPwd)
        switch result {
        case .success(let dbs):
            testSucceeded = true
            if !dbs.isEmpty {
                availableDatabases = dbs
                testResultMessage = appState.t("连接成功（发现 \(dbs.count) 个数据库）。", "Connection succeeded (\(dbs.count) database(s) found).")
            } else {
                testResultMessage = appState.t("连接成功。", "Connection succeeded.")
            }
        case .failure(let error):
            testSucceeded = false
            testResultMessage = error.localizedDescription
        }
    }

    private func fetchDatabaseList() async {
        isFetchingDatabases = true
        defer { isFetchingDatabases = false }
        var profile = buildProfile()
        // Connect without forcing a possibly stale database name when listing available databases.
        if profile.kind == .mysql {
            profile.databaseName = nil
        }
        let pwd = password.isEmpty ? nil : password
        let sshPwd = sshSecret.isEmpty ? nil : sshSecret
        let result = await appState.fetchDatabases(profile: profile, password: pwd, sshSecret: sshPwd)
        switch result {
        case .success(let dbs):
            availableDatabases = dbs
            testSucceeded = true
            testResultMessage = appState.t("已加载 \(dbs.count) 个数据库。", "Loaded \(dbs.count) database(s).")
        case .failure(let error):
            testSucceeded = false
            testResultMessage = error.localizedDescription
        }
    }

    private func pickExistingSQLiteFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = appState.t("选择已有 SQLite 数据库文件", "Select an existing SQLite database file")
        if panel.runModal() == .OK, let url = panel.url {
            filePath = url.path
            if name.isEmpty {
                name = url.deletingPathExtension().lastPathComponent
            }
        }
    }

    private func pickNewSQLiteFile() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "database.sqlite"
        panel.message = appState.t("选择新建 SQLite 数据库文件保存位置", "Choose where to create a new SQLite database")
        if panel.runModal() == .OK, let url = panel.url {
            filePath = url.path
            if name.isEmpty {
                name = url.deletingPathExtension().lastPathComponent
            }
        }
    }

    private func pickSSHKeyFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        panel.message = appState.t("选择 SSH 私钥文件", "Select an SSH private key file")
        if panel.runModal() == .OK, let url = panel.url {
            sshKeyPath = url.path
        }
    }

    private func pickFileInto(_ binding: Binding<String>) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        if panel.runModal() == .OK, let url = panel.url {
            binding.wrappedValue = url.path
        }
    }
}
