import Foundation
import NIOSSL
import TableForgeCore

public enum TLSConfigBuilder {
    public static func makeConfiguration(for profile: ConnectionProfile) throws -> TLSConfiguration? {
        let mode = profile.effectiveSSLMode
        guard mode != .disable else {
            return nil
        }

        var config = TLSConfiguration.makeClientConfiguration()
        switch mode {
        case .disable:
            return nil
        case .prefer, .require:
            config.certificateVerification = .none
        case .verifyCA:
            config.certificateVerification = .noHostnameVerification
        case .verifyFull:
            config.certificateVerification = .fullVerification
        }

        if let caPath = profile.sslRootCertPath?.trimmingCharacters(in: .whitespacesAndNewlines), !caPath.isEmpty {
            let expanded = (caPath as NSString).expandingTildeInPath
            config.trustRoots = .file(expanded)
        }

        if let certPath = profile.sslClientCertPath?.trimmingCharacters(in: .whitespacesAndNewlines), !certPath.isEmpty {
            let expandedCert = (certPath as NSString).expandingTildeInPath
            let certs = try NIOSSLCertificate.fromPEMFile(expandedCert)
            config.certificateChain = certs.map { .certificate($0) }
        }

        if let keyPath = profile.sslClientKeyPath?.trimmingCharacters(in: .whitespacesAndNewlines), !keyPath.isEmpty {
            let expandedKey = (keyPath as NSString).expandingTildeInPath
            let privateKey = try NIOSSLPrivateKey(file: expandedKey, format: .pem)
            config.privateKey = .privateKey(privateKey)
        }

        return config
    }
}
