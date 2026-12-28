import SwiftUI
import XCTest
@testable import Relatably

final class LocalizationTests: XCTestCase {
    private let languages = [
        "ar", "bn", "ca", "cs", "da", "de", "el", "en", "es", "es-MX",
        "fi", "fr", "fr-CA", "gu", "he", "hi", "hr", "hu", "id", "it",
        "ja", "kn", "ko", "ml", "mr", "ms", "nb", "nl", "or", "pa",
        "pl", "pt-BR", "pt-PT", "ro", "ru", "sk", "sl", "sv", "ta", "te",
        "th", "tr", "uk", "ur", "vi", "zh-Hans", "zh-Hant",
    ]

    private func resources(_ language: String) throws -> Bundle {
        let url = try XCTUnwrap(Bundle.main.resourceURL).appendingPathComponent("\(language).lproj")
        return try XCTUnwrap(Bundle(url: url), language)
    }

    private func strings(_ language: String) throws -> [String: String] {
        let url = try XCTUnwrap(resources(language).url(forResource: "Localizable", withExtension: "strings"))
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        return try XCTUnwrap(plist as? [String: String], language)
    }

    func testBundledLanguagesMatchEnglishKeysAndPlaceholders() throws {
        let english = try strings("en")
        XCTAssertNotNil(english["Everyone gets the same daily question in English."])
        XCTAssertNotNil(english["Tap ⋯ on any answer to hide or report it"])
        for language in languages {
            let table = try strings(language)
            XCTAssertEqual(Set(table.keys), Set(english.keys), language)
            for (key, value) in table {
                let source = try XCTUnwrap(english[key])
                XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(language) \(key)")
                XCTAssertEqual(value.components(separatedBy: "%@").count, source.components(separatedBy: "%@").count, "\(language) \(key)")
                XCTAssertFalse(value.replacingOccurrences(of: "%@", with: "").contains("%"), "\(language) \(key)")
            }
        }
    }

    @MainActor
    func testConsentPreservesAgeAndBothProductionLinksInEveryLanguage() async throws {
        for language in languages {
            let bundle = try resources(language)
            let consent = TosGate<EmptyView>.finePrintString(bundle: bundle)
            let text = String(consent.characters)
            XCTAssertTrue(text.contains("18"), language)
            XCTAssertTrue(text.contains(String(localized: "I AGREE", bundle: bundle)), language)
            XCTAssertEqual(Set(consent.runs.compactMap { $0.link?.absoluteString }),
                           [MeViewModel.tosURL, MeViewModel.privacyURL], language)
        }
    }

    func testLowerBoundKeepsDigitsAndPlusTogetherInRightToLeftText() throws {
        for language in ["ar", "he", "ur"] {
            let bundle = try resources(language)
            let lowerBound = "100+"
            let votes = String(localized: "\(lowerBound) VOTES", bundle: bundle)
            XCTAssertTrue(votes.contains("\u{2066}100+\u{2069}"), language)
        }
    }

    func testAllLanguageTablesAreBundled() {
        let locales = Set(Bundle.main.localizations).subtracting(["Base"])
        XCTAssertEqual(locales, Set(languages))
    }

    func testPlayerTextStaysLiteralInEveryLanguage() throws {
        let answer = "  50% %@ **unchanged** 🌮  "
        for language in languages {
            let bundle = try resources(language)
            let title = String(localized: "Hide or report \"\(answer)\"", bundle: bundle)
            XCTAssertTrue(title.contains(answer), language)
        }
    }
}
