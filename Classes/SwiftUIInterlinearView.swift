//
//  SwiftUIInterlinearView.swift
//  PocketSword
//
//  The original words under a verse in the interlinear reading mode: a flow of
//  cells, one per word, that wraps at the page's edge. Hebrew and Aramaic run
//  from the right, Greek from the left.
//
//  ── One `Text` per word ───────────────────────────────────────────────────
//
//  A cell's lines (the word, its transliteration, its gloss, its parsing) are
//  the lines of ONE `Text`, not a stack of four. A chapter can have over 1,200
//  words and a verse over 50, and a row builds all of its cells as it scrolls
//  in, so what a cell costs is what scrolling costs.
//
//  ── Sizes ─────────────────────────────────────────────────────────────────
//
//  Every size and gap is in `InterlinearMetrics`, worked out from the font size
//  and the width the page has. Nothing here asks what device it is on: an iPad
//  window can be narrower than an iPhone.
//

import SwiftUI
import UIKit

// MARK: - Sizes and spacing

/// The measurements of an interlinear page, from the reader's font and the width
/// of the reading area.
struct InterlinearMetrics: Equatable {
    let script: InterlinearChapter.Script
    let fontName: String

    /// How wide the KJV line and the words under it are. They share both edges.
    let columnWidth: CGFloat

    let originalSize: CGFloat
    let transliterationSize: CGFloat
    let glossSize: CGFloat
    let parsingSize: CGFloat

    /// The widest a cell is made before its gloss wraps. A single word longer
    /// than that is not broken: its cell is as wide as the word.
    let maximumCellWidth: CGFloat
    /// Between two words on a line.
    let cellGap: CGFloat
    /// Between two lines of words.
    let lineGap: CGFloat
    /// Between the KJV line and the first line of words.
    let gapAboveWords: CGFloat
    /// Under a verse's last line of words.
    let gapAfterVerse: CGFloat
    /// How far a tapped word's flash reaches outside its cell. Two neighbours'
    /// flashes would still stand apart.
    let flashMargin: CGFloat

    /// `textScale` is how much the system's text size enlarges the KJV line. A
    /// `Font.custom(_:size:)` grows with it by itself. The fonts here are fixed at
    /// a size that has grown already, so that the gaps and the widest cell grow
    /// with them.
    init(style: ChapterTextRenderer.Style, script: InterlinearChapter.Script,
         availableWidth: CGFloat, textScale: CGFloat = 1) {
        self.script = script
        fontName = style.fontName
        let body = style.fontSize * textScale

        columnWidth = max(1, min(availableWidth, Self.columnEms * max(body, 15)))

        originalSize = script == .hebrew ? max(body * 1.45, 22) : max(body * 1.25, 19)
        transliterationSize = max(body * 0.65, 11)
        glossSize = max(body * 0.7, 11)
        parsingSize = max(body * 0.55, 10)

        // 0 on a phone's column, 1 on a full one: a wide page has the room to
        // set its words and verses further apart, and looks crammed without it.
        let spread = min(1, max(0, (columnWidth / body - 18) / (Self.columnEms - 18)))
        maximumCellWidth = glossSize * (8.5 + 1.5 * spread)
        cellGap = glossSize * (1.1 + 0.5 * spread)
        lineGap = glossSize * (1.1 + 0.4 * spread)
        gapAboveWords = body * 0.3
        gapAfterVerse = body * (1.6 + 0.8 * spread)
        flashMargin = cellGap * 0.35
    }

    /// The longest line of KJV text the column allows, in ems of the font.
    private static let columnEms: CGFloat = 36

    var originalFont: UIFont {
        let name = script == .hebrew
            ? AppConstants.hebrewStrongsFontName
            : AppConstants.greekStrongsFontName
        return UIFont(name: name, size: originalSize) ?? .systemFont(ofSize: originalSize)
    }

    /// The font an original word is drawn in: `font`, or a smaller one for a word
    /// that would be wider than the page. At the largest size on a phone a few
    /// long Greek words are, and a `Text` would break them in two.
    func font(for original: String, from font: UIFont) -> UIFont {
        // No letter of either script is wider than an em, so almost no word is
        // measured to find out.
        guard CGFloat(original.count) * originalSize > columnWidth else { return font }
        let width = Self.width(of: original, in: font)
        guard width > columnWidth else { return font }
        return font.withSize((originalSize * columnWidth / width).rounded(.down))
    }

    /// The width of the longest piece of a word's lines that has no place to
    /// break: the original, the transliteration, or a word of the gloss.
    func unbreakableWidth(of word: InterlinearWord) -> CGFloat {
        let face = UIFont(name: fontName, size: glossSize) ?? .systemFont(ofSize: glossSize)
        let italic = face.fontDescriptor.withSymbolicTraits(.traitItalic)
            .map { UIFont(descriptor: $0, size: transliterationSize) }
            ?? face.withSize(transliterationSize)
        return max(
            Self.width(of: word.original, in: font(for: word.original, from: originalFont)),
            Self.width(of: word.transliteration, in: italic),
            word.gloss.split(separator: " ").map { Self.width(of: String($0), in: face) }.max() ?? 0
        )
    }

    /// Rounded up, with a point to spare: a `Text` offered less than its word
    /// breaks the word.
    private static func width(of text: String, in font: UIFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 1
    }
}

// MARK: - The flow

/// Sets its subviews one after another along lines as wide as it is offered,
/// starting a line when the next one does not fit.
///
/// It takes all the width it is offered, so right-to-left words start at the
/// page's right edge however few they are.
struct InterlinearFlowLayout: Layout {
    var isRightToLeft: Bool
    var cellGap: CGFloat
    var lineGap: CGFloat
    var maximumCellWidth: CGFloat

    /// Where each cell goes, in a page whose top left corner is the origin.
    struct Arrangement: Equatable {
        var frames: [CGRect] = []
        var height: CGFloat = 0
    }

    /// The last measurement. A verse's block is asked for its size several times
    /// for each time it is placed, and measuring its texts is the cost.
    struct Cache {
        var width: CGFloat?
        var cells: [Cell] = []
        var arrangement = Arrangement()
    }

    /// A cell as measured: what it was offered, and what it took.
    struct Cell {
        var proposal: ProposedViewSize
        var size: CGSize
    }

    /// Line breaking, apart from any view.
    ///
    /// A cell wider than the page is given a line and the page's width. Every
    /// line is as tall as its tallest cell, with the tops aligned.
    static func arrange(_ sizes: [CGSize], width: CGFloat, cellGap: CGFloat,
                        lineGap: CGFloat, isRightToLeft: Bool) -> Arrangement {
        var arrangement = Arrangement()
        arrangement.frames.reserveCapacity(sizes.count)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        for size in sizes {
            let cell = CGSize(width: min(size.width, width), height: size.height)
            // Half a point, so that rounding does not break a line that fits.
            if x > 0, x + cell.width > width + 0.5 {
                x = 0
                y += lineHeight + lineGap
                lineHeight = 0
            }
            let leading = isRightToLeft ? width - x - cell.width : x
            arrangement.frames.append(CGRect(origin: CGPoint(x: leading, y: y), size: cell))
            x += cell.width + cellGap
            lineHeight = max(lineHeight, cell.height)
        }
        arrangement.height = y + lineHeight
        return arrangement
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews,
                      cache: inout Cache) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(
            by: CGSize(width: CGFloat.greatestFiniteMagnitude, height: 0)
        ).width
        measure(subviews, width: width, cache: &cache)
        let used = cache.arrangement.frames.map(\.maxX).max() ?? 0
        return CGSize(width: width < .greatestFiniteMagnitude ? width : used,
                      height: cache.arrangement.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout Cache) {
        measure(subviews, width: bounds.width, cache: &cache)
        for index in subviews.indices {
            let frame = cache.arrangement.frames[index]
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: cache.cells[index].proposal
            )
        }
    }

    // The default implementations ask every cell for its guides. The words line
    // up with nothing outside the block.
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect,
                           proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout Cache) -> CGFloat? { nil }
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect,
                           proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout Cache) -> CGFloat? { nil }

    private func measure(_ subviews: Subviews, width: CGFloat, cache: inout Cache) {
        guard cache.width != width || cache.cells.count != subviews.count else { return }
        cache.width = width
        cache.cells = subviews.map { cell($0, width: width) }
        cache.arrangement = Self.arrange(
            cache.cells.map(\.size), width: width, cellGap: cellGap,
            lineGap: lineGap,
            // Asked for its ideal size it has no width, and so no right edge to
            // start from. It is placed in the width it then gets.
            isRightToLeft: isRightToLeft && width < .greatestFiniteMagnitude
        )
    }

    /// A cell is as wide as its longest line, up to `maximumCellWidth` or its
    /// longest single word, whichever is wider, and never wider than the page.
    private func cell(_ subview: LayoutSubview, width: CGFloat) -> Cell {
        let ideal = subview.sizeThatFits(.unspecified)
        guard ideal.width > min(maximumCellWidth, width) else {
            return Cell(proposal: .unspecified, size: ideal)
        }
        let word = subview[InterlinearUnbreakableWidth.self]?() ?? 0
        let proposal = ProposedViewSize(
            width: min(max(maximumCellWidth, word), width), height: nil
        )
        return Cell(proposal: proposal, size: subview.sizeThatFits(proposal))
    }
}

/// The narrowest a cell can be without breaking a word in two. A closure, because
/// only a cell that has to wrap is asked.
struct InterlinearUnbreakableWidth: LayoutValueKey {
    static let defaultValue: (() -> CGFloat)? = nil
}

// MARK: - A verse's words

/// The original words of one verse, or of a Psalm's title.
struct InterlinearWordsView: View {
    let words: [InterlinearWord]
    let metrics: InterlinearMetrics
    let showsParsing: Bool
    let showsRedLetters: Bool
    let pane: ReaderPaneModel

    var body: some View {
        let flashed = pane.flashedInterlinearWord
        let searched = pane.searchHighlightStrongs
        let first = words.first?.id ?? 0, last = words.last?.id ?? 0
        InterlinearFlowLayout(
            isRightToLeft: metrics.script.isRightToLeft,
            cellGap: metrics.cellGap,
            lineGap: metrics.lineGap,
            maximumCellWidth: metrics.maximumCellWidth
        ) {
            let font = metrics.originalFont
            ForEach(words) { word in
                InterlinearWordCell(
                    word: word, metrics: metrics, originalFont: font,
                    showsParsing: showsParsing,
                    isRed: showsRedLetters && word.isWordOfChrist,
                    isSearched: InterlinearText.isMarked(word, forSearch: searched),
                    isFlashed: word.id == flashed
                )
                    .onTapGesture {
                        // The verse above it can have text selected.
                        guard !ReaderTextSelection.isShowing else { return }
                        pane.openInterlinearWord(word)
                    }
                    .accessibilityLabel { _ in
                        InterlinearSpokenWord(original: word.original, gloss: word.gloss,
                                              script: metrics.script)
                    }
                    .accessibilityValue(Text(word.parsing?.description ?? ""),
                                        isEnabled: showsParsing && word.parsing != nil)
                    .accessibilityAddTraits(.isButton)
                    // In the order they are read. Left to itself SwiftUI goes by
                    // where they are, from the left, and reads a line of Hebrew
                    // backwards (MEASURED, iOS 27.3, from the view's own
                    // `accessibilityElements`, with and without this). No UI test
                    // can see it: a hierarchy dump sorts them by place either way.
                    .accessibilitySortPriority(Double(last - word.id + 1))
                    .accessibilityIdentifier(
                        "interlinear.word.\(word.verse).\(word.id - first)"
                    )
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(InterlinearText.containerLabel(
            script: metrics.script, verse: words.first?.verse ?? 0
        ))
    }
}

/// One word: the original, its transliteration, its gloss and, with the Morph
/// row on, its parsing, each on a line of its own.
private struct InterlinearWordCell: View {
    let word: InterlinearWord
    let metrics: InterlinearMetrics
    let originalFont: UIFont
    let showsParsing: Bool
    /// Whether its gloss is in red letters.
    let isRed: Bool
    /// Whether it carries a number the open search result is for.
    let isSearched: Bool
    /// Whether a tap has just landed on it.
    let isFlashed: Bool

    var body: some View {
        // The flash goes over the search's yellow, and takes its black text with
        // it, for the reasons in `ChapterTextRenderer.flashStrongsWord`.
        Text(InterlinearText.cell(for: word, metrics: metrics, originalFont: originalFont,
                                  showsParsing: showsParsing, isRed: isRed,
                                  isMarked: isSearched && !isFlashed))
            // The lines start where the script does.
            .multilineTextAlignment(metrics.script.isRightToLeft ? .trailing : .leading)
            .layoutValue(key: InterlinearUnbreakableWidth.self,
                         value: { [metrics, word] in metrics.unbreakableWidth(of: word) })
            // A tap is answered where the flash is drawn: a little outside the
            // cell, which for a word as short as the Greek article is narrow.
            .contentShape(.rect.inset(by: -metrics.flashMargin))
            .background {
                if isFlashed {
                    RoundedRectangle(cornerRadius: metrics.flashMargin, style: .continuous)
                        .fill(ChapterTextRenderer.strongsFlashColour)
                        .padding(-metrics.flashMargin)
                }
            }
    }
}

/// What VoiceOver says for a word, as the content of an accessibility label: the
/// gloss, then the word in its own language's voice.
///
/// Two `Text`s, because SwiftUI gives VoiceOver a language for a whole `Text` and
/// drops it from a run inside one: an `AttributedString`'s `languageIdentifier`
/// and a `Text` interpolated in another both reached it with no language (MEASURED,
/// iOS 27.3). It joins the two itself (`God, אֱלֹהִ֑ים`).
///
/// Greek is the modern language's. There is no voice for `grc`: of the 68 a
/// simulator has, one is el-GR and one he-IL, and asking for `grc` gives none.
struct InterlinearSpokenWord: View {
    let original: String
    let gloss: String
    let script: InterlinearChapter.Script

    var body: some View {
        let gloss = InterlinearText.spokenGloss(self.gloss)
        if !gloss.isEmpty {
            Text(verbatim: gloss)
        }
        Text(verbatim: original)
            .typesettingLanguage(.init(languageCode: script == .hebrew ? .hebrew : .greek))
    }
}

/// The text of a cell, kept apart from the view so that it can be read in a test.
enum InterlinearText {
    /// Whether an open Strong's search result marks the word. `numbers` are what
    /// the KJV's words are marked by (`searchHighlightStrongs`): the number
    /// searched for, an `H` one both with and without its leading zero.
    static func isMarked(_ word: InterlinearWord, forSearch numbers: [String]) -> Bool {
        word.strongs.contains(where: numbers.contains)
    }

    /// `isMarked` puts a search's highlight on the original word, in the colours
    /// the KJV's words get (`ChapterTextRenderer.jacket`). `isRed` is for the gloss
    /// alone: the red is the English Bible's, and the other lines are not English.
    static func cell(for word: InterlinearWord, metrics: InterlinearMetrics,
                     originalFont: UIFont, showsParsing: Bool,
                     isRed: Bool = false, isMarked: Bool = false) -> AttributedString {
        var out = AttributedString(word.original)
        out.font = Font(metrics.font(for: word.original, from: originalFont))
        out.foregroundColor = isMarked ? .black : .primary
        if isMarked { out.backgroundColor = .yellow }

        func add(_ line: AttributedString) {
            guard !line.characters.isEmpty else { return }
            out += AttributedString("\n") + line
        }

        var transliteration = AttributedString(word.transliteration)
        transliteration.font = Font.custom(
            metrics.fontName, fixedSize: metrics.transliterationSize
        ).italic()
        transliteration.foregroundColor = .secondary
        add(transliteration)

        var gloss = Self.gloss(of: word, isRed: isRed)
        gloss.font = .custom(metrics.fontName, fixedSize: metrics.glossSize)
        add(gloss)

        if showsParsing, let parsing = word.parsing {
            var abbreviation = AttributedString(parsing.abbreviation)
            abbreviation.font = .custom(metrics.fontName, fixedSize: metrics.parsingSize)
            abbreviation.foregroundColor = .secondary
            add(abbreviation)
        }
        return out
    }

    /// A word's gloss without its angle brackets, what stood between them set
    /// back in grey, or in red letters in a fainter red. In no font: a cell and
    /// the study popup set their own.
    static func gloss(of word: InterlinearWord, isRed: Bool = false) -> AttributedString {
        let colour: Color = isRed ? .wordOfChrist : .primary
        let faint: Color = isRed ? .wordOfChrist.opacity(0.7) : .secondary
        return glossPieces(word.gloss).reduce(into: AttributedString()) { gloss, piece in
            var text = AttributedString(piece.text)
            text.foregroundColor = piece.isUntranslated ? faint : colour
            gloss += text
        }
    }

    /// A gloss with the angle brackets taken out, and what stood between them
    /// told apart: `<it> was` is "it", not translated, and " was".
    static func glossPieces(_ gloss: String) -> [(text: String, isUntranslated: Bool)] {
        var pieces: [(text: String, isUntranslated: Bool)] = []
        var rest = Substring(gloss)
        while let open = rest.firstIndex(of: "<"),
              let close = rest[open...].firstIndex(of: ">") {
            pieces.append((String(rest[..<open]), false))
            pieces.append((String(rest[rest.index(after: open)..<close]), true))
            rest = rest[rest.index(after: close)...]
        }
        pieces.append((String(rest), false))
        return pieces.filter { !$0.text.isEmpty }
    }

    // MARK: VoiceOver

    /// A word's gloss for VoiceOver, which would read out brackets of either kind.
    static func spokenGloss(_ gloss: String) -> String {
        gloss.filter { !"<>[]".contains($0) }
    }

    /// The name of a verse's words as a group, and of a Psalm's title's (verse 0).
    static func containerLabel(script: InterlinearChapter.Script, verse: Int) -> String {
        guard verse > 0 else { return String(localized: "InterlinearHebrewTitleWords") }
        return String.localizedStringWithFormat(
            script == .hebrew
                ? String(localized: "InterlinearHebrewVerseWords")
                : String(localized: "InterlinearGreekVerseWords"),
            verse
        )
    }

    // MARK: Copying

    /// The words as one text with the reference under it. A maqaf joins its word
    /// to the next, so nothing goes between those two. The reference has a line
    /// of its own, so that neither line mixes the two directions.
    static func copied(_ words: [InterlinearWord], reference: String) -> String {
        var text = ""
        for word in words {
            if !text.isEmpty, text.unicodeScalars.last != "\u{05BE}" { text += " " }
            text += word.original
        }
        return "\(text)\n\(reference)"
    }
}
