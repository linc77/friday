import Foundation
import CryptoKit

/// Persists the most recent `/api/state` snapshot and ETag per authenticated server
/// so cold launches render immediately and unchanged reconnects short-circuit with 304.
final class ClientSnapshotCache: @unchecked Sendable {
    struct CachedState {
        let data: Data
        let etag: String?
    }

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

    private func scopeDirectory(server: String, token: String) -> URL? {
        guard let root, !server.isEmpty, !token.isEmpty else { return nil }
        return root.appendingPathComponent(Self.sha256(server + "\n" + token), isDirectory: true)
    }

    func load(server: String, token: String) -> CachedState? {
        guard let dir = scopeDirectory(server: server, token: token),
              let data = try? Data(contentsOf: dir.appendingPathComponent("state.json")),
              !data.isEmpty, data.count <= maxBytes else { return nil }
        let etag = (try? String(contentsOf: dir.appendingPathComponent("state.etag"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return CachedState(data: data, etag: etag?.isEmpty == true ? nil : etag)
    }

    func save(_ data: Data, etag: String?, server: String, token: String) {
        guard !data.isEmpty, data.count <= maxBytes,
              let dir = scopeDirectory(server: server, token: token) else { return }
        queue.async {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                var mutableDir = dir
                try? mutableDir.setResourceValues(values)
                try self.writeProtected(data, to: dir.appendingPathComponent("state.json"))
                let etagURL = dir.appendingPathComponent("state.etag")
                if let etag, !etag.isEmpty {
                    try self.writeProtected(Data(etag.utf8), to: etagURL)
                } else {
                    try? FileManager.default.removeItem(at: etagURL)
                }
            } catch {}
        }
    }

    private func writeProtected(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: [.atomic])
        #endif
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
