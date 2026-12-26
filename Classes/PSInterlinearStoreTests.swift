//
//  PSInterlinearStoreTests.swift
//  SimpleScriptureTests
//
//  The interlinear database's reader: against small files made here, for the
//  format and for what a broken file does, and against the bundled one.
//

import XCTest
import SQLite3
import zlib
@testable import SimpleScripture

final class PSInterlinearStoreTests: XCTestCase {

    // MARK: - Files made for a test

    private struct Chapter {
        var book: String
        var number: Int
        /// One per word, its six fields.
        var words: [[String]]
        /// What `raw_size` says; the true size when nil.
        var rawSize: Int?
    }

    private static let genesis = Chapter(book: "Gen", number: 1, words: [
        ["1", "בְּרֵאשִׁ֖ית", "bereshit", "in beginning", "H07225", "HR/Ncfsa"],
        ["1", "בָּרָ֣א", "bara", "he created", "H01254", "HVqp3ms"],
        ["2", "אֵ֥ת", "et", "<obj.>", "", ""],
    ])

    private func makeFile(chapters: [Chapter], schemaVersion: String? = "1",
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

    func testAWordCarriesItsSixFields() throws {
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
        // An id counts over the chapter, not the verse. The last two fields may
        // be empty: a word no lexicon has, and one with no parsing.
        XCTAssertEqual(chapter.words[2], [
            InterlinearWord(id: 2, verse: 2, original: "אֵ֥ת", transliteration: "et",
                            gloss: "<obj.>", strongs: [], parsing: nil),
        ])
    }

    func testTheScriptAndSeveralNumbersOnAWord() throws {
        let store = try XCTUnwrap(PSInterlinearStore(path: makeFile(chapters: [
            Chapter(book: "John", number: 3, words: [
                ["16", "οὕτως", "houtōs", "thus", "G3779", ""],
                ["16", "κἀγώ", "kagō", "and I", "G2532 G1473", ""],
            ]),
        ])))
        let chapter = try XCTUnwrap(store.chapter(bookOsis: "John", chapter: 3))
        XCTAssertEqual(chapter.script, .greek)
        XCTAssertFalse(chapter.script.isRightToLeft)
        XCTAssertEqual(chapter.words[16]?.map(\.strongs), [["G3779"], ["G2532", "G1473"]])
    }

    /// The store keeps the last two chapters it read. The third pushes out the one
    /// read longest ago, and each still answers with its own words.
    func testTheChaptersKeptInMemoryAreTheirOwn() throws {
        let chapters = (1...3).map { number in
            Chapter(book: "Gen", number: number,
                    words: [["1", "א", "a", "chapter \(number)", "", ""]])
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
        XCTAssertNil(PSInterlinearStore(path: try makeFile(chapters: [], schemaVersion: "2")))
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
            Chapter(book: "Gen", number: 2, words: [["1", "א", "a", "gloss", ""]]),
            Chapter(book: "Gen", number: 3, words: [["one", "א", "a", "gloss", "", ""]]),
            Chapter(book: "Gen", number: 4, words: [["1", "", "a", "gloss", "", ""]]),
            Chapter(book: "Gen", number: 5, words: [["1", "א", "a", "gloss", "", ""]], rawSize: 3),
            Chapter(book: "Gen", number: 6, words: [["1", "א", "a", "gloss", "", ""]], rawSize: 99),
            // Neither is a size to allocate: both would trap.
            Chapter(book: "Gen", number: 7, words: [["1", "א", "a", "gloss", "", ""]], rawSize: -1),
            Chapter(book: "Gen", number: 8, words: [["1", "א", "a", "gloss", "", ""]], rawSize: .max),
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
            Chapter(book: "Gen", number: 1, words: [["1", "א", "a", "gloss", "H01", "HXx"]]),
        ]), reportFailures: false))
        let word = try XCTUnwrap(store.chapter(bookOsis: "Gen", chapter: 1)?.words[1]?.first)
        XCTAssertNil(word.parsing)
        XCTAssertEqual(word.strongs, ["H01"])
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
                if chapter.words[0] != nil {
                    XCTAssertEqual(book.osisName, "Ps", name)
                    titles += 1
                }
            }
        }
        // The Psalms with a title of their own.
        XCTAssertEqual(titles, 116)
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
