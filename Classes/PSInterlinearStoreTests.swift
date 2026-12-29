//
//  PSInterlinearStoreTests.swift
//  SimpleScriptureTests
//
//  The interlinear database's reader: against small files made here, for the
//  format and for what a broken file does, and against the bundled one.
//

import XCTest
import CryptoKit
import SQLite3
import zlib
@testable import SimpleScripture

final class PSInterlinearStoreTests: XCTestCase {

    // MARK: - Files made for a test

    private struct Chapter {
        var book: String
        var number: Int
        /// One per word, its seven fields.
        var words: [[String]]
        /// What `raw_size` says; the true size when nil.
        var rawSize: Int?
    }

    private static let genesis = Chapter(book: "Gen", number: 1, words: [
        ["1", "בְּרֵאשִׁ֖ית", "bereshit", "in beginning", "H07225", "HR/Ncfsa", ""],
        ["1", "בָּרָ֣א", "bara", "he created", "H01254", "HVqp3ms", ""],
        ["2", "אֵ֥ת", "et", "<obj.>", "", "", ""],
    ])

    private func makeFile(chapters: [Chapter], schemaVersion: String? = "2",
                          module: String? = "KJV") throws -> String {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("interlinear-\(UUID().uuidString).sqlite")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        func run(_ sql: String) {
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK,
                           String(cString: sqlite3_errmsg(db)))
        }
        run("CREATE TABLE content_meta(key TEXT PRIMARY KEY, value TEXT);")
        run("CREATE TABLE chapters(book_osis TEXT, chapter INTEGER, raw_size INTEGER,"
            + " blob BLOB, PRIMARY KEY(book_osis, chapter)) WITHOUT ROWID;")
        run("CREATE TABLE parsings(code TEXT PRIMARY KEY, abbreviation TEXT,"
            + " description TEXT) WITHOUT ROWID;")
        run("INSERT INTO parsings VALUES('HR/Ncfsa', 'Prep-b | N-fs',"
            + " 'Preposition + noun, feminine singular absolute');")
        run("INSERT INTO parsings VALUES('HVqp3ms', 'V-Qal-Perf-3ms',"
            + " 'Verb, qal perfect, 3rd person masculine singular');")
        if let schemaVersion {
            run("INSERT INTO content_meta VALUES('schemaVersion', '\(schemaVersion)');")
        }
        if let module { run("INSERT INTO content_meta VALUES('module', '\(module)');") }

        for chapter in chapters {
            let raw = Data(chapter.words.map { $0.joined(separator: "\u{1F}") }
                .joined(separator: "\u{1E}").utf8)
            var size = compressBound(uLong(raw.count))
            var blob = Data(count: Int(size))
            let rc = blob.withUnsafeMutableBytes { out in
                raw.withUnsafeBytes { source in
                    compress2(out.bindMemory(to: Bytef.self).baseAddress, &size,
                              source.bindMemory(to: Bytef.self).baseAddress,
                              uLong(raw.count), 9)
                }
            }
            XCTAssertEqual(rc, Z_OK)
            let hex = blob.prefix(Int(size)).map { String(format: "%02X", $0) }.joined()
            run("INSERT INTO chapters VALUES('\(chapter.book)', \(chapter.number),"
                + " \(chapter.rawSize ?? raw.count), X'\(hex)');")
        }
        return url.path
    }

    // MARK: - The format

    func testAWordCarriesItsFields() throws {
        let store = try XCTUnwrap(PSInterlinearStore(path: makeFile(chapters: [Self.genesis])))
        XCTAssertTrue(store.hasModule("KJV"))
        XCTAssertFalse(store.hasModule("MHCC"))
        XCTAssertFalse(store.hasModule(nil))

        let chapter = try XCTUnwrap(store.chapter(module: "KJV", ref: "Genesis 1"))
        XCTAssertEqual(chapter.script, .hebrew)
        XCTAssertTrue(chapter.script.isRightToLeft)
        XCTAssertEqual(chapter.words.keys.sorted(), [1, 2])
        XCTAssertEqual(chapter.words[1], [
            InterlinearWord(
                id: 0, verse: 1, original: "בְּרֵאשִׁ֖ית", transliteration: "bereshit",
                gloss: "in beginning", strongs: ["H07225"],
                parsing: InterlinearParsing(
                    abbreviation: "Prep-b | N-fs",
                    description: "Preposition + noun, feminine singular absolute"
                )
            ),
            InterlinearWord(
                id: 1, verse: 1, original: "בָּרָ֣א", transliteration: "bara",
                gloss: "he created", strongs: ["H01254"],
                parsing: InterlinearParsing(
                    abbreviation: "V-Qal-Perf-3ms",
                    description: "Verb, qal perfect, 3rd person masculine singular"
                )
            ),
        ])
        // An id counts over the chapter, not the verse. The last three fields may
        // be empty: a word no lexicon has, one with no parsing, and one that is
        // not Christ's.
        XCTAssertEqual(chapter.words[2], [
            InterlinearWord(id: 2, verse: 2, original: "אֵ֥ת", transliteration: "et",
                            gloss: "<obj.>", strongs: [], parsing: nil),
        ])
    }

    func testTheScriptAndSeveralNumbersOnAWord() throws {
        let store = try XCTUnwrap(PSInterlinearStore(path: makeFile(chapters: [
            Chapter(book: "John", number: 3, words: [
                ["16", "οὕτως", "houtōs", "thus", "G3779", "", "1"],
                ["16", "κἀγώ", "kagō", "and I", "G2532 G1473", "", ""],
            ]),
        ])))
        let chapter = try XCTUnwrap(store.chapter(bookOsis: "John", chapter: 3))
        XCTAssertEqual(chapter.script, .greek)
        XCTAssertFalse(chapter.script.isRightToLeft)
        XCTAssertEqual(chapter.words[16]?.map(\.strongs), [["G3779"], ["G2532", "G1473"]])
        XCTAssertEqual(chapter.words[16]?.map(\.isWordOfChrist), [true, false])
    }

    /// The store keeps the last two chapters it read. The third pushes out the one
    /// read longest ago, and each still answers with its own words.
    func testTheChaptersKeptInMemoryAreTheirOwn() throws {
        let chapters = (1...3).map { number in
            Chapter(book: "Gen", number: number,
                    words: [["1", "א", "a", "chapter \(number)", "", "", ""]])
        }
        let store = try XCTUnwrap(PSInterlinearStore(path: makeFile(chapters: chapters)))
        for number in [1, 2, 1, 3, 2, 1, 1, 3] {
            XCTAssertEqual(
                store.chapter(bookOsis: "Gen", chapter: number)?.words[1]?.first?.gloss,
                "chapter \(number)"
            )
        }
    }

    // MARK: - Broken files

    /// The app reads without this file, so one it cannot use is no store at all,
    /// and never a trap.
    func testAFileThatCannotBeUsedIsNoStore() throws {
        XCTAssertNil(PSInterlinearStore(
            path: NSTemporaryDirectory() + "not-here-\(UUID().uuidString).sqlite"
        ))
        XCTAssertNil(PSInterlinearStore(path: try makeFile(chapters: [], schemaVersion: "1")))
        XCTAssertNil(PSInterlinearStore(path: try makeFile(chapters: [], schemaVersion: nil)))
        XCTAssertNil(PSInterlinearStore(path: try makeFile(chapters: [], module: nil)))

        let notADatabase = FileManager.default.temporaryDirectory
            .appendingPathComponent("interlinear-\(UUID().uuidString).txt")
        addTeardownBlock { try? FileManager.default.removeItem(at: notADatabase) }
        try Data("not a database".utf8).write(to: notADatabase)
        XCTAssertNil(PSInterlinearStore(path: notADatabase.path))
    }

    /// One bad chapter is nil, whole: a chapter with words missing would put the
    /// rest under the wrong verses. The others are read as ever.
    func testAMalformedChapterIsNilAndTheOthersAreNot() throws {
        let store = try XCTUnwrap(PSInterlinearStore(path: makeFile(chapters: [
            Self.genesis,
            Chapter(book: "Gen", number: 2, words: [["1", "א", "a", "gloss", "", ""]]),
            Chapter(book: "Gen", number: 3, words: [["one", "א", "a", "gloss", "", "", ""]]),
            Chapter(book: "Gen", number: 4, words: [["1", "", "a", "gloss", "", "", ""]]),
            Chapter(book: "Gen", number: 5, words: [["1", "א", "a", "gloss", "", "", ""]], rawSize: 3),
            Chapter(book: "Gen", number: 6, words: [["1", "א", "a", "gloss", "", "", ""]], rawSize: 99),
            // Neither is a size to allocate: both would trap.
            Chapter(book: "Gen", number: 7, words: [["1", "א", "a", "gloss", "", "", ""]], rawSize: -1),
            Chapter(book: "Gen", number: 8, words: [["1", "א", "a", "gloss", "", "", ""]], rawSize: .max),
        ]), reportFailures: false))
        for number in 2...9 {
            XCTAssertNil(store.chapter(bookOsis: "Gen", chapter: number), "Genesis \(number)")
        }
        XCTAssertEqual(store.chapter(bookOsis: "Gen", chapter: 1)?.words[1]?.count, 2)
    }

    /// A parsing code the file does not explain costs the word its parsing and
    /// nothing else.
    func testAnUnknownParsingCodeLeavesTheWord() throws {
        let store = try XCTUnwrap(PSInterlinearStore(path: makeFile(chapters: [
            Chapter(book: "Gen", number: 1, words: [["1", "א", "a", "gloss", "H01", "HXx", ""]]),
        ]), reportFailures: false))
        let word = try XCTUnwrap(store.chapter(bookOsis: "Gen", chapter: 1)?.words[1]?.first)
        XCTAssertNil(word.parsing)
        XCTAssertEqual(word.strongs, ["H01"])
    }

    // MARK: - Searching

    /// A book as the search is given it. Only its two names matter to it.
    private func book(_ osis: String, _ name: String) -> PSVersificationBook {
        PSVersificationBook(osisName: osis, name: name, longName: name, localisedName: name,
                            shortName: "", preferredAbbreviation: "", abbreviation: "",
                            testament: 1, verseMax: [1])
    }

    /// `Psalms 3:1 a b`: the verse a search found and its words.
    private func described(_ matches: [InterlinearMatch]) -> [String] {
        matches.map { "\($0.reference) " + $0.words.map(\.original).joined(separator: " ") }
    }

    func testASearchFindsTheVersesWithANumberInTheBooksOrder() throws {
        // The file keeps its books by name, so Exodus is before Genesis in it.
        let store = try XCTUnwrap(PSInterlinearStore(path: makeFile(chapters: [
            Chapter(book: "Gen", number: 1, words: [
                ["1", "א", "a", "one", "H0430", "", ""],
                ["1", "ב", "b", "two", "H04300", "", ""],
                ["2", "ג", "g", "three", "H0430 H03050", "", ""],
                ["2", "ד", "d", "four", "H0430", "", ""],
                // In the gloss, and not a number the word has.
                ["3", "ה", "h", "H0430", "H01", "", ""],
                ["4", "ו", "w", "six", "", "", ""],
            ]),
            Chapter(book: "Gen", number: 2, words: [["7", "ז", "z", "seven", "H03050", "", ""]]),
            Chapter(book: "Exod", number: 1, words: [["5", "ח", "ch", "eight", "H0430", "", "1"]]),
            Chapter(book: "Ps", number: 3, words: [
                ["0", "ט", "t", "a psalm", "H0430", "", ""],
                ["1", "י", "y", "LORD", "H03068", "", ""],
                ["1", "כ", "k", "God", "H0430", "", ""],
            ]),
            Chapter(book: "John", number: 3, words: [
                ["16", "θεός", "theos", "God", "G25", "", ""],
                ["17", "κόσμος", "kosmos", "world", "G2588", "", ""],
            ]),
        ])))
        let genesis = book("Gen", "Genesis"), exodus = book("Exod", "Exodus")
        let psalms = book("Ps", "Psalms"), john = book("John", "John")
        let all = [genesis, exodus, psalms, john]
        func found(_ numbers: Set<String>, in books: [PSVersificationBook],
                   limit: Int = .max) -> [String] {
            described(store.verses(withAnyOf: numbers, in: books, limit: limit))
        }

        // Every word with the number, and a Psalm's title in its first verse.
        let god = ["Genesis 1:1 א", "Genesis 1:2 ג ד", "Exodus 1:5 ח", "Psalms 3:1 ט כ"]
        XCTAssertEqual(found(["H430", "H0430"], in: all), god)
        // The second of a word's two numbers, across two chapters.
        XCTAssertEqual(found(["H03050"], in: all), ["Genesis 1:2 ג", "Genesis 2:7 ז"])
        // Two numbers on one word find it once.
        XCTAssertEqual(found(["H0430", "H03050"], in: [genesis]),
                       ["Genesis 1:1 א", "Genesis 1:2 ג ד", "Genesis 2:7 ז"])
        // The whole number: not one it begins, nor one it ends.
        XCTAssertEqual(found(["G25"], in: all), ["John 3:16 θεός"])
        XCTAssertEqual(found(["G258", "G588", "H043", "430"], in: all), [])
        XCTAssertEqual(found([], in: all), [])
        XCTAssertEqual(found([""], in: all), [])

        // The books asked for, and the first of what is in them.
        XCTAssertEqual(found(["H0430"], in: [psalms]), ["Psalms 3:1 ט כ"])
        XCTAssertEqual(found(["H0430"], in: []), [])
        for limit in 0...5 {
            XCTAssertEqual(found(["H0430"], in: all, limit: limit), Array(god.prefix(limit)))
        }

        let psalm = try XCTUnwrap(store.verses(withAnyOf: ["H0430"], in: [psalms]).first)
        XCTAssertEqual(psalm, InterlinearMatch(
            bookOsis: "Ps", chapter: 3, verse: 1, reference: "Psalms 3:1", words: [
                FoundOriginalWord(original: "ט", gloss: "a psalm", script: .hebrew,
                                  isInTitle: true),
                FoundOriginalWord(original: "כ", gloss: "God", script: .hebrew),
            ]
        ))
        XCTAssertEqual(store.verses(withAnyOf: ["G2588"], in: all).first?.words,
                       [FoundOriginalWord(original: "κόσμος", gloss: "world", script: .greek)])
        // The reader's own reads go on between a search's chapters.
        XCTAssertEqual(store.chapter(bookOsis: "Gen", chapter: 2)?.words[7]?.count, 1)
    }

    /// A bad chapter costs a search its own verses and no others.
    func testASearchSkipsAMalformedChapter() throws {
        let good = [["1", "א", "a", "gloss", "H0430", "", ""]]
        let store = try XCTUnwrap(PSInterlinearStore(path: makeFile(chapters: [
            Chapter(book: "Gen", number: 1, words: good),
            Chapter(book: "Gen", number: 2, words: good + [["2", "א", "a", "gloss", "H0430", ""]]),
            Chapter(book: "Gen", number: 3, words: good + [["two", "א", "a", "gloss", "H0430", "", ""]]),
            Chapter(book: "Gen", number: 4, words: good + [["2", "", "a", "gloss", "H0430", "", ""]]),
            Chapter(book: "Gen", number: 5, words: good, rawSize: 3),
            Chapter(book: "Gen", number: 6, words: good, rawSize: -1),
            Chapter(book: "Gen", number: 7, words: good),
        ]), reportFailures: false))
        XCTAssertEqual(
            described(store.verses(withAnyOf: ["H0430"], in: [book("Gen", "Genesis")])),
            ["Genesis 1:1 א", "Genesis 7:1 א"]
        )
    }

    /// How many verses each number stands in, by the bundled file, with a Psalm's
    /// title in verse 1 (issue #51).
    func testASearchOfTheBundledFileFindsEveryVerse() throws {
        let store = try XCTUnwrap(PSInterlinearStore.shared, "PSInterlinear.sqlite is not usable.")
        let books = try XCTUnwrap(PSBookOSISResolver.shared).books
        for (number, count) in [
            ("H0853", 6_748), ("H03808", 3_951), ("H03605", 4_241), ("H0834", 4_438),
            ("H05921", 4_487), ("H0413", 4_206), ("H08674", 4), ("G4007", 3),
            ("H0430", 2_247), ("H03068", 5_517),
        ] {
            XCTAssertEqual(store.verses(withAnyOf: [number], in: books).count, count, number)
        }
        XCTAssertEqual(store.verses(withAnyOf: ["H08674"], in: books).map(\.reference),
                       ["Ezra 5:3", "Ezra 5:6", "Ezra 6:6", "Ezra 6:13"])
    }

    /// Every word that has a number is found by it, so the verse a word was tapped in
    /// is among the ones "Find all occurrences" finds. (Search lists the first 1,000.)
    ///
    /// A search for all of a book's numbers at once must find exactly the words the
    /// reader shows a number for, in order. A word with one number is found by that
    /// one alone. The few with two are looked for by each.
    ///
    /// The default tier takes eight books, with Aramaic, Psalm titles and Greek
    /// among them; `PSDOC_EXHAUSTIVE=1` takes all sixty-six.
    func testEveryNumberedWordIsFoundByItsNumber() throws {
        let store = try XCTUnwrap(PSInterlinearStore.shared, "PSInterlinear.sqlite is not usable.")
        let isExhaustive = ProcessInfo.processInfo.environment["PSDOC_EXHAUSTIVE"] != nil
        let sample: Set<String> = ["Ruth", "Ezra", "Ps", "Dan", "Obad", "Matt", "Phlm", "3John"]
        let books = try XCTUnwrap(PSBookOSISResolver.shared).books
            .filter { isExhaustive || sample.contains($0.osisName) }
        var words = 0, withTwo = 0
        for book in books {
            var expected: [InterlinearMatch] = []
            var numbers: Set<String> = []
            var pairs: [(number: String, reference: String)] = []
            for chapter in 1...book.chapterCount {
                let verses = try XCTUnwrap(
                    store.chapter(bookOsis: book.osisName, chapter: chapter)
                )
                for verse in 1...book.verseMax[chapter - 1] {
                    let numbered = ((verse == 1 ? verses.words[0] ?? [] : [])
                        + (verses.words[verse] ?? [])).filter { !$0.strongs.isEmpty }
                    guard !numbered.isEmpty else { continue }
                    let match = InterlinearMatch(
                        bookOsis: book.osisName, chapter: chapter, verse: verse,
                        reference: "\(book.longName) \(chapter):\(verse)",
                        words: numbered.map {
                            FoundOriginalWord(original: $0.original, gloss: $0.gloss,
                                              script: verses.script, isInTitle: $0.verse == 0)
                        }
                    )
                    expected.append(match)
                    words += numbered.count
                    for word in numbered {
                        numbers.formUnion(word.strongs)
                        guard word.strongs.count > 1 else { continue }
                        pairs += word.strongs.map { (number: $0, reference: match.reference) }
                    }
                }
            }
            let found = store.verses(withAnyOf: numbers, in: [book])
            XCTAssertEqual(found.count, expected.count, book.name)
            if let wrong = zip(found, expected).first(where: { $0 != $1 }) {
                XCTFail("\(wrong.0) was found for \(wrong.1)")
            }
            for (number, reference) in pairs {
                withTwo += 1
                XCTAssertTrue(store.verses(withAnyOf: [number], in: [book])
                    .contains { $0.reference == reference }, "\(number) in \(reference)")
            }
        }
        if isExhaustive { XCTAssertEqual([words, withTwo], [440_342, 34]) }
    }

    // MARK: - The bundled file

    /// Every chapter of the KJV reads, in its own script, with words for every
    /// one of its verses and for no other. A verse left without its words is
    /// silent on screen.
    func testEveryVerseOfTheBundledFileHasItsWords() throws {
        let store = try XCTUnwrap(PSInterlinearStore.shared, "PSInterlinear.sqlite is not usable.")
        XCTAssertEqual(store.module, BundledModules.bible)
        let books = try XCTUnwrap(PSBookOSISResolver.shared).books
        var titles = 0
        for book in books {
            for (index, verses) in book.verseMax.enumerated() {
                let name = "\(book.osisName) \(index + 1)"
                let chapter = try XCTUnwrap(
                    store.chapter(bookOsis: book.osisName, chapter: index + 1), name
                )
                XCTAssertEqual(chapter.script, book.testament == 1 ? .hebrew : .greek, name)
                XCTAssertEqual(chapter.words.keys.filter { $0 > 0 }.sorted(),
                               Array(1...verses), name)
                if book.testament == 1 {
                    XCTAssertFalse(chapter.words.values.joined().contains(where: \.isWordOfChrist),
                                   name)
                }
                if chapter.words[0] != nil {
                    XCTAssertEqual(book.osisName, "Ps", name)
                    titles += 1
                }
            }
        }
        // The Psalms with a title of their own.
        XCTAssertEqual(titles, 116)
    }

    /// The words marked as Christ's stand in the verses the KJV line has in red
    /// and in no others: every word of a verse that is red from end to end, and
    /// some but not all of one that has a narrator in it too.
    ///
    /// Which words of a mixed verse was settled when the file was built, and the
    /// digest of every one's place pins it. The 627 mixed verses were labelled by
    /// reading them as well, and none differed: a new digest needs that done again.
    func testTheBundledFileMarksChristsWordsWhereTheKJVLineIsRed() throws {
        let store = try XCTUnwrap(PSInterlinearStore.shared, "PSInterlinear.sqlite is not usable.")
        let books = try XCTUnwrap(PSBookOSISResolver.shared).books.filter { $0.testament == 2 }
        var marked: [String] = [], wholeVerses = 0, mixedVerses = 0
        for book in books {
            for number in 1...book.verseMax.count {
                let ref = "\(book.longName) \(number)"
                let words = try XCTUnwrap(store.chapter(module: BundledModules.bible, ref: ref), ref).words
                let document = try XCTUnwrap(PSContentReader.shared.chapterDocument(
                    module: BundledModules.bible, ref: ref, kind: .bible,
                    options: .init(strongs: false, morphs: false, footnotes: false,
                                   redLetter: true, headings: false)
                ), ref)
                for verse in document.verses where verse.number > 0 {
                    let letters = verse.runs.filter { $0.text.contains(where: \.isLetter) }
                    let red = letters.filter { $0.style.contains(.wordOfChrist) }.count
                    let own = try XCTUnwrap(words[verse.number], "\(ref):\(verse.number)")
                    let christs = own.filter(\.isWordOfChrist).count
                    for (index, word) in own.enumerated() where word.isWordOfChrist {
                        marked.append("\(book.osisName) \(number):\(verse.number) \(index)")
                    }
                    if red == 0 {
                        XCTAssertEqual(christs, 0, "\(ref):\(verse.number)")
                    } else if red == letters.count {
                        XCTAssertEqual(christs, own.count, "\(ref):\(verse.number)")
                        wholeVerses += 1
                    } else {
                        XCTAssertTrue((1..<own.count).contains(christs), "\(ref):\(verse.number)")
                        mixedVerses += 1
                    }
                }
            }
        }
        XCTAssertEqual([wholeVerses, mixedVerses, marked.count], [1401, 627, 32_836])
        let digest = SHA256.hash(data: Data(marked.joined(separator: "\n").utf8))
        XCTAssertEqual(digest.map { String(format: "%02x", $0) }.joined(),
                       "cc9908a2b44ef0a9a64bb2ea55b96cadc3a0e5fc8359a9a6f7003d7708ee8287")
    }

    /// Where the change of colour falls, in the verses that make it hard.
    func testChristsWordsBeginAndEndWhereTheKJVsDo() throws {
        let store = try XCTUnwrap(PSInterlinearStore.shared, "PSInterlinear.sqlite is not usable.")
        func christs(_ ref: String, _ verse: Int) throws -> String {
            try XCTUnwrap(store.chapter(module: BundledModules.bible, ref: ref)?.words[verse])
                .map { $0.isWordOfChrist ? $0.original : "|" }
                .joined(separator: " ")
                .replacingOccurrences(of: "\\|( \\|)*", with: "|", options: .regularExpression)
        }
        // A narrator, then Christ.
        XCTAssertEqual(try christs("John 3", 3),
                       "| ἀμὴν ἀμὴν λέγω σοι· ἐὰν μή τις γεννηθῇ ἄνωθεν, οὐ δύναται"
                           + " ἰδεῖν τὴν βασιλείαν τοῦ θεοῦ.")
        // One word, in the middle.
        XCTAssertEqual(try christs("Matthew 14", 29), "| ἐλθέ. |")
        // Twice, with the narrator between.
        XCTAssertEqual(try christs("Luke 8", 45),
                       "| τίς ὁ ἁψάμενός μου; | τίς ὁ ἁψάμενός μου.")
        // "He said that": the narrator's, but Christ's where the KJV has "That".
        XCTAssertEqual(try christs("Mark 14", 72),
                       "| πρὶν ἀλέκτορα φωνῆσαι δίς, ἀπαρνήσῃ με τρίς. |")
        XCTAssertTrue(try christs("Luke 6", 5).hasPrefix("| ὅτι· κύριός"))
        // The KJV's "saith he" has no Greek: one run, where the English is two.
        XCTAssertEqual(try christs("Acts 1", 4),
                       "| περιμένειν τὴν ἐπαγγελίαν τοῦ πατρὸς ἣν ἠκούσατέ μου·")
    }

    /// The words are the ones a tap looks up: every number is a lexicon key.
    func testTheBundledFilesNumbersAreInTheLexicons() throws {
        let store = try XCTUnwrap(PSInterlinearStore.shared, "PSInterlinear.sqlite is not usable.")
        let content = try XCTUnwrap(PSContentStore.shared)
        for (book, chapter) in [("Gen", 1), ("Ps", 3), ("Dan", 2), ("Matt", 26), ("John", 3)] {
            let words = try XCTUnwrap(store.chapter(bookOsis: book, chapter: chapter))
                .words.values.joined()
            for number in Set(words.flatMap(\.strongs)) {
                let module = number.hasPrefix("H")
                    ? BundledModules.strongsHebrew : BundledModules.strongsGreek
                XCTAssertNotNil(content.dictEntry(module: module, key: String(number.dropFirst())),
                                "\(number) in \(book) \(chapter)")
            }
        }
    }
}
