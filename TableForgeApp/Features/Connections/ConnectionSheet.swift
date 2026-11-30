import SwiftUI
import AppKit
import TableForgeCore

struct ConnectionSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let existingProfile: ConnectionProfile?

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
    @State private var useSSHTunnel: Bool = false
    @State private var sshHost: String = ""
    @State private var sshPort: String = "22"
    @State private var sshUsername: String = ""
    @State private var sshKeyPath: String = ""
    @State private var groupName: String = ""
    @State private var connectionURIInput: String = ""

    @State private var testResultMessage: String?
    @State private var testSucceeded: Bool = false
    @State private var isTesting: Bool = false
    @State private var availableDatabases: [String] = []
    @State private var isFetchingDatabases: Bool = false

    init(existingProfile: ConnectionProfile? = nil) {
        self.existingProfile = existingProfile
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
            _useSSHTunnel = State(initialValue: p.sshTunnel?.isEnabled ?? false)
            _sshHost = State(initialValue: p.sshTunnel?.host ?? "")
            _sshPort = State(initialValue: p.sshTunnel.map { String($0.port) } ?? "22")
            _sshUsername = State(initialValue: p.sshTunnel?.username ?? "")
            _sshKeyPath = State(initialValue: p.sshTunnel?.privateKeyPath ?? "")
            _groupName = State(initialValue: p.groupName ?? "")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(existingProfile == nil ? "New Connection" : "Edit Connection")
                    .font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()

            Divider()

            Form {
                if existingProfile == nil {
                    Section("Quick Import (Optional)") {
                        HStack(spacing: 8) {
                            TextField("mysql://user:pass@host:3306/db or postgresql://...", text: $connectionURIInput)
                                .font(.system(.callout, design: .monospaced))
                                .onSubmit { applyConnectionURI() }
                            Button("Parse URI") {
                                applyConnectionURI()
                            }
                            .disabled(connectionURIInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }

                Section("General") {
                    TextField("Connection Name", text: $name, prompt: Text("Local SQLite"))
                    Picker("Database Type", selection: $kind) {
                        ForEach(DatabaseKind.allCases) { dbKind in
                            Text(dbKind.displayName).tag(dbKind)
                        }
                    }
                    .onChange(of: kind) { _, newValue in
                        if let defaultPort = newValue.defaultPort {
                            port = String(defaultPort)
                        }
                        availableDatabases = []
                        selectedDatabases = []
                        testResultMessage = nil
                    }

                    Picker("Environment", selection: $environment) {
                        ForEach(ConnectionEnvironment.allCases, id: \.self) { env in
                            Text(env.displayName).tag(env)
                        }
                    }

                    Toggle("Read-Only Mode (Blocks INSERT/UPDATE/DELETE/DDL)", isOn: $isReadOnly)
                    TextField("Group (Optional)", text: $groupName, prompt: Text("Work / Local"))
                }

                if kind.isFileBased {
                    Section("SQLite File") {
                        HStack {
                            TextField("File Path", text: $filePath, prompt: Text("/path/to/database.sqlite"))
                            Button("Open...") { pickExistingSQLiteFile() }
                            Button("New...") { pickNewSQLiteFile() }
                        }
                    }
                } else {
                    Section("Server Configuration") {
                        TextField("Host", text: $host)
                        TextField("Port", text: $port)
                        TextField("Username", text: $username)
                        SecureField("Password (Saved in Encrypted Vault)", text: $password)
                        Toggle("Require SSL/TLS", isOn: $useSSL)
                    }

                    Section("Databases (Optional • Multi-Select)") {
                        HStack(spacing: 8) {
                            Text(selectedDatabases.isEmpty ? "None selected (browse all after connect)" : "\(selectedDatabases.count) selected: \(selectedDatabases.joined(separator: ", "))")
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
                                    Label("Fetch Databases", systemImage: "arrow.clockwise")
                                }
                            }
                            .disabled(isFetchingDatabases || !canSubmit)
                        }

                        if !selectableDatabases.isEmpty {
                            HStack {
                                Button("Select User DBs") {
                                    selectedDatabases = selectableDatabases.filter {
                                        !["information_schema", "mysql", "performance_schema", "sys", "template0", "template1"].contains($0.lowercased())
                                    }
                                }
                                .controlSize(.small)
                                Button("Clear") {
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
                            TextField("Optional: add DB name manually...", text: $manualDatabaseInput)
                            Button("Add") {
                                let trimmed = manualDatabaseInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !trimmed.isEmpty && !selectedDatabases.contains(trimmed) {
                                    selectedDatabases.append(trimmed)
                                }
                                manualDatabaseInput = ""
                            }
                            .disabled(manualDatabaseInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }

                    Section("SSH Tunnel") {
                        Toggle("Connect via SSH Tunnel", isOn: $useSSHTunnel)
                        if useSSHTunnel {
                            TextField("SSH Host", text: $sshHost, prompt: Text("bastion.example.com"))
                            TextField("SSH Port", text: $sshPort)
                            TextField("SSH Username", text: $sshUsername, prompt: Text("ubuntu"))
                            HStack {
                                TextField("Private Key (Optional)", text: $sshKeyPath, prompt: Text("~/.ssh/id_ed25519"))
                                Button("Browse...") { pickSSHKeyFile() }
                            }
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
                        Text("Test Connection")
                    }
                }
                .disabled(isTesting || !canSubmit)

                Spacer()

                Button("Save") {
                    Task {
                        let profile = buildProfile()
                        await appState.saveProfile(profile, password: password.isEmpty ? nil : password)
                        dismiss()
                    }
                }
                .disabled(!canSubmit)

                Button("Save & Connect") {
                    Task {
                        let profile = buildProfile()
                        await appState.saveProfile(profile, password: password.isEmpty ? nil : password)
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
        .frame(width: 560, height: 620)
        .onAppear {
            if let existingProfile, password.isEmpty {
                password = appState.savedPassword(for: existingProfile) ?? ""
            }
        }
    }

    private func applyConnectionURI() {
        guard let parsed = ParsedConnectionURI.parse(connectionURIInput) else {
            testSucceeded = false
            testResultMessage = "Unrecognized URI. Expected mysql://, postgresql://, or sqlite path."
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
            if let db = parsed.database, !db.isEmpty {
                selectedDatabases = [db]
            }
            if name.isEmpty {
                name = "\(parsed.kind.displayName) (\(host))"
            }
        }
        testSucceeded = true
        testResultMessage = "Imported fields from connection URI."
    }

    private var canSubmit: Bool {
        if kind.isFileBased {
            return !filePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let hasHost = !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasUser = !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
                privateKeyPath: sshKeyPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : sshKeyPath.trimmingCharacters(in: .whitespacesAndNewlines)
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
            useSSL: useSSL,
            sshTunnel: tunnelConfig,
            groupName: groupName.isEmpty ? nil : groupName,
            createdAt: existingProfile?.createdAt ?? Date(),
            updatedAt: Date()
        )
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
        if profile.kind.isFileBased {
            let result = await appState.testConnection(profile: profile, password: pwd)
            switch result {
            case .success:
                testSucceeded = true
                testResultMessage = "Connection succeeded."
            case .failure(let error):
                testSucceeded = false
                testResultMessage = error.localizedDescription
            }
            return
        }

        let result = await appState.fetchDatabases(profile: profile, password: pwd)
        switch result {
        case .success(let dbs):
            testSucceeded = true
            if !dbs.isEmpty {
                availableDatabases = dbs
                testResultMessage = "Connection succeeded (\(dbs.count) database(s) found)."
            } else {
                testResultMessage = "Connection succeeded."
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
        let result = await appState.fetchDatabases(profile: profile, password: pwd)
        switch result {
        case .success(let dbs):
            availableDatabases = dbs
            testSucceeded = true
            testResultMessage = "Loaded \(dbs.count) database(s)."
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
        panel.message = "Select an existing SQLite database file"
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
        panel.message = "Choose where to create a new SQLite database"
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
        panel.message = "Select an SSH private key file"
        if panel.runModal() == .OK, let url = panel.url {
            sshKeyPath = url.path
        }
    }
}
