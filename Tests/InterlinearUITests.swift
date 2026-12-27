import XCTest
import UIKit

/// The interlinear reading mode: the original words under each verse, the popup
/// a word opens, and what the reader already did with those words on the page.
///
/// **Runs on an iPad as well as an iPhone.** An iPad has no `app.tabBars`, so a
/// tab is taken through `selectTab(_:)`, and its reference picker is a popover of
/// tiles, so a place is reached by a `sword://` link (`open(_:verse:)`).
///
/// The mode is a launch argument except where it is what the test changes: an
/// argument writes nothing, so nothing is left on for the class after this one.
final class InterlinearUITests: SimpleScriptureUITestCase {
    override var launchesOnSavedInterlinear: Bool { true }

    /// The Interlinear row shows every verse's original words, each with its
    /// gloss, and rests Verse Per Line, which has no say while they are shown.
    /// Its saved value is left alone: turned off again, the page is as it was.
    @MainActor
    func testTheMenuRowShowsTheWordsAndRestsVersePerLine() throws {
        open("Genesis 1", verse: 1)
        let found = word(1, 0).exists
        addTeardownBlock { @MainActor in
            if self.word(1, 0).exists != found { self.tapInTheMenu("Interlinear") }
        }
        if found { tapInTheMenu("Interlinear") }
        XCTAssertTrue(word(1, 0).waitForNonExistence(timeout: 5))
        XCTAssertTrue(isEnabledInTheMenu("Verse Per Line"))
        let numbers = try verseNumbersInTheReader()
        XCTAssertGreaterThan(numbers.count, 2)

        tapInTheMenu("Interlinear")
        XCTAssertTrue(word(1, 0).waitForExistence(timeout: 5),
                      "Turning Interlinear on showed no original words.")
        XCTAssertTrue(app.otherElements["Hebrew words, verse 1"].exists,
                      "Verse 1's words are not a group VoiceOver can name.")
        XCTAssertTrue(word(1, 2).label.hasPrefix("God, "),
                      "The third word reads \"\(word(1, 2).label)\".")
        XCTAssertFalse(word(1, 3).label.contains("<"),
                       "A gloss reads its brackets out: \"\(word(1, 3).label)\".")
        // Hebrew runs from the right, under the verse it belongs to.
        XCTAssertLessThan(word(1, 1).frame.midX, word(1, 0).frame.midX)
        XCTAssertEqual(word(1, 1).frame.minY, word(1, 0).frame.minY, accuracy: 1)
        XCTAssertGreaterThan(word(1, 0).frame.midY, verseText(1).frame.maxY)
        XCTAssertFalse(isEnabledInTheMenu("Verse Per Line"),
                       "Verse Per Line can be changed while it does nothing.")

        tapInTheMenu("Interlinear")
        XCTAssertTrue(word(1, 0).waitForNonExistence(timeout: 5),
                      "Turning Interlinear off left the words on the page.")
        XCTAssertTrue(isEnabledInTheMenu("Verse Per Line"))
        let after = try verseNumbersInTheReader()
        // How many rows stand ready below the screen is the lazy stack's affair.
        XCTAssertGreaterThan(after.count, 2, "The page did not come back.")
        for (number, before) in zip(after, numbers) {
            XCTAssertEqual(number.verse, before.verse)
            XCTAssertEqual(number.frame.minY, before.frame.minY, accuracy: 1,
                           "Verse Per Line did not come back as it was.")
        }
    }

    /// Turned off and on, the row keeps the reader on the verse at the top: in
    /// the middle of a chapter, and at its first verse after a link that opened
    /// there from the middle.
    ///
    /// The two layouts' rows are of other heights, so each change is a landing
    /// of its own, on the verse the one before it saved. The link's landing used
    /// to save the verse it had left (`settleLandingAfterReports`), and the first
    /// change after it went back there.
    @MainActor
    func testTheMenuRowKeepsTheVerseBeingRead() throws {
        open("Genesis 1", verse: 16)
        _ = try verseAtTheTopOfTheReader()
        let found = word(16, 0).exists
        addTeardownBlock { @MainActor in
            self.open("Genesis 1", verse: 1)
            if self.word(1, 0).waitForExistence(timeout: 2) != found {
                self.tapInTheMenu("Interlinear")
            }
        }
        if !found { tapInTheMenu("Interlinear") }

        for verse in [16, 1] {
            open("Genesis 1", verse: verse)
            XCTAssertEqual(try verseAtTheTopOfTheReader()?.verse, verse)
            for change in ["off", "on"] {
                tapInTheMenu("Interlinear")
                XCTAssertEqual(try verseAtTheTopOfTheReader()?.verse, verse,
                               "Turning Interlinear \(change) moved the reader.")
            }
        }
    }

    /// A tapped word opens the study popup on the word as it stands in the
    /// verse, with its Strong's entry under it. The word leaves while another
    /// entry is read and comes back with the entry it belongs to.
    @MainActor
    func testATappedWordOpensItsPopup() throws {
        relaunchWithTheWordsShown(at: "Genesis 1", verse: 1)
        // "God", elohim, H0430.
        tapWord(1, 2)

        let header = app.descendants(matching: .any)["study.word"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 10),
                      "Tapping an original word did not open its popup.")
        for part in ["Genesis 1:1", "God", "Noun, masculine plural absolute"] {
            XCTAssertTrue(header.label.contains(part),
                          "The word's header leaves out \"\(part)\": \(header.label)")
        }
        let title = app.staticTexts["study.entry-title"]
        XCTAssertTrue(title.exists, "The word's entry is not under it.")
        XCTAssertTrue(title.label.contains("H430"), title.label)
        XCTAssertGreaterThan(title.frame.minY, header.frame.maxY)
        XCTAssertTrue(app.buttons["study.find-all"].exists)

        // H430's entry names H433.
        let crossLink = app.links["pslink://lexicon/StrongsRealHebrew?key=00433"]
        XCTAssertTrue(crossLink.waitForExistence(timeout: 5),
                      "H430's entry lost its cross-link to H433.")
        crossLink.tap()
        let back = app.buttons["Back"]
        XCTAssertTrue(back.waitForExistence(timeout: 10),
                      "The cross-link in a word's entry did nothing.")
        XCTAssertFalse(header.exists,
                       "The word is still shown over an entry that is not its own.")
        back.tap()
        XCTAssertTrue(header.waitForExistence(timeout: 5),
                      "Back did not return to the word.")
        XCTAssertTrue(title.label.contains("H430"), title.label)
    }

    /// With text of the verse above them selected, a tap on an original word puts
    /// the selection away and opens nothing (`ReaderTextSelection`).
    @MainActor
    func testATapOnAWordWithTextSelectedOpensNothing() throws {
        relaunchWithTheWordsShown(at: "Genesis 1", verse: 1)
        XCTAssertTrue(word(1, 2).waitForExistence(timeout: 10))
        verseText(1).coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.25))
            .press(forDuration: 1)
        let copy = app.menuItems["Copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "The long press selected nothing.")
        // Copy leaves the selection and takes away the menu, which covers the words.
        copy.tap()
        XCTAssertTrue(copy.waitForNonExistence(timeout: 5))

        let popup = app.descendants(matching: .any)["study.word"].firstMatch
        tapWord(1, 2)
        XCTAssertFalse(popup.waitForExistence(timeout: 2),
                       "The tap that put the selection away opened a word.")
        tapWord(1, 2)
        XCTAssertTrue(popup.waitForExistence(timeout: 10),
                      "The word was dead once the selection was gone.")
    }

    /// A word with no Strong's number has a popup too, of the word alone:
    /// Genesis 1:28's "to them".
    @MainActor
    func testAWordWithNoNumberOpensAPopupOfItsOwn() throws {
        relaunchWithTheWordsShown(at: "Genesis 1", verse: 28)
        XCTAssertEqual(try verseAtTheTopOfTheReader()?.verse, 28)
        XCTAssertTrue(word(28, 4).label.hasPrefix("to them, "), word(28, 4).label)
        tapWord(28, 4)

        let header = app.descendants(matching: .any)["study.word"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 10),
                      "Tapping a word with no number opened nothing.")
        XCTAssertTrue(header.label.contains("Genesis 1:28"), header.label)
        XCTAssertFalse(app.staticTexts["study.entry-title"].exists)
        XCTAssertFalse(app.buttons["study.find-all"].exists,
                       "There is no number to find all of.")
    }

    /// A word answers a tap and nothing else: a drag up that starts on one
    /// scrolls the chapter, and a sideways swipe that starts on one turns the
    /// page. The chevrons still page as well.
    @MainActor
    func testADragFromAWordScrollsAndASwipeFromOneTurnsThePage() throws {
        relaunchWithTheWordsShown()
        open("Genesis 1", verse: 1)
        XCTAssertTrue(word(2, 0).waitForExistence(timeout: 5))
        _ = try verseAtTheTopOfTheReader()

        let number = app.links["pslink://versemenu/2"]
        let before = number.frame.minY
        drag(from: word(2, 0), by: CGVector(dx: 0, dy: -200), velocity: .slow, holding: 0.5)
        XCTAssertLessThan(number.frame.minY, before - 120,
                          "A drag that starts on a word did not scroll the chapter.")
        assertNoPopup(after: "a drag")

        let reference = app.buttons["reading.reference-picker"]
        drag(from: word(2, 0), by: CGVector(dx: -240, dy: 0), velocity: .fast, holding: 0)
        XCTAssertTrue(reference.wait(for: \.label, toEqual: "Genesis 2", timeout: 5),
                      "A swipe that starts on a word did not turn the page.")
        assertNoPopup(after: "a swipe")
        XCTAssertEqual(try verseAtTheTopOfTheReader()?.verse, 1)
        XCTAssertTrue(word(1, 0).exists, "Genesis 2 came without its words.")

        app.buttons["reading.previous-chapter"].tap()
        XCTAssertTrue(reference.wait(for: \.label, toEqual: "Genesis 1", timeout: 5))
        XCTAssertEqual(try verseAtTheTopOfTheReader()?.verse, 1)
        XCTAssertTrue(word(1, 2).label.hasPrefix("God, "), word(1, 2).label)
    }

    /// A `sword://` link opens at its verse with the words shown, and a launch
    /// comes back to the verse it was left at.
    ///
    /// The rows run from about 200 pt to over 700, and the lazy stack only
    /// estimates the ones it has not laid out, so an offset is no place to come
    /// back to (`ReaderPaneModel.apply`). Greek, so the script changes with the
    /// link.
    @MainActor
    func testALinkAndARelaunchLandOnTheirVerse() throws {
        relaunchWithTheWordsShown()
        open("Genesis 1", verse: 20)
        XCTAssertEqual(try verseAtTheTopOfTheReader()?.verse, 20)

        open("John 3", verse: 16)
        XCTAssertEqual(try verseAtTheTopOfTheReader()?.verse, 16)
        XCTAssertTrue(app.otherElements["Greek words, verse 16"].exists)
        XCTAssertTrue(word(16, 4).label.hasPrefix("God, "), word(16, 4).label)
        // Greek runs from the left.
        XCTAssertGreaterThan(word(16, 1).frame.midX, word(16, 0).frame.midX)
        let landed = try XCTUnwrap(verseAtTheTopOfTheReader())

        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["reading.reference-picker"].waitForExistence(timeout: 20))
        let restored = try XCTUnwrap(verseAtTheTopOfTheReader())
        XCTAssertEqual(restored.verse, 16, "The launch opened on another verse.")
        XCTAssertEqual(restored.origin.y, landed.origin.y, accuracy: 2)
        XCTAssertEqual(restored.origin.x, landed.origin.x, accuracy: 1,
                       "The launch opened off the page's gutter.")
    }

    /// A Psalm's title has its own words, between it and verse 1.
    @MainActor
    func testAPsalmsTitleHasItsWordsUnderIt() throws {
        relaunchWithTheWordsShown(at: "Psalms 3")
        let first = word(0, 0)
        XCTAssertTrue(first.waitForExistence(timeout: 10), "The title has no original words.")
        XCTAssertTrue(app.otherElements["Hebrew words, title"].exists)
        let title = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH 'A Psalm'")
        ).firstMatch
        XCTAssertTrue(title.exists)
        XCTAssertGreaterThanOrEqual(first.frame.minY, title.frame.maxY - 1)
        XCTAssertLessThanOrEqual(first.frame.maxY, verseText(1).frame.minY + 1)
        XCTAssertGreaterThan(word(1, 0).frame.minY, verseText(1).frame.minY)
    }

    /// Turning the device keeps the verse being read, there and back, and it is
    /// still there when the app has been left. Read by a finger's scroll, so it is
    /// the turn that lands on the verse and not a link's landing asked for again.
    @MainActor
    func testTurningTheDeviceKeepsTheVerseBeingRead() throws {
        addTeardownBlock { @MainActor in
            XCUIDevice.shared.orientation = .portrait
        }
        XCUIDevice.shared.orientation = .portrait
        // Rotation Lock is a saved setting, and a locked app does not turn.
        app.launchArguments += ["-rotationLockedPosition", "0"]
        relaunchWithTheWordsShown()
        open("Genesis 1", verse: 16)
        XCTAssertEqual(try verseAtTheTopOfTheReader()?.verse, 16)
        let reader = app.scrollViews.matching(identifier: "reading.chapter-content").firstMatch
        drag(from: reader, by: CGVector(dx: 0, dy: -260), velocity: .slow, holding: 0.5)
        let reading = try XCTUnwrap(verseAtTheTopOfTheReader())
        XCTAssertGreaterThan(reading.verse, 16, "The drag left the reader where the link put it.")

        // The verse at the top may have its number above the page, and then the
        // first number on it is the next one's.
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            turnTheDevice(to: orientation)
            let turned = try XCTUnwrap(verseAtTheTopOfTheReader())
            XCTAssertTrue((reading.verse - 1...reading.verse).contains(turned.verse),
                          "Verse \(reading.verse) was at the top; turned, \(turned.verse) is.")

            XCUIDevice.shared.press(.home)
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10)
                              || app.state == .runningBackgroundSuspended)
            app.activate()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
            turnTheDevice(to: orientation)
            let back = try XCTUnwrap(verseAtTheTopOfTheReader())
            XCTAssertEqual(back.verse, turned.verse, "Leaving the app moved the reader.")
            XCTAssertEqual(back.origin.y, turned.origin.y, accuracy: 2)
            XCTAssertEqual(back.origin.x, turned.origin.x, accuracy: 1)
        }
    }

    /// The Red Letter row colours the English under Christ's words, and neither
    /// the Greek above it nor the narrator's words in the same verse.
    @MainActor
    func testTheRedLetterRowColoursTheEnglishUnderChristsWords() throws {
        // `redShare` knows the red of light mode.
        let appearance = XCUIDevice.shared.appearance
        XCUIDevice.shared.appearance = .light
        addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = appearance }
        relaunchWithTheWordsShown()
        open("John 3", verse: 3)
        XCTAssertEqual(try verseAtTheTopOfTheReader()?.verse, 3)

        let answered = word(3, 0), verily = word(3, 6)
        XCTAssertTrue(answered.label.hasPrefix("Answered, "), answered.label)
        XCTAssertTrue(verily.label.hasPrefix("Amen, "), verily.label)
        let found = redShare(of: verily) > 0
        addTeardownBlock { @MainActor in
            if (self.redShare(of: verily) > 0) != found { self.tapInTheMenu("Red Letter") }
        }
        if found { tapInTheMenu("Red Letter") }
        XCTAssertEqual(redShare(of: verily), 0, "A gloss is red with Red Letter off.")

        tapInTheMenu("Red Letter")
        XCTAssertGreaterThan(redShare(of: verily), 0.005, "The gloss of Christ's word is not red.")
        XCTAssertEqual(redShare(of: verily, top: 0.6), 0, "The Greek is red.")
        XCTAssertEqual(redShare(of: answered), 0, "The narrator's word is red.")

        tapInTheMenu("Red Letter")
        XCTAssertEqual(redShare(of: verily), 0, "Red Letter went off and left a gloss red.")
    }

    /// A bookmark colours its verse's KJV line, not the words under it, and the
    /// colour is there again after paging away and back.
    @MainActor
    func testABookmarkColoursItsVerseWithTheWordsShown() throws {
        let folder = "UI Interlinear"
        relaunchWithTheWordsShown()
        selectTab("Library")
        deleteFoldersIfPresent(withPrefix: folder)
        addTeardownBlock { @MainActor in
            // Whatever the test left on screen.
            self.app.terminate()
            self.app.launch()
            self.selectTab("Library")
            self.deleteFoldersIfPresent(withPrefix: folder)
        }
        createFolder(named: folder, colour: "#FF0000")
        selectTab("Read")

        // Verse 1, which is where paging back lands.
        open("Genesis 1", verse: 1)
        _ = try verseAtTheTopOfTheReader()
        XCTAssertLessThan(redShare(of: verseText(1)), 0.02)
        app.links["pslink://versemenu/1"].tap()
        let add = app.buttons["Add Bookmark"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Copy Hebrew"].exists,
                      "The verse menu does not offer the verse's Hebrew.")
        add.tap()
        let destination = app.buttons["bookmark.folder"]
        XCTAssertTrue(destination.waitForExistence(timeout: 5))
        destination.tap()
        let choice = app.buttons[folder]
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        choice.tap()
        app.buttons["bookmark.save"].tap()
        XCTAssertTrue(app.buttons["bookmark.save"].waitForNonExistence(timeout: 5))

        func assertOnlyVerseOneIsColoured(_ when: String) throws {
            _ = try verseAtTheTopOfTheReader()
            XCTAssertGreaterThan(redShare(of: verseText(1)), 0.3,
                                 "Verse 1 is not in the bookmark's colour \(when).")
            XCTAssertLessThan(redShare(of: verseText(2)), 0.02, when)
            XCTAssertLessThan(redShare(of: word(1, 0)), 0.02,
                              "The bookmark coloured the original words \(when).")
        }
        try assertOnlyVerseOneIsColoured("once it is saved")

        let reference = app.buttons["reading.reference-picker"]
        app.buttons["reading.next-chapter"].tap()
        XCTAssertTrue(reference.wait(for: \.label, toEqual: "Genesis 2", timeout: 5))
        _ = try verseAtTheTopOfTheReader()
        XCTAssertLessThan(redShare(of: verseText(1)), 0.02)
        app.buttons["reading.previous-chapter"].tap()
        XCTAssertTrue(reference.wait(for: \.label, toEqual: "Genesis 1", timeout: 5))
        try assertOnlyVerseOneIsColoured("after paging away and back")
    }

    // MARK: - Helpers

    /// The cell of an original word, by its verse and its place in it from 0. A
    /// Psalm's title is verse 0.
    @MainActor
    private func word(_ verse: Int, _ index: Int) -> XCUIElement {
        app.buttons["interlinear.word.\(verse).\(index)"]
    }

    /// The KJV line of a verse.
    @MainActor
    private func verseText(_ verse: Int) -> XCUIElement {
        app.staticTexts.containing(
            .link, identifier: "pslink://versemenu/\(verse)"
        ).firstMatch
    }

    /// Taps a word on the word itself, above its gloss.
    @MainActor
    private func tapWord(_ verse: Int, _ index: Int) {
        let word = word(verse, index)
        XCTAssertTrue(word.waitForExistence(timeout: 10),
                      "There is no word \(index) under verse \(verse).")
        word.tap()
    }

    /// Relaunches with the original words shown and the KJV's own markers off, at
    /// 18 pt. With a place, that is where it opens, by launch argument: for a
    /// test that stays there, because the app's own writes to it are shadowed
    /// for the whole run.
    @MainActor
    private func relaunchWithTheWordsShown(at chapter: String? = nil, verse: Int = 1) {
        var arguments = app.launchArguments + ["-interlinearPreference_KJV", "YES"]
        if let chapter {
            arguments += [
                "-lastRef", chapter,
                "-bibleVersePosition", String(verse),
                // Any offset but 0, which asks for no scroll. The mode goes to
                // the verse.
                "-bibleScrollPosition", verse > 1 ? "100" : "0",
            ]
        }
        relaunchWithMarkersOff(arguments, versePerLine: true, headings: false)
    }

    /// Opens a verse by a `sword://` link and waits for its chapter.
    ///
    /// `XCUIApplication.open` launches the app again with the link, so this is a
    /// link parked at launch, from wherever the reader was left.
    @MainActor
    private func open(_ chapter: String, verse: Int) {
        var link = URLComponents()
        link.scheme = "sword"
        link.host = "Bible"
        link.path = "/\(chapter):\(verse)"
        app.open(link.url!)
        XCTAssertTrue(
            app.buttons["reading.reference-picker"]
                .wait(for: \.label, toEqual: chapter, timeout: 10),
            "\(link.url!) did not open \(chapter)."
        )
    }

    /// Selects a workspace by its tab, which is in the tab bar on an iPhone and
    /// in the row at the top on an iPad.
    @MainActor
    private func selectTab(_ label: String) {
        let inTheTabBar = app.tabBars.buttons[label]
        let tab = inTheTabBar.exists ? inTheTabBar : app.buttons[label].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "There is no \(label) tab.")
        tab.tap()
        XCTAssertTrue(tab.wait(for: \.isSelected, toEqual: true, timeout: 5),
                      "\(label) was not selected.")
    }

    /// Chooses a row of the reader's display menu.
    @MainActor
    private func tapInTheMenu(_ row: String) {
        openReadingOverflowMenu()
        let button = app.buttons[row]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "The menu has no \(row).")
        button.tap()
        XCTAssertTrue(button.waitForNonExistence(timeout: 5))
    }

    @MainActor
    private func isEnabledInTheMenu(_ row: String) -> Bool {
        openReadingOverflowMenu()
        let button = app.buttons[row]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "The menu has no \(row).")
        let isEnabled = button.isEnabled
        dismissMenu()
        XCTAssertTrue(button.waitForNonExistence(timeout: 5))
        return isEnabled
    }

    @MainActor
    private func drag(from element: XCUIElement, by offset: CGVector,
                      velocity: XCUIGestureVelocity, holding: TimeInterval) {
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(offset),
                    withVelocity: velocity, thenHoldForDuration: holding)
    }

    @MainActor
    private func assertNoPopup(after gesture: String) {
        XCTAssertFalse(app.descendants(matching: .any)["study.word"].exists,
                       "\(gesture) from a word opened its popup.")
    }

    /// How much of an element is pure red as drawn, from 0 to 1: of all of it, or
    /// of the part of its height from the top that `top` gives.
    @MainActor
    private func redShare(of element: XCUIElement, top: Double = 1) -> Double {
        guard let image = element.screenshot().image.cgImage else {
            XCTFail("There is no picture of \(element).")
            return 0
        }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let count = width * Int(Double(height) * top)
        let red = stride(from: 0, to: count * 4, by: 4).count {
            pixels[$0] > 200 && pixels[$0 + 1] < 80 && pixels[$0 + 2] < 80
        }
        return Double(red) / Double(count)
    }
}
