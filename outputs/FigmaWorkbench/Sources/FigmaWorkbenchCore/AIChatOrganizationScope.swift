import Foundation

/// Resolves a chat reply against the conversation's fixed scope, never the latest UI selection.
public enum AIChatOrganizationScope {
    public enum Resolution: Equatable, Sendable {
        case items([String])
        /// A general conversation has no implicit design target. Ask the user to select one.
        case requiresSelection
    }

    public enum ScopeError: Error, Equatable, Sendable {
        case unknownConversationProject
        case differentProject
        case invalidScope
        case unavailableItems
    }

    public static func resolve(conversationProjectID: String?, currentProjectID: String,
                               contextItemIDs: [String], availableItemIDs: [String]) throws -> Resolution {
        guard let conversationProjectID, validID(conversationProjectID) else {
            throw ScopeError.unknownConversationProject
        }
        guard validID(currentProjectID), contextItemIDs.count <= 20,
              contextItemIDs.allSatisfy(validID), Set(contextItemIDs).count == contextItemIDs.count else {
            throw ScopeError.invalidScope
        }
        guard conversationProjectID.utf8.elementsEqual(currentProjectID.utf8) else {
            throw ScopeError.differentProject
        }
        guard !contextItemIDs.isEmpty else { return .requiresSelection }
        let available = Set(availableItemIDs)
        guard contextItemIDs.allSatisfy(available.contains) else { throw ScopeError.unavailableItems }
        return .items(contextItemIDs)
    }

    private static func validID(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && value.unicodeScalars.count <= 256
            && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}
