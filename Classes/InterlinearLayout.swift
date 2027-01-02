//
//  InterlinearLayout.swift
//  SimpleScripture
//
//  Where the original words of a verse go and what each of them is drawn with:
//  the work of the interlinear mode, done once for a chapter and ahead of the
//  reader. `SwiftUIInterlinearView.swift` draws the result.
//
//  ── Why it is not SwiftUI's to do ─────────────────────────────────────────
//
//  A cell was a `Text`, and a verse a SwiftUI layout of them: 14 cells on
//  average and 58 at most. A lazy stack builds a whole row on the frame it
//  scrolls in, so that frame made, resolved, measured and drew every cell, and
//  took two to three times as long as a ProMotion display gives it (MEASURED,
//  iOS 27.3: 13 to 16 ms on this Mac's processor, where there are 8.3). Given
//  ready-made strings and sizes SwiftUI was hardly faster: what costs is that
//  each word is a view.
//
//  Laid out here with Core Text, a verse is measured once, off the main thread
//  as a rule (`InterlinearPage.prepare(from:)`), and its row is one view.
//
//  ── Colours ───────────────────────────────────────────────────────────────
//
//  A line is laid out with no colour in it, only what each piece of it is
//  (`InterlinearInk`). Dark mode, a search's mark and a flash are then another
//  drawing of the same lines and not another layout.
//

import CoreText
import UIKit

/// What a piece of a cell's text is, which is what decides its colour.
enum InterlinearInk: Int {
    case word
    /// A transliteration, a parsing, and a word of a gloss that the English leaves
    /// untranslated.
    case faint
    /// The gloss of a word of Christ's, with Red Letter on, and an untranslated word in
    /// one.
    case christ, faintChrist

    /// The colours the verse above is in.
    var colour: UIColor {
        switch self {
        case .word: .label
        case .faint: .secondaryLabel
        case .christ: .wordOfChrist
        case .faintChrist: .wordOfChrist.withAlphaComponent(0.7)
        }
    }

    fileprivate static let key = NSAttributedString.Key("InterlinearInk")
}

// MARK: - A word

/// One word as measured: a cell of the verse's flow.
struct InterlinearCell {
    /// A line of a cell. A cell's first is the original word.
    struct Line {
        let line: CTLine
        /// In the cell: its left edge, its top, its foot and its baseline.
        let x: CGFloat
        let top: CGFloat
        let bottom: CGFloat
        let baseline: CGFloat
        let width: CGFloat
    }

    var size = CGSize.zero
    var lines: [Line] = []
}

/// The fonts of an interlinear page.
struct InterlinearFonts {
    let original: UIFont
    let transliteration: UIFont
    let gloss: UIFont
    let parsing: UIFont

    init(_ metrics: InterlinearMetrics) {
        original = metrics.originalFont
        let face = { (size: CGFloat) in
            UIFont(name: metrics.fontName, size: size) ?? .systemFont(ofSize: size)
        }
        gloss = face(metrics.glossSize)
        parsing = face(metrics.parsingSize)
        transliteration = face(metrics.transliterationSize).italic
    }
}

private extension UIFont {
    /// The same font where the face has no italic.
    var italic: UIFont {
        fontDescriptor.withSymbolicTraits(.traitItalic)
            .map { UIFont(descriptor: $0, size: pointSize) } ?? self
    }
}

/// The text of a cell, a string for each of its lines.
enum InterlinearText {
    /// A piece of a line and what it is.
    typealias Piece = (text: String, ink: InterlinearInk)

    /// The word, its transliteration, its gloss and, with the Morph row on, its parsing.
    /// One with nothing in it takes no line.
    ///
    /// `isRed` is for the gloss alone: the red is the English Bible's, and the other
    /// lines are not English.
    static func lines(of word: InterlinearWord, showsParsing: Bool,
                      isRed: Bool) -> [(line: InterlinearMetrics.Line, pieces: [Piece])] {
        let gloss = glossPieces(word.gloss).map { piece -> Piece in
            switch (isRed, piece.isUntranslated) {
            case (false, false): (piece.text, .word)
            case (false, true): (piece.text, .faint)
            case (true, false): (piece.text, .christ)
            case (true, true): (piece.text, .faintChrist)
            }
        }
        return [
            (.original, [(word.original, .word)]),
            (.transliteration, [(word.transliteration, .faint)]),
            (.gloss, gloss),
            (.parsing, showsParsing ? [(word.parsing?.abbreviation ?? "", .faint)] : []),
        ].filter { $0.1.contains { !$0.text.isEmpty } }
    }

    /// Whether an open Strong's search result marks the word. `numbers` are what
    /// the KJV's words are marked by (`searchHighlightStrongs`): the number
    /// searched for, an `H` one both with and without its leading zero.
    static func isMarked(_ word: InterlinearWord, forSearch numbers: [String]) -> Bool {
        word.strongs.contains(where: numbers.contains)
    }

    /// A gloss with the angle brackets taken out, and what stood between them
    /// told apart: `<it> was` is "it", not translated, and " was".
    static func glossPieces(_ gloss: String) -> [(text: String, isUntranslated: Bool)] {
        guard gloss.contains("<") else { return gloss.isEmpty ? [] : [(gloss, false)] }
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

extension InterlinearCell {
    /// Lays out one word.
    ///
    /// A cell is as wide as its longest line, up to `maximumCellWidth` or its
    /// longest single word, whichever is wider, and never wider than the page.
    init(_ word: InterlinearWord, metrics: InterlinearMetrics, fonts: InterlinearFonts,
         showsParsing: Bool, isRed: Bool, pageWidth: CGFloat) {
        let strings = InterlinearText.lines(of: word, showsParsing: showsParsing, isRed: isRed)
            .map { line, pieces in
                let font = switch line {
                case .original: metrics.font(for: word.original, from: fonts.original)
                case .transliteration: fonts.transliteration
                case .gloss: fonts.gloss
                case .parsing: fonts.parsing
                }
                let string = NSMutableAttributedString()
                for piece in pieces {
                    string.append(NSAttributedString(string: piece.text, attributes: [
                        .font: font, InterlinearInk.key: piece.ink.rawValue,
                        // Or it is drawn in black whatever the context's colour is.
                        .init(kCTForegroundColorFromContextAttributeName as String): true,
                    ]))
                }
                return string as NSAttributedString
            }
        var lines = strings.map(CTLineCreateWithAttributedString)
        var widths = lines.map(Self.width)
        if (widths.max() ?? 0) > min(metrics.maximumCellWidth, pageWidth) {
            let widest = min(max(metrics.maximumCellWidth, metrics.unbreakableWidth(of: word)),
                             pageWidth)
            lines = zip(strings, zip(lines, widths)).flatMap { string, line in
                line.1 > widest ? Self.broken(string, to: widest) : [line.0]
            }
            widths = lines.map(Self.width)
        }

        // Up to a whole pixel, as SwiftUI gives a text its size.
        let wholePixels = { (length: CGFloat) in
            (length * metrics.displayScale).rounded(.up) / metrics.displayScale
        }
        size.width = wholePixels(widths.max() ?? 0)
        for (line, width) in zip(lines, widths) {
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            let top = size.height
            size.height += ascent + descent + leading
            self.lines.append(Line(
                line: line,
                // The lines start where the script does.
                x: metrics.script.isRightToLeft ? size.width - width : 0,
                top: top, bottom: size.height, baseline: top + ascent, width: width
            ))
        }
        size.height = wholePixels(size.height)
    }

    private static func width(of line: CTLine) -> CGFloat {
        CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)
    }

    /// `string` in lines no wider than `width`.
    ///
    /// Broken by TextKit, which a SwiftUI `Text` is broken by: it does not leave a short
    /// word alone on the last line (`.pushOut`). Core Text's own breaks do, and put the
    /// `ms` of `Conj-w | V-Peal-Prtcpl-ms` under the rest.
    private static func broken(_ string: NSAttributedString, to width: CGFloat) -> [CTLine] {
        let style = NSMutableParagraphStyle()
        style.lineBreakStrategy = .standard
        let storage = NSTextStorage(attributedString: string)
        storage.addAttribute(.paragraphStyle, value: style,
                             range: NSRange(location: 0, length: storage.length))
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        var lines: [CTLine] = []
        manager.enumerateLineFragments(
            forGlyphRange: manager.glyphRange(for: container)
        ) { _, _, _, glyphs, _ in
            let characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            lines.append(CTLineCreateWithAttributedString(string.attributedSubstring(from: characters)))
        }
        return lines
    }
}

// MARK: - A verse

/// The original words of one verse, or of a Psalm's title, and where they go.
///
/// **Measured when it is first asked about a width**, by whichever thread asks. The page
/// asks about all of its verses in the background, and a row that scrolls in ahead of it
/// measures its own. Reading one that is measured costs nothing.
final class InterlinearVerseLayout: @unchecked Sendable {
    /// The cells, set in lines as wide as the page.
    struct Measured {
        let width: CGFloat
        let cells: [InterlinearCell]
        /// Where each goes, in a page whose top left corner is the origin.
        let frames: [CGRect]
        let size: CGSize
    }

    let words: [InterlinearWord]
    let metrics: InterlinearMetrics
    let showsParsing: Bool
    private let showsRedLetters: Bool

    private let lock = NSLock()
    private var last: Measured?

    init(words: [InterlinearWord], metrics: InterlinearMetrics, showsParsing: Bool,
         showsRedLetters: Bool) {
        self.words = words
        self.metrics = metrics
        self.showsParsing = showsParsing
        self.showsRedLetters = showsRedLetters
    }

    /// With no width it is the size the words ask for, on one line.
    func measured(width: CGFloat?, fonts: InterlinearFonts? = nil) -> Measured {
        let width = width ?? .greatestFiniteMagnitude
        lock.lock()
        defer { lock.unlock() }
        if let last, last.width == width { return last }
        let fonts = fonts ?? InterlinearFonts(metrics)
        let cells = words.map {
            InterlinearCell($0, metrics: metrics, fonts: fonts, showsParsing: showsParsing,
                            isRed: showsRedLetters && $0.isWordOfChrist, pageWidth: width)
        }
        let arrangement = InterlinearFlow.arrange(
            cells.map(\.size), width: width, cellGap: metrics.cellGap, lineGap: metrics.lineGap,
            // Asked for its ideal size it has no width, and so no right edge to
            // start from. It is placed in the width it then gets.
            isRightToLeft: metrics.script.isRightToLeft && width < .greatestFiniteMagnitude
        )
        let used = arrangement.frames.map(\.maxX).max() ?? 0
        let measured = Measured(
            width: width, cells: cells, frames: arrangement.frames,
            // It takes all the width it is offered, so right-to-left words start at the
            // page's right edge however few they are.
            size: CGSize(width: width < .greatestFiniteMagnitude ? width : used,
                         height: arrangement.height)
        )
        last = measured
        return measured
    }

    /// The word at `point`, a little outside its cell included: where its flash is drawn,
    /// which for a word as short as the Greek article is narrow.
    func word(at point: CGPoint, width: CGFloat) -> InterlinearWord? {
        measured(width: width).frames
            .firstIndex { $0.insetBy(dx: -metrics.flashMargin, dy: -metrics.flashMargin).contains(point) }
            .map { words[$0] }
    }
}

/// Sets cells one after another along lines as wide as the page, starting a line when the
/// next one does not fit.
enum InterlinearFlow {
    /// Where each cell goes, in a page whose top left corner is the origin.
    struct Arrangement: Equatable {
        var frames: [CGRect] = []
        var height: CGFloat = 0
    }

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
}

// MARK: - A chapter

/// A chapter's original words laid out for one page: a font, a size and a width.
final class InterlinearPage: Sendable {
    /// What a page is laid out for. A chapter is told by its name, because comparing two
    /// is comparing every word.
    struct Key: Equatable {
        let chapter: String
        let metrics: InterlinearMetrics
        let showsParsing: Bool
        let showsRedLetters: Bool
    }

    let key: Key
    /// By verse. Verse 0 is a Psalm's title.
    let verses: [Int: InterlinearVerseLayout]

    init(_ chapter: InterlinearChapter, key: Key) {
        self.key = key
        verses = chapter.words.mapValues {
            InterlinearVerseLayout(words: $0, metrics: key.metrics, showsParsing: key.showsParsing,
                                   showsRedLetters: key.showsRedLetters)
        }
    }

    /// Measures every verse from `verse` to the end of the chapter and then those before
    /// it, or the first `count` of them. For a background thread: a long chapter takes
    /// 30 ms on a Mac.
    func prepare(from verse: Int, count: Int = .max) {
        let fonts = InterlinearFonts(key.metrics)
        let numbers = verses.keys.sorted()
        let order = numbers.filter { $0 >= verse } + numbers.filter { $0 < verse }.reversed()
        for number in order.prefix(count) {
            guard !Task.isCancelled else { return }
            _ = verses[number]?.measured(width: key.metrics.columnWidth, fonts: fonts)
        }
    }
}

// MARK: - Drawing

extension InterlinearCell {
    /// Draws the cell with its top left corner at `origin`, in a context that has its own
    /// at the top left. A search's mark is the KJV line's, black on yellow, on the
    /// original word alone: the gloss is not what was searched for.
    func draw(at origin: CGPoint, in context: CGContext, isMarked: Bool) {
        for (index, line) in lines.enumerated() {
            let isMarked = isMarked && index == 0
            if isMarked {
                context.setFillColor(UIColor.systemYellow.cgColor)
                context.fill(CGRect(x: origin.x + line.x, y: origin.y + line.top,
                                    width: line.width, height: line.bottom - line.top))
            }
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            context.textPosition = CGPoint(x: origin.x + line.x, y: origin.y + line.baseline)
            let runs = CTLineGetGlyphRuns(line.line) as? [CTRun] ?? []
            for run in runs {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                let ink = (attributes[InterlinearInk.key.rawValue] as? Int)
                    .flatMap(InterlinearInk.init)
                context.setFillColor((isMarked ? .black : (ink ?? .word).colour).cgColor)
                CTRunDraw(run, context, CFRange(location: 0, length: 0))
            }
        }
    }
}
