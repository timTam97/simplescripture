//
//  PSSearchEngine.swift
//  PocketSword
//
//  SQLite FTS5-backed search engine for Bible/commentary modules. One engine
//  instance per module, keyed by module name; the underlying sqlite3 handle is
//  shared across threads (SQLITE_OPEN_FULLMUTEX).
//
//  Five things here are load-bearing, and a plausible-looking "simplification"
//  breaks each of them silently rather than loudly:
//
//   1. **`SQLITE_TRANSIENT` on every `sqlite3_bind_text`.** Bridging a Swift
//      `String` to `const char *` yields a buffer valid only for the duration of
//      the call, so the default `SQLITE_STATIC` leaves SQLite holding a dangling
//      pointer by the time `sqlite3_step` runs. The symptom is not a crash —
//      every query silently matches nothing. Same hazard for the SQL text handed
//      to `prepare_v2` / `exec`, which is why both go through `withCString`.
//   2. **`SQLITE_OPEN_FULLMUTEX` + `sqlite3_busy_timeout(2000)`, and NO serial
//      queue.** A ~30-second index build runs on one global queue while queries
//      run on another, and FULLMUTEX serialises per *call* rather than per
//      transaction — a serial queue would serialise the whole build against
//      every keystroke.
//   3. **The FTS5 schema, its seven columns and their order are fixed**, as is
//      `ORDER BY rowid` — see `runQuery`.
//   4. **`PSSearchQuery.cleanDisplayText` is applied BEFORE the emptiness test**
//      in the build loop, so it decides which rows exist at all.
//   5. **`dropIndex` must NOT remove the enclosing directory.** Every module's
//      index lives at `<Caches>/search/<module>.db`, so KJV and MHCC SHARE it —
//      removing it would delete the other's index, or leave an engine holding it
//      open writing to an unlinked file.
//
//  Errors are a plain Swift enum; callers catch generically, and cancellation
//  is reported by `SearchIndexCoordinator`. Queries return the full
//  `text_plain` and the UI highlights (see `runQuery`).
//

import Foundation
import SQLite3

/// Reported every few hundred rows during a build, on the **calling** thread.
/// Set `cancel = true` to abort cleanly; the partial DB is then dropped.
typealias PSSearchProgressBlock = (_ fraction: Float, _ cancel: inout Bool) -> Void

enum PSSearchEngineError: LocalizedError {
    case cannotOpenDatabase(String)
    case sqlite(String)
    case noContentStore
    case noRowsForModule(String)
    case contentStoreReadFailed
    case cancelled

    var errorDescription: String? {
        switch self {
        case .cannotOpenDatabase(let detail): return "cannot open the search index: \(detail)"
        case .sqlite(let detail):             return detail
        case .noContentStore:                 return "no content store"
        case .noRowsForModule(let module):    return "content store has no rows for \(module)"
        case .contentStoreReadFailed:         return "content store read failed mid-build"
        case .cancelled:                      return "Index build cancelled"
        }
    }
}

final class PSSearchEngine {

    /// Bumped when the on-disk schema or index location changes incompatibly. An
    /// index with a different version is stale and rebuilt via the existing
    /// "build a search index?" prompt — there are no migrations.
    static let schemaVersion = 5

    private let moduleName: String
    private let dbDirectory: String
    private let dbFilePath: String
    private var db: OpaquePointer?

    /// SQLITE_TRANSIENT. See point 1 in the file header.
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    // MARK: - Instance cache

    /// Keyed by module NAME. Entries are never evicted.
    private static let cacheLock = NSLock()
    private static var cache: [String: PSSearchEngine] = [:]

    /// The cached (shared) engine for the named module — a factory, not an
    /// initialiser, because it does not create a new instance.
    static func engine(forModuleName name: String) -> PSSearchEngine {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let existing = cache[name] { return existing }
        let engine = PSSearchEngine(moduleName: name)
        cache[name] = engine
        return engine
    }

    // There is deliberately no `invalidate(forModuleName:)`: nothing needs it.
    // `dropIndex()` closes the handle before unlinking the file, and a cached
    // engine whose file is gone reopens on demand (`indexIsFresh` is false while
    // it is missing), so the cache never hands back a handle to a deleted index.
    //
    // If a future caller does need to evict: close the handle FIRST, then remove
    // the entry, or the handle leaks with the last reference.

    // MARK: - Init / paths

    /// A module NAME is all the engine needs: the path is
    /// `<Caches>/search/<name>.db` and the version comes from `content_meta`.
    private init(moduleName: String) {
        self.moduleName = moduleName
        self.dbDirectory = AppPaths.searchIndexDirectory
        self.dbFilePath = AppPaths.searchIndexPath(for: moduleName)
    }

    deinit {
        closeDB()
    }

    /// Absolute path to the FTS5 database file for this module
    /// (`<Caches>/search/<module>.db`).
    var dbPath: String { dbFilePath }

    // MARK: - Database open / close

    private func ensureDirectoryExists() throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: dbDirectory, isDirectory: &isDir), isDir.boolValue { return }
        try fm.createDirectory(atPath: dbDirectory, withIntermediateDirectories: true)
    }

    private func openDB(creatingIfNeeded create: Bool) throws {
        if db != nil { return }

        if create { try ensureDirectoryExists() }

        var flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        if create { flags |= SQLITE_OPEN_CREATE }

        var handle: OpaquePointer?
        let rc = dbFilePath.withCString { sqlite3_open_v2($0, &handle, flags, nil) }
        guard rc == SQLITE_OK else {
            let msg = handle.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) }
                ?? "sqlite3_open_v2 failed (\(rc))"
            if let handle { sqlite3_close(handle) }
            throw PSSearchEngineError.cannotOpenDatabase(msg)
        }
        db = handle
        // Busy timeout so concurrent readers don't immediately SQLITE_BUSY.
        sqlite3_busy_timeout(handle, 2000)
    }

    private func closeDB() {
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
    }

    private func lastError() -> String {
        guard let db, let msg = sqlite3_errmsg(db) else { return "?" }
        return String(cString: msg)
    }

    private func execSQL(_ sql: String) throws {
        var errmsg: UnsafeMutablePointer<CChar>?
        let rc = sql.withCString { sqlite3_exec(db, $0, nil, nil, &errmsg) }
        guard rc == SQLITE_OK else {
            let msg = errmsg.map { String(cString: $0) } ?? "sqlite3_exec failed (\(rc))"
            if let errmsg { sqlite3_free(errmsg) }
            throw PSSearchEngineError.sqlite(msg)
        }
    }

    /// Best-effort variant for the rollback / teardown paths, which must not mask
    /// the error that got them there.
    private func execSQLIgnoringErrors(_ sql: String) {
        try? execSQL(sql)
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var st: OpaquePointer?
        let rc = sql.withCString { sqlite3_prepare_v2(db, $0, -1, &st, nil) }
        guard rc == SQLITE_OK, let st else {
            throw PSSearchEngineError.sqlite(lastError())
        }
        return st
    }

    private func bind(_ st: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(st, index, value, -1, Self.transient)
    }

    private static func text(_ st: OpaquePointer, _ column: Int32) -> String? {
        guard let c = sqlite3_column_text(st, column) else { return nil }
        return String(cString: c)
    }

    private func createSchemaIfNeeded() throws {
        try execSQL("""
            CREATE TABLE IF NOT EXISTS meta (\
              module_name    TEXT PRIMARY KEY,\
              module_version TEXT,\
              built_at       INTEGER,\
              schema_version INTEGER\
            );
            """)

        // FTS5 virtual table. `reference`, `book_num`, `testament` are UNINDEXED
        // (they're scope/display metadata, not searched as text). `text_plain`
        // is indexed so snippet() can highlight against readable text;
        // `text_norm` holds diacritic-folded text for recall; `lemmas` holds
        // Strong's numbers in both H0xxx and Hxxx forms, space-separated.
        // `word_map` is UNINDEXED per-verse metadata: one line per scripture
        // word, surface form TAB lemma1 lemma2 ..., used at query time to
        // recover which English word(s) a Strong's match lit up.
        try execSQL("""
            CREATE VIRTUAL TABLE IF NOT EXISTS verses USING fts5(\
              reference UNINDEXED,\
              book_osis UNINDEXED,\
              testament UNINDEXED,\
              text_plain,\
              text_norm,\
              lemmas,\
              word_map UNINDEXED,\
              tokenize='unicode61 remove_diacritics 2'\
            );
            """)
    }

    // MARK: - Freshness

    /// True iff the DB file exists and its meta row matches the module's current
    /// `Version` (read from `content_meta`) and our schema version. A false return
    /// means either absent or stale — either way, the caller should offer to
    /// rebuild.
    func indexIsFresh() -> Bool {
        guard FileManager.default.fileExists(atPath: dbFilePath) else { return false }

        do {
            try openDB(creatingIfNeeded: false)
        } catch {
            dlog("PSSearchEngine: cannot open \(dbFilePath): \(error.localizedDescription)")
            return false
        }

        let st: OpaquePointer
        do {
            st = try prepare("SELECT module_version, schema_version FROM meta WHERE module_name = ? LIMIT 1;")
        } catch {
            dlog("PSSearchEngine: prepare meta failed: \(lastError())")
            return false
        }
        defer { sqlite3_finalize(st) }

        // The module's `Version=` conf value, from `content_meta`.
        let currentVersion = PSContentStore.shared?.moduleVersion(moduleName)
        bind(st, 1, moduleName)

        guard sqlite3_step(st) == SQLITE_ROW else { return false }
        let storedVersion = Self.text(st, 0)
        let storedSchema = Int(sqlite3_column_int(st, 1))
        return storedSchema == Self.schemaVersion && storedVersion == currentVersion
    }

    // MARK: - Build

    /// Builds the index from scratch. Blocks the calling thread; expected to run on
    /// a background queue. On cancel or error the partial DB is dropped.
    ///
    /// Returning normally MEANS every row is in and committed. Both drivers
    /// (`SearchIndexCoordinator`, `SearchIndexBackgroundManager`) take a return as
    /// success whatever their own cancel flag says by then, because a cancel is
    /// seen only at the 500-row progress poll: one raised after the last poll
    /// stops nothing. A cancel that IS seen must keep throwing `.cancelled`.
    ///
    /// It does NOT mean the index is stamped. The meta row is written after the
    /// COMMIT, outside the `catch` that drops a partial index, and `stampMeta`
    /// swallows its own failure: a statement that will not prepare returns
    /// early, and the step's result is not read. The build then returns over a
    /// committed index with no meta row, which `indexIsFresh()` rejects, and both
    /// drivers have counted it a success. The foreground one goes to `.ready`,
    /// where `runQuery` answers every query with nothing until the next
    /// activation turns that back into the build prompt
    /// (`SearchModel.indexMayHaveChanged`). The background one clears its
    /// recovery record, so nothing retries, and Search offers the build at its
    /// next look. Either way the rows are never used: the next build opens with
    /// `dropIndex()`. It takes a one-row write failing straight after the COMMIT
    /// of the whole index succeeded on the same connection — an I/O error, or
    /// the disk filling in that instant.
    func build(progress: PSSearchProgressBlock?) throws {
        // Start fresh: if there's any prior DB, drop it. A half-built index is worse
        // than none.
        dropIndex()

        try openDB(creatingIfNeeded: true)
        try createSchemaIfNeeded()

        // The baked store is the only source. Its output is pinned row-for-row by
        // `Tests/Fixtures/search-index-KJV.digest` via `PSSearchIndexParityTests`.
        // A cancellation simply propagates, like any other failure.
        do {
            try buildFromContentStore(progress: progress)
        } catch {
            // dropIndex so a partial index is never left behind to be treated as fresh.
            dropIndex()
            throw error
        }

        stampMeta()
        if let progress {
            var ignored = false
            progress(1.0, &ignored)
        }
    }

    /// Build the index from the baked content store.
    ///
    /// The emptiness test runs AFTER cleaning, because it decides which rows exist
    /// at all. The row cursor is used (rather than a direct join against
    /// `plain_texts`) because that table is chunk-compressed and framing is the
    /// store's business.
    ///
    /// `PSSearchQuery.cleanDisplayText` stays in the path even though the store's
    /// `text_plain` has no `<H…>` markers (a no-op on this input): it keeps the
    /// digest-pinned output independent of that fact, for one regex pass per row.
    private func buildFromContentStore(progress: PSSearchProgressBlock?) throws {
        guard let store = PSContentStore.shared else {
            throw PSSearchEngineError.noContentStore
        }

        let cursor = store.verseCursor(module: moduleName)
        // The real row count, known up front, so the progress fraction is exact.
        let total = cursor.count
        guard total > 0 else {
            throw PSSearchEngineError.noRowsForModule(moduleName)
        }

        try execSQL("BEGIN IMMEDIATE;")

        let insertSQL = "INSERT INTO verses (reference, book_osis, testament, text_plain,"
            + " text_norm, lemmas, word_map) VALUES (?, ?, ?, ?, ?, ?, ?);"
        let stmt: OpaquePointer
        do {
            stmt = try prepare(insertSQL)
        } catch {
            execSQLIgnoringErrors("ROLLBACK;")
            throw error
        }

        var cancelled = false
        var failure: Error?
        var count = 0
        // Rows arrive in `ordinal` order (strictly increasing and unique across all
        // 31,102 KJV rows), so `ORDER BY rowid` in `runQuery` gives biblical order.
        while let row = cursor.next() {
            let plain = PSSearchQuery.cleanDisplayText(row.textPlain)
            if !plain.isEmpty {
                let norm = PSSearchQuery.foldForIndex(plain)
                bind(stmt, 1, row.osisRef)
                bind(stmt, 2, row.bookOsis)
                sqlite3_bind_int(stmt, 3, Int32(row.testament))
                bind(stmt, 4, plain)
                bind(stmt, 5, norm)
                bind(stmt, 6, row.lemmas)
                bind(stmt, 7, row.wordMap)

                if sqlite3_step(stmt) != SQLITE_DONE {
                    failure = PSSearchEngineError.sqlite(lastError())
                    sqlite3_reset(stmt)
                    break
                }
                sqlite3_reset(stmt)
            }

            count += 1
            if let progress, count % 500 == 0 {
                let fraction = min(Float(0.99), Float(count) / Float(total))
                var localCancel = false
                progress(fraction, &localCancel)
                if localCancel { cancelled = true; break }
            }
        }
        sqlite3_finalize(stmt)

        // A cursor that stopped because the STORE is broken must not be mistaken for
        // one that reached the end: that would commit a silently-truncated index.
        if failure == nil, !cancelled, cursor.failed {
            failure = PSSearchEngineError.contentStoreReadFailed
        }

        if cancelled || failure != nil {
            execSQLIgnoringErrors("ROLLBACK;")
            throw failure ?? PSSearchEngineError.cancelled
        }
        try execSQL("COMMIT;")
    }

    /// The meta row. `module_version` is nil-safe because the column is TEXT.
    ///
    /// Best effort: a failure here is neither thrown nor logged. `build`'s doc
    /// comment says what an unstamped index then costs.
    private func stampMeta() {
        let currentVersion = PSContentStore.shared?.moduleVersion(moduleName)
        guard let meta = try? prepare(
            "INSERT OR REPLACE INTO meta (module_name, module_version, built_at, schema_version)"
            + " VALUES (?, ?, ?, ?);") else { return }
        defer { sqlite3_finalize(meta) }
        bind(meta, 1, moduleName)
        if let currentVersion {
            bind(meta, 2, currentVersion)
        } else {
            sqlite3_bind_null(meta, 2)
        }
        sqlite3_bind_int64(meta, 3, sqlite3_int64(Date().timeIntervalSince1970))
        sqlite3_bind_int(meta, 4, Int32(Self.schemaVersion))
        sqlite3_step(meta)
    }

    // MARK: - Drop

    /// Removes the on-disk index. Does NOT remove the enclosing directory: every
    /// module's index shares `<Caches>/search`, so dropping KJV's must not delete
    /// MHCC's.
    func dropIndex() {
        closeDB()
        let fm = FileManager.default
        guard fm.fileExists(atPath: dbFilePath) else { return }
        do {
            try fm.removeItem(atPath: dbFilePath)
        } catch {
            alog("PSSearchEngine: failed to remove \(dbFilePath): \(error)")
        }
        // The enclosing directory is deliberately LEFT IN PLACE (see `dropIndex`'s
        // doc). An empty directory in Caches costs nothing; `ensureDirectoryExists`
        // recreates it on demand.
    }

    // MARK: - Query

    /// A chapter as a Strong's search finds a row's words in it: the numbers
    /// on, and nothing else that puts a marker among the words. Canonical
    /// headings — a Psalm's title — are built whatever `headings` says.
    private static let strongsTaggedOptions = PSChapterExpander.Options(
        strongs: true, morphs: false, footnotes: false, redLetter: false, headings: false
    )

    /// Marks each of `results` for a Strong's search on `numbers`: the words
    /// its verse's word map (`wordMaps`, one per result) tags with any of them,
    /// each at its own place (`PSSearchResult.strongsMarks`), and the verse's
    /// title when the number tags a word of it (`strongsHeadings`).
    ///
    /// **Found as the reader finds them in the chapter the row opens**
    /// (`PSSearchQuery.strongsHighlightRanges`, issue #34): each word-map line
    /// only where the chapter's own Strong's marker for one of its numbers
    /// follows it. The index has no positions, so the row used to mark each
    /// tagged spelling wherever it stood: Psalm 10:4's supplied "*after God*"
    /// for H0430 as well as the God the number tags, both of John 3:16's
    /// "that"s for either G5620 or G2443. The markers come from a copy of the
    /// chapter built with the numbers on, of the listed verses only
    /// (`chapterDocument(onlyVerses:)`), and the marks go on the row's text by
    /// place among its words: the index's text has the words the reader's
    /// verse has (`testTheReadersWordsAreTheWordsTheSearchMatched`), and a
    /// text with other words is not marked. A Psalm's title is in its first
    /// verse's word map and in no row's text, so it comes with its marks.
    ///
    /// Pinned to the reader, token place for token place, by
    /// `testAStrongsRowMarksWhatItsChapterMarks`.
    ///
    /// At query time, on the query's own queue, and not as each row is drawn,
    /// so a row's body reads no store. MEASURED 2026-11-21 (iPhone 18 Pro
    /// simulator, iOS 27.2, `-O`, best of 7, other builds running): for the
    /// 1,001 rows of a list cut at the cap, 54 ms for H3068 (117 chapters), 80
    /// for H430 (208), 103 for H1696 (445, the most of any number); 83 for
    /// G2443's 627 rows (212). The whole query went from 23–30 ms to 55–115.
    /// Built whole, the same chapters took 92–313 ms.
    ///
    /// A row whose chapter cannot be built, or whose verse it does not have,
    /// is left unmarked; the store has reported why.
    static func markStrongsWords(in results: [PSSearchResult],
                                 wordMaps: [String],
                                 numbers: Set<String>,
                                 module: String,
                                 reader: PSContentReader = .shared) {
        guard results.count == wordMaps.count, !numbers.isEmpty,
              let resolver = PSBookOSISResolver.shared else { return }

        // The rows of each chapter, chapters in the order the list has them.
        var chapters: [(ref: String, rows: [(result: Int, verse: Int)])] = []
        var chapterAt: [String: Int] = [:]
        for (index, result) in results.enumerated() where !wordMaps[index].isEmpty {
            let ref = result.reference
            guard let (book, chapter) = resolver.resolve(ref: ref),
                  let colon = ref.lastIndex(of: ":"),
                  let verse = Int(ref[ref.index(after: colon)...]) else { continue }
            let key = "\(book.osisName) \(chapter)"
            if let at = chapterAt[key] {
                chapters[at].rows.append((index, verse))
            } else {
                chapterAt[key] = chapters.count
                chapters.append((ref, [(index, verse)]))
            }
        }

        /// `ranges` of `text` in UTF-16 offsets, as the row's attributed
        /// string takes them.
        func offsets(_ ranges: [Range<String.Index>], in text: String) -> [Range<Int>] {
            ranges.map {
                let range = NSRange($0, in: text)
                return range.location..<(range.location + range.length)
            }
        }

        for chapter in chapters {
            guard let document = reader.chapterDocument(
                module: module, ref: chapter.ref, kind: .bible,
                options: strongsTaggedOptions, applyBookmarkHighlights: false,
                onlyVerses: Set(chapter.rows.map(\.verse))
            ) else { continue }
            var verses: [Int: ChapterVerse] = [:]
            for verse in document.verses where verses[verse.number] == nil {
                verses[verse.number] = verse
            }
            for row in chapter.rows {
                guard let verse = verses[row.verse] else { continue }
                let result = results[row.result]
                let text = result.fullText ?? ""
                // What the reader reads, in its order: the canonical headings,
                // then the verse.
                let headings = verse.headings.filter(\.isCanonical)
                let titles = Self.titles(of: verse)
                let found = PSSearchQuery.strongsHighlightRanges(
                    taggedWithAnyOf: numbers,
                    wordMap: wordMaps[row.result],
                    taggedIn: (headings.map(\.runs) + [verse.runs])
                        .map(ChapterTextRenderer.strongsTaggedWords(of:)),
                    in: titles + [text]
                )
                guard let marks = found.last else { continue }
                result.strongsMarks = offsets(marks, in: text)
                result.strongsHeadings = zip(titles, found).compactMap { title, marks in
                    marks.isEmpty
                        ? nil
                        : PSMarkedText(text: title, marks: offsets(marks, in: title))
                }
            }
        }
    }

    /// The titles that stand over a verse, as a result row shows them: a Psalm's.
    private static func titles(of verse: ChapterVerse) -> [String] {
        verse.headings.filter(\.isCanonical).map {
            ChapterTextRenderer.searchableWords(of: $0.runs).words
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Gives a row with nothing to mark the original words it was found by. One of a
    /// Psalm's title brings the title with it, as a marked word of one does: shown
    /// under the verse alone, it would read as a word of the verse.
    private static func show(_ words: [FoundOriginalWord], in result: PSSearchResult,
                             module: String) {
        guard result.strongsMarks.isEmpty, result.strongsHeadings.isEmpty else { return }
        result.originalWords = distinctWords(words)
        guard result.originalWords.contains(where: \.isInTitle),
              let verse = PSContentReader.shared.chapterDocument(
                  module: module, ref: result.reference, kind: .bible,
                  options: strongsTaggedOptions, applyBookmarkHighlights: false,
                  onlyVerses: [1]
              )?.verses.first(where: { $0.number == 1 }) else { return }
        result.strongsHeadings = titles(of: verse).map { PSMarkedText(text: $0, marks: []) }
    }

    /// A row a query found: its rowid, what it is listed as, and for a Strong's
    /// search its word map, empty when the KJV tags none of the numbers in it.
    private struct Row {
        let id: Int64
        let result: PSSearchResult
        var wordMap = ""
    }

    /// How many rows of an index come before each chapter's, keyed `Gen 1`.
    ///
    /// The build inserts a row for every verse of the versification, in order, into
    /// an empty table, so a verse's rowid is its place in the Bible, from 1.
    /// `search-index-KJV.digest` pins the rows and their order, and `union` checks
    /// the reference of each row it reads by one of these.
    private static let rowsBeforeChapter: [String: Int64] = {
        var rows: [String: Int64] = [:]
        var count: Int64 = 0
        for book in PSBookOSISResolver.shared?.books ?? [] {
            for (index, verses) in book.verseMax.enumerated() {
                rows["\(book.osisName) \(index + 1)"] = count
                count += Int64(verses)
            }
        }
        return rows
    }()

    /// `rows`, which the KJV's tags found, and the verses that only the original
    /// words found (`originals`, by rowid), in canonical order: the first `limit`
    /// of them all, or every one when it is 0.
    ///
    /// Each list is itself the first `limit` of its kind, and that is enough. A
    /// row among the first `limit` of the two together is among the first `limit`
    /// of whichever it came from.
    ///
    /// A verse's row is read by its rowid. `reference` is UNINDEXED, so a query
    /// for it reads the whole table.
    private func union(_ rows: [Row], _ originals: [(row: Int64, match: InterlinearMatch)],
                       limit: Int32) throws -> [Row] {
        guard !originals.isEmpty else { return rows }
        let statement = try prepare("SELECT reference, text_plain FROM verses WHERE rowid = ?;")
        defer { sqlite3_finalize(statement) }

        var union: [Row] = []
        var rest = rows[...]
        for (id, match) in originals {
            while let row = rest.first, row.id <= id {
                union.append(rest.removeFirst())
            }
            if limit > 0, union.count >= Int(limit) { break }
            guard union.last?.id != id else { continue }
            sqlite3_bind_int64(statement, 1, id)
            guard sqlite3_step(statement) == SQLITE_ROW,
                  Self.text(statement, 0) == match.reference else {
                PSContentStore.fail("row \(id) of the search index is not \(match.reference)")
                sqlite3_reset(statement)
                continue
            }
            union.append(Row(id: id, result: PSSearchResult(
                reference: match.reference, fullText: Self.text(statement, 1)
            )))
            sqlite3_reset(statement)
        }
        union += rest
        return limit > 0 ? Array(union.prefix(Int(limit))) : union
    }

    /// `words` as a result row shows them: each once, and without the punctuation
    /// that follows it in the verse.
    ///
    /// A word is the same one when its letters and its gloss are. The points and
    /// accents change with its place in the verse, and H0853 can stand in one a
    /// dozen times. A maqaf stays, because it is how the word is written.
    static func distinctWords(_ words: [FoundOriginalWord]) -> [FoundOriginalWord] {
        var seen: Set<[String]> = []
        return words.compactMap { word in
            let original = word.original.trimmingCharacters(in: sentencePunctuation)
            guard seen.insert([
                PSSearchQuery.foldForIndex(original), word.gloss,
            ]).inserted else { return nil }
            return FoundOriginalWord(original: original, gloss: word.gloss, script: word.script,
                                     isInTitle: word.isInTitle)
        }
    }

    /// Every mark that ends a clause in the interlinear database: the Greek stops
    /// (its `·` would run into the row's own), sof pasuq and paseq.
    private static let sentencePunctuation = CharacterSet(charactersIn: " ,.;\u{B7}\u{05C3}\u{05C0}")

    /// Runs a query against an already-built index. Returns an empty array if the
    /// index isn't fresh. The FTS5 expression should be produced by `PSSearchQuery`.
    ///
    /// **With `strongsTokens`, it lists every verse the numbers stand in**, and not
    /// only those the KJV tags. The index has the KJV's tags alone, and they leave
    /// out most uses of the commonest Hebrew words: H3605, "all", is tagged in 24
    /// verses and stands in 4,241 (issue #51). So the verses whose original words
    /// carry a number (`PSInterlinearStore.verses`) are listed with the index's own.
    /// They are looked up as the query runs: an index with them in it would be
    /// another index, and every reader would have to build it again.
    ///
    /// Each result is then marked where its verse's word map tags a number
    /// (`markStrongsWords`), and one with nothing to mark is given the original
    /// words instead (`PSSearchResult.originalWords`).
    ///
    /// No cancel flag: callers run this off the main thread under a generation
    /// counter and discard superseded results, so cancelling could only save CPU
    /// on a query the caller has already bounded. Search asks for one row past
    /// the 1,000 it lists (`SearchModel.resultLimit`), which is how it knows the
    /// list was cut.
    func runQuery(_ fts5Expression: String,
                  scope: PSSearchRange,
                  bookName: String?,
                  limit: Int32,
                  strongsTokens: [String]?) -> [PSSearchResult] {
        if fts5Expression.isEmpty { return [] }
        if !indexIsFresh() { return [] }

        do {
            try openDB(creatingIfNeeded: false)
        } catch {
            dlog("PSSearchEngine: runQuery openDB failed: \(error.localizedDescription)")
            return []
        }

        let wantWordMap = (strongsTokens?.isEmpty == false)
        let tokenSet: Set<String> = wantWordMap ? Set(strongsTokens ?? []) : []

        // We return the FULL stored verse text (`text_plain`) and let the UI do its
        // own highlighting. FTS5's `snippet()` truncates to ~64 tokens and drops
        // highlight markers for matches that hit non-visible columns (e.g. Strong's
        // lemmas), so `snippet()` is the wrong tool for this app. For Strong's
        // searches we also pull `word_map`, which says which of the verse's words
        // the number tags (`markStrongsWords`).
        var sql = wantWordMap
            ? "SELECT rowid, reference, text_plain, word_map FROM verses WHERE verses MATCH ?"
            : "SELECT rowid, reference, text_plain FROM verses WHERE verses MATCH ?"

        var testamentValue: Int32?
        if scope == .OTRange { testamentValue = 1 }
        else if scope == .NTRange { testamentValue = 2 }
        if testamentValue != nil { sql += " AND testament = ?" }

        var bookOsis: String?
        if scope == .BookRange, let bookName, !bookName.isEmpty {
            // Name -> OSIS from the baked versification table. A nil resolver or an
            // unrecognised book name leaves the scope filter off, so the search covers
            // the whole Bible rather than nothing.
            if let osis = PSBookOSISResolver.shared?.book(named: bookName)?.osisName,
               !osis.isEmpty {
                bookOsis = osis
                sql += " AND book_osis = ?"
            }
        }

        // Rows are inserted in canonical order (Genesis 1:1 upward), so rowid gives
        // biblical order directly. Deliberately not `ORDER BY ordinal`: rowid order
        // IS ordinal order, and switching would need an extra FTS column, a
        // `schemaVersion` bump and a forced rebuild for every user, for nothing.
        sql += " ORDER BY rowid"
        if limit > 0 { sql += " LIMIT \(limit)" }

        let st: OpaquePointer
        do {
            st = try prepare(sql)
        } catch {
            dlog("PSSearchEngine: prepare query failed: \(lastError()) (sql=\(sql))")
            return []
        }
        defer { sqlite3_finalize(st) }

        var p: Int32 = 1
        bind(st, p, fts5Expression); p += 1
        if let testamentValue { sqlite3_bind_int(st, p, testamentValue); p += 1 }
        if let bookOsis { bind(st, p, bookOsis); p += 1 }

        var rows: [Row] = []
        while true {
            let rc = sqlite3_step(st)
            if rc == SQLITE_ROW {
                rows.append(Row(
                    id: sqlite3_column_int64(st, 0),
                    result: PSSearchResult(reference: Self.text(st, 1) ?? "",
                                           fullText: Self.text(st, 2)),
                    wordMap: wantWordMap ? Self.text(st, 3) ?? "" : ""
                ))
            } else if rc == SQLITE_DONE {
                break
            } else {
                dlog("PSSearchEngine: step returned \(rc): \(lastError())")
                break
            }
        }
        // Done with the index before the original words are searched and the rows
        // marked, which read the other stores: a statement not yet reset may still
        // hold the index's read transaction, and an index build waits on it.
        sqlite3_reset(st)
        guard wantWordMap else { return rows.map(\.result) }

        var originals: [(row: Int64, match: InterlinearMatch)] = []
        if let store = PSInterlinearStore.shared, store.hasModule(moduleName),
           let resolver = PSBookOSISResolver.shared {
            // The same scope as the SQL's.
            let books = resolver.books.filter {
                (testamentValue == nil || $0.testament == testamentValue.map(Int.init))
                    && (bookOsis == nil || $0.osisName == bookOsis)
            }
            originals = store.verses(
                withAnyOf: tokenSet, in: books, limit: limit > 0 ? Int(limit) : .max
            ).compactMap { match in
                Self.rowsBeforeChapter["\(match.bookOsis) \(match.chapter)"]
                    .map { (row: $0 + Int64(match.verse), match: match) }
            }
            do {
                rows = try union(rows, originals, limit: limit)
            } catch {
                dlog("PSSearchEngine: rows by rowid failed: \(error.localizedDescription)")
            }
        }

        let results = rows.map(\.result)
        Self.markStrongsWords(in: results, wordMaps: rows.map(\.wordMap),
                              numbers: tokenSet, module: moduleName)
        let wordsByRow = Dictionary(originals.map { ($0.row, $0.match.words) },
                                    uniquingKeysWith: { first, _ in first })
        for row in rows {
            Self.show(wordsByRow[row.id] ?? [], in: row.result, module: moduleName)
        }
        return results
    }
}
