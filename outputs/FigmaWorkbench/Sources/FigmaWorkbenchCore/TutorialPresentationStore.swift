import Foundation

/// A one-time welcome marker scoped to the app data root, including isolated test workspaces.
public struct TutorialPresentationStore {
    public let markerURL: URL

    public init(directory: URL) {
        markerURL = directory.appendingPathComponent("tutorial-onboarding.seen")
    }

    /// Claims the first automatic presentation without replacing an existing marker or preferences.
    public func claimAutomaticPresentation() throws -> Bool {
        try FileManager.default.createDirectory(at: markerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try Data("1\n".utf8).write(to: markerURL, options: .withoutOverwriting)
            return true
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            return false
        }
    }
}
