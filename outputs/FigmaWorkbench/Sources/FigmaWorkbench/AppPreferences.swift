import Foundation
import SwiftUI
import FigmaWorkbenchCore

enum FigmanAppearance: String, Codable, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { switch self { case .system: return L10n.tr("跟随系统", "System"); case .light: return L10n.tr("浅色", "Light"); case .dark: return L10n.tr("深色", "Dark") } }
    var colorScheme: ColorScheme? { switch self { case .system: return nil; case .light: return .light; case .dark: return .dark } }
}

struct AppPreferences: Codable {
    var appearance: FigmanAppearance = .system
    var autoCopyExportFolder = true
    var automaticPRDPDF = false
    var strongDesignAlerts = true
    var syncConcurrency = 4
    var aiExportDirectory: String?
    var screenshotDirectory: String?
    var aiPromptTemplate: String = AIInstructionTemplate.defaultTemplate
    var aiAdditionalInstructions: String = ""
    var useFigmaWebSignIn = false
    /// Zero selects automatic layout; fixed counts are targets that adapt to window width.
    var sectionGridColumns = 0
    /// Remembered independently of fixed columns, so returning to Auto keeps the chosen size.
    var sectionCardWidth: Double = SectionGridLayout.defaultCardWidth

    init() {}
    enum CodingKeys: String, CodingKey { case appearance, autoCopyExportFolder, automaticPRDPDF, strongDesignAlerts, syncConcurrency, aiExportDirectory, screenshotDirectory, aiPromptTemplate, aiAdditionalInstructions, useFigmaWebSignIn, sectionGridColumns, sectionCardWidth }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        appearance = try c.decodeIfPresent(FigmanAppearance.self, forKey: .appearance) ?? .system
        autoCopyExportFolder = try c.decodeIfPresent(Bool.self, forKey: .autoCopyExportFolder) ?? true
        automaticPRDPDF = try c.decodeIfPresent(Bool.self, forKey: .automaticPRDPDF) ?? false
        strongDesignAlerts = try c.decodeIfPresent(Bool.self, forKey: .strongDesignAlerts) ?? true
        syncConcurrency = min(8, max(1, try c.decodeIfPresent(Int.self, forKey: .syncConcurrency) ?? 4))
        aiExportDirectory = try c.decodeIfPresent(String.self, forKey: .aiExportDirectory)
        screenshotDirectory = try c.decodeIfPresent(String.self, forKey: .screenshotDirectory)
        aiPromptTemplate = try c.decodeIfPresent(String.self, forKey: .aiPromptTemplate) ?? AIInstructionTemplate.defaultTemplate
        aiAdditionalInstructions = try c.decodeIfPresent(String.self, forKey: .aiAdditionalInstructions) ?? ""
        useFigmaWebSignIn = try c.decodeIfPresent(Bool.self, forKey: .useFigmaWebSignIn) ?? false
        // An absent or malformed optional display preference must not discard saved settings.
        sectionGridColumns = SectionGridLayout.normalizedColumns((try? c.decode(Int.self, forKey: .sectionGridColumns)) ?? 0)
        sectionCardWidth = SectionGridLayout.normalizedCardWidth((try? c.decode(Double.self, forKey: .sectionCardWidth)) ?? SectionGridLayout.defaultCardWidth)
    }
}
