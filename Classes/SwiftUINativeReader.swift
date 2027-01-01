//
//  SwiftUINativeReader.swift
//  PocketSword
//
//  The native reading surface. `ChapterTextView` renders a `ChapterDocument`
//  (see `PSChapterDocument.swift`) into a `ScrollView` + `LazyVStack` of `Text`
//  views built from `AttributedString`.
//
//  ── Edge-to-edge ──────────────────────────────────────────────────────────
//
//  The chapter must SCROLL UNDER the chrome, not stop at it, without any line
//  being hidden at rest:
//
//      .contentMargins(.all, insets, for: .scrollContent)        // content inset
//      .ignoresSafeArea(edges: .vertical)                        // full-height view
//
//  The scroll VIEW is full-height, so text flows beneath the translucent bars;
//  the scroll CONTENT carries the safe-area insets. Dropping either one either
//  hides text behind the floating tab bar or letterboxes the reader.
//  `contentMargins` also provides the scroll room past the bottom chrome.
//
//  The side gutter is a content margin too, NOT padding inside the content. The
//  scroll view re-anchors to a row whenever lazy row heights settle, and it
//  aligns the row's leading edge with the content's. With the gutter as padding
//  that edge sat a gutter's width in, so the chapter could come to rest shifted
//  left by the gutter, flush against the screen edge (measured after paging: 1
//  chevron page in 120). As a margin, the aligned position IS the resting one.
//
//  ── Prose vs verse-per-line ───────────────────────────────────────────────
//
//  With the per-module verse-per-line pref OFF verses flow together as prose
//  with superscript numbers inline and a space between verses, breaking at the
//  KJV's pilcrows. With it ON (the default: an absent pref reads as on), each
//  verse is its own row. See `ChapterParagraph`.
//
//  With Interlinear on, each verse is its own row whatever that pref says, with
//  its Hebrew or Greek words under it (`SwiftUIInterlinearView.swift`).
//
//  ── Scroll position: identity, not pixels ─────────────────────────────────
//
//  `ScrollPosition(id:)` addresses a verse by identity and
//  `onScrollGeometryChange` reports where the reader is. Rotation needs no
//  re-measure, and there is no polling; the visible verse is tracked directly.
//

import SwiftUI

// MARK: - Rendering the document

/// Turns `ChapterDocument` values into `AttributedString`s.
///
/// Kept separate from the views so the mapping from a run's style to its
/// presentation is one place, and so it can be exercised without a view host.
enum ChapterTextRenderer {

    /// Styling inputs the reader supplies: one global font and size, resolved once
    /// per render.
    struct Style {
        var fontName: String
        var fontSize: CGFloat
        /// `createHTMLString`'s `line-height`: 1.4 on iPhone, 1.6 on iPad.
        var lineSpacingMultiple: CGFloat

        /// The search terms to highlight, each marked where the query matched it
        /// (`PSSearchQuery.highlightRanges(of:in:)`). Empty for a Strong's search,
        /// where the match is a lemma rather than text present in the verse: its
        /// words are marked on the document instead (`ChapterVerse.strongsMarks`).
        var highlightTerms: [SearchHighlightTerm] = []

        /// Resolve from the same defaults keys the HTML shell used, so a font
        /// chosen in Settings applies identically.
        static func current() -> Style {
            let defaults = UserDefaults.standard
            // A saved name the system cannot supply renders as an absent key
            // renders, in the default face; the stored value is left alone. See
            // `StudyFonts.resolved`.
            let name = StudyFonts.resolved(
                defaults.object(forKey: Defaults.fontNamePreference) as? String
            )
            let size = defaults.integer(forKey: Defaults.fontSizePreference)
            return Style(
                fontName: name,
                // The absent-key fallback is ONE constant, shared with
                // `SettingsStore.snapshot()` / `ensureFontSizeDefault()` (the Settings
                // slider's value). `LaunchCoordinator.resetPreferences()` removes the key
                // and nothing re-materializes it, so separate fallbacks would disagree.
                fontSize: CGFloat(size == 0 ? AppConstants.defaultFontSize : size),
                lineSpacingMultiple: UIDevice.current.userInterfaceIdiom == .phone
                    ? 1.4
                    : 1.6
            )
        }

        /// `current()`, for a view body that has to follow a Settings change.
        ///
        /// `current()` reads `UserDefaults`, which SwiftUI does not track: a body
        /// that resolves its style that way does not depend on the font, and picks
        /// up a change only if something else happens to re-run it. The reader is
        /// told by notification and re-renders. A view that stays up behind
        /// Settings (an open Library dictionary entry) is told nothing.
        ///
        /// **The two reads are the subscription, and they are all this adds.** They
        /// look unused; drop one and the calling body no longer depends on that
        /// setting, silently. The values still come from `current()`, so there is
        /// one resolver, fallbacks included. That is safe because `SettingsModel`
        /// saves a new value inside its setter, before SwiftUI re-evaluates
        /// anything.
        @MainActor
        static func current(observing settings: SettingsModel) -> Style {
            _ = settings.fontName
            _ = settings.fontSize
            return current()
        }
    }

    /// What a verse's number label reads. `verseLabel` draws it, and
    /// `ReaderPaneModel.selectedWords` steps over it.
    static func verseLabelText(_ number: Int) -> String {
        "\(number)\u{202F}"
    }

    /// The verse number as a superscript label (75% size, semibold, body colour).
    ///
    /// `tappable` carries the verse-menu link. It is false on a commentary:
    /// tapping a commentary verse number has never done anything.
    static func verseLabel(_ number: Int, style: Style,
                           tappable: Bool = false) -> AttributedString {
        // A trailing NARROW NO-BREAK SPACE (U+202F): the number never touches the
        // first word, and never parts from it either.
        //
        // It was a hair space (U+200A), which a line may break after. In flowing
        // prose that was the only place to break near a verse boundary, so a verse
        // that began a new line left its number at the end of the line above: 133
        // of 1,655 numbers over real KJV paragraphs (MEASURED, CoreText). With
        // U+202F, and the space `flowedPieces` puts between verses to break at
        // instead, none. A hair space plus a word joiner (U+2060) keeps the old
        // width exactly but still stranded 2. U+202F is the wider gap: 3.0 pt
        // against 1.25 pt at the default size, both from a fallback font (Georgia
        // has neither glyph).
        var label = AttributedString(verseLabelText(number))
        // 0.75 and SEMIBOLD (not 0.7 regular): at 12pt in flowing prose, colour
        // alone does not distinguish a verse number from a grey Strong's marker, and
        // the chapter reads as one run of superscripts. Weight separates them
        // structurally, which also works for users who cannot tell the greys apart.
        label.font = .custom(style.fontName, size: style.fontSize * 0.75)
            .weight(.semibold)
        label.baselineOffset = style.fontSize * 0.32
        label.foregroundColor = .primary
        if tappable, let url = InlineLink.verseMenu(verse: number).url {
            label.link = url
        }
        return label
    }

    /// One verse's text: its runs, its bookmark highlight, and any search jacket.
    ///
    /// **The order is load-bearing: bookmark colour FIRST, search jacket over the
    /// top**, so yellow paints over the bookmark colour on the matching words only.
    /// Painting the bookmark colour over the finished string would repaint the whole
    /// verse and erase every match. It lives here rather than in the two row views
    /// so there is one copy and one order. The word a tap has just landed on
    /// (`flash`, `ReaderPaneModel.flashedStrongsWord`) goes over all of them.
    static func text(for verse: ChapterVerse, style: Style,
                     flashing flash: Int? = nil) -> AttributedString {
        var out = attributed(runs: verse.runs, style: style)
        // Underlined Words' links go on first: the bookmark colour and the
        // jackets paint over them as over any text.
        linkStrongsWords(verse.strongsWords, in: &out)
        if let colour = verse.highlightColour,
           let background = Color(bookmarkRGBAString: colour),
           let last = out.characters.lastIndex(where: { !$0.isWhitespace }) {
            // One background from the verse's first character to its last visible
            // one, where the HTML had a span per block element.
            //
            // NOT over a trailing space. A verse that ends in Christ's words ends
            // in the red-letter span's own space (1,865 of the KJV's 2,038 spans
            // close at the end of their record), and the last verse of every
            // chapter ends in one of the record's. In flowing prose that space is
            // the gap before the next verse number — `flowedPieces` adds none
            // after it — so, painted, it carried the bookmark's colour up to the
            // number where every other verse's stops at its last word.
            let painted = out.startIndex..<out.characters.index(after: last)
            out[painted].backgroundColor = background
            out[painted].foregroundColor = .black
        }
        let terms = style.highlightTerms.filter { !$0.tokens.isEmpty }
        if !terms.isEmpty {
            applyHighlights(terms, over: verse.runs, to: &out)
        }
        // A Strong's result's words: the same jacket, over the bookmark colour
        // for the same reason.
        jacket(verse.strongsMarks, in: &out)
        flashStrongsWord(flash, among: verse.strongsWords, in: &out)
        return out
    }

    /// A verse on a row of its own: its number, a space and its text. The intro
    /// has no number.
    static func labelledVerse(_ verse: ChapterVerse, style: Style, tappable: Bool,
                              flashing flash: Int? = nil) -> AttributedString {
        var out = AttributedString()
        if !verse.isIntro {
            out += verseLabel(verse.number, style: style, tappable: tappable)
            out += AttributedString(" ")
        }
        out += text(for: verse, style: style, flashing: flash)
        return out
    }

    /// The words of `runs` inside `selection`, with the Strong's, morph and
    /// footnote markers left out. `start` is where the runs begin in the text
    /// that was selected from; both are counted in unicode scalars, as
    /// `searchableWords(of:)` counts them.
    static func words(of runs: [InlineRun], startingAt start: Int,
                      in selection: Range<Int>) -> String {
        var words = String.UnicodeScalarView()
        var offset = start
        for run in runs {
            let scalars = run.text.unicodeScalars
            let span = offset..<(offset + scalars.count)
            offset = span.upperBound
            let selected = span.clamped(to: selection)
            guard !run.isMarker, !selected.isEmpty else { continue }
            words.append(contentsOf: scalars.dropFirst(selected.lowerBound - span.lowerBound)
                .prefix(selected.count))
        }
        return String(words)
    }

    /// A flowing paragraph's verses, one piece per verse: its number, its text, and
    /// the space between it and the next.
    ///
    /// **The space is the engine's.** Its prose branch ended every entry with a
    /// newline (`<a class="verse">2</a>And the earth…\n`), which a browser showed as
    /// a space: `the earth. ²And the earth`. Joined with nothing between them, the
    /// verses read `the earth.²And`.
    ///
    /// The space is appended to the verse it follows, where the engine had it, and
    /// only after `text(for:style:)` has returned, so no bookmark colour and no
    /// search jacket covers it. A verse that already ends in a space keeps its own
    /// instead (the guard below), and `text(for:style:)` leaves a trailing space
    /// out of the bookmark colour for the same reason. The gap after the number
    /// does not break (see `verseLabel`), which leaves this space as the one place
    /// a line can break at a verse boundary: a number goes to the next line with
    /// its verse.
    ///
    /// Here rather than in `ParagraphRow` so the join can be read without a view
    /// host. Pinned by `testFlowedVersesAreSpacedAndNumbersStayWithTheirVerse`.
    static func flowedPieces(
        for paragraph: ChapterParagraph, style: Style, tappable: Bool,
        flashing flash: Int? = nil
    ) -> [(verse: Int, text: AttributedString)] {
        var pieces: [(verse: Int, text: AttributedString)] = []
        for verse in paragraph.verses {
            var piece = AttributedString()
            if !verse.isIntro {
                piece += verseLabel(verse.number, style: style, tappable: tappable)
            }
            // The bookmark highlight is applied UNDER the search jacket — see
            // `text(for:style:)`.
            piece += text(for: verse, style: style, flashing: flash)
            pieces.append((verse: verse.number, text: piece))
        }
        var gap = AttributedString(" ")
        gap.font = .custom(style.fontName, size: style.fontSize)
        for index in pieces.indices.dropLast() {
            // None after a piece with nothing in it (an intro that is only its
            // heading), and no second one after a piece that already ends in a space
            // (a verse that ends in Christ's words ends with the span's own).
            guard let last = pieces[index].text.characters.last,
                  !last.isWhitespace else { continue }
            pieces[index].text += gap
        }
        return pieces
    }

    /// A verse's words as the search highlight reads them: every run that is
    /// not a marker, joined with NOTHING between — and, for mapping a match
    /// back, each stretch's span in the words with where it starts in the
    /// rendered text (`attributed(runs:)`), all counted in unicode scalars.
    ///
    /// Nothing between, because a word can be two runs: "LORD" is a capital and
    /// three small ones. And no marker, because a marker's text is no word of
    /// the verse. The search matched the words of the store's plain text, and
    /// these cut into the same words for every verse of the Bible
    /// (`testTheReadersWordsAreTheWordsTheSearchMatched` reads `words` here).
    static func searchableWords(of runs: [InlineRun]) -> (
        words: String,
        stretches: [(inWords: Range<Int>, inText: Int)],
        renderedCount: Int
    ) {
        var words = ""
        var stretches: [(inWords: Range<Int>, inText: Int)] = []
        var wordsCount = 0
        var textCount = 0
        for run in runs where !run.text.isEmpty {
            let count = run.text.unicodeScalars.count
            if !run.isMarker {
                words += run.text
                stretches.append((inWords: wordsCount..<(wordsCount + count),
                                  inText: textCount))
                wordsCount += count
            }
            textCount += count
        }
        return (words, stretches, textCount)
    }

    /// Jacket each term in yellow (black text) wherever the query matched it.
    ///
    /// **Where that is, is not decided here.** `PSSearchQuery.highlightRanges`
    /// says, for the result row and for this alike: a term is the whole words
    /// the index holds for it, so `the` is not marked inside "there", and a
    /// word Fuzzy ran as a prefix is marked over every word that begins with it.
    /// A row and the chapter it opens mark the same words because they ask the
    /// same function.
    ///
    /// **The terms are matched against the verse's WORDS — its runs with the
    /// Strong's, morph and footnote markers left out — not against the rendered
    /// string.** The words are what the search matched and what its result row
    /// highlights. In the rendered string a marker follows nearly every word once
    /// Strong's is on (`beginning<07225> God`), so an exact phrase was never found
    /// there and the chapter opened with nothing highlighted; and a term could be
    /// found inside a marker's own text (`prep` in `(PREP)`).
    ///
    /// Each match is mapped back onto `text` one stretch of words at a time, so a
    /// marker inside a matched phrase is left as it was.
    ///
    /// `text` must be `attributed(runs:)` of the same runs, and the walk below
    /// MIRRORS it: one stretch of `run.text` per non-empty run, in order. Positions
    /// are counted in unicode scalars, because joining two runs can merge the
    /// Characters either side of the join but never the scalars. They become
    /// indices only at the point of use, so none is carried across a jacket: each
    /// jacket mutates the string, and an `AttributedString.Index` taken before a
    /// mutation is not promised to be valid after it.
    private static func applyHighlights(_ terms: [SearchHighlightTerm],
                                        over runs: [InlineRun],
                                        to text: inout AttributedString) {
        let (words, stretches, textCount) = searchableWords(of: runs)
        // Out of step with `attributed(runs:)`, a jacket would land on the wrong
        // letters or run off the end. No highlight is the better failure.
        guard textCount == text.unicodeScalars.count else {
            assertionFailure("applyHighlights is out of step with attributed(runs:)")
            return
        }
        jacket(
            renderedRanges(of: PSSearchQuery.highlightRanges(of: terms, in: words),
                           in: words, stretches: stretches),
            in: &text
        )
    }

    /// Ranges of a verse's `words` (`searchableWords(of:)`) moved to where
    /// they are in the rendered text, as unicode-scalar offsets: one range per
    /// stretch a range covers, so a marker inside a match is left out of it.
    ///
    /// `found` must be in reading order, which both of the highlighters'
    /// ranges are: each one's place is counted on from the one before, not
    /// from the start of the verse again.
    static func renderedRanges(
        of found: [Range<String.Index>],
        in words: String,
        stretches: [(inWords: Range<Int>, inText: Int)]
    ) -> [Range<Int>] {
        let scalars = words.unicodeScalars
        var ranges: [Range<Int>] = []
        var counted = scalars.startIndex
        var lower = 0
        for found in found {
            lower += scalars.distance(from: counted, to: found.lowerBound)
            counted = found.lowerBound
            let upper = lower + scalars.distance(from: found.lowerBound,
                                                 to: found.upperBound)
            for stretch in stretches
            where stretch.inWords.lowerBound < upper
                && stretch.inWords.upperBound > lower {
                // The part of the match inside this stretch, moved from its
                // place in the words to its place in the text.
                let first = max(lower, stretch.inWords.lowerBound)
                let last = min(upper, stretch.inWords.upperBound)
                let start = stretch.inText + first - stretch.inWords.lowerBound
                ranges.append(start..<(start + last - first))
            }
        }
        return ranges
    }

    /// Jacket `ranges` of `text` (unicode-scalar offsets) in yellow, black text.
    ///
    /// Indices are made at the point of use, one range at a time, and none is
    /// carried across a jacket: each jacket mutates the string, and an
    /// `AttributedString.Index` taken before a mutation is not promised to be
    /// valid after it. A range that runs off the end is a renderer out of step
    /// with the document, and nothing is jacketed.
    static func jacket(_ ranges: [Range<Int>], in text: inout AttributedString) {
        guard !ranges.isEmpty else { return }
        guard ranges.allSatisfy({ $0.lowerBound >= 0 }),
              let end = ranges.map(\.upperBound).max(),
              end <= text.unicodeScalars.count else {
            assertionFailure("a search jacket runs off the end of its text")
            return
        }
        let jacket = AttributeContainer()
            .backgroundColor(.yellow)
            .foregroundColor(.black)
        for range in ranges where !range.isEmpty {
            let start = text.index(text.startIndex,
                                   offsetByUnicodeScalars: range.lowerBound)
            let end = text.index(start, offsetByUnicodeScalars: range.count)
            text[start..<end].mergeAttributes(jacket)
        }
    }

    /// A text's words as `searchableWords(of:)` reads them, with where its
    /// Strong's markers stand among them: what a Strong's highlight finds a
    /// verse's tagged words by (`PSSearchQuery.strongsHighlightRanges`).
    ///
    /// The runs must have the numbers on, or there are no markers to find: the
    /// reader reads them from the chapter built that way, whatever it shows.
    static func strongsTaggedWords(of runs: [InlineRun]) -> PSStrongsTaggedWords {
        var markers: [Int: [String]] = [:]
        var wordsCount = 0
        for run in runs where !run.text.isEmpty {
            guard run.isMarker else {
                wordsCount += run.text.unicodeScalars.count
                continue
            }
            // As a word map writes the number: `H0430`, `G2316`. In the order
            // the markers stand, each once: the order a word's numbers are
            // offered in (`StudyPopup`).
            guard case .strongs(let type, let value)? = run.link else { continue }
            let prefix = type == "Hebrew" ? "H" : type == "Greek" ? "G" : nil
            if let prefix, markers[wordsCount]?.contains(prefix + value) != true {
                markers[wordsCount, default: []].append(prefix + value)
            }
        }
        return PSStrongsTaggedWords(words: searchableWords(of: runs).words,
                                    markers: markers)
    }

    /// `document` with its Strong's annotations put on it, both from one walk
    /// of each verse's word map (`PSSearchQuery.strongsWords`):
    ///
    ///  * the words a Strong's search result marks (`ChapterVerse.strongsMarks`,
    ///    `ChapterHeading.strongsMarks`) — every word in the chapter its verse's
    ///    word map tags with one of `numbers`, each at its own place;
    ///  * with `linkingWords`, every word the word map tags, linked to its
    ///    numbers (`strongsWords`): Underlined Words mode, or Invisible's
    ///    (`underliningWords` false) with no underline drawn.
    ///
    /// With no `numbers` and no `linkingWords`, the annotations come off.
    ///
    /// `tagged` is the same chapter built with the Strong's numbers on, which is
    /// `document` itself when they are shown: the markers are what a word is
    /// found by, and with the numbers hidden `document` has none. Its verses
    /// are matched to `document`'s by number, and a word by its place among a
    /// text's words, which showing the numbers does not move.
    ///
    /// A verse's canonical headings are read ahead of it, because that is where
    /// a Psalm's title is in its first verse's word map. They are its own until
    /// the prose layout hoists them onto the paragraph
    /// (`ChapterDocument.paragraphs`), which copies their annotations with them.
    ///
    /// `wordMaps` is keyed by verse (`PSContentReader.wordMaps`), and a verse's
    /// `number` is its slot in the chapter, which in a Bible is the verse: slot
    /// 0 is the intro, which has no word map.
    static func annotatingStrongs(highlighting numbers: Set<String>,
                                  linkingWords: Bool,
                                  underliningWords: Bool = true,
                                  wordMaps: [Int: String],
                                  taggedIn tagged: ChapterDocument,
                                  in document: ChapterDocument) -> ChapterDocument {
        var taggedVerses: [Int: ChapterVerse] = [:]
        if !numbers.isEmpty || linkingWords {
            for verse in tagged.verses { taggedVerses[verse.number] = verse }
        }
        // The texts of a verse a word map covers, in its order.
        func texts(of verse: ChapterVerse) -> [[InlineRun]] {
            verse.headings.filter(\.isCanonical).map(\.runs) + [verse.runs]
        }

        var annotated = document
        var nextWordID = 0
        for index in annotated.verses.indices {
            var verse = annotated.verses[index]
            verse.strongsMarks = []
            verse.strongsWords = []
            for heading in verse.headings.indices {
                verse.headings[heading].strongsMarks = []
                verse.headings[heading].strongsWords = []
            }
            if !verse.isIntro, let map = wordMaps[verse.number],
               let source = taggedVerses[verse.number] {
                let drawn = texts(of: verse).map { searchableWords(of: $0) }
                let found = PSSearchQuery.strongsWords(
                    wordMap: map,
                    taggedIn: texts(of: source).map { strongsTaggedWords(of: $0) },
                    in: drawn.map(\.words)
                )
                if found.count == drawn.count {
                    // Per text: the marks, and the links.
                    let annotations = zip(found, drawn).map { found, drawn in
                        // As `PSSearchQuery.strongsHighlightRanges` marks.
                        let marked = found.filter {
                            $0.line.isTagged(withAnyOf: numbers)
                        }
                        let marks = renderedRanges(
                            of: marked.map(\.range), in: drawn.words,
                            stretches: drawn.stretches
                        )
                        var links: [StrongsWordLink] = []
                        if linkingWords {
                            for word in found {
                                // One range per stretch of runs, and runs part
                                // inside a word ("L" + small "ORD"): put back
                                // together where nothing stands between them, so
                                // a link is parted only by a marker inside it.
                                var pieces: [Range<Int>] = []
                                for range in renderedRanges(
                                    of: [word.range], in: drawn.words,
                                    stretches: drawn.stretches
                                ) {
                                    if let last = pieces.last,
                                       last.upperBound == range.lowerBound {
                                        pieces[pieces.count - 1] = last.lowerBound..<range.upperBound
                                    } else {
                                        pieces.append(range)
                                    }
                                }
                                let id = nextWordID
                                nextWordID += 1
                                links += pieces.map {
                                    StrongsWordLink(range: $0, numbers: word.numbers,
                                                    isUnderlined: underliningWords,
                                                    id: id)
                                }
                            }
                        }
                        return (marks: marks, links: links)
                    }
                    var segment = 0
                    for heading in verse.headings.indices
                    where verse.headings[heading].isCanonical {
                        verse.headings[heading].strongsMarks = annotations[segment].marks
                        verse.headings[heading].strongsWords = annotations[segment].links
                        segment += 1
                    }
                    verse.strongsMarks = annotations[segment].marks
                    verse.strongsWords = annotations[segment].links
                }
            }
            annotated.verses[index] = verse
        }
        return annotated
    }

    /// Link each of `words` (`ChapterVerse.strongsWords`) in `text`, which is
    /// `attributed(runs:)` of the runs they were found in, and underline those
    /// that are drawn underlined (`StrongsWordLink.isUnderlined`: Underlined
    /// Words' are, Invisible's are not).
    ///
    /// **Applied straight after `attributed(runs:)`, before the bookmark colour
    /// and the search jacket**, which paint over it as they paint over any text.
    ///
    /// A link with no colour of its own is drawn in the tint, so each part of a
    /// word that has none gets the body colour; a part that has one keeps it:
    /// Christ's words stay red and the translators' supplied italics grey. The
    /// underline is grey whatever the text's colour, a lighter mark than the
    /// text so a page of tagged words still reads as text.
    static func linkStrongsWords(_ words: [StrongsWordLink],
                                 in text: inout AttributedString) {
        guard !words.isEmpty else { return }
        guard words.allSatisfy({ $0.range.lowerBound >= 0 }),
              let end = words.map(\.range.upperBound).max(),
              end <= text.unicodeScalars.count else {
            assertionFailure("a Strong's word link runs off the end of its text")
            return
        }
        for word in words where !word.range.isEmpty {
            guard let url = InlineLink.strongsWordURL(numbers: word.numbers,
                                                      id: word.id) else {
                continue
            }
            // Indices made at the point of use, one word at a time: each
            // mutation can invalidate an index taken before it (see `jacket`).
            let start = text.index(text.startIndex,
                                   offsetByUnicodeScalars: word.range.lowerBound)
            let end = text.index(start, offsetByUnicodeScalars: word.range.count)
            let uncoloured = text[start..<end].runs[\.foregroundColor]
                .compactMap { colour, range in colour == nil ? range : nil }
            for range in uncoloured {
                text[range].foregroundColor = .primary
            }
            text[start..<end].link = url
            if word.isUnderlined {
                text[start..<end].underlineStyle = Text.LineStyle(
                    pattern: .solid, color: .secondary
                )
            }
        }
    }

    /// Records word links and the spaces beside them for hit testing.
    /// Keeping each native link intact preserves its label and underline.
    static func wordTapText(_ text: AttributedString, linksWords: Bool) -> Text {
        guard linksWords else { return Text(text) }
        let characters = text.characters
        func wordURL(at indices: some Sequence<AttributedString.Index>) -> URL? {
            for index in indices {
                if let url = text.runs[index].link {
                    return InlineLink.isStrongsWordURL(url) ? url : nil
                }
                // A comma or period may sit between the space and its word.
                if !characters[index].isPunctuation { break }
            }
            return nil
        }

        var result = Text(verbatim: "")
        var start = text.startIndex
        func mark(_ range: Range<AttributedString.Index>, with hit: WordHitAttribute) {
            let preceding = Text(AttributedString(text[start..<range.lowerBound]))
            let marked = Text(AttributedString(text[range])).customAttribute(hit)
            result = Text("\(result)\(preceding)\(marked)")
            start = range.upperBound
        }
        for (link, range) in text.runs[\.link] {
            if let link {
                if InlineLink.isStrongsWordURL(link) { mark(range, with: .word(link)) }
                continue
            }
            var cursor = range.lowerBound
            while let space = characters[cursor..<range.upperBound].firstIndex(where: \.isWhitespace) {
                let end = characters[space..<range.upperBound].firstIndex { !$0.isWhitespace }
                    ?? range.upperBound
                let before = wordURL(at: characters[..<space].indices.reversed())
                let after = wordURL(at: characters[end...].indices)
                mark(space..<end, with: .space(before: before, after: after))
                cursor = end
            }
        }
        return Text("\(result)\(Text(AttributedString(text[start...])))")
    }

    /// The background a tapped word is flashed with (`flashStrongsWord`).
    ///
    /// **System blue, not `Color.accentColor`.** The app sets no accent, so
    /// the two draw alike, but the accent is the tint, and UIKit dims the tint
    /// to grey under a presented sheet: the tap opens the study popup, and the
    /// flash went from blue to a dark grey box within 150 ms of the sheet
    /// starting up, for most of its 450 ms (MEASURED, iOS 27.2, dark mode,
    /// frame by frame from a screen recording). `.blue` is not the tint.
    static let strongsFlashColour = Color.blue.opacity(0.35)

    /// The word a tap has just landed on (`ReaderPaneModel.flashStrongsWord`),
    /// every piece of it, among `words` (the text's `strongsWords`).
    ///
    /// **Painted last, over the bookmark colour and the search jackets.** It
    /// is there to say which word the tap hit, and under either it said
    /// nothing: both paint a whole background, and a bookmarked verse is one
    /// from its first character to its last. Both also draw the text black for
    /// their light backgrounds; the flash replaces the background, so black
    /// goes back to the body colour, or dark mode draws black on a dark tint.
    /// Any other colour the text has (Christ's words, supplied words) stays.
    static func flashStrongsWord(_ id: Int?, among words: [StrongsWordLink],
                                 in text: inout AttributedString) {
        guard let id else { return }
        let count = text.unicodeScalars.count
        for word in words where word.id == id && !word.range.isEmpty {
            guard word.range.lowerBound >= 0, word.range.upperBound <= count else {
                assertionFailure("a flashed Strong's word runs off the end of its text")
                continue
            }
            let start = text.index(text.startIndex,
                                   offsetByUnicodeScalars: word.range.lowerBound)
            let end = text.index(start, offsetByUnicodeScalars: word.range.count)
            text[start..<end].backgroundColor = strongsFlashColour
            let black = text[start..<end].runs[\.foregroundColor]
                .compactMap { colour, range in colour == .black ? range : nil }
            for range in black {
                text[range].foregroundColor = .primary
            }
        }
    }

    /// A heading's text — `<p><b>` in the HTML.
    ///
    /// Bold PER RUN, not one bold font over the finished string. A font set on the
    /// whole string replaces each run's own: a Strong's or morph marker keeps its
    /// grey and its raise but is drawn at the title's size (`A Psalm<04210> of
    /// David<01732>` in full-size numbers), and the translators' supplied words
    /// lose their italic. The HTML had the same anchors inside its `<b>`, as 70%
    /// superscripts.
    ///
    /// All the heading text in the corpus already arrives bold from its title token;
    /// inserting it here is what stops a heading depending on that.
    static func text(for heading: ChapterHeading, style: Style,
                     flashing flash: Int? = nil) -> AttributedString {
        var out = attributed(runs: heading.runs.map { run in
            var run = run
            run.style.insert(.bold)
            return run
        }, style: style)
        linkStrongsWords(heading.strongsWords, in: &out)
        // A Psalm's title is tagged like its verses, and a Strong's result
        // marks it too. A text search never matches it: the index has no
        // title text.
        jacket(heading.strongsMarks, in: &out)
        flashStrongsWord(flash, among: heading.strongsWords, in: &out)
        return out
    }

    /// Map runs to an `AttributedString`, carrying links as `AttributeContainer`
    /// values so a tap can be routed without re-parsing anything.
    static func attributed(runs: [InlineRun], style: Style) -> AttributedString {
        var out = AttributedString()
        for run in runs {
            guard !run.text.isEmpty else { continue }
            var piece = AttributedString(run.text)

            // Size and weight.
            var size = style.fontSize
            if run.style.contains(.smaller) {
                // Strong's / morph / note markers are 70% size. `font size="-1"` (two points
                // smaller) is rare enough in chapters that it is not modelled separately.
                size = style.fontSize * 0.7
            }
            var font = Font.custom(style.fontName, size: size)
            if run.style.contains(.bold) { font = font.bold() }
            if run.style.contains(.italic) || run.style.contains(.transChangeAdded) {
                font = font.italic()
            }
            piece.font = font

            // Colour. Order matters: red-letter wins over the grey of a marker, so a
            // Strong's number inside a WordOfChrist span renders red.
            if run.style.contains(.transChangeAdded) {
                piece.foregroundColor = .secondary          // i.transChangeAdded { color: gray }
            }
            if run.isMarker {
                piece.foregroundColor = .secondary          // a.strongs/.morph/.n { color: gray }
                piece.baselineOffset = size * 0.34          // vertical-align: super
            }
            if run.style.contains(.wordOfChrist) {
                piece.foregroundColor = .wordOfChrist
            }

            // `AttributedString.link` is the ONLY way to make a span of `Text`
            // tappable in SwiftUI, so the typed link is carried as a `pslink://`
            // URL and turned back into an `InlineLink` by the tap handler. No
            // underline.
            if let link = run.link, let url = link.url {
                piece.link = url
                piece.underlineStyle = nil
            }
            out += piece
        }
        return out
    }
}

extension Color {
    /// `span.WordOfChrist { color: #D03030 }`, with the dark-mode override the
    /// shell carried (`@media (prefers-color-scheme: dark) { #FF7070 }`).
    static let wordOfChrist = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 1.00, green: 0.44, blue: 0.44, alpha: 1)
                : UIColor(red: 0.82, green: 0.19, blue: 0.19, alpha: 1)
        }
    )

    /// Parse the `rgba(r,g,b,a)` string the bookmark store produces
    /// (`PSBookmarkFolder.rgbString(fromHexString:)`).
    init?(bookmarkRGBAString string: String) {
        guard string.hasPrefix("rgba(") || string.hasPrefix("rgb(") else { return nil }
        let body = string
            .replacingOccurrences(of: "rgba(", with: "")
            .replacingOccurrences(of: "rgb(", with: "")
            .replacingOccurrences(of: ")", with: "")
        let parts = body.components(separatedBy: ",")
        guard parts.count >= 3,
              let r = Double(parts[0].trimmingCharacters(in: .whitespaces)),
              let g = Double(parts[1].trimmingCharacters(in: .whitespaces)),
              let b = Double(parts[2].trimmingCharacters(in: .whitespaces)) else {
            return nil
        }
        let alpha = parts.count > 3
            ? (Double(parts[3].trimmingCharacters(in: .whitespaces)) ?? 0.8)
            : 0.8
        self = Color(.sRGB, red: r / 255, green: g / 255, blue: b / 255, opacity: alpha)
    }
}

// MARK: - The reading surface

/// The native chapter view. Owns only presentation: the document, the scroll
/// position and the tap routing come from `ReaderPaneModel`.
struct ChapterTextView: View {
    let pane: ReaderPaneModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How much the system's text size enlarges the chapter's text, times 100: a
    /// scaled value is rounded to a pixel, too coarse for a value near 1.
    @ScaledMetric private var textScalePercent: CGFloat = 100

    var body: some View {
        @Bindable var pane = pane
        // The scroll view this body describes. Captured so each callback below can
        // say which scroll view it is reporting for: a page turn leaves the old one
        // on screen, still live, until its slide ends — see `scrollSurface`.
        let surface = pane.scrollSurface
        // Likewise the original words. A page being turned away stays on screen
        // for the length of the slide, and a row that read them from the pane
        // would show the new chapter's Hebrew under the old chapter's verse.
        let interlinear = pane.interlinear
        let showsParsing = pane.showsInterlinearParsing
        let showsRedLetters = pane.showsInterlinearRedLetters

        GeometryReader { proxy in
            let interlinearMetrics = interlinear.map {
                InterlinearMetrics(
                    style: pane.textStyle, script: $0.script,
                    availableWidth: proxy.size.width - 2 * horizontalPadding,
                    textScale: textScalePercent / 100
                )
            }
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let message = pane.document.emptyMessage {
                        EmptyChapterNotice(message: message)
                    } else if pane.rowLayout != .paragraphs {
                        ForEach(pane.document.verses) { verse in
                            VerseRow(verse: verse, pane: pane, style: pane.textStyle,
                                     interlinear: interlinearMetrics,
                                     words: interlinear?.words[verse.number],
                                     titleWords: verse.number == 1
                                         ? interlinear?.words[0] : nil,
                                     showsParsing: showsParsing,
                                     showsRedLetters: showsRedLetters)
                                .id(verse.number)
                                .tracksTopmostVerse(verse.number, pane: pane,
                                                    surface: surface)
                        }
                    } else {
                        ForEach(pane.paragraphs) { paragraph in
                            ParagraphRow(paragraph: paragraph, pane: pane,
                                         surface: surface, style: pane.textStyle)
                                .id(paragraph.id)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .scrollTargetLayout()
                // Paragraphs and individual verses reuse the same numeric IDs.
                // Replace the lazy row stack when switching layouts so cached
                // paragraphs cannot remain alongside the new verse rows, nor
                // rows' heights without their original words.
                .id(pane.rowLayout)
            }
            .scrollPosition($pane.scrollPosition)
            // NO scroll edge effect of the reader's own, at either end.
            //
            // BOTTOM: the text runs crisp under the floating tab bar's glass. Both
            // styles were tried there and rejected by the owner (MEASURED, iOS
            // 27.2): `.soft` blurs the last lines beside the bar progressively, and
            // `.hard` lays a backing a shade off the page behind the bar (visible in
            // dark mode) and slices the line on its edge in half, crisp on one side
            // and ghosted on the other.
            //
            // TOP: only the status bar is blurred, by `StatusBarBlur` over the whole
            // screen (`ReaderScreen`). This scroll view's own effect cannot stop
            // there: UIKit sizes it from everything over the scroll view, the
            // navigation bar included, and `.soft` runs on past the bar and dims the
            // first line the reader is reading.
            .scrollEdgeEffectHidden(true, for: .vertical)
            // Edge-to-edge (see the file header): the scroll view fills the window
            // (`ignoresSafeArea`) and the CONTENT carries the safe-area insets
            // (`contentMargins`), so no line is obscured at rest.
            //
            // `for: .scrollContent` insets the content rather than the indicators —
            // the default would also pull the scroll indicator inward.
            //
            // The side gutter belongs here as well, not as padding on the stack: see
            // the file header for the left-shifted landing that padding produces.
            .contentMargins(
                .all,
                EdgeInsets(top: proxy.safeAreaInsets.top,
                           leading: horizontalPadding,
                           bottom: proxy.safeAreaInsets.bottom,
                           trailing: horizontalPadding),
                for: .scrollContent
            )
            .ignoresSafeArea(edges: .vertical)
            .onScrollGeometryChange(for: ReaderScrollSample.self) { geometry in
                // The offset is `contentOffset.y + contentInsets.top` on purpose: that is
                // the persisted value and the space `ScrollPosition.scrollTo(y:)`
                // consumes. MEASURED (it reads like a bug): with a 200pt content margin
                // and a zero safe area, `scrollTo(y: 300)` lands at `contentOffset.y ==
                // 100`, and the reachable maximum is `contentSize.height -
                // containerSize.height` exactly. A plain `contentOffset.y` would drift
                // upward by the inset on every launch.
                //
                // The two heights let the model tell an unlaid-out scroll view's zero from
                // a real position, and a landed restore from one the chapter is too short
                // to honour. Observing them also fires the action as content settles,
                // which drains a pending restore deterministically instead of on a timer.
                ReaderScrollSample(
                    offset: geometry.contentOffset.y + geometry.contentInsets.top,
                    contentHeight: geometry.contentSize.height,
                    containerHeight: geometry.containerSize.height,
                    isOffGutter: geometry.isOffGutter
                )
            } action: { _, sample in
                pane.scrollOffsetChanged(sample, from: surface)
            }
            // Apart from the offset's reports, of which the last in a frame can go
            // missing: see `gutterChanged`.
            .onScrollGeometryChange(for: Bool.self, of: \.isOffGutter) { _, isOff in
                pane.gutterChanged(isOff: isOff, from: surface)
            }
            .onScrollPhaseChange { _, newPhase in
                // A finger on the reader abandons any restore still in flight, which
                // is what lets the restore gate be a gate rather than a timeout.
                if newPhase == .tracking || newPhase == .interacting {
                    pane.userBeganScrolling()
                } else if newPhase == .animating {
                    // The Read tab reselected: the system's scroll to the top moves
                    // the reader off a verse landing as a finger does. MEASURED (iOS
                    // 27.2): it reports `.animating`; the pane's own scrolls are not
                    // animated and report no phase — but for the reselect's own,
                    // `scrollToChapterTop()`, which has closed the landing before it
                    // starts — and a tap on the status bar
                    // reports none either (the pane sees that one through its
                    // scroll position — see `ReaderPaneModel.scrollPosition`).
                    pane.systemScrollBegan()
                }
            }
            // A chapter the reader pages to gets a NEW scroll view, not the old one
            // scrolled to the top — see `ReaderPaneModel.scrollSurface`. After every
            // scroll modifier, so the identity covers the scroll view they configure.
            .id(surface)
            // The swap is the page turn, and this is its slide.
            .transition(ChapterPageTransition(
                pane: pane,
                reduceMotion: reduceMotion,
                overhang: proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing
            ))
        }
        // Animates the swap only when THIS pane turned a page while showing. A
        // deferred page drained on a Bible/commentary switch bumps the surface
        // without a `pageTurn`, and is swapped in place.
        .animation(ChapterPageTransition.animation(reduceMotion: reduceMotion),
                   value: pane.pageTurn.count)
        .putsSelectionAwayOnTap()
        // In a view of its own, so a miss re-evaluates that and nothing else.
        .background { MissedWordTapFeedback(pane: pane) }
        // The identifier the XCUITests match on.
        .accessibilityIdentifier("reading.chapter-content")
    }

    /// Horizontal gutter: text pinned to the physical edge is unreadable in a
    /// full-width view. Applied as a scroll-content margin.
    private var horizontalPadding: CGFloat {
        UIDevice.current.userInterfaceIdiom == .phone ? 16 : 20
    }
}

/// A word with no Strong's entry gets the iOS error haptic in Underlined Words
/// and Invisible modes. The pattern has two higher taps followed by two lower taps.
private struct MissedWordTapFeedback: View {
    let pane: ReaderPaneModel

    var body: some View {
        Color.clear
            .sensoryFeedback(.error, trigger: pane.missedWordTaps)
    }
}

private extension View {
    /// Runs alongside native links and text selection. The gesture mask keeps
    /// the text's view identity stable when Strong's word taps are disabled.
    ///
    /// With a selection showing, a tap is about the selection: it opens nothing
    /// and is no miss (`ReaderTextSelection`).
    func handlesWordTaps(in pane: ReaderPaneModel, glyphs: TextGlyphStore,
                         enabled: Bool) -> some View {
        simultaneousGesture(
            SpatialTapGesture().onEnded { tap in
                guard !ReaderTextSelection.isShowing, !ReaderTextSelection.isPress
                else { return }
                pane.textTapped(glyphs.target(at: tap.location))
            },
            including: enabled ? .all : .none
        )
    }

    /// Reports a single-row verse while it is the topmost visible one.
    ///
    /// Lives in the VIEW because only the view knows where a row sits. Without
    /// it `bibleVersePosition` would stay stale while the reader scrolls, taking
    /// the toolbar title and `.verse` relaunch restoration with it.
    func tracksTopmostVerse(_ verse: Int, pane: ReaderPaneModel,
                            surface: Int) -> some View {
        onGeometryChange(for: Bool.self) { proxy in
            // The row covers the top of the reading area (in the scroll view's own
            // space, where 0 is the top of the visible content).
            let frame = proxy.frame(in: .scrollView)
            return frame.minY <= 1 && frame.maxY > 1
        } action: { _, isTopmost in
            guard isTopmost else { return }
            pane.topmostVerseChanged(verse, from: surface)
        }
    }

    /// Reports the exact inline verse crossing the top of a flowing paragraph.
    func tracksTopmostVerse(
        fallbackVerse: Int,
        layoutStore: VerseLayoutStore,
        pane: ReaderPaneModel,
        surface: Int
    ) -> some View {
        onGeometryChange(for: CGFloat?.self) { proxy in
            let frame = proxy.frame(in: .scrollView)
            guard frame.minY <= 1, frame.maxY > 1 else { return nil }
            return 1 - frame.minY
        } action: { _, offset in
            guard let offset else { return }
            pane.topmostVerseChanged(
                layoutStore.verse(at: offset, fallback: fallbackVerse),
                from: surface
            )
        }
    }

    /// Reports a part of a flowing paragraph that shows no verse, a heading or the
    /// space under the text, while it is at the top (`ReaderPaneModel.gapAtTop`).
    func reportsGapAtTop(nextTo verse: Int, pane: ReaderPaneModel,
                         surface: Int) -> some View {
        onGeometryChange(for: Bool.self) { proxy in
            let frame = proxy.frame(in: .scrollView)
            return frame.minY <= 1 && frame.maxY > 1
        } action: { _, isTopmost in
            guard isTopmost else { return }
            pane.gapAtTop(nextTo: verse, from: surface)
        }
    }

    /// Routes taps on the links in this view's text to the pane.
    ///
    /// Links reach the string as `pslink://` URLs and are turned back into typed
    /// `InlineLink`s here. An `openURL` environment override is used rather than
    /// `onOpenURL`: the latter is for URLs from outside the app, and would send a
    /// Strong's tap out through `AppSession`'s `sword://` router.
    ///
    /// **On EVERY `Text` that can carry a link, a heading's included.** A Psalm
    /// title has Strong's and morph markers of its own (116 of the KJV's 138
    /// canonical headings carry a Strong's token), and its row is a sibling of the
    /// verse text, not inside it — an override on the verse text does not reach
    /// it. Without this the title's markers are drawn like the ones in the verse
    /// below and a tap on one goes to the system, which has nothing registered
    /// for `pslink://`: nothing happens.
    ///
    /// `.handled` is claimed only for a link the pane takes, and for one tapped to
    /// put a selection away. Anything else is left to the system; a `.handled`
    /// with no handler behind it swallows the tap.
    func routesChapterLinks(to pane: ReaderPaneModel) -> some View {
        environment(\.openURL, OpenURLAction { url in
            guard !ReaderTextSelection.takesLinkTap() else { return .handled }
            // Any link, ours or not: the tap was not a miss (`textTapped`).
            pane.linkTapped()
            guard pane.openChapterLink(url) else {
                // Not one of ours — let the system have it. MHCC's own
                // `sword://` scripture links arrive here.
                return .systemAction
            }
            return .handled
        })
    }
}

/// The text selection on screen, and what a tap does while there is one.
///
/// SwiftUI does not report a selectable `Text`'s selection, but UIKit does: the
/// view that draws it is the first responder and a `UITextInput`.
///
/// **While a selection is showing, a tap puts it away and does nothing else.** No
/// entry opens, wherever the tap lands. iOS does this only for a tap on unlinked
/// text in the `Text` that holds the selection. MEASURED (iOS 27.3): a tap on a
/// link opened the link and left the selection, and a tap in another verse or in
/// the margin left it too. With Invisible or Underlined Words nearly every word
/// is a link, so a tap meant to put a selection away opened an entry instead.
///
/// - `putsSelectionAwayOnTap()` puts it away, for a tap anywhere in the view.
/// - Whatever a tap can open asks here first: `takesLinkTap()` for a link,
///   `isShowing` for the space between linked words.
/// - A tap inside the selection is left to iOS, which shows or hides the edit
///   menu. A link in the chapter takes the tap from iOS even there, so on one it
///   puts the selection away.
///
/// All of them are asked in the one pass that ends the tap, the link last, so the
/// selection is cleared a main-queue turn later (`putAway()`).
@MainActor
enum ReaderTextSelection {
    /// The whole text a selection is in, and the part of it selected, in unicode
    /// scalars.
    struct Selection: Equatable {
        let text: String
        let range: Range<Int>
    }

    /// Nil with nothing selected.
    ///
    /// Counted from the text itself, not with `offset(from:to:)`: what unit that
    /// answers in is the view's own affair.
    static var current: Selection? {
        guard let input, let selection = input.selectedTextRange,
              let selected = input.text(in: selection),
              let whole = input.textRange(from: input.beginningOfDocument,
                                          to: input.endOfDocument),
              let text = input.text(in: whole),
              let before = input.textRange(from: input.beginningOfDocument,
                                           to: selection.start) else { return nil }
        let start = (input.text(in: before) ?? "").unicodeScalars.count
        return Selection(text: text,
                         range: start..<(start + selected.unicodeScalars.count))
    }

    /// Whether the reader can see a selection.
    ///
    /// Not only whether there is one, or a tap would do nothing for no reason
    /// anyone could see. MEASURED (iOS 27.3): a selection outlives Copy and is
    /// still there scrolled off the screen, and the pane that is not showing
    /// keeps its own, at opacity 0.
    static var isShowing: Bool {
        guard let view = input as? UIView, let window = view.window,
              sequence(first: view, next: \.superview)
                .allSatisfy({ !$0.isHidden && $0.alpha > 0 }) else { return false }
        let screen = window.bounds.inset(by: window.safeAreaInsets)
        return rects.contains { $0.intersects(screen) }
    }

    /// Whether `point`, in the window's coordinates, is in the selected text.
    static func contains(_ point: CGPoint) -> Bool {
        rects.contains { $0.contains(point) }
    }

    /// A finger has come down on text that can be selected.
    static func touchBegan(_ touch: UITouch) {
        lastTouch = touch
        lastTouchBegan = touch.timestamp
    }

    /// Whether the tap being ended was held for long enough to select a word.
    ///
    /// iOS ends a press let go soon after that as a tap as well, and the selection
    /// it makes may not be there to ask for yet: with the main thread busy, a 0.6 s
    /// press both selected a word and opened its entry (issue #55). MEASURED (iOS
    /// 27.3) with the app slowed: 7 presses in 7.
    ///
    /// By the touch's own times, which are when the finger came down and lifted
    /// and not when the app got round to them, or a slow app would take a quick tap
    /// for a press. A link can be opened with no touch, by VoiceOver, and a press
    /// from before that says nothing about it.
    static var isPress: Bool {
        guard let lastTouch, lastTouch.phase == .ended,
              ProcessInfo.processInfo.systemUptime - lastTouch.timestamp < 2
        else { return false }
        return lastTouch.timestamp - lastTouchBegan >= selectingPress
    }

    /// How long iOS has a finger rest on a word before it selects it.
    private static let selectingPress: TimeInterval = 0.5
    private static weak var lastTouch: UITouch?
    private static var lastTouchBegan: TimeInterval = 0

    /// Whether a tap on a link belongs to a selection, and the link must not open:
    /// to the one it has just made, which stays, or to one that was showing, which
    /// it puts away.
    ///
    /// Puts it away itself, though `putsSelectionAwayOnTap()` has for most taps:
    /// not for one inside the selection, nor for a link opened without a touch.
    static func takesLinkTap() -> Bool {
        if isPress { return true }
        guard isShowing else { return false }
        putAway()
        return true
    }

    /// Clears the selection, a main-queue turn from now.
    static func putAway() {
        guard let input else { return }
        Task { @MainActor in input.selectedTextRange = nil }
    }

    private static var input: (any UITextInput)? {
        guard let input = UIResponder.currentFirstResponder as? any UITextInput,
              let selection = input.selectedTextRange,
              !selection.isEmpty else { return nil }
        return input
    }

    /// The selected text's lines, in the window's coordinates.
    private static var rects: [CGRect] {
        guard let input, let view = input as? UIView,
              let selection = input.selectedTextRange else { return [] }
        return input.selectionRects(for: selection).map { view.convert($0.rect, to: nil) }
    }
}

/// A tap beside a selection that was showing when the finger came down.
///
/// **A UIKit recogniser because it has to know that.** MEASURED (iOS 27.3): a long
/// press let go soon after it selects (0.55 and 0.65 s, not 0.8) still ends as a
/// tap, in SwiftUI too, and would put away the selection it had just made. A
/// SwiftUI tap gesture hears of a touch only at its end. This one takes no touch
/// at all unless a selection is showing.
private struct SelectionDismissalTap: UIGestureRecognizerRepresentable {
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private(set) var selectionAtTouchDown: ReaderTextSelection.Selection?

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldReceive touch: UITouch) -> Bool {
            ReaderTextSelection.touchBegan(touch)
            selectionAtTouchDown = ReaderTextSelection.isShowing
                ? ReaderTextSelection.current : nil
            return selectionAtTouchDown != nil
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let tap = UITapGestureRecognizer()
        tap.cancelsTouchesInView = false
        tap.delaysTouchesEnded = false
        tap.delegate = context.coordinator
        return tap
    }

    func handleUIGestureRecognizerAction(_ tap: UITapGestureRecognizer,
                                         context: Context) {
        // Not the same selection: the touch was a press that made a new one.
        guard let before = context.coordinator.selectionAtTouchDown,
              ReaderTextSelection.current == before,
              !ReaderTextSelection.contains(tap.location(in: nil)) else { return }
        ReaderTextSelection.putAway()
    }
}

extension View {
    /// See `ReaderTextSelection`.
    func putsSelectionAwayOnTap() -> some View {
        gesture(SelectionDismissalTap())
    }
}

extension UIResponder {
    private static weak var reportedFirstResponder: UIResponder?

    /// An action sent to no target goes to the first responder.
    static var currentFirstResponder: UIResponder? {
        reportedFirstResponder = nil
        UIApplication.shared.sendAction(#selector(reportAsFirstResponder),
                                        to: nil, from: nil, for: nil)
        return reportedFirstResponder
    }

    @objc private func reportAsFirstResponder() {
        Self.reportedFirstResponder = self
    }
}

private extension ScrollGeometry {
    /// Whether the chapter is shifted sideways, which no finger can do to it.
    var isOffGutter: Bool {
        contentSize.width > 0 && abs(contentOffset.x + contentInsets.leading) > 1
    }
}

struct VerseTextAttribute: TextAttribute {
    let verse: Int
}

struct VerseLayoutFragment: Equatable {
    let verse: Int
    let rect: CGRect
    let order: Int
}

final class VerseLayoutStore: @unchecked Sendable {
    private let lock = NSLock()
    private var fragments: [VerseLayoutFragment] = []

    func replace(with fragments: [VerseLayoutFragment]) {
        lock.lock()
        self.fragments = fragments
        lock.unlock()
    }

    func verse(at verticalOffset: CGFloat, fallback: Int) -> Int {
        lock.lock()
        let snapshot = fragments
        lock.unlock()

        let intersecting = snapshot.filter {
            $0.rect.minY <= verticalOffset && $0.rect.maxY > verticalOffset
        }
        if let first = intersecting.min(by: { $0.order < $1.order }) {
            return max(1, first.verse)
        }

        let following = snapshot.filter { $0.rect.minY > verticalOffset }
        if let first = following.min(by: {
            if $0.rect.minY == $1.rect.minY {
                return $0.order < $1.order
            }
            return $0.rect.minY < $1.rect.minY
        }) {
            return max(1, first.verse)
        }

        return max(1, snapshot.max(by: { $0.order < $1.order })?.verse ?? fallback)
    }
}

private enum WordHitAttribute: TextAttribute {
    case word(URL)
    case space(before: URL?, after: URL?)
}

enum WordTapTarget: Equatable {
    case text
    case word(URL)
}

/// The part of each line occupied by text and the spaces between its words.
final class TextGlyphStore: @unchecked Sendable {
    private static let verticalAllowance: CGFloat = 6

    fileprivate struct Span {
        var minX: CGFloat
        var maxX: CGFloat
        let left: URL?
        let right: URL?
    }

    fileprivate struct Line {
        var bounds = CGRect.null
        var spans: [Span] = []

        mutating func record(_ run: Text.Layout.Run, in rect: CGRect) {
            guard rect.width > 0 else { return }
            let left: URL?
            let right: URL?
            switch run[WordHitAttribute.self] {
            case .word(let url):
                bounds = bounds.union(rect)
                left = url
                right = url
            case .space(let before, let after):
                let rtl = run.layoutDirection == .rightToLeft
                left = rtl ? after : before
                right = rtl ? before : after
            case nil:
                bounds = bounds.union(rect)
                return
            }
            // A font or style change can split a word or a space into several runs.
            if let last = spans.indices.last, spans[last].left == left, spans[last].right == right,
               spans[last].maxX >= rect.minX, rect.maxX >= spans[last].minX {
                spans[last].minX = min(spans[last].minX, rect.minX)
                spans[last].maxX = max(spans[last].maxX, rect.maxX)
            } else {
                spans.append(Span(minX: rect.minX, maxX: rect.maxX, left: left, right: right))
            }
        }

        func target(atX x: CGFloat, onLine: Bool) -> WordTapTarget? {
            guard x >= bounds.minX, x < bounds.maxX else { return nil }
            if let span = spans.first(where: { x >= $0.minX && x < $0.maxX }) {
                let url = x < (span.minX + span.maxX) / 2 ? span.left : span.right
                if let url { return .word(url) }
            }
            return onLine ? .text : nil
        }
    }

    private let lock = NSLock()
    private var lines: [Line] = []

    fileprivate func replace(with lines: [Line]) {
        lock.lock()
        self.lines = lines
        lock.unlock()
    }

    func target(at point: CGPoint) -> WordTapTarget? {
        lock.lock()
        defer { lock.unlock() }
        var nearest: Line?
        var nearestDistance = CGFloat.infinity
        for line in lines where !line.bounds.isNull {
            let distance = max(0, line.bounds.minY - point.y, point.y - line.bounds.maxY)
            if distance == 0 { return line.target(atX: point.x, onLine: true) }
            if distance <= Self.verticalAllowance, distance < nearestDistance {
                nearest = line
                nearestDistance = distance
            }
        }
        return nearest?.target(atX: point.x, onLine: false)
    }
}

/// How much of a tall text is drawn at once: the lines on the screen and some way
/// above and below them.
///
/// **SwiftUI shows nothing at all of a `TextRenderer`'s drawing that is taller than
/// 8,192 px**, and logs nothing. The row is blank, or still shows what it drew last:
/// a link from John 3 to Jeremiah 51 left John's words there under the new title.
/// MEASURED (iOS 27.3 simulators): 8,181 px were drawn and 8,250 were not on an
/// iPhone 18 Pro (3x), 8,181 and 8,227 on an iPad Pro 11-inch (2x), with the text
/// selectable or not. At the default size on that iPhone 9 commentary records and 79
/// of the KJV's flowing paragraphs are taller. The limit is on what is drawn and not
/// on the text: a band at a time, a text of 681,739 px showed the same ink as a
/// plain `Text` at its top, in its middle and at its end.
///
/// A plain `Text` is no way out. It keeps a bitmap of its whole height (285 MB for
/// one of 361,322 px in one colour, against 22 MB for twice that here), and past
/// 2^28 px of area, which the largest text sizes reach, it shows nothing either.
enum TextDrawingBand {
    /// The tallest text its own row draws, in pixels. A taller one is laid out twice,
    /// which took 60 to 125 ms more as Jeremiah 51 opened on an iPad (iOS 27.3), so
    /// this is as near the limit as is safe: what is left is for glyphs drawn
    /// outside their lines.
    static let tallestWhole: CGFloat = 8192 * 15 / 16
    /// The band's own height, in pixels. The quarter left over is for the lines that
    /// cross its edges as well.
    static let tallest: CGFloat = 8192 * 3 / 4
    /// How far the screen moves before the band follows, in pixels.
    static let step: CGFloat = 768

    /// Whether the row draws a text of `height` itself. `limit` is
    /// `EnvironmentValues.tallestWholeText`.
    static func fits(_ height: CGFloat, displayScale: CGFloat,
                     limit: CGFloat = tallestWhole) -> Bool {
        height * displayScale <= limit
    }

    /// The band to draw of a text of `height`, of which `visible` is on the screen,
    /// or its top where that is not known. In points from the top of the text.
    static func band(ofTextHeight height: CGFloat, visible: ClosedRange<CGFloat>?,
                     displayScale: CGFloat) -> Range<CGFloat> {
        let tallest = Self.tallest / displayScale
        guard height > tallest else { return 0..<tallest }
        let step = Self.step / displayScale
        let middle = visible.map { ($0.lowerBound + $0.upperBound) / 2 } ?? 0
        let top = ((middle - tallest / 2) / step).rounded() * step
        let clamped = min(max(0, top), height - tallest)
        return clamped..<(clamped + tallest)
    }
}

extension EnvironmentValues {
    /// `TextDrawingBand.tallestWhole`, but for a test that has a short text drawn both
    /// ways, to see that the two are the same.
    @Entry var tallestWholeText: CGFloat = TextDrawingBand.tallestWhole
}

/// Draws one band of a text too tall to be drawn whole, and nothing of one that is
/// not: `VerseTrackingTextRenderer` draws that.
struct TextBandRenderer: TextRenderer {
    let band: Range<CGFloat>

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        guard !TextDrawingBand.fits(layout.height,
                                    displayScale: context.environment.displayScale,
                                    limit: context.environment.tallestWholeText)
        else { return }
        let top = layout.first?.typographicBounds.rect.minY ?? 0
        for line in layout {
            let bounds = line.typographicBounds.rect
            if bounds.maxY - top > band.lowerBound, bounds.minY - top < band.upperBound {
                context.draw(line)
            }
        }
    }
}

private extension Text.Layout {
    /// From the top of the first line to the foot of the last.
    var height: CGFloat {
        guard let first, let last else { return 0 }
        return last.typographicBounds.rect.maxY - first.typographicBounds.rect.minY
    }
}

/// Draws the text unchanged and records where each verse's runs were laid out, for
/// `VerseLayoutStore.verse(at:)` to answer with an offset from the top of the text.
///
/// A text too tall to be drawn whole is recorded and not drawn: `drawsTallText(_:)`
/// draws it.
///
/// Internal rather than private so the unit tests can render through it.
struct VerseTrackingTextRenderer: TextRenderer {
    let layoutStore: VerseLayoutStore?
    /// Hit regions for Strong's word taps.
    var glyphStore: TextGlyphStore? = nil

    var animatableData: EmptyAnimatableData {
        get { EmptyAnimatableData() }
        set {}
    }

    /// A fragment is its run's horizontal extent and its LINE's vertical extent,
    /// with nothing added to either. Both halves are measured (iOS 27.2), and they
    /// go together:
    ///
    /// - **The y coordinates of typographic bounds are relative to the text view**,
    ///   for runs and lines alike. With the line's baseline added on top, every
    ///   fragment sat at about twice its real y: the verse reported was the one half
    ///   as far into the paragraph, and none in its second half was ever reported.
    /// - **Every fragment on a line shares the line's extent**, so the store's
    ///   `order` tie-break returns the first verse on the topmost line. A verse
    ///   label is raised, and its own bounds start about 2 pt above the body text
    ///   beside it. At the runs' own heights, on a line holding the tail of verse
    ///   N-1 and the start of verse N, the gap above the line read N (the label's
    ///   bounds are the first below it) and the line itself read N-1 again: the
    ///   title stepped backwards once per verse boundary. Correcting the position
    ///   alone doubles those steps (11 against 5 over twelve verses), because the
    ///   whole table is then in reach.
    ///
    /// Pinned by `testVerseTrackingRendererRecordsFragmentsInTextViewCoordinates`
    /// and `testFlowingVerseTrackerNeverStepsBackwards`.
    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var fragments: [VerseLayoutFragment] = []
        var glyphLines: [TextGlyphStore.Line] = []
        var order = 0
        // Draws can include a raster inset (4.67 pt horizontally and 6 pt
        // vertically at 26 pt in flowing text). Taps are relative to the text
        // view, so measure each hit span from the layout's top and leading edge.
        let textOriginX = glyphStore == nil ? 0 : layout.lazy.map(\.origin.x).min() ?? 0
        let textOriginY = layout.first?.typographicBounds.rect.minY ?? 0
        let drawsLines = TextDrawingBand.fits(
            layout.height, displayScale: context.environment.displayScale,
            limit: context.environment.tallestWholeText
        )

        for line in layout {
            let lineBounds = line.typographicBounds.rect
            var glyphLine = TextGlyphStore.Line()
            for run in line {
                let runBounds = run.typographicBounds.rect
                let rect = CGRect(x: runBounds.minX, y: lineBounds.minY,
                                  width: runBounds.width, height: lineBounds.height)
                if glyphStore != nil {
                    glyphLine.record(run, in: rect.offsetBy(dx: -textOriginX, dy: -textOriginY))
                }
                if let verse = run[VerseTextAttribute.self]?.verse {
                    fragments.append(VerseLayoutFragment(verse: verse, rect: rect, order: order))
                    order += 1
                }
            }
            if glyphStore != nil { glyphLines.append(glyphLine) }
            if drawsLines { context.draw(line) }
        }
        layoutStore?.replace(with: fragments)
        glyphStore?.replace(with: glyphLines)
    }
}

private extension View {
    /// Draws `text`, laid out as this view lays it out, over a view whose renderer
    /// leaves it undrawn for being too tall (`TextDrawingBand`).
    ///
    /// The two have to break their lines alike, or a tap would land on one word and
    /// open another. They do at every width that is a whole number of pixels, as every
    /// width of the reader's was that was measured. At 591.5 pt on a 3x screen, which
    /// a `GeometryReader` rounds, some broke differently.
    ///
    /// **Over the row's `Text` and not in it, because a renderer is part of its
    /// text's layout.** A band moves as the reader scrolls, and a new layout in the
    /// scroll view's content sends the reader back to the position SwiftUI last had,
    /// unless a finger moved it since. MEASURED (iOS 27.3) with the band given to the
    /// row's own renderer: an animated `setContentOffset` from 384 to 884 pt was
    /// thrown back on its way and ended at 54. An overlay's layout stays its own.
    ///
    /// The row's `Text` is still the only one a finger or VoiceOver finds.
    func drawsTallText(_ text: Text, lineSpacing: CGFloat = 0) -> some View {
        overlay(alignment: .topLeading) {
            GeometryReader { proxy in
                TallText(text: text, height: proxy.size.height)
                    .lineSpacing(lineSpacing)
            }
            .allowsHitTesting(false)
        }
    }
}

private struct TallText: View {
    let text: Text
    /// The row's. It is never less than its lines take, so where the row's own
    /// renderer leaves them undrawn there is a copy here to draw them.
    let height: CGFloat

    @Environment(\.displayScale) private var displayScale
    @Environment(\.tallestWholeText) private var limit
    @State private var band: Range<CGFloat>?

    var body: some View {
        if !TextDrawingBand.fits(height, displayScale: displayScale, limit: limit) {
            text
                .textRenderer(TextBandRenderer(band: band ?? TextDrawingBand.band(
                    ofTextHeight: height, visible: nil, displayScale: displayScale
                )))
                // Never cut short: the height offered is the row's, rounded.
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: Range<CGFloat>.self) { [displayScale] proxy in
                    TextDrawingBand.band(
                        ofTextHeight: proxy.size.height,
                        visible: proxy.bounds(of: .scrollView).map { $0.minY...$0.maxY },
                        displayScale: displayScale
                    )
                } action: { band = $0 }
                // Not `accessibilityHidden(true)`, which left the copy and its links in
                // the hierarchy wherever it was put (iOS 27.3): VoiceOver would have
                // read a tall text twice.
                .accessibilityRepresentation { EmptyView() }
        }
    }
}

/// One flowing paragraph: several verses concatenated, numbers inline.
private struct ParagraphRow: View {
    let paragraph: ChapterParagraph
    let pane: ReaderPaneModel
    /// The scroll surface this row belongs to — see `ChapterTextView.body`.
    let surface: Int
    let style: ChapterTextRenderer.Style

    @State private var verseLayoutStore = VerseLayoutStore()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(paragraph.headings.enumerated()), id: \.offset) { _, heading in
                HeadingRow(heading: heading, pane: pane, style: style)
                    .reportsGapAtTop(nextTo: paragraph.verses.first?.number ?? 1,
                                     pane: pane, surface: surface)
            }
            // A paragraph can be the intro alone, with its title hoisted into the
            // heading above and no text left: 117 psalms open `PSALM n.` and then
            // break at verse 1's own title. That row is its heading. An empty `Text`
            // under it would still take a line, and the padding below it.
            if paragraph.verses.contains(where: { !$0.isIntro || $0.hasVisibleText }) {
                ChapterRunsText(
                    text: flowed,
                    pane: pane,
                    style: style,
                    linksWords: linksWords,
                    verseLayoutStore: verseLayoutStore
                )
                    .tracksTopmostVerse(
                        fallbackVerse: paragraph.verses.first?.number ?? 1,
                        layoutStore: verseLayoutStore,
                        pane: pane,
                        surface: surface
                    )
                // The space between two paragraphs, a view so that it can be asked
                // where it is.
                Color.clear
                    .frame(height: style.fontSize * 0.55)
                    .reportsGapAtTop(nextTo: paragraph.verses.last?.number ?? 1,
                                     pane: pane, surface: surface)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The verses of this paragraph, run together with their superscript numbers.
    ///
    /// What each verse contributes, and the space between two of them, is the
    /// renderer's: `ChapterTextRenderer.flowedPieces`. This tags each piece with
    /// its verse, for `VerseTrackingTextRenderer` to find it by.
    private var flowed: Text {
        var out = Text("")
        let linksWords = self.linksWords
        for piece in ChapterTextRenderer.flowedPieces(
            for: paragraph, style: style, tappable: pane.mode == .bible,
            flashing: pane.flashedStrongsWord
        ) {
            let verseText = ChapterTextRenderer.wordTapText(piece.text, linksWords: linksWords)
                .customAttribute(VerseTextAttribute(verse: piece.verse))
            out = Text("\(out)\(verseText)")
        }
        return out
    }

    private var linksWords: Bool {
        paragraph.verses.contains { !$0.strongsWords.isEmpty }
    }
}

/// One verse on its own row — the verse-per-line layout, and with `interlinear`
/// the verse's original words under it.
private struct VerseRow: View {
    let verse: ChapterVerse
    let pane: ReaderPaneModel
    let style: ChapterTextRenderer.Style
    /// The interlinear page's measurements, nil in any other layout.
    let interlinear: InterlinearMetrics?
    /// The verse's original words, and those of a Psalm's title, which stand in
    /// its first verse's row. Handed in and not read from the pane: see
    /// `ChapterTextView.body`.
    let words: [InterlinearWord]?
    let titleWords: [InterlinearWord]?
    let showsParsing: Bool
    let showsRedLetters: Bool

    var body: some View {
        let titleHeading = verse.headings.lastIndex(where: \.isCanonical)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(verse.headings.enumerated()), id: \.offset) { index, heading in
                HeadingRow(heading: heading, pane: pane, style: style)
                // A Psalm's title is in verse 1's headings. Under the heading,
                // so its words show when it does.
                if index == titleHeading {
                    original(titleWords)
                }
            }
            // The intro has no label, and none of its own text once its title has
            // been hoisted into the heading above (`CHAPTER n.`, with Headings on).
            // That row is its heading. An empty `Text` under it would still take a
            // line, and the padding below it.
            if !verse.isIntro || verse.hasVisibleText {
                let linksWords = !verse.strongsWords.isEmpty
                let labelled = ChapterTextRenderer.labelledVerse(
                    verse, style: style, tappable: pane.mode == .bible,
                    flashing: pane.flashedStrongsWord
                )
                ChapterRunsText(text: ChapterTextRenderer.wordTapText(labelled, linksWords: linksWords),
                                pane: pane, style: style, linksWords: linksWords)
                    .padding(.bottom, style.fontSize * 0.35)
                if !verse.isIntro {
                    original(words)
                }
            }
        }
        // The interlinear column is narrower than a wide page, and centred in it.
        // The row itself is the page's width in every layout: the scroll view
        // lines a row's leading edge up with the content's (see the file header).
        .frame(maxWidth: interlinear?.columnWidth ?? .infinity, alignment: .leading)
        .frame(maxWidth: .infinity)
    }

    /// The Hebrew or Greek of a verse, with the space above and under it.
    @ViewBuilder
    private func original(_ words: [InterlinearWord]?) -> some View {
        if let interlinear, let words {
            InterlinearWordsView(words: words, metrics: interlinear,
                                 showsParsing: showsParsing,
                                 showsRedLetters: showsRedLetters, pane: pane)
                .padding(.top, interlinear.gapAboveWords)
                .padding(.bottom, interlinear.gapAfterVerse)
        }
    }
}

/// A heading above a verse or a paragraph: a chapter title, or a Psalm's own.
///
/// Takes the pane for its links alone (`routesChapterLinks(to:)`): a Psalm
/// title's Strong's and morph markers are as tappable as the verse's.
private struct HeadingRow: View {
    let heading: ChapterHeading
    let pane: ReaderPaneModel
    let style: ChapterTextRenderer.Style

    @State private var glyphs = TextGlyphStore()

    var body: some View {
        let linksWords = !heading.strongsWords.isEmpty
        let text = ChapterTextRenderer.text(for: heading, style: style, flashing: pane.flashedStrongsWord)
        let drawn = ChapterTextRenderer.wordTapText(text, linksWords: linksWords)
        drawn
            .textRenderer(VerseTrackingTextRenderer(layoutStore: nil, glyphStore: linksWords ? glyphs : nil))
            // A Psalm's title is tagged like its verses.
            .handlesWordTaps(in: pane, glyphs: glyphs, enabled: linksWords)
            .frame(maxWidth: .infinity, alignment: .leading)
            .drawsTallText(drawn)
            .padding(.top, style.fontSize * 0.7)
            .padding(.bottom, style.fontSize * 0.3)
            .accessibilityAddTraits(.isHeader)
            .routesChapterLinks(to: pane)
            // See `ChapterRunsText.linksWords`.
            .id(linksWords)
    }
}

/// The verse text of a row, with its links routed to the pane
/// (`routesChapterLinks(to:)`).
private struct ChapterRunsText: View {
    let text: Text
    let pane: ReaderPaneModel
    let style: ChapterTextRenderer.Style
    /// Whether the text links Underlined Words' or Invisible's words
    /// (`strongsWords`).
    ///
    /// **The text's identity, because a `Text` does not rebuild its
    /// accessibility links when only its links change.** Turning Underlined
    /// Words on from Off changes nothing but link and underline attributes, and
    /// the words were drawn underlined and tapped through to their entries
    /// with no link in the hierarchy; turning it off left all 73 of Genesis 1's
    /// links there, dead (measured 2026-11-18, iOS 27.2, 2 tries in 2; the
    /// links came right once the rows scrolled off screen and back). Numbers
    /// to and from either changes the text itself and was right. Keyed here,
    /// not on the row, whose identity is the verse the scroll position names.
    /// Underlined Words to Invisible keeps the key, and needs nothing more:
    /// the links are the same URLs, and only the underline changes (measured
    /// 2026-11-27, iOS 27.2: the same 73 links, identifiers, labels and frames
    /// in the hierarchy, and a tap opened its entry).
    var linksWords = false
    var verseLayoutStore: VerseLayoutStore?

    @State private var glyphs = TextGlyphStore()

    var body: some View {
        let lineSpacing = style.fontSize * (style.lineSpacingMultiple - 1)
        text
            .lineSpacing(lineSpacing)
            .textRenderer(
                VerseTrackingTextRenderer(layoutStore: verseLayoutStore,
                                          glyphStore: linksWords ? glyphs : nil)
            )
            .textSelection(.enabled)
            .handlesWordTaps(in: pane, glyphs: glyphs, enabled: linksWords)
            .frame(maxWidth: .infinity, alignment: .leading)
            .drawsTallText(text, lineSpacing: lineSpacing)
            .routesChapterLinks(to: pane)
            .id(linksWords)
    }
}

// MARK: - Lexicon entries and footnotes

/// The native renderer for a lexicon entry or a footnote: a `ScrollView` of
/// `Text`, one per `EntryBlock`, inheriting the sheet's material.
struct EntryTextView: View {
    let document: EntryDocument
    /// Tapping a cross-link.
    ///
    /// When `nil` the link is left to the system rather than swallowed — see the
    /// `openURL` override below. Both call sites supply one; `nil` exists so a
    /// preview or a future read-only surface cannot silently eat a tap.
    var openLink: ((EntryLink) -> Void)?
    var topInset: CGFloat = 0
    /// Typography, resolved from the same two GLOBAL font preferences the chapter
    /// reader uses (`ChapterTextRenderer.Style.current()`), so footnotes and
    /// definitions follow the Settings size.
    ///
    /// The default is resolved when the PARENT's body builds this view, and a
    /// `UserDefaults` read subscribes that body to nothing. A parent that can
    /// stay on screen across a Settings change must pass
    /// `.current(observing:)` instead, as `DictionaryEntryPage` does.
    var style: ChapterTextRenderer.Style = .current()
    /// Whether the body renders in the SYSTEM face instead of the user's font.
    /// Footnotes, morph entries and the Dictionary use the user's font; the
    /// Strong's definition deliberately uses the system face.
    var usesSystemFace = false
    /// The legibility floor for entry body text.
    ///
    /// A definition is dense reference prose, so at the bottom of the slider the
    /// raw preference would be too small. Above the floor the preference wins
    /// outright. The chapter text has no floor, so the bottom of the range
    /// deliberately moves one and not the other.
    static let minimumBodySize: CGFloat = 14

    var body: some View {
        ScrollView {
            EntryBlocksView(document: document, openLink: openLink, style: style,
                            usesSystemFace: usesSystemFace)
                .padding(.top, topInset)
        }
    }
}

/// An entry's blocks, for a page of its own (`EntryTextView`) or as the end of a
/// longer one (an original word's popup). The properties are `EntryTextView`'s.
struct EntryBlocksView: View {
    let document: EntryDocument
    var openLink: ((EntryLink) -> Void)?
    var style: ChapterTextRenderer.Style = .current()
    var usesSystemFace = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(document.blocks) { block in
                Text(attributed(block))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, blockSpacing(block))
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 28)
        .environment(\.openURL, OpenURLAction { url in
            guard !ReaderTextSelection.takesLinkTap() else { return .handled }
            // `.handled` is claimed ONLY when there is a handler: returning `.handled`
            // with no handler silently eats the tap on a link that looks live. Both
            // call sites pass `openLink`; this keeps a future surface that forgets to
            // degrade to the system's handling.
            guard let link = EntryLink(url: url), let openLink else {
                return .systemAction
            }
            openLink(link)
            return .handled
        })
        .textSelection(.enabled)
        .putsSelectionAwayOnTap()
    }

    /// An empty block is the lexicons' paragraph spacing (a doubled `<br />`), so it
    /// contributes space rather than a blank line of text.
    private func blockSpacing(_ block: EntryBlock) -> CGFloat {
        block.runs.allSatisfy { $0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            ? 8
            : 2
    }

    private func attributed(_ block: EntryBlock) -> AttributedString {
        var out = AttributedString()
        for run in block.runs where !run.text.isEmpty {
            var piece = AttributedString(run.text)
            // `.smaller` in an ENTRY is `<font size="-1">` (plus the Hebrew vowel
            // `<sup>`): two points smaller, NOT the chapter renderer's 0.7 (that is
            // the marker size, which does not occur in entries).
            //
            // The body size is the preference against a legibility FLOOR (see
            // `minimumBodySize`), so the bottom of the slider range is inert here
            // while the chapter text keeps shrinking.
            let base = max(style.fontSize, EntryTextView.minimumBodySize)
            var size = base
            if run.style.contains(.smaller) {
                size = max(base - 2, 9)
            }
            var font = usesSystemFace
                ? Font.system(size: size)
                : Font.custom(style.fontName, size: size)
            if run.style.contains(.bold) { font = font.bold() }
            if run.style.contains(.italic) || run.style.contains(.transChangeAdded) {
                font = font.italic()
            }
            piece.font = font
            // The raise is a RATIO of the resolved size (5/13 and -3/13), so it tracks
            // the font preference.
            if run.style.contains(.superscript) {
                piece.baselineOffset = size * 0.38
            }
            if run.style.contains(.subscript) {
                piece.baselineOffset = -size * 0.23
            }
            if let link = run.entryLink, let url = link.url {
                piece.link = url
                piece.foregroundColor = StudyPalette.accent
                piece.underlineStyle = .single
            }
            out += piece
        }
        return out
    }
}

private struct EmptyChapterNotice: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.body.italic())
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
            .accessibilityIdentifier("reading.empty-chapter")
    }
}
