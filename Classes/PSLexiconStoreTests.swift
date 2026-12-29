//
//  PSLexiconStoreTests.swift
//  SimpleScriptureTests
//
//  The lexicon database's reader, against the bundled file: whether what the file
//  says of an entry is what the entry, the KJV's tags and a Strong's search say,
//  and what the Dictionary's search puts first.
//

import XCTest
import SQLite3
@testable import SimpleScripture

final class PSLexiconStoreTests: XCTestCase {
    private let greek = BundledModules.strongsGreek
    private let hebrew = BundledModules.strongsHebrew
    private let grammar = BundledModules.morphGreek

    private func store() throws -> PSLexiconStore {
        try XCTUnwrap(PSLexiconStore.shared, "the bundled lexicon database did not open")
    }

    // MARK: - The file

    /// Every entry of the three lexicons is in the lists, in its lexicon's order,
    /// but the 101 Greek numbers Strong did not use.
    func testEveryEntryIsListedInItsLexiconsOrder() throws {
        let store = try store()
        for (module, sections, entries) in [(greek, 24, 5_523), (hebrew, 22, 8_674), (grammar, nil, 1_526)]
            as [(String, Int?, Int)] {
            let lists = store.sections(module: module)
            if let sections { XCTAssertEqual(lists.count, sections, module) }
            XCTAssertEqual(lists.filter { $0.rows.isEmpty || $0.name.isEmpty || $0.label.isEmpty }.map(\.name), [])
            let listed = lists.flatMap(\.rows)
            XCTAssertEqual(listed.count, entries, module)
            let keys = try XCTUnwrap(PSContentStore.shared).dictKeys(module: module)
            let left = Set(keys).subtracting(listed.map(\.id.key))
            if module == grammar {
                // Grouped by part of speech, which is not the lexicon's order.
                XCTAssertEqual(left, [])
            } else {
                XCTAssertEqual(listed.map(\.id.key), keys.filter { !left.contains($0) }, module)
            }
            for key in left {
                XCTAssertTrue(try XCTUnwrap(PSContentReader.entry(module: module, key: key))
                    .contains("Not Used"), "\(module) \(key) is not listed")
            }
            XCTAssertEqual(listed.filter { $0.headword.isEmpty || $0.gloss.isEmpty }.map(\.id.key), [], module)
        }
    }

    /// The word a list shows is the word the reader's popup finds in the entry.
    func testEveryWordIsTheOneItsEntryBeginsWith() throws {
        let store = try store()
        var wrong: [String] = [], checked = 0
        for module in [greek, hebrew] {
            let rows = Dictionary(uniqueKeysWithValues:
                store.sections(module: module).flatMap(\.rows).map { ($0.id.key, $0) })
            for key in PSContentReader.allKeys(module: module) {
                let entry = PSContentReader.entry(module: module, key: key)
                let word = PSInfoPopupContent.parseStrongsLexeme(fromRenderedEntry: entry)
                checked += 1
                if rows[key]?.headword != word.lemma
                    || (rows[key]?.transliteration ?? "") != (word.transliteration ?? "") {
                    wrong.append("\(module) \(key)")
                }
            }
        }
        XCTAssertEqual(checked, 14_298)
        XCTAssertEqual(wrong, [])
    }

    /// The counts against the KJV's own tags, for every number.
    /// `testQueriesReturnNonVacuousResults` holds some of them to a real search.
    func testEveryCountIsWhatTheKJVIsTaggedWith() throws {
        let content = try XCTUnwrap(PSContentStore.shared)
        var verses: [Substring: Int] = [:], uses: [Substring: Int] = [:]
        let cursor = content.verseCursor(module: BundledModules.bible)
        while let verse = cursor.next() {
            let numbers = verse.lemmas.split(separator: " ")
            for number in numbers { uses[number, default: 0] += 1 }
            for number in Set(numbers) { verses[number, default: 0] += 1 }
        }
        XCTAssertGreaterThan(verses.count, 13_000)

        let store = try store()
        var wrong: [String] = [], found = 0
        for module in [greek, hebrew] {
            for row in store.sections(module: module).flatMap(\.rows) {
                let detail = try XCTUnwrap(store.detail(row.id))
                // `lemmas` has a number for each use of it, an H one padded and bare
                // and a G one bare.
                let count = verses[row.id.reference[...]] ?? 0
                if count > 0 { found += 1 }
                if detail.kjvVerses != count || row.occurrences != uses[row.id.reference[...]] ?? 0
                    || detail.searchVerses < max(detail.kjvVerses, detail.originalVerses)
                    || detail.searchVerses > detail.kjvVerses + detail.originalVerses {
                    wrong.append("\(row.id.reference): \(row.occurrences) in \(detail.kjvVerses), tagged in \(count)")
                }
            }
        }
        XCTAssertGreaterThan(found, 13_000)
        XCTAssertEqual(wrong, [])
    }

    func testAWordsPageHasItsCountsItsTranslationsAndItsRelations() throws {
        let store = try store()
        let god = try XCTUnwrap(store.detail(LexiconEntryID(module: hebrew, key: "430")))
        XCTAssertEqual(god.row.headword, "אלהים")
        XCTAssertEqual(god.row.transliteration, "'ĕlôhîym")
        XCTAssertEqual(god.row.gloss, "God, gods, judges")
        XCTAssertEqual(god.row.occurrences, 2_606)
        XCTAssertEqual(god.kjvVerses, 2_249)
        XCTAssertEqual(god.renderings.first?.text, "God")
        XCTAssertFalse(god.isUndertagged)

        let all = try XCTUnwrap(store.detail(LexiconEntryID(module: hebrew, key: "3605")))
        XCTAssertEqual([all.kjvVerses, all.originalVerses], [24, 4_241])
        XCTAssertTrue(all.isUndertagged)

        // ἀγάπη comes from ἀγαπάω, whose page therefore leads to it.
        let love = try XCTUnwrap(store.detail(LexiconEntryID(module: greek, key: "25")))
        XCTAssertTrue(love.related.contains { $0.id.reference == "G26" }, "\(love.related.map(\.id.reference))")

        var undertagged = 0, unordered: [String] = []
        for module in [greek, hebrew] {
            for row in store.sections(module: module).flatMap(\.rows) {
                let detail = try XCTUnwrap(store.detail(row.id))
                if detail.isUndertagged { undertagged += 1 }
                let counts = detail.renderings.map(\.count)
                if counts != counts.sorted(by: >) || counts.count > 12
                    || counts.reduce(0, +) > row.occurrences
                    || detail.renderings.contains(where: { $0.text.isEmpty || $0.text.contains("<") }) {
                    unordered.append(row.id.reference)
                }
            }
        }
        XCTAssertEqual(undertagged, 91)
        XCTAssertEqual(unordered, [])
    }

    /// Every link in every entry leads to an entry, and the entry it leads to
    /// lists the one it is in.
    func testEveryLinkLeadsToAnEntryThatListsIt() throws {
        let store = try store()
        var related: [LexiconEntryID: Set<LexiconEntryID>] = [:]
        var links: [LexiconEntryID: Set<LexiconEntryID>] = [:]
        var broken: [String] = [], count = 0
        let keys = Dictionary(uniqueKeysWithValues: BundledModules.lexicons.map {
            ($0, Set(PSContentReader.allKeys(module: $0)))
        })
        for module in [greek, hebrew] {
            for key in PSContentReader.allKeys(module: module) {
                let id = LexiconEntryID(module: module, key: key)
                if let detail = store.detail(id), !detail.related.isEmpty {
                    related[id] = Set(detail.related.map(\.id))
                }
                let document = PSEntryDocumentBuilder.build(
                    html: try XCTUnwrap(PSContentReader.entry(module: module, key: key)))
                for case .lexicon(let module, let key)? in document.blocks.flatMap(\.runs).map(\.entryLink) {
                    let target = LexiconEntryID(module: module, key: key)
                    count += 1
                    if keys[target.module]?.contains(target.key) != true {
                        broken.append("\(id.reference) to \(target.reference)")
                    }
                    if target != id { links[target, default: []].insert(id) }
                }
            }
        }
        XCTAssertGreaterThan(count, 14_000)
        XCTAssertEqual(broken, [])
        XCTAssertEqual(related.count, links.count)
        XCTAssertEqual(related.filter { links[$0.key] != $0.value }.map(\.key.reference), [])
    }

    // MARK: - Search

    /// The first rows of each group, `G26 H157`, groups in order.
    private func first(_ query: String, _ count: Int = 1) throws -> [String] {
        try store().search(query, limit: count).map { group in
            group.rows.map(\.id.reference).joined(separator: " ")
        }
    }

    func testASearchPutsTheBestMatchFirst() throws {
        // A number, written any way. Bare, it is a number of both languages.
        XCTAssertEqual(try first("G26"), ["G26"])
        XCTAssertEqual(try first("g0026"), ["G26"])
        XCTAssertEqual(try first("H430"), ["H430"])
        XCTAssertEqual(try first("26"), ["G26", "H26"])
        XCTAssertEqual(try first("00026"), ["G26", "H26"])
        XCTAssertEqual(try first("V-PAI-3S").first, "V-PAI-3S")
        XCTAssertEqual(try first("v-pai-3s").first, "V-PAI-3S")

        // The word, in its own letters or in Roman ones, with accents or without.
        for query in ["λογος", "λόγος", "ΛΟΓΟΣ", "logos", "lógos"] {
            XCTAssertEqual(try first(query).first, "G3056", query)
        }
        for query in ["agape", "agápē", "ἀγάπη", "αγαπη"] {
            XCTAssertEqual(try first(query).first, "G26", query)
        }
        for query in ["elohim", "Elohim", "'ĕlôhîym", "אלהים"] {
            XCTAssertEqual(try first(query).first, "H430", query)
        }
        XCTAssertEqual(try first("kurios").first, "G2962")
        XCTAssertEqual(try first("kyrios").first, "G2962")
        XCTAssertEqual(try first("chesed").first, "H2617")
        XCTAssertEqual(try first("shalom").first, "H7965")

        // The KJV's words for it: what they translate, and not what is common.
        let love = try store().search("love", limit: 3)
        XCTAssertEqual(love.first { $0.module == hebrew }?.rows.first?.id.reference, "H157")
        XCTAssertEqual(Set(love.first { $0.module == greek }?.rows.prefix(2).map(\.id.reference) ?? []),
                       ["G25", "G26"])
        XCTAssertEqual(try first("mercy").first, "H2617")
        for (query, best) in [("god", "H430"), ("sin", "G266"), ("faith", "G4102"), ("king", "H4428")] {
            let found = try first(query)
            XCTAssertTrue(found.contains(best), "\(query): \(found)")
        }

        // The word that means it, over those that only begin with it: seed, earth,
        // mother, ever, first, Beer-sheba. Moth is a Hebrew word too, for death.
        for (query, hebrew, greek) in [
            ("see", "H7200", "G3708"), ("ear", "H241", "G3775"), ("moth", "H4193", "G4597"),
            ("eve", "H2332", "G2096"), ("fir", "H1265", nil), ("bee", "H1682", nil),
            ("lo", "H3808", nil), ("ki", "H3588", nil), ("an", nil, "G302"),
        ] as [(String, String?, String?)] {
            let found = try store().search(query, limit: 1)
            for best in [hebrew, greek].compactMap({ $0 }) {
                XCTAssertTrue(found.contains { $0.rows.first?.id.reference == best },
                              "\(query): \(found.map { $0.rows[0].id.reference })")
            }
        }

        // As a reader types what the KJV prints otherwise: wife’s, Beth–lehem, Æneas.
        for (query, best) in [
            ("wife's mother", "G3994"), ("wife’s mother", "G3994"), ("priest's office", "H3547"),
            ("Bethlehem", "H1035"), ("beth-lehem", "H1035"), ("beth lehem", "H1035"),
            ("Bethel", "H1008"), ("Beersheba", "H884"),
            ("Aeneas", "G132"), ("Æneas", "G132"), ("Caesar", "G2541"),
            // Hebrew's hyphen, a space and neither.
            ("בית־אל", "H1008"), ("בית אל", "H1008"), ("ביתאל", "H1008"), ("בית־לחם", "H1035"),
        ] {
            let found = try first(query)
            XCTAssertTrue(found.contains(best), "\(query): \(found)")
        }

        // The definition, for a word that is nowhere else.
        XCTAssertFalse(try first("etymology").isEmpty)
        XCTAssertEqual(try first("zzzz"), [])
        XCTAssertEqual(try first("  "), [])
        XCTAssertEqual(try first("%"), [])
        XCTAssertEqual(try first("\""), [])
        // Pasted text longer than SQLite takes in one pattern is cut. Whole, it
        // stopped a debug build here.
        XCTAssertFalse(try first(String(repeating: "love ", count: 12_000)).isEmpty)
    }

    /// The file's search text is folded as a query is, in every entry: `fold` here
    /// and in the converter are one function written twice.
    func testTheFilesSearchTextIsFoldedAsAQueryIs() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "PSLexicon", ofType: "sqlite"))
        var db: OpaquePointer?, statement: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(db) }
        func read(_ sql: String, _ each: ([String]) -> Void) {
            XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &statement, nil), SQLITE_OK, sql)
            while sqlite3_step(statement) == SQLITE_ROW {
                each((0..<sqlite3_column_count(statement)).map {
                    sqlite3_column_text(statement, $0).map { String(cString: $0) } ?? ""
                })
            }
            sqlite3_finalize(statement)
        }
        var missed: [String] = [], entries = 0, renderings = 0
        read("SELECT key, names, headword, translit FROM entries WHERE section IS NOT NULL;") { row in
            entries += 1
            for word in row[2...] where !word.isEmpty && !row[1].contains(" \(PSLexiconQuery.fold(word)) ") {
                missed.append("\(row[0]) by \(word)")
            }
        }
        read("SELECT search, text FROM renderings;") { row in
            renderings += 1
            if !row[0].hasPrefix(" \(PSLexiconQuery.fold(row[1])) | ") { missed.append(row[1]) }
        }
        XCTAssertEqual(entries, 15_723)
        XCTAssertGreaterThan(renderings, 37_000)
        XCTAssertEqual(missed, [])
    }

    func testAWordIsFoundByHowItIsWritten() throws {
        let store = try store()
        var missed: [String] = []
        for module in [greek, hebrew] {
            let rows = store.sections(module: module).flatMap(\.rows)
            for row in stride(from: 0, to: rows.count, by: 97).map({ rows[$0] }) {
                for query in [row.headword, row.transliteration] {
                    let found = store.search(query, limit: 200).first { $0.module == module }
                    if found?.rows.contains(where: { $0.id == row.id }) != true {
                        missed.append("\(row.id.reference) by \(query)")
                    }
                }
            }
        }
        XCTAssertEqual(missed, [])
    }

    func testASearchSaysHowMuchItFound() throws {
        let cut = try XCTUnwrap(try store().search("love", limit: 3).first)
        XCTAssertEqual(cut.rows.count, 3)
        XCTAssertGreaterThan(cut.total, 3)
    }

    func testAQueryIsFoldedAsTheFileIs() {
        XCTAssertEqual(PSLexiconQuery.fold("Λόγος"), "λογοσ")
        XCTAssertEqual(PSLexiconQuery.fold("'ĕlôhîym"), "elohiym")
        XCTAssertEqual(PSLexiconQuery.fold("אֱלֹהִים"), "אלהימ")
        XCTAssertEqual(PSLexiconQuery.fold(" V-PAI-3S "), "v pai 3s")
        XCTAssertEqual(PSLexiconQuery.fold("ךםןףץ ς"), "כמנפצ σ")
        XCTAssertEqual(PSLexiconQuery.fold("בּית־אל"), "בית אל")
        XCTAssertEqual(PSLexiconQuery.fold("wife’s‛´`mother'"), "wifesmother")
        XCTAssertNil(PSLexiconQuery(" '%\" "))
        XCTAssertEqual(PSLexiconQuery("H0430")?.number?.key, "00430")
        XCTAssertEqual(PSLexiconQuery("26")?.number?.prefix, "")
        XCTAssertNil(PSLexiconQuery("G26a")?.number)
        XCTAssertEqual(PSLexiconQuery("love of god")?.definitionExpression, "\"love\" AND \"of\" AND \"god\"*")
        XCTAssertNil(PSLexiconQuery("λόγος")?.definitionExpression)
        XCTAssertNil(PSLexiconQuery("की")?.definitionExpression)
        XCTAssertEqual(PSLexiconQuery("wife's")?.definitionExpression, "\"wife\" AND \"s\"*")
    }

    func testHowATranslationFitsAQuery() {
        for (query, search, fit) in [
            ("love", " love | ", .whole), ("love", " brotherly love | ", .whole),
            ("love", " beloved | loved | ", .inflected), ("sin", " hath sinned | ", .inflected),
            ("sin", " since | ", .begins), ("god", " goddess | ", .begins),
            // An ending is all there is to go by.
            ("see", " seed | ", .inflected), ("seed", " seed | ", .whole),
            ("beth", " beth lehem | bethlehem | ", .whole), ("lehem", " beth lehem | bethlehem | ", .whole),
        ] as [(String, String, PSLexiconQuery.Fit)] {
            XCTAssertEqual(PSLexiconQuery.Fit(of: query, in: search), fit, "\(query) in\(search)")
        }
    }

    // MARK: - Names of entries

    func testAnEntryIsNamedByItsLexiconAndItsKey() {
        let agape = LexiconEntryID(module: greek, key: "26")
        XCTAssertEqual(agape.key, "00026")
        XCTAssertEqual(agape.reference, "G26")
        XCTAssertEqual(agape.storedValue, "StrongsRealGreek/00026")
        XCTAssertEqual(LexiconEntryID(storedValue: agape.storedValue), agape)
        XCTAssertEqual(LexiconEntryID(strongsReference: "G26"), agape)
        XCTAssertEqual(LexiconEntryID(strongsReference: "H0430")?.key, "00430")
        XCTAssertEqual(LexiconEntryID(module: grammar, key: "V-PAI-3S").reference, "V-PAI-3S")
        for bad in ["", "KJV/1", "StrongsRealGreek", "/00026"] { XCTAssertNil(LexiconEntryID(storedValue: bad), bad) }
        for bad in ["", "G", "26", "V-PAI-3S", "G26a"] { XCTAssertNil(LexiconEntryID(strongsReference: bad), bad) }
    }

    // MARK: - A file that cannot be used

    func testAFileThatCannotBeUsedIsNoStore() throws {
        let directory = FileManager.default.temporaryDirectory
        XCTAssertNil(PSLexiconStore(path: directory.appendingPathComponent("no-such-file.sqlite").path))

        let url = directory.appendingPathComponent("lexicon-\(UUID().uuidString).sqlite")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        func run(_ sql: String) { XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, sql) }
        run("CREATE TABLE content_meta(key TEXT PRIMARY KEY, value TEXT);")
        XCTAssertNil(PSLexiconStore(path: url.path), "no version")
        run("INSERT INTO content_meta VALUES('schemaVersion', '99');")
        XCTAssertNil(PSLexiconStore(path: url.path), "another version")

        // The right version with nothing behind it answers with nothing.
        run("UPDATE content_meta SET value='1';")
        let store = try XCTUnwrap(PSLexiconStore(path: url.path, reportFailures: false))
        XCTAssertEqual(store.sections(module: greek), [])
        XCTAssertNil(store.detail(LexiconEntryID(module: greek, key: "26")))
        XCTAssertEqual(store.search("love", limit: 5), [])
    }
}
