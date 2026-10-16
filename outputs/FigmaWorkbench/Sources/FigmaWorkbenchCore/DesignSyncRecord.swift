import Foundation

/// Transport state is separate from unread changes and development review.
public enum DesignSyncOperation: String, Codable, Sendable {
    case checking, syncing
}

public enum DesignSyncOutcome: String, Codable, Sendable {
    case succeeded, failed, cancelled, incomplete
}

/// Contains only local timestamps and scope identity; never errors or credentials.
public struct DesignSyncRecord: Codable, Sendable, Equatable {
    public var lastCheckedAt: Date?
    public var lastSyncedAt: Date?
    public var lastOperation: DesignSyncOperation?
    public var lastOutcome: DesignSyncOutcome?
    public var finishedAt: Date?
    public var scopeIdentity: String

    public init(lastCheckedAt: Date? = nil, lastSyncedAt: Date? = nil,
                lastOperation: DesignSyncOperation? = nil, lastOutcome: DesignSyncOutcome? = nil,
                finishedAt: Date? = nil, scopeIdentity: String = "") {
        self.lastCheckedAt = lastCheckedAt; self.lastSyncedAt = lastSyncedAt
        self.lastOperation = lastOperation; self.lastOutcome = lastOutcome
        self.finishedAt = finishedAt; self.scopeIdentity = scopeIdentity
    }
}
