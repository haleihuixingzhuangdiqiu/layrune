import Foundation
import XCTest
@testable import FigmaWorkbench

final class AppPreferencesGridTests: XCTestCase {
    func testExistingPreferencesWithoutLayoutKeysKeepTheirSavedValuesAndGetDefaults() throws {
        let original = #"{"appearance":"dark","autoCopyExportFolder":false,"automaticPRDPDF":true,"strongDesignAlerts":false,"syncConcurrency":6,"aiExportDirectory":"/tmp/exports","aiAdditionalInstructions":"Run acceptance first","useFigmaWebSignIn":true}"#
        let preferences = try decode(original)
        XCTAssertEqual(preferences.appearance, .dark)
        XCTAssertFalse(preferences.autoCopyExportFolder)
        XCTAssertTrue(preferences.automaticPRDPDF)
        XCTAssertFalse(preferences.strongDesignAlerts)
        XCTAssertEqual(preferences.syncConcurrency, 6)
        XCTAssertEqual(preferences.aiExportDirectory, "/tmp/exports")
        XCTAssertEqual(preferences.aiAdditionalInstructions, "Run acceptance first")
        XCTAssertTrue(preferences.useFigmaWebSignIn)
        XCTAssertEqual(preferences.sectionGridColumns, 0)
        XCTAssertEqual(preferences.sectionCardWidth, 320)
    }

    func testMissingNullAndWrongTypeDisplaySettingsSafelyFallBack() throws {
        for json in ["{}", #"{"sectionGridColumns":null,"sectionCardWidth":null}"#,
                     #"{"sectionGridColumns":"six","sectionCardWidth":[]}"#] {
            let preferences = try decode(json)
            XCTAssertEqual(preferences.sectionGridColumns, 0)
            XCTAssertEqual(preferences.sectionCardWidth, 320)
        }
    }

    func testOutOfRangeDecodedDisplaySettingsClampToSupportedValues() throws {
        let low = try decode(#"{"sectionGridColumns":-5,"sectionCardWidth":0}"#)
        XCTAssertEqual(low.sectionGridColumns, 0)
        XCTAssertEqual(low.sectionCardWidth, 240)
        let high = try decode(#"{"sectionGridColumns":99,"sectionCardWidth":10000}"#)
        XCTAssertEqual(high.sectionGridColumns, 6)
        XCTAssertEqual(high.sectionCardWidth, 520)
    }

    func testNonfiniteDecodedWidthFallsBackInsteadOfBreakingLaterEncoding() throws {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        for value in ["Infinity", "-Infinity", "NaN"] {
            let preferences = try decoder.decode(AppPreferences.self, from: Data("{\"sectionCardWidth\":\"\(value)\"}".utf8))
            XCTAssertEqual(preferences.sectionCardWidth, 320)
            XCTAssertNoThrow(try JSONEncoder().encode(preferences))
        }
    }

    func testFixedColumnsAndRememberedAutomaticSizeSurviveRealJSONRoundTrip() throws {
        var original = AppPreferences()
        original.sectionGridColumns = 5
        original.sectionCardWidth = 440
        original.aiAdditionalInstructions = "Keep my workflow"
        let data = try JSONEncoder().encode(original)
        let restored = try JSONDecoder().decode(AppPreferences.self, from: data)
        XCTAssertEqual(restored.sectionGridColumns, 5)
        XCTAssertEqual(restored.sectionCardWidth, 440)
        XCTAssertEqual(restored.aiAdditionalInstructions, "Keep my workflow")
    }

    private func decode(_ json: String) throws -> AppPreferences {
        try JSONDecoder().decode(AppPreferences.self, from: Data(json.utf8))
    }
}
