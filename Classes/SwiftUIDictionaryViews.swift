//
//  SwiftUIDictionaryViews.swift
//  PocketSword
//
//  The Library's Dictionary: the Greek and Hebrew lexicons, the Greek grammar
//  codes and the words saved, one search over all of them, and an entry's page.
//
//  An iPhone shows the list and pushes an entry's page over it. An iPad with room
//  for both has the list on the left and the page on the right. One path in
//  `DictionaryModel` drives either, so turning an iPad, or making its window
//  narrow, keeps the page that is open.
//
//  The two columns are laid out by hand under ONE navigation bar. Measured (iOS
//  27.3, iPad Pro 11-inch): with `NavigationSplitView`, or with a navigation stack
//  in each column, the bars came up under the tab bar after a switch from
//  Bookmarks to Dictionary, and hiding the split view's sidebar took the Library's
//  section switch with it. One bar over both stays where Bookmarks has it. The
//  price is that `.searchable` would draw its field across both columns, so the
//  left one has a field of its own, and that Back is a button of ours.
//

import SwiftUI
import UIKit

struct DictionaryView: View {
    let dictionary: DictionaryModel
    /// Handed on to the entry's page, which is the only thing here that reads it.
    /// Holding the reference subscribes nothing.
    let settings: SettingsModel
    /// The Library workspace's section switch, hosted in this view's own toolbar.
    /// Each section owns its `NavigationStack`, so the picker has to be declared
    /// inside each of them — see `LibraryWorkspace`.
    @Binding var section: LibrarySection
    let findAllOccurrences: (String) -> Void

    @Environment(\.horizontalSizeClass) private var sizeClass

    /// Not by width alone: a large iPhone on its side is regular too, and is a few
    /// lines tall.
    private var hasTwoColumns: Bool {
        sizeClass == .regular && UIDevice.current.userInterfaceIdiom == .pad
    }

    var body: some View {
        @Bindable var dictionary = dictionary

        Group {
            if hasTwoColumns {
                NavigationStack { columns }
            } else {
                NavigationStack(path: $dictionary.path) {
                    DictionaryList(dictionary: dictionary, selection: nil)
                        .navigationBarTitleDisplayMode(.inline)
                        .searchable(
                            text: $dictionary.query,
                            isPresented: $dictionary.isSearchPresented,
                            placement: .navigationBarDrawer(displayMode: .always),
                            prompt: Text("DictionarySearchPlaceholderText")
                        )
                        .autocorrectionDisabled()
                        .keepsTabBarWhileSearching()
                        // A bar, not an inset: the list blurs out under it as it
                        // does under the navigation bar. On a material of its own
                        // it was a grey band with a hard edge.
                        .safeAreaBar(edge: .top, spacing: 0) {
                            // A search looks in all of them.
                            if !dictionary.hasQuery {
                                DictionaryTabPicker(dictionary: dictionary)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                            }
                        }
                        .toolbar { sectionSwitch }
                        // A word opened from the reader takes the place of the one
                        // that was open. Without an identity of its own its page
                        // would be the old one's, scrolled as that was.
                        .navigationDestination(for: LexiconEntryID.self) { page($0).id($0) }
                }
                .id(dictionary.searchesEnded)
            }
        }
        .onAppear { dictionary.appear() }
        // Each layout has a list of its own.
        .onChange(of: hasTwoColumns) { dictionary.returnToOpenRow() }
    }

    private var sectionSwitch: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            LibrarySectionPicker(section: $section)
        }
    }

    // MARK: Two columns

    private var columns: some View {
        HStack(spacing: 0) {
            // Above the list and not over it: under a bar of its own the list ran
            // on up beside the tab bar, and its rows showed through there.
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    DictionarySearchField(dictionary: dictionary)
                    if !dictionary.hasQuery { DictionaryTabPicker(dictionary: dictionary) }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                Divider()
                DictionaryList(dictionary: dictionary, selection: selection)
                    // The soft one shows the rows through a pinned letter, and has
                    // no bar to blur into here.
                    .scrollEdgeEffectStyle(.hard, for: .top)
            }
            .frame(minWidth: 280, maxWidth: 360)
            Divider()
                .ignoresSafeArea(edges: .bottom)
            openPage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { sectionSwitch }
    }

    /// The last page opened. Its buttons are in the one bar, and so is the way
    /// back to the page whose link led to it.
    @ViewBuilder
    private var openPage: some View {
        if let id = dictionary.path.last {
            page(id)
                .id(id)
                .toolbar {
                    if dictionary.path.count > 1 {
                        // Leading: with Save and Copy it would not fit a narrow
                        // window, and the three became a menu.
                        ToolbarItem(placement: .topBarLeading) {
                            Button("RefSelectorBackButtonTitle", systemImage: "chevron.backward") {
                                dictionary.path.removeLast()
                            }
                            .accessibilityIdentifier("dictionary.back")
                        }
                    }
                }
        } else {
            ContentUnavailableView("DictionaryNoWordTitle", systemImage: "character.book.closed",
                                   description: Text("DictionaryNoWordMessage"))
        }
    }

    private var selection: Binding<LexiconEntryID?> {
        Binding(
            get: { dictionary.path.first },
            // The list takes its selection back when the row goes, as it does when
            // another list is chosen. The page stays.
            set: { if let id = $0 { dictionary.path = [id] } }
        )
    }

    private func page(_ id: LexiconEntryID) -> some View {
        DictionaryEntryPage(id: id, dictionary: dictionary, settings: settings,
                            findAllOccurrences: findAllOccurrences)
    }
}

private struct DictionaryTabPicker: View {
    let dictionary: DictionaryModel

    var body: some View {
        Picker("TabBarTitleDictionary", selection: Binding(
            get: { dictionary.tab }, set: { dictionary.select($0) }
        )) {
            Text("DictionaryGreek").tag(DictionaryTab.greek)
            Text("DictionaryHebrew").tag(DictionaryTab.hebrew)
            Text("DictionaryGrammar").tag(DictionaryTab.grammar)
            Image(systemName: "star")
                .accessibilityLabel(Text("DictionarySavedTab"))
                .tag(DictionaryTab.saved)
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("dictionary.tab")
    }
}

/// The left column's search field, made to look like the system's.
private struct DictionarySearchField: View {
    let dictionary: DictionaryModel

    @FocusState private var isFocused: Bool

    var body: some View {
        @Bindable var dictionary = dictionary

        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("DictionarySearchPlaceholderText", text: $dictionary.query)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .focused($isFocused)
                .accessibilityIdentifier("dictionary.search")
            if !dictionary.query.isEmpty {
                Button("DictionaryClearSearch", systemImage: "xmark.circle.fill") {
                    dictionary.query = ""
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("dictionary.search.clear")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(uiColor: .tertiarySystemFill), in: .capsule)
        // The text field itself is one line of text tall.
        .contentShape(.capsule)
        .onTapGesture { isFocused = true }
    }
}

// MARK: - The list

private struct DictionaryList: View {
    let dictionary: DictionaryModel
    /// The row whose page is beside the list. Nil on an iPhone, where a row pushes
    /// its page.
    let selection: Binding<LexiconEntryID?>?

    @Environment(\.dynamicTypeSize) private var typeSize

    /// What is listed. Each has a `List` of its own: SwiftUI would work out the
    /// difference between two of them row by row, and Hebrew has 8,674. A search's
    /// begins at its best match, wherever the one before was scrolled to.
    private struct Contents: Hashable {
        let tab: DictionaryTab
        /// Nil when the lexicon is listed.
        let search: String?
    }

    var body: some View {
        let isSearching = dictionary.showsResults

        ScrollViewReader { proxy in
            List(selection: selection) {
                if isSearching {
                    DictionarySearchResults(dictionary: dictionary)
                } else if dictionary.tab == .saved {
                    DictionarySavedWords(dictionary: dictionary)
                } else {
                    DictionaryEntries(dictionary: dictionary)
                }
            }
            .listStyle(.plain)
            .listSectionIndexVisibility(
                !isSearching && dictionary.tab.hasIndex ? .visible : .hidden
            )
            .scrollDismissesKeyboard(.immediately)
            .environment(\.pushesPages, selection == nil)
            .id(Contents(tab: dictionary.tab, search: isSearching ? dictionary.resultsQuery : nil))
            .onChange(of: scrollTarget, initial: true) { _, target in
                guard let target else { return }
                // The list is laid out in this update. Asked now, it would have
                // no row to go to.
                Task {
                    proxy.scrollTo(target, anchor: .center)
                    dictionary.didScrollToTarget()
                }
            }
            .onChange(of: typeSize) {
                // The list keeps its offset, which is another row's at this size.
                guard let open = selection?.wrappedValue else { return }
                Task { proxy.scrollTo(open, anchor: .center) }
            }
        }
    }

    /// Nil until the list it is in has been read.
    private var scrollTarget: LexiconEntryID? {
        dictionary.currentSections == nil ? nil : dictionary.scrollTarget
    }
}

private extension EnvironmentValues {
    /// A row opens its page over the list, not beside it.
    @Entry var pushesPages = true
}

private extension View {
    /// A list in a column ends its rows at the column's edge, against the page
    /// beside it. One the width of the screen has a margin there already, and so
    /// has one with the letters down its side.
    func columnMargin(isThere: Bool) -> some View {
        listRowInsets(.trailing, isThere ? nil : 16)
    }

    /// A heading that stays at the top while its rows go by under it. On the page's
    /// own colour, to both edges of the list: the system's is clear enough to read a
    /// row through, and `listRowBackground` does nothing to one that is pinned.
    func pinnedHeader(hasMargin: Bool) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .background {
                Color(uiColor: .systemBackground).padding(.horizontal, -40)
            }
            .columnMargin(isThere: hasMargin)
            .listRowInsets(.vertical, 0)
    }
}

private extension DictionaryTab {
    /// The letters down the side. A part of speech is too long for one.
    var hasIndex: Bool { self == .greek || self == .hebrew }
}

private struct DictionaryEntries: View {
    let dictionary: DictionaryModel

    @Environment(\.pushesPages) private var pushesPages

    var body: some View {
        let hasMargin = pushesPages || dictionary.tab.hasIndex

        ForEach(dictionary.currentSections ?? []) { section in
            Section {
                DictionaryRows(rows: section.rows, dictionary: dictionary, hasMargin: hasMargin)
            } header: {
                if !section.name.isEmpty {
                    HStack(spacing: 8) {
                        if section.label != section.name { Text(section.label) }
                        Text(section.name)
                    }
                    .pinnedHeader(hasMargin: hasMargin)
                }
            }
            .sectionIndexLabel(dictionary.tab.hasIndex ? Text(section.label) : nil)
        }
    }
}

/// A heading with something at the other end of its line, or under it where the text
/// is too large for both.
private struct HeadingLine<Detail: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let detail: Detail

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text(title)
                Spacer(minLength: 0)
                detail
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                detail
            }
        }
    }
}

private struct DictionarySearchResults: View {
    let dictionary: DictionaryModel

    @Environment(\.pushesPages) private var pushesPages

    var body: some View {
        if dictionary.results.isEmpty, !dictionary.isSearching {
            ContentUnavailableView.search(text: dictionary.query)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        ForEach(dictionary.results) { group in
            Section {
                DictionaryRows(rows: group.rows, dictionary: dictionary, hasMargin: pushesPages)
            } header: {
                HeadingLine(title: DictionaryTab(module: group.module)?.title ?? "") {
                    Text(group.total > group.rows.count
                        ? String.localizedStringWithFormat(
                            String(localized: "DictionaryResultsCut"),
                            group.rows.count.formatted(), group.total.formatted())
                        : group.total.formatted())
                        .monospacedDigit()
                }
                .pinnedHeader(hasMargin: pushesPages)
            }
        }
    }
}

private extension DictionaryTab {
    var title: LocalizedStringKey {
        switch self {
        case .greek: "DictionaryGreek"
        case .hebrew: "DictionaryHebrew"
        case .grammar: "DictionaryGrammar"
        case .saved: "DictionarySavedTab"
        }
    }
}

private struct DictionarySavedWords: View {
    let dictionary: DictionaryModel

    @Environment(\.pushesPages) private var pushesPages

    var body: some View {
        if dictionary.saved.isEmpty, dictionary.recent.isEmpty {
            ContentUnavailableView("DictionaryNoSavedTitle", systemImage: "star",
                                   description: Text("DictionaryNoSavedMessage"))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        } else {
            Section {
                if dictionary.saved.isEmpty {
                    Text("DictionaryNoSavedMessage")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                DictionaryRows(rows: dictionary.saved, dictionary: dictionary, hasMargin: pushesPages)
            } header: {
                Text("DictionarySavedTitle")
                    .pinnedHeader(hasMargin: pushesPages)
            }
            if !dictionary.recent.isEmpty {
                Section {
                    DictionaryRows(rows: dictionary.recent, dictionary: dictionary,
                                   hasMargin: pushesPages, isRecent: true)
                } header: {
                    HeadingLine(title: "DictionaryRecentTitle") {
                        Button("DictionaryClearRecent") {
                            withAnimation { dictionary.clearRecent() }
                        }
                        .font(.subheadline)
                        .accessibilityIdentifier("dictionary.clear-recent")
                    }
                    .pinnedHeader(hasMargin: pushesPages)
                }
            }
        }
    }
}

/// The rows of a section.
///
/// The kind of row is chosen HERE, around all of them, and never inside one. A row
/// that is an `if` can be any number of rows, so a `List` builds every one to count
/// them before it draws any: 8,674 for Hebrew, with the app standing still
/// meanwhile (measured, iOS 27.3). Pinned by
/// `testALongListTakesNoLongerToShowThanAShortOne`.
private struct DictionaryRows: View {
    let rows: [LexiconRow]
    let dictionary: DictionaryModel
    let hasMargin: Bool
    /// The words read, each of which can be taken off that list.
    var isRecent = false

    @Environment(\.pushesPages) private var pushesPages

    var body: some View {
        if pushesPages {
            ForEach(rows) { row in
                // `NavigationLink(value:)`, NOT the destination-closure form: a
                // `@ViewBuilder` destination is built when the ROW is realized,
                // which would read and inflate an entry for every row scrolled past.
                NavigationLink(value: row.id) {
                    LexiconRowLabel(row: row)
                }
                .modifier(DictionaryRowActions(row: row, dictionary: dictionary, isRecent: isRecent))
                .columnMargin(isThere: hasMargin)
            }
        } else {
            ForEach(rows) { row in
                // The list's selection opens it. A link would draw a chevron.
                LexiconRowLabel(row: row)
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .modifier(DictionaryRowActions(row: row, dictionary: dictionary, isRecent: isRecent))
                    .columnMargin(isThere: hasMargin)
            }
        }
    }
}

/// What a row is called and what can be done with it.
private struct DictionaryRowActions: ViewModifier {
    let row: LexiconRow
    let dictionary: DictionaryModel
    let isRecent: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityLabel(Text(row.spoken))
            .accessibilityIdentifier("dictionary.row.\(row.id.reference)")
            .swipeActions(edge: .trailing) {
                saveButton.tint(.orange)
                if isRecent {
                    Button("DictionaryRemoveRecent", systemImage: "trash", role: .destructive) {
                        dictionary.removeRecent(row.id)
                    }
                }
            }
            .contextMenu {
                saveButton
                Button("DictionaryCopy", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = dictionary.entry(row.id)?.copied
                }
            }
    }

    private var saveButton: some View {
        let isSaved = dictionary.isSaved(row.id)
        return Button(isSaved ? "DictionaryUnsave" : "DictionarySave",
                      systemImage: isSaved ? "star.slash" : "star") {
            withAnimation { dictionary.setSaved(!isSaved, row.id) }
        }
    }
}

/// An entry as a list shows it: the word, how it is written in Roman letters and
/// its number, over the KJV's words for it and how often it has it.
private struct LexiconRowLabel: View {
    let row: LexiconRow

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // The largest sizes leave no room for two things on a line.
        let isLarge = typeSize.isAccessibilitySize
        let line = isLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))

        VStack(alignment: .leading, spacing: 3) {
            line {
                Text(row.headword.isEmpty ? row.id.reference : row.headword)
                    .font(row.wordFont)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .layoutPriority(1)
                if !row.transliteration.isEmpty {
                    Text(row.transliteration)
                        .font(.subheadline.italic())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if row.showsReference {
                    if !isLarge { Spacer(minLength: 0) }
                    Text(row.id.reference)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
            }
            if !row.gloss.isEmpty {
                line {
                    Text(row.gloss)
                        .font(.subheadline)
                        .lineLimit(isLarge ? nil : row.showsReference ? 1 : 2)
                    if row.occurrences > 0 {
                        if !isLarge { Spacer(minLength: 0) }
                        Text(row.occurrences, format: .number)
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .layoutPriority(1)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }
}

private extension LexiconRow {
    /// A grammar code is its own name, and so is any entry without the database.
    var showsReference: Bool { !headword.isEmpty && headword != id.reference }

    /// The script fonts of the reader's popup.
    var wordFont: Font {
        guard showsReference else { return .body.weight(.medium) }
        return .custom(id.module == BundledModules.strongsHebrew
                           ? AppConstants.hebrewStrongsFontName
                           : AppConstants.greekStrongsFontName,
                       size: 22, relativeTo: .title3)
    }

    /// For VoiceOver, which reads Greek and Hebrew letters one at a time.
    var spoken: String {
        var parts = [transliteration, id.reference, gloss].filter { !$0.isEmpty }
        if occurrences > 0 { parts.append(LexiconText.times(occurrences)) }
        return parts.joined(separator: ", ")
    }
}

// MARK: - An entry's page

private struct DictionaryEntryPage: View {
    let id: LexiconEntryID
    let dictionary: DictionaryModel
    let settings: SettingsModel
    let findAllOccurrences: (String) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    /// How many times Copy has been tapped, and whether its tick is showing.
    @State private var copies = 0
    @State private var showsCopied = false

    var body: some View {
        // Not the default style. That reads the font from `UserDefaults` when this
        // body runs, and nothing else the body reads changes with the font. This
        // workspace is persistent: the page is still up when the user comes back
        // from Settings, and with no dependency on the model nothing rebuilds it
        // (`testOpenDictionaryEntryFollowsAFontSizeChange`). The study popup keeps
        // the default because it is a sheet, and Settings cannot be reached while
        // one is open.
        let style = ChapterTextRenderer.Style.current(observing: settings)
        let entry = dictionary.entry(id)

        ScrollView {
            if let entry {
                VStack(alignment: .leading, spacing: 0) {
                    StudyPopupHeader(title: entry.title, reference: id.reference,
                                     lemma: entry.lemma, transliteration: entry.transliteration,
                                     note: entry.note,
                                     isHebrew: id.module == BundledModules.strongsHebrew,
                                     topInset: 12)
                        .padding(.bottom, 14)
                    if entry.fields.isEmpty {
                        EntryBlocksView(document: entry.document, openLink: follow, style: style)
                    } else {
                        GrammarTable(fields: entry.fields, style: style)
                    }
                    if let detail = entry.detail {
                        if detail.isUsed {
                            KJVUsage(detail: detail) { findAllOccurrences(id.reference) }
                        }
                        if !detail.related.isEmpty {
                            RelatedWords(rows: detail.related, open: open)
                        }
                    }
                }
                // A line of text longer than this is hard to read, and an iPad's
                // page is wider.
                .frame(maxWidth: 700)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("dictionary.entry")
            } else {
                ContentUnavailableView("DictionaryNoEntryTitle", systemImage: "character.book.closed")
            }
        }
        // The bar's blur is made for text of an ordinary size. The largest could be
        // read through it, behind the title.
        .scrollEdgeEffectStyle(typeSize.isAccessibilitySize ? .hard : .automatic, for: .top)
        .navigationTitle(id.reference)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let entry {
                ToolbarItemGroup(placement: .primaryAction) {
                    let isSaved = dictionary.isSaved(id)
                    Button(isSaved ? "DictionaryUnsave" : "DictionarySave",
                           systemImage: isSaved ? "star.fill" : "star") {
                        dictionary.setSaved(!isSaved, id)
                    }
                    .accessibilityIdentifier("dictionary.save")
                    Button("DictionaryCopy",
                           systemImage: showsCopied ? "checkmark" : "doc.on.doc") {
                        UIPasteboard.general.string = entry.copied
                        showTick()
                    }
                    .contentTransition(.symbolEffect(.replace))
                    .accessibilityIdentifier("dictionary.copy")
                }
            }
        }
        .sensoryFeedback(.success, trigger: copies)
    }

    private func showTick() {
        copies += 1
        withAnimation { showsCopied = true }
        let copy = copies
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            // Copied again meanwhile, the tick is that copy's to put away.
            if copies == copy { withAnimation { showsCopied = false } }
        }
    }

    private func follow(_ link: EntryLink) {
        guard case .lexicon(let module, let key) = link else { return }
        open(LexiconEntryID(module: module, key: key))
    }

    private func open(_ next: LexiconEntryID) {
        // A second tap while the page is still sliding in is not another page.
        guard next != dictionary.path.last, dictionary.entry(next) != nil else { return }
        dictionary.path.append(next)
    }
}

/// A grammar code's entry: what each part of it says.
private struct GrammarTable: View {
    let fields: [GrammarField]
    let style: ChapterTextRenderer.Style

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            // The largest sizes leave two columns no room for a word.
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(fields) { field in
                        VStack(alignment: .leading, spacing: 0) {
                            if let label = field.label { Text(label).foregroundStyle(.secondary) }
                            Text(field.value)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                table
            }
        }
        .font(.custom(style.fontName, size: max(style.fontSize, EntryTextView.minimumBodySize)))
        .textSelection(.enabled)
        .putsSelectionAwayOnTap()
        .padding(.horizontal, 20)
        .padding(.bottom, 28)
    }

    private var table: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 20, verticalSpacing: 10) {
            ForEach(fields) { field in
                if let label = field.label {
                    GridRow {
                        Text(label).foregroundStyle(.secondary)
                        Text(field.value)
                    }
                } else {
                    Text(field.value).gridCellColumns(2)
                }
            }
        }
    }
}

/// How the KJV translates a word: how often, in which words, and every place.
private struct KJVUsage: View {
    let detail: LexiconDetail
    let findAll: () -> Void

    var body: some View {
        EntrySection(title: "DictionaryInTheKJV") {
            if detail.row.occurrences > 0 {
                Text(LexiconText.usage(detail))
                    .foregroundStyle(.secondary)
            }
            if detail.isUndertagged {
                Text(LexiconText.undertagged(detail))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                    .accessibilityIdentifier("dictionary.undertagged")
            }
            VStack(spacing: 0) {
                ForEach(detail.renderings) { rendering in
                    row(Text(rendering.text), count: rendering.count)
                }
                if detail.otherRenderings > 0 {
                    row(Text("DictionaryOtherTranslations").foregroundStyle(.secondary),
                        count: detail.otherRenderings)
                }
            }
            .padding(.top, 8)
            if detail.foundVerses > 0 {
                Button {
                    guard !ReaderTextSelection.takesLinkTap() else { return }
                    findAll()
                } label: {
                    Label("StrongsSearchFindAll", systemImage: "magnifyingglass")
                        .padding(.vertical, 12)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(StudyPalette.accent)
                .accessibilityIdentifier("dictionary.find-all")
            }
        }
    }

    private func row(_ text: Text, count: Int) -> some View {
        let count = Text(count, format: .number)
            .monospacedDigit()
            .foregroundStyle(.secondary)

        // At the largest sizes a long word leaves its count no room beside it.
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                text
                Spacer(minLength: 0)
                count
            }
            VStack(alignment: .leading, spacing: 0) {
                text
                count
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}

/// The entries that refer to this one, which are mostly the words made from it.
private struct RelatedWords: View {
    let rows: [LexiconRow]
    let open: (LexiconEntryID) -> Void

    @State private var showsAll = false
    private static let shortList = 8

    var body: some View {
        // One row behind a button is no shorter than the row.
        let isCut = !showsAll && rows.count > Self.shortList + 1

        EntrySection(title: "DictionaryRelated") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(isCut ? Array(rows.prefix(Self.shortList)) : rows) { row in
                    Button {
                        guard !ReaderTextSelection.takesLinkTap() else { return }
                        open(row.id)
                    } label: {
                        LexiconRowLabel(row: row)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(row.spoken))
                    .accessibilityIdentifier("dictionary.related.\(row.id.reference)")
                    Divider()
                }
                if isCut {
                    Button {
                        guard !ReaderTextSelection.takesLinkTap() else { return }
                        withAnimation { showsAll = true }
                    } label: {
                        Text(String.localizedStringWithFormat(
                            String(localized: "DictionaryShowAll"), rows.count.formatted()))
                            .padding(.vertical, 12)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(StudyPalette.accent)
                    .accessibilityIdentifier("dictionary.related.all")
                }
            }
        }
    }
}

/// A part of an entry's page under a title of its own.
private struct EntrySection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.headline)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.bottom, 28)
        .contentShape(.rect)
        .putsSelectionAwayOnTap()
    }
}

/// The page's sentences with numbers in them.
private enum LexiconText {
    /// "2,606 times", "once".
    static func times(_ count: Int) -> String {
        count == 1 ? String(localized: "DictionaryTimesOne")
            : String.localizedStringWithFormat(String(localized: "DictionaryTimes"), count.formatted())
    }

    /// "2,606 times in 2,249 verses".
    static func usage(_ detail: LexiconDetail) -> String {
        guard detail.kjvVerses > 1 else {
            return String.localizedStringWithFormat(
                String(localized: "DictionaryUsageOneVerse"), times(detail.row.occurrences))
        }
        return String.localizedStringWithFormat(
            String(localized: "DictionaryUsage"),
            times(detail.row.occurrences), detail.kjvVerses.formatted())
    }

    static func undertagged(_ detail: LexiconDetail) -> String {
        guard detail.kjvVerses > 0 else {
            return String.localizedStringWithFormat(
                String(localized: "DictionaryUntagged"), detail.originalVerses.formatted())
        }
        return String.localizedStringWithFormat(
            String(localized: "DictionaryUndertagged"),
            detail.originalVerses.formatted(), detail.kjvVerses.formatted())
    }
}
