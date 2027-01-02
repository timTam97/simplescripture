//
//  SwiftUIInterlinearViewTests.swift
//  SimpleScriptureTests
//
//  The interlinear page's line breaking, its measurements and its cells' text.
//

import SwiftUI
import XCTest
@testable import SimpleScripture

final class SwiftUIInterlinearViewTests: XCTestCase {

    // MARK: - Line breaking

    private func arrange(_ sizes: [CGSize], width: CGFloat,
                         rightToLeft: Bool) -> InterlinearFlow.Arrangement {
        InterlinearFlow.arrange(sizes, width: width, cellGap: 10, lineGap: 20,
                                      isRightToLeft: rightToLeft)
    }

    func testWordsFillALineAndGoOnToTheNext() {
        // 40 + 10 + 50 = 100, and the third does not fit after them.
        let sizes = [CGSize(width: 40, height: 30), CGSize(width: 50, height: 60),
                     CGSize(width: 30, height: 30)]
        let greek = arrange(sizes, width: 100, rightToLeft: false)
        XCTAssertEqual(greek.frames, [
            CGRect(x: 0, y: 0, width: 40, height: 30),
            CGRect(x: 50, y: 0, width: 50, height: 60),
            // Under the tallest cell of the line above, tops aligned.
            CGRect(x: 0, y: 80, width: 30, height: 30),
        ])
        XCTAssertEqual(greek.height, 110)

        // The same lines from the right edge.
        let hebrew = arrange(sizes, width: 100, rightToLeft: true)
        XCTAssertEqual(hebrew.frames, [
            CGRect(x: 60, y: 0, width: 40, height: 30),
            CGRect(x: 0, y: 0, width: 50, height: 60),
            CGRect(x: 70, y: 80, width: 30, height: 30),
        ])
        XCTAssertEqual(hebrew.height, 110)
    }

    func testAWordThatDoesNotFitByAPointStartsALine() {
        let sizes = [CGSize(width: 40, height: 30), CGSize(width: 51, height: 30)]
        XCTAssertEqual(arrange(sizes, width: 100, rightToLeft: false).frames.map(\.minY), [0, 50])
        // Within half a point it is rounding, not a word too many.
        let rounded = [CGSize(width: 40, height: 30), CGSize(width: 50.4, height: 30)]
        XCTAssertEqual(arrange(rounded, width: 100, rightToLeft: false).frames.map(\.minY), [0, 0])
    }

    func testAWordWiderThanThePageHasALineOfThePagesWidth() {
        let sizes = [CGSize(width: 30, height: 30), CGSize(width: 140, height: 30),
                     CGSize(width: 30, height: 30)]
        for rightToLeft in [false, true] {
            let arrangement = arrange(sizes, width: 100, rightToLeft: rightToLeft)
            XCTAssertEqual(arrangement.frames.map(\.minY), [0, 50, 100])
            XCTAssertEqual(arrangement.frames[1], CGRect(x: 0, y: 50, width: 100, height: 30))
            XCTAssertEqual(arrangement.frames[2].minX, rightToLeft ? 70 : 0)
            XCTAssertEqual(arrangement.height, 130)
        }
        // First on the page, it does not leave an empty line above it.
        XCTAssertEqual(arrange([sizes[1]], width: 100, rightToLeft: true),
                       .init(frames: [CGRect(x: 0, y: 0, width: 100, height: 30)], height: 30))
    }

    func testOneWordStandsAtTheScriptsEdgeAndNoneTakesNoRoom() {
        let word = [CGSize(width: 40, height: 30)]
        XCTAssertEqual(arrange(word, width: 100, rightToLeft: false),
                       .init(frames: [CGRect(x: 0, y: 0, width: 40, height: 30)], height: 30))
        XCTAssertEqual(arrange(word, width: 100, rightToLeft: true),
                       .init(frames: [CGRect(x: 60, y: 0, width: 40, height: 30)], height: 30))
        XCTAssertEqual(arrange([], width: 100, rightToLeft: true), .init(frames: [], height: 0))
    }

    // MARK: - Measurements

    private func metrics(_ size: CGFloat, width: CGFloat,
                         script: InterlinearChapter.Script = .hebrew,
                         textScale: CGFloat = 1) -> InterlinearMetrics {
        InterlinearMetrics(
            style: .init(fontName: AppConstants.defaultFontName, fontSize: size,
                         lineSpacingMultiple: 1.4),
            script: script, availableWidth: width, textScale: textScale
        )
    }

    private func word(_ original: String, transliteration: String = "", gloss: String = "",
                      parsing: String? = nil) -> InterlinearWord {
        InterlinearWord(
            id: 0, verse: 1, original: original, transliteration: transliteration, gloss: gloss,
            strongs: [], parsing: parsing.map { InterlinearParsing(abbreviation: $0, description: "") }
        )
    }

    /// The column is the page's width until its lines would be too long to follow.
    func testTheColumnStopsGrowingWithThePage() {
        for width in [320, 343, 370, 595, 720] as [CGFloat] {
            XCTAssertEqual(metrics(20, width: width).columnWidth, width)
        }
        XCTAssertEqual(metrics(20, width: 794).columnWidth, 720)
        XCTAssertEqual(metrics(20, width: 1326).columnWidth, 720)
        // It grows with the font. At the smallest it does not shrink with it all
        // the way: the words under the KJV line stop shrinking sooner.
        XCTAssertEqual(metrics(36, width: 1326).columnWidth, 1296)
        XCTAssertEqual(metrics(10, width: 1326).columnWidth, 540)
        // A page measured before it has a width asks for no negative one.
        XCTAssertEqual(metrics(20, width: -32).columnWidth, 1)
    }

    /// The smallest sizes stay legible at the slider's minimum, and everything
    /// grows with the font, the spaces included.
    func testSizesFollowTheFontDownToAFloor() {
        let small = metrics(10, width: 370)
        XCTAssertEqual([small.originalSize, small.transliterationSize, small.glossSize,
                        small.parsingSize], [22, 11, 11, 10])
        XCTAssertEqual(metrics(10, width: 370, script: .greek).originalSize, 19)
        let large = metrics(36, width: 370)
        XCTAssertEqual(large.originalSize, 52.2, accuracy: 0.01)
        XCTAssertEqual(large.glossSize, 25.2, accuracy: 0.01)
        XCTAssertGreaterThan(large.cellGap, small.cellGap)

        // The system's text size enlarges the page as a larger font would.
        XCTAssertEqual(metrics(20, width: 370, textScale: 1.8), metrics(36, width: 370))

        // A wide page sets its words, lines and verses further apart.
        let phone = metrics(20, width: 370), page = metrics(20, width: 794)
        XCTAssertEqual(phone.glossSize, page.glossSize)
        for gap in [\InterlinearMetrics.cellGap, \.lineGap, \.gapAfterVerse, \.maximumCellWidth] {
            XCTAssertGreaterThan(page[keyPath: gap], phone[keyPath: gap])
        }
        // A verse is nearer its own words than the next verse, at every size.
        for size in [10, 18, 20, 36] as [CGFloat] {
            for width in [320, 370, 794, 1326] as [CGFloat] {
                let page = metrics(size, width: width)
                XCTAssertGreaterThan(page.gapAfterVerse, 2 * page.gapAboveWords + size * 0.35)
                XCTAssertGreaterThan(page.gapAfterVerse, page.lineGap)
            }
        }
    }

    /// The Bible's longest Greek word at the largest size is wider than a phone's
    /// page. It is drawn smaller, not broken in two.
    func testAWordWiderThanThePageIsDrawnToFitIt() {
        let longest = "προκεχειροτονημένοις"
        let phone = metrics(36, width: 370, script: .greek)
        let font = phone.originalFont
        let fitted = phone.font(for: longest, from: font)
        XCTAssertLessThan(fitted.pointSize, font.pointSize)
        XCTAssertLessThanOrEqual(
            (longest as NSString).size(withAttributes: [.font: fitted]).width, 370
        )
        XCTAssertEqual(phone.font(for: "λόγος", from: font), font)
        let wide = metrics(36, width: 794, script: .greek)
        XCTAssertEqual(wide.font(for: longest, from: font), font)
    }

    private func layout(_ words: [InterlinearWord], _ page: InterlinearMetrics,
                        showsParsing: Bool = false,
                        showsRedLetters: Bool = false) -> InterlinearVerseLayout {
        InterlinearVerseLayout(words: words, metrics: page, showsParsing: showsParsing,
                               showsRedLetters: showsRedLetters)
    }

    /// The size a verse of these words takes, drawn by the view itself. With no
    /// width it is the size the words ask for.
    @MainActor
    private func drawnSize(_ words: [InterlinearWord], script: InterlinearChapter.Script = .hebrew,
                           width: CGFloat?) -> CGSize {
        let view = InterlinearWordsView(
            layout: layout(words, metrics(20, width: width ?? 370, script: script)),
            pane: ReaderPaneModel(mode: .bible)
        )
        guard let width else {
            return UIHostingController(rootView: view.fixedSize())
                .sizeThatFits(in: CGSize(width: 10_000, height: 10_000))
        }
        return UIHostingController(rootView: view)
            .sizeThatFits(in: CGSize(width: width, height: 10_000))
    }

    /// A word is never broken in two: a cell is widened for one that is longer
    /// than cells usually are, and a gloss of several wraps between them. By
    /// height, which is what a broken word costs.
    @MainActor
    func testALongWordIsDrawnOnOneLine() {
        let height = { (word: InterlinearWord) in self.drawnSize([word], width: 370).height }
        let short = height(word("אֵת", gloss: "a"))
        XCTAssertGreaterThan(short, 0)
        XCTAssertGreaterThan(
            metrics(20, width: 370).unbreakableWidth(of: word("אֵת", gloss: "straightforwardness")),
            metrics(20, width: 370).maximumCellWidth,
            "The word fits an ordinary cell, so nothing here is tested."
        )
        XCTAssertEqual(height(word("אֵת", gloss: "straightforwardness")), short, accuracy: 0.5)
        XCTAssertEqual(height(word("אֵת", transliteration: "mahershalalchashbaz", gloss: "a")),
                       height(word("אֵת", transliteration: "et", gloss: "a")), accuracy: 0.5)
        XCTAssertGreaterThan(height(word("אֵת", gloss: "and he will be straightforward with them")),
                             short + 10, "A gloss of several words did not wrap.")
    }

    /// Asked how wide they would like to be, a verse's words answer with a width,
    /// in the script that starts from the right edge as well.
    @MainActor
    func testTheWordsHaveAnIdealWidthInEitherScript() {
        let words = (0..<3).map { index in
            InterlinearWord(id: index, verse: 1, original: "אֵת", transliteration: "et",
                            gloss: "word", strongs: [], parsing: nil)
        }
        let hebrew = drawnSize(words, width: nil)
        let greek = drawnSize(words, script: .greek, width: nil)
        for size in [hebrew, greek] {
            XCTAssertGreaterThan(size.width, 60)
            XCTAssertLessThan(size.width, 1000)
        }
    }

    /// What a cell is widened to: the longest piece of its lines that has no
    /// place to break.
    func testTheWidthOfTheLongestPieceThatCannotBreak() {
        let page = metrics(20, width: 370)
        let width = { (gloss: String) in page.unbreakableWidth(of: self.word("אֵת", gloss: gloss)) }
        XCTAssertEqual(width("and he will be unrighteousnesses"), width("unrighteousnesses"))
        XCTAssertGreaterThan(width("unrighteousnesses"), width("and he will be"))
        XCTAssertGreaterThan(
            page.unbreakableWidth(of: word("אֵת", transliteration: "mahershalalchashbaz", gloss: "a")),
            page.unbreakableWidth(of: word("אֵת", gloss: "a"))
        )
    }

    // MARK: - A cell's text

    private func lines(_ word: InterlinearWord, showsParsing: Bool = false) -> [String] {
        InterlinearText.lines(of: word, showsParsing: showsParsing, isRed: false)
            .map { $0.pieces.map(\.text).joined() }
    }

    /// Every piece of a cell's text and what it is.
    private func inks(_ word: InterlinearWord, showsParsing: Bool = false,
                      isRed: Bool = false) -> [String: InterlinearInk] {
        InterlinearText.lines(of: word, showsParsing: showsParsing, isRed: isRed)
            .flatMap(\.pieces)
            .reduce(into: [:]) { $0[$1.text.trimmingCharacters(in: .whitespaces)] = $1.ink }
    }

    func testACellsLinesAndTheParsingOnlyWhenAsked() {
        let full = word("בָּרָ֣א", transliteration: "bara", gloss: "he created", parsing: "V-Qal-Perf-3ms")
        XCTAssertEqual(lines(full), ["בָּרָ֣א", "bara", "he created"])
        XCTAssertEqual(lines(full, showsParsing: true),
                       ["בָּרָ֣א", "bara", "he created", "V-Qal-Perf-3ms"])
        // A field with nothing in it takes no line.
        XCTAssertEqual(lines(word("בָּרָ֣א", gloss: "he created"), showsParsing: true),
                       ["בָּרָ֣א", "he created"])
        XCTAssertEqual(lines(word("בָּרָ֣א")), ["בָּרָ֣א"])
    }

    /// `<x>` is in the original and not translated: no brackets, and set back.
    /// `[x]` is the translator's own word and stays as it is.
    func testUntranslatedWordsLoseTheirBracketsAndAreSetBack() {
        func pieces(_ gloss: String) -> [String] {
            InterlinearText.glossPieces(gloss).map { ($0.isUntranslated ? "-" : "+") + $0.text }
        }
        XCTAssertEqual(pieces("he created"), ["+he created"])
        XCTAssertEqual(pieces("<obj.>"), ["-obj."])
        XCTAssertEqual(pieces("<it> was"), ["-it", "+ was"])
        XCTAssertEqual(pieces("and <obj.> [the] sea <the>"), ["+and ", "-obj.", "+ [the] sea ", "-the"])
        XCTAssertEqual(pieces(""), [])
        // A bracket with no partner is text.
        XCTAssertEqual(pieces("a < b"), ["+a < b"])
        XCTAssertEqual(pieces("a > b"), ["+a > b"])

        XCTAssertEqual(inks(word("אֵ֥ת", gloss: "and <obj.>")),
                       ["אֵ֥ת": .word, "and": .word, "obj.": .faint])
    }

    /// Red letters are the English's: the gloss is in the KJV line's red, an
    /// untranslated word in it in a fainter one, and no other line of the cell is.
    @MainActor
    func testRedLettersColourTheGlossAlone() {
        let god = word("θεοῦ", transliteration: "theou", gloss: "<the> of God", parsing: "N-GSM")
        XCTAssertEqual(inks(god, showsParsing: true, isRed: true), [
            "θεοῦ": .word, "theou": .faint, "the": .faintChrist, "of God": .christ,
            "N-GSM": .faint,
        ])
        XCTAssertEqual(inks(god, showsParsing: true), [
            "θεοῦ": .word, "theou": .faint, "the": .faint, "of God": .word, "N-GSM": .faint,
        ])
        // The colours of the KJV line.
        XCTAssertEqual(InterlinearInk.christ.colour, .wordOfChrist)
        XCTAssertEqual(InterlinearInk.word.colour, .label)
        XCTAssertEqual(InterlinearInk.faint.colour, .secondaryLabel)

        // A word is one of Christ's or not, and the row shows it or does not.
        var christs = god
        christs.isWordOfChrist = true
        let page = metrics(20, width: 370, script: .greek)
        for (word, shows, isRed) in [(christs, true, true), (christs, false, false),
                                     (god, true, false)] {
            XCTAssertEqual(try redShare(of: layout([word], page, showsRedLetters: shows)) > 0,
                           isRed)
        }
    }

    /// The view of `layout` as it is drawn in light mode, at two pixels to a point.
    @MainActor
    private func picture(of layout: InterlinearVerseLayout, marked: Set<Int> = [],
                         flashed: Int? = nil) throws -> CGImage {
        let view = InterlinearWordsUIView()
        view.overrideUserInterfaceStyle = .light
        view.traitOverrides.displayScale = 2
        view.show(layout, marked: marked, flashed: flashed)
        view.frame = CGRect(origin: .zero, size: layout.measured(width: 370).size)
        view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.preferredRange = .standard
        return try XCTUnwrap(UIGraphicsImageRenderer(size: view.bounds.size, format: format).image {
            UIColor.white.setFill()
            $0.fill(view.bounds)
            view.layer.sublayers?.forEach { $0.displayIfNeeded() }
            view.layer.render(in: $0.cgContext)
        }.cgImage)
    }

    /// How much of a picture, or of `area` of it in points, `isColour` is true of.
    private func share(of picture: CGImage, in area: CGRect? = nil,
                       _ isColour: (_ red: Int, _ green: Int, _ blue: Int) -> Bool) throws -> Double {
        let scaled = area.map { $0.applying(CGAffineTransform(scaleX: 2, y: 2)).integral }
        let part = try XCTUnwrap(scaled.map { picture.cropping(to: $0) } ?? picture)
        var pixels = [UInt8](repeating: 0, count: part.width * part.height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: part.width, height: part.height, bitsPerComponent: 8,
            bytesPerRow: part.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
        let found = stride(from: 0, to: pixels.count, by: 4).count {
            isColour(Int(pixels[$0]), Int(pixels[$0 + 1]), Int(pixels[$0 + 2]))
        }
        return Double(found) / Double(part.width * part.height)
    }

    @MainActor
    private func redShare(of layout: InterlinearVerseLayout) throws -> Double {
        try share(of: try picture(of: layout)) { $0 > $1 + 80 && $0 > $2 + 80 }
    }

    /// A search's mark is the KJV line's, black on yellow, on the original word
    /// alone: the gloss is not what was searched for. A flash goes over it.
    @MainActor
    func testASearchMarksTheOriginalWordOfACell() throws {
        let words = (0..<2).map {
            InterlinearWord(id: $0, verse: 1, original: "אֱלֹהִ֑ים", transliteration: "elohim",
                            gloss: "God", strongs: [], parsing: nil)
        }
        let layout = layout(words, metrics(20, width: 370))
        let measured = layout.measured(width: 370)
        let line = try XCTUnwrap(measured.cells[1].lines.first)
        func yellow(_ picture: CGImage, _ word: Int, below: Bool) throws -> Double {
            let frame = measured.frames[word]
            let area = below
                ? CGRect(x: frame.minX, y: frame.minY + line.bottom + 1,
                         width: frame.width, height: frame.height - line.bottom - 1)
                : CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: line.bottom)
            return try share(of: picture, in: area) { $0 > 200 && $1 > 150 && $2 < 100 }
        }
        let marked = try picture(of: layout, marked: [1])
        XCTAssertGreaterThan(try yellow(marked, 1, below: false), 0.5)
        XCTAssertEqual(try yellow(marked, 1, below: true), 0)
        XCTAssertEqual(try yellow(marked, 0, below: false), 0)
        XCTAssertEqual(try yellow(try picture(of: layout), 1, below: false), 0)

        let flashed = try picture(of: layout, marked: [1], flashed: 1)
        XCTAssertEqual(try yellow(flashed, 1, below: false), 0, "The mark hides the flash.")
        XCTAssertGreaterThan(try share(of: flashed, in: measured.frames[1]) { $2 > $0 + 60 }, 0.5)
        XCTAssertEqual(try share(of: flashed, in: measured.frames[0]) { $2 > $0 + 60 }, 0)
    }

    /// Every word is drawn, inside its own cell, in both scripts.
    @MainActor
    func testEveryWordOfAVerseIsDrawnInItsCell() throws {
        for ref in ["Genesis 1", "John 3", "Daniel 2"] {
            let chapter = try XCTUnwrap(PSInterlinearStore.shared?.chapter(module: "KJV", ref: ref))
            let words = try XCTUnwrap(chapter.words[5])
            let layout = layout(words, metrics(20, width: 370, script: chapter.script),
                                showsParsing: true)
            let frames = layout.measured(width: 370).frames
            let drawn = try picture(of: layout)
            for (word, frame) in zip(words, frames) {
                XCTAssertGreaterThan(try share(of: drawn, in: frame) { $0 + $1 + $2 < 300 }, 0.01,
                                     "\(ref): \(word.original) is not drawn.")
            }
            // Side by side, and under one another.
            for (index, frame) in frames.enumerated() {
                XCTAssertTrue(CGRect(x: 0, y: 0, width: 370, height: 10_000).contains(frame), ref)
                XCTAssertFalse(frames.dropFirst(index + 1).contains { $0.intersects(frame) }, ref)
            }
        }
    }

    /// A page measures its verses in the background, and a row that asks first gets the
    /// same answer.
    func testAPagePreparedAheadIsThePageARowMeasures() async throws {
        let chapter = try XCTUnwrap(PSInterlinearStore.shared?.chapter(module: "KJV", ref: "Psalms 3"))
        let key = InterlinearPage.Key(
            chapter: chapter.name, metrics: metrics(20, width: 370), showsParsing: true,
            showsRedLetters: true
        )
        let prepared = InterlinearPage(chapter, key: key), other = InterlinearPage(chapter, key: key)
        XCTAssertEqual(prepared.verses.keys.sorted(), Array(0...8))
        await Task.detached { prepared.prepare(from: 4) }.value
        for (verse, layout) in other.verses {
            let measured = layout.measured(width: 370)
            XCTAssertEqual(prepared.verses[verse]?.measured(width: 370).frames, measured.frames)
            XCTAssertEqual(measured.cells.count, chapter.words[verse]?.count)
        }
    }

    /// A tap is answered by the word it is on or just beside, and by none between lines.
    func testATapFindsTheWordItIsOn() {
        let words = (0..<3).map { index in
            InterlinearWord(id: 40 + index, verse: 2, original: "אֵת", transliteration: "et",
                            gloss: "word", strongs: [], parsing: nil)
        }
        let layout = layout(words, metrics(20, width: 370))
        for (word, frame) in zip(words, layout.measured(width: 370).frames) {
            let margin = layout.metrics.flashMargin
            XCTAssertEqual(layout.word(at: CGPoint(x: frame.midX, y: frame.midY), width: 370), word)
            XCTAssertEqual(layout.word(at: CGPoint(x: frame.minX - margin + 0.5, y: frame.midY),
                                       width: 370), word)
            XCTAssertNil(layout.word(at: CGPoint(x: frame.midX, y: frame.maxY + margin + 1),
                                     width: 370))
        }
        XCTAssertNil(layout.word(at: CGPoint(x: 5, y: 5), width: 370), "The line's blank end.")
    }

    /// What VoiceOver and the UI tests find: a button a word, in reading order.
    @MainActor
    func testEveryWordIsAButtonForVoiceOver() throws {
        let chapter = try XCTUnwrap(PSInterlinearStore.shared?.chapter(module: "KJV", ref: "Genesis 1"))
        let words = try XCTUnwrap(chapter.words[2])
        var opened: [InterlinearWord] = []
        for showsParsing in [true, false] {
            let view = InterlinearWordsUIView()
            view.open = { opened.append($0) }
            view.show(layout(words, metrics(20, width: 370), showsParsing: showsParsing),
                      marked: [], flashed: nil)
            view.frame = CGRect(x: 0, y: 0, width: 370, height: 800)
            view.layoutIfNeeded()
            let elements = try XCTUnwrap(view.accessibilityElements as? [UIAccessibilityElement])
            XCTAssertEqual(elements.map(\.accessibilityIdentifier),
                           words.indices.map { "interlinear.word.2.\($0)" })
            XCTAssertTrue(elements.allSatisfy { $0.accessibilityTraits == .button })
            XCTAssertEqual(elements.map(\.accessibilityValue),
                           words.map { showsParsing ? $0.parsing?.description : nil })
            XCTAssertEqual(elements.map(\.accessibilityFrameInContainerSpace),
                           layout(words, metrics(20, width: 370), showsParsing: showsParsing)
                               .measured(width: 370).frames)
            let label = try XCTUnwrap(elements.first?.accessibilityAttributedLabel)
            XCTAssertEqual(label.string, "\(words[0].gloss), \(words[0].original)")
            // The word in its own language's voice, and the gloss in the reader's.
            let at = label.length - 1
            XCTAssertEqual(label.attribute(.accessibilitySpeechLanguage, at: at, effectiveRange: nil)
                as? String, "he-IL")
            XCTAssertNil(label.attribute(.accessibilitySpeechLanguage, at: 0, effectiveRange: nil))
        }
        let view = InterlinearWordsUIView()
        view.open = { opened.append($0) }
        view.show(layout(words, metrics(20, width: 370)), marked: [], flashed: nil)
        view.frame = CGRect(x: 0, y: 0, width: 370, height: 800)
        view.layoutIfNeeded()
        XCTAssertTrue(try XCTUnwrap(view.accessibilityElements?[3] as? UIAccessibilityElement)
            .accessibilityActivate())
        XCTAssertEqual(opened, [words[3]])
    }

    /// A flash reaches a little outside its cell, and never to the next one.
    func testTwoNeighboursFlashesStandApart() {
        for size in [10, 20, 36] as [CGFloat] {
            for width in [320, 370, 794] as [CGFloat] {
                let page = metrics(size, width: width)
                XCTAssertGreaterThan(page.flashMargin, 0)
                XCTAssertLessThan(2 * page.flashMargin, page.cellGap)
                XCTAssertLessThan(2 * page.flashMargin, page.lineGap)
            }
        }
    }

    // MARK: - Copying

    private func copied(_ ref: String, _ verse: Int) throws -> String {
        let chapter = try XCTUnwrap(PSInterlinearStore.shared?.chapter(module: "KJV", ref: ref))
        return InterlinearText.copied(try XCTUnwrap(chapter.words[verse]),
                                      reference: "\(ref):\(verse)")
    }

    func testACopiedVerseIsItsWordsAndThenItsReference() throws {
        XCTAssertEqual(
            try copied("Genesis 1", 1),
            "בְּרֵאשִׁ֖ית בָּרָ֣א אֱלֹהִ֑ים אֵ֥ת הַשָּׁמַ֖יִם וְאֵ֥ת הָאָֽרֶץ׃\nGenesis 1:1"
        )
        // A maqaf joins a word to the next one, and takes no space after it.
        XCTAssertEqual(
            try copied("Genesis 1", 4),
            "וַיַּ֧רְא אֱלֹהִ֛ים אֶת־הָא֖וֹר כִּי־ט֑וֹב וַיַּבְדֵּ֣ל אֱלֹהִ֔ים בֵּ֥ין הָא֖וֹר וּבֵ֥ין הַחֹֽשֶׁךְ׃\nGenesis 1:4"
        )
        XCTAssertEqual(try copied("John 11", 35), "ἐδάκρυσεν ὁ Ἰησοῦς.\nJohn 11:35")
        // Aramaic, in the same script.
        let aramaic = try copied("Daniel 2", 5)
        XCTAssertTrue(aramaic.hasPrefix("עָנֵ֤ה מַלְכָּא֙ וְאָמַ֣ר לְכַשְׂדָּאֵ֔י "), aramaic)
        XCTAssertTrue(aramaic.hasSuffix(" יִתְּשָׂמֽוּן׃\nDaniel 2:5"), aramaic)
    }

    // MARK: - VoiceOver

    /// VoiceOver reads the gloss without its brackets, which it would name.
    func testVoiceOverIsGivenNoBracketsAndANameForEachGroup() {
        let gloss = { InterlinearText.spokenGloss($0) }
        XCTAssertEqual(gloss("and <obj.>"), "and obj.")
        XCTAssertEqual(gloss("[it was] good"), "it was good")
        XCTAssertEqual(gloss(""), "")

        XCTAssertEqual(InterlinearText.containerLabel(script: .hebrew, verse: 3),
                       "Hebrew words, verse 3")
        XCTAssertEqual(InterlinearText.containerLabel(script: .greek, verse: 16),
                       "Greek words, verse 16")
        XCTAssertEqual(InterlinearText.containerLabel(script: .hebrew, verse: 0),
                       "Hebrew words, title")
    }
}
