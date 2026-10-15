import Foundation

/// Builds an all-or-nothing local patch. Remote source nodes and development state are never edited.
public enum AIOrganizationApplication {
    public static func patches(suggestions: [AIOrganizationSuggestion], baseline: [AIOrganizationItem],
                               current: [AIOrganizationItem], progress: [String: ModuleProgress]) throws -> [String: ModuleProgress] {
        guard !suggestions.isEmpty, Set(baseline.map(\.id)).count == baseline.count,
              Set(current.map(\.id)).count == current.count else { throw AIOrganizationError.invalidInput }
        let originals = Dictionary(uniqueKeysWithValues: baseline.map { ($0.id, $0) })
        let fresh = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        var seen = Set<String>()
        var result: [String: ModuleProgress] = [:]
        for suggestion in suggestions {
            guard seen.insert(suggestion.id).inserted else { throw AIOrganizationError.duplicateSuggestion }
            guard let before = originals[suggestion.itemID], let item = fresh[suggestion.itemID] else {
                throw AIOrganizationError.staleInput
            }
            // The source evidence reviewed by the user must still describe the same design.
            guard before.sourceTitle.utf8.elementsEqual(item.sourceTitle.utf8),
                  before.sourceText.utf8.elementsEqual(item.sourceText.utf8) else { throw AIOrganizationError.staleInput }
            try AIOrganizationValidator.validate(suggestion, against: before, dimensions: AIOrganizationDimension.allCases)
            try AIOrganizationValidator.validate(suggestion, against: item, dimensions: AIOrganizationDimension.allCases)
            let stored = progress[suggestion.itemID] ?? ModuleProgress()
            guard value(suggestion.dimension, in: stored).utf8.elementsEqual(suggestion.before.utf8) else {
                throw AIOrganizationError.staleInput
            }
            var patch = result[suggestion.itemID] ?? stored
            try set(suggestion.after, dimension: suggestion.dimension, in: &patch)
            result[suggestion.itemID] = patch
        }
        return result
    }

    /// Undo only fields this batch touched; later status/flag edits survive.
    public static func undo(suggestions: [AIOrganizationSuggestion], progress: [String: ModuleProgress]) throws -> [String: ModuleProgress] {
        guard !suggestions.isEmpty else { throw AIOrganizationError.invalidInput }
        var seen = Set<String>()
        var result: [String: ModuleProgress] = [:]
        for suggestion in suggestions {
            guard seen.insert(suggestion.id).inserted else { throw AIOrganizationError.duplicateSuggestion }
            guard let stored = progress[suggestion.itemID] else { throw AIOrganizationError.staleInput }
            if suggestion.dimension == .platformTags {
                guard stored.platformTags == (try AIOrganizationValidator.platformTags(from: suggestion.after)) else { throw AIOrganizationError.staleInput }
            } else if !value(suggestion.dimension, in: stored).utf8.elementsEqual(suggestion.after.utf8) {
                throw AIOrganizationError.staleInput
            }
            var patch = result[suggestion.itemID] ?? stored
            // `before` is a local snapshot, so restore legacy tags as well as current options.
            if suggestion.dimension == .platformTags {
                guard let tags = try? JSONDecoder().decode([String].self, from: Data(suggestion.before.utf8)) else {
                    throw AIOrganizationError.invalidResponse
                }
                patch.platformTags = tags
            } else { try set(suggestion.before, dimension: suggestion.dimension, in: &patch) }
            result[suggestion.itemID] = patch
        }
        return result
    }

    private static func value(_ dimension: AIOrganizationDimension, in record: ModuleProgress) -> String {
        AIOrganizationValidator.value(for: dimension, in: AIOrganizationItem(id: "local", sourceTitle: "local",
            localTitle: record.localTitle, summary: record.materialSummary, platformTags: record.platformTags,
            notes: record.notes, sourceText: ""))
    }

    private static func set(_ text: String, dimension: AIOrganizationDimension, in record: inout ModuleProgress) throws {
        switch dimension {
        case .title: record.localTitle = text
        case .summary: record.materialSummary = text
        case .handoffNotes: record.notes = text
        case .platformTags: record.platformTags = try AIOrganizationValidator.platformTags(from: text)
        }
    }
}
