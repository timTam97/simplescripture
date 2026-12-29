//
//  DictionaryModel.swift
//  PocketSword
//
//  The state of the Library's Dictionary: which list is showing, what the search
//  found, which entries are open, and the words saved and lately read.
//
//  The lists and the search come from PSLexiconStore, the entries' own text from
//  PSContentReader by way of `DictionaryStore`, which also saves the words. When
//  the lexicon database cannot be used the lists fall back to bare numbers.
//

import Foundation
import Observation

/// The Dictionary's lists, in the order of the switch above them.
enum DictionaryTab: String, CaseIterable, Identifiable {
    case greek
    case hebrew
    case grammar
    /// The words saved and lately read, from all three lexicons.
    case saved

    var id: String { rawValue }

    /// The lexicon it lists, nil for `saved`.
    var module: String? {
        switch self {
        case .greek: BundledModules.strongsGreek
        case .hebrew: BundledModules.strongsHebrew
        case .grammar: BundledModules.morphGreek
        case .saved: nil
        }
    }

    init?(module: String) {
        guard let tab = Self.allCases.first(where: { $0.module == module }) else { return nil }
        self = tab
    }
}

@MainActor
@Observable
final class DictionaryModel {
    private(set) var tab: DictionaryTab = .greek
    /// The lexicons' lists, read as the Dictionary first appears. They never change.
    private(set) var sections: [String: [LexiconSection]] = [:]

    /// The entries open, the first chosen in a list and each of the others from a
    /// link on the page before it. An iPhone pushes them all; an iPad shows the
    /// last beside the list.
    var path: [LexiconEntryID] = [] {
        didSet {
            // A page opened, and not one gone back to. The pages do not say so
            // themselves: SwiftUI has them appear again at every return to the
            // Library, and one that is being closed appear after the new one.
            guard let id = path.last, path != oldValue, !oldValue.starts(with: path) else { return }
            didRead(id)
        }
    }

    /// A row for the list to bring on screen: an entry opened from outside the
    /// list, whose row can be thousands down it.
    private(set) var scrollTarget: LexiconEntryID?

    var query = "" {
        didSet {
            guard query != oldValue else { return }
            queryDidChange()
        }
    }
    /// The query has something in it to look for.
    private(set) var hasQuery = false
    private(set) var results: [LexiconSearchGroup] = []
    /// What `results` were found for, which is not `query` while a search runs.
    private(set) var resultsQuery = ""
    /// The first search has ended. Until then the lexicon stays listed: the list
    /// would be empty for the moment the search takes.
    var showsResults: Bool { hasQuery && !resultsQuery.isEmpty }
    /// The system's search field has the bar, on an iPhone.
    var isSearchPresented = false
    /// The searches that were ended from outside the Dictionary: the identity of the
    /// iPhone's navigation stack (`open(_:)`).
    private(set) var searchesEnded = 0
    /// A search is running or waiting for the typing to stop, so an empty
    /// `results` says nothing yet.
    private(set) var isSearching = false

    /// The words saved, the last one saved first.
    private(set) var saved: [LexiconRow] = [] {
        didSet { savedIDs = Set(saved.map(\.id)) }
    }
    private var savedIDs: Set<LexiconEntryID> = []
    /// The words read, the last one read first.
    private(set) var recent: [LexiconRow] = []

    /// The rows a lexicon lists in one search group.
    nonisolated static let resultLimit = 100

    @ObservationIgnored private let store: DictionaryStore
    @ObservationIgnored private let lexicon: PSLexiconStore?
    @ObservationIgnored private let searchDelay: Duration
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var hasReadLists = false
    @ObservationIgnored private var hasAppeared = false
    @ObservationIgnored private var entries: [LexiconEntryID: DictionaryEntry] = [:]

    init(store: DictionaryStore = DictionaryStore(),
         lexicon: PSLexiconStore? = .shared,
         searchDelay: Duration = .milliseconds(150)) {
        self.store = store
        self.lexicon = lexicon
        self.searchDelay = searchDelay
    }

    /// Reads what was saved, the first time the Dictionary appears. Everything
    /// after that comes through this model.
    func appear() {
        guard !hasAppeared else { return }
        reload()
    }

    /// Reads the lexicon last chosen, the words saved and the words read. A Reset
    /// asks for it too, and leaves no lexicon chosen: the Dictionary is then on
    /// Greek, as on a new install.
    func reload() {
        hasAppeared = true
        tab = store.lastModule().flatMap(DictionaryTab.init(module:)) ?? .greek
        reloadWords()
        loadLists()
    }

    // MARK: - Lists

    func select(_ tab: DictionaryTab) {
        guard tab != self.tab else { return }
        self.tab = tab
        if let module = tab.module { store.select(module: module) } else { reloadWords() }
        loadLists()
    }

    /// The list on screen, nil while it is being read.
    var currentSections: [LexiconSection]? {
        tab.module.flatMap { sections[$0] }
    }

    /// Reads the list on screen and then the other two, away from the main thread.
    /// Together they take under 20 ms, and a press of the switch then finds its list
    /// there. Read at the press, it was empty for 43 to 80 ms (measured, iOS 27.3).
    private func loadLists() {
        guard let lexicon else {
            if let module = tab.module, sections[module] == nil {
                sections[module] = [Self.numbersAlone(module: module, keys: store.keys(module: module))]
            }
            return
        }
        guard !hasReadLists else { return }
        hasReadLists = true
        let first = tab.module ?? BundledModules.strongsGreek
        let others = BundledModules.lexicons.filter { $0 != first }
        Task {
            sections[first] = await Task.detached(priority: .userInitiated) {
                lexicon.sections(module: first)
            }.value
            // Written in one go: each write has the list on screen compared again.
            let read = await Task.detached(priority: .userInitiated) {
                others.map { ($0, lexicon.sections(module: $0)) }
            }.value
            sections.merge(read) { _, new in new }
        }
    }

    /// The list there is without the lexicon database.
    private static func numbersAlone(module: String, keys: [String]) -> LexiconSection {
        LexiconSection(id: 0, label: "", name: "",
                       rows: keys.map { LexiconRow(id: LexiconEntryID(module: module, key: $0)) })
    }

    // MARK: - Search

    private func queryDidChange() {
        searchTask?.cancel()
        let query = self.query
        hasQuery = PSLexiconQuery(query) != nil
        guard hasQuery else {
            results = []
            resultsQuery = ""
            isSearching = false
            return
        }
        isSearching = true
        let lexicon = self.lexicon, delay = searchDelay
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            let found = await Task.detached(priority: .userInitiated) {
                lexicon?.search(query, limit: Self.resultLimit) ?? []
            }.value
            guard !Task.isCancelled, let self else { return }
            results = lexicon == nil ? searchNumbersAlone(query) : found
            resultsQuery = query
            isSearching = false
        }
    }

    private func searchNumbersAlone(_ query: String) -> [LexiconSearchGroup] {
        BundledModules.lexicons.compactMap { module in
            let rows = store.keys(module: module)
                .map { LexiconRow(id: LexiconEntryID(module: module, key: $0)) }
                .filter {
                    $0.id.key.localizedCaseInsensitiveContains(query)
                        || $0.id.reference.localizedCaseInsensitiveContains(query)
                }
            return rows.isEmpty ? nil : LexiconSearchGroup(
                module: module, rows: Array(rows.prefix(Self.resultLimit)), total: rows.count
            )
        }
    }

    // MARK: - Entries

    /// What the page of an entry shows, or nil when the lexicons have no such
    /// entry. A page asks at every update, and an entry never changes.
    func entry(_ id: LexiconEntryID) -> DictionaryEntry? {
        if let entry = entries[id] { return entry }
        guard let html = store.entryHTML(id) else { return nil }
        let entry = DictionaryEntry(id: id, html: html, detail: lexicon?.detail(id))
        if entries.count >= 32 { entries.removeAll() }
        entries[id] = entry
        return entry
    }

    /// Opens an entry from outside the Dictionary: its own list behind it, and
    /// no search.
    func open(_ id: LexiconEntryID) {
        // The Dictionary may not have been on screen yet. Read then, the lexicon
        // last chosen would take the place of this entry's.
        appear()
        query = ""
        if isSearchPresented {
            isSearchPresented = false
            // With a new stack. The old one is off screen and about to have a page
            // over its list. Left with its field focused and no software keyboard
            // drawn, as with a hardware one, it did not end its search: Back came to
            // the list with the field empty and focused, 6 times in 6 (iOS 27.3).
            searchesEnded += 1
        }
        if let tab = DictionaryTab(module: id.module) { select(tab) }
        path = [id]
        scrollTarget = id
    }

    /// The list on screen is another one than it was, and at its top.
    func returnToOpenRow() {
        scrollTarget = path.first
    }

    /// The list has shown `scrollTarget`.
    func didScrollToTarget() {
        scrollTarget = nil
    }

    // MARK: - Saved and recent words

    func isSaved(_ id: LexiconEntryID) -> Bool {
        savedIDs.contains(id)
    }

    func setSaved(_ isSaved: Bool, _ id: LexiconEntryID) {
        store.setSaved(isSaved, id)
        reloadWords()
    }

    /// Notes that the page of `id` has been opened.
    ///
    /// While the recent words are on screen they keep their order until they are
    /// next chosen. Beside the page, on an iPad, the row tapped would otherwise
    /// jump to the top from under the finger.
    private func didRead(_ id: LexiconEntryID) {
        store.addRecent(id)
        guard tab != .saved || hasQuery || !recent.contains(where: { $0.id == id }) else { return }
        reloadWords()
    }

    func removeRecent(_ id: LexiconEntryID) {
        store.removeRecent(id)
        reloadWords()
    }

    func clearRecent() {
        store.clearRecent()
        reloadWords()
    }

    private func reloadWords() {
        saved = rows(store.savedWords())
        recent = rows(store.recentWords())
    }

    private func rows(_ ids: [LexiconEntryID]) -> [LexiconRow] {
        lexicon?.rows(ids) ?? ids.map { LexiconRow(id: $0) }
    }
}

/// An entry's page: its text, taken apart as the page shows it, and what the
/// lexicon database knows about it.
struct DictionaryEntry: Identifiable {
    let id: LexiconEntryID
    /// The lexicon it is from.
    let title: String
    /// The Hebrew or Greek word, nil for a grammar code.
    let lemma: String?
    let transliteration: String?
    /// How the word is said, or what a grammar code means.
    let note: String?
    /// The definition. What stands above it in the lexicon is the page's header.
    let document: EntryDocument
    /// A grammar code's entry, empty for a word's.
    let fields: [GrammarField]
    /// What Copy puts on the pasteboard.
    let copied: String
    /// Nil without the database.
    let detail: LexiconDetail?

    init(id: LexiconEntryID, html: String, detail: LexiconDetail?) {
        self.id = id
        self.detail = detail
        guard id.module != BundledModules.morphGreek else {
            title = String(localized: "DictionaryGrammarCode")
            lemma = nil
            transliteration = nil
            note = detail.map(\.row.gloss)
            document = EntryDocument(blocks: [])
            // The entry of a number, G5627, ends "Also numbered: G5627".
            fields = PSLexiconText.grammarFields(of: html).filter { $0.value != id.key }
            copied = "\(id.reference)\n\(PSLexiconText.plainText(of: html))"
            return
        }
        title = String(localized: id.module == BundledModules.strongsHebrew
            ? "PreferencesHebrewStrongsLexiconTitle" : "PreferencesGreekStrongsLexiconTitle")
        let word = PSInfoPopupContent.parseStrongsLexeme(fromRenderedEntry: html)
        lemma = word.lemma
        transliteration = word.transliteration
        note = PSLexiconText.pronunciation(ofStrongsEntry: html)
        let definition = PSLexiconText.definition(ofStrongsEntry: html)
        document = PSEntryDocumentBuilder.build(html: definition)
        fields = []
        let name = [word.lemma, word.transliteration.map { "(\($0))" }, id.reference]
            .compactMap(\.self).joined(separator: " ")
        copied = "\(name)\n\(PSLexiconText.plainText(of: definition))"
    }
}
