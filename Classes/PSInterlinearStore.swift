//
//  PSInterlinearStore.swift
//  PocketSword
//
//  Read-only access to the interlinear database (Resources/PSInterlinear.sqlite):
//  the Hebrew, Aramaic or Greek words of every KJV verse, each with its
//  transliteration, an English gloss, its Strong's numbers, its parsing and
//  whether it is Christ's.
//  `tools/interlinear/` builds the file and says where its content comes from.
//
//  Schema v2:
//
//    content_meta(key, value)       -- schemaVersion, module, counts, source
//    chapters(book_osis, chapter, raw_size, blob)
//    parsings(code, abbreviation, description)
//
//  A chapter's blob is zlib-with-header, like PSContent.sqlite's, and `raw_size`
//  is its exact inflated length. Inflated it is one record per word, in reading
//  order, split on U+001E; a record is seven fields split on U+001F:
//
//    verse, original, transliteration, gloss, Strong's numbers, parsing code,
//    "1" for a word of Christ's
//
//  The verse is the KJV's, 0 for the words of a Psalm's title. The numbers are
//  separated by spaces and spelled as the KJV module spells them (`H0430`,
//  `H01254`, `G2316`). The last three fields may be empty. Christ's words are the
//  ones the KJV module has in red, found in the Greek when the file is built.
//
//  FAILURE POLICY. The Bible reads without this file, so nothing here is fatal,
//  unlike PSContentStore. A file that is missing, unreadable or of another
//  schema version is logged and there is no store: the reader then offers no
//  Interlinear row. One bad chapter is loud and nil (`PSContentStore.fail`), and
//  is read as an ordinary chapter without its original words.
//

import Foundation
import SQLite3

/// What a word's parsing code says.
struct InterlinearParsing: Equatable, Hashable {
    /// The short form shown under the word (`V-Qal-Perf-3ms`, `N-NSM`).
    let abbreviation: String
    /// The same in plain English.
    let description: String
}

/// One word of the original text.
struct InterlinearWord: Identifiable, Equatable, Hashable {
    /// Its place in the chapter, from 0, a Psalm's title included.
    let id: Int
    /// The KJV verse it belongs to; 0 for a word of a Psalm's title.
    let verse: Int
    /// As printed, with its points, accents and punctuation.
    let original: String
    let transliteration: String
    /// `<x>` marks a word that is in the original and not translated, `[x]` one
    /// the English supplies.
    let gloss: String
    /// Its lexicon numbers as the KJV's own markers write them. Empty for a word
    /// the lexicons do not have.
    let strongs: [String]
    let parsing: InterlinearParsing?
    /// Whether it is one of the words of Christ, which the KJV prints in red.
    var isWordOfChrist = false
}

/// The original words of one chapter.
struct InterlinearChapter: Equatable {
    enum Script: Equatable {
        /// Hebrew and Aramaic, read right to left.
        case hebrew
        case greek

        var isRightToLeft: Bool { self == .hebrew }
    }

    let script: Script
    /// In reading order, keyed by KJV verse. Verse 0 is a Psalm's title.
    let words: [Int: [InterlinearWord]]
}

final class PSInterlinearStore: @unchecked Sendable {

    static let expectedSchemaVersion = 2

    /// The store over the bundled file, nil when it is missing or unusable.
    static let shared: PSInterlinearStore? = {
        guard let url = Bundle.main.url(forResource: "PSInterlinear", withExtension: "sqlite") else {
            alog("PSInterlinearStore: PSInterlinear.sqlite is not in the app bundle")
            return nil
        }
        return PSInterlinearStore(path: url.path)
    }()

    /// The Bible the words are divided into verses for.
    let module: String

    private let db: OpaquePointer
    /// As in PSContentStore: the handle, the statement and the caches are used
    /// from this queue alone.
    private let queue = DispatchQueue(label: "org.timsam.SimpleScripture.interlinearstore")
    /// Only the negative tests set this false (`PSContentStore.fail`).
    private let reportFailures: Bool

    /// The last chapters read, newest last: a display toggle, a font change or a
    /// bookmark draws the same chapter again.
    private var recentChapters: [(key: String, chapter: InterlinearChapter)] = []
    private static let recentChapterLimit = 2

    /// Internal rather than private so tests can open a broken copy.
    init?(path: String, reportFailures: Bool = true) {
        self.reportFailures = reportFailures
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil)
        guard rc == SQLITE_OK, let handle else {
            alog("PSInterlinearStore: cannot open \(path): \(rc)")
            if handle != nil { sqlite3_close(handle) }
            return nil
        }
        let meta = Self.readMeta(handle)
        guard Int(meta["schemaVersion"] ?? "") == Self.expectedSchemaVersion,
              let module = meta["module"], !module.isEmpty else {
            alog("PSInterlinearStore: schemaVersion is \(meta["schemaVersion"] ?? "absent"),"
                 + " expected \(Self.expectedSchemaVersion); module is \(meta["module"] ?? "absent")")
            sqlite3_close(handle)
            return nil
        }
        db = handle
        self.module = module
    }

    deinit {
        sqlite3_close(db)
    }

    /// Whether the file has the original words of `module`.
    func hasModule(_ module: String?) -> Bool {
        module == self.module
    }

    /// The words of the chapter `ref` names ("Genesis 1"), or nil when the file
    /// has none for `module` or the ref does not resolve.
    func chapter(module: String, ref: String,
                 resolver: PSBookOSISResolver? = .shared) -> InterlinearChapter? {
        guard hasModule(module),
              let (book, chapter) = resolver?.resolve(ref: ref) else { return nil }
        return self.chapter(bookOsis: book.osisName, chapter: chapter)
    }

    /// The words of one chapter. The file has every chapter of the KJV, so a
    /// chapter it lacks is a broken file, and reported like a malformed one.
    func chapter(bookOsis: String, chapter: Int) -> InterlinearChapter? {
        queue.sync {
            let key = "\(bookOsis) \(chapter)"
            if let index = recentChapters.firstIndex(where: { $0.key == key }) {
                let hit = recentChapters.remove(at: index)
                recentChapters.append(hit)
                return hit.chapter
            }
            guard let read = readChapter(bookOsis: bookOsis, chapter: chapter) else { return nil }
            recentChapters.append((key, read))
            if recentChapters.count > Self.recentChapterLimit {
                recentChapters.removeFirst()
            }
            return read
        }
    }

    // MARK: - Reading

    private func fail(_ message: String) {
        PSContentStore.fail("interlinear: \(message)", report: reportFailures)
    }

    /// See `PSContentStore.transient`: with SQLITE_STATIC the query matches nothing.
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static func text(_ statement: OpaquePointer, _ column: Int32) -> String {
        guard let text = sqlite3_column_text(statement, column) else { return "" }
        return String(cString: text)
    }

    private static func readMeta(_ db: OpaquePointer) -> [String: String] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT key, value FROM content_meta;", -1,
                                 &statement, nil) == SQLITE_OK, let statement else { return [:] }
        defer { sqlite3_finalize(statement) }
        var meta: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            meta[text(statement, 0)] = text(statement, 1)
        }
        return meta
    }

    /// Every parsing code's meaning, read whole the first time a chapter is. On
    /// `queue`.
    private lazy var parsings: [String: InterlinearParsing] = {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT code, abbreviation, description FROM parsings;", -1,
                                 &statement, nil) == SQLITE_OK, let statement else {
            fail("parsings is unreadable: \(String(cString: sqlite3_errmsg(db)))")
            return [:]
        }
        defer { sqlite3_finalize(statement) }
        var parsings: [String: InterlinearParsing] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            parsings[Self.text(statement, 0)] = InterlinearParsing(
                abbreviation: Self.text(statement, 1),
                description: Self.text(statement, 2)
            )
        }
        return parsings
    }()

    /// On `queue`.
    private func readChapter(bookOsis: String, chapter: Int) -> InterlinearChapter? {
        let name = "\(bookOsis) \(chapter)"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            db, "SELECT raw_size, blob FROM chapters WHERE book_osis=? AND chapter=?;", -1,
            &statement, nil
        ) == SQLITE_OK, let statement else {
            fail("chapters is unreadable: \(String(cString: sqlite3_errmsg(db)))")
            return nil
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, bookOsis, -1, Self.transient)
        sqlite3_bind_int(statement, 2, Int32(chapter))
        guard sqlite3_step(statement) == SQLITE_ROW,
              let bytes = sqlite3_column_blob(statement, 1) else {
            fail("\(name) is not in the file")
            return nil
        }
        let rawSize = Int(sqlite3_column_int64(statement, 0))
        let blob = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 1)))
        guard let raw = PSContentStore.inflate(blob, expected: rawSize, report: reportFailures),
              let joined = String(data: raw, encoding: .utf8) else {
            fail("\(name) does not inflate to \(rawSize) bytes of UTF-8")
            return nil
        }
        return parse(joined, name: name)
    }

    /// On `queue`.
    private func parse(_ joined: String, name: String) -> InterlinearChapter? {
        var words: [Int: [InterlinearWord]] = [:]
        // Split at the separators' bytes, as `PSContentStore.chapterRecords` does
        // and for its reason: in UTF-8 they are those characters and nothing else.
        let records = joined.utf8.split(separator: 0x1E, omittingEmptySubsequences: false)
        for (index, record) in records.enumerated() {
            let fields = record.split(separator: 0x1F, omittingEmptySubsequences: false)
                .map { String(Substring($0)) }
            guard fields.count == 7, let verse = Int(fields[0]), verse >= 0,
                  !fields[1].isEmpty else {
                fail("\(name): word \(index) is not a verse and six fields")
                return nil
            }
            let parsing = parsings[fields[5]]
            if parsing == nil, !fields[5].isEmpty {
                fail("\(name): word \(index) has the unknown parsing code '\(fields[5])'")
            }
            words[verse, default: []].append(InterlinearWord(
                id: index,
                verse: verse,
                original: fields[1],
                transliteration: fields[2],
                gloss: fields[3],
                strongs: fields[4].split(separator: " ").map(String.init),
                parsing: parsing,
                isWordOfChrist: fields[6] == "1"
            ))
        }
        // A chapter is in one script or the other, whichever its words are in.
        let isHebrew = joined.unicodeScalars.contains { (0x0590...0x05FF).contains($0.value) }
        return InterlinearChapter(script: isHebrew ? .hebrew : .greek, words: words)
    }
}
