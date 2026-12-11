import Foundation
import NaturalLanguage

/// The language of a capture sentence, as an ISO 639-1 code, so tier 1 runs
/// only on sentences its model supports. The family writes English, Russian
/// and Turkmen. Apple's recognizer has no Turkmen and reads it as Turkish, so
/// Turkmen is spotted first by its own letters and common words.
public enum CaptureLanguage {
  /// Letters Turkish doesn't have.
  static let turkmenLetters: Set<Character> = ["ň", "ý", "ä", "ž"]
  /// Common Turkmen money words written without those letters.
  static let turkmenWords: Set<String> = [
    "karz", "karza", "aldym", "berdim", "töledim", "tölädim", "harçladym", "satdym", "gazandym",
    "nagt", "nagtdan", "üçin", "bilen", "men", "bergi", "bergim", "iberdim", "ugratdym", "geçirdim",
    "azyk", "önümleri", "taksi", "kofe", "suw", "çilim", "girdeji", "satyn", "we",
  ]

  public static func detect(_ text: String) -> String? {
    let lowered = text.lowercased()
    let letters = lowered.unicodeScalars.filter { CharacterSet.letters.contains($0) }
    guard !letters.isEmpty else { return nil }

    let cyrillic = letters.filter { (0x0400...0x04FF).contains($0.value) }.count
    if cyrillic * 2 >= letters.count { return "ru" }

    if lowered.contains(where: turkmenLetters.contains) { return "tk" }
    let words = lowered.split { !$0.isLetter }.map(String.init)
    if words.contains(where: turkmenWords.contains) { return "tk" }

    // Short money sentences ("coffee 25 manat") are too short to recognize
    // reliably; the family's other Latin-script language is English.
    let recognizer = NLLanguageRecognizer()
    recognizer.languageHints = [.english: 0.8, .turkish: 0.05, .german: 0.05]
    recognizer.processString(text)
    guard let language = recognizer.dominantLanguage, language != .undetermined else { return "en" }
    return language.rawValue.split(separator: "-").first.map(String.init)
  }
}
