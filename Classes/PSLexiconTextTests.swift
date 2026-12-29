//
//  PSLexiconTextTests.swift
//  SimpleScriptureTests
//
//  The repairs to a lexicon entry's text and the parts of an entry, over every
//  entry of the three bundled lexicons. The store has no converter any more, so
//  the counts here do not move by themselves: they were measured 2026-12-29, and
//  another number means the functions do something else.
//

import XCTest
@testable import SimpleScripture

final class PSLexiconTextTests: XCTestCase {

    // MARK: - The bundled entries

    private struct Entry {
        let key: String
        let html: String
    }

    /// Read once. With each test reading them again the class took 32 s in a debug
    /// build on a Mac, and takes 11 s this way.
    private static var read: [String: [Entry]] = [:]

    private func entries(_ module: String) throws -> [Entry] {
        if let entries = Self.read[module] { return entries }
        let store = try XCTUnwrap(PSContentStore.shared, "the content store did not open")
        let entries = try store.dictKeys(module: module).map { key in
            Entry(key: key, html: try XCTUnwrap(store.dictEntry(module: module, key: key), key))
        }
        Self.read[module] = entries
        return entries
    }

    private func entry(_ module: String, _ key: String) throws -> String {
        try XCTUnwrap(PSContentStore.shared?.dictEntry(module: module, key: key), key)
    }

    /// The entries as the app has them, with the store's mistakes put right.
    private static var readShown: [String: [Entry]] = [:]

    private func shownEntries(_ module: String) throws -> [Entry] {
        if let entries = Self.readShown[module] { return entries }
        let shown = try entries(module).map { Entry(key: $0.key, html: try shownEntry(module, $0.key)) }
        Self.readShown[module] = shown
        return shown
    }

    private func shownEntry(_ module: String, _ key: String) throws -> String {
        try XCTUnwrap(PSContentReader.entry(module: module, key: key), key)
    }

    private func repairedGrammar(_ key: String) throws -> String {
        repaired(try entry("Robinson", key))
    }

    private func repaired(_ html: String) -> String {
        PSLexiconText.repairedGrammarEntry(html) {
            PSContentStore.shared?.dictEntry(module: "Robinson", key: $0)
        }
    }

    private func isMatch(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    // MARK: - Hebrew

    /// Every accented omega stands for a Sin, and nothing else in an entry changes.
    func testEverySinIsWrittenAsOne() throws {
        var changed = 0, letters = 0
        for entry in try entries("StrongsRealHebrew") {
            let repaired = PSLexiconText.repairedHebrewTransliteration(entry.html)
            XCTAssertFalse(repaired.contains("&#974;"), entry.key)
            XCTAssertEqual(repaired.replacingOccurrences(of: "&#347;", with: "&#974;"), entry.html)
            guard repaired != entry.html else { continue }
            changed += 1
            let parts = entry.html.components(separatedBy: "&#974;")
            letters += parts.count - 1
            // All between the brackets, after a headword that has the letter.
            XCTAssertTrue(parts[0].contains("["), entry.key)
            XCTAssertFalse(parts.dropFirst().dropLast().contains { $0.contains("]") }, entry.key)
            XCTAssertTrue(parts[0].contains("&#1474;"), entry.key)
        }
        XCTAssertEqual(changed, 302)
        XCTAssertEqual(letters, 365)
        let reader = PSContentReader.shared
        let entry = try XCTUnwrap(reader.dictionaryEntry(module: "StrongsRealHebrew", key: "07761"))
        XCTAssertEqual(PSInfoPopupContent.parseStrongsLexeme(fromRenderedEntry: entry).transliteration,
                       "śûm")
    }

    /// The module's braces are commas (`HebrewLexiconCommas`), in 6,473 entries.
    func testNoHebrewEntryIsShownWithABrace() throws {
        let isBraced = { (html: String) in html.contains("{") || html.contains("}") }
        XCTAssertEqual(try entries("StrongsRealHebrew").filter { isBraced($0.html) }.count, 6_473)
        XCTAssertEqual(try shownEntries("StrongsRealHebrew").filter { isBraced($0.html) }.map(\.key), [])
    }

    // MARK: - Greek

    /// Greek entries have braces around their transliterations, and nothing to
    /// repair.
    func testAGreekEntryIsShownAsItIsStored() throws {
        let changed = try entries("StrongsRealGreek").filter {
            PSContentReader.entry(module: "StrongsRealGreek", key: $0.key) != $0.html
        }
        XCTAssertEqual(changed.map(\.key), [])
    }

    // MARK: - Grammar codes

    func testEveryGrammarEntryReadsAsOrdinaryWords() throws {
        let all = try entries("Robinson")
        XCTAssertEqual(all.count, 1_526)

        var wrong: [String] = []
        var pointers = 0, reworded = 0, lines = 0
        for entry in all {
            let html = repaired(entry.html)
            let fields = PSLexiconText.grammarFields(of: html)
            let text = PSLexiconText.plainText(of: html)
            let isRight = !html.contains("@LINK")
                && !html.contains("TVM")
                && !isMatch(text, #"\p{L}\p{Lu}"#)
                && repaired(html) == html
                && !fields.isEmpty
                && Set(fields.map(\.id)).count == fields.count
                && fields.allSatisfy { field in
                    field.label != "" && isMatch(field.value, #"^\p{Lu}[^<>&]*$"#)
                }
                // The table and the popup say the same.
                && fields.map(\.id).joined(separator: "\n") == text
            if !isRight { wrong.append(entry.key) }

            lines += fields.count
            if entry.html.hasPrefix("@LINK") {
                pointers += 1
            } else if fields.map(\.value) != PSLexiconText.grammarFields(of: entry.html).map(\.value) {
                reworded += 1
            }
        }
        XCTAssertEqual(wrong, [])
        XCTAssertEqual(pointers, 151, "entries that only point to another")
        XCTAssertEqual(reworded, 955, "entries of their own with a value that was repaired")
        XCTAssertEqual(lines, 8_455)
    }

    /// Every value there is, so that a new one is read by somebody.
    func testTheWordsOfTheGrammarEntries() throws {
        var values: [String: Set<String>] = [:]
        for entry in try entries("Robinson") {
            for field in PSLexiconText.grammarFields(of: repaired(entry.html)) {
                values[field.label ?? "", default: []].insert(field.value)
            }
        }
        let numbers = try XCTUnwrap(values.removeValue(forKey: "Also numbered"))
        XCTAssertEqual(numbers.count, 151)
        XCTAssertTrue(numbers.allSatisfy { isMatch($0, #"^G5\d{3}$"#) })
        XCTAssertEqual(values, [
            "Part of speech": [
                "Adjective", "Correlative or interrogative pronoun", "Correlative pronoun",
                "Definite article", "Demonstrative pronoun", "Indefinite pronoun",
                "Interrogative pronoun", "Noun", "Personal pronoun", "Possessive pronoun",
                "Reciprocal pronoun", "Reflexive pronoun", "Relative pronoun", "Verb",
            ],
            "Tense": [
                "Aorist", "Future", "Imperfect", "No tense stated (adverbial imperative)",
                "Perfect", "Pluperfect", "Present", "Second aorist", "Second future",
                "Second perfect", "Second pluperfect",
            ],
            "Voice": [
                "Active", "Either middle or passive", "Impersonal active", "Middle",
                "Middle deponent", "Middle or passive deponent", "No voice stated", "Passive",
                "Passive deponent",
            ],
            "Mood": [
                "Imperative", "Imperative-sense participle", "Indicative", "Infinitive",
                "Optative", "Participle", "Subjunctive",
            ],
            "Person": ["First", "Second", "Third"],
            "Case": ["Accusative", "Dative", "Genitive", "Nominative", "Vocative"],
            "Number": ["Plural", "Singular"],
            "Gender": ["Feminine", "Masculine", "Neuter"],
            "Degree": ["Comparative", "Superlative"],
            "": [
                "Abbreviated form", "Adverb or adverb and particle combined", "Aeolic",
                "Apocopated form", "Aramaic transliterated word (indeclinable)", "Attic",
                "Attic form", "Conditional particle or conjunction",
                "Conjunction or conjunctive particle", "Contracted form",
                "Hebrew transliterated word (indeclinable)", "Indeclinable letter (noun)",
                "Indeclinable noun of another type", "Indeclinable numeral (adjective)",
                "Indeclinable proper noun", "Interjection", "Interrogative",
                "Irregular or impure form",
                "Merged by crasis with a second word; declension is that of the second word",
                "Middle significance", "Negative", "Particle attached",
                "Particle, disjunctive particle", "Preposition", "Transitive",
            ],
        ])
    }

    func testGrammarRepairsWordForWord() throws {
        XCTAssertEqual(
            try repairedGrammar("V-AOI-3S"),
            "<i>Part of speech</i>: Verb<br /><i>Tense</i>: Aorist<br />"
                + "<i>Voice</i>: Passive deponent<br /><i>Mood</i>: Indicative<br />"
                + "<i>Person</i>: Third<br /><i>Number</i>: Singular"
        )
        XCTAssertEqual(
            try repairedGrammar("N-OI-IRR"),
            "Indeclinable noun of another type<br />Irregular or impure form<br />"
        )
        XCTAssertEqual(
            try repairedGrammar("ADV-K"),
            "Adverb or adverb and particle combined<br />Merged by crasis with a second word;"
                + " declension is that of the second word"
        )
        // A name keeps its capital wherever it stands. In the module each begins a line.
        XCTAssertEqual(repaired("a HEBrew or ATTic FoRm"), "A Hebrew or Attic form")
    }

    func testAGrammarCodeThatPointsToAnotherIsThatCodesEntry() throws {
        var wrong: [String] = []
        for entry in try entries("Robinson") where entry.html.hasPrefix("@LINK ") {
            let html = repaired(entry.html)
            // The code it points to names it back.
            let last = PSLexiconText.grammarFields(of: html).last
            if html != (try repairedGrammar(String(entry.html.dropFirst("@LINK ".count))))
                || last != GrammarField(label: "Also numbered", value: entry.key) {
                wrong.append(entry.key)
            }
        }
        XCTAssertEqual(wrong, [])
        XCTAssertEqual(
            try repairedGrammar("G5751"),
            "<i>Part of speech</i>: Verb<br /><i>Tense</i>: Present<br />"
                + "<i>Voice</i>: No voice stated<br /><i>Mood</i>: Optative<br />"
                + "<i>Also numbered</i>: G5751"
        )
    }

    func testAPointerThatLeadsNowhereIsLeftAlone() {
        let codes = ["A": "@LINK B", "B": "@LINK A", "C": "@LINK D", "D": "ADVerb"]
        func repaired(_ html: String) -> String {
            PSLexiconText.repairedGrammarEntry(html) { codes[$0] }
        }
        XCTAssertEqual(repaired("@LINK Z"), "@LINK Z")
        XCTAssertEqual(repaired("@LINK A"), "@LINK A")
        XCTAssertEqual(repaired("@LINK C"), "Adverb")
    }

    func testGrammarFieldsAreTheEntrysLinesInOrder() throws {
        XCTAssertEqual(
            PSLexiconText.grammarFields(of: try repairedGrammar("V-2AAI-3P-ATT")),
            [
                GrammarField(label: "Part of speech", value: "Verb"),
                GrammarField(label: "Tense", value: "Second aorist"),
                GrammarField(label: "Voice", value: "Active"),
                GrammarField(label: "Mood", value: "Indicative"),
                GrammarField(label: "Person", value: "Third"),
                GrammarField(label: "Number", value: "Plural"),
                GrammarField(label: nil, value: "Attic"),
            ]
        )
        // The entry ends in a break, which is no line.
        XCTAssertEqual(
            PSLexiconText.grammarFields(of: try repairedGrammar("N-OI-IRR")),
            [
                GrammarField(label: nil, value: "Indeclinable noun of another type"),
                GrammarField(label: nil, value: "Irregular or impure form"),
            ]
        )
    }

    // MARK: - Strong's entries

    private func links(in html: String) -> Int {
        html.components(separatedBy: "<a href=").count - 1
    }

    func testEveryStrongsDefinitionLeavesOutTheHeaderAndNothingElse() throws {
        for (module, count, withoutOne, reworded) in [
            ("StrongsRealGreek", 5_624, 101, 95),
            ("StrongsRealHebrew", 8_674, 0, 1),
        ] {
            let all = try shownEntries(module)
            XCTAssertEqual(all.count, count, module)

            var wrong: [String] = [], backslashes: [String] = []
            var unchanged = 0, changedInside = 0
            for entry in all {
                let definition = PSLexiconText.definition(ofStrongsEntry: entry.html)
                let text = PSLexiconText.plainText(of: definition)
                if definition == entry.html {
                    unchanged += 1
                    if text != "Not Used" { wrong.append(entry.key) }
                    continue
                }
                let headwordLine = PSLexiconText.plainText(of: entry.html)
                    .components(separatedBy: "\n")[0]
                if text.isEmpty
                    || text.components(separatedBy: "\n").contains(headwordLine)
                    || definition.contains("<a name=")
                    || links(in: definition) != links(in: entry.html) {
                    wrong.append(entry.key)
                }
                if definition.contains("\\") { backslashes.append(entry.key) }
                if !entry.html.hasSuffix(definition) { changedInside += 1 }
            }
            XCTAssertEqual(wrong, [], module)
            XCTAssertEqual(unchanged, withoutOne, "\(module): entries with no definition")
            XCTAssertEqual(changedInside, reworded, "\(module): definitions reworded")
            // Beta code's grave accent, in the other form of 3569: [TA\ NU=N].
            XCTAssertEqual(backslashes, module == "StrongsRealGreek" ? ["03569"] : [], module)
        }
    }

    func testStrongsDefinitionsWordForWord() throws {
        func definition(_ module: String, _ key: String) throws -> String {
            PSLexiconText.definition(ofStrongsEntry: try shownEntry(module, key))
        }
        XCTAssertEqual(
            try definition("StrongsRealGreek", "00026"),
            #"from <a href="sword://StrongsRealGreek/00025">25</a>; love, i.e. affection or"#
                + " benevolence; specially (plural) a love-feast:--(feast of) charity(-ably),"
                + " dear, love."
        )
        XCTAssertEqual(
            try definition("StrongsRealGreek", "02717"),
            #"<a name="02717">2717</a> Not Used"#
        )
        XCTAssertEqual(
            try definition("StrongsRealHebrew", "00726"),
            #"A clerical error for <a href="sword://StrongsRealHebrew/00130">130</a>;"#
                + " an <b><i>Edomite:</i></b> - Syrian."
        )
        // Its pronunciation is in a tag, which closes after the F of "For".
        XCTAssertTrue(
            try definition("StrongsRealHebrew", "06220").hasPrefix(
                #"For <a href="sword://StrongsRealHebrew/06219">6219</a>; <i>bright</i>;<br />"#)
        )
        // A tag before the pronunciation, and an empty line after it.
        XCTAssertTrue(
            try definition("StrongsRealHebrew", "05019").hasPrefix("Of foreign derivation;<br />")
        )
        // HTML that is no Strong's entry.
        for html in ["", "Attic", "<i>Or</i>, the \\<i>word</i>\\<br /> of God"] {
            XCTAssertEqual(PSLexiconText.definition(ofStrongsEntry: html), html)
            XCTAssertNil(PSLexiconText.pronunciation(ofStrongsEntry: html))
        }
    }

    func testEveryStrongsPronunciation() throws {
        for (module, none, several) in [
            ("StrongsRealGreek", 101, 0),
            ("StrongsRealHebrew", 0, 993),
        ] {
            var wrong: [String] = []
            var missing = 0, withComma = 0
            for entry in try shownEntries(module) {
                guard let text = PSLexiconText.pronunciation(ofStrongsEntry: entry.html) else {
                    missing += 1
                    continue
                }
                if !isMatch(text, #"^[A-Za-z0-9'&,.() -]+$"#) || text.hasSuffix(",") {
                    wrong.append(entry.key)
                }
                if text.contains(", ") { withComma += 1 }
            }
            XCTAssertEqual(wrong, [], module)
            XCTAssertEqual(missing, none, "\(module): entries with no pronunciation")
            XCTAssertEqual(withComma, several, "\(module): entries with more than one")
        }
    }

    func testStrongsPronunciationsWordForWord() throws {
        for (module, key, expected) in [
            ("StrongsRealGreek", "00026", "ag-ah'-pay"),
            // Its beta code has backslashes of its own.
            ("StrongsRealGreek", "01490", "i deh may'-(gheh)"),
            // The word's own, not that of the other form the definition names.
            ("StrongsRealGreek", "00730", "ar'-hrane"),
            ("StrongsRealHebrew", "00430", "el-o-heem'"),
            ("StrongsRealHebrew", "00157", "aw-hab', aw-habe'"),
            // A brace that closes inside a bracket.
            ("StrongsRealHebrew", "03203", "yek-ol-yaw'(-hoo), yek-ee-leh-yaw'"),
            ("StrongsRealHebrew", "02220", "zer-o'-ah (1,2), zer-o-aw' (3,4)"),
            ("StrongsRealHebrew", "07887", "(1,2,3&4) shee-lo'"),
            ("StrongsRealHebrew", "05019",
             "neb-oo-kad-nets-tsar', neb-oo-kad-rets-tsar', neb-oo-kad-tsore"),
            ("StrongsRealHebrew", "06220", "ash-vawth'"),
        ] {
            XCTAssertEqual(
                PSLexiconText.pronunciation(ofStrongsEntry: try shownEntry(module, key)), expected, key)
        }
    }

    // MARK: - Copying

    func testEveryDefinitionCopiesAsTidyText() throws {
        for module in ["StrongsRealGreek", "StrongsRealHebrew"] {
            let wrong = try shownEntries(module).filter { entry in
                let text = PSLexiconText.plainText(
                    of: PSLexiconText.definition(ofStrongsEntry: entry.html))
                return text.isEmpty
                    || isMatch(text, #"[<>\u00A0\t]|&#?\w+;|  |\n[ \n]|^\s|\s$| \n"#)
            }
            XCTAssertEqual(wrong.map(\.key), [], module)
        }
    }

    func testPlainTextWordForWord() throws {
        func text(_ module: String, _ key: String) throws -> String {
            PSLexiconText.plainText(
                of: PSLexiconText.definition(ofStrongsEntry: try shownEntry(module, key)))
        }
        XCTAssertEqual(
            try text("StrongsRealGreek", "00730"),
            "or ἄρσην [A)/RSHN] {ársēn} (ar'-sane) probably from 142; male (as stronger for"
                + " lifting):--male, man."
        )
        XCTAssertEqual(try text("StrongsRealGreek", "02717"), "Not Used")
        XCTAssertEqual(try text("StrongsRealHebrew", "00012"),
                       "From 6; a perishing: - destruction.")
        XCTAssertEqual(
            PSLexiconText.plainText(of: try repairedGrammar("N-OI-IRR")),
            "Indeclinable noun of another type\nIrregular or impure form"
        )
        XCTAssertEqual(
            PSLexiconText.plainText(
                of: "<br /> a  <b>b</b>&nbsp;<i>c</i> &amp; &#947;<br /> <br />d <br />"),
            "a b c & γ\nd"
        )
    }
}
