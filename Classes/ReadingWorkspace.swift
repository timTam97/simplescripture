//
//  ReadingWorkspace.swift
//  PocketSword
//
//  The reading workspace.
//
//  `ReadingWorkspaceModel` is the coordinator. It owns the two `ReaderPaneModel`s
//  (Bible and commentary), the chapter-load fan-out (`displayChapter`), study-popup
//  routing, and the verse-menu / bookmark-highlight state.
//  `ReadingModeSwitcher` in `SimpleScriptureApp.swift` renders whichever pane is active.
//
//  `ReaderPaneModel` is one reading surface: the chapter document, its
//  `ReaderChromeModel`, and the per-pane scroll/verse bookkeeping. Two exist for
//  the app's lifetime and both stay loaded, because `displayChapter` defers a
//  `refToShow` / `pendingRestore` into the pane it did not render.
//
//  Things that look odd and are deliberate:
//
//  * **The `refToShow` / `pendingRestore` deferral.** `displayChapter` renders the
//    polled pane immediately and hands the *other* pane a pending ref + restore
//    that it applies when it next becomes active. That is what lets a verse's
//    "commentary" action land on the right verse without rendering MHCC on every
//    Bible chapter change. `applyPendingWork()`'s branch order is load-bearing.
//    A deferral only ever waits on a HIDDEN pane: `mode`'s `didSet` drains a pane
//    as it appears, `displayChapter` drains the pane on screen at once when that
//    is not the one it polled, and a pane that renders drops its own.
//  * **Chapter paging restores no position in either direction** — do not
//    "restore" a verse position on `previousChapter`. It also starts the new
//    chapter on a NEW scroll view (`ReaderPaneModel.scrollSurface`) rather than
//    scrolling the old one to the top, which did not land reliably. The swap is
//    also what the page-turn slide animates (`ReaderPaneModel.pageTurn`), so the
//    scroll view being left stays on screen for the length of the slide — which
//    is why every scroll callback names the surface it came from. The pane a page
//    turn is DEFERRED into has its position keys reset when the turn is deferred,
//    not when it drains, and keeps the turn through any redisplay in between
//    (`ReaderPaneModel.deferRender`): until it has shown the new chapter its keys
//    describe the old one, and a relaunch or a redisplay restores from them.
//  * **`bibleScrollPosition` / `commentaryScrollPosition`** are raw `UserDefaults`
//    string keys with no `Defaults` constant, written as `"%d"` of a `CGFloat`.
//    They are persisted; `displayChapter`'s `.scroll` arm reads them back into an
//    `.offset(_:)` restore.
//  * Cross-object coordination is method calls. The few `NotificationCenter`
//    observers left exist only because something outside this file posts them.
//

import Foundation
import Observation
import SwiftUI

/// How much of the previous position a chapter load restores. Raw values are
/// not persisted.
enum RestorePositionType: Int {
    case scroll = 1
    case verse = 2
    case none = 3
}

/// Which pane a chapter load renders immediately; the other gets the deferral.
enum PollingType: Int {
    case bible = 1
    case commentary = 2
    case none = 3
}

/// `passagestudy` attribute names; must match the literals in `globals.h`.
private enum SWRender {
    static let attrType = "type"
    static let attrAction = "action"
    static let attrValue = "value"
    static let attrModule = "modulename"

    static let featureGreekDef = "GreekDef"
    static let featureHebrewDef = "HebrewDef"
}

// MARK: - Study popup

/// A study popup the reader wants shown: a Strong's entry, a morph tag, a
/// footnote, or a lexicon entry. Carried by a `sheet(item:)` binding.
///
/// A word linked in Underlined Words mode can carry several Strong's numbers
/// (`created` is H853 and H1254): its popup holds an entry for each, in the
/// order the markers stand, and the sheet offers them side by side. It opens on
/// the LAST, because where a word carries a particle and a word, the particle's
/// marker comes first (`created<0853><01254>`, `the way<3588><3598>`).
///
/// A word tapped in the interlinear mode brings the word itself as well, which
/// the sheet shows above its entries. It is the one popup that can have no
/// entry: a word such as `to him` has no number in the lexicons, and what there
/// is to say of it is the word.
struct StudyPopup: Identifiable, Equatable {
    let id = UUID()
    /// The original word tapped, nil for a popup opened from the KJV's text.
    let word: TappedOriginalWord?
    /// Empty only when there is a `word`.
    let entries: [PSInfoPopupContent]
    /// The entry the sheet opens on, 0 when there is none.
    let initial: Int

    /// The entry the sheet opens on, nil when there is none.
    var content: PSInfoPopupContent? {
        entries.isEmpty ? nil : entries[initial]
    }

    init(content: PSInfoPopupContent) {
        word = nil
        entries = [content]
        initial = 0
    }

    /// Opens on the last of `entries`, which must not be empty.
    init(entries: [PSInfoPopupContent]) {
        precondition(!entries.isEmpty, "a study popup with nothing in it")
        word = nil
        self.entries = entries
        initial = entries.count - 1
    }

    /// An original word and whatever entries it has, opening on the last.
    init(word: TappedOriginalWord, entries: [PSInfoPopupContent]) {
        self.word = word
        self.entries = entries
        initial = max(0, entries.count - 1)
    }

    static func == (lhs: StudyPopup, rhs: StudyPopup) -> Bool {
        lhs.id == rhs.id
    }
}

/// An original word as the study popup shows it: the word, and where it stands.
struct TappedOriginalWord: Equatable {
    let word: InterlinearWord
    let script: InterlinearChapter.Script
    /// The chapter it was tapped in, as the reader names it (`Genesis 1`).
    let chapterRef: String
}

/// The verse-menu action sheet's subject.
struct VerseMenuTarget: Identifiable, Equatable {
    var id: Int { verse }
    let verse: Int
    /// The book-and-chapter reference the verse belongs to, already munged
    /// through `+createRefString:` — what the bookmark editor persists.
    let chapterRef: String
}

/// A bookmark the user is adding from the verse menu.
struct BookmarkDraft: Identifiable, Equatable {
    let id = UUID()
    let chapterRef: String
    let verse: String

    var reference: String {
        "\(chapterRef):\(verse)"
    }

    static func == (lhs: BookmarkDraft, rhs: BookmarkDraft) -> Bool {
        lhs.id == rhs.id
    }
}

// MARK: - One reading pane

/// One geometry sample from the reading scroll view.
///
/// `offset` is `contentOffset.y + contentInsets.top` — the persisted value. The
/// two heights let the model tell three cases apart, which the launch restore
/// depends on:
///
///  * a scroll view that has **not been laid out yet** publishes all-zero
///    geometry. Its `offset` of 0 is the absence of an answer, not a position;
///    persisting it would overwrite `bibleScrollPosition` with 0 before the
///    restore runs, and every later launch would restore that 0.
///  * an offset restore that has **landed** reports the value that was asked for.
///  * an offset restore that **cannot** land — the chapter is shorter than the
///    saved offset, e.g. because the font grew — reports the largest offset the
///    geometry allows, `contentSize.height - containerSize.height` exactly.
struct ReaderScrollSample: Equatable {
    var offset: CGFloat
    var contentHeight: CGFloat
    var containerHeight: CGFloat

    /// The largest `offset` this geometry can reach.
    var maxOffset: CGFloat { max(0, contentHeight - containerHeight) }

    /// Whether this sample is an answer at all.
    var isLaidOut: Bool { contentHeight > 0 && containerHeight > 0 }
}

/// One reading surface: the chapter document, its chrome, and its scroll/verse
/// state. Two exist for the app's lifetime (Bible and commentary).
@MainActor
@Observable
final class ReaderPaneModel {
    let mode: ReadingMode
    @ObservationIgnored let chrome: ReaderChromeModel

    /// The rendered chapter. Only ever replaced WHOLESALE, which is what makes the
    /// paragraph cache below safe.
    var document = ChapterDocument() {
        didSet { paragraphs = document.paragraphs }
    }

    /// `document.verses` regrouped into flowing paragraphs — the prose layout's row
    /// set — derived once per document instead of once per body evaluation.
    ///
    /// `ChapterDocument.paragraphs` walks and reallocates every verse, so it must
    /// not be called from a view body (Psalm 119 is 176 verses). Cached here rather
    /// than on `ChapterDocument` so the value type keeps the synthesized
    /// conformances the parity tests use, and so it cannot go stale: the only way
    /// to change the rows is to assign `document`.
    private(set) var paragraphs: [ChapterParagraph] = []

    /// Where the scroll view is. `ScrollPosition` addresses a verse by IDENTITY,
    /// which is what lets the `versepos` pixel table and its rotation re-measure go.
    ///
    /// **SwiftUI writes to it as well.** A tap on the status bar scrolls the
    /// reader to the top with no scroll phase at all, and as it goes the row at
    /// the top is written back here, one id after another (MEASURED, iOS 27.2:
    /// 14, 12, 10 … 1 after a link to John 3:16; a landing writes back only
    /// the row it was asked for). So once an open verse landing has been asked
    /// of the scroll view, a position that no longer names its row — another
    /// row, an edge, an offset — is the reader leaving it. The pane writes
    /// nothing else while a landing is open: every scroll of its own but the
    /// landing's goes through `apply` or `scrollToChapterTop()`, which close
    /// it first.
    var scrollPosition = ScrollPosition(idType: Int.self) {
        didSet {
            if let landing = verseLanding, landing.isRequested,
               scrollPosition.viewID(type: Int.self) != landing.row {
                verseLanding = nil
            }
            // An offset restore names no row, so a row here is the reader leaving
            // it: the status bar's scroll (MEASURED, iOS 27.3: written in the same
            // millisecond as its first step), or `scrollToChapterTop()`.
            if scrollPosition.viewID(type: Int.self) != nil { restoredVerse = nil }
        }
    }

    /// Verse-per-line, read per-module. Drives the row unit in `ChapterTextView`
    /// (`rowLayout`); the document itself is layout-agnostic.
    var versePerLine = false

    /// The chapter's Hebrew or Greek words, shown under its verses. Nil with the
    /// Interlinear row off, on the commentary, and for a chapter that has none.
    ///
    /// Set by `render` beside `document`, never on it: the document is what the
    /// parity tests compare with the engine's own output.
    var interlinear: InterlinearChapter?
    /// Whether each original word shows its parsing under it: the Morph row,
    /// which does the same for the KJV's words.
    private(set) var showsInterlinearParsing = false
    /// Whether the glosses of Christ's words are red: the Red Letter row, which
    /// makes them so in the KJV line.
    private(set) var showsInterlinearRedLetters = false

    /// Pages of original words laid out, least recently asked for first: the one showing,
    /// one being turned away, and those of the chapters either side.
    @ObservationIgnored private var interlinearPages: [InterlinearPage] = []
    @ObservationIgnored private weak var shownInterlinearPage: InterlinearPage?
    @ObservationIgnored private var interlinearPreparation: Task<Void, Never>?
    /// The page the view last asked for a chapter on.
    @ObservationIgnored private var interlinearShape:
        (availableWidth: CGFloat, textScale: CGFloat, displayScale: CGFloat)?

    /// `chapter` laid out for the page the view has: the one made for it already, or a new
    /// one, whose verses are then measured in the background, from the verse the reader is
    /// at. The rows on screen do not wait for that and measure their own.
    func interlinearPage(of chapter: InterlinearChapter, availableWidth: CGFloat,
                         textScale: CGFloat, displayScale: CGFloat) -> InterlinearPage {
        interlinearShape = (availableWidth, textScale, displayScale)
        let page = interlinearPage(of: chapter, shape: (availableWidth, textScale, displayScale))
        if page !== shownInterlinearPage {
            shownInterlinearPage = page
            interlinearPreparation?.cancel()
            let verse = verseLanding?.verse ?? currentShownVerse
            interlinearPreparation = Task.detached(priority: .userInitiated) {
                page.prepare(from: verse)
            }
        }
        return page
    }

    /// Lays out the top of a chapter the reader may turn to.
    private func prepareInterlinearPage(of chapter: InterlinearChapter) {
        guard let interlinearShape else { return }
        let page = interlinearPage(of: chapter, shape: interlinearShape)
        Task.detached(priority: .utility) { page.prepare(from: 1, count: 12) }
    }

    private func interlinearPage(
        of chapter: InterlinearChapter,
        shape: (availableWidth: CGFloat, textScale: CGFloat, displayScale: CGFloat)
    ) -> InterlinearPage {
        let key = InterlinearPage.Key(
            chapter: chapter.name,
            metrics: InterlinearMetrics(style: textStyle, script: chapter.script,
                                        availableWidth: shape.availableWidth,
                                        textScale: shape.textScale,
                                        displayScale: shape.displayScale),
            showsParsing: showsInterlinearParsing,
            showsRedLetters: showsInterlinearRedLetters
        )
        let page = interlinearPages.first { $0.key == key } ?? InterlinearPage(chapter, key: key)
        interlinearPages.removeAll { $0 === page }
        interlinearPages.append(page)
        if interlinearPages.count > 4 { interlinearPages.removeFirst() }
        return page
    }

    /// What the reader's rows are. `ChapterTextView` keys its lazy stack on it.
    enum RowLayout: Hashable {
        /// Flowing paragraphs, keyed by their first verse.
        case paragraphs
        /// A row per verse.
        case verses
        /// A row per verse, each with its original words. Verse Per Line has no
        /// say here: words belong to the verse they stand under.
        case interlinear
    }

    var rowLayout: RowLayout {
        if interlinear != nil { return .interlinear }
        return versePerLine ? .verses : .paragraphs
    }

    /// Whether a verse is a row of its own, which is where a scroll to it and a
    /// size change can put it.
    private var hasRowPerVerse: Bool { rowLayout != .paragraphs }

    /// Resolved font/size/line-height for this render.
    var textStyle = ChapterTextRenderer.Style.current()

    /// The terms to highlight in the rendered text.
    ///
    /// Pushed into `textStyle` on assignment, so an existing render re-highlights
    /// without reloading the chapter. Clear it by assigning `[]`.
    ///
    /// A list because an "all words" / "any words" query matches on several, and
    /// the results list highlights each of them. Each term says how the query
    /// matched it (a whole word or phrase, or under Fuzzy a word's beginning),
    /// so the chapter marks what the row that opened it marked.
    var searchHighlightTerms: [SearchHighlightTerm] = [] {
        didSet {
            guard searchHighlightTerms != oldValue else { return }
            textStyle.highlightTerms = searchHighlightTerms
        }
    }

    /// The Strong's numbers to highlight: a Strong's search result's, in both of
    /// an H number's forms (`PSSearchQuery.strongsTokens`). Every word in the
    /// chapter that the number tags is marked, where it stands — the Psalm
    /// titles included — whether or not the numbers are shown.
    ///
    /// The other half of `searchHighlightTerms`, and ended with it
    /// (`ReadingWorkspaceModel.clearSearchHighlight`). Unlike the terms, the
    /// marks are not a style: where a number's words are depends on the
    /// chapter's word maps, so they are put on the document
    /// (`ChapterTextRenderer.annotatingStrongs`), here for the chapter showing and
    /// by `render` for every chapter drawn while they last. Clear it by
    /// assigning `[]`.
    var searchHighlightStrongs: [String] = [] {
        didSet {
            guard searchHighlightStrongs != oldValue else { return }
            // Not assigned when nothing changed (numbers taken off a chapter
            // that had no marks): an assignment rebuilds the paragraphs and
            // redraws every row.
            let annotated = annotatingStrongs(document)
            if annotated != document { document = annotated }
        }
    }

    /// `document` with its Strong's annotations: `searchHighlightStrongs`'
    /// words marked, and in Underlined Words or Invisible mode
    /// (`StrongsDisplay.linksWords`) every tagged word linked to its numbers.
    /// Both come off when they no longer apply.
    ///
    /// The store is read only to annotate: a chapter drawn with neither costs
    /// nothing here, and one with nothing on it is returned as it is. With
    /// both, the word maps and the tagged copy are read once.
    private func annotatingStrongs(_ document: ChapterDocument) -> ChapterDocument {
        guard let request = rendered else { return document }
        guard !searchHighlightStrongs.isEmpty || request.strongs.linksWords else {
            let isAnnotated = document.verses.contains {
                !$0.strongsMarks.isEmpty || !$0.strongsWords.isEmpty
                    || $0.headings.contains {
                        !$0.strongsMarks.isEmpty || !$0.strongsWords.isEmpty
                    }
            }
            guard isAnnotated else { return document }
            return ChapterTextRenderer.annotatingStrongs(
                highlighting: [], linkingWords: false,
                wordMaps: [:], taggedIn: document, in: document
            )
        }
        return PreparedChapter.annotating(document, for: request,
                                          highlighting: searchHighlightStrongs)
    }

    /// A chapter this pane should render the next time it appears, with the
    /// position to restore. Set by `displayChapter` for the pane it did NOT poll,
    /// through `deferRender(of:restore:)`; `selectReference` re-aims the restore
    /// of a chapter already owed the same way.
    @ObservationIgnored var refToShow: String?
    @ObservationIgnored var pendingRestore: PaneRestore?

    /// What a deferred (or immediate) render should restore: a verse, an offset, or
    /// nothing.
    enum PaneRestore: Equatable {
        case verse(Int)
        case offset(CGFloat)
        case none
        /// The top of a chapter the reader has PAGED to. Lands where `.none` does,
        /// but on a new scroll view rather than by scrolling the old one — see
        /// `scrollSurface` — and persists that position.
        case chapterStart
        /// The chapter summary a commentary opens with, for a pane that was
        /// resting on it when the same chapter was drawn again
        /// (`verseRestore(_:of:)`). `.verse(1)` is the record under it.
        case summary
    }

    /// The identity of this pane's scroll view: `ChapterTextView` keys its
    /// `ScrollView` on it, so bumping it replaces the scroll view outright.
    ///
    /// **Paging bumps it, because scrolling the old scroll view to the top of a new
    /// chapter does not land reliably.** The two chapters share row ids (verse
    /// numbers), and the old scroll view keeps the row it was anchored to and any
    /// momentum it had, so the scroll to the top races all of them. Measured on the
    /// simulator, paging straight after a flick left verse 1 in the wrong place in
    /// 7 chevron pages in 120 (resting too low, still drifting on the old momentum,
    /// or shifted sideways), and in 8 swipes in 32 from the foot of a chapter. A new
    /// scroll view has nothing to carry over: 0 in 152.
    ///
    /// Only paging takes this path. Every other restore keeps its scroll view, so a
    /// display toggle or a font change does not flash or lose its place.
    ///
    /// The scroll view being replaced does not go at once: it slides out
    /// (`pageTurn`), and until it has it is still live. `scrollOffsetChanged` and
    /// `topmostVerseChanged` take the surface reporting for that reason.
    private(set) var scrollSurface = 0

    /// A page turn for `ChapterTextView` to animate: the slide from the scroll
    /// surface being left to the new one.
    struct PageTurn: Equatable {
        /// How many times this pane has paged WHILE IT WAS SHOWING. The view
        /// animates when this changes, and only then.
        var count = 0
        /// Which way the last one went. Forward brings the new chapter in from the
        /// right; back, from the left.
        var forward = true
    }

    /// Separate from `scrollSurface` on purpose. The surface is also bumped when a
    /// DEFERRED page is drained — the reader paged the Bible and then switched to
    /// the commentary — and that pane is appearing, not turning a page: sliding it
    /// in would animate a chapter change the user made some time ago.
    private(set) var pageTurn = PageTurn()

    /// Called by the workspace for the pane a page turn is rendered into, before
    /// it renders.
    func notePageTurn(forward: Bool) {
        pageTurn = PageTurn(count: pageTurn.count + 1, forward: forward)
    }

    @ObservationIgnored private(set) var currentShownVerse = 1
    /// Whether the pane is at the chapter summary a commentary opens with
    /// (`summaryRow`), and not at the record for verse 1 under it.
    ///
    /// `currentShownVerse` is 1 on both, and so is the position key: a verse names
    /// the record, because that is where the reference picker, a link and "View
    /// in Commentary" open. So a rotation or another text size at the top of a
    /// chapter went past the summary to the record. MEASURED (iOS 27.3, MHCC
    /// Genesis 1, 18 pt): 497 pt of it scrolled off.
    ///
    /// Set by the view's own report and by whatever puts the pane at the top of
    /// the chapter; cleared by whatever names a verse. It says nothing where
    /// `summaryRow` is nil, which is every Bible chapter, and it is not
    /// persisted: "0" / "1" are the top of the chapter in the keys as they are.
    @ObservationIgnored private var restsOnSummary = true
    @ObservationIgnored private var verseToShow = 0
    /// Suppresses the transient scroll callbacks a size change produces, so a
    /// mid-transition offset is not mistaken for the user scrolling.
    @ObservationIgnored private var isRestoringAfterTransition = false
    /// Which size change the suppression above belongs to. `restoreAfterSizeChange`
    /// clears the flag from a deferred hop, and only if no newer transition has
    /// started — so two rotations in quick succession cannot have the first one's
    /// hop re-enable persisting while the second is still settling.
    @ObservationIgnored private var sizeChangeGeneration = 0
    /// The last scroll offset seen, clamped at 0 (see `scrollOffsetChanged`).
    @ObservationIgnored private var lastScrollOffset: CGFloat = 0
    /// An offset restore that has been requested but not yet observed to have landed.
    /// Three things read it, and each is load-bearing: `scrollOffsetChanged` (do not
    /// persist a position from before the restore lands), `restoreAfterSizeChange`
    /// (do not re-anchor on a verse while an offset restore is still in flight) and
    /// `topmostVerseChanged` (the row at the top before it lands has not measured
    /// where it lands — see `shownVerseIsMeasured`).
    ///
    /// Its verse counterpart is `verseLanding`. At most one of the two is set.
    @ObservationIgnored private var outstandingOffsetRestore: CGFloat?
    /// A verse scroll that has been asked for, and that nothing has moved the
    /// reader away from since: no finger on the reader, no newer restore, no
    /// scroll of the system's own (`systemScrollBegan`, and another row written
    /// back into `scrollPosition`). The row is what a size change re-issues
    /// while it is open, and the first report of the new chapter's rows asks
    /// for it again (`scrollOffsetChanged`).
    ///
    /// **Kept open past the landing, because no report says the landing is
    /// over.** A lazy stack lands a row in steps, as it measures what it
    /// scrolls past (MEASURED, iOS 27.2: John 3:16 first stood 71 pt past the
    /// bar's foot and then at it, a millisecond apart; the commentary's
    /// Genesis 1:1, 182 pt past and then at it, 3 ms apart), and every launch
    /// has the bars settling after a link parked during it. Until the reader
    /// moves it, the verse a link named is where the reader is.
    ///
    /// Opened by `apply(.verse)` and `apply(.summary)`, and with the original
    /// words shown by a width change. In the other layouts the width change's
    /// re-anchor on the topmost verse opens none, so a height change after it
    /// keeps its offset.
    @ObservationIgnored private var verseLanding: VerseLanding?
    private struct VerseLanding {
        let verse: Int
        /// The row that shows `verse` (`restingRow`), which is not always its own:
        /// a paragraph's in prose, the title's for verse 1, the summary's for a
        /// commentary that was at it.
        let row: Int
        /// The `restoreGeneration` of the restore that opened it.
        let generation: Int
        /// The content height the scroll view last reported when the scroll was
        /// asked for, nil on a chapter it has not reported on. A report of any
        /// other height has laid out rows the request may not have seen.
        var contentHeightAtRequest: CGFloat?
        /// Whether the row has been handed to the scroll view. Until then the
        /// position holds what was there before, which says nothing about the
        /// landing (`scrollPosition`).
        var isRequested = false
        /// When the landing last gave the scroll view cause to move: its row
        /// asked for, or the rows laid out at another height, after which a lazy
        /// stack goes looking for the row by itself. `landingSettleTime` runs
        /// from it.
        var stirredAt: ContinuousClock.Instant = .now
    }
    /// How long after `stirredAt` a landing can still be moving the scroll view.
    /// MEASURED (iOS 27.3): at launches, links and display toggles its last step
    /// came within a quarter of a second. A restored offset's row is checked for
    /// as long after it has landed (`checkRestoredRow`).
    static let landingSettleTime: Duration = .seconds(1)
    /// Whether `settleLandingAfterReports` has a hop on its way.
    @ObservationIgnored private var isLandingSettleQueued = false
    /// Which restore a deferred scroll belongs to. `apply` bumps it, and every
    /// hop it queues — and the size hook's — scrolls only if no newer restore
    /// has been applied by the time it runs.
    ///
    /// A hop is one main-queue turn later, not one SwiftUI update, and turns
    /// queue up behind a busy main thread: a `sword://` link parked at launch
    /// queued the launch's offset restore, the link's verse scroll and the size
    /// hook's re-anchor, and ran all three 190 ms later, in that order, after
    /// the reader had been laid out (MEASURED, iOS 27.2). The last one won. A
    /// restore that asks nothing of the scroll view (an offset it is already
    /// at, the top of a chapter on a new scroll view) left an older one's
    /// scroll to run after it.
    @ObservationIgnored private var restoreGeneration = 0
    /// The scroll view's last laid-out report about the chapter it is showing.
    /// EVERY one: those a size change suppresses and those inside the two-point
    /// dead zone as well, which `lastScrollOffset` leaves out. nil until this
    /// scroll view has reported on this chapter. `scroll(toOffset:)` reads it.
    @ObservationIgnored private var reportedSample: ReaderScrollSample?
    /// The chapter `document` holds, which is how a report is told from one
    /// about the chapter before it.
    @ObservationIgnored private var renderedRef: String?
    /// What the chapter showing was asked for with. Nil before the first.
    @ObservationIgnored private var rendered: PreparedChapter.Request?
    @ObservationIgnored let preparedChapters = PreparedChapters()
    /// Internal so a test can await it.
    @ObservationIgnored private(set) var neighbourPreparation: Task<Void, Never>?
    /// The verse the position keys pair with an offset restore, used for what
    /// `scrollOffsetChanged` persists until the view reports the topmost verse
    /// itself.
    ///
    /// An offset names no verse, and `currentShownVerse` is whatever the pane
    /// last knew — 1 on a pane that has shown nothing, which is every launch. The
    /// first scroll persisted after the restore landed (the rows settling a few
    /// points is enough) wrote that 1 over the saved verse and retitled to `…:1`
    /// with the reader correctly mid-chapter, until a DIFFERENT row reached the
    /// top. A display toggle or a font change in that window jumped to verse 1.
    ///
    /// **Kept apart from `currentShownVerse`, not written into it.** The row at
    /// the top BEFORE the scroll lands reports verse 1, and `topmostVerseChanged`
    /// drops it only because that is what the pane already believes. Seeded with
    /// the saved verse, it would take that report for a move and persist verse 1.
    ///
    /// Ended by any persist, by any newer restore, and by the view's first report
    /// that counts as a measurement (`topmostVerseChanged`) — whether that report
    /// changes the verse or confirms it.
    @ObservationIgnored private var offsetRestoreVerse: Int?
    /// The verse saved with an offset restore, kept until the restore is over: the
    /// offset has to come to rest in that verse's row (`checkRestoredRow`).
    ///
    /// Not `offsetRestoreVerse`, which the view's first report ends. This one is
    /// there to be compared with what the view reports. Anything else that moves
    /// the reader ends it, and so does `landingSettleTime` from the landing.
    @ObservationIgnored private var restoredVerse: RestoredVerse?
    private struct RestoredVerse {
        let verse: Int
        /// The row the view has reported at the top since. nil until it has.
        ///
        /// Not `currentShownVerse`: a new pane believes verse 1, and a report that
        /// says so tells it nothing (`shownVerseIsMeasured`).
        var shownRow: Int?
        /// When the scroll view reported the offset. nil until it has.
        var landedAt: ContinuousClock.Instant?
        /// Whether the offset has been asked for a second time.
        var isAskedAgain = false
    }
    /// Whether `checkRestoredRow` has a hop on its way.
    @ObservationIgnored private var isRowCheckQueued = false
    /// Whether `currentShownVerse` says where the scroll view IS: the view
    /// reported it as the row at the top, or a restore that names a verse (or the
    /// top of the chapter) sent the scroll view there.
    ///
    /// False after an offset restore that MOVES the scroll view, which names no
    /// verse: `currentShownVerse` is then whatever the pane believed before it —
    /// 1 on a pane that has shown nothing, which is every launch — until the
    /// view reports. An offset the scroll view is already at keeps it (a
    /// bookmark change — see `apply`).
    /// `restoreAfterSizeChange` reads it. A width change re-anchors on a measured
    /// verse; on a leftover one it would drag a reader restored mid-chapter back
    /// to verse 1.
    ///
    /// **A different question from `offsetRestoreVerse`.** That is the verse the
    /// KEYS hold, carried so that a scroll does not save a leftover over it. It
    /// says what to persist, not where the scroll view is — nothing has checked
    /// it against the rows — so the scroll that writes it into
    /// `currentShownVerse` (`scrollOffsetChanged`) leaves this false.
    @ObservationIgnored private var shownVerseIsMeasured = true

    @ObservationIgnored weak var workspace: ReadingWorkspaceModel?

    init(mode: ReadingMode) {
        self.mode = mode
        self.chrome = ReaderChromeModel()
        chrome.isBibleTab = (mode == .bible)
    }

    // MARK: Chapter text

    /// The pref keys this pane reads and writes. The Bible pane and the
    /// commentary pane keep entirely separate verse/scroll positions, which is
    /// what lets one land on John 3:20 while the other sits at John 3:1.
    private var versePositionKey: String {
        mode == .bible
            ? Defaults.bibleVersePosition
            : Defaults.commentaryVersePosition
    }

    /// The raw scroll-offset key. Deliberately a literal: `"bibleScrollPosition"`
    /// / `"commentaryScrollPosition"` never had a `Defaults` constant, and both
    /// are persisted, so the strings are load-bearing.
    private var scrollPositionKey: String {
        mode == .bible ? "bibleScrollPosition" : "commentaryScrollPosition"
    }

    /// Renders `ref` into this pane now and applies `restore`. Bookmark highlight
    /// colours, verse anchors and link targets are all in the document value.
    func render(ref: String?, restore: PaneRestore) {
        // What the scroll view last reported was about the chapter it had.
        if ref != renderedRef {
            reportedSample = nil
            renderedRef = ref
        }
        guard let ref else {
            rendered = nil
            interlinear = nil
            document = ChapterDocument()
            return
        }
        // A nil primary is RESOLVED here via `reloadLast*` (which falls back to the
        // bundled module), then `newPrimary*` is posted so the display-toggle rows are
        // rebuilt. Only if it is still nil does the pane show "no content".
        //
        // Safe to post from here only because the sole `.newPrimary*` handler,
        // `refreshForModuleChange()`, never calls `render` / `displayChapter`. If a
        // future observer does, this becomes a render loop. Note `reloadLast*` may
        // write the last-module default on its fallback path.
        var resolved = moduleName
        if resolved == nil {
            let controller = PSModuleController.default()
            switch mode {
            case .bible: controller?.reloadLastBible()
            case .commentary: controller?.reloadLastCommentary()
            }
            resolved = moduleName
            if resolved != nil {
                NotificationCenter.default.post(
                    name: mode == .bible ? .newPrimaryBible : .newPrimaryCommentary,
                    object: nil
                )
            }
        }
        guard let module = resolved else {
            var empty = ChapterDocument()
            empty.emptyMessage = NSLocalizedString(
                "NoModulesInstalled",
                comment: "Shown in the reader when no module could be resolved."
            )
            interlinear = nil
            document = empty
            return
        }
        // `lastRef` is persisted HERE: `getCurrentBibleRef()` and the chrome title
        // read it, and relaunch restores from it. Written before the document is built
        // because `PSBookmarks.getBookmarksForCurrentRef()` reads it for the highlight
        // lookup.
        UserDefaults.standard.set(
            PSModuleController.createRefString(ref),
            forKey: Defaults.lastRef
        )
        versePerLine = UserDefaults.standard.psBool(
            Defaults.vplPreference, forModule: module
        )
        let request = PreparedChapter.Request(
            module: module,
            ref: PSModuleController.createRefString(ref),
            mode: mode,
            options: PSContentReader.shared.options(forModule: module),
            strongs: StrongsDisplay.current(forModule: module),
            showsOriginal: UserDefaults.standard.psBool(
                Defaults.interlinearPreference, forModule: module
            )
        )
        rendered = request
        let chapter = preparedChapters.chapter(request)
        interlinear = chapter.interlinear
        showsInterlinearParsing = UserDefaults.standard.psBool(
            Defaults.morphPreference, forModule: module
        )
        showsInterlinearRedLetters = request.options.redLetter
        // Re-resolve font/size, but carry the search highlight across — rebuilding
        // the style from defaults alone would silently drop it.
        var style = ChapterTextRenderer.Style.current()
        style.highlightTerms = searchHighlightTerms
        textStyle = style
        // What is the reader's and not the chapter's goes on here: the bookmarks' colours,
        // and a search result's marks, made again for the runs of this chapter: a display
        // toggle (the numbers shown, say) moves every word's place.
        var shown = chapter.document
        let colours = PSContentReader.shared.highlightColours(
            ref: ref, kind: mode == .bible ? .bible : .commentary
        )
        if !colours.isEmpty {
            for index in shown.verses.indices {
                shown.verses[index].highlightColour = colours[String(shown.verses[index].number)]
            }
        }
        document = searchHighlightStrongs.isEmpty ? shown : annotatingStrongs(shown)
        apply(restore)
    }

    /// How long a chapter has been showing when the ones either side of it are prepared:
    /// past the slide that brought it, and past a reader turning several pages on end.
    static let neighbourDelay: Duration = .milliseconds(600)

    /// Prepares the next chapter and the one before in the background, the way the reader
    /// last turned first, so that a page turn has nothing to build.
    ///
    /// Nothing is drawn, and nothing is saved: this is not `render`.
    func prepareNeighbours() {
        neighbourPreparation?.cancel()
        guard let rendered, let resolver = PSBookOSISResolver.shared,
              let (book, chapter) = resolver.resolve(ref: rendered.ref) else { return }
        let next = resolver.nextChapter(book: book, chapter: chapter)
        let previous = resolver.previousChapter(book: book, chapter: chapter)
        let forward = pageTurn.count == 0 || pageTurn.forward
        let requests = (forward ? [next, previous] : [previous, next]).compactMap { $0 }.map {
            PreparedChapter.Request(
                module: rendered.module,
                ref: PSModuleController.createRefString(resolver.displayRef($0)),
                mode: rendered.mode, options: rendered.options, strongs: rendered.strongs,
                showsOriginal: rendered.showsOriginal
            )
        }
        neighbourPreparation = Task { [weak self] in
            try? await Task.sleep(for: Self.neighbourDelay)
            for request in requests {
                guard !Task.isCancelled, let self else { return }
                let ready = self.preparedChapters.ready(request)
                let chapter = if let ready { ready } else {
                    await Task.detached(priority: .utility) { PreparedChapter(request) }.value
                }
                guard !Task.isCancelled else { return }
                self.preparedChapters.keep(chapter, for: request)
                // Ready or not: the text size may have changed since.
                if let interlinear = chapter.interlinear {
                    self.prepareInterlinearPage(of: interlinear)
                }
            }
        }
    }

    /// Move the scroll view, by identity or by offset.
    ///
    /// In prose mode a verse may sit inside a paragraph whose row id is an earlier
    /// verse, so the target is resolved to the enclosing row — otherwise
    /// `scrollTo(id:)` would silently do nothing for most verses.
    ///
    /// **The scroll is applied one update after the document assignment, and that
    /// is load-bearing.** In the same update the target resolves against the row
    /// set being replaced, so the request is dropped and the old content offset is
    /// kept against new row heights (e.g. flipping Verse Per Line at Gen 1:1 landed
    /// on verse 6). Affects font changes and every display toggle.
    ///
    /// **"One update after" is a main-queue turn, and a turn is not an update.**
    /// It can run before SwiftUI has laid out the new rows, or long after —
    /// behind a busy main thread, with other scrolls queued ahead of it and
    /// behind it. So a hop scrolls only for the restore that queued it
    /// (`restoreGeneration`), and a verse scroll stays open (`verseLanding`):
    /// asked for again once the new rows have reported, and re-issued by a
    /// size change, until the reader moves.
    private func apply(_ restore: PaneRestore) {
        // It belongs to the offset restore that set it. Any newer instruction
        // ends it, another offset included, which sets its own below.
        offsetRestoreVerse = nil
        restoredVerse = nil
        dropUnsavedPosition()
        // So does it end the hops of every restore before it, and a verse
        // landing still open, which `.verse` opens again below.
        restoreGeneration &+= 1
        let generation = restoreGeneration
        let openLanding = verseLanding
        verseLanding = nil
        switch restore {
        case .verse, .summary:
            // The summary is verse 1 to everything but the row (`restingRow`).
            var verse = 1
            if case .verse(let named) = restore { verse = named }
            guard verse > 0 else { return }
            restsOnSummary = restore == .summary
            // A newer instruction supersedes an offset restore that has not landed.
            outstandingOffsetRestore = nil
            // Until the target lands, the previous chapter/position's offset is not
            // evidence for this restore. A size change in that window must reissue the
            // verse target rather than replaying stale pixels.
            lastScrollOffset = 0
            currentShownVerse = verse
            shownVerseIsMeasured = true
            verseToShow = 0
            let target = restingRow
            // The chapter's first row is the one landing nothing may report. It
            // rests at offset 0, which `lastScrollOffset` was just reset to, so
            // `scrollOffsetChanged` sees no move — and when the verse asked for is
            // the one at its top, `topmostVerseChanged` sees no change either. The
            // keys then kept the position the reader had just LEFT, and a display
            // toggle, a bookmark or a relaunch went back there. So it is persisted
            // here, as `.chapterStart` persists its own. (`document.verses.first`
            // is the first row in either layout: that row with a row per verse,
            // the first paragraph's id in prose. With Headings on it is the title
            // row, which is where verse 1 lands — see `rowID(containing:)`. With a
            // row per verse that row reports itself as verse 0, which is verse 1
            // to this pane; alone in a paragraph it reports nothing.)
            //
            // Only the first row. Any row below it lands past the threshold and is
            // persisted when it does; writing offset 0 for one of those would be
            // wrong until then, and for good if the re-render never moves the view.
            if target == document.verses.first?.number {
                persistPosition(verse: verse, scrollOffset: 0)
            }
            // `render` has dropped the report about the chapter before this one,
            // so a new chapter's first report is of another height.
            verseLanding = VerseLanding(
                verse: verse,
                row: target,
                generation: generation,
                contentHeightAtRequest: reportedSample?.contentHeight
            )
            Task { @MainActor [weak self] in
                guard let self, self.restoreGeneration == generation else { return }
                self.requestLandingRow()
            }
        case .offset(let offset):
            // The verse this offset was saved with — see `offsetRestoreVerse`.
            // The clamp is `persistPosition`'s.
            let savedVerse = UserDefaults.standard
                .string(forKey: versePositionKey)
                .map { max(1, ($0 as NSString).integerValue) }
            guard offset > 0 else {
                outstandingOffsetRestore = nil
                // Every way to the top of a chapter saves "0" with "1". A later
                // verse beside "0" was picked while this pane was hidden, and the
                // app was left before the pane had shown it.
                if let savedVerse, savedVerse > 1, isInChapter(savedVerse) {
                    apply(.verse(savedVerse))
                }
                return
            }
            // A redisplay IN PLACE: the offset the scroll view is already at, under
            // a verse the view measured there. A bookmark change is the producer.
            // It redraws the chapter at the pane's own saved offset, and that key
            // is `"%d"` of `lastScrollOffset`, so the two agree to within a point.
            //
            // Nothing moves, so there is nothing to land and no verse to forget:
            // the row at the top stays the row at the top, and a row reports only
            // when it BECOMES the topmost one. Taken for a restore, the pane gave
            // up a verse nothing would measure again until the reader scrolled a
            // row past it, and armed a landing a scroll view that does not move
            // never publishes. A rotation in between replayed the old width's
            // offset: add a bookmark at Genesis 1:20, turn the phone, and the
            // reader was pinned past the end of the chapter.
            //
            // Asked of what the pane itself knows, and nothing else. Wherever it
            // cannot vouch for both — a launch, a verse scroll whose landing has
            // not been reported, a rotation's — the offset is the restore it
            // always was.
            let redisplaysInPlace = shownVerseIsMeasured
                && abs(lastScrollOffset - offset) <= Self.scrollThreshold
            // With a row per verse, a relaunch goes to the saved VERSE. An offset
            // counts the rows above it that the lazy stack has not laid out at an
            // estimated height, and which rows those are differs from one launch to
            // the next. MEASURED (iOS 27.3): with the original words shown, rows of
            // 200 pt to over 700, Psalms 119:105 opened on verse 151 and Numbers
            // 7:84 on 35; without them, at 20 pt, Matthew 26:57 on 66 and Numbers
            // 7:84 on 72. The row itself is landed on exactly. What is given up is
            // how far into the verse the reader was.
            if !redisplaysInPlace, let savedVerse, restoresByVerse(savedVerse) {
                apply(.verse(savedVerse))
                return
            }
            lastScrollOffset = offset
            if !redisplaysInPlace {
                // An offset names no verse — see `shownVerseIsMeasured`.
                shownVerseIsMeasured = false
                // Recorded BEFORE the hop: the scroll view publishes geometry (and
                // `scrollOffsetChanged` would persist it) before the hop runs.
                outstandingOffsetRestore = offset
                offsetRestoreVerse = savedVerse
                if let savedVerse, isInChapter(savedVerse) {
                    restoredVerse = RestoredVerse(verse: savedVerse)
                }
            } else if interlinear != nil, let openLanding, openLanding.isRequested,
                      reportedSample != nil {
                // Nothing moves, so a verse landing nobody has moved the reader
                // from is still where they are, and with the original words shown
                // its row has to be asked for whenever the rows are measured again
                // (`scrollOffsetChanged`). A bookmark added to the verse a link
                // opened must not leave it without that.
                verseLanding = VerseLanding(
                    verse: openLanding.verse,
                    row: openLanding.row,
                    generation: generation,
                    contentHeightAtRequest: openLanding.contentHeightAtRequest,
                    isRequested: true
                )
            }
            // Asked for either way. In place it is where the view already is, and
            // `scroll(toOffset:)` then issues nothing.
            Task { @MainActor [weak self] in
                guard let self, self.restoreGeneration == generation else { return }
                self.scroll(toOffset: offset)
            }
        case .none:
            // A chapter change lands at the top, which is what
            // `RestoreNoPosition` meant.
            outstandingOffsetRestore = nil
            lastScrollOffset = 0
            currentShownVerse = 1
            shownVerseIsMeasured = true
            restsOnSummary = true
            Task { @MainActor [weak self] in
                guard let self, self.restoreGeneration == generation else { return }
                self.scrollPosition.scrollTo(edge: .top)
            }
        case .chapterStart:
            // A new scroll view (see `scrollSurface`), and a new position to go with
            // it: the old one names a row of the chapter being left, and the chapter
            // arriving has a row with the same id.
            outstandingOffsetRestore = nil
            lastScrollOffset = 0
            // A verse scroll armed before the page turn is spent by it. A `.verse`
            // load arms one on both panes, and a deferred pane that keeps its page
            // turn through that load (`deferRender`) drains here rather than through
            // `.verse`, which is what would have cleared it. Left armed, it scrolls
            // the pane to that verse the next time it appears with nothing owed.
            verseToShow = 0
            scrollPosition = ScrollPosition(idType: Int.self)
            scrollSurface += 1
            reportedSample = nil
            // The old scroll view may have been moving, and is not listened to again.
            isScrollViewMoving = false
            // Persisted HERE because nothing else will. A scroll view that starts at
            // the top publishes no offset change and no new topmost verse, so the keys
            // would keep the position in the chapter being left — and `setToPreviousChapter`
            // has just written the destination's LAST verse into the verse key. A
            // relaunch (`.scroll`) or a display toggle (`.verse`) would land there.
            // (A DEFERRED page turn has had the same two keys written already, by
            // `deferRender`; this also retitles.)
            persistPosition(verse: 1, scrollOffset: 0)
            shownVerseIsMeasured = true
            restsOnSummary = true
        }
    }

    /// Whether an offset restore goes to the row of the verse saved with it.
    ///
    /// Not a commentary's: its rows run to over 6,000 pt, so the place within one
    /// matters (`checkRestoredRow`). Not to verse 1 in the plain rows: with
    /// at most a title above it the offset is exact there, and the verse's row
    /// would put the reader back at the top of the chapter.
    private func restoresByVerse(_ verse: Int) -> Bool {
        if interlinear != nil { return true }
        return mode == .bible && hasRowPerVerse && verse > 1 && isInChapter(verse)
    }

    /// Whether the chapter has the verse saved with an offset. One it has not
    /// says nothing about where the reader was, and the offset stands. A
    /// commentary's record covers verses that have no row of their own.
    private func isInChapter(_ verse: Int) -> Bool {
        mode == .commentary || document.verses.contains { $0.number == verse }
    }

    /// Hands this pane `ref` to render the next time it appears, restoring
    /// `restore` — unless what the pane already owes says more about where it
    /// should open than `restore` does.
    ///
    /// **`restore` is built from this pane's position keys, and those describe
    /// the chapter the pane last SHOWED.** A pane that owes a render is about to
    /// show a different one, so:
    ///
    ///  * **A page turn settles the keys here, at defer time.** The pane itself
    ///    writes verse 1 / offset 0 only when it drains (`apply(.chapterStart)`).
    ///    Until then a relaunch restores the old chapter's offset in the new one,
    ///    and every other load rebuilds this deferral from the old chapter's verse
    ///    — paging BACK guarantees a wrong one, because `setToPreviousChapter`
    ///    writes the destination's last verse into the commentary's key.
    ///  * **An owed page turn outlasts a redisplay.** With the keys settled, a
    ///    display toggle or a font change arrives as `.verse(1)` and a bookmark
    ///    change as `.offset(0)`. Neither is a chapter start: `.offset(0)` does not
    ///    scroll at all, so the pane would show the new chapter wherever its
    ///    scroll view was left in the old one.
    ///  * **A verse past the first wins**, over an owed page turn too. That is
    ///    somebody naming a verse: the reference picker, or a `sword://` route —
    ///    which writes the BIBLE's verse key for a commentary destination as
    ///    well. Draining `.chapterStart` instead would persist verse 1 over it.
    ///  * **An offset, or no saved position at all, never replaces an owed verse
    ///    or chapter start.** A bookmark added after picking John 3:16 would
    ///    otherwise open the commentary's John 3 at the offset it was left at in
    ///    whatever chapter it last showed.
    ///  * **The summary is a place in the chapter the pane is showing**, so it
    ///    gives way to an owed page turn, which is into another, and to any verse
    ///    named after it, verse 1 included: the reference picker's verse 1 is the
    ///    record. A verse also ends `restsOnSummary`, or the next redisplay would
    ///    owe the summary again in its place.
    func deferRender(of ref: String?, restore: PaneRestore) {
        // Only a restore owed WITH a render counts. One on its own is
        // `showInCommentary`'s, and is consumed by the switch that follows it.
        let owed = refToShow == nil ? nil : pendingRestore
        refToShow = ref
        // The chapter it names is being left.
        verseLanding = nil
        restoredVerse = nil
        dropUnsavedPosition()
        switch restore {
        case .chapterStart:
            pendingRestore = .chapterStart
            // The bytes `persistPosition(verse: 1, scrollOffset: 0)` writes, without
            // the rest of it: `currentShownVerse` still belongs to the scroll view
            // this pane is holding, and `displayChapter` titles both panes itself.
            let defaults = UserDefaults.standard
            defaults.set("0", forKey: scrollPositionKey)
            defaults.set("1", forKey: versePositionKey)
        case .verse(let verse) where verse > 1:
            restsOnSummary = false
            pendingRestore = restore
        case .verse:
            restsOnSummary = false
            pendingRestore = owed == .chapterStart ? .chapterStart : restore
        case .summary:
            pendingRestore = owed == .chapterStart ? .chapterStart : restore
        case .offset, .none:
            if case .offset? = owed {
                pendingRestore = restore
            } else {
                pendingRestore = owed ?? restore
            }
        }
    }

    /// Applies deferred work: when the pane becomes active, and straight away if
    /// it is handed some while it already is (see `displayChapter`).
    ///
    /// The order is load-bearing: a pending ref wins over a pending restore, which
    /// wins over a pending verse scroll. Collapsing these into "do whatever is set"
    /// would re-render a chapter that was only meant to scroll.
    ///
    /// **The first two branches disarm the third.** A `.verse` load arms
    /// `verseToShow` on both panes, and anything this pane is owed was handed to
    /// it by that load or by a later one, so draining it supersedes the armed
    /// verse. `.verse` and `.chapterStart` spend it themselves; an offset does
    /// not, and one drained over it left it armed for the pane's NEXT appearance
    /// with nothing owed — a Bible ⇄ commentary round trip, nothing navigated —
    /// which scrolled to a verse from an earlier chapter and persisted it over
    /// the reader's place.
    func applyPendingWork() {
        if let ref = refToShow {
            verseToShow = 0
            render(ref: ref, restore: pendingRestore ?? .none)
            refToShow = nil
            pendingRestore = nil
        } else if let restore = pendingRestore {
            verseToShow = 0
            apply(restore)
            pendingRestore = nil
        } else if verseToShow > 0 {
            scrollToVerse(verseToShow)
        }
    }

    // MARK: Offset scrolls

    /// Sends the scroll view to `offset`, unless it has said it is there already.
    /// Called from the hop a scroll is deferred to.
    ///
    /// **An offset handed to `ScrollPosition` stays in it after the scroll view
    /// has gone there, and SwiftUI applies it again whenever the content or the
    /// container size changes — as a raw content offset.** `scrollTo(y:)` lands
    /// inset-relative: 1099 rests at content offset (-16, 983) under a 116 pt
    /// top inset and the 16 pt gutter. Applied again it is (0, 1099): the chapter
    /// one top inset further on and flush against the left screen edge, and the
    /// pane saved that as the reader's position. MEASURED (iOS 27.2): the lazy
    /// stack re-measures its rows when the app goes to the background and on
    /// the first accessibility read of the reader, so a position restored at
    /// launch moved the first time the app was left, 3 launches in 3, and on by
    /// another inset at every launch after it (1099, 1215, 1331, 1447). The same
    /// after a bookmark was added, in the commentary, and after a rotation in
    /// the flowing layout. Only a finger on the reader ended it: SwiftUI takes
    /// the offset out itself when the user scrolls.
    ///
    /// So the offset is held only while the scroll is on its way.
    /// `scrollOffsetChanged` takes it out when the scroll view reports that it
    /// has arrived, and nothing is asked of a scroll view that is already
    /// there: it would not move, so it would report nothing, and the offset
    /// would stay. That is the size hook's replay once a restore has landed and
    /// a bookmark change's redisplay in place. (While a verse landing is open
    /// the size hook replays no offset: it asks for the row — see
    /// `restoreAfterSizeChange`.)
    ///
    /// While it is held it can still be applied raw, by a size change that
    /// arrives with the landing. MEASURED in a rotation of the flowing layout:
    /// (-16, 349) and then (0, 427) in one layout pass. That is a container
    /// change, so the size hook follows it, finds the scroll view somewhere
    /// else and sends it back.
    ///
    /// The report is as current as it can be where this is called. A size
    /// change publishes the scroll view's geometry in the layout pass that
    /// fires the hook, ahead of the hop; a redisplay of the same chapter moves
    /// nothing (MEASURED: a bookmark added at Genesis 1:16 left its number at
    /// the same 130.5 pt); and a report about another chapter is dropped
    /// (`render`).
    private func scroll(toOffset offset: CGFloat) {
        if let reportedSample, has(reportedSample, reached: offset) {
            // Anything still held is not wanted either: an older offset this one
            // supersedes.
            takeOffsetOutOfScrollPosition()
            return
        }
        scrollPosition.scrollTo(y: offset)
    }

    /// Whether `sample` has the scroll view at `offset` to the tolerance a scroll
    /// counts as moved, or pinned at its end with `offset` beyond it, which is
    /// as near as it gets. The two ways the restore gate in
    /// `scrollOffsetChanged` is satisfied.
    private func has(_ sample: ReaderScrollSample, reached offset: CGFloat) -> Bool {
        let position = max(0, sample.offset)
        if abs(position - offset) <= Self.scrollThreshold { return true }
        return offset > sample.maxOffset
            && position >= sample.maxOffset - Self.scrollThreshold
    }

    /// Leaves the scroll view where it is, with no offset for SwiftUI to apply
    /// again.
    ///
    /// By `isPositionedByUser`, which is what a finger leaves behind and is
    /// documented to clear the offset: the scroll view "acts as if it has been
    /// positioned by the user". MEASURED (iOS 27.2): set as the landing is
    /// reported, the scroll view does not move, and the re-measure in the
    /// background leaves it at (-16, 983). Nothing else is touched, so a row id
    /// or an edge the position holds is left alone.
    private func takeOffsetOutOfScrollPosition() {
        guard scrollPosition.y != nil else { return }
        scrollPosition.isPositionedByUser = true
    }

    // MARK: Verse position

    func setVerseToShow(_ verse: Int) {
        verseToShow = verse
    }

    func scrollToVerse(_ verse: Int) {
        apply(.verse(verse))
    }

    /// Puts the verse of a landing still open back in the position key, for a
    /// redisplay about to read it there.
    ///
    /// A landing reports the rows it passes, and those reports are persisted. A
    /// redisplay in the middle of one took a neighbour for the reader's place,
    /// and the next redisplay went on from there. MEASURED (iOS 27.3, Interlinear
    /// on, one drag of the font size slider): John 3:16 at 20 pt was John 3:15 at
    /// 28, and 3:16 again at 10.
    func keepLandingVerse() {
        guard let verseLanding else { return }
        UserDefaults.standard.set("\(verseLanding.verse)", forKey: versePositionKey)
    }

    /// What a `.verse` load restores in this pane: `verse`, or the summary for a
    /// pane at the summary of `ref` already. Such a load draws the same chapter
    /// again, for another text size or a display toggle, and the position key it
    /// read cannot say which of the two verse 1 was (`restsOnSummary`).
    ///
    /// An open landing's row counts before a row reported on the way to it.
    ///
    /// A pane that still owes this chapter at an offset goes on owing it. The
    /// commentary does from every launch until it is shown, and has no rows to be
    /// asked about: its verse alone put the reader past the summary, or at the top
    /// of a record they were part-way down, for another text size chosen in the
    /// Bible first. A verse picked in this chapter does not come this way
    /// (`selectReference`).
    func verseRestore(_ verse: Int, of ref: String?) -> PaneRestore {
        if let refToShow, case .offset? = pendingRestore, let pendingRestore,
           PSModuleController.createRefString(refToShow)
               == PSModuleController.createRefString(ref) {
            return pendingRestore
        }
        guard verse <= 1, let summaryRow,
              (verseLanding?.row ?? restingRow) == summaryRow,
              PSModuleController.createRefString(ref)
                  == PSModuleController.createRefString(renderedRef)
        else { return .verse(verse) }
        return .summary
    }

    /// A route is about to name a verse in this pane: verse 1 is the record then,
    /// and not the summary the pane may be at in the same chapter.
    func leaveSummary() {
        if verseLanding?.row == summaryRow { verseLanding = nil }
        restsOnSummary = false
    }

    /// The Read tab tapped while it is selected (`AppSession.tabBarSelection`):
    /// back to the top of this chapter.
    ///
    /// The FIRST ROW, whatever it is — not `rowID(containing: 1)`. A
    /// commentary's first row is its chapter summary, which verse 1
    /// deliberately does not land on (see `rowID`); the top of the chapter is
    /// above it. With Headings on a Bible's first row is its title, where
    /// verse 1 lands anyway.
    ///
    /// Persisted here, as `.chapterStart` persists its own: a scroll view
    /// already at the top reports nothing. "0" / "1" are the bytes the system's
    /// scroll to the top left in the Bible's keys through its scroll reports,
    /// and a scroll on its way reports as that one did, ending at the top.
    ///
    /// **Animated, unlike every other move the reader makes, because the
    /// system's is.** The system sends the same scroll view to the top (the
    /// pane on screen — see `ReaderScreen.readerPanes`), animated over about
    /// 0.3 s. Not animated, this cut it off in the first frame, and the tap's
    /// scroll became a jump. Animated, it lands at the top with no bounce.
    /// The system's own landing is not enough without it: after a Bible ⇄
    /// commentary round trip it came to rest 33 pt short, verse 1's first
    /// line behind the bar (MEASURED, iOS 27.2, iPhone 18 Pro, 18 pt: 2 tries
    /// of 2; where it goes wrong was not found).
    ///
    /// Ends whatever is in flight: an offset restore that has not landed (a
    /// reselect straight after a launch), the verse its keys carried, a verse
    /// armed for the pane's next appearance. Not deferred, as `apply` is: no
    /// document changes in this update.
    func scrollToChapterTop() {
        guard let first = document.verses.first?.number else { return }
        outstandingOffsetRestore = nil
        // A newer instruction than any restore, as `apply` is to the one before
        // it: no hop queued ahead of the tap scrolls after it, and a verse
        // landing still open (a link opened, then this tap) is over — a size
        // change after it must not send the reader back to the linked verse.
        restoreGeneration &+= 1
        verseLanding = nil
        verseToShow = 0
        lastScrollOffset = 0
        shownVerseIsMeasured = true
        restsOnSummary = true
        // Also ends `offsetRestoreVerse`.
        persistPosition(verse: 1, scrollOffset: 0)
        withAnimation {
            scrollPosition.scrollTo(id: first, anchor: .top)
        }
    }

    /// The row of the chapter summary a commentary opens with: a first row with
    /// text of its own, above the record for verse 1. Nil where there is none. A
    /// Bible's first row is verse 1, or a title, where verse 1 lands anyway
    /// (`rowID(containing:)`).
    private var summaryRow: Int? {
        guard let first = document.verses.first,
              first.isIntro, first.hasVisibleText else { return nil }
        return first.number
    }

    /// The row the pane is at, by what it last heard or was last told: the
    /// summary's, or the one that displays `currentShownVerse`.
    private var restingRow: Int {
        if restsOnSummary, currentShownVerse <= 1, let summaryRow { return summaryRow }
        return rowID(containing: max(1, currentShownVerse))
    }

    /// The id of the row that displays `verse`.
    ///
    /// With a row per verse (Verse Per Line, Interlinear) this is the identity.
    /// In prose mode rows are paragraphs keyed by their FIRST verse, so a verse in
    /// the middle of a paragraph has to resolve to that paragraph's id. This is the
    /// one place the prose layout costs something: the scroll lands at the top of
    /// the verse's paragraph rather than exactly on the verse.
    ///
    /// **Verse 1 starts at the chapter's title when the title is the row above
    /// it.** With Headings on a KJV chapter opens with a row that is only its
    /// title (`CHAPTER 1.`, row 0 — see `ChapterVerse.hasVisibleText`), and verse
    /// 1's own row is the next one. Sent there, the reader rested with the title
    /// above the reading area, behind the navigation bar. MEASURED (iOS 27.2,
    /// 20 pt, a row per verse): "CHAPTER 1." at y 87–110 under a bar whose bottom
    /// edge is at 116 — after the reference picker, after turning Headings on at
    /// the top of the chapter, and at launch, where the size hook re-issues the
    /// row of the verse the pane believes. Only a page turn showed it. Flowing,
    /// the title heads verse 1's paragraph and that row was already the answer,
    /// except in the 117 psalms whose own title starts a paragraph at verse 1 and
    /// leaves `PSALM n.` a row by itself.
    ///
    /// Only a row with no text of its own, which is a title and nothing else. A
    /// commentary's row 0 is the chapter summary, a record in its own right, and
    /// verse 1 keeps the record under it: "Show in Commentary" on verse 1 opens
    /// on that one. A pane that is at the summary says so itself
    /// (`restsOnSummary`). And only verse 1 — the title is not part of any other
    /// verse.
    private func rowID(containing verse: Int) -> Int {
        if verse == 1, let first = document.verses.first,
           first.isIntro, !first.hasVisibleText {
            // The first row in either layout: its own row with a row per verse,
            // and the first paragraph's id in prose.
            return first.number
        }
        if hasRowPerVerse {
            // Every verse is its own row — but only among rows the document actually
            // HAS, which is not the same thing on a commentary. See below.
            if document.verses.contains(where: { $0.number == verse }) { return verse }
            return document.verses.map(\.number).filter { $0 <= verse }.max() ?? verse
        }
        var nearestPreceding: Int?
        for paragraph in paragraphs {
            guard let first = paragraph.verses.first?.number,
                  let last = paragraph.verses.last?.number else { continue }
            if verse >= first && verse <= last {
                return first
            }
            // Remember the closest row that STARTS at or before the target, for the
            // fall-through below.
            if first <= verse {
                nearestPreceding = max(nearestPreceding ?? first, first)
            }
        }
        // Fall back to the nearest PRECEDING row, not `verse` itself. A commentary
        // record covers a RANGE of verses and the document has a row only where one
        // begins (MHCC John 3 has rows 1 and 22), and `scrollTo(id:)` silently ignores
        // an unknown id. The covering record is the text discussing that verse.
        return nearestPreceding ?? verse
    }

    /// A scroll came to rest at `offset`: work out which verse that is and persist
    /// it. `ScrollPosition` does not expose the topmost id, so the offset is kept
    /// and the verse only advanced when the reader actually moves.
    ///
    /// `surface` is the scroll view reporting — `scrollSurface` as `ChapterTextView`
    /// captured it — and a report from one that has been replaced is dropped. A
    /// page turn leaves the scroll view of the chapter being left on screen until
    /// its slide ends, still coasting on whatever flick it had, and it goes on
    /// reporting. MEASURED on iOS 27.2, paging straight after a flick: 26 offsets
    /// and topmost verses from the old chapter in the 420 ms AFTER the new one's
    /// position was persisted, any of which would have overwritten it.
    func scrollOffsetChanged(_ sample: ReaderScrollSample, from surface: Int) {
        guard surface == scrollSurface else { return }
        // A scroll view with no content has not answered the question: its 0 is not
        // the top of the chapter, and persisting it would clobber the saved offset.
        guard sample.isLaidOut else {
            reportedSample = nil
            return
        }
        // Ahead of the suppression below. Where the scroll view IS does not
        // depend on whether the pane is taking its reports for scrolls, and an
        // offset scroll that has arrived during a size change has arrived.
        let previous = reportedSample
        reportedSample = sample
        if sample.contentHeight != previous?.contentHeight {
            verseLanding?.stirredAt = .now
        }
        if let asked = scrollPosition.y, has(sample, reached: asked) {
            // The scroll view is where the offset sent it, so the offset comes
            // out — see `scroll(toOffset:)`.
            takeOffsetOutOfScrollPosition()
        }
        // A pane that owes a render is hidden, and holds a chapter the reader has
        // left under keys already written for the one it owes (`deferRender`).
        // Its scroll view still moves by itself, when the rows are laid out again
        // by a rotation or another text size. Saved, that opened the chapter
        // owed at a verse nobody had read there.
        guard refToShow == nil else { return }
        // The first report of rows the verse scroll may not have seen: a new
        // chapter's, or the same chapter laid out again at another height (a
        // font or a display toggle). Ahead of the suppression too, because the
        // bars settling at launch arrive in the same pass as the new rows.
        //
        // The scroll was asked for from a hop, and a hop is a main-queue turn:
        // it can reach SwiftUI ahead of the new rows, while the scroll view
        // still holds the old chapter's offset and row heights. MEASURED (iOS
        // 27.2): the commentary showing John 3 at its record for verse 22,
        // a `sword://` link to Genesis 1:1 left it 751 pt into record 1 in 6
        // links in 30, with nothing of the pane's after the scroll. The scroll
        // view went from 4945 to 6251 to 1249 as it measured the new rows,
        // and stopped there. Asked again now, the row is one it has.
        //
        // And every time the height changes after that. A lazy stack has only
        // estimated the rows it has not laid out, and when it measures more of
        // them it does not keep the row at the top. The scroll to the row is one
        // thing that has it measure them. The app going to the background is
        // another, and so is the first accessibility read of the page. MEASURED
        // (iOS 27.3), with the row asked for a second time and never again:
        //  * a verse picked in the commentary at the top of John 3 left Matthew
        //    26 on its record for 47 where 57 was asked for, 6 times in 8;
        //  * Numbers 7:60, a row per verse on an iPad, stood at the top after a
        //    link or a launch and gave way to 24 at the first accessibility read,
        //    in 2 runs of 9.
        if var landing = verseLanding,
           sample.contentHeight != landing.contentHeightAtRequest {
            landing.contentHeightAtRequest = sample.contentHeight
            verseLanding = landing
            Task { @MainActor [weak self] in
                guard let self, self.verseLanding?.generation == landing.generation
                else { return }
                self.requestLandingRow()
            }
        }
        guard !isRestoringAfterTransition else { return }
        let normalized = max(0, sample.offset)
        if let target = outstandingOffsetRestore {
            if abs(normalized - target) <= Self.scrollThreshold {
                // Landed. `lastScrollOffset` and the persisted key both already hold
                // the target, so there is nothing to write.
                outstandingOffsetRestore = nil
                restoredVerse?.landedAt = .now
                checkRestoredRow()
                // Part-way down the summary, with verse 1 saved. The summary was
                // the row at the top before the landing too, so it has nothing
                // more to report, and a rotation would replay the offset: past
                // the summary, which is half as tall in landscape.
                if offsetRestoreVerse == 1, restingRow == summaryRow {
                    shownVerseIsMeasured = true
                }
                return
            }
            if target > sample.maxOffset,
               normalized >= sample.maxOffset - Self.scrollThreshold {
                // Unreachable: the chapter is shorter than the saved offset (bigger font,
                // fewer rows). That IS the position now, so persist it — suppressing forever
                // would stop saving the user's scrolls for the rest of the session.
                outstandingOffsetRestore = nil
                restoredVerse?.landedAt = .now
            } else {
                // Still in flight. Every offset published between the request and the
                // landing is the scroll view saying where it WAS, and persisting one
                // of them overwrites the value being restored.
                return
            }
        }
        // Pinned, just above; or a landing whose check fell in a size change
        // (`checkRestoredRow`).
        checkRestoredRow()
        // At offset 0 the first row is the one at the top, whichever reported last.
        // The Read tab's scroll to the top jumps there and back before it sets off
        // (MEASURED, iOS 27.3: 2249, 0, 2249 in 6 ms, and then up to 0). The
        // summary reports in the jump, so it has nothing to say on arriving, and
        // the last word was from the record under it.
        if normalized <= Self.scrollThreshold { restsOnSummary = true }
        // The two-point threshold matters: without it a sub-pixel geometry republish
        // counts as a scroll and rewrites the persisted position on every layout pass.
        guard abs(lastScrollOffset - normalized) > Self.scrollThreshold else { return }
        if let previous {
            closeLandingIfMovedAway(
                by: abs(sample.offset - previous.offset),
                resized: sample.contentHeight != previous.contentHeight
            )
        }
        settleLandingAfterReports()
        lastScrollOffset = normalized
        // After an offset restore the pane does not know its verse until the view
        // says — see `offsetRestoreVerse` — and the saved one is the better answer.
        persistPosition(
            verse: offsetRestoreVerse ?? currentShownVerse,
            scrollOffset: normalized,
            mayWait: true
        )
    }

    /// Hands the open landing's row to the scroll view.
    private func requestLandingRow() {
        guard let row = verseLanding?.row else { return }
        verseLanding?.isRequested = true
        verseLanding?.stirredAt = .now
        scrollPosition.scrollTo(id: row, anchor: .top)
    }

    /// Closes a verse landing that something else has moved the reader away
    /// from, told by a report that the scroll view is at another offset over
    /// rows of the same height, long after the landing last gave it cause to go.
    ///
    /// A finger and an animated scroll have a phase, and the status bar writes
    /// the position; a plain `setContentOffset` has neither. Nothing is known to
    /// scroll the reader that way: UIKit's own scrolls for accessibility, called
    /// in the app, were reported as a finger's. MEASURED (iOS 27.3,
    /// Interlinear on, by calling it): left open, the landing took the new rows'
    /// height for a layout it had not seen and pulled the reader back to its
    /// verse, twice, and then saved its verse over the one on screen. The row
    /// comes out of the position with it, as a finger takes it out: SwiftUI goes
    /// back to a row the position names whenever the content changes height
    /// (from 7894 to 5794, with the landing closed and the row left in).
    ///
    /// A move that has new rows measured is still undone, in any layout, because
    /// it cannot be told from the stack losing its place.
    ///
    /// A lazy stack's own search for the row must not be taken for one. MEASURED
    /// (iOS 27.3), at the first accessibility read of the page, seconds after
    /// Genesis 1:28 had landed: the height went from 7774 to 7777, and in the
    /// same millisecond the offset from 6166 to 511.
    private func closeLandingIfMovedAway(by moved: CGFloat, resized: Bool) {
        guard !resized, moved > Self.scrollThreshold,
              let landing = verseLanding, landing.isRequested,
              landing.stirredAt.duration(to: .now) > Self.landingSettleTime
        else { return }
        verseLanding = nil
        scrollPosition.isPositionedByUser = true
    }

    /// The two-point dead zone. The restore gate above uses it too, so a restore
    /// counts as landed to the same tolerance a scroll counts as moved.
    private static let scrollThreshold: CGFloat = 2

    /// A finger landed on the reader: abandon any restore still in flight.
    ///
    /// This is what makes `outstandingOffsetRestore` a gate rather than a timeout. If
    /// a restore ever neither lands nor pins, the user's first touch resumes normal
    /// persistence instead of suppressing it for the rest of the session.
    ///
    /// It also closes a verse landing (`verseLanding`): from here on, where the
    /// reader is is where the finger left it, not the verse that was asked for.
    func userBeganScrolling() {
        outstandingOffsetRestore = nil
        restoredVerse = nil
        verseLanding = nil
    }

    /// The scroll view began an animated scroll of its own: the Read tab
    /// reselected. It moves the reader away from a verse landing, so the
    /// landing closes, as it does for a finger. (The status bar's scroll to the
    /// top reports no phase; it closes the landing through `scrollPosition`.)
    ///
    /// Not `userBeganScrolling()`: that releases an offset restore in flight
    /// as well, and the offset gate is a finger's to release.
    func systemScrollBegan() {
        restoredVerse = nil
        verseLanding = nil
    }

    /// The topmost visible verse changed, as reported by the view.
    ///
    /// The verse and the offset are persisted from two different places because only
    /// the view knows which row is at the top — see `tracksTopmostVerse`. Both write
    /// through `persistPosition`, so the pair stays consistent whichever moves first.
    ///
    /// Dropped when `surface` has been replaced — see `scrollOffsetChanged`.
    func topmostVerseChanged(_ verse: Int, from surface: Int) {
        guard surface == scrollSurface else { return }
        // The clamp lives in `persistPosition`, so comparing the RAW value here
        // would let verse 0 through as "changed" forever (0 != 1) and rewrite the
        // position on every layout pass.
        let clamped = max(1, verse)
        // Ahead of the suppression: the row need not report again once the size
        // change is over, which is when the check is made.
        restoredVerse?.shownRow = verse
        guard !isRestoringAfterTransition else { return }
        // As in `scrollOffsetChanged`: a chapter being left says nothing.
        guard refToShow == nil else { return }
        // The top of a chapter just laid out, with a landing yet to ask for its
        // row, is not a place the reader has been. Every launch with a row per
        // verse saved verse 1 at offset 0 over the reader's place for 80 to 190 ms
        // (MEASURED, iOS 27.3), and an app that ended then had lost it.
        if let verseLanding, !verseLanding.isRequested, verseLanding.row != verse,
           verse == document.verses.first?.number { return }
        // Read off the RAW report, for the same reason: clamped, the summary and
        // the record under it are both verse 1.
        let wasOnSummary = restsOnSummary
        restsOnSummary = summaryRow == verse
        // The view has said which row is at the top, so `currentShownVerse` is a
        // measurement from here on, whether or not this report changes it.
        //
        // One report is not: the one the row at the top makes BEFORE an offset
        // restore lands, which says where the view was. It is told apart the way
        // `offsetRestoreVerse` already relies on — it is the verse the pane
        // believes anyway (1, on a new pane) — so while a restore is in flight a
        // report counts only if it changes that. The row the restore lands on may
        // report before the landing itself is published, and it does change it.
        if outstandingOffsetRestore == nil || clamped != currentShownVerse {
            shownVerseIsMeasured = true
            // A measurement also ends the verse carried from the keys — see
            // `offsetRestoreVerse`. A report that changes the verse ends it through
            // the persist below. One that CONFIRMS what the pane believes persists
            // nothing, and left the saved verse armed for the next scroll to write
            // over the one the view had just reported.
            offsetRestoreVerse = nil
        }
        checkRestoredRow()
        guard clamped != currentShownVerse else {
            // The same verse to the keys, and another row for a landing to settle.
            if restsOnSummary != wasOnSummary { settleLandingAfterReports() }
            return
        }
        settleLandingAfterReports()
        persistPosition(verse: clamped, scrollOffset: lastScrollOffset, mayWait: true)
    }

    /// A heading, or the space under a paragraph, is at the top of flowing text,
    /// where no verse is. `verse` is the one next to it in the same paragraph.
    ///
    /// Only for a restore to know which paragraph it came to rest in
    /// (`checkRestoredRow`). Without it Psalms 119, saved at 109, opened on 97 and
    /// on 121 where the paragraph for 105 was nearer (MEASURED, iPad, iOS 27.3).
    /// Not for the title or the keys, which name a verse the reader can see.
    func gapAtTop(nextTo verse: Int, from surface: Int) {
        guard surface == scrollSurface else { return }
        restoredVerse?.shownRow = verse
        checkRestoredRow()
    }

    /// Once the reports of a verse landing have been taken, saves the landing's
    /// verse again if the last of them named a row that is not the landing's.
    ///
    /// The row a landing ends on need not be the last to report. A row reports
    /// only when it BECOMES the topmost one, and a lazy stack jumping to another
    /// place drops a row without its ever saying it no longer is; back at the
    /// top, that row has nothing new to say. MEASURED (iOS 27.3), with nothing
    /// moving the reader in between: a link to Genesis 1:1 parked at a launch
    /// from verse 16 came to rest at the top of the chapter with verse 16 in the
    /// title and the key, and turning Interlinear off at verse 16 rested on it
    /// with verse 1 in both. The next display toggle, or the next launch, then
    /// went to the wrong one.
    ///
    /// Not where the scroll view is pinned at the chapter's end: the row there
    /// is one it cannot bring to the top, and the reports are right about which
    /// row is. The first row is at the top wherever the chapter ends.
    private func settleLandingAfterReports() {
        guard verseLanding != nil, !isLandingSettleQueued else { return }
        isLandingSettleQueued = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isLandingSettleQueued = false
            guard !self.isRestoringAfterTransition,
                  let landing = self.verseLanding, landing.isRequested,
                  let sample = self.reportedSample,
                  sample.offset < sample.maxOffset - Self.scrollThreshold
                      || landing.row == self.document.verses.first?.number
            else { return }
            self.settleLandingPosition(landing)
        }
    }

    /// Checks that an offset restore has come to rest in the row of the verse
    /// saved with it, and goes to that row if it has not.
    ///
    /// The offset counts rows at heights the lazy stack has only estimated (see
    /// `apply`), so it can name another row altogether. MEASURED (iOS 27.3, 20 pt),
    /// at a relaunch: the commentary left at Matthew 26:57 opened on 69, and Luke
    /// 1:57 on 26; flowing, Matthew 26:42 opened on 68. A right row keeps the
    /// offset, which is what says where in it the reader was.
    ///
    /// Flowing text can be gone to only at the first verse of a paragraph, so what
    /// counts there is whether that verse is nearer to the saved one than the verse
    /// landed on. 57 starts one: a landing on 68, its last, goes back. From 67 a
    /// landing on 69 is left where it is.
    ///
    /// In a hop, once the layout pass has made all of its reports. In one pass
    /// Matthew 26 reported the rows for 47, 57 and then 69. And not before
    /// something says the scroll view has left the top, where the first row
    /// reports ahead of the scroll.
    ///
    /// Not during a size change, whose reports are not to be trusted. The reader
    /// is laid out in steps at a launch, so one often falls just after the
    /// landing: 10 checks of 104 did (MEASURED, flowing Psalms 119, iOS 27.3). It
    /// is made when the size change ends, or at the next report.
    ///
    /// **The landing itself may never be reported.** Of the reports SwiftUI makes
    /// in one frame the last can go missing. The commentary's Luke 1 then stood
    /// 116 pt past its offset and hard against the left edge of the screen, in 3
    /// launches of 4, because the offset had stayed in the position (see
    /// `scroll(toOffset:)`). The row does report, and that is enough to ask for
    /// the offset again. Once, so that rows measured differently each time cannot
    /// keep it going.
    private func checkRestoredRow() {
        guard restoredVerse != nil, !isRowCheckQueued else { return }
        isRowCheckQueued = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isRowCheckQueued = false
            guard let restored = self.restoredVerse, !self.isRestoringAfterTransition
            else { return }
            let first = self.document.verses.first?.number
            let offset = self.reportedSample?.offset ?? 0
            guard offset > Self.scrollThreshold
                    || (restored.shownRow ?? first) != first else { return }
            if self.isRestoreOver {
                self.restoredVerse = nil
            } else if let verse = self.verseMissedByRestore {
                self.apply(.verse(verse))
            } else {
                if restored.landedAt != nil, restored.shownRow != nil {
                    // The view has said which row the offset came to rest in, if
                    // only by confirming it, so a turn can go back to that row.
                    self.shownVerseIsMeasured = true
                }
                guard let offset = self.outstandingOffsetRestore,
                      !restored.isAskedAgain else { return }
                self.restoredVerse?.isAskedAgain = true
                // Out first: the position already holds this offset, and setting
                // it to what it is asks nothing of the scroll view.
                self.scrollPosition.isPositionedByUser = true
                self.scroll(toOffset: offset)
            }
        }
    }

    /// Whether a restored offset landed too long ago for the reader to be where it
    /// put them: see `closeLandingIfMovedAway`.
    private var isRestoreOver: Bool {
        guard let landedAt = restoredVerse?.landedAt else { return false }
        return landedAt.duration(to: .now) > Self.landingSettleTime
    }

    /// The verse saved with an offset restore that has come to rest in another
    /// row, or in flowing text further from the verse than its paragraph's first is
    /// (`checkRestoredRow`). Nil where the offset is as good, or the view has not
    /// said which row is at the top.
    private var verseMissedByRestore: Int? {
        guard let restored = restoredVerse, !isRestoreOver,
              let shownRow = restored.shownRow else { return nil }
        let row = rowID(containing: restored.verse)
        let shown = max(1, shownRow)
        let isMissed = hasRowPerVerse
            ? rowID(containing: shown) != row
            : abs(row - restored.verse) < abs(shown - restored.verse)
        return isMissed ? restored.verse : nil
    }

    /// Called by the view when a link in the chapter text is tapped.
    func handle(link: InlineLink) {
        route(link)
    }

    /// An original word was tapped in the interlinear mode: flash it, and open
    /// the study popup on the word with its Strong's entries.
    ///
    /// Only the entries the lexicons have. A tapped marker whose number is
    /// missing from them opens a popup that says so, because the number is all
    /// there is; here the word is worth showing without one.
    ///
    /// "Find all occurrences" is offered for every one of them: the search goes by
    /// these words as well as by the KJV's tags (`PSSearchEngine.runQuery`), so the
    /// verse tapped is among the ones that have the number. The list stops at its
    /// first 1,000 (`SearchModel.resultLimit`), which for the commonest words can be
    /// short of it.
    func openInterlinearWord(_ word: InterlinearWord) {
        guard let script = interlinear?.script else { return }
        flashInterlinearWord(word.id)
        workspace?.showStudyPopup(
            word: TappedOriginalWord(
                word: word,
                script: script,
                chapterRef: PSModuleController.createRefString(renderedRef) ?? ""
            ),
            entries: word.strongs.compactMap { number in
                PSInfoPopupContent.lexiconEntry(
                    module: number.hasPrefix("H")
                        ? BundledModules.strongsHebrew
                        : BundledModules.strongsGreek,
                    key: String(number.dropFirst()),
                    allowsSearch: true
                )
            }
        )
    }

    /// Native and expanded word targets share the same flash and lookup.
    @discardableResult
    func openChapterLink(_ url: URL) -> Bool {
        guard let link = InlineLink(url: url) else { return false }
        if let word = InlineLink.strongsWordID(of: url) {
            flashStrongsWord(word)
        }
        handle(link: link)
        return true
    }

    /// Counts taps on unlinked words in Underlined Words and Invisible modes.
    /// Each increment triggers `MissedWordTapFeedback`.
    private(set) var missedWordTaps = 0
    @ObservationIgnored private var lastLinkTap: ContinuousClock.Instant?

    /// How close to a tap a link must have opened for the tap to be the
    /// link's. A link's action and the tap's end arrive in the same touch, in
    /// either order (`textTapped`).
    static let linkTapWindow: Duration = .milliseconds(250)

    /// A link in this pane's text was tapped (`routesChapterLinks`).
    func linkTapped() {
        lastLinkTap = .now
    }

    /// Wait one turn for SwiftUI's native link action before using the
    /// rendered word's expanded hit area.
    func textTapped(_ target: WordTapTarget?) {
        guard let target else { return }
        let tapped = ContinuousClock.now
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let link = self.lastLinkTap,
               link > tapped - Self.linkTapWindow { return }
            switch target {
            case .word(let url): self.openChapterLink(url)
            case .text: self.missedWordTaps += 1
            }
        }
    }

    /// The Strong's word (`StrongsWordLink.id`) being flashed after a tap, nil
    /// when none is. The rows read it, so setting it redraws them with the word
    /// highlighted.
    var flashedStrongsWord: Int?
    /// The original word (`InterlinearWord.id`) being flashed after a tap, nil
    /// when none is. One tap flashes one word, so never set with
    /// `flashedStrongsWord`.
    private(set) var flashedInterlinearWord: Int?
    /// The wait that ends the flash; internal so a test can await it.
    @ObservationIgnored private(set) var strongsFlashTimer: Task<Void, Never>?

    /// How long a tapped word stays highlighted. It goes in one frame, with
    /// no fade, about 50 ms after this (the main actor is busy presenting the
    /// popup): on screen for 497 ms (measured 2026-12-01, iOS 27.2).
    static let strongsFlashDuration: Duration = .milliseconds(450)

    /// Highlights the word a tap landed on for a moment, so the reader can see
    /// which one it was. A second tap before the first has ended moves it, and
    /// the first one's timer is cancelled, so it cannot end the second early.
    func flashStrongsWord(_ id: Int) {
        flash(strongsWord: id, interlinearWord: nil)
    }

    /// The same for an original word.
    private func flashInterlinearWord(_ id: Int) {
        flash(strongsWord: nil, interlinearWord: id)
    }

    private func flash(strongsWord: Int?, interlinearWord: Int?) {
        strongsFlashTimer?.cancel()
        flashedStrongsWord = strongsWord
        flashedInterlinearWord = interlinearWord
        strongsFlashTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.strongsFlashDuration)
            guard !Task.isCancelled, let self else { return }
            self.flashedStrongsWord = nil
            self.flashedInterlinearWord = nil
        }
    }

    /// Takes the verse and scroll offset this pane is showing, retitles the chrome, and
    /// saves them. The saved offset is `"%d"` of a `CGFloat` — a truncated integer in a
    /// string.
    ///
    /// `mayWait` is for the scroll view's own reports, which while it is moving come with
    /// every frame: those are saved `savingInterval` later at most (`savePosition()`).
    private func persistPosition(verse: Int, scrollOffset: CGFloat, mayWait: Bool = false) {
        // Clamped at the single write point, so no caller can persist verse 0. The
        // intro slot is loop counter 0, so a chapter opening with an intro (most MHCC
        // chapters) reports verse 0 as topmost; persisted, a later `.verse` restore of
        // 0 would silently do nothing.
        let verse = max(1, verse)
        currentShownVerse = verse
        // Any persist settles it: the pane now holds a verse of its own, whether
        // the view reported it or the saved one was just written back.
        offsetRestoreVerse = nil
        unsavedPosition = (verse, scrollOffset)
        if mayWait, isScrollViewMoving {
            savePositionLater()
        } else {
            savePosition()
        }
        setTitle("\(PSModuleController.getCurrentBibleRef() ?? ""):\(verse)")
    }

    // MARK: Saving the position

    /// The position shown and not yet saved.
    @ObservationIgnored private var unsavedPosition: (verse: Int, scrollOffset: CGFloat)?
    /// The wait that saves it; internal so a test can await it.
    @ObservationIgnored private(set) var savingTask: Task<Void, Never>?
    /// Whether the scroll view has said it is moving: under a finger, coasting from one or
    /// in an animation of the system's.
    @ObservationIgnored private var isScrollViewMoving = false

    /// How long a position can go unsaved in a scroll that does not stop.
    static let savingInterval: Duration = .milliseconds(500)

    /// The scroll view began to move, or came to rest.
    ///
    /// **While it moves, its position is saved twice a second and not at every frame.**
    /// Writing the two keys and then reading `lastRef` for the title, which after a write
    /// waits for another process, was a quarter of all the main thread did in a scroll
    /// (MEASURED, iOS 27.3, interlinear and a row per verse alike), and a ProMotion
    /// display asks for it 120 times a second.
    ///
    /// Everything that reads the keys, or writes them for a place of its own, has to
    /// save what is waiting first: `ReadingWorkspaceModel.savePositions()`. Not after:
    /// it would go over the newer place.
    func scrollPhaseChanged(isMoving: Bool, from surface: Int) {
        guard surface == scrollSurface else { return }
        isScrollViewMoving = isMoving
        if !isMoving { savePosition() }
    }

    private func savePositionLater() {
        guard savingTask == nil else { return }
        savingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.savingInterval)
            guard !Task.isCancelled else { return }
            self?.savePosition()
        }
    }

    /// Saves the position if there is one waiting.
    func savePosition() {
        savingTask?.cancel()
        savingTask = nil
        guard let (verse, scrollOffset) = unsavedPosition else { return }
        unsavedPosition = nil
        let defaults = UserDefaults.standard
        defaults.set(
            String(format: "%d", Int32(scrollOffset)),
            forKey: scrollPositionKey
        )
        defaults.set(String(format: "%d", Int32(verse)), forKey: versePositionKey)
    }

    /// Something newer than the last scroll says where the reader is to be.
    private func dropUnsavedPosition() {
        savingTask?.cancel()
        savingTask = nil
        unsavedPosition = nil
    }

    // MARK: Chrome

    /// Pushes a reference into the chrome, munged through `createTitleRefString`.
    /// The un-munged form becomes the accessibility label.
    func setTitle(_ title: String?) {
        // Assigned only on an actual change: this runs every ~2pt of scroll, and an
        // `@Observable` setter invalidates observers even for an identical value.
        let munged = PSModuleController.createTitleRefString(title) ?? ""
        if chrome.title != munged {
            chrome.title = munged
        }
        let reference = PSModuleController.getCurrentBibleRef() ?? ""
        if chrome.accessibilityReference != reference {
            chrome.accessibilityReference = reference
        }
    }

    /// The active module for this pane, by name — the primary Bible on the Bible
    /// pane, the primary commentary on the commentary pane. Drives both the
    /// display-toggle gating and the per-module pref keys those toggles write.
    var moduleName: String? {
        mode == .bible
            ? PSModuleController.default()?.primaryBibleName
            : PSModuleController.default()?.primaryCommentaryName
    }

    var redisplayNotification: Notification.Name {
        mode == .bible ? .redisplayPrimaryBible : .redisplayPrimaryCommentary
    }

    /// The chapter's words inside a text selection: one string for each verse
    /// drawn in the selected text, empty for a verse the selection does not
    /// reach, or one for a heading. Nil when `text` is not a row of this chapter,
    /// which is how a selection in a study popup is told from one in the reader.
    ///
    /// `text` is the whole text of the row the selection is in and `selection`
    /// is counted in its unicode scalars (`ReaderTextSelection.current`). The
    /// row is found by what it reads and the words are taken from its runs,
    /// because the selection itself is only characters: `God<0430> created` and
    /// a verse number come out of it looking like words (MEASURED, iOS 27.3: the
    /// view that draws the selection does not implement `attributedText(in:)`).
    func selectedWords(_ selection: Range<Int>, of text: String) -> [String]? {
        let headings = versePerLine
            ? document.verses.flatMap(\.headings)
            : paragraphs.flatMap(\.headings)
        if let heading = headings.first(where: {
            $0.runs.map(\.text).joined() == text
        }) {
            return [ChapterTextRenderer.words(of: heading.runs, startingAt: 0,
                                              in: selection)]
        }

        // A row begins with its first verse's number, so at most one row without
        // an intro is built to be compared.
        func mayBegin(with verse: ChapterVerse?) -> Bool {
            guard let verse, !verse.isIntro else { return true }
            return text.hasPrefix(ChapterTextRenderer.verseLabelText(verse.number))
        }
        if versePerLine {
            for verse in document.verses where mayBegin(with: verse) {
                let row = ChapterTextRenderer.labelledVerse(
                    verse, style: textStyle, tappable: false
                )
                guard String(row.characters) == text else { continue }
                let runs = verse.runs.map(\.text.unicodeScalars.count).reduce(0, +)
                return [ChapterTextRenderer.words(
                    of: verse.runs, startingAt: row.unicodeScalars.count - runs,
                    in: selection
                )]
            }
            return nil
        }
        for paragraph in paragraphs where mayBegin(with: paragraph.verses.first) {
            let pieces = ChapterTextRenderer.flowedPieces(
                for: paragraph, style: textStyle, tappable: false
            )
            guard pieces.map({ String($0.text.characters) }).joined() == text else {
                continue
            }
            var start = 0
            return zip(paragraph.verses, pieces).map { verse, piece in
                let label = verse.isIntro
                    ? "" : ChapterTextRenderer.verseLabelText(verse.number)
                defer { start += piece.text.unicodeScalars.count }
                return ChapterTextRenderer.words(
                    of: verse.runs, startingAt: start + label.unicodeScalars.count,
                    in: selection
                )
            }
        }
        return nil
    }

    func rebuildDisplayToggles() {
        chrome.reloadDisplayToggles(forModule: moduleName)
    }

    /// The commentary pane's empty state: no commentary installed means there is
    /// nothing to page through, so the title becomes the app name and both
    /// chapter buttons go dead.
    func refreshForModuleChange() {
        rebuildDisplayToggles()
        guard mode == .commentary, moduleName == nil else { return }
        chrome.title = "PocketSword"
        chrome.accessibilityReference = "PocketSword"
        chrome.isNextEnabled = false
        chrome.isPreviousEnabled = false
    }

    // MARK: Size changes

    /// Rotation, or an iPad split-view resize — or the reader's height alone
    /// changing, as the bars settle at launch and when a keyboard goes.
    ///
    /// Scroll identity is width-independent, so nothing needs re-measuring. All
    /// that is needed here is suppressing the transient scroll callbacks the
    /// transition produces, which would otherwise overwrite the persisted
    /// position. A scroll OFFSET is not width-independent, and what is restored
    /// afterwards turns on that — see `restoreAfterSizeChange(widthChanged:)`.
    func prepareForSizeChange() {
        sizeChangeGeneration += 1
        isRestoringAfterTransition = true
    }

    /// **The suppression has to outlive this call.** `ReaderScreen` calls
    /// `prepareForSizeChange()` and `restoreAfterSizeChange(widthChanged:)` back
    /// to back in one `onGeometryChange` action, so clearing the flag synchronously
    /// would let every transient rotation callback overwrite the saved position.
    ///
    /// **A height change replays the scroll offset; a width change re-anchors on
    /// the verse** — on its row, or on a commentary's summary for a pane that is
    /// at it (`restingRow`). The hook fires for both. Height alone re-wraps nothing, so the
    /// offset still names the same text and is preserved exactly — which, for a
    /// scroll view the change did not move, is by asking nothing of it (see
    /// `scroll(toOffset:)`). A width change re-wraps every row, and the old
    /// width's offset names different text: Genesis 1 with a row per verse is
    /// 4198 pt tall in portrait and about half that in landscape, so the offset
    /// of verse 20 is past the end of the landscape chapter. Replayed, it pinned
    /// the reader there, that was persisted as the position, and rotating back
    /// replayed IT into the portrait layout.
    ///
    /// The flowing layout keeps the offset on a width change too. A prose
    /// paragraph is one flowing `Text`, not one scroll target per verse, so
    /// re-anchoring to `rowID(containing:)` would jump to the paragraph's first
    /// verse; the per-verse layout tracker updates the title independently.
    ///
    /// **Both give way to a verse landing the reader has not moved from**
    /// (`verseLanding`), whose row is asked for again on either path, in the
    /// one hop that clears the suppression. A width change re-anchors on the
    /// verse anyway; a height change in that window has no offset of its own
    /// to keep.
    func restoreAfterSizeChange(widthChanged: Bool) {
        let generation = sizeChangeGeneration
        let restore = restoreGeneration
        // A verse landing the reader has not moved from comes first, on either
        // path: the row the restore named is re-issued (`verseLanding`).
        //
        // Neither the offset nor `currentShownVerse` can be trusted until the
        // landing is over. Every report from the scroll view before it lands is
        // taken as the reader's position, and a launch's size changes arrive in
        // that window: a link parked at launch is rendered before the reader's
        // first layout, which reports verse 1 at offset 0, and the bars settle
        // after it. Re-anchored on that verse 1, the reader opened a `sword://`
        // link to John 3:16 at the top of John 3, 25 launches in 30 (MEASURED,
        // iOS 27.2). An offset the new chapter republished at the old one's
        // place is no better, and a size change that moves the scroll view
        // sends it there by `scrollTo(y:)`, which replaces the row.
        //
        // Not for a pane that owes a render — see below.
        if let landing = verseLanding, refToShow == nil {
            verseToShow = 0
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.verseLanding?.generation == landing.generation {
                    self.settleLandingPosition(landing)
                    self.requestLandingRow()
                }
                guard self.sizeChangeGeneration == generation else { return }
                self.isRestoringAfterTransition = false
            }
            return
        }
        // Re-anchor on the verse only where it is a better answer than the pixels:
        //
        //  * the rows are per verse (per record, on a commentary) and not
        //    paragraphs — see above;
        //  * the verse is one the view measured or a restore named. After an
        //    offset restore it is a leftover — see `shownVerseIsMeasured`;
        //  * no offset restore is in flight (below);
        //  * the pane owes no render. One that does is holding a chapter the
        //    reader has left, under position keys that already describe the one it
        //    will open on (`deferRender`). Re-anchoring moves its scroll view, and
        //    the landing would be persisted over them. The offset replayed instead
        //    lands on `lastScrollOffset`, which `scrollOffsetChanged` does not
        //    take for a move — unless the new width cannot reach it.
        let reanchorsOnVerse = widthChanged && hasRowPerVerse && shownVerseIsMeasured
            && outstandingOffsetRestore == nil && refToShow == nil
        if reanchorsOnVerse, let verse = verseMissedByRestore {
            // The turn came before a restored row had been checked, and the row to
            // go back to is the one it was to be checked against. That makes it a
            // landing, above.
            apply(.verse(verse))
            restoreAfterSizeChange(widthChanged: widthChanged)
            return
        }
        if reanchorsOnVerse {
            // As in `apply(.verse)`: the old width's offset is not evidence for
            // this position, and neither is a verse saved with it. Zeroed rather
            // than skipped over, because a rotation's size arrives in steps, as
            // the launch's does — the bars settle after the width has changed —
            // and with everything published in between suppressed, the
            // height-only step that follows would replay it.
            lastScrollOffset = 0
            offsetRestoreVerse = nil
            // The first row lands on the 0 just set, which is no move, so
            // nothing else would save it: as in `apply(.verse)`.
            if restingRow == document.verses.first?.number {
                persistPosition(verse: currentShownVerse, scrollOffset: 0)
            }
        }
        // With the original words shown, asking once is not enough: these rows are
        // so tall and so unlike each other that the lazy stack loses the row when
        // it measures the rest of the chapter at the new width. So the verse is
        // landed on as a link's is, and asked for again until the reader moves.
        // Plain rows were not seen to lose it: Numbers 7:43 on an iPad kept its
        // place through three turns with the app left after each, 5 times in 5.
        if reanchorsOnVerse, interlinear != nil {
            let verse = max(1, currentShownVerse)
            restoreGeneration &+= 1
            let landing = VerseLanding(
                verse: verse,
                row: restingRow,
                generation: restoreGeneration,
                contentHeightAtRequest: reportedSample?.contentHeight
            )
            verseLanding = landing
            verseToShow = 0
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.verseLanding?.generation == landing.generation {
                    self.requestLandingRow()
                }
                guard self.sizeChangeGeneration == generation else { return }
                self.isRestoringAfterTransition = false
            }
            return
        }
        // An OFFSET restore still in flight wins over `currentShownVerse`.
        //
        // The reader's size settles in steps at launch ((402, 0) → (402, 623) →
        // (402, 675) as the nav bar and tab bar come in), so this hook fires during
        // launch, after an `.offset` restore is requested but before it lands.
        // Re-anchoring on `currentShownVerse` (still 1 — an offset restore names no
        // verse, and the one its keys pair with it is held apart, in
        // `offsetRestoreVerse`) would drag the reader back to the top. `.verse`
        // restores are unaffected because they set `currentShownVerse` first.
        //
        // A positive offset is preserved exactly. Zero is different: `scrollTo(y: 0)`
        // bypasses the top content margin and paints verse 1 under the navigation bar,
        // so an unknown/top position uses the row the pane is at instead.
        //
        // Not in a pane that has no chapter yet, which is the commentary at every
        // launch, when the bars settle. The scroll position keeps a row it has not
        // got, and SwiftUI goes there when the rows arrive. MEASURED (iOS 27.3):
        // left at the top of Genesis 1, the commentary opened after the next
        // launch 830 pt down at 20 pt, in the record for verse 1, 3 launches in 3.
        let restoreOffset = outstandingOffsetRestore
            ?? (lastScrollOffset > 0 ? lastScrollOffset : nil)
        let verseTarget = restoreOffset == nil && !document.verses.isEmpty
            ? restingRow
            : nil
        // Cleared unconditionally: a stale `verseToShow` would let a later
        // appearance scroll to a verse the user never asked for.
        verseToShow = 0
        Task { @MainActor [weak self] in
            guard let self else { return }
            // A restore applied since this was worked out has scrolled the pane
            // where it wants it, and this is the place it left.
            if self.restoreGeneration == restore {
                if let restoreOffset {
                    self.scroll(toOffset: restoreOffset)
                } else if let verseTarget {
                    self.scrollPosition.scrollTo(id: verseTarget, anchor: .top)
                }
            }
            guard self.sizeChangeGeneration == generation else { return }
            self.isRestoringAfterTransition = false
            // A newer restore has its own hop still to come, and its own landing.
            guard self.restoreGeneration == restore else { return }
            if verseTarget != nil { self.saveSettledOffset() }
            // The check on a restored row waited for this. Not where the scroll view
            // has still to go to the offset: the row last reported is not the one it
            // will come to rest in, and that one's report has the check made.
            if let restoreOffset, let sample = self.reportedSample,
               self.has(sample, reached: restoreOffset) {
                if self.outstandingOffsetRestore != nil {
                    // It landed unheard, and will not say so again.
                    self.outstandingOffsetRestore = nil
                    self.restoredVerse?.landedAt = .now
                }
                self.checkRestoredRow()
            }
        }
    }

    /// Saves the offset a size change's own scroll to a row has left the scroll
    /// view at, which it may have reached while its reports were being dropped.
    /// Where it has still to move, that is reported and saved as ever.
    ///
    /// MEASURED (iPad, iOS 27.3): the commentary at its record for Genesis 1:1,
    /// turned to landscape and back, kept landscape's 183 pt saved where the
    /// record stood at 246, and the next launch opened inside the summary.
    private func saveSettledOffset() {
        guard let reportedSample, refToShow == nil else { return }
        let offset = max(0, reportedSample.offset)
        guard abs(offset - lastScrollOffset) > Self.scrollThreshold else { return }
        lastScrollOffset = offset
        persistPosition(verse: currentShownVerse, scrollOffset: offset)
    }

    /// Saves where the scroll view is as a size change re-issues a verse
    /// landing, if that is not what the pane last saved.
    ///
    /// The re-issued row may be where the scroll view already is — the size
    /// change kept it at the top, at an offset of the new layout's — and a
    /// scroll view that does not move reports nothing. Everything it
    /// published during the change was suppressed, so the keys would keep the
    /// old layout's offset for a relaunch to restore. Where it does move, its
    /// report is saved as ever.
    ///
    /// The verse is the one the view reported, if that is in the landing's
    /// row (a verse inside the paragraph, in prose), and the landing's
    /// otherwise: a report from before the landing names where the reader WAS.
    private func settleLandingPosition(_ landing: VerseLanding) {
        guard let reportedSample else { return }
        let offset = max(0, reportedSample.offset)
        let reportedInRow = restingRow == landing.row
        guard !reportedInRow
            || abs(offset - lastScrollOffset) > Self.scrollThreshold else { return }
        if !reportedInRow { restsOnSummary = landing.row == summaryRow }
        lastScrollOffset = offset
        persistPosition(
            verse: reportedInRow ? currentShownVerse : landing.verse,
            scrollOffset: offset
        )
    }

}

// MARK: - Link routing

extension ReaderPaneModel {

    /// Routes a tapped chapter link to its study surface. MHCC's own `sword://`
    /// scripture links are not routed here: the view's `openURL` falls through to
    /// `.systemAction`, which reaches `AppSession`'s router.
    func route(_ link: InlineLink) {
        switch link {
        case .verseMenu(let verse):
            // Bible only: a commentary's verse number has never opened the verse menu.
            // The renderer does not attach the link on a commentary either.
            if mode == .bible {
                workspace?.presentVerseMenu(verse: verse)
            }
        case .strongs(let type, let value):
            let (entry, popup) = strongsPopup(type: type, value: value)
            present(entry: entry, popup: popup)
        case .strongsWord(let numbers):
            // A word in Underlined Words mode: an entry for each of its numbers,
            // as the chapter's markers write them (`H0853`, `G2316`).
            let entries = numbers.compactMap { number -> PSInfoPopupContent? in
                guard let prefix = number.first, prefix == "H" || prefix == "G" else {
                    return nil
                }
                return strongsPopup(type: prefix == "H" ? "Hebrew" : "Greek",
                                    value: String(number.dropFirst())).1
            }
            if !entries.isEmpty {
                workspace?.showStudyPopup(entries: entries)
            }
        case .morph(let type, let value):
            workspace?.showStudyPopup(morphPopup(type: type, value: value))
        case .note(let kind, let value, let module, let passage):
            // Only `n` renders a body; `x` is unreachable for the shipped content.
            guard kind == "n" else { return }
            present(
                entry: footnoteEntry(value: value, module: module, passage: passage),
                popup: nil
            )
        case .scriptRef(let value):
            // Unreachable for the shipped corpus. Logged rather than silently
            // dropped so that if a future module does emit one, it says so.
            alog("chapter carries a scriptRef link, which the shipped content never "
                 + "did — ignoring: \(value)")
        }
    }

    private func present(entry: String?, popup: PSInfoPopupContent?) {
        if let popup {
            workspace?.showStudyPopup(popup)
            return
        }
        if let entry {
            workspace?.showStudyPopup(PSInfoPopupContent(html: entry))
        }
    }

    /// A Strong's number tapped in the chapter text. The lexicon is chosen by the
    /// link's own `type=Hebrew|Greek`, not by a preference — the roles are fixed.
    private func strongsPopup(
        type: String,
        value: String
    ) -> (String?, PSInfoPopupContent?) {
        let hebrew = type == "Hebrew"
        let module = hebrew
            ? BundledModules.strongsHebrew
            : BundledModules.strongsGreek
        let rawNumber = value
        let reference = "\(hebrew ? "H" : "G")\(rawNumber)"

        var entry = PSContentReader.entry(module: module, key: rawNumber)
        let hasDefinition = entry != nil
        // The entry's own HTML is what the popup's lemma parser reads and what it
        // renders.
        let rawEntry = hasDefinition ? entry : nil
        if entry == nil {
            entry = NSLocalizedString(
                hebrew
                    ? "NoHebrewStrongsNumbersModuleInstalled"
                    : "NoGreekStrongsNumbersModuleInstalled",
                comment: ""
            )
        }
        guard let entry else { return (nil, nil) }
        return (
            entry,
            PSInfoPopupContent(
                strongsHTML: entry,
                rawEntry: rawEntry,
                reference: reference,
                // "Find all occurrences" is Bible-only: the commentary has no
                // Strong's index to search.
                allowsSearch: hasDefinition && mode == .bible
            )
        )
    }

    private func morphPopup(type: String, value: String) -> PSInfoPopupContent {
        if type.hasPrefix("strongMorph") {
            return PSInfoPopupContent(html: NSLocalizedString("MorphHebrewNotSupported", comment: ""))
        }
        let module = BundledModules.morphGreek
        guard let entry = PSContentReader.entry(module: module, key: value) else {
            return PSInfoPopupContent(html: NSLocalizedString("NoMorphGreekModuleInstalled", comment: ""))
        }
        return PSInfoPopupContent(html: entry, lexiconEntry: LexiconEntryID(module: module, key: value))
    }

    /// A footnote body.
    ///
    /// `passage` arrives URL-encoded (`Genesis+4%3A1`); `PSContentReader.noteBody`
    /// decodes it. The module on the LINK is preferred over the pane's.
    private func footnoteEntry(value: String, module: String, passage: String) -> String? {
        let lookupModule = module.isEmpty ? moduleName : module
        guard let lookupModule else { return nil }
        var entry = PSContentReader.shared.noteBody(
            module: lookupModule,
            osisRef: passage,
            marker: value
        )
        // The `*x` / `*n` unescaping the popup path has always applied; the leading
        // `*` is an artifact of the markup filters.
        entry = entry?.replacingOccurrences(of: "*x", with: "x")
        entry = entry?.replacingOccurrences(of: "*n", with: "n")
        return entry
    }

}

// MARK: - The workspace

/// The reading workspace: two panes, the chapter-load fan-out between them, and
/// the study surfaces they raise.
@MainActor
@Observable
final class ReadingWorkspaceModel {
    /// Which pane is showing.
    var mode: ReadingMode = .bible {
        didSet {
            guard mode != oldValue else { return }
            savePositions()
            session?.reading.mode = mode
            activePane.applyPendingWork()
            activePane.rebuildDisplayToggles()
        }
    }

    /// The chapter alone, with the app's controls and the status bar out of the way.
    /// Only the reference stays, as a small pill that ends it.
    ///
    /// It lasts through anything that stays in the Read tab, and ends on the way to
    /// another (`AppSession.selectedWorkspace`). Never saved: every launch starts
    /// with the controls showing.
    private(set) var isFullscreen = false

    func enterFullscreen() { isFullscreen = true }
    func exitFullscreen() { isFullscreen = false }

    /// The study popup (Strong's / morph / footnote / lexicon), presented as a
    /// sheet by the reader rather than posted through `NotificationShowInfoPane`.
    var studyPopup: StudyPopup?
    var verseMenuTarget: VerseMenuTarget?
    var bookmarkDraft: BookmarkDraft?

    let bible = ReaderPaneModel(mode: .bible)
    let commentary = ReaderPaneModel(mode: .commentary)

    @ObservationIgnored private weak var session: AppSession?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// The search-history item carried between the reader and the search
    /// workspace, so reopening search restores the last query and its results.
    @ObservationIgnored var savedSearchHistoryItem: PSSearchHistoryItem?
    @ObservationIgnored var savedSearchResultsMode: ReadingMode = .bible

    var activePane: ReaderPaneModel {
        mode == .bible ? bible : commentary
    }

    init(session: AppSession? = nil) {
        self.session = session
        bible.workspace = self
        commentary.workspace = self
        // The back-edge: `AppSession.open(_:)` sets `mode` when a sword:// URL names
        // a commentary, and it has no other way to reach this object.
        session?.readingWorkspace = self
        configureChrome(bible)
        configureChrome(commentary)
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Saves where the panes are, if a scroll has moved one since it was last saved
    /// (`ReaderPaneModel.scrollPhaseChanged`). Before anything reads the position keys
    /// or writes them for a place of its own, and before the app is left.
    func savePositions() {
        bible.savePosition()
        commentary.savePosition()
    }

    // MARK: Start

    /// Renders the persisted chapter and starts observing the notifications that
    /// have posters outside this file: `resetBibleAndCommentaryView` (font/size,
    /// via `SettingsModel`), `redisplayPrimary{Bible,Commentary}` (display toggles
    /// and the `sword://` router), `bookmarksChanged`,
    /// `newPrimary{Bible,Commentary}` (module load, including `render`'s nil-primary
    /// recovery), and `appStateDidReset` (the Settings-app reset).
    func start() {
        _ = PSModuleController.default()

        // Observers are registered BEFORE anything posts. The `.newPrimaryBible`
        // post below builds the display-toggle rows, and getting this order wrong
        // is silent: the overflow menu just has no display section. Both panes are
        // also primed explicitly at the end.
        observe(.resetBibleAndCommentaryView) { [weak self] in
            self?.redisplayWithDefaults()
        }
        observe(.redisplayPrimaryBible) { [weak self] in
            self?.redisplay(pane: .bible, restore: .verse)
        }
        observe(.redisplayPrimaryCommentary) { [weak self] in
            self?.redisplay(pane: .commentary, restore: .verse)
        }
        observe(.bookmarksChanged) { [weak self] in
            self?.redisplayAfterBookmarksChange()
        }
        observe(.newPrimaryBible) { [weak self] in
            self?.bible.refreshForModuleChange()
        }
        observe(.newPrimaryCommentary) { [weak self] in
            self?.commentary.refreshForModuleChange()
        }
        // A reset leaves the chapter by the one path that is not a navigation. It
        // removes `lastRef`, and the `redisplayPrimaryBible` it posts next renders
        // Genesis 1 through `redisplay` — which is otherwise the SAME chapter
        // drawn again, and so carries the search highlight across.
        observe(.appStateDidReset) { [weak self] in
            self?.clearSearchHighlight()
        }

        // The post covers a module *change*; priming directly covers the first
        // render, where nothing has changed yet.
        NotificationCenter.default.post(name: .newPrimaryBible, object: nil)
        bible.refreshForModuleChange()
        commentary.refreshForModuleChange()

        let lastRef = PSModuleController.getCurrentBibleRef()
        // Always the place that was saved, by its offset or by its verse as
        // `ReaderPaneModel.apply` decides. A `sword://` launch needs nothing else here:
        // `RootView` runs `start()` and THEN `replayPendingURL()`, whose `open(_:)`
        // persists the URL's ref and verse and posts `.redisplayPrimaryBible`, so a
        // `.verse` re-render lands immediately after this one. `lastOpenedURL` is
        // always nil at this point.
        displayChapter(lastRef, polling: .bible, restore: .scroll)
    }

    private func observe(
        _ name: Notification.Name,
        _ handler: @escaping @MainActor () -> Void
    ) {
        let observer = NotificationCenter.default.addObserver(
            forName: name,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { handler() }
        }
        observers.append(observer)
    }

    private func configureChrome(_ pane: ReaderPaneModel) {
        let chrome = pane.chrome
        chrome.onPreviousChapter = { [weak self] in
            self?.previousChapter()
        }
        chrome.onNextChapter = { [weak self] in
            self?.nextChapter()
        }
        chrome.onDisplayToggle = { [weak self, weak pane] toggle in
            guard let self, let pane else { return }
            self.applyDisplayToggle(toggle, on: pane)
        }
        chrome.onStrongsDisplayChange = { [weak self, weak pane] display in
            guard let self, let pane else { return }
            self.applyStrongsDisplay(display, on: pane)
        }
    }

    /// Flips a per-module display pref and re-renders. The key is
    /// `"<pref>_<ModuleName>"`, unchanged — that format is persisted.
    private func applyDisplayToggle(
        _ toggle: ReaderDisplayToggle,
        on pane: ReaderPaneModel
    ) {
        guard let module = pane.moduleName else { return }
        savePositions()
        let defaults = UserDefaults.standard
        let current = defaults.psBool(toggle.preference, forModule: module)
        defaults.psSet(!current, forPref: toggle.preference, module: module)
        // In flowing text a verse lands with its paragraph, whose first verse is
        // then reported. Turning Interlinear, or Verse Per Line, off to read the
        // paragraph and on again came back on that verse and not on the reader's.
        pane.keepLandingVerse()
        NotificationCenter.default.post(
            name: pane.redisplayNotification,
            object: nil
        )
        pane.rebuildDisplayToggles()
    }

    /// Writes a Strong's choice (`StrongsDisplay`, three per-module keys) and
    /// re-renders, as `applyDisplayToggle` does for a flip.
    private func applyStrongsDisplay(
        _ display: StrongsDisplay,
        on pane: ReaderPaneModel
    ) {
        guard let module = pane.moduleName else { return }
        savePositions()
        StrongsDisplay.write(display, forModule: module)
        pane.keepLandingVerse()
        NotificationCenter.default.post(
            name: pane.redisplayNotification,
            object: nil
        )
        pane.rebuildDisplayToggles()
    }

    // MARK: Chapter loading

    /// Loads `ref` into one pane and defers it into the other. Deliberate:
    ///
    ///  1. **Only the polled pane renders, unless the other one is on screen.** A
    ///     hidden pane is handed `refToShow` + `pendingRestore` and renders when it
    ///     next becomes active, which stops every Bible chapter change from also
    ///     rendering MHCC. An inbound `sword://` route must DISCARD that deferral
    ///     rather than drain it — see `showRoutedMode(_:)`.
    ///  2. **Each pane's restore is built from its own verse-position pref**; they
    ///     track position independently. The deferred pane's may be overruled by
    ///     what it already owes — `ReaderPaneModel.deferRender(of:restore:)`.
    ///  3. **Each pane's title verse comes from that pane's OWN verse-position
    ///     pref.** Sharing one value would title the Bible pane with a stale
    ///     commentary verse on a `.verse` restore (e.g. "John 3:4" while scrolled to
    ///     3:16). `.scroll` reads each key separately and `.none` forces both to
    ///     "1"; don't collapse those either.
    func displayChapter(
        _ ref: String?,
        polling: PollingType,
        restore position: RestorePositionType
    ) {
        let defaults = UserDefaults.standard
        var bibleRestore = ReaderPaneModel.PaneRestore.none
        var commentaryRestore = ReaderPaneModel.PaneRestore.none
        // The `.verse` arm below reassigns `versePosition` to the commentary's key,
        // so the Bible title's value has to be captured first — see (3) above.
        let bibleVersePosition = defaults.string(forKey: Defaults.bibleVersePosition)
        var versePosition = bibleVersePosition

        switch position {
        case .scroll:
            // An absent offset is the top, and goes with the verse saved like any
            // other: on a new install a verse can be picked before the pane it is
            // also for has ever scrolled.
            let offset = { (key: String) in
                CGFloat(((defaults.string(forKey: key) ?? "0") as NSString).doubleValue)
            }
            bibleRestore = .offset(offset("bibleScrollPosition"))
            commentaryRestore = .offset(offset("commentaryScrollPosition"))
        case .verse:
            if let verse = versePosition {
                bibleRestore = .verse((verse as NSString).integerValue)
                bible.setVerseToShow((verse as NSString).integerValue)
            }
            versePosition = defaults.string(forKey: Defaults.commentaryVersePosition)
            if let verse = versePosition {
                commentaryRestore = commentary.verseRestore(
                    (verse as NSString).integerValue, of: ref
                )
                commentary.setVerseToShow((verse as NSString).integerValue)
            }
        case .none:
            // Paging — the only caller that passes `.none`. Each pane starts the new
            // chapter on a new scroll surface, the deferred one when it is drained
            // (its position keys are reset now, not then — see `deferRender`).
            bibleRestore = .chapterStart
            commentaryRestore = .chapterStart
        }

        // The pane that renders drops whatever it had deferred. This render is the
        // newer instruction, and a deferral left behind it is replayed over it the
        // next time the pane appears: the reader pages on, switches away and back,
        // and is returned — `lastRef` included — to the chapter they had left.
        let polledPane: ReaderPaneModel?
        switch polling {
        case .bible:
            polledPane = bible
            bible.refToShow = nil
            bible.pendingRestore = nil
            bible.render(ref: ref, restore: bibleRestore)
            commentary.deferRender(of: ref, restore: commentaryRestore)
        case .commentary:
            polledPane = commentary
            commentary.refToShow = nil
            commentary.pendingRestore = nil
            commentary.render(ref: ref, restore: commentaryRestore)
            bible.deferRender(of: ref, restore: bibleRestore)
        case .none:
            polledPane = nil
            bible.deferRender(of: ref, restore: bibleRestore)
            commentary.deferRender(of: ref, restore: commentaryRestore)
        }

        // `mode`'s `didSet` drains a pane when it APPEARS; this drains one that is
        // already showing. Nothing else would: a deferral handed to the pane on
        // screen waits for the reader to switch away and back, with the old chapter
        // on screen under the new one's title until they do. Most callers poll the
        // pane on screen and never get here. A bookmark change and a reset poll the
        // Bible whichever pane is showing.
        if activePane !== polledPane {
            activePane.applyPendingWork()
        }

        var bibleVerse = bibleVersePosition ?? "1"
        var commentaryVerse = versePosition ?? "1"
        switch position {
        case .scroll:
            commentaryVerse = defaults.string(
                forKey: Defaults.commentaryVersePosition
            ) ?? "1"
        case .verse:
            break
        case .none:
            bibleVerse = "1"
            commentaryVerse = "1"
        }

        let refString = PSModuleController.createRefString(ref) ?? ""
        let controller = PSModuleController.default()
        if controller?.primaryBibleName != nil {
            bible.setTitle("\(refString):\(bibleVerse)")
        }
        if controller?.primaryCommentaryName != nil {
            commentary.setTitle("\(refString):\(commentaryVerse)")
        }

        updateChapterButtonState()
        activePane.prepareNeighbours()
    }

    /// The three-way next/previous enablement. Both panes get the same state,
    /// because both navigate the same versification.
    private func updateChapterButtonState() {
        let current = PSModuleController.getCurrentBibleRef()
        let atLast = current == PSModuleController.getLastRefAvailable()
        let atFirst = current == PSModuleController.getFirstRefAvailable()
        for pane in [bible, commentary] {
            pane.chrome.isNextEnabled = !atLast
            pane.chrome.isPreviousEnabled = !atFirst
        }
    }

    func redisplay(pane mode: ReadingMode, restore position: RestorePositionType) {
        let pane = mode == .bible ? bible : commentary
        pane.refToShow = nil
        pane.pendingRestore = nil
        displayChapter(
            PSModuleController.getCurrentBibleRef(),
            polling: mode == .bible ? .bible : .commentary,
            restore: position
        )
    }

    /// Switches which pane is showing for an inbound `sword://` route, dropping
    /// whatever that pane had deferred first.
    ///
    /// **`mode`'s `didSet` drains the target pane's deferral, and for a routed
    /// switch that deferral is stale by construction** (it is the chapter the user
    /// was already on). Draining it would render the previous chapter and rewrite
    /// `lastRef` back to it, under both `HistoryStore.addEntry` and the
    /// `redisplayPrimary*` observer. The redisplay that follows re-renders the
    /// persisted ref anyway, so nothing is lost.
    ///
    /// `verseToShow` is cleared too: otherwise `applyPendingWork`'s third branch
    /// would scroll the outgoing document and persist a verse from the wrong
    /// chapter.
    ///
    /// The user's own Bible/commentary picker writes `mode` directly and wants the
    /// drain — which is why this clears at the CALL SITE and not in `didSet`.
    ///
    /// **An inbound route also ends the search highlight**, in both panes. This
    /// is the one place a bookmark, a history row and every `sword://` link pass
    /// through on their way out of the chapter a search result was opened in. It
    /// ends even when the route is to the chapter already showing: `lastRef` has
    /// been rewritten by the time this runs, so there is nothing left to compare
    /// against. A search result arrives by this route too, which is why its own
    /// terms go on AFTER the open — see `openSearchResult`.
    func showRoutedMode(_ newMode: ReadingMode) {
        clearSearchHighlight()
        let pane = newMode == .bible ? bible : commentary
        pane.refToShow = nil
        pane.pendingRestore = nil
        pane.setVerseToShow(0)
        mode = newMode
        // A pane that has never rendered (only ever the commentary pane, before its
        // first visit) would otherwise be shown EMPTY until the `.redisplayPrimary*`
        // observer runs a runloop turn later. Rendering the persisted ref here is
        // safe because `ReadingStateStore.persist` has already run: this is the
        // route's own chapter.
        if pane.document.verses.isEmpty {
            pane.render(
                ref: PSModuleController.getCurrentBibleRef(),
                restore: .none
            )
        }
        // After that render, which leaves the pane at the top of the chapter.
        pane.leaveSummary()
    }

    /// A font or font-size change (`resetBibleAndCommentaryView`, posted by
    /// `SettingsModel.onReadingAppearanceChanged`): re-render the pane the user is
    /// on, and leave the other one's deferral alone.
    ///
    /// Polls the ACTIVE pane so that it is the only one rendered. Polling the
    /// other would still reach this one — `displayChapter` drains a deferral
    /// handed to the pane on screen — but would render the hidden pane as well,
    /// for a change the reader cannot see there yet.
    ///
    /// The size slider asks for one at every step, each while the one before it
    /// is still landing, so each goes back to the verse that one was for
    /// (`ReaderPaneModel.keepLandingVerse`).
    ///
    /// Not `private` so that a test can call it, as below.
    func redisplayWithDefaults() {
        savePositions()
        activePane.keepLandingVerse()
        redisplay(pane: mode, restore: .verse)
    }

    /// A bookmark change re-renders the Bible pane at its current SCROLL offset,
    /// not its verse — the user has not navigated, only recoloured. The highlight
    /// is a property of the document, so re-rendering both adds and removes it.
    /// This is the ONLY `bookmarksChanged` re-render.
    ///
    /// It polls the Bible even when the commentary is showing (a bookmark edited
    /// in the Library). `displayChapter` then re-renders the commentary as well,
    /// at its own offset, rather than leaving it a deferral it would not drain.
    ///
    /// **Unless the Bible owes a render.** It is hidden then, and it reads the
    /// bookmarks when it drains. Polling it here would spend the chapter start or
    /// the verse it owes on its offset key, which is where it was last LEFT —
    /// after a page turn that is 0, which does not scroll, so the Bible would
    /// show the new chapter wherever its scroll view sat in the old one. The pane
    /// on screen is polled instead, and `deferRender` keeps what the Bible owes.
    ///
    /// Not `private` so that a test can call it: posting `bookmarksChanged` on the
    /// shared centre would reach the host app's own workspace as well.
    func redisplayAfterBookmarksChange() {
        savePositions()
        redisplay(pane: bible.refToShow == nil ? .bible : mode, restore: .scroll)
    }

    // MARK: Chapter paging

    /// Both directions restore NO position, i.e. land at the START of the chapter
    /// they move to. The verse-position defaults hold the verse in the chapter
    /// being LEFT, so restoring one here lands on a wrong verse.
    func nextChapter() {
        page(forward: true)
    }

    func previousChapter() {
        page(forward: false)
    }

    /// A chapter swipe on the reader: the same paging as the chevron buttons,
    /// under the same enablement.
    ///
    /// The chevrons are disabled at Genesis 1 / Revelation 22 and when the
    /// commentary pane has no module, so `page(forward:)` is never reached there.
    /// A swipe has no disabled state, so it is gated on the same flags — otherwise
    /// a swipe that goes nowhere would still clear the search highlight.
    ///
    /// Returns whether the chapter changed. A swipe's haptic is the only
    /// confirmation it gets, so it must not fire for a swipe that went nowhere.
    @discardableResult
    func page(_ swipe: ChapterSwipe) -> Bool {
        let chrome = activePane.chrome
        switch swipe {
        case .next:
            guard chrome.isNextEnabled else { return false }
            return page(forward: true)
        case .previous:
            guard chrome.isPreviousEnabled else { return false }
            return page(forward: false)
        }
    }

    @discardableResult
    private func page(forward: Bool) -> Bool {
        // Paging away from a search result's chapter ends that result's highlight;
        // otherwise it follows the reader through every later chapter. In both
        // panes: the one that is not showing follows to the new chapter through
        // its deferral, and drew it with its own terms when it was next shown.
        clearSearchHighlight()
        // No position is restored on EITHER pane, so a verse scroll armed before
        // the page turn is spent on both. The pane that is not on screen spends
        // its own when it drains the chapter start it is handed below — but a
        // load that polls it first renders it where it stands, and at an offset
        // the armed verse survived to fire when the pane was next shown.
        bible.setVerseToShow(0)
        commentary.setVerseToShow(0)
        let current = PSModuleController.getCurrentBibleRef()
        let boundary = forward
            ? PSModuleController.getLastRefAvailable()
            : PSModuleController.getFirstRefAvailable()
        guard current != boundary else { return false }

        // Before the controller writes the verse keys for the chapter it turns to.
        savePositions()
        guard let controller = PSModuleController.default(),
              let ref = forward
                ? controller.setToNextChapter()
                : controller.setToPreviousChapter() else {
            return false
        }

        // Only the pane on screen turns a page. The other one is handed the same
        // chapter start, but drains it when it next appears, without the slide.
        activePane.notePageTurn(forward: forward)
        displayChapter(
            ref,
            polling: mode == .bible ? .bible : .commentary,
            restore: .none
        )
        session?.library.recordHistory(mode: mode)
        return true
    }

    // MARK: Tab reselect

    /// A tap on the Read tab while Read is selected. Only the pane on screen
    /// moves and only its position keys are written: the other pane keeps its
    /// place, and whatever it owes, for when it is next shown.
    func returnToTopOfChapter() {
        activePane.scrollToChapterTop()
    }

    // MARK: Reference selection

    /// Applies a book/chapter/verse selection from the reference picker.
    ///
    /// The same-chapter fast path is preserved: selecting a verse in the chapter
    /// already on screen scrolls both panes rather than re-rendering, which is
    /// the difference between an instant jump and a visible reload.
    ///
    /// **Only a pane that has rendered the chapter is scrolled.** One that still
    /// owes it (`refToShow` — the commentary after any Bible navigation, and
    /// always straight after launch) is holding the chapter it last showed, or
    /// nothing. Scrolling that moved a document about to be replaced, and a
    /// pending ref outranks everything when the pane drains, so it then opened
    /// this chapter wherever its old deferral said, under a title naming the
    /// verse picked. Its deferral is re-aimed at the verse instead, through
    /// `deferRender`, so a page turn it still owes is kept for verse 1.
    ///
    /// Both paths write both verse keys. On the fast path nothing else would
    /// until a scroll moved the view, and every later `.verse` load reads them.
    func selectReference(bookName: String, chapter: Int, verse: Int) {
        let ref = "\(bookName) \(chapter)"
        let verseString = "\(verse)"
        let controller = PSModuleController.default()
        let defaults = UserDefaults.standard
        savePositions()
        defaults.set(verseString, forKey: Defaults.bibleVersePosition)
        defaults.set(verseString, forKey: Defaults.commentaryVersePosition)

        if PSModuleController.getCurrentBibleRef() == ref {
            for pane in [bible, commentary] {
                if let owed = pane.refToShow {
                    pane.deferRender(of: owed, restore: .verse(verse))
                } else {
                    pane.scrollToVerse(verse)
                }
            }
            if controller?.primaryBibleName != nil {
                bible.setTitle("\(ref):\(verseString)")
            }
            if controller?.primaryCommentaryName != nil {
                commentary.setTitle("\(ref):\(verseString)")
            }
            return
        }

        // Another chapter, so a search result's highlight ends here. The path
        // above is a scroll within the result's own chapter, and keeps it.
        clearSearchHighlight()
        displayChapter(
            ref,
            polling: mode == .bible ? .bible : .commentary,
            restore: .verse
        )
        session?.library.recordHistory(mode: mode)
    }

    /// Opens a reference chosen in the Library or Search workspace. Routed
    /// through the same `sword://` path the URL router uses, so a bookmark, a
    /// history row and an external link all take one code path.
    func openLibraryReference(_ reference: String, module: String?) {
        var components = URLComponents()
        components.scheme = "sword"
        components.host = module
        components.path = "/\(reference)"
        guard let url = components.url else { return }
        session?.open(url)
    }

    // MARK: Study surfaces

    func showStudyPopup(_ content: PSInfoPopupContent) {
        studyPopup = StudyPopup(content: content)
    }

    /// One popup offering each of `entries`, opening on the last
    /// (`StudyPopup`). `entries` must not be empty.
    func showStudyPopup(entries: [PSInfoPopupContent]) {
        studyPopup = StudyPopup(entries: entries)
    }

    /// An original word's popup, with the entries it has, if any.
    func showStudyPopup(word: TappedOriginalWord, entries: [PSInfoPopupContent]) {
        studyPopup = StudyPopup(word: word, entries: entries)
    }

    func presentVerseMenu(verse: Int) {
        let chapterRef = PSModuleController.createRefString(
            PSModuleController.getCurrentBibleRef()
        ) ?? ""
        verseMenuTarget = VerseMenuTarget(verse: verse, chapterRef: chapterRef)
    }

    /// What the verse menu's Copy Hebrew or Copy Greek copies, and which of the
    /// two it is; nil while the reader is not showing the original words.
    func originalText(
        for target: VerseMenuTarget
    ) -> (script: InterlinearChapter.Script, text: String)? {
        guard let interlinear = bible.interlinear,
              let words = interlinear.words[target.verse] else { return nil }
        return (interlinear.script, InterlinearText.copied(
            words, reference: "\(target.chapterRef):\(target.verse)"
        ))
    }

    func addBookmark(for target: VerseMenuTarget) {
        bookmarkDraft = BookmarkDraft(
            chapterRef: target.chapterRef,
            verse: "\(target.verse)"
        )
    }

    /// The verse menu's "show in commentary" action: carry the verse across and
    /// switch panes.
    ///
    /// **The verse is carried in `pendingRestore`, not only in `verseToShow`.** The
    /// commentary pane's `refToShow` is always set here (every Bible-polled
    /// `displayChapter` defers into it), and a pending ref outranks a pending
    /// verse in `applyPendingWork`, so `verseToShow` alone would be silently
    /// dropped. Branch 1 re-renders the same chapter and applies `.verse(verse)`;
    /// branch 2 (nothing deferred) scrolls without re-rendering.
    ///
    /// `setVerseToShow` is NOT also called: the line below arms branch 2, which
    /// outranks branch 3, so it would be dead.
    func showInCommentary(verse: Int) {
        commentary.pendingRestore = .verse(verse)
        mode = .commentary
        session?.selectedWorkspace = .read
    }

    /// "Find all occurrences" from a Strong's popup: dismiss the popup, seed the
    /// Search workspace with a Strong's query, and switch to it. There is no
    /// second sheet presentation, which avoids the iOS 27 floating-tab-bar
    /// AnimationKit assertion a sheet-over-sheet transition triggers.
    func startStrongsSearch(_ term: String) {
        guard !term.isEmpty else { return }

        studyPopup = nil
        savedSearchResultsMode = mode
        // Drive the search model DIRECTLY. `SearchView.configure(...)` runs once
        // per launch (guarded by `@State configured`), so a seeded item would only
        // work for the first Strong's search and show stale results after.
        //
        // `savedSearchHistoryItem` is deliberately NOT set: it is the reader's
        // memory of the last search, written when the user leaves the search
        // workspace; pre-loading an unrun query would restore a resultless item.
        session?.search.startStrongsQuery(
            term,
            currentBookName: currentSearchBookName
        )
        session?.selectedWorkspace = .search
    }

    /// "Open in Dictionary" from a study popup: the popup goes, and the Library
    /// shows the entry on its own page.
    func openInDictionary(_ entry: LexiconEntryID) {
        studyPopup = nil
        session?.showInDictionary(entry)
    }

    /// What the edit menu's Search looks for with `selection` of `text` selected
    /// (`ReaderTextSelection.current`), or nil when the menu should not offer it.
    ///
    /// Nil for a selection outside the chapter, for one with no word in it, and
    /// for words of more than one verse, which flowing text allows. The index
    /// has a row per verse, so a phrase that runs from one verse into the next
    /// is in none of them. A selection that only takes in the next verse's
    /// number is still one verse's words.
    func searchInput(forSelection selection: Range<Int>, of text: String) -> String? {
        let inputs = activePane.selectedWords(selection, of: text)?
            .compactMap(PSSearchQuery.input(findingWords:)) ?? []
        return inputs.count == 1 ? inputs[0] : nil
    }

    /// The edit menu's Search: looks for `input` (`searchInput(forSelection:of:)`)
    /// in the module of the pane it was selected in, and shows Search.
    func searchSelection(_ input: String) {
        savedSearchResultsMode = mode
        // Directly, as `startStrongsSearch` does: `configure(...)` runs once.
        session?.search.startTextQuery(input, module: activePane.moduleName)
        session?.selectedWorkspace = .search
    }

    /// Highlights the search terms in the pane that produced the results,
    /// wherever the query would match them (`PSSearchQuery.highlightRanges`). The terms are pane state applied while rendering, so they
    /// cannot drift from the content; clear by assigning an empty list.
    ///
    /// Takes the term LIST from `SearchModel.highlightTerms` — the query's own
    /// terms: an all/any-words query's words, a quoted phrase whole, the words
    /// Fuzzy ran as prefixes marked as such — which is **empty** for a Strong's
    /// search (the matched text is a lemma, not text present in the verse).
    /// A Strong's search hands over its numbers instead
    /// (`SearchModel.highlightStrongsNumbers`), and the pane marks the words
    /// each one tags (`ReaderPaneModel.searchHighlightStrongs`).
    ///
    /// **Not the way to open a result** — that is `openSearchResult`, which owns
    /// the order. A routed open ends the highlight in both panes, so terms set
    /// before one are wiped by it.
    func highlightSearchTerms(_ terms: [SearchHighlightTerm],
                              strongsNumbers: [String] = [],
                              mode: ReadingMode) {
        let pane = mode == .bible ? bible : commentary
        pane.searchHighlightTerms = terms.filter { !$0.tokens.isEmpty }
        pane.searchHighlightStrongs = strongsNumbers
    }

    /// Ends the search highlight in both panes.
    ///
    /// A result's highlight belongs to the chapter it was opened in, and every way
    /// of leaving that chapter ends it: a page turn, the reference picker, an
    /// inbound route (a bookmark, a history row, a `sword://` link, the next
    /// search result) and a reset. Drawing the SAME chapter again — a font change,
    /// a display toggle, a bookmark edit, the Bible/commentary picker — keeps it:
    /// `render` carries the terms across.
    ///
    /// BOTH panes, because the pane that is not showing follows to the new chapter
    /// through its deferral, and would draw it with its own terms when next shown.
    ///
    /// A Strong's result's numbers end with the terms, by every one of the same
    /// ways out: they are the same highlight.
    func clearSearchHighlight() {
        bible.searchHighlightTerms = []
        commentary.searchHighlightTerms = []
        bible.searchHighlightStrongs = []
        commentary.searchHighlightStrongs = []
    }

    // MARK: Search hand-off

    /// Opens a search result and highlights its terms in the pane that produced
    /// it.
    ///
    /// **The terms go on AFTER the open, and that order is the whole method.** The
    /// open is a route like any other, so it ends whatever highlight was showing
    /// (`showRoutedMode`); assigning the terms then re-highlights the chapter it
    /// rendered. The other way round, the open wipes the terms it was handed and
    /// the result opens unhighlighted — with nothing failing, which is how the
    /// highlighter went without a caller for as long as it did. Pinned by
    /// `testASearchResultsTermsGoOnAfterTheOpenThatEndsThePreviousHighlight`.
    ///
    /// A reference the router rejects opens nothing, and its terms still land on
    /// the chapter showing, as they always have.
    ///
    /// `strongsNumbers` is a Strong's search's half of the same thing
    /// (`SearchModel.highlightStrongsNumbers`): no terms, and the numbers whose
    /// words the result's row marked, which the chapter then marks wherever
    /// they stand. Empty for a text search. Pinned, with its order, by
    /// `testAStrongsResultMarksTheWordsItsNumberTagsInTheChapterItOpens`.
    func openSearchResult(
        _ reference: String,
        module: String,
        terms: [SearchHighlightTerm],
        strongsNumbers: [String],
        mode: ReadingMode
    ) {
        openLibraryReference(reference, module: module)
        highlightSearchTerms(terms, strongsNumbers: strongsNumbers, mode: mode)
    }

    /// The module choices the search workspace offers — the two readable modules,
    /// in pane order.
    var searchModuleChoices: [SearchModuleChoice] {
        let controller = PSModuleController.default()
        var choices: [SearchModuleChoice] = []
        if let bibleName = controller?.primaryBibleName {
            choices.append(SearchModuleChoice(id: bibleName, kind: .bible))
        }
        if let commentaryName = controller?.primaryCommentaryName {
            choices.append(
                SearchModuleChoice(id: commentaryName, kind: .commentary)
            )
        }
        return choices
    }

    /// The module search should preselect: whichever pane the reader is on.
    var preferredSearchModule: String? {
        mode == .bible
            ? PSModuleController.default()?.primaryBibleName
            : PSModuleController.default()?.primaryCommentaryName
    }

    /// The book name for the "current book" search scope, taken off `lastRef` by
    /// dropping the trailing chapter number.
    var currentSearchBookName: String? {
        guard let reference = PSModuleController.getCurrentBibleRef(),
              let lastSpace = reference.range(of: " ", options: .backwards) else {
            return nil
        }
        return String(reference[..<lastSpace.lowerBound])
    }

    /// The search-history item to restore when the search workspace opens.
    ///
    /// An item whose results belong to the pane now on screen is restored WITH its
    /// results; an item from the other pane is restored as a query only (and
    /// consumed, so it does not come back a third time).
    func searchHistoryItemToRestore() -> PSSearchHistoryItem? {
        if savedSearchResultsMode == mode,
           let item = savedSearchHistoryItem,
           item.results != nil {
            return item
        }
        if let item = savedSearchHistoryItem,
           item.searchTerm != nil
            || (item.searchTermToDisplay?.count ?? 0) > 0 {
            savedSearchHistoryItem = nil
            return item
        }
        return nil
    }

    // MARK: Size changes

    func prepareForSizeChange() {
        bible.prepareForSizeChange()
        commentary.prepareForSizeChange()
    }

    func restoreAfterSizeChange(widthChanged: Bool) {
        bible.restoreAfterSizeChange(widthChanged: widthChanged)
        commentary.restoreAfterSizeChange(widthChanged: widthChanged)
    }
}
