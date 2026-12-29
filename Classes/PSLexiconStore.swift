//
//  PSLexiconStore.swift
//  PocketSword
//
//  Read-only access to the lexicon database (Resources/PSLexicon.sqlite): what
//  the Dictionary's lists, its search and its entry pages need to know about an
//  entry beyond the entry's own text, which stays in PSContent.sqlite.
//  `tools/lexicon/` builds the file from the two other databases, and its README
//  says how each column is worked out.
//
//  Schema v1:
//
//    content_meta(key, value)
//    entries(id, module, key, headword, translit, gloss, names, forms,
//            occurrences, kjv_verses, original_verses, search_verses, section)
//    sections(id, module, label, name)     -- a letter, or a part of speech
//    renderings(entry, rank, text, count, search)
//                                          -- the KJV's words for the entry
//    links(target, source)                 -- which entries refer to which
//    definitions                           -- FTS5, contentless; rowid = entries.id
//
//  `module` is the place of the lexicon in `BundledModules.lexicons`. `names`,
//  `forms` and `search` are folded search text: ` phrase | phrase | `, so that
//  ` x ` in one is a whole word of it and ` x` the start of one.
//
//  FAILURE POLICY. As PSInterlinearStore: nothing here is fatal. A file that is
//  missing or of another version is logged and there is no store, and the
//  Dictionary lists its entries by number alone. A failed query is loud and
//  answers with nothing.
//

import Foundation
import SQLite3

/// One entry of one lexicon. A cross-link can lead from the Greek lexicon into
/// the Hebrew one, and both number from 00001, so a key alone does not name one.
struct LexiconEntryID: Hashable, Sendable {
    let module: String
    /// As the lexicon has it: `00430`, `V-PAI-3S`.
    let key: String

    /// How a reader writes it: `H430`, `G26`, `V-PAI-3S`.
    var reference: String {
        switch module {
        case BundledModules.strongsGreek: "G" + Self.unpadded(key)
        case BundledModules.strongsHebrew: "H" + Self.unpadded(key)
        default: key
        }
    }

    /// `StrongsRealGreek/00026`, as it is saved (`DictionaryStore`).
    var storedValue: String { "\(module)/\(key)" }

    init(module: String, key: String) {
        self.module = module
        // The two Strong's lexicons are keyed by five digits. A link or a number
        // someone typed may have fewer.
        let isNumber = !key.isEmpty && key.utf8.allSatisfy { (0x30...0x39).contains($0) }
        self.key = isNumber && module != BundledModules.morphGreek && key.count < 5
            ? String(repeating: "0", count: 5 - key.count) + key : key
    }

    /// Nil for anything that does not name one of the bundled lexicons.
    init?(storedValue: String) {
        let parts = storedValue.split(separator: "/", maxSplits: 1)
        guard parts.count == 2, BundledModules.lexicons.contains(String(parts[0])) else { return nil }
        self.init(module: String(parts[0]), key: String(parts[1]))
    }

    /// The entry of a Strong's number as a reader or a marker writes it: `G26`,
    /// `H0430`. Nil for anything else.
    init?(strongsReference: String) {
        let digits = strongsReference.dropFirst()
        guard let prefix = strongsReference.first, !digits.isEmpty,
              digits.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
        let number = Self.unpadded(String(digits))
        switch prefix {
        case "G", "g": self.init(module: BundledModules.strongsGreek, key: number)
        case "H", "h": self.init(module: BundledModules.strongsHebrew, key: number)
        default: return nil
        }
    }

    private static func unpadded(_ key: String) -> String {
        let digits = key.drop { $0 == "0" }
        return digits.isEmpty ? "0" : String(digits)
    }
}

/// An entry as a list shows it.
struct LexiconRow: Identifiable, Equatable, Sendable {
    let id: LexiconEntryID
    /// The Hebrew or Greek word; a grammar code. Empty without the database.
    var headword = ""
    var transliteration = ""
    /// The KJV's commonest words for it, or plain English for a grammar code.
    var gloss = ""
    /// How many times the KJV is tagged with it.
    var occurrences = 0
}

/// A letter of the alphabet, or a part of speech.
struct LexiconSection: Identifiable, Equatable, Sendable {
    let id: Int
    /// What the index down the side shows: `Α`, `א`.
    let label: String
    let name: String
    let rows: [LexiconRow]
}

/// How the KJV translates a word, and how often.
struct LexiconRendering: Identifiable, Equatable, Sendable {
    let id: Int
    let text: String
    let count: Int
}

/// What an entry's page shows around the entry's own text.
struct LexiconDetail: Equatable, Sendable {
    let row: LexiconRow
    /// Verses the KJV is tagged with the number in.
    let kjvVerses: Int
    /// Verses whose Hebrew or Greek has the word.
    let originalVerses: Int
    /// Verses in either, which are the ones a Strong's search lists.
    let searchVerses: Int
    /// The commonest first, at most twelve.
    let renderings: [LexiconRendering]
    /// The entries whose text links to this one, in the lexicons' order.
    let related: [LexiconRow]

    /// The verses Find all occurrences lists: what a Strong's search finds.
    var foundVerses: Int { searchVerses }

    /// The uses that `renderings` does not count: in a translation past the twelfth, or with
    /// no word of their own in the KJV, as most of ὁ's.
    var otherRenderings: Int {
        max(0, row.occurrences - renderings.reduce(0) { $0 + $1.count })
    }

    /// False for a word in neither the KJV nor its originals, and for a grammar
    /// code.
    var isUsed: Bool { searchVerses > 0 }

    /// The KJV leaves most uses of some words untagged: H3605, "all", is tagged
    /// in 24 of the 4,241 verses that have it. Its counts then say little about
    /// the word, and the page says so. 91 words are under nine tenths.
    var isUndertagged: Bool {
        Double(kjvVerses) < 0.9 * Double(originalVerses)
    }
}

/// What a search found in one lexicon, best first.
struct LexiconSearchGroup: Identifiable, Equatable, Sendable {
    let module: String
    let rows: [LexiconRow]
    /// How many it found, which can be more than it lists.
    let total: Int

    var id: String { module }
}

final class PSLexiconStore: @unchecked Sendable {

    static let expectedSchemaVersion = 1

    /// The store over the bundled file, nil when it is missing or unusable.
    static let shared: PSLexiconStore? = {
        guard let url = Bundle.main.url(forResource: "PSLexicon", withExtension: "sqlite") else {
            alog("PSLexiconStore: PSLexicon.sqlite is not in the app bundle")
            return nil
        }
        return PSLexiconStore(path: url.path)
    }()

    private let db: OpaquePointer
    /// The handle is used from this queue alone, as in PSContentStore.
    private let queue = DispatchQueue(label: "org.timsam.SimpleScripture.lexiconstore")
    /// Only the negative tests set this false (`PSContentStore.fail`).
    private let reportFailures: Bool

    /// Internal rather than private so tests can open a broken copy.
    init?(path: String, reportFailures: Bool = true) {
        self.reportFailures = reportFailures
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil)
        guard rc == SQLITE_OK, let handle else {
            alog("PSLexiconStore: cannot open \(path): \(rc)")
            if handle != nil { sqlite3_close(handle) }
            return nil
        }
        db = handle
        let version = queue.sync {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(
                handle, "SELECT value FROM content_meta WHERE key='schemaVersion';", -1, &statement, nil
            ) == SQLITE_OK, let statement else { return "" }
            defer { sqlite3_finalize(statement) }
            return sqlite3_step(statement) == SQLITE_ROW ? Self.text(statement, 0) : ""
        }
        guard Int(version) == Self.expectedSchemaVersion else {
            alog("PSLexiconStore: schemaVersion is \(version.isEmpty ? "absent" : version),"
                 + " expected \(Self.expectedSchemaVersion)")
            return nil
        }
    }

    deinit {
        sqlite3_close(db)
    }

    // MARK: - Lists

    /// A lexicon's entries under its letters or its parts of speech, in its own
    /// order. Leaves out what the file gives no section: the 101 Greek numbers
    /// Strong did not use.
    func sections(module: String) -> [LexiconSection] {
        guard let index = Self.index(of: module) else { return [] }
        return queue.sync {
            var rows: [Int: [LexiconRow]] = [:]
            read("SELECT \(Self.rowColumns), section FROM entries"
                 + " WHERE module=? AND section IS NOT NULL ORDER BY id;", [.int(index)]) {
                rows[Self.int($0, 6), default: []].append(Self.row($0))
            }
            var sections: [LexiconSection] = []
            read("SELECT id, label, name FROM sections WHERE module=? ORDER BY id;", [.int(index)]) {
                let id = Self.int($0, 0)
                sections.append(LexiconSection(id: id, label: Self.text($0, 1), name: Self.text($0, 2),
                                               rows: rows[id] ?? []))
            }
            return sections
        }
    }

    /// The rows of `ids`, in the order given, without those the file has not got.
    func rows(_ ids: [LexiconEntryID]) -> [LexiconRow] {
        queue.sync { ids.compactMap { rowLocked($0) } }
    }

    // MARK: - An entry

    func detail(_ id: LexiconEntryID) -> LexiconDetail? {
        guard let index = Self.index(of: id.module) else { return nil }
        return queue.sync {
            var found: (entry: Int, row: LexiconRow, kjv: Int, original: Int, search: Int)?
            read("SELECT \(Self.rowColumns), id, kjv_verses, original_verses, search_verses"
                 + " FROM entries WHERE module=? AND key=?;", [.int(index), .text(id.key)]) {
                found = (entry: Self.int($0, 6), row: Self.row($0),
                         kjv: Self.int($0, 7), original: Self.int($0, 8), search: Self.int($0, 9))
            }
            guard let found else { return nil }
            var renderings: [LexiconRendering] = []
            read("SELECT rank, text, count FROM renderings WHERE entry=? ORDER BY rank;", [.int(found.entry)]) {
                renderings.append(LexiconRendering(id: Self.int($0, 0), text: Self.text($0, 1),
                                                   count: Self.int($0, 2)))
            }
            var related: [LexiconRow] = []
            read("SELECT \(Self.rowColumns) FROM links JOIN entries ON entries.id=links.source"
                 + " WHERE links.target=? ORDER BY links.source;", [.int(found.entry)]) {
                related.append(Self.row($0))
            }
            return LexiconDetail(row: found.row, kjvVerses: found.kjv, originalVerses: found.original,
                                 searchVerses: found.search, renderings: renderings, related: related)
        }
    }

    // MARK: - Search

    /// What `query` finds in the three lexicons, one group each, the group with
    /// the best match first and at most `limit` rows in each.
    ///
    /// In a group, best first:
    ///  1. the number itself (`G26`, `26`, `00026`);
    ///  2. a score. The word itself, in its own script or in Roman letters, has
    ///     its number of occurrences, and never less than 50. A word the KJV
    ///     translates that way has the count of it times the share of the word's
    ///     uses it is: by count alone ὁ, "the", came near the top of a search for
    ///     anything. Its inflections count with it (sin, sinned);
    ///  3. words it is the beginning of, and words with a translation it is the
    ///     beginning of, by the same score. An ending does not say which is an
    ///     inflection: earth is no form of ear, nor mother of moth. So a word
    ///     goes above only if the KJV has the query itself for it;
    ///  4. words with an inflection that is or begins with it;
    ///  5. entries with all of its words in their text.
    ///
    /// One pass over the file's tables. Call it off the main thread.
    func search(_ query: String, limit: Int) -> [LexiconSearchGroup] {
        guard let query = PSLexiconQuery(query) else { return [] }
        return queue.sync {
            var found: [Int: Match] = [:]
            func note(_ entry: Int, tier: Int, score: Double = 0) {
                var match = found[entry] ?? Match(tier: tier, score: 0)
                match.tier = min(match.tier, tier)
                match.score += score
                found[entry] = match
            }

            if let number = query.number {
                read("SELECT id FROM entries WHERE key=? AND module<2 AND section IS NOT NULL"
                     + " AND (?='' OR module=(?='H'));",
                     [.text(number.key), .text(number.prefix), .text(number.prefix)]) {
                    note(Self.int($0, 0), tier: 0)
                }
            }
            read("SELECT id FROM entries WHERE module=2 AND key=? COLLATE NOCASE;", [.text(query.typed)]) {
                note(Self.int($0, 0), tier: 0)
            }

            let whole = "% \(query.folded) %", start = "% \(query.folded)%"
            read("SELECT id, occurrences, names LIKE ?, names LIKE ?, module=2 FROM entries"
                 + " WHERE (names LIKE ? OR forms LIKE ?) AND section IS NOT NULL;",
                 [.text(whole), .text(start), .text(start), .text(start)]) {
                let entry = Self.int($0, 0)
                let score = Double(max(50, Self.int($0, 1)))
                if Self.int($0, 2) == 1, Self.int($0, 4) == 0 {
                    note(entry, tier: 1, score: score)
                } else if Self.int($0, 3) == 1 {
                    note(entry, tier: 2, score: score * PSLexiconQuery.Fit.begins.weight)
                } else {
                    note(entry, tier: 3)
                }
            }
            read("SELECT entry, renderings.search, count, occurrences FROM renderings"
                 + " JOIN entries ON entries.id=entry WHERE renderings.search LIKE ?;", [.text(start)]) {
                let count = Double(Self.int($0, 2))
                let fit = PSLexiconQuery.Fit(of: query.folded, in: Self.text($0, 1))
                note(Self.int($0, 0), tier: fit == .whole ? 1 : 2,
                     score: fit.weight * count * count / Double(max(1, Self.int($0, 3))))
            }

            if let expression = query.definitionExpression {
                read("SELECT rowid FROM definitions WHERE definitions MATCH ?;", [.text(expression)]) {
                    note(Self.int($0, 0), tier: 4)
                }
            }
            return groupsLocked(found, limit: limit)
        }
    }

    private struct Match {
        /// The best of the ways it matched, 0 first (`search`'s list).
        var tier: Int
        var score: Double
    }

    /// On `queue`.
    private func groupsLocked(_ found: [Int: Match], limit: Int) -> [LexiconSearchGroup] {
        guard !found.isEmpty else { return [] }
        struct Hit { let entry: Int; let match: Match; let occurrences: Int }
        var hits = [[Hit]](repeating: [], count: BundledModules.lexicons.count)
        // Every entry's module and count is one short scan; asking for each of
        // some thousands found is as many lookups.
        read("SELECT id, module, occurrences FROM entries WHERE section IS NOT NULL;", []) {
            let entry = Self.int($0, 0)
            guard let match = found[entry] else { return }
            hits[Self.int($0, 1)].append(Hit(entry: entry, match: match, occurrences: Self.int($0, 2)))
        }
        func isBetter(_ a: Hit, _ b: Hit) -> Bool {
            if a.match.tier != b.match.tier { return a.match.tier < b.match.tier }
            if a.match.score != b.match.score { return a.match.score > b.match.score }
            if a.occurrences != b.occurrences { return a.occurrences > b.occurrences }
            return a.entry < b.entry
        }
        return hits.enumerated()
            .filter { !$0.element.isEmpty }
            .map { index, hits in (index: index, hits: hits.sorted(by: isBetter)) }
            .sorted { a, b in
                let (a0, b0) = (a.hits[0].match, b.hits[0].match)
                if a0.tier != b0.tier { return a0.tier < b0.tier }
                if a0.score != b0.score { return a0.score > b0.score }
                return a.index < b.index
            }
            .map { index, hits in
                LexiconSearchGroup(module: BundledModules.lexicons[index],
                                   rows: hits.prefix(limit).compactMap { rowLocked(entry: $0.entry) },
                                   total: hits.count)
            }
    }

    // MARK: - Reading

    private static func index(of module: String) -> Int? {
        BundledModules.lexicons.firstIndex(of: module)
    }

    private static let rowColumns =
        "entries.module, entries.key, entries.headword, entries.translit, entries.gloss, entries.occurrences"

    private static func row(_ statement: OpaquePointer) -> LexiconRow {
        LexiconRow(
            id: LexiconEntryID(module: BundledModules.lexicons[int(statement, 0)], key: text(statement, 1)),
            headword: text(statement, 2),
            transliteration: text(statement, 3),
            gloss: text(statement, 4),
            occurrences: int(statement, 5)
        )
    }

    /// On `queue`.
    private func rowLocked(_ id: LexiconEntryID) -> LexiconRow? {
        guard let index = Self.index(of: id.module) else { return nil }
        var row: LexiconRow?
        read("SELECT \(Self.rowColumns) FROM entries WHERE module=? AND key=?;",
             [.int(index), .text(id.key)]) { row = Self.row($0) }
        return row
    }

    /// On `queue`.
    private func rowLocked(entry: Int) -> LexiconRow? {
        var row: LexiconRow?
        read("SELECT \(Self.rowColumns) FROM entries WHERE id=?;", [.int(entry)]) { row = Self.row($0) }
        return row
    }

    private enum Value {
        case int(Int)
        case text(String)
    }

    /// See `PSContentStore.transient`: with SQLITE_STATIC the query matches nothing.
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static func text(_ statement: OpaquePointer, _ column: Int32) -> String {
        guard let text = sqlite3_column_text(statement, column) else { return "" }
        return String(cString: text)
    }

    private static func int(_ statement: OpaquePointer, _ column: Int32) -> Int {
        Int(sqlite3_column_int64(statement, column))
    }

    /// Runs `sql` and hands each row to `each`. On `queue`.
    private func read(_ sql: String, _ values: [Value], each: (OpaquePointer) -> Void) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            PSContentStore.fail("lexicon: \(String(cString: sqlite3_errmsg(db))) in \(sql)",
                                report: reportFailures)
            return
        }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            switch value {
            case .int(let int): sqlite3_bind_int64(statement, Int32(index + 1), Int64(int))
            case .text(let text): sqlite3_bind_text(statement, Int32(index + 1), text, -1, Self.transient)
            }
        }
        var rc = sqlite3_step(statement)
        while rc == SQLITE_ROW {
            each(statement)
            rc = sqlite3_step(statement)
        }
        if rc != SQLITE_DONE {
            PSContentStore.fail("lexicon: \(String(cString: sqlite3_errmsg(db))) in \(sql)",
                                report: reportFailures)
        }
    }
}

/// What someone typed in the Dictionary's search field, read the ways an entry
/// can match it.
struct PSLexiconQuery: Equatable {
    /// The query without spaces at its ends.
    let typed: String
    /// Folded as the file's `names` and `forms` are.
    let folded: String

    /// Nil when there is nothing in it to look for.
    init?(_ query: String) {
        // Cut, because SQLite takes a pattern of 50,000 bytes for a mistake, and a
        // long text can be pasted.
        typed = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        folded = Self.fold(typed)
        guard !folded.isEmpty else { return nil }
    }

    /// A Strong's number, padded as the lexicons' keys are, and its letter if it
    /// has one: `G26`, `h0430`, `26`. Nil for anything else.
    var number: (prefix: String, key: String)? {
        var digits = Substring(typed)
        var prefix = ""
        if let first = digits.first, "GgHh".contains(first) {
            prefix = first.uppercased()
            digits = digits.dropFirst().drop { $0 == " " }
        }
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
              let value = Int(digits), value > 0, value < 100_000 else { return nil }
        let bare = String(value)
        return (prefix, String(repeating: "0", count: 5 - bare.count) + bare)
    }

    /// Every word of the query, the last one only begun, as FTS5 takes it. The
    /// words are cut where FTS5 cut the definitions', at an apostrophe too: wife's
    /// is wife and s. Nil for a query in other letters than the definitions': FTS5
    /// could cut a word of it in two, and the index, which has no positions,
    /// answers two words in a row with an error.
    var definitionExpression: String? {
        let text = PSSearchQuery.foldForIndex(typed)
        let words = text.split { !$0.isLetter && !$0.isNumber }
        guard let last = words.last,
              words.allSatisfy({ $0.unicodeScalars.allSatisfy { $0.value < 0x250 } }) else { return nil }
        return (words.dropLast().map { "\"\($0)\"" } + ["\"\(last)\"*"]).joined(separator: " AND ")
    }

    /// The same folding as `tools/lexicon/build_lexicon.py`'s: the search index's,
    /// then one form of sigma and of the Hebrew letters that change at the end of
    /// a word, no apostrophes, breathings or signs for aleph and ayin, and a
    /// single space for anything else that is not a letter or a digit. The maqaf,
    /// which is Hebrew's hyphen, goes first: `foldForIndex` takes it for a point.
    static func fold(_ text: String) -> String {
        var out = ""
        var needsSpace = false
        let text = text.replacingOccurrences(of: "\u{05BE}", with: " ")
        for scalar in PSSearchQuery.foldForIndex(text).unicodeScalars {
            if signs.contains(scalar) { continue }
            let character = Character(scalar)
            if character.isLetter || character.isNumber {
                if needsSpace, !out.isEmpty { out += " " }
                needsSpace = false
                out.unicodeScalars.append(finals[scalar] ?? scalar)
            } else {
                needsSpace = true
            }
        }
        return out
    }

    private static let signs: Set<Unicode.Scalar> = [
        "'", "\u{2019}", "\u{2018}", "\u{201B}", "\u{02BC}", "\u{02BB}", "\u{02BE}", "\u{02BF}", "`", "\u{00B4}",
    ]
    private static let finals: [Unicode.Scalar: Unicode.Scalar] = [
        "\u{03C2}": "\u{03C3}",
        "\u{05DA}": "\u{05DB}", "\u{05DD}": "\u{05DE}", "\u{05DF}": "\u{05E0}",
        "\u{05E3}": "\u{05E4}", "\u{05E5}": "\u{05E6}",
    ]

    /// How the words of a KJV translation, as the file's `renderings.search` has
    /// them, fit a query found in them.
    enum Fit {
        /// The query's words stand in it: love, in brotherly love.
        case whole
        /// They do but for the ending of the last: loveth; sinned, for sin. Going by
        /// the ending alone, so is seed for see.
        case inflected
        /// A word only begins with it: since, for sin.
        case begins

        var weight: Double { self == .begins ? 0.1 : 1 }

        init(of query: String, in search: String) {
            self = .begins
            var rest = search[...]
            while let found = rest.range(of: " " + query, options: .literal) {
                rest = rest[found.upperBound...]
                let ending = rest.prefix { $0 != " " }
                if ending.isEmpty {
                    self = .whole
                    return
                }
                // Sinned and forgetting have the last letter twice.
                if inflections.contains(ending)
                    || (ending.count > 1 && ending.first == query.last
                        && inflections.contains(ending.dropFirst())) {
                    self = .inflected
                }
            }
        }
    }

    private static let inflections: Set<Substring> = [
        "s", "es", "d", "ed", "r", "er", "rs", "ers", "ing", "st", "est", "th", "eth", "n", "en",
    ]
}
