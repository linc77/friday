import Foundation
import CryptoKit

/// Persists the most recent `/api/state` snapshot per authenticated server so
/// cold launches render immediately while live sync catches up in the background.
final class ClientSnapshotCache: @unchecked Sendable {
    static let shared = ClientSnapshotCache()

    private let root: URL?
    private let maxBytes: Int
    private let queue = DispatchQueue(label: "dev.friday.snapshot-cache", qos: .utility)

    init(root: URL? = nil, maxBytes: Int = 8 * 1024 * 1024) {
        if let root {
            self.root = root
        } else {
            self.root = try? FileManager.default
                .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("Friday/Clients", isDirectory: true)
                .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Friday", isDirectory: true)
                .appendingPathComponent("snapshot-cache", isDirectory: true)
        }
        self.maxBytes = maxBytes
    }

    private static func sha256(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func fileURL(server: String, token: String) -> URL? {
        guard let root, !server.isEmpty, !token.isEmpty else { return nil }
        return root
            .appendingPathComponent(Self.sha256(server + "\n" + token), isDirectory: true)
            .appendingPathComponent("state.json")
    }

    func load(server: String, token: String) -> Data? {
        guard let url = fileURL(server: server, token: token),
              let data = try? Data(contentsOf: url),
              !data.isEmpty, data.count <= maxBytes else { return nil }
        return data
    }

    func save(_ data: Data, server: String, token: String) {
        guard !data.isEmpty, data.count <= maxBytes,
              let url = fileURL(server: server, token: token) else { return }
        queue.async {
            do {
                let dir = url.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                var mutableDir = dir
                try? mutableDir.setResourceValues(values)
                #if os(iOS)
                try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                #else
                try data.write(to: url, options: [.atomic])
                #endif
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            } catch {}
        }
    }
}
