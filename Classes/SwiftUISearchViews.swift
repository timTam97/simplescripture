import SwiftUI
import UIKit

struct SearchView: View {
    let search: SearchModel
    let moduleChoices: [SearchModuleChoice]
    let preferredModule: String?
    let currentBookName: String?
    let focusRequest: UInt
    /// Pulled inside `.task`, NOT passed as a value, and that is load-bearing.
    ///
    /// `ReadingWorkspaceModel.searchHistoryItemToRestore()` **consumes** the
    /// reader's saved item on its query-only arm. `SearchWorkspace.body`
    /// re-evaluates on any observed change, while `configure(...)` runs once per
    /// launch behind `@State configured`, so evaluating it in `body` would consume
    /// the value on passes that never reach `configure`. As a closure the consume
    /// happens on the one path that uses the result.
    let restoredHistoryItem: () -> PSSearchHistoryItem?
    let openResult: (_ reference: String, _ module: String) -> Void

    @State private var configured = false
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        @Bindable var search = search

        NavigationStack {
            SearchWorkspaceContent(
                search: search,
                openResult: openResult
            )
            .navigationTitle("SearchTitle")
            // Inline, deliberately: the scope picker below is pinned with
            // `safeAreaInset(edge: .top)`, which sits *under* the navigation bar's
            // large-title region. With a large title, overscrolling revealed the
            // title and search drawer below the opaque bar (and left ~200pt of empty
            // space at rest). `LibraryWorkspace` pins its title inline for the same
            // reason.
            .navigationBarTitleDisplayMode(.inline)
            .toolbarMinimizationBehavior(.never, for: .navigationBar)
            .searchable(
                text: $search.query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text("SearchTitle")
            )
            .searchFocused($isSearchFocused)
            .keepsTabBarWhileSearching()
            .safeAreaInset(edge: .top, spacing: 0) {
                SearchScopePicker(search: search)
            }
        }
        .onSubmit(of: .search) {
            search.searchNow()
        }
        .onChange(of: focusRequest) {
            // Focused already, the field gains no focus for the change below to
            // answer. An iPad's tab bar can be tapped with the keyboard up.
            if isSearchFocused {
                selectQuery()
            } else {
                isSearchFocused = true
            }
        }
        .onChange(of: isSearchFocused) {
            if isSearchFocused {
                selectQuery()
            }
        }
        .task {
            guard !configured else { return }
            configured = true
            search.configure(
                modules: moduleChoices,
                preferredModule: preferredModule,
                currentBookName: currentBookName,
                restoring: restoredHistoryItem()
            )
        }
    }

    /// Selects everything in the search field, so that typing replaces it.
    ///
    /// On the next main-actor turn, by when a field that is gaining focus is the
    /// first responder and has put its caret in.
    ///
    /// Through UIKit, NOT `searchSelection(_:)`. That binding holds indices into
    /// the query, and the query is also replaced from outside the field
    /// (`SearchModel.startTextQuery`, `startStrongsQuery`, `restore`). SwiftUI
    /// then applies the old indices to the new text and traps. MEASURED (iOS
    /// 27.3): a 39-character query, then Search on a word selected in the reader,
    /// crashed in `UISearchTextField.textOnlySelectedRange`.
    private func selectQuery() {
        Task { @MainActor in
            guard let field = UIResponder.currentFirstResponder as? UITextField else { return }
            field.selectedTextRange = field.textRange(
                from: field.beginningOfDocument, to: field.endOfDocument
            )
        }
    }
}

extension View {
    /// Keeps an iPad's tab bar on screen while this view's search field is in use.
    ///
    /// It is in the navigation bar's row there. A search takes that row away with
    /// the first tap on the field, and does not give it back when the keyboard
    /// goes: no tab to leave by, no Search tab to tap for the field, and in the
    /// dictionary no section picker and no module menu. MEASURED (iPadOS 27.3).
    ///
    /// Not on an iPhone, whose tab bar is at the bottom and whose field has a
    /// close button beside it.
    func keepsTabBarWhileSearching() -> some View {
        searchPresentationToolbarBehavior(
            UIDevice.current.userInterfaceIdiom == .pad ? .avoidHidingContent : .automatic
        )
    }
}

private struct SearchScopePicker: View {
    let search: SearchModel

    var body: some View {
        @Bindable var search = search

        HStack(spacing: 8) {
            SearchModuleMenu(search: search)
            Picker("SearchRangeSectionHeader", selection: $search.range) {
                Text("SearchScopeAll").tag(PSSearchRange.AllRange)
                Text("SearchRangeOTRowShort").tag(PSSearchRange.OTRange)
                Text("SearchRangeNTRowShort").tag(PSSearchRange.NTRange)
                Text("SearchScopeBook").tag(PSSearchRange.BookRange)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("search.scope")
            SearchOptionsMenu(search: search)
        }
        // The segments keep their size at every text size. The icons beside them grew
        // past their frames, over the segments and off the edges of the screen.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

private struct SearchModuleMenu: View {
    let search: SearchModel

    var body: some View {
        Menu {
            ForEach(search.modules) { choice in
                Button {
                    search.selectModule(choice)
                } label: {
                    Label {
                        Text(choice.id)
                    } icon: {
                        Image(
                            systemName: search.module == choice.id
                                ? "checkmark"
                                : choice.kind.systemImage
                        )
                    }
                }
                .accessibilityIdentifier("search.module.\(choice.id)")
            }
        } label: {
            Image(systemName: "books.vertical")
                .frame(width: 30, height: 30)
        }
        .accessibilityLabel(Text("SearchModuleButtonLabel"))
        .accessibilityIdentifier("search.module-menu")
        .disabled(search.indexCoordinator.isOperationActive)
    }
}

private struct SearchOptionsMenu: View {
    let search: SearchModel

    var body: some View {
        @Bindable var search = search

        Menu {
            Picker("SearchTypeSectionHeader", selection: $search.matchType) {
                Text("SearchTypeAllRow")
                    .tag(PSSearchType.AndSearch)
                Text("SearchTypeAnyRow")
                    .tag(PSSearchType.OrSearch)
                Text("SearchTypeExactRow")
                    .tag(PSSearchType.ExactSearch)
            }
            Toggle("SearchFuzzyRow", isOn: $search.fuzzySearch)
            if search.strongsAvailable {
                Toggle("SearchStrongsRow", isOn: $search.strongsSearch)
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .frame(width: 30, height: 30)
        }
        .accessibilityLabel(Text("SearchOptionsTitle"))
        .accessibilityIdentifier("search.options")
    }
}

private struct SearchWorkspaceContent: View {
    let search: SearchModel
    let openResult: (_ reference: String, _ module: String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            switch search.indexCoordinator.state {
            case .unavailable:
                SearchIndexUnavailableView(
                    module: search.module,
                    build: search.startIndexBuild
                )
            case .building(let progress):
                SearchIndexProgressView(
                    module: search.module,
                    progress: progress,
                    isCancelling: false,
                    cancel: search.cancelIndexBuild
                )
            case .cancelling:
                SearchIndexProgressView(
                    module: search.module,
                    progress: nil,
                    isCancelling: true,
                    cancel: {}
                )
            case .cancelled:
                SearchIndexRetryView(
                    title: "SearchIndexCancelledTitle",
                    build: search.startIndexBuild
                )
            case .failed:
                SearchIndexRetryView(
                    title: "SearchIndexFailedTitle",
                    build: search.startIndexBuild
                )
            case .ready:
                SearchReadyContent(
                    query: search.query,
                    results: search.results,
                    resultsWereTruncated: search.resultsWereTruncated,
                    highlightTerms: search.highlightTerms,
                    isSearching: search.isSearching,
                    isSearchPending: search.isSearchPending,
                    module: search.module,
                    openResult: openResult
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SearchIndexUnavailableView: View {
    let module: String?
    let build: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(
                "NoSearchIndexInstalled",
                systemImage: "text.page.badge.magnifyingglass"
            )
        } description: {
            if let module {
                Text(module)
            }
        } actions: {
            Button("SearchBuildIndexButton", action: build)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("search.index-build")
        }
    }
}

private struct SearchIndexProgressView: View {
    let module: String?
    let progress: Float?
    let isCancelling: Bool
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "text.page.badge.magnifyingglass")
                .font(.largeTitle)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(
                isCancelling
                    ? "SearchBuildingCancellingLabel"
                    : "SearchBuildingIndexTitle"
            )
            .font(.headline)
            if let module {
                Text(module)
                    .foregroundStyle(.secondary)
            }
            if let progress {
                ProgressView(value: Double(progress))
                    .frame(maxWidth: 280)
            } else {
                ProgressView()
            }
            if !isCancelling {
                Button("CancelButtonTitle", action: cancel)
                    .accessibilityIdentifier("search.index-cancel")
            }
        }
        .padding()
    }
}

private struct SearchIndexRetryView: View {
    let title: LocalizedStringResource
    let build: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.magnifyingglass")
        } actions: {
            Button("SearchBuildIndexButton", action: build)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("search.index-retry")
        }
    }
}

private struct SearchReadyContent: View {
    let query: String
    let results: [SearchResultRow]
    /// The search matched more than `results` lists. For the list's header
    /// only.
    let resultsWereTruncated: Bool
    let highlightTerms: [SearchHighlightTerm]
    let isSearching: Bool
    /// The debounce is running. For the empty arm only — the result list is
    /// not given it, so typing over rows leaves them and their corner alone.
    let isSearchPending: Bool
    let module: String?
    let openResult: (_ reference: String, _ module: String) -> Void

    var body: some View {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ContentUnavailableView(
                "SearchEmptyPromptTitle",
                systemImage: "magnifyingglass",
                description: Text("SearchEmptyPromptMessage")
            )
        } else if results.isEmpty, isSearching || isSearchPending {
            // Running, or owed and waiting out the debounce. "No Results" is a
            // statement about a search that has finished, and until the timer
            // fires the text in the field has not been searched.
            ProgressView()
        } else if results.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            SearchResultList(
                results: results,
                resultsWereTruncated: resultsWereTruncated,
                highlightTerms: highlightTerms,
                isSearching: isSearching,
                module: module,
                openResult: openResult
            )
        }
    }
}

private struct SearchResultList: View {
    let results: [SearchResultRow]
    let resultsWereTruncated: Bool
    /// The terms of the query last run, as it matched them
    /// (`SearchModel.highlightTerms`). Not the options as they stand now: the
    /// rows were told about Fuzzy and Strong's by the live toggles, and
    /// re-marked the search on screen the moment one was flipped, before any
    /// query had run with the new setting.
    let highlightTerms: [SearchHighlightTerm]
    let isSearching: Bool
    let module: String?
    let openResult: (_ reference: String, _ module: String) -> Void

    var body: some View {
        List {
            Section {
                ForEach(results) { result in
                    Button {
                        guard let module else { return }
                        openResult(result.reference, module)
                    } label: {
                        SearchResultRowView(
                            reference: result.reference,
                            text: result.text ?? "",
                            // Its own Strong's marks, or the query's terms:
                            // the row's to say.
                            highlightTerms: result.highlightTerms(
                                orQuery: highlightTerms
                            ),
                            strongsMarks: result.strongsMarks,
                            strongsHeadings: result.strongsHeadings,
                            originalWords: result.originalWords
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(
                        "search.result.\(result.reference)"
                    )
                    .contextMenu {
                        Button {
                            SearchResultClipboard.copy(
                                reference: result.reference,
                                text: result.text
                            )
                        } label: {
                            Label(
                                "SearchCopyVerseButton",
                                systemImage: "doc.on.doc"
                            )
                        }
                    }
                }
            } header: {
                Text(
                    SearchResultCountText.resource(
                        count: results.count,
                        truncated: resultsWereTruncated
                    )
                )
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
        .overlay(alignment: .topTrailing) {
            if isSearching {
                ProgressView()
                    .padding()
            }
        }
    }
}

/// The result list's header: how many verses it lists.
///
/// Out of the list's body so that a test can read the words.
enum SearchResultCountText {
    static func resource(count: Int, truncated: Bool) -> LocalizedStringResource {
        if truncated {
            // A list cut at the cap is not a count of the matches, and the
            // bare number passed the cap off as one. "First" says there are
            // more, further on in the Bible than the list goes (the rows
            // are in canonical order).
            return LocalizedStringResource(
                "SearchResultCountTruncatedFormat",
                defaultValue: "First \(count) Results",
                comment: "Search result count when the list was cut at the cap; the variable is the number of results listed."
            )
        }
        if count == 1 {
            // One verse found read "1 Results": an Exact phrase often finds
            // exactly one.
            return LocalizedStringResource(
                "SearchResultCountOne",
                defaultValue: "1 Result",
                comment: "Search result count when exactly one result was found."
            )
        }
        return LocalizedStringResource(
            "SearchResultCountFormat",
            defaultValue: "\(count) Results",
            comment: "Search result count; the variable is the count."
        )
    }
}

private struct SearchResultRowView: View {
    let reference: String
    let text: String
    let highlightTerms: [SearchHighlightTerm]
    let strongsMarks: [Range<Int>]
    /// A Psalm's title when a Strong's search marked a word of it, or found the
    /// verse by an original word of it. The index has no title text, so without
    /// it a row for H4210 "A Psalm" had nothing to mark.
    let strongsHeadings: [PSMarkedText]
    /// What a Strong's search found the verse by, when that is not a word of it.
    let originalWords: [FoundOriginalWord]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(reference)
                .font(.headline)
                .foregroundStyle(.primary)
            ForEach(Array(strongsHeadings.enumerated()), id: \.offset) { _, heading in
                Text(
                    SearchHighlightedText.make(
                        heading.text, terms: [], marks: heading.marks
                    )
                )
                .font(.body)
                .foregroundStyle(.secondary)
            }
            Text(
                // The swap keeps every UTF-16 offset, so the marks still fit.
                SearchHighlightedText.make(
                    text.replacingOccurrences(of: "\n", with: " "),
                    terms: highlightTerms,
                    marks: strongsMarks
                )
            )
            .font(.body)
            .foregroundStyle(.primary)
            if !originalWords.isEmpty {
                Text(SearchOriginalWordsText.make(originalWords))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel { _ in
                        ForEach(Array(originalWords.enumerated()), id: \.offset) { _, word in
                            InterlinearSpokenWord(original: word.original, gloss: word.gloss,
                                                  script: word.script)
                        }
                    }
            }
        }
        .padding(.vertical, 4)
    }
}

/// The original words a result row was found by, each with its gloss:
/// `כָּל־ · all; וְכָל־ · and all`.
enum SearchOriginalWordsText {
    static func make(_ words: [FoundOriginalWord]) -> AttributedString {
        var line = AttributedString()
        for word in words {
            if !line.characters.isEmpty { line += gloss("; ") }
            // Isolated: a Hebrew word would otherwise pull the punctuation and the
            // figures beside it into its own direction.
            var original = AttributedString("\u{2068}\(word.original)\u{2069}")
            original.font = .custom(
                word.script == .hebrew
                    ? AppConstants.hebrewStrongsFontName
                    : AppConstants.greekStrongsFontName,
                size: word.script == .hebrew ? 20 : 17, relativeTo: .subheadline
            )
            line += original
            let text = InterlinearText.glossPieces(word.gloss).map(\.text).joined()
            if !text.isEmpty { line += gloss(" \u{B7} \(text)") }
        }
        return line
    }

    private static func gloss(_ text: String) -> AttributedString {
        var gloss = AttributedString(text)
        gloss.font = .subheadline
        return gloss
    }
}

@MainActor
enum SearchResultClipboard {
    static func copy(
        reference: String,
        text: String?,
        to pasteboard: UIPasteboard = .general
    ) {
        pasteboard.string = SearchResultClipboardText.make(
            reference: reference,
            text: text
        )
    }
}

enum SearchResultClipboardText {
    static func make(reference: String, text: String?) -> String {
        let verse = (text ?? "")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !verse.isEmpty else { return reference }
        return "\(reference) \(verse)"
    }
}

/// A result row's verse text with the search terms marked.
///
/// Where a term is marked is `PSSearchQuery.highlightRanges(of:in:)`'s to say —
/// whole words, as the query matched them — and the reader asks the same
/// function for the chapter a row opens (`ChapterTextRenderer`), so a row and
/// its verse mark the same words. Not `private`: the tests read the marks.
///
/// A Strong's search has no terms; its row brings its own `marks`, UTF-16
/// ranges of `text`, found as the reader finds the words in the chapter
/// (`PSSearchEngine.markStrongsWords`).
enum SearchHighlightedText {
    static func make(
        _ text: String,
        terms: [SearchHighlightTerm],
        marks: [Range<Int>] = []
    ) -> AttributedString {
        let baseFont = UIFont.preferredFont(forTextStyle: .body)
        let output = NSMutableAttributedString(
            string: text,
            attributes: [.font: baseFont]
        )
        guard !text.isEmpty, !terms.isEmpty || !marks.isEmpty else {
            return AttributedString(output)
        }

        let highlightFont = UIFont.systemFont(
            ofSize: baseFont.pointSize,
            weight: .semibold
        )
        let attributes: [NSAttributedString.Key: Any] = [
            .backgroundColor: UIColor.systemYellow,
            .foregroundColor: UIColor.black,
            .font: highlightFont,
        ]
        for range in PSSearchQuery.highlightRanges(of: terms, in: text) {
            output.addAttributes(attributes, range: NSRange(range, in: text))
        }
        for mark in marks {
            // A mark past the end is a row whose text is not the one it was
            // marked in: nothing to place it by.
            guard mark.lowerBound >= 0, mark.upperBound <= output.length else {
                assertionFailure("a Strong's mark runs off the end of its row's text")
                continue
            }
            output.addAttributes(
                attributes,
                range: NSRange(location: mark.lowerBound, length: mark.count)
            )
        }
        return AttributedString(output)
    }
}

private extension ReadingMode {
    var systemImage: String {
        switch self {
        case .bible:
            "book.closed"
        case .commentary:
            "text.book.closed"
        }
    }
}
