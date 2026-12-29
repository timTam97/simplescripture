//
//  PSLexiconText.swift
//  PocketSword
//
//  What the dictionary and the reader's popup change in a lexicon entry's text
//  before showing it, and the parts of an entry they show separately. Every
//  function takes an entry's HTML as `PSContentStore.dictEntry` returns it, and
//  none reads the store.
//
//  GRAMMAR CODES (Robinson, 1,526 entries)
//
//  An entry is lines parted by `<br />`, most of them `<i>Label</i>: value`. The
//  module needs four repairs:
//
//  - 151 entries are only `@LINK V-PXO`. They become the entry they point to.
//  - Capitals inside a word mark the letters a code is made of ("passive
//    depOnent", "ADVerb"), and values start with either case ("Aorist", "second
//    Aorist"). Every label and value becomes a sentence of ordinary words, and
//    "poSessive", in 37 entries, gets its missing letter.
//  - N-OI-IRR reads "Indeclinable PebffJver Noun", "Irregular or Ovoyr Fbpvrgl
//    Impure Form". The three odd words are "CrossWire Bible Society" in ROT13, the
//    publisher's own mark; its credit is in the module's notice. They are taken
//    out, and the entry says what N-OI's says.
//  - "TVM equivalent", the tense, voice and mood number, becomes "Also numbered".
//
//  HEBREW TRANSLITERATIONS
//
//  Strong's writes the letter Sin as "ś". In the module it is an accented omega,
//  "ώûm" for "śûm": 365 of them in 302 entries, all in transliterations and all
//  standing for a Sin. A doubled one is a Sin with a dagesh.
//
//  STRONG'S ENTRIES
//
//  The key, the headword, its transliteration and its pronunciation come first,
//  and a page's header shows those itself. Measured over the store (2026-12-29):
//
//  - All 5,523 Greek entries that have a definition begin
//    `<a name="N">N</a> <b>headword</b> [BETA CODE] {translit} \<i>pron</i>\<br/>`.
//    The other 101 are "Not Used".
//  - 8,672 of the 8,674 Hebrew ones begin
//    `<a name="N"><b>N</b></a><br /> headword<br /> [translit] \<i>pron</i>\<br />`.
//  - 05019 has its transliterations in a `<pronunciation>` before the same
//    pronunciation, and an empty line after it.
//  - 06220 has its pronunciation in the `<pronunciation>`, and the tag closes one
//    letter late: `ash-vawth'F</pronunciation> or 6219` is "ash-vawth'" and "For
//    6219", the way 71 other definitions begin.
//
//  95 Greek definitions name another form in the middle of a sentence, with a
//  pronunciation and a line break after it like the header's.
//

import Foundation

/// One line of a grammar code's entry: "Tense: Second aorist", or a remark with no
/// label ("Attic").
struct GrammarField: Identifiable, Equatable {
    let label: String?
    let value: String

    /// The line as it reads. No entry has the same one twice.
    var id: String { label.map { "\($0): \(value)" } ?? value }
}

/// The repairs to a lexicon entry's text, and the parts of an entry.
enum PSLexiconText {

    // MARK: - Hebrew transliterations

    /// A Strong's Hebrew entry with "ś" where the module has an accented omega.
    static func repairedHebrewTransliteration(_ html: String) -> String {
        html.replacingOccurrences(of: "&#974;", with: "&#347;")
    }

    // MARK: - Grammar codes

    /// A Robinson entry in ordinary words. `target` gives the entry of another code,
    /// for the entries that only point to one. A code it does not have, or codes that
    /// point to each other, leave the entry as it is.
    static func repairedGrammarEntry(_ html: String, target: (String) -> String?) -> String {
        var entry = html
        var followed: Set<String> = []
        while entry.hasPrefix(linkPrefix) {
            let key = entry.dropFirst(linkPrefix.count).trimmingCharacters(in: .whitespaces)
            guard followed.insert(key).inserted, let next = target(key) else { return html }
            entry = next
        }
        return entry
            .replacingOccurrences(of: "PebffJver Noun", with: "Noun of another type")
            .replacingOccurrences(of: "Ovoyr Fbpvrgl ", with: "")
            .replacingOccurrences(of: "Noun of Other type", with: "Noun of another type")
            .replacingOccurrences(of: "poSessive", with: "Possessive")
            .components(separatedBy: grammarLineBreak)
            .map { line in
                let field = grammarField(ofLine: line)
                let value = sentenceCased(field.value)
                guard let label = field.label else { return value }
                let name = label == "TVM equivalent" ? "Also numbered" : sentenceCased(label)
                return "<i>\(name)</i>: \(value)"
            }
            .joined(separator: grammarLineBreak)
    }

    /// The lines of a repaired Robinson entry, in order.
    static func grammarFields(of html: String) -> [GrammarField] {
        html.components(separatedBy: grammarLineBreak)
            .map(grammarField(ofLine:))
            .filter { !$0.value.isEmpty }
    }

    private static let linkPrefix = "@LINK "
    private static let grammarLineBreak = "<br />"
    /// The names among the words of the grammar entries.
    private static let properNames: Set<String> = ["Aeolic", "Aramaic", "Attic", "Hebrew"]

    private static func grammarField(ofLine line: String) -> GrammarField {
        guard line.hasPrefix("<i>"), let end = line.range(of: "</i>: ") else {
            return GrammarField(label: nil, value: line)
        }
        return GrammarField(label: String(line[..<end.lowerBound].dropFirst("<i>".count)),
                            value: String(line[end.upperBound...]))
    }

    /// The text with a capital at its start, on a name and in a code ("G5627"), and
    /// nowhere else.
    private static func sentenceCased(_ text: String) -> String {
        let sentence = text.components(separatedBy: " ").map { word in
            if word.contains(where: \.isNumber) { return word }
            let name = word.capitalized
            return properNames.contains(name) ? name : word.lowercased()
        }
        .joined(separator: " ")
        return sentence.prefix(1).uppercased() + sentence.dropFirst()
    }

    // MARK: - Strong's entries

    /// A Strong's entry from its definition on. An entry with none ("Not Used"), and
    /// HTML that is not a Strong's entry, come back as they are.
    ///
    /// Another form named in a Greek definition keeps its pronunciation, in brackets
    /// instead of backslashes and with no line break after it.
    static func definition(ofStrongsEntry html: String) -> String {
        guard let parts = strongsParts(of: html) else { return html }
        return parts.definition.replacingOccurrences(
            of: #"\\<i>([^<]*)</i>\\\s*<br ?/?>\s*"#,
            with: "(<i>$1</i>) ",
            options: .regularExpression
        )
    }

    /// How a Strong's entry says its word is pronounced, with a comma between two
    /// pronunciations where the module has braces: `{aw-hab'} aw-habe'` is "aw-hab',
    /// aw-habe'". Nil where `definition(ofStrongsEntry:)` changes nothing.
    static func pronunciation(ofStrongsEntry html: String) -> String? {
        guard let parts = strongsParts(of: html) else { return nil }
        // The comma goes after a bracket that closes with the brace:
        // `{yek-ol-yaw'(-hoo}) yek-ee-leh-yaw'`.
        return plainText(of: parts.pronunciation).replacingOccurrences(
            of: #"\{([^}]*)\}(\)*)"#,
            with: "$1$2,",
            options: .regularExpression
        )
    }

    /// Everything up to the end of the first pronunciation and the breaks after it.
    /// Beta code writes a grave accent as a backslash (`[EI) DE\ MH/…]`), so the
    /// pronunciation is found by its `\<i>` and not by the backslash alone.
    private static let strongsHeader = try? NSRegularExpression(
        pattern: #"^<a name="\d+">.*?"#
            + #"(?:\\<i>([^<]*)</i>\\|<pronunciation>([^<]*)</pronunciation>)"#
            + #"(?:\s|<br ?/?>)*"#,
        options: .dotMatchesLineSeparators
    )

    private static func strongsParts(of html: String) -> (pronunciation: String, definition: String)? {
        // 06220, where the tag took the first letter of "For".
        let entry = html.replacingOccurrences(of: "F</pronunciation> or ",
                                              with: "</pronunciation> For ")
        let whole = NSRange(entry.startIndex..., in: entry)
        guard let match = strongsHeader?.firstMatch(in: entry, range: whole),
              let header = Range(match.range, in: entry),
              let pronunciation = Range(match.range(at: 1), in: entry)
                ?? Range(match.range(at: 2), in: entry) else { return nil }
        return (String(entry[pronunciation]), String(entry[header.upperBound...]))
    }

    // MARK: - Copying

    /// An entry as text, a line for each line the screen draws.
    static func plainText(of html: String) -> String {
        PSEntryDocumentBuilder.build(html: html).blocks
            .map { block in
                block.runs.map(\.text).joined()
                    .split(whereSeparator: \.isWhitespace)
                    .joined(separator: " ")
            }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}
