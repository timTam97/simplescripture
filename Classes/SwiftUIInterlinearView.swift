//
//  SwiftUIInterlinearView.swift
//  PocketSword
//
//  The original words under a verse in the interlinear reading mode: a flow of
//  cells, one per word, that wraps at the page's edge. Hebrew and Aramaic run
//  from the right, Greek from the left.
//
//  ── One view per verse ────────────────────────────────────────────────────
//
//  A chapter can have over 1,200 words and a verse over 50, and a row builds all
//  of itself as it scrolls in. So a word is not a view: a verse's words are laid
//  out ahead of time (`InterlinearLayout.swift`) and one view draws them.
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
    /// Pixels to a point.
    let displayScale: CGFloat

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
         availableWidth: CGFloat, textScale: CGFloat = 1, displayScale: CGFloat = 3) {
        self.script = script
        self.displayScale = displayScale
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

    /// The lines of a cell, from the top.
    enum Line {
        case original, transliteration, gloss, parsing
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

// MARK: - A verse's words

/// The original words of one verse, or of a Psalm's title.
struct InterlinearWordsView: View {
    let layout: InterlinearVerseLayout
    let pane: ReaderPaneModel

    var body: some View {
        let words = layout.words
        let first = words.first?.id ?? 0
        let searched = pane.searchHighlightStrongs
        InterlinearWordsSurface(
            layout: layout,
            marked: searched.isEmpty ? [] : Set(words.indices.filter {
                InterlinearText.isMarked(words[$0], forSearch: searched)
            }),
            // Ids count up through the chapter.
            flashed: pane.flashedInterlinearWord.map { $0 - first }
                .flatMap { words.indices.contains($0) ? $0 : nil },
            open: pane.openInterlinearWord
        )
        .allowsHitTesting(false)
        .overlay {
            // The taps are SwiftUI's, so that a drag from a word scrolls the chapter and a
            // swipe from one turns the page.
            GeometryReader { proxy in
                Color.clear
                    .contentShape(InterlinearCellsShape(layout: layout))
                    .onTapGesture { point in
                        // The verse above it can have text selected.
                        guard !ReaderTextSelection.isShowing,
                              let word = layout.word(at: point, width: proxy.size.width)
                        else { return }
                        pane.openInterlinearWord(word)
                    }
            }
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(InterlinearText.containerLabel(
            script: layout.metrics.script, verse: words.first?.verse ?? 0
        ))
    }
}

/// Where a tap is on a word: each cell and the margin its flash has.
private struct InterlinearCellsShape: Shape {
    let layout: InterlinearVerseLayout

    nonisolated func path(in rect: CGRect) -> Path {
        let margin = layout.metrics.flashMargin
        return Path { path in
            for frame in layout.measured(width: rect.width).frames {
                path.addRect(frame.insetBy(dx: -margin, dy: -margin))
            }
        }
    }
}

/// The view that draws a verse's words.
private struct InterlinearWordsSurface: UIViewRepresentable {
    let layout: InterlinearVerseLayout
    /// The words an open search result is for, and the one a tap has just landed on, by
    /// their places in the verse.
    let marked: Set<Int>
    let flashed: Int?
    let open: @MainActor (InterlinearWord) -> Void

    func makeUIView(context: Context) -> InterlinearWordsUIView { InterlinearWordsUIView() }

    func updateUIView(_ view: InterlinearWordsUIView, context: Context) {
        view.open = open
        view.show(layout, marked: marked, flashed: flashed)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: InterlinearWordsUIView,
                      context: Context) -> CGSize? {
        layout.measured(width: proposal.width).size
    }
}

/// Draws a verse's words, **a layer to each line of them**. A view's own drawing is one
/// bitmap, which for a long verse at a large text size is taller than can be drawn.
final class InterlinearWordsUIView: UIView {
    var open: @MainActor (InterlinearWord) -> Void = { _ in }

    private var layout: InterlinearVerseLayout?
    private var measured: InterlinearVerseLayout.Measured?
    private var marked: Set<Int> = []
    private var flashed: Int?
    private var lines: [LineLayer] = []
    private let flash = CALayer()
    private var elements: [UIAccessibilityElement]?

    /// One line of words.
    private final class LineLayer: CALayer {
        /// Places of the words in the verse.
        var words: Range<Int> = 0..<0
        weak var owner: InterlinearWordsUIView?

        override func draw(in context: CGContext) {
            owner?.draw(words, in: context, origin: frame.origin)
        }

        /// Nothing here fades: a line is redrawn, or the flash moved, in one frame.
        override func action(forKey event: String) -> (any CAAction)? { NSNull() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        flash.isHidden = true
        flash.cornerCurve = .continuous
        layer.addSublayer(flash)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self,
                                 UITraitDisplayScale.self]) { (view: Self, _) in
            view.setLines()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ layout: InterlinearVerseLayout, marked: Set<Int>, flashed: Int?) {
        if layout !== self.layout {
            self.layout = layout
            self.marked = marked
            self.flashed = flashed
            measured = nil
            setNeedsLayout()
            return
        }
        guard marked != self.marked || flashed != self.flashed else { return }
        // The flash goes over a search's yellow, and takes its black text with it.
        let changed = marked.symmetricDifference(self.marked)
            .union([flashed, self.flashed].compactMap { $0 }.filter(marked.contains))
        self.marked = marked
        self.flashed = flashed
        for line in lines where changed.contains(where: line.words.contains) {
            line.setNeedsDisplay()
        }
        setFlash()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let layout, bounds.width > 0, measured?.width != bounds.width else { return }
        measured = layout.measured(width: bounds.width)
        elements = nil
        setLines()
        setFlash()
    }

    /// Gives each line of words a layer where it is, and has it drawn.
    private func setLines() {
        guard let layout, let measured else { return }
        // Points, accents and a slanted letter reach outside their lines.
        let margin = layout.metrics.originalSize / 2
        var words: [Range<Int>] = []
        for (index, frame) in measured.frames.enumerated() {
            if let last = words.last, measured.frames[last.lowerBound].minY == frame.minY {
                words[words.count - 1] = last.lowerBound..<(index + 1)
            } else {
                words.append(index..<(index + 1))
            }
        }
        while lines.count > words.count { lines.removeLast().removeFromSuperlayer() }
        while lines.count < words.count {
            let line = LineLayer()
            line.owner = self
            layer.addSublayer(line)
            lines.append(line)
        }
        for (line, words) in zip(lines, words) {
            line.words = words
            line.contentsScale = traitCollection.displayScale
            line.frame = measured.frames[words]
                .reduce(CGRect.null) { $0.union($1) }
                .insetBy(dx: -margin, dy: -margin)
                .integral
            line.setNeedsDisplay()
        }
    }

    private func setFlash() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let flashed, let layout, let measured, measured.frames.indices.contains(flashed) {
            let margin = layout.metrics.flashMargin
            flash.frame = measured.frames[flashed].insetBy(dx: -margin, dy: -margin)
            flash.cornerRadius = margin
            flash.backgroundColor = ChapterTextRenderer.strongsFlashUIColour
                .resolvedColor(with: traitCollection).cgColor
            flash.isHidden = false
        } else {
            flash.isHidden = true
        }
        CATransaction.commit()
    }

    private func draw(_ words: Range<Int>, in context: CGContext, origin: CGPoint) {
        guard let measured else { return }
        traitCollection.performAsCurrent {
            for index in words {
                let frame = measured.frames[index]
                measured.cells[index].draw(
                    at: CGPoint(x: frame.minX - origin.x, y: frame.minY - origin.y),
                    in: context, isMarked: marked.contains(index) && index != flashed
                )
            }
        }
    }

    // MARK: Accessibility

    /// A button for each word, in reading order, made when something asks: for a verse
    /// that is scrolled past with VoiceOver off, never.
    override var accessibilityElements: [Any]? {
        get {
            if let elements { return elements }
            guard let layout, let measured else { return nil }
            let first = layout.words.first?.id ?? 0
            let made = zip(layout.words, measured.frames).map { word, frame in
                let element = WordElement(accessibilityContainer: self)
                element.activate = { [weak self] in self?.open(word) }
                element.accessibilityFrameInContainerSpace = frame
                element.accessibilityAttributedLabel = Self.spoken(
                    word, script: layout.metrics.script
                )
                element.accessibilityValue = layout.showsParsing ? word.parsing?.description : nil
                element.accessibilityTraits = .button
                element.accessibilityIdentifier = "interlinear.word.\(word.verse).\(word.id - first)"
                return element
            }
            elements = made
            return made
        }
        set {}
    }

    private final class WordElement: UIAccessibilityElement {
        var activate: () -> Void = {}

        override func accessibilityActivate() -> Bool {
            activate()
            return true
        }
    }

    /// What VoiceOver says for a word, as in the study popup (`InterlinearSpokenWord`).
    private static func spoken(_ word: InterlinearWord,
                               script: InterlinearChapter.Script) -> NSAttributedString {
        let gloss = InterlinearText.spokenGloss(word.gloss)
        let spoken = NSMutableAttributedString(string: gloss.isEmpty ? "" : "\(gloss), ")
        spoken.append(NSAttributedString(string: word.original, attributes: [
            .accessibilitySpeechLanguage: script == .hebrew ? "he-IL" : "el-GR",
        ]))
        return spoken
    }
}

/// What VoiceOver says for a word in the study popup, as the content of an accessibility
/// label: the gloss, then the word in its own language's voice.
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

extension InterlinearText {
    /// A word's gloss for the study popup, without its angle brackets and what stood
    /// between them set back in grey. In no font: the popup sets its own.
    static func gloss(of word: InterlinearWord) -> AttributedString {
        glossPieces(word.gloss).reduce(into: AttributedString()) { gloss, piece in
            var text = AttributedString(piece.text)
            text.foregroundColor = piece.isUntranslated ? .secondary : .primary
            gloss += text
        }
    }
}
