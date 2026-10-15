import Foundation
import CryptoKit

public struct SyncCheckpoint: Codable, Equatable, Sendable {
    public var fileKey: String
    public var version: String
    public var completed: Int
    public var total: Int
    public var status: String
    public var updatedAt: Date
    public var errorCode: String?
    public init(fileKey: String, version: String, completed: Int = 0, total: Int, status: String = "reading", errorCode: String? = nil) {
        self.fileKey = fileKey; self.version = version; self.completed = completed; self.total = total
        self.status = status; self.errorCode = errorCode; updatedAt = Date()
    }
}

/// Progress is diagnostic only: resume ALWAYS discovers the current remote version
/// and validates every cached batch. It never promotes an interrupted tree to complete.
public struct SyncCheckpointStore: Sendable {
    let directory: URL
    public init(downloadDirectory: URL) { directory = downloadDirectory.appendingPathComponent("checkpoints", isDirectory: true) }
    public func save(_ checkpoint: SyncCheckpoint) throws {
        let fm = FileManager.default
        let parent = directory.deletingLastPathComponent()
        if fm.fileExists(atPath: parent.path), try fm.attributesOfItem(atPath: parent.path)[.type] as? FileAttributeType != .typeDirectory { return }
        if fm.fileExists(atPath: directory.path), try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType != .typeDirectory { return }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else { return }
        let key = SHA256.hash(data: Data(checkpoint.fileKey.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent(key).appendingPathExtension("json")
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(checkpoint).write(to: file, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    public func pending() throws -> [SyncCheckpoint] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
            .filter { $0.pathExtension == "json" && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .compactMap { try? decoder.decode(SyncCheckpoint.self, from: Data(contentsOf: $0)) }
            .filter { $0.status != "complete" }.sorted { $0.updatedAt > $1.updatedAt }
    }
}
