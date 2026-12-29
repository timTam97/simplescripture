//
//  DictionaryModelTests.swift
//  SimpleScriptureTests
//
//  The Dictionary's state: what it opens on, what it keeps, what its search
//  shows, an entry's page, and how the reader opens one.
//

import SwiftUI
import UIKit
import XCTest
@testable import SimpleScripture

@MainActor
final class DictionaryModelTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    /// Stands in for `PSModuleController`'s choice of lexicon.
    private var chosen: String?

    private let agape = LexiconEntryID(module: BundledModules.strongsGreek, key: "26")
    private let god = LexiconEntryID(module: BundledModules.strongsHebrew, key: "430")
    private let verb = LexiconEntryID(module: BundledModules.morphGreek, key: "V-PAI-3S")

    override func setUp() async throws {
        suiteName = "DictionaryModelTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        chosen = nil
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeStore() -> DictionaryStore {
        DictionaryStore(
            defaults: defaults,
            moduleProvider: { [unowned self] in chosen },
            moduleLoader: { [unowned self] in
                chosen = $0
                defaults.set($0, forKey: Defaults.lastDictionary)
            }
        )
    }

    private func makeModel(lexicon: PSLexiconStore? = .shared) -> DictionaryModel {
        DictionaryModel(store: makeStore(), lexicon: lexicon, searchDelay: .zero)
    }

    private func wait(for condition: () -> Bool, _ message: String) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), message)
    }

    // MARK: - Lists

    func testANewInstallOpensOnGreek() async throws {
        let model = makeModel()
        model.appear()
        XCTAssertEqual(model.tab, .greek)
        XCTAssertNil(chosen, "Opening the Dictionary chose a lexicon.")
        try await wait(for: { model.currentSections != nil }, "The Greek list was not read.")
        XCTAssertEqual(model.currentSections?.first?.name, "Alpha")
    }

    /// Read at the press, the list was empty for a few frames each first time.
    func testEveryListIsReadBeforeItIsPressed() async throws {
        let model = makeModel()
        model.appear()
        try await wait(for: { model.sections.count == 3 }, "The other lists were not read.")
        for (tab, rows) in [(DictionaryTab.hebrew, 8_674), (.grammar, 1_526), (.greek, 5_523)] {
            model.select(tab)
            XCTAssertEqual(model.currentSections?.reduce(0) { $0 + $1.rows.count }, rows, tab.rawValue)
        }
    }

    func testTheLexiconChosenIsTheOneItNextOpensOn() async throws {
        let model = makeModel()
        model.appear()
        model.select(.hebrew)
        XCTAssertEqual(defaults.string(forKey: Defaults.lastDictionary), BundledModules.strongsHebrew)
        try await wait(for: { model.currentSections?.first?.name == "Aleph" }, "The Hebrew list was not read.")
        // The saved words are no lexicon, and the choice stays.
        model.select(.saved)
        XCTAssertNil(model.currentSections)

        chosen = nil
        let next = makeModel()
        next.appear()
        XCTAssertEqual(next.tab, .hebrew)

        chosen = nil
        defaults.set("NoSuchLexicon", forKey: Defaults.lastDictionary)
        let after = makeModel()
        after.appear()
        XCTAssertEqual(after.tab, .greek)
    }

    /// Without the database the lists and the search have numbers to go by, and
    /// an entry's page has the entry.
    func testWithoutTheDatabaseEntriesAreListedByNumber() async throws {
        let model = makeModel(lexicon: nil)
        model.appear()
        XCTAssertEqual(model.currentSections?.count, 1)
        XCTAssertEqual(model.currentSections?.first?.rows.count, 5_624)
        model.query = "G26"
        try await wait(for: { !model.isSearching }, "The search did not end.")
        XCTAssertEqual(model.results.first?.rows.first?.id, agape)

        let entry = try XCTUnwrap(model.entry(agape))
        XCTAssertEqual(entry.lemma, "ἀγάπη")
        XCTAssertNil(entry.detail)
        model.setSaved(true, agape)
        XCTAssertEqual(model.saved.map(\.id), [agape])
    }

    // MARK: - Search

    func testASearchShowsTheLastQuerysResults() async throws {
        let model = makeModel()
        model.appear()
        model.query = "love"
        model.query = "elohim"
        XCTAssertTrue(model.hasQuery)
        XCTAssertTrue(model.isSearching)
        XCTAssertFalse(model.showsResults, "There is nothing to show yet.")
        try await wait(for: { !model.isSearching }, "The search did not end.")
        XCTAssertTrue(model.showsResults)
        XCTAssertEqual(model.results.first?.rows.first?.id, god)
        // The next one keeps these on screen until it has its own.
        model.query = "love"
        XCTAssertTrue(model.showsResults)
        XCTAssertEqual(model.resultsQuery, "elohim")

        model.query = "  "
        XCTAssertFalse(model.hasQuery)
        XCTAssertFalse(model.isSearching)
        XCTAssertFalse(model.showsResults)
        XCTAssertEqual(model.results, [])
    }

    // MARK: - Saved and recent words

    func testSavedAndRecentWordsAreKept() {
        let model = makeModel()
        model.appear()
        model.setSaved(true, agape)
        model.setSaved(true, god)
        model.setSaved(true, verb)
        model.setSaved(false, verb)
        for id in [agape, verb, god, agape] { model.path = [id] }
        XCTAssertTrue(model.isSaved(god))
        XCTAssertFalse(model.isSaved(verb))

        let next = makeModel()
        next.appear()
        XCTAssertEqual(next.saved.map(\.id), [god, agape])
        XCTAssertEqual(next.saved.last?.headword, "ἀγάπη")
        XCTAssertEqual(next.recent.map(\.id), [agape, god, verb])
        XCTAssertEqual(defaults.stringArray(forKey: "dictionarySavedWords"),
                       ["StrongsRealHebrew/00430", "StrongsRealGreek/00026"])

        next.removeRecent(god)
        XCTAssertEqual(next.recent.map(\.id), [agape, verb])
        next.clearRecent()
        XCTAssertEqual(next.recent, [])
        XCTAssertEqual(next.saved.count, 2)
    }

    /// On an iPad the list is beside the page, and a row that went to the top as
    /// it was tapped would go from under the finger.
    func testTheRecentWordsKeepTheirOrderWhileTheyAreOnScreen() {
        let model = makeModel()
        model.appear()
        for id in [agape, verb, god] { model.path = [id] }
        model.select(.saved)
        model.path = [agape]
        XCTAssertEqual(model.recent.map(\.id), [god, verb, agape])
        // A word not on the list goes on it, there being no row to move.
        let love = LexiconEntryID(module: BundledModules.strongsGreek, key: "00025")
        model.select(.greek)
        model.select(.saved)
        XCTAssertEqual(model.recent.map(\.id), [agape, god, verb])
        model.path = [love]
        XCTAssertEqual(model.recent.map(\.id), [love, agape, god, verb])
    }

    /// A page is read when it is opened, and not when it is gone back to, as every
    /// return to the Library has SwiftUI say of the page that is open.
    func testAWordIsReadWhenItsPageOpens() {
        let model = makeModel()
        model.appear()
        model.path = [agape]
        model.path.append(god)
        XCTAssertEqual(model.recent.map(\.id), [god, agape])
        model.path.removeLast()
        XCTAssertEqual(model.recent.map(\.id), [god, agape])
        model.path.append(verb)
        // Opened from the reader over the two pages that were open.
        model.open(god)
        XCTAssertEqual(model.recent.map(\.id), [god, verb, agape])
        model.removeRecent(god)
        model.path = [god]
        XCTAssertEqual(model.recent.map(\.id), [verb, agape], "The page was open already.")
    }

    func testOnlyTheLastWordsReadAreKept() {
        let store = makeStore()
        for number in 1...(DictionaryStore.recentLimit + 5) {
            store.addRecent(LexiconEntryID(module: BundledModules.strongsGreek, key: "\(number)"))
        }
        XCTAssertEqual(store.recentWords().count, DictionaryStore.recentLimit)
        XCTAssertEqual(store.recentWords().first?.reference, "G\(DictionaryStore.recentLimit + 5)")
    }

    /// Reset treats the words read as the reading history, and the words saved as
    /// bookmarks.
    func testAResetClearsTheWordsReadAndKeepsTheWordsSaved() {
        let model = makeModel()
        model.appear()
        model.select(.hebrew)
        model.setSaved(true, agape)
        model.path = [god]

        let coordinator = LaunchCoordinator(
            defaults: defaults,
            notificationCenter: NotificationCenter(),
            moduleControllerAvailable: { true },
            resetModuleSelections: { [unowned self] in chosen = nil }
        )
        XCTAssertTrue(coordinator.resetPreferences())
        model.reload()

        XCTAssertEqual(model.tab, .greek)
        XCTAssertEqual(model.recent, [])
        XCTAssertEqual(model.saved.map(\.id), [agape])
    }

    // MARK: - An entry's page

    func testAPageTakesTheEntryApart() throws {
        let model = makeModel()
        let entry = try XCTUnwrap(model.entry(agape))
        XCTAssertEqual(entry.title, "Strong's Greek")
        XCTAssertEqual(entry.lemma, "ἀγάπη")
        XCTAssertEqual(entry.transliteration, "agápē")
        XCTAssertEqual(entry.note, "ag-ah'-pay")
        XCTAssertTrue(entry.fields.isEmpty)
        let text = entry.document.blocks.flatMap(\.runs).map(\.text).joined()
        XCTAssertTrue(text.trimmingCharacters(in: .whitespaces).hasPrefix("from"), text)
        XCTAssertFalse(text.contains("AGAPH"), text)
        XCTAssertTrue(entry.copied.hasPrefix("ἀγάπη (agápē) G26\nfrom"), entry.copied)

        let code = try XCTUnwrap(model.entry(verb))
        XCTAssertNil(code.lemma)
        XCTAssertEqual(code.fields.first, GrammarField(label: "Part of speech", value: "Verb"))
        XCTAssertEqual(code.note, code.detail?.row.gloss)
        XCTAssertTrue(code.copied.hasPrefix("V-PAI-3S\nPart of speech: Verb"), code.copied)

        // A number that stands for a code has the code's entry, and does not say
        // that it is also numbered as itself.
        let number = try XCTUnwrap(model.entry(LexiconEntryID(module: BundledModules.morphGreek, key: "G5627")))
        XCTAssertFalse(number.fields.isEmpty)
        XCTAssertFalse(number.fields.contains { $0.value == "G5627" })

        XCTAssertNil(model.entry(LexiconEntryID(module: BundledModules.strongsGreek, key: "99999")))
        XCTAssertNil(model.entry(LexiconEntryID(module: BundledModules.bible, key: "1")))
    }

    /// The reader's popup and the page show one text, with the modules' mistakes
    /// put right.
    func testThePopupShowsTheRepairedGrammarEntry() throws {
        let entry = try XCTUnwrap(PSContentReader.entry(module: BundledModules.morphGreek, key: "V-2AAI-3S"))
        XCTAssertTrue(entry.contains("Second aorist"), entry)
        let link = try XCTUnwrap(PSContentReader.entry(module: BundledModules.morphGreek, key: "G5627"))
        XCTAssertFalse(link.contains("@LINK"), link)
    }

    // MARK: - From the reader

    func testAnEntryOpenedFromOutsideHasItsListBehindIt() async throws {
        let model = makeModel()
        model.appear()
        model.query = "love"
        model.isSearchPresented = true
        model.path = [agape, god]
        model.open(god)
        XCTAssertFalse(model.isSearchPresented)
        XCTAssertEqual(model.query, "")
        XCTAssertFalse(model.hasQuery)
        XCTAssertEqual(model.tab, .hebrew)
        XCTAssertEqual(model.path, [god])
        XCTAssertEqual(model.scrollTarget, god)
        model.didScrollToTarget()
        XCTAssertNil(model.scrollTarget)
        // The search ended with the navigation stack it was in. With none to end,
        // the list keeps its place.
        XCTAssertEqual(model.searchesEnded, 1)
        model.open(agape)
        XCTAssertEqual(model.searchesEnded, 1)

        // Opened before the Dictionary has been on screen, it stays open when it is.
        chosen = nil
        let fresh = makeModel()
        fresh.open(verb)
        fresh.appear()
        XCTAssertEqual(fresh.tab, .grammar)
        XCTAssertEqual(fresh.path, [verb])

        // Nor is the lexicon last chosen the one behind it. Greek is what a model
        // begins on, so a Greek word chooses nothing by itself.
        chosen = nil
        defaults.set(BundledModules.strongsHebrew, forKey: Defaults.lastDictionary)
        let hebrewLast = makeModel()
        hebrewLast.open(agape)
        hebrewLast.appear()
        XCTAssertEqual(hebrewLast.tab, .greek)
        XCTAssertEqual(hebrewLast.scrollTarget, agape)
        XCTAssertEqual(defaults.string(forKey: Defaults.lastDictionary), BundledModules.strongsGreek)
    }

    func testOpenInDictionaryLeavesTheReaderForTheEntry() throws {
        let model = makeModel()
        let session = AppSession(dictionary: model, dismissKeyboard: {})
        let workspace = ReadingWorkspaceModel(session: session)
        let content = try XCTUnwrap(PSInfoPopupContent.lexiconEntry(
            module: agape.module, key: agape.key, allowsSearch: true))
        XCTAssertEqual(content.lexiconEntry, agape)
        workspace.showStudyPopup(content)

        workspace.openInDictionary(agape)

        XCTAssertNil(workspace.studyPopup)
        XCTAssertEqual(session.selectedWorkspace, .library)
        XCTAssertEqual(model.path, [agape])
        // Once: the next visit to the Library is to the section it was left on.
        XCTAssertEqual(session.takeLibrarySectionRequest(), .dictionary)
        XCTAssertNil(session.takeLibrarySectionRequest())
    }

    /// A popup offers the Dictionary for what the Dictionary has.
    func testAPopupNamesItsEntryOnlyWhereThereIsOne() {
        XCTAssertNil(PSInfoPopupContent(html: "a footnote").lexiconEntry)
        XCTAssertNil(PSInfoPopupContent(strongsHTML: "none", rawEntry: nil, reference: "G99999",
                                        allowsSearch: false).lexiconEntry)
        XCTAssertEqual(PSInfoPopupContent.lexiconEntry(module: verb.module, key: verb.key,
                                                       allowsSearch: false)?.lexiconEntry, verb)
    }

    // MARK: - On screen

    /// A `List` that cannot tell how many rows it has builds every one of them before
    /// it draws any. The press of the switch then hung the app: Greek after Hebrew took
    /// the main thread over 20 times as long as the ★ list, where it takes 3 times.
    /// Saving a word built every row again.
    ///
    /// The list being left counts as well, which is why Greek is timed coming from
    /// Hebrew and the ★ list from Grammar, the shortest of the three. Against a short
    /// list and in the thread's own time, so that neither the machine nor what else it
    /// is doing matters.
    func testALongListTakesNoLongerToShowThanAShortOne() async throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let model = makeModel()
        // The Library has done this, and has the navigation stack.
        model.appear()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: NavigationStack {
            DictionaryView(
                dictionary: model, settings: SettingsModel(),
                hasTwoColumns: UIDevice.current.userInterfaceIdiom == .pad,
                findAllOccurrences: { _ in })
        })
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1))

        /// The milliseconds of the main thread that an action and the drawing after it take.
        func cost(of action: () -> Void) async throws -> Double {
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            action()
            try await Task.sleep(for: .milliseconds(500))
            return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6
        }
        var long = Double.infinity, short = Double.infinity, saving = Double.infinity
        for _ in 0..<3 {
            _ = try await cost(of: { model.select(.hebrew) })
            long = min(long, try await cost(of: { model.select(.greek) }))
            XCTAssertNotNil(model.currentSections, "Greek was not on screen to be timed.")
            saving = min(saving, try await cost(of: { model.setSaved(true, agape) }))
            _ = try await cost(of: { model.setSaved(false, agape) })
            _ = try await cost(of: { model.select(.grammar) })
            short = min(short, try await cost(of: { model.select(.saved) }))
        }
        XCTAssertLessThan(long, short * 8,
                          "Greek took the main thread \(long) ms, the ★ list \(short) ms.")
        XCTAssertLessThan(saving, short,
                          "Saving a word in Greek took \(saving) ms, showing the ★ list \(short) ms.")
    }

    /// The switch's menu closes into the title it came from, so the title has to be
    /// the same view when the section under it has changed. Where each section had one
    /// of its own the menu had nowhere to go, and faded over the new page. What it looks
    /// like no test can see.
    ///
    /// Among the tabs as well as alone: with the iPad's tab bar beside it the switch is
    /// at the bar's leading edge, and not in its middle.
    func testTheLibraryKeepsItsSwitchFromSectionToSection() async throws {
        for amongTabs in [false, true] {
            let (session, window) = try showTheLibrary(makeModel(), amongTabs: amongTabs)
            defer { window.isHidden = true }
            let isLeading = amongTabs && UIDevice.current.userInterfaceIdiom == .pad
            let first = try await librarySwitch(in: window, isLeading: isLeading)

            // As the menu does it, but for the tap: a section chosen in Settings is shown
            // when the Library is next selected.
            for section in [LibrarySection.history, .dictionary, .bookmarks] {
                let width = first.bounds.width
                session.settings.librarySection = section
                session.selectedWorkspace = .settings
                try await Task.sleep(for: .milliseconds(50))
                session.selectedWorkspace = .library
                // It names the section, so it changes its width with it.
                try await wait(for: { first.window != nil && first.bounds.width != width },
                               "The switch did not come to name \(section).")
                let now = try await librarySwitch(in: window, isLeading: isLeading)
                XCTAssertTrue(now === first, "\(section) came with a switch of its own.")
            }
        }
    }

    /// In the middle of an iPad's bar the switch is on a row of its own under the tabs,
    /// and the page starts below an empty strip. An iPhone's bar has the one row.
    func testTheLibrarysSwitchIsOnTheTabBarsRow() async throws {
        let (session, window) = try showTheLibrary(makeModel(), amongTabs: true)
        defer { window.isHidden = true }
        for section in [LibrarySection.dictionary, .history, .bookmarks] {
            session.settings.librarySection = section
            session.selectedWorkspace = .settings
            try await Task.sleep(for: .milliseconds(50))
            session.selectedWorkspace = .library
            // Where it comes to rest: on its way there the bar has the one row.
            try await Task.sleep(for: .milliseconds(300))
            let bar = try await navigationBar(in: window)
            let item = try XCTUnwrap(bar.topItem)
            let title = try XCTUnwrap(
                item.titleView ?? item.leadingItemGroups.first?.barButtonItems.first?.customView,
                "\(section)'s bar has no switch.")
            XCTAssertNotNil(title.window, "\(section)'s switch is not on screen.")
            XCTAssertLessThan(title.convert(title.bounds, to: bar).midY, 44,
                              "\(section)'s switch is on a second row.")
            // An iPhone's has the search field in it.
            guard UIDevice.current.userInterfaceIdiom == .pad else { continue }
            XCTAssertLessThan(bar.bounds.height, 60, "\(section)'s bar has two rows.")
        }
    }

    /// The bar drops leading items that do not fit beside the tabs. The first tab's
    /// place on each screen is `testTheReferenceGoesLeadingOnlyWhereTheBarHasRoomForIt`'s.
    func testTheLibrarysSwitchGoesBesideTheTabsOnlyWhereItFits() {
        let windowControls = RectangleCornerInsets(
            topLeading: CGSize(width: 66, height: 75), topTrailing: .zero,
            bottomLeading: .zero, bottomTrailing: .zero
        )
        func fits(_ width: CGFloat = LibrarySectionPicker.defaultWidth, before tab: CGFloat,
                  _ corners: RectangleCornerInsets = RectangleCornerInsets()) -> Bool {
            ReaderReferenceFit.fitsLeading(
                itemWidths: [width, ReaderReferenceFit.modeSwitchWidth],
                firstTabMinX: tab, cornerInsets: corners
            )
        }

        // iPad Pro 11-inch and iPad mini in portrait, the first at the largest text
        // size too.
        XCTAssertTrue(fits(before: 264.75))
        XCTAssertTrue(fits(154, before: 246))
        XCTAssertTrue(fits(before: 225.75))
        // With the window controls in the corner, landscape has room and portrait not.
        XCTAssertTrue(fits(before: 452.75, windowControls))
        XCTAssertFalse(fits(before: 264.75, windowControls))
    }

    /// An iPad's window made narrow and wide again: the page moves from beside the list
    /// to over it and back, in one stack. It must not be closed on the way. An iPhone
    /// has the one layout, and nothing here to go wrong.
    func testAnOpenPageStaysOpenWhenTheLayoutChanges() async throws {
        let model = makeModel()
        let (session, window) = try showTheLibrary(model)
        defer { window.isHidden = true }
        session.showInDictionary(agape)

        for width in [UIUserInterfaceSizeClass.compact, .regular, .compact, .regular] {
            window.traitOverrides.horizontalSizeClass = width
            try await Task.sleep(for: .milliseconds(700))
            XCTAssertEqual(model.path, [agape], "The page was closed at \(width.rawValue).")
            let isPushed = width == .compact || UIDevice.current.userInterfaceIdiom != .pad
            let items = try await navigationBar(in: window).items?.count
            XCTAssertEqual(items, isPushed ? 2 : 1)
        }
    }

    private func showTheLibrary(
        _ model: DictionaryModel, amongTabs: Bool = false
    ) throws -> (AppSession, UIWindow) {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let session = AppSession(
            selectedWorkspace: .library,
            settings: SettingsModel(store: SettingsStore(defaults: defaults)),
            dictionary: model, dismissKeyboard: {})
        let window = UIWindow(windowScene: scene)
        let reading = ReadingWorkspaceModel(session: session)
        window.rootViewController = amongTabs
            ? UIHostingController(rootView: WorkspaceTabs(session: session, reading: reading))
            : UIHostingController(rootView: LibraryWorkspace(session: session, reading: reading))
        window.makeKeyAndVisible()
        return (session, window)
    }

    /// The view the bar has for the section switch.
    private func librarySwitch(in window: UIWindow, isLeading: Bool) async throws -> UIView {
        let bar = try await navigationBar(in: window)
        func found() -> UIView? {
            guard isLeading else { return bar.topItem?.titleView }
            return bar.topItem?.leadingItemGroups.first?.barButtonItems.first?.customView
        }
        try await wait(for: { found() != nil }, "The bar has no switch.")
        return try XCTUnwrap(found())
    }

    private func navigationBar(in window: UIWindow) async throws -> UINavigationBar {
        // A loop, not `lazy.compactMap(bar).first`: that looks in each view twice, and so
        // twice as often at every level. Among the tabs it took seconds.
        func bar(in view: UIView) -> UINavigationBar? {
            if let bar = view as? UINavigationBar { return bar }
            for subview in view.subviews {
                if let found = bar(in: subview) { return found }
            }
            return nil
        }
        try await wait(for: { bar(in: window)?.topItem != nil }, "The Library has no bar.")
        return try XCTUnwrap(bar(in: window))
    }
}
