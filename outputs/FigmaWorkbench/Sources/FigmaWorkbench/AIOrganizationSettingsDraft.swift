/// A settings form's in-memory draft. It is never encoded or persisted, and the key
/// field only contains text entered during this presentation.
struct AIOrganizationSettingsDraft: Equatable {
    var baseURL: String
    var model: String
    var newKey = ""

    init(settings: AIOrganizationPreferences = AIOrganizationPreferences()) {
        baseURL = settings.baseURL
        model = settings.model
    }

    /// Another window may save settings while this form is opening. Follow that update
    /// only while the form still matches the old configuration; never erase typed input.
    mutating func refreshIfUnedited(from previous: AIOrganizationPreferences, to current: AIOrganizationPreferences) {
        guard baseURL == previous.baseURL, model == previous.model, newKey.isEmpty else { return }
        baseURL = current.baseURL
        model = current.model
    }
}
