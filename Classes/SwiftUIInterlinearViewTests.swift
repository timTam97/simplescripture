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
                         rightToLeft: Bool) -> InterlinearFlowLayout.Arrangement {
        InterlinearFlowLayout.arrange(sizes, width: width, cellGap: 10, lineGap: 20,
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

    /// The size a verse of these words takes, drawn by the view itself. With no
    /// width it is the size the words ask for.
    @MainActor
    private func drawnSize(_ words: [InterlinearWord], script: InterlinearChapter.Script = .hebrew,
                           width: CGFloat?) -> CGSize {
        let view = InterlinearWordsView(
            words: words, metrics: metrics(20, width: width ?? 370, script: script),
            showsParsing: false, showsRedLetters: false,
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
        let page = metrics(20, width: 370)
        let text = InterlinearText.cell(for: word, metrics: page, originalFont: page.originalFont,
                                        showsParsing: showsParsing)
        return String(text.characters).components(separatedBy: "\n")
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

        let page = metrics(20, width: 370)
        let cell = InterlinearText.cell(for: word("אֵ֥ת", gloss: "and <obj.>"), metrics: page,
                                        originalFont: page.originalFont, showsParsing: false)
        let colours = cell.runs.map { (String(cell[$0.range].characters), $0.foregroundColor) }
        XCTAssertTrue(colours.contains { $0.0 == "and " && $0.1 == .primary })
        XCTAssertTrue(colours.contains { $0.0 == "obj." && $0.1 == .secondary })
    }

    /// Red letters are the English's: the gloss is in the KJV line's red, an
    /// untranslated word in it in a fainter one, and no other line of the cell is.
    func testRedLettersColourTheGlossAlone() {
        let page = metrics(20, width: 370)
        let god = word("θεοῦ", transliteration: "theou", gloss: "<the> of God", parsing: "N-GSM")
        let colours = { (isRed: Bool) in
            let cell = InterlinearText.cell(for: god, metrics: page, originalFont: page.originalFont,
                                            showsParsing: true, isRed: isRed)
            return cell.runs.reduce(into: [String: Color]()) { colours, run in
                let text = String(cell[run.range].characters)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { colours[text] = run.foregroundColor }
            }
        }
        XCTAssertEqual(colours(true), [
            "θεοῦ": .primary, "theou": .secondary, "the": .wordOfChrist.opacity(0.7),
            "of God": .wordOfChrist, "N-GSM": .secondary,
        ])
        XCTAssertEqual(colours(false), [
            "θεοῦ": .primary, "theou": .secondary, "the": .secondary,
            "of God": .primary, "N-GSM": .secondary,
        ])
    }

    /// A search's mark is the KJV line's, black on yellow, on the original word
    /// alone: the gloss is not what was searched for.
    func testASearchMarksTheOriginalWordOfACell() {
        let page = metrics(20, width: 370)
        let god = word("אֱלֹהִ֑ים", transliteration: "elohim", gloss: "God")
        let cell = { (isMarked: Bool) in
            InterlinearText.cell(for: god, metrics: page, originalFont: page.originalFont,
                                 showsParsing: false, isMarked: isMarked)
        }
        let marked = cell(true)
        let jacketed = marked.runs.filter { $0.backgroundColor == .yellow }
        XCTAssertEqual(jacketed.map { String(marked[$0.range].characters) }, ["אֱלֹהִ֑ים"])
        XCTAssertEqual(jacketed.map(\.foregroundColor), [.black])
        XCTAssertTrue(cell(false).runs.allSatisfy { $0.backgroundColor == nil })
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
        let gloss = { InterlinearText.spokenGloss(of: self.word("אֵ֥ת", gloss: $0)) }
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
