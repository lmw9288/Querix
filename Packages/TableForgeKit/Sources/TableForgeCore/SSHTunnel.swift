import Darwin
import Foundation

public actor SSHTunnel {
    nonisolated public let localPort: Int
    private var process: Process?

    private init(localPort: Int, process: Process) {
        self.localPort = localPort
        self.process = process
    }

    public static func open(
        config: SSHTunnelConfig,
        remoteHost: String,
        remotePort: Int,
        secret: String? = nil
    ) async throws -> SSHTunnel {
        let sshHost = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let sshUser = config.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sshHost.isEmpty, !sshUser.isEmpty else {
            throw DatabaseError.invalidConfiguration("SSH tunnel host and username are required.")
        }

        let localPort = try allocateEphemeralPort()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")

        var args = [
            "-N",
            "-L", "127.0.0.1:\(localPort):\(remoteHost):\(remotePort)",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "ConnectTimeout=10",
            "-o", "ServerAliveInterval=\(max(5, config.serverAliveInterval))",
            "-o", "ServerAliveCountMax=3",
            "-p", String(config.port)
        ]

        if let proxyJump = config.proxyJump?.trimmingCharacters(in: .whitespacesAndNewlines), !proxyJump.isEmpty {
            args.append(contentsOf: ["-J", proxyJump])
        }

        let trimmedSecret = secret?.trimmingCharacters(in: .newlines)
        let hasSecret = !(trimmedSecret?.isEmpty ?? true)
        var askPassURL: URL?

        if hasSecret, let trimmedSecret {
            let scriptURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("tf_askpass_\(UUID().uuidString).sh")
            let escaped = trimmedSecret.replacingOccurrences(of: "'", with: "'\\''")
            let script = "#!/bin/sh\nprintf '%s\\n' '\(escaped)'\n"
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
            askPassURL = scriptURL

            var env = ProcessInfo.processInfo.environment
            env["SSH_ASKPASS"] = scriptURL.path
            env["SSH_ASKPASS_REQUIRE"] = "force"
            env["DISPLAY"] = env["DISPLAY"] ?? "tableforge:0"
            process.environment = env
            args.append(contentsOf: ["-o", "NumberOfPasswordPrompts=1"])
        } else {
            args.append(contentsOf: ["-o", "BatchMode=yes"])
        }

        if let keyPath = config.privateKeyPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !keyPath.isEmpty {
            args.append(contentsOf: ["-i", NSString(string: keyPath).expandingTildeInPath])
        }

        args.append("\(sshUser)@\(sshHost)")
        process.arguments = args

        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = FileHandle.nullDevice

        defer {
            if let askPassURL {
                try? FileManager.default.removeItem(at: askPassURL)
            }
        }

        do {
            AppLogger.shared.info("SSHTunnel", "Opening tunnel 127.0.0.1:\(localPort) -> \(remoteHost):\(remotePort) via \(sshHost):\(config.port)")
            try process.run()
        } catch {
            AppLogger.shared.error("SSHTunnel", "Failed to launch ssh: \(error.localizedDescription)")
            throw DatabaseError.connectionFailed("Failed to launch ssh: \(error.localizedDescription)")
        }

        let deadline = Date().addingTimeInterval(10.0)
        while Date() < deadline {
            if !process.isRunning {
                let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "SSH tunnel exited."
                AppLogger.shared.error("SSHTunnel", "Tunnel failed: \(errMsg)")
                throw DatabaseError.connectionFailed("SSH tunnel failed: \(errMsg)")
            }
            if canConnectLocalPort(localPort) {
                AppLogger.shared.info("SSHTunnel", "Tunnel ready on 127.0.0.1:\(localPort)")
                return SSHTunnel(localPort: localPort, process: process)
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        process.terminate()
        AppLogger.shared.error("SSHTunnel", "Timed out waiting for tunnel on 127.0.0.1:\(localPort)")
        throw DatabaseError.connectionFailed("Timed out waiting for SSH tunnel on local port \(localPort).")
    }

    public func close() {
        if let process, process.isRunning {
            AppLogger.shared.info("SSHTunnel", "Closing tunnel on 127.0.0.1:\(localPort)")
            process.terminate()
        }
        process = nil
    }

    private static func allocateEphemeralPort() throws -> Int {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw DatabaseError.connectionFailed("Unable to allocate local socket for SSH tunnel.")
        }
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            throw DatabaseError.connectionFailed("Unable to bind ephemeral local port for SSH tunnel.")
        }

        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &len)
            }
        }
        guard nameResult == 0 else {
            throw DatabaseError.connectionFailed("Unable to read assigned ephemeral port.")
        }
        return Int(UInt16(bigEndian: addr.sin_port))
    }

    private static func canConnectLocalPort(_ port: Int) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let res = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return res == 0
    }
}
