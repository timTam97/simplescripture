//
//  SimpleScriptureApp.swift
//  SimpleScripture
//
//  The app's entry point and top-level navigation.
//
//  ── Four workspaces ───────────────────────────────────────────────────────
//
//  - **Read**: Bible and commentary as one workspace with a mode switch — two
//    views of the same reference. Both panes stay alive (see
//    `ReadingWorkspace.swift`); only which one is on screen changes.
//  - **Search**: a workspace with `TabRole.search`.
//  - **Library**: Dictionary, Bookmarks and History — lists you consult rather
//    than read.
//  - **Settings**: preferences and About.
//
//  ── Launch ─────────────────────────────────────────────────────────────────
//
//  `LaunchCoordinator.prepare()` runs in a `Task`; the view switches on
//  `LaunchPhase` from `LaunchView` to the tab bar when it finishes. The ORDER is
//  load-bearing: nothing may touch `PSModuleController`, the content store or the
//  reader until `prepare()` has returned, because it can rewrite `lastRef` out
//  from under a render: its `lastRef` check, which runs at every launch, resets a
//  ref the reader cannot resolve. `ReadingWorkspaceModel.start()` is therefore
//  called from the `.ready` transition, not from `init`.
//
//  ── Orientation ────────────────────────────────────────────────────────────
//
//  The rotation-lock preference is enforced by
//  `UIWindowSceneDelegate.supportedInterfaceOrientations(for:)`, implemented by
//  `SimpleScriptureSceneOrientationDelegate`.
//

import BackgroundTasks
import SwiftUI
import UIKit

/// Where launch has got to. `LaunchCoordinator.prepare()` returning nil means the
/// content store could not be opened at all, which is fatal in the reader (see
/// `PSContentReader`'s header) — so it is surfaced rather than silently retried.
enum LaunchPhase: Equatable {
    case preparing
    case ready
    case failed
}

@main
struct SimpleScriptureApp: App {
    /// The app delegate exists for two things UIKit still owns: the
    /// `BGTaskScheduler` registration (which must happen before
    /// `didFinishLaunching` returns) and the scene-orientation hook. It holds no
    /// app state — that is all in `AppSession`.
    @UIApplicationDelegateAdaptor(SimpleScriptureAppDelegate.self)
    private var appDelegate

    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView(
                session: appDelegate.session,
                reading: appDelegate.readingWorkspace,
                launchCoordinator: appDelegate.launchCoordinator
            )
            .onOpenURL { url in
                appDelegate.session.open(url)
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .background, .inactive:
                appDelegate.readingWorkspace.savePositions()
                // Everything that writes a pref already synchronizes; this is belt and
                // braces for a background kill.
                UserDefaults.standard.synchronize()
            case .active:
                // `reset_PocketSword` is set from the Settings bundle, so it can arrive
                // while the app is suspended. The session holds this back until
                // launch preparation has finished: on a cold launch the flag is
                // `LaunchCoordinator.prepare()`'s, read off the main actor.
                appDelegate.session.resetOnActivationIfRequested {
                    appDelegate.launchCoordinator.resetPreferences()
                }
                // The search index can change behind a suspended app too: a
                // background recovery build finishes there and tells no one. Inert
                // until Search has been configured, so this does not reach the
                // engine before launch preparation has finished either.
                appDelegate.session.search.indexMayHaveChanged()
            @unknown default:
                break
            }
        }
    }
}

/// Launch gate. Keeps the splash visible while `LaunchCoordinator` runs, then
/// opens the app as soon as preparation finishes.
private struct RootView: View {
    let session: AppSession
    let reading: ReadingWorkspaceModel
    let launchCoordinator: LaunchCoordinator

    @State private var phase: LaunchPhase = .preparing

    var body: some View {
        ZStack {
            switch phase {
            case .preparing:
                LaunchView()
            case .ready:
                WorkspaceTabs(session: session, reading: reading)
            case .failed:
                LaunchFailureView()
            }
        }
        .task {
            guard phase == .preparing else { return }
            phase = await prepare()
            if phase == .ready {
                // Only now: launch preparation can rewrite `lastRef`, and the
                // reader renders from it.
                reading.start()
                session.replayPendingURL()
            }
        }
    }

    /// Runs the launch coordinator off the main actor: it touches the file system
    /// and the defaults plist and takes long enough to be worth not blocking on.
    private func prepare() async -> LaunchPhase {
        let coordinator = launchCoordinator
        let result = await Task.detached(priority: .userInitiated) {
            coordinator.prepare()
        }.value

        guard let result else {
            alog("Launch preparation failed; the content store is unavailable.")
            return .failed
        }
        if result.shouldDisableIdleTimer {
            // A UIKit side effect that must be on the main thread (the Main Thread
            // Checker terminates otherwise).
            UIApplication.shared.isIdleTimerDisabled = true
        }
        return .ready
    }
}

/// Shown when the baked content store cannot be opened. There is no fallback
/// render path, so this is a dead end by design — better than a blank reader.
private struct LaunchFailureView: View {
    var body: some View {
        ContentUnavailableView {
            Label("LaunchFailedTitle", systemImage: "exclamationmark.triangle")
        } description: {
            Text("LaunchFailedMessage")
        }
        .accessibilityIdentifier("launch.failed")
    }
}

// MARK: - The four workspaces

struct WorkspaceTabs: View {
    let session: AppSession
    let reading: ReadingWorkspaceModel

    var body: some View {
        @Bindable var session = session

        // NOTE: no `accessibilityIdentifier` on the `Tab`s. It does not reach the
        // tab-bar button — verified in the iOS 27 hierarchy, where the four
        // buttons expose only their localized labels ("Read", "Library",
        // "Settings", "Search"). The XCUITests therefore match tabs by label.
        //
        // NOTE ALSO the ORDER: Read, Library, Settings, Search — on screen AND in
        // this builder. The second half is load-bearing.
        //
        // `TabRole.search` shows the search tab in the trailing position wherever
        // it is declared. Declared anywhere but last, the on-screen order and the
        // declared order disagree, and every selection pays for it: after each
        // change SwiftUI hands UIKit the tab list again
        // (`-[UITabBarController setTabs:animated:]`), and the selection is
        // re-applied through an index counted in one order and resolved in the
        // other. MEASURED (iOS 27.2) with Search declared second:
        //
        //   tap Settings  ->  the bar selects Library, then Settings
        //   tap Library   ->  the bar selects Search,  then Library
        //   tap Search    ->  the bar selects Settings, then Search
        //
        // Each detour appears and disappears the WRONG workspace (building it, the
        // first time — Search was configured by the first tap on Library) and
        // cuts the bar's selection animation short: the pill vanishes and comes
        // back. 18 of 27 tab changes took it, and it does not depend on what the
        // workspaces contain or on how the selection is stored. None do with the
        // search tab declared last.
        //
        // NOTE the BINDING: `tabBarSelection`, not `selectedWorkspace`. Its setter
        // is a tap on the tab bar, the selected tab included, and a tap on the
        // selected Read tab sends the pane on screen to the top of its chapter
        // (issue #31). Everything else that selects a workspace — a route, a
        // search result, the Library — sets `selectedWorkspace`, and none of it is
        // a reselect.
        TabView(selection: $session.tabBarSelection) {
            Tab(
                "WorkspaceRead",
                systemImage: "book",
                value: Workspace.read
            ) {
                ReadWorkspace(session: session, reading: reading)
            }

            Tab(
                "WorkspaceLibrary",
                systemImage: "books.vertical",
                value: Workspace.library
            ) {
                LibraryWorkspace(session: session, reading: reading)
            }

            Tab(
                "WorkspaceSettings",
                systemImage: "gearshape",
                value: Workspace.settings
            ) {
                SettingsWorkspace(session: session)
            }

            // LAST — see the note above before moving it.
            Tab(
                "WorkspaceSearch",
                systemImage: "magnifyingglass",
                value: Workspace.search,
                // The system's search-tab treatment: on iPhone it takes the
                // trailing position and can host the search field itself.
                role: .search
            ) {
                SearchWorkspace(session: session, reading: reading)
            }
        }
        .tabBarMinimizeBehavior(.never)
    }
}

// MARK: - Read

private struct ReadWorkspace: View {
    let session: AppSession
    let reading: ReadingWorkspaceModel

    var body: some View {
        ReaderScreen(reading: reading)
    }
}

// MARK: - Search

private struct SearchWorkspace: View {
    let session: AppSession
    let reading: ReadingWorkspaceModel

    var body: some View {
        SearchView(
            search: session.search,
            moduleChoices: reading.searchModuleChoices,
            preferredModule: reading.preferredSearchModule,
            currentBookName: reading.currentSearchBookName,
            focusRequest: session.searchFocusRequest,
            // A closure, so the value is consumed by `configure(...)` and not by a
            // body pass: `searchHistoryItemToRestore()` nils the saved item on its
            // query-only arm, and this body re-evaluates on any observed change
            // (it reads `reading.mode`) long after `SearchView`'s one-shot `.task`
            // has run.
            restoredHistoryItem: { reading.searchHistoryItemToRestore() },
            openResult: { reference, module in
                reading.savedSearchHistoryItem = session.search.historyItem()
                reading.savedSearchResultsMode = session.search.moduleKind
                // Carry the results list's own highlight terms into the chapter,
                // so the verse you land on marks the words the row did. The same
                // `search.highlightTerms` the rows use, through the same matcher
                // (`PSSearchQuery.highlightRanges`), so the two cannot disagree.
                // A Strong's search has none: it hands over its numbers, and the
                // chapter marks the words they tag, each where it stands — the
                // row's words, at the places the number put them.
                // One call, because the order is the model's to keep: the open
                // ends the highlight that was showing, so the terms go on after it.
                reading.openSearchResult(
                    reference,
                    module: module,
                    terms: session.search.highlightTerms,
                    strongsNumbers: session.search.highlightStrongsNumbers,
                    mode: session.search.moduleKind
                )
                session.selectedWorkspace = .read
            }
        )
    }
}

// MARK: - Library

/// Bookmarks, History and Dictionary, as one workspace.
///
/// The section switch sits at `.principal`, replacing the per-section title (the
/// shape Mail uses for its mailbox switcher).
///
/// **One `NavigationStack` and one switch for all three.** A menu closes by
/// shrinking back into the control it came from. With a stack to each section, and
/// so a switch to each, a pick took that control away: the menu sagged and faded
/// where it was, over the new page (recorded, iOS 27.3, iPhone and iPad). So a
/// section is only what is under the bar, and the buttons it adds to it.
///
/// Not a `tabViewBottomAccessory`: that declares ONE accessory for the whole
/// `TabView`, and a per-section control there renders nothing.
struct LibraryWorkspace: View {
    let session: AppSession
    let reading: ReadingWorkspaceModel

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.layoutDirection) private var layoutDirection

    /// The section on screen. Seeded from the "Default Library Tab" preference
    /// on first appearance, then owned by the section menu.
    @State private var section: LibrarySection = .bookmarks
    /// The preference value `section` was last seeded from; `nil` until the
    /// workspace first appears.
    @State private var appliedPreference: LibrarySection?
    /// The bookmark folders open, each inside the one before it.
    @State private var folders: [UUID] = []
    @State private var tabBarRow = TabBarRow()
    /// The switch's width naming its longest section.
    @State private var switchWidth = LibrarySectionPicker.defaultWidth

    var body: some View {
        // Read the preference only until it has been applied once. A read here (or
        // in an `init`, which runs inside `WorkspaceTabs.body`) subscribes that
        // body to the preference, and a Settings pick then re-evaluates it
        // underneath the picker's own menu animation.
        let shown = session.librarySectionRequest
            ?? (appliedPreference == nil ? session.settings.librarySection : section)
        let pages = pages(in: shown)

        NavigationStack(path: Binding(get: { pages }, set: { open($0, in: shown) })) {
            // Not a `Group`, which is no view of its own: the toolbar below would be
            // each section's, and the switch another one after every pick. Pinned by
            // `testTheLibraryKeepsItsSwitchFromSectionToSection`.
            ZStack {
                switch shown {
                case .bookmarks:
                    BookmarkFolderScreen(
                        library: session.library,
                        parentID: nil,
                        // The switch is its title.
                        title: "",
                        openBookmark: openBookmark
                    )
                case .history:
                    HistoryView(
                        library: session.library,
                        openHistoryEntry: { entry in
                            reading.openLibraryReference(
                                entry.reference ?? "",
                                module: entry.moduleName
                            )
                            session.selectedWorkspace = .read
                        }
                    )
                case .dictionary:
                    DictionaryView(
                        dictionary: session.dictionary,
                        // Passed, never read here: a read of the font in this body
                        // would re-evaluate the whole workspace under the Settings
                        // slider. Only the open dictionary entry subscribes.
                        settings: session.settings,
                        hasTwoColumns: hasTwoColumns,
                        findAllOccurrences: reading.startStrongsSearch
                    )
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: switchGoesLeading ? .topBarLeading : .principal) {
                    LibrarySectionPicker(section: $section, widthChanged: { switchWidth = $0 })
                }
                // It is a title. A leading item would get a button's glass.
                .sharedBackgroundVisibility(.hidden)
            }
            .navigationDestination(for: LibraryPage.self) { page in
                switch page {
                case .folder(let id):
                    if let folder = session.library.bookmarkNode(id: id),
                       case .folder = folder.kind {
                        BookmarkFolderScreen(
                            library: session.library,
                            parentID: id,
                            title: folder.name ?? "",
                            openBookmark: openBookmark
                        )
                    }
                case .entry(let id):
                    DictionaryEntryPage(
                        id: id,
                        dictionary: session.dictionary,
                        settings: session.settings,
                        findAllOccurrences: reading.startStrongsSearch
                    )
                    // A word opened from the reader takes the place of the one that
                    // was open. Without an identity of its own its page would be
                    // the old one's, scrolled as that was.
                    .id(id)
                }
            }
        }
        .readsTabBarRow(into: $tabBarRow)
        // A Dictionary search ended from outside (`DictionaryModel.open(_:)`).
        .id(session.dictionary.searchesEnded)
        .onAppear {
            chooseSection()
            // Before the Dictionary is chosen. Read as it appeared, its list was
            // empty for the first moments of the page.
            session.dictionary.appear()
        }
        // A changed preference is applied when the Library is next SELECTED,
        // not when it changes. This workspace stays alive behind Settings, and
        // swapping a whole section there stalls the main thread for the length of
        // the Settings picker's menu dismissal, which leaves the picker's value
        // blank until the swap finishes.
        .onChange(of: session.selectedWorkspace) { _, workspace in
            guard workspace == .library else { return }
            chooseSection()
        }
        // Bookmarks is come back to at its top.
        .onChange(of: shown) { folders = [] }
    }

    /// An iPad with room for the Dictionary's list and an entry's page side by
    /// side. Not by width alone: a large iPhone on its side is regular too, and is a
    /// few lines tall.
    private var hasTwoColumns: Bool {
        sizeClass == .regular && UIDevice.current.userInterfaceIdiom == .pad
    }

    /// Where the tab bar is at the top, the switch goes beside it. In the middle of
    /// the bar it is on a row of its own under the tabs, with nothing to either side
    /// of it but the space above the page (measured, iOS 27.3: the bar 112 pt tall,
    /// and 54 without it).
    ///
    /// Only where it fits, as the reader's reference does (`ReaderReferenceFit`): the
    /// bar would drop it. Asked of the longest section's name and with room for the
    /// Dictionary's Back, whatever is showing. A switch that went from one row to
    /// the other as a section is picked would leave its menu nowhere to close into.
    private var switchGoesLeading: Bool {
        guard sizeClass == .regular, layoutDirection == .leftToRight,
              let firstTabMinX = tabBarRow.firstTabMinX
        else { return false }
        return ReaderReferenceFit.fitsLeading(
            itemWidths: [switchWidth, ReaderReferenceFit.modeSwitchWidth],
            firstTabMinX: firstTabMinX,
            cornerInsets: tabBarRow.cornerInsets
        )
    }

    private func openBookmark(_ reference: String) {
        reading.openLibraryReference(reference, module: nil)
        session.selectedWorkspace = .read
    }

    /// The pages pushed over a section. The Dictionary has none in two columns: the
    /// entry that is open is beside the list.
    private func pages(in section: LibrarySection) -> [LibraryPage] {
        switch section {
        case .bookmarks: folders.map(LibraryPage.folder)
        case .history: []
        case .dictionary: hasTwoColumns ? [] : session.dictionary.path.map(LibraryPage.entry)
        }
    }

    /// Takes a push or a pop. A page of another section, or of the other layout, is
    /// one being taken down.
    private func open(_ pages: [LibraryPage], in section: LibrarySection) {
        switch section {
        case .bookmarks:
            folders = pages.compactMap { if case .folder(let id) = $0 { id } else { nil } }
        case .history:
            break
        case .dictionary:
            guard !hasTwoColumns else { return }
            session.dictionary.path = pages.compactMap {
                if case .entry(let id) = $0 { id } else { nil }
            }
        }
    }
}

/// A page of the Library's one navigation stack.
enum LibraryPage: Hashable {
    case folder(UUID)
    case entry(LexiconEntryID)
}

enum LibrarySection: String, CaseIterable, Identifiable {
    case bookmarks
    case history
    case dictionary

    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .bookmarks: "BookmarksTitle"
        case .history: "HistoryTitle"
        case .dictionary: "TabBarTitleDictionary"
        }
    }

    var systemImage: String {
        switch self {
        case .bookmarks: "bookmark"
        case .history: "clock.arrow.circlepath"
        case .dictionary: "character.book.closed"
        }
    }

    var identifier: String {
        "workspace.library.\(rawValue)"
    }
}

/// The Library's section switch, which is also its title.
///
/// A `Menu` rather than a segmented `Picker`: icon-only segments are opaque, and
/// the menu names the active section, which also makes it discoverable by name
/// in the accessibility hierarchy.
struct LibrarySectionPicker: View {
    /// What the bar's leading slot adds to the label, both sides together (measured,
    /// iOS 27.3).
    private static let barPadding: CGFloat = 20
    /// The width it reports at the default text size: 130 pt, and 154 at the largest.
    /// To start from, so that it is in the right place the first time.
    nonisolated static let defaultWidth: CGFloat = 130

    @Binding var section: LibrarySection
    /// Told the width it has in the bar's leading slot when it names the longest
    /// section.
    let widthChanged: (CGFloat) -> Void

    var body: some View {
        Menu {
            Picker("WorkspaceLibrary", selection: $section) {
                ForEach(LibrarySection.allCases) { section in
                    Label(section.title, systemImage: section.systemImage)
                        .tag(section)
                }
            }
            .pickerStyle(.inline)
        } label: {
            label(naming: section)
                .background {
                    ZStack {
                        ForEach(LibrarySection.allCases) { label(naming: $0) }
                    }
                    .fixedSize()
                    .hidden()
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { width in
                        // Nothing yet, before it is laid out.
                        if width > 0 { widthChanged(width + Self.barPadding) }
                    }
                }
        }
        .accessibilityIdentifier("library.section")
    }

    private func label(naming section: LibrarySection) -> some View {
        HStack(spacing: 4) {
            Text(section.title)
                .font(.headline)
            Image(systemName: "chevron.down")
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(.primary)
    }
}

private extension LibraryWorkspace {
    /// A preference that has changed since the Library was last on screen, and
    /// over it a section something else asked for ("Open in Dictionary").
    func chooseSection() {
        let preference = session.settings.librarySection
        if preference != appliedPreference {
            section = preference
            appliedPreference = preference
        }
        if let requested = session.takeLibrarySectionRequest() { section = requested }
    }
}

// MARK: - Settings

/// Preferences and About. Both were rows under the tab bar's system "More" list,
/// reachable only by tapping through it.
private struct SettingsWorkspace: View {
    let session: AppSession

    var body: some View {
        NavigationStack {
            SettingsView(
                settings: session.settings,
                maximumFontSize: 36
            )
            .navigationTitle("PreferencesTitle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink {
                        AboutView(information: .current())
                            .navigationTitle("AboutTitle")
                            .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .accessibilityLabel(Text("AboutTitle"))
                    .accessibilityIdentifier("workspace.settings.about")
                }
            }
        }
    }
}
