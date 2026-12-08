import Foundation
import CryptoKit

/// Persists the most recent overview snapshot and recently viewed task detail
/// frames per authenticated server so cold launches render immediately while
/// live sync validates and catches up in the background.
final class ClientSnapshotCache: @unchecked Sendable {
    struct CachedOverview {
        let data: Data
        let etag: String?
    }

    static let shared = ClientSnapshotCache()

    private let root: URL?
    private let maxDetails: Int
    private let maxOverviewBytes: Int
    private let maxDetailBytes: Int
    private let queue = DispatchQueue(label: "dev.friday.snapshot-cache", qos: .utility)

    init(
        root: URL? = nil,
        maxDetails: Int = 8,
        maxOverviewBytes: Int = 12 * 1024 * 1024,
        maxDetailBytes: Int = 6 * 1024 * 1024
    ) {
        if let root {
            self.root = root
        } else {
            self.root = try? FileManager.default
                .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("Friday/Clients", isDirectory: true)
                .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Friday", isDirectory: true)
                .appendingPathComponent("snapshot-cache", isDirectory: true)
        }
        self.maxDetails = max(1, maxDetails)
        self.maxOverviewBytes = maxOverviewBytes
        self.maxDetailBytes = maxDetailBytes
    }

    static func scopeKey(server: String, token: String) -> String {
        sha256(server + "\n" + token)
    }

    private static func sha256(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func scopeDirectory(server: String, token: String) -> URL? {
        guard let root, !server.isEmpty, !token.isEmpty else { return nil }
        return root.appendingPathComponent(Self.scopeKey(server: server, token: token), isDirectory: true)
    }

    private func detailURL(id: String, in scopeDir: URL) -> URL {
        scopeDir.appendingPathComponent("details", isDirectory: true)
            .appendingPathComponent(Self.sha256(id) + ".json")
    }

    private func ensureDirectory(_ directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = directory
        try? mutable.setResourceValues(values)
    }

    private func writeProtected(_ data: Data, to url: URL) throws {
        try ensureDirectory(url.deletingLastPathComponent())
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: [.atomic])
        #endif
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func loadOverview(server: String, token: String) -> CachedOverview? {
        guard let dir = scopeDirectory(server: server, token: token) else { return nil }
        let file = dir.appendingPathComponent("overview.json")
        guard let data = try? Data(contentsOf: file), !data.isEmpty, data.count <= maxOverviewBytes else { return nil }
        let etag = (try? String(contentsOf: dir.appendingPathComponent("overview.etag"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return CachedOverview(data: data, etag: etag?.isEmpty == true ? nil : etag)
    }

    func saveOverview(_ data: Data, etag: String?, server: String, token: String) {
        guard !data.isEmpty, data.count <= maxOverviewBytes,
              let dir = scopeDirectory(server: server, token: token) else { return }
        queue.async { [self] in
            do {
                try writeProtected(data, to: dir.appendingPathComponent("overview.json"))
                let etagFile = dir.appendingPathComponent("overview.etag")
                if let etag, !etag.isEmpty {
                    try writeProtected(Data(etag.utf8), to: etagFile)
                } else {
                    try? FileManager.default.removeItem(at: etagFile)
                }
            } catch {}
        }
    }

    func loadDetail(_ id: String, server: String, token: String) -> Data? {
        guard let dir = scopeDirectory(server: server, token: token) else { return nil }
        let file = detailURL(id: id, in: dir)
        guard let data = try? Data(contentsOf: file), !data.isEmpty, data.count <= maxDetailBytes else { return nil }
        return data
    }

    func saveDetail(_ data: Data, id: String, server: String, token: String) {
        guard !data.isEmpty, data.count <= maxDetailBytes,
              let dir = scopeDirectory(server: server, token: token) else { return }
        queue.async { [self] in
            do {
                let detailsDir = dir.appendingPathComponent("details", isDirectory: true)
                try writeProtected(data, to: detailURL(id: id, in: dir))
                pruneDetails(in: detailsDir)
            } catch {}
        }
    }

    func removeDetail(_ id: String, server: String, token: String) {
        guard let dir = scopeDirectory(server: server, token: token) else { return }
        queue.async { [self] in
            try? FileManager.default.removeItem(at: detailURL(id: id, in: dir))
        }
    }

    func retainDetails(ids: Set<String>, server: String, token: String) {
        guard let dir = scopeDirectory(server: server, token: token) else { return }
        let keepNames = Set(ids.map { Self.sha256($0) + ".json" })
        queue.async {
            let detailsDir = dir.appendingPathComponent("details", isDirectory: true)
            guard let files = try? FileManager.default.contentsOfDirectory(at: detailsDir, includingPropertiesForKeys: nil) else { return }
            for file in files where !keepNames.contains(file.lastPathComponent) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    func clear(server: String, token: String) {
        guard let dir = scopeDirectory(server: server, token: token) else { return }
        queue.async {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    func waitUntilFlushed() {
        queue.sync {}
    }

    private func pruneDetails(in directory: URL) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]),
              files.count > maxDetails else { return }
        let sorted = files.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lDate > rDate
        }
        for stale in sorted.dropFirst(maxDetails) {
            try? fm.removeItem(at: stale)
        }
    }
}
