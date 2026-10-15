import Foundation

/// A named loading choice, not a second copy of development progress.
public struct LoadingGroup: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var scopes: [String: FileFocusScope]
    public init(id: String = UUID().uuidString, name: String, scopes: [String: FileFocusScope]) {
        self.id = id; self.name = name; self.scopes = scopes
    }
}

/// Keeps inactive observations on disk. Selecting a group never downloads the
/// other groups or copies/rewrites their shared statuses, notes, PRDs or history.
public struct LoadingGroupCache: Sendable {
    public let directory: URL
    public init(directory: URL) { self.directory = directory.appendingPathComponent("LoadingGroups", isDirectory: true) }
    private struct Observation: Codable { var snapshots: [String: FileSnapshot]; var baselines: [String: FileSnapshot] }
    private func url(_ id: String) throws -> URL {
        guard UUID(uuidString: id) != nil else { throw WorkbenchCoreError.invalidWorkspace("Invalid loading group identifier") }
        return directory.appendingPathComponent(id).appendingPathExtension("json")
    }
    public func save(_ state: WorkspaceState, groupID: String) throws {
        let file = try url(groupID)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(Observation(snapshots: state.snapshots, baselines: state.lastCompleteSnapshots)).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    public func selecting(_ group: LoadingGroup, from current: WorkspaceState) throws -> WorkspaceState {
        let file = try url(group.id)
        let observation: Observation?
        // Most overlapping group switches can be served by the already loaded tree.
        // Do not decode a second snapshot/baseline payload unless it is actually needed.
        let needsStoredObservation = group.scopes.contains { key, scope in
            !scope.isEmpty && current.snapshots[key]?.canRestrict(to: scope) != true
        }
        if needsStoredObservation && FileManager.default.fileExists(atPath: file.path) {
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            observation = try decoder.decode(Observation.self, from: Data(contentsOf: file))
        } else { observation = nil }
        var result = current
        result.snapshots = [:]; result.lastCompleteSnapshots = [:]; result.incompleteSnapshots = [:]
        for (key, scope) in group.scopes where !scope.isEmpty {
            // Prefer a currently held observation only when it covers the entire requested scope.
            // Do not merge trees from different versions into a fabricated complete snapshot.
            let live = current.snapshots[key]
            let source = live?.canRestrict(to: scope) == true ? live : observation?.snapshots[key]
            guard let source else { continue }
            let coverage = source.availableFocusScope(for: scope)
            let restricted = try source.restricted(to: coverage)
            result.snapshots[key] = restricted
            let baseline = live?.canRestrict(to: scope) == true ? current.lastCompleteSnapshots[key] : observation?.baselines[key]
            if let baseline { result.lastCompleteSnapshots[key] = try baseline.restricted(to: baseline.availableFocusScope(for: coverage)) }
        }
        return result
    }
}
