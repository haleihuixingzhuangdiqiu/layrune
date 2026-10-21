import Foundation
import Combine

/// Memory-only drafts are scoped by AppModel to project + section. Browsing,
/// Cancel, tab changes and sheet dismissal never implicitly write notes.
@MainActor
final class NotesEditingSession: ObservableObject {
    @Published var draft: String
    @Published private(set) var saved: String
    @Published private(set) var editing = false
    @Published private(set) var saveFailed = false
    var isDirty: Bool { draft != saved }
    init(notes: String) { draft = notes; saved = notes }
    func begin() { editing = true; saveFailed = false }
    func cancel() { editing = false; saveFailed = false }
    func discard() { draft = saved; editing = false; saveFailed = false }
    func refresh(notes: String) {
        guard !editing, !isDirty, notes != saved else { return }
        saved = notes; draft = notes
    }
    @discardableResult
    func save(currentNotes: String, write: (String) -> Bool) -> Bool {
        guard editing else { return false }
        guard currentNotes == saved else { saveFailed = true; return false }
        guard !isDirty || write(draft) else { saveFailed = true; return false }
        saved = draft; editing = false; saveFailed = false
        return true
    }
}
