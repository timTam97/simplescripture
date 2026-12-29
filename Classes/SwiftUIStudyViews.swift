//
//  SwiftUIStudyViews.swift
//  PocketSword
//
//  The study surfaces the reader raises: the Strong's / morph / footnote /
//  lexicon popup and the bookmark editor.
//
//  `PSInfoPopupContent`'s Greek/Hebrew lemma and transliteration parsing (nested
//  beta-code brackets, the ~114 Hebrew entries with a spurious `<sup>` vowel,
//  numeric-entity decoding) is content, not presentation, and is kept separate.
//

import SwiftUI
import UIKit

// MARK: - Study popup

/// The Strong's / morph / footnote / lexicon sheet: an accent rail, the lemma as
/// the hero in its own script font, the reference demoted to a subtitle, and the
/// definition below over frosted material.
///
/// For a word tapped in the interlinear mode the word itself comes first, as it
/// is written in the verse, and its entry follows on the same page (`wordPage`).
struct StudyPopupSheet: View {
    /// The original word tapped in the interlinear mode, nil otherwise.
    let word: TappedOriginalWord?
    /// The entries the reader opened, one per Strong's number of the word
    /// tapped (`StudyPopup`). Usually one, and none only with a `word`.
    let entries: [PSInfoPopupContent]
    let findAllOccurrences: (String) -> Void
    let openInDictionary: (LexiconEntryID) -> Void

    /// Which of `entries` is chosen. Choosing another starts its own trail.
    @State private var selected: Int

    init(word: TappedOriginalWord? = nil,
         entries: [PSInfoPopupContent],
         initial: Int = 0,
         findAllOccurrences: @escaping (String) -> Void,
         openInDictionary: @escaping (LexiconEntryID) -> Void) {
        self.word = word
        self.entries = entries
        self.findAllOccurrences = findAllOccurrences
        self.openInDictionary = openInDictionary
        _selected = State(initialValue: entries.indices.contains(initial) ? initial : 0)
    }

    /// The chosen entry the reader opened, before any cross-link. nil for an
    /// original word with no entry.
    private var content: PSInfoPopupContent? {
        entries.indices.contains(selected) ? entries[selected] : nil
    }

    /// Cross-links followed from the entry the reader opened, innermost last.
    ///
    /// 14,989 lexicon cross-links ("From 3898") are baked into the content. They
    /// resolve **in place** rather than by stacking sheets: a `.medium` detent sheet
    /// presenting another sheet trips the floating-tab-bar layout assertion, and a
    /// `NavigationStack` in a half-height sheet spends a fifth of the visible area
    /// on a bar. So the sheet swaps its content and offers Back while the trail is
    /// non-empty.
    @State private var trail: [PSInfoPopupContent] = []

    /// What is actually on screen: the deepest cross-link followed, or the entry the
    /// reader opened. nil for an original word with no entry.
    private var current: PSInfoPopupContent? {
        trail.last ?? content
    }

    /// The height of an original word's page, the tallest it has been at this
    /// width: another of its numbers must not pull the sheet, and the picker with
    /// it, down.
    @State private var wordPageHeight: CGFloat = 0
    @State private var wordPageWidth: CGFloat = 0
    /// 0 until the row has been shown, and kept when the number chosen has none,
    /// for the same reason.
    @State private var actionsHeight: CGFloat = 0
    /// The sheet's height when it was first laid out, which is `.medium`'s.
    @State private var mediumHeight: CGFloat?
    @State private var hasFollowedLink = false

    /// An original word opens a sheet only as tall as it needs, where that is less
    /// than half the page. A word with no entry is four lines, and on an iPad most
    /// entries leave half of a half-height sheet empty, over the verse the word was
    /// tapped in. A followed link brings the usual heights back for good.
    ///
    /// The first layout, at `.medium`, is what measures both, and it is over before
    /// the sheet comes up: it opens at its fitted height with no step on the way
    /// (MEASURED, iOS 27.3, iPad Pro 11-inch, from a screen recording).
    private var detents: Set<PresentationDetent> {
        let needed = wordPageHeight + actionsHeight
        guard word != nil, !hasFollowedLink, wordPageHeight > 0,
              let mediumHeight, needed < mediumHeight else {
            return [.medium, .large]
        }
        return [.height(needed), .large]
    }

    var body: some View {
        VStack(spacing: 0) {
            // An entry reached by a cross-link is another word's: the original
            // word leaves with the entry that was about it, and Back brings both
            // back. Left above it, its gloss and parsing would read as the other
            // word's.
            if let word, trail.isEmpty {
                wordPage(word)
            } else if let current {
                entryPage(current)
            }
            if let current, current.searchTerm != nil || current.lexiconEntry != nil {
                VStack(spacing: 0) {
                    Divider()
                    // One under the other where the text is too large for both.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 0) { actions(for: current) }
                        VStack(alignment: .leading, spacing: 0) { actions(for: current) }
                    }
                    .font(.subheadline)
                    // At the accessibility sizes the two took most of a half-height
                    // sheet, and the entry could not be seen above them.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .buttonStyle(.plain)
                    .foregroundStyle(StudyPalette.accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                    actionsHeight = $0
                }
            }
        }
        .presentationDetents(detents)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
            if mediumHeight == nil { mediumHeight = $0 }
        }
        .presentationDragIndicator(.visible)
        .presentationBackground(.regularMaterial)
        // A container, so its identifier is its own and not every child's: on
        // the bare stack it replaced `study.numbers`, `study.back` and
        // `study.find-all` on the controls inside it (MEASURED, iOS 27.2: the
        // segmented control, Back and Find All all reported `study.popup`).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("study.popup")
    }

    /// What can be done with an entry, at the foot of the sheet.
    @ViewBuilder
    private func actions(for entry: PSInfoPopupContent) -> some View {
        if let searchTerm = entry.searchTerm {
            action("StrongsSearchFindAll", systemImage: "magnifyingglass") {
                findAllOccurrences(searchTerm)
            }
            .accessibilityIdentifier("study.find-all")
        }
        if let lexiconEntry = entry.lexiconEntry {
            action("StudyOpenInDictionary", systemImage: "character.book.closed") {
                openInDictionary(lexiconEntry)
            }
            .accessibilityIdentifier("study.open-dictionary")
        }
    }

    private func action(_ title: LocalizedStringKey, systemImage: String,
                        perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Label(title, systemImage: systemImage)
                .padding(.horizontal, 20)
                .padding(.vertical, 13)
                .contentShape(.rect)
        }
    }

    /// An entry on its own: a Strong's number, a morph tag or a footnote tapped
    /// in the KJV's text, or an entry a cross-link led to.
    @ViewBuilder
    private func entryPage(_ entry: PSInfoPopupContent) -> some View {
        if entries.count > 1 {
            // Clear of the sheet's grabber, which 16 pt left 4 pt into the
            // segments' frame (MEASURED, iOS 27.2).
            numberPicker.padding(.top, 24)
        }
        if !trail.isEmpty {
            backBar
        }
        if entry.isStrongsEntry {
            StudyPopupHeader(title: entry.contextTitle, reference: entry.reference,
                             lemma: entry.lemma, transliteration: entry.transliteration,
                             isHebrew: entry.isHebrew)
        }
        EntryTextView(
            // Parsed ONCE, on the content object that owns the HTML; building it here
            // would re-run the scanner on every body evaluation.
            document: entry.entryDocument,
            openLink: follow,
            // A non-Strong's entry has no header to sit under, so it gets top padding.
            topInset: entry.isStrongsEntry ? 0 : 20,
            // The Strong's definition uses the system face; footnotes and morph
            // entries use the user's chosen font.
            usesSystemFace: entry.isStrongsEntry
        )
        // The entry changes identity when a cross-link is followed or another
        // number is chosen, which resets its scroll offset. Without this the new
        // definition opens scrolled to wherever the previous one sat.
        .id(entry.reference ?? "root-\(selected)-\(trail.count)")
    }

    /// An original word, then its entry, scrolling as one page. Two headers held
    /// above the text would leave it a few lines of a half-height sheet, and none
    /// of an iPhone's on its side.
    private func wordPage(_ word: TappedOriginalWord) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                OriginalWordHeader(tapped: word)
                if let content {
                    Divider()
                    if entries.count > 1 {
                        numberPicker.padding(.top, 14)
                    }
                    LexiconEntryHeader(content: content)
                    EntryBlocksView(document: content.entryDocument, openLink: follow,
                                    usesSystemFace: true)
                }
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                // Another width is an iPad window being resized.
                wordPageHeight = size.width == wordPageWidth
                    ? max(wordPageHeight, size.height) : size.height
                wordPageWidth = size.width
            }
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    /// One segment per number of the word tapped (`H853 | H1254`). Choosing
    /// one drops the trail: Back belongs to the entry it was followed from.
    private var numberPicker: some View {
        Picker("StrongsWordNumbersPicker", selection: Binding(
            get: { selected },
            set: { index in
                guard index != selected else { return }
                trail = []
                selected = index
            }
        )) {
            ForEach(entries.indices, id: \.self) { index in
                Text(entries[index].reference ?? "\(index + 1)").tag(index)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 20)
        .accessibilityIdentifier("study.numbers")
    }

    private var backBar: some View {
        HStack {
            Button {
                _ = trail.popLast()
            } label: {
                Label("RefSelectorBackButtonTitle", systemImage: "chevron.left")
                    .font(.subheadline.weight(.medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(StudyPalette.accent)
            .accessibilityIdentifier("study.back")
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
    }

    /// Follow a cross-link, or do nothing if its target is not in the store.
    ///
    /// "Find all occurrences" stays available on a followed entry only if it was
    /// available on the one the reader opened — that flag is Bible-only (the
    /// commentary has no Strong's index to search) and is a property of where the
    /// popup was raised from, not of the entry now showing.
    private func follow(_ link: EntryLink) {
        guard case .lexicon(let module, let key) = link,
              let next = PSInfoPopupContent.lexiconEntry(
                  module: module,
                  key: key,
                  // The Bible's entries offer the search, and a commentary's do
                  // not. An original word is the Bible's whether or not its own
                  // number is one the KJV tags.
                  allowsSearch: word != nil || content?.searchTerm != nil
              ) else {
            return
        }
        hasFollowedLink = true
        trail.append(next)
    }
}

/// The lemma header, of a popup and of the Dictionary's page. When the lexeme
/// parses, the WORD is the hero and the reference folds into the subtitle; when it
/// does not, the reference becomes the hero.
struct StudyPopupHeader: View {
    /// The lexicon it is from.
    let title: String?
    let reference: String?
    let lemma: String?
    let transliteration: String?
    /// A last line, on the Dictionary's page: how the word is said, or what a
    /// grammar code means. A popup's entry says so itself.
    var note: String?
    let isHebrew: Bool
    /// The sheet's, which clears its grabber.
    var topInset: CGFloat = 24

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            Capsule()
                .fill(StudyPalette.accent)
                .frame(width: 3)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text(hero)
                    .font(heroFont)
                    .foregroundStyle(.primary)
                if let transliteration {
                    Text(transliteration)
                        .font(.subheadline.italic())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let note {
                    Text(note)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.init(top: topInset, leading: 20, bottom: 16, trailing: 20))
        .overlay(alignment: .bottom) {
            Divider()
        }
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String? {
        guard lemma != nil, let reference else { return title }
        return [title, reference]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private var hero: String {
        lemma ?? reference ?? ""
    }

    /// The bundled script font at 40pt for a parsed lemma, scaled for Dynamic
    /// Type; the semibold title style, 28pt too, for the reference fallback. `Font.custom(…,
    /// relativeTo:)` falls back to the system font if the custom family is not
    /// registered.
    private var heroFont: Font {
        guard lemma != nil else {
            return .title.weight(.semibold)
        }
        let name = isHebrew
            ? AppConstants.hebrewStrongsFontName
            : AppConstants.greekStrongsFontName
        return .custom(name, size: 40, relativeTo: .largeTitle)
    }
}

/// The word a reader tapped, as it is written in the verse: its script, how it
/// is said, what it means there and how it is parsed.
///
/// Set like `StudyPopupHeader`, whose place it has at the top of the sheet. The
/// line above the word says where the word is from, and its entry is under a line
/// of its own (`LexiconEntryHeader`): the word here and the dictionary's form of
/// it are often spelled alike, and are not the same thing.
private struct OriginalWordHeader: View {
    let tapped: TappedOriginalWord

    private var word: InterlinearWord { tapped.word }

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            Capsule()
                .fill(StudyPalette.accent)
                .frame(width: 3)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(place)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                // The transliteration goes beside the word, or under a word that
                // leaves no room for it.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) { original }
                    VStack(alignment: .leading, spacing: 2) { original }
                }
                if !word.gloss.isEmpty {
                    Text(InterlinearText.gloss(of: word))
                        .font(.title3.weight(.medium))
                }
                if let parsing = word.parsing {
                    Text(parsing.description)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.init(top: 24, leading: 20, bottom: 16, trailing: 20))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel { _ in
            Text(verbatim: place)
            InterlinearSpokenWord(word: word, script: tapped.script)
            if let parsing = word.parsing {
                Text(verbatim: parsing.description)
            }
        }
        .accessibilityIdentifier("study.word")
    }

    @ViewBuilder
    private var original: some View {
        Text(word.original)
            .font(.custom(tapped.script == .hebrew
                              ? AppConstants.hebrewStrongsFontName
                              : AppConstants.greekStrongsFontName,
                          size: 40, relativeTo: .largeTitle))
            // A long Greek word is wider than the sheet, and would be broken in
            // two. `ViewThatFits` goes by its full size, so only a word alone on
            // its line is ever drawn smaller.
            .lineLimit(1)
            .minimumScaleFactor(0.3)
        if !word.transliteration.isEmpty {
            Text(word.transliteration)
                .font(.subheadline.italic())
                .foregroundStyle(.secondary)
        }
    }

    private var place: String {
        word.verse > 0
            ? String.localizedStringWithFormat(
                String(localized: "InterlinearWordInVerse"),
                "\(tapped.chapterRef):\(word.verse)"
            )
            : String.localizedStringWithFormat(
                String(localized: "InterlinearWordInTitle"), tapped.chapterRef
            )
    }
}

/// What stands between an original word and its entry: which lexicon the entry is
/// from, and its number. The entry's own first line is the dictionary form of the
/// word, so it is not set out here as `StudyPopupHeader` does: that would be the
/// lemma twice, straight after a word it is usually spelled like.
private struct LexiconEntryHeader: View {
    let content: PSInfoPopupContent

    var body: some View {
        Text([content.contextTitle, content.reference]
            .compactMap { $0 }.joined(separator: " · "))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.init(top: 14, leading: 20, bottom: 8, trailing: 20))
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("study.entry-title")
    }
}

/// The study accent, shared by the header rail and the entry's own links.
enum StudyPalette {
    static let accent = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.40, green: 0.77, blue: 0.79, alpha: 1)
                : UIColor(red: 0.04, green: 0.40, blue: 0.44, alpha: 1)
        }
    )
}

// MARK: - Bookmark editor

/// Add a bookmark for a verse: the reference (fixed), a description, and a
/// destination folder. Editing an existing bookmark is the Library's
/// rename/colour flow.
///
/// The folder picker is flat, listing every folder by its full path.
struct BookmarkEditorView: View {
    let draft: BookmarkDraft

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var folderPath: String?
    @State private var error: BookmarkMutationError?

    var body: some View {
        Form {
            Section("BookmarksAddBookmarkVerseTitle") {
                Text(draft.reference)
                    .accessibilityIdentifier("bookmark.reference")
            }
            Section("BookmarksAddBookmarkDescriptionTitle") {
                TextField(draft.reference, text: $name)
                    .accessibilityIdentifier("bookmark.description")
            }
            Section("BookmarksAddBookmarkFolderTitle") {
                Picker("BookmarksAddBookmarkFolderTitle", selection: $folderPath) {
                    Text("BookmarksTitle").tag(String?.none)
                    ForEach(BookmarkFolderPath.all(), id: \.path) { folder in
                        Text(folder.displayPath).tag(String?.some(folder.path))
                    }
                }
                .accessibilityIdentifier("bookmark.folder")
            }
        }
        .navigationTitle("VerseContextualMenuAddBookmark")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel(Text("Cancel"))
            }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    save()
                } label: {
                    Image(systemName: "checkmark")
                }
                .accessibilityLabel(Text("Save"))
                .accessibilityIdentifier("bookmark.save")
            }
        }
        .alert(
            error?.title ?? "LibraryUpdateFailedTitle",
            item: $error
        ) { _ in
            Button("Ok", role: .cancel) {}
        } message: { error in
            Text(error.message)
        }
    }

    /// Persists the bookmark and announces the change. An empty description falls
    /// back to the reference itself.
    ///
    /// **The `bookmarksChanged` post is deliberately UNCONDITIONAL.** It has two
    /// consumers: the reader's highlight re-render and `LibraryModel`, which
    /// refreshes `bookmarks` only off this notification (the Bookmarks section has
    /// no reload of its own). Gating it on the bookmark being in the current chapter
    /// would leave the Library listing a stale tree. `PSBookmarks.addBookmark` posts
    /// nothing itself.
    private func save() {
        let description = name.isEmpty ? draft.reference : name
        _ = PSBookmarks.addBookmark(
            withRef: draft.reference,
            name: description,
            folderString: folderPath
        )
        NotificationCenter.default.post(name: .bookmarksChanged, object: nil)
        dismiss()
    }
}

/// A folder in the bookmark tree, by its persisted path.
///
/// The separator is `AppConstants.folderSeparatorString` (`":::"`), the persisted
/// format `PSBookmarks.getBookmarkFolder(forFolderString:)` parses — so the value
/// handed to `addBookmark` is exact. `displayPath` swaps it for `/` for reading.
struct BookmarkFolderPath: Equatable {
    let path: String

    var displayPath: String {
        path.replacingOccurrences(
            of: AppConstants.folderSeparatorString,
            with: " / "
        )
    }

    /// Every folder in the tree, depth-first, as separator-joined paths.
    static func all(root: PSBookmarkFolder = PSBookmarks.default()) -> [BookmarkFolderPath] {
        var result: [BookmarkFolderPath] = []
        func walk(_ folder: PSBookmarkFolder, prefix: String?) {
            for case let child as PSBookmarkFolder in folder.children ?? [] {
                guard let name = child.name else { continue }
                let path = prefix.map {
                    "\($0)\(AppConstants.folderSeparatorString)\(name)"
                } ?? name
                result.append(BookmarkFolderPath(path: path))
                walk(child, prefix: path)
            }
        }
        walk(root, prefix: nil)
        return result
    }
}
