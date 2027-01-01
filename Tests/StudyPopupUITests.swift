import XCTest
import UIKit

/// Strong's links in the chapter, and the lexicon entries they open.
final class StudyPopupUITests: SimpleScriptureUITestCase {
    /// A Strong's number in the chapter text opens its lexicon entry. The reader's
    /// links are real accessibility elements carrying their `pslink://` target,
    /// so the whole tap path is driven from the test.
    @MainActor
    func testStrongsLinkOpensItsLexiconEntry() throws {
        openGenesis1WithStrongsNumbers()
        // Genesis 1:1's first Strong's number, H07225 (bereshith).
        let strongs = app.links["pslink://strongs/Hebrew/07225"]
        XCTAssertTrue(
            strongs.waitForExistence(timeout: 10),
            "Genesis 1:1 shows no H07225 marker with Strong's numbers on"
        )
        strongs.tap()

        let popup = app.descendants(matching: .any)["study.popup"]
        XCTAssertTrue(popup.firstMatch.waitForExistence(timeout: 10),
                      "tapping a Strong's number did not open the study popup")
    }

    /// A Strong's number in a Psalm's TITLE opens its lexicon entry, as one in
    /// the verse under it does.
    ///
    /// A Psalm's title is a heading row, beside the verse text and not inside
    /// it, so the reader's link routing has to be on the heading in its own
    /// right (`routesChapterLinks(to:)`). Without it the title's markers are
    /// drawn like the verse's, and a tap on one goes to the system, which has
    /// nothing registered for `pslink://`. The unit test proves the title's text
    /// carries its links. That a tap on one reaches the pane is only here.
    /// MEASURED (iOS 27.2) with the routing taken off the heading row: the
    /// marker was found and tapped, and no popup opened.
    ///
    /// Psalms 3 is titled "A Psalm<04210> of David<01732>, when he fled…".
    /// The marker is looked for inside the title's own text, so it is the
    /// heading's link that is tapped. The header trait leaves it a link:
    /// MEASURED (iOS 27.2) it is a `Link` under the title's `StaticText`, and
    /// hittable.
    ///
    /// The chapter is picked, so the test starts from whatever book the app was
    /// left in, and it leaves the app in Psalms 3. Strong's numbers, Headings
    /// and the layout are launch arguments, which write nothing. Headings are
    /// on so the page is the fullest one: "PSALM 3." is a row above the title,
    /// and the pick of verse 1 lands on it with the title under it.
    @MainActor
    func testStrongsLinkInAPsalmTitleOpensItsLexiconEntry() throws {
        app.terminate()
        app.launchArguments += [
            "-strongsPreference_KJV", "YES",
            // Numbers, whatever a test before this one left the choice on.
            "-strongsUnderlinePreference_KJV", "NO",
            "-strongsInvisiblePreference_KJV", "NO",
            "-headingsPreference_KJV", "YES",
            "-vplPreference_KJV", "YES",
        ]
        app.launch()
        XCTAssertTrue(
            app.buttons["reading.reference-picker"].waitForExistence(timeout: 20),
            "SimpleScripture did not finish initialization."
        )
        selectChapter(3, ofBook: "Ps", named: "Psalms")

        let title = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "A Psalm")
        ).firstMatch
        XCTAssertTrue(
            title.waitForExistence(timeout: 10),
            "Psalms 3 shows no title of its own."
        )
        // H04210 (mizmor), the title's first Strong's number.
        let marker = title.links["pslink://strongs/Hebrew/04210"]
        XCTAssertTrue(
            marker.exists,
            "Psalms 3's title shows no H04210 marker with Strong's numbers on: "
                + "\"\(title.label)\""
        )
        XCTAssertTrue(
            marker.isHittable,
            "The title's H04210 marker is at \(marker.frame), where it cannot "
                + "be tapped."
        )
        marker.tap()

        let popup = app.descendants(matching: .any)["study.popup"]
        XCTAssertTrue(
            popup.firstMatch.waitForExistence(timeout: 10),
            "tapping a Strong's number in a Psalm title did not open the study popup"
        )
        // The entry the marker names: the popup's header gives its number.
        XCTAssertTrue(
            app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", "H4210")
            ).firstMatch.exists,
            "the study popup did not open on H4210"
        )
    }

    /// A cross-link INSIDE a lexicon entry navigates to the entry it names.
    ///
    /// Covers what a unit test cannot — whether a tap does anything:
    ///
    ///  * the popup must pass `openLink`, or an `OpenURLAction` returning
    ///    `.handled` swallows every cross-link;
    ///  * the link's run range must be bounded at its own anchor;
    ///  * the target entry opens in place, with a Back button, rather than by
    ///    stacking a second sheet.
    ///
    /// H07225's entry ("In the beginning") cross-links to H07218 (rosh). The link's
    /// identifier is its `pslink://lexicon/…` URL, so the assertion is on the
    /// TARGET, not merely on something being tappable.
    @MainActor
    func testLexiconCrossLinkNavigatesWithinThePopup() throws {
        openGenesis1WithStrongsNumbers()
        let strongs = app.links["pslink://strongs/Hebrew/07225"]
        XCTAssertTrue(
            strongs.waitForExistence(timeout: 10),
            "Genesis 1:1 shows no H07225 marker with Strong's numbers on"
        )
        strongs.tap()

        let popup = app.descendants(matching: .any)["study.popup"]
        XCTAssertTrue(popup.firstMatch.waitForExistence(timeout: 10),
                      "the study popup did not open")

        // The cross-link is a real, addressable element — not a span of dead text.
        // The content is fixed and the entry does name H07218, so a link that is
        // not there is the renderer losing it: a failure, not a skip.
        let crossLink = app.links["pslink://lexicon/StrongsRealHebrew?key=07218"]
        XCTAssertTrue(
            crossLink.waitForExistence(timeout: 15),
            "H07225's entry lost its cross-link to H07218"
        )
        crossLink.tap()

        // Following it swaps the entry in place and offers a way back. "Back" is the
        // proof the navigation happened: it exists only while the trail is non-empty.
        let back = app.buttons["Back"]
        XCTAssertTrue(back.waitForExistence(timeout: 10),
                      "tapping a lexicon cross-link did nothing — no entry was pushed")

        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 15),
                      "Back did not return to the entry the reader opened")
        XCTAssertTrue(popup.firstMatch.exists,
                      "going back dismissed the popup instead of popping the trail")
    }

    /// In Underlined Words mode a tagged word is itself the link to its entry,
    /// and the numbers are not drawn.
    ///
    /// The link's identifier is its `pslink://strongsword/…` URL, with the
    /// numbers the chapter's markers carry for it: "In the beginning" is H07225.
    @MainActor
    func testUnderlinedWordOpensItsLexiconEntry() throws {
        openGenesis1WithStrongsNumbers(shownAs: .underlinedWords)
        let word = strongsWordLink("pslink://strongsword/H07225")
        XCTAssertTrue(
            word.waitForExistence(timeout: 10),
            "Genesis 1:1's \"In the beginning\" is not a link in Underlined Words"
        )
        XCTAssertEqual(word.label, "In the beginning")
        XCTAssertFalse(app.links["pslink://strongs/Hebrew/07225"].exists,
                       "Underlined Words drew the H07225 marker too")
        word.tap()

        let popup = app.descendants(matching: .any)["study.popup"]
        XCTAssertTrue(popup.firstMatch.waitForExistence(timeout: 10),
                      "tapping an underlined word did not open the study popup")
        XCTAssertTrue(
            app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", "H7225")
            ).firstMatch.exists,
            "the study popup did not open on H7225"
        )
        XCTAssertFalse(app.descendants(matching: .any)["study.numbers"].exists,
                       "a word with one number offered a choice of numbers")
    }

    /// A word with several numbers offers each, opening on the last: Genesis
    /// 1:1's "created" is H853 (the object marker) and H1254, in the order its
    /// markers stand, and the particle's comes first.
    @MainActor
    func testAWordWithSeveralNumbersOffersEach() throws {
        openGenesis1WithStrongsNumbers(shownAs: .underlinedWords)
        let word = strongsWordLink("pslink://strongsword/H0853/H01254")
        XCTAssertTrue(
            word.waitForExistence(timeout: 10),
            "Genesis 1:1's \"created\" is not one link to H0853 and H01254"
        )
        word.tap()

        let popup = app.descendants(matching: .any)["study.popup"]
        XCTAssertTrue(popup.firstMatch.waitForExistence(timeout: 10),
                      "tapping an underlined word did not open the study popup")
        let first = app.buttons["H853"]
        let last = app.buttons["H1254"]
        XCTAssertTrue(last.waitForExistence(timeout: 15),
                      "the popup offers no H1254 segment")
        XCTAssertTrue(first.exists, "the popup offers no H853 segment")
        XCTAssertTrue(last.isSelected, "the popup did not open on the last number")
        XCTAssertFalse(first.isSelected)

        first.tap()
        XCTAssertTrue(
            first.wait(for: \.isSelected, toEqual: true, timeout: 15),
            "choosing H853 did not select it"
        )
        XCTAssertTrue(popup.firstMatch.exists, "choosing a number closed the popup")
    }

    /// In Invisible mode a tagged word is the same link to its entry as in
    /// Underlined Words, drawn with no underline, and the numbers are not
    /// drawn. A tap still opens its entry.
    ///
    /// The underline is an attribute, which no XCUITest can see; the unit test
    /// `testInvisibleLinksTheSameWordsWithNoUnderlineAndATapFlashesItsOwn`
    /// pins its absence.
    @MainActor
    func testInvisibleWordOpensItsLexiconEntry() throws {
        openGenesis1WithStrongsNumbers(shownAs: .invisible)
        let word = strongsWordLink("pslink://strongsword/H07225")
        XCTAssertTrue(
            word.waitForExistence(timeout: 10),
            "Genesis 1:1's \"In the beginning\" is not a link in Invisible"
        )
        XCTAssertEqual(word.label, "In the beginning")
        XCTAssertFalse(app.links["pslink://strongs/Hebrew/07225"].exists,
                       "Invisible drew the H07225 marker")
        word.tap()

        let popup = app.descendants(matching: .any)["study.popup"]
        XCTAssertTrue(popup.firstMatch.waitForExistence(timeout: 10),
                      "tapping a word in Invisible did not open the study popup")
        XCTAssertTrue(
            app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", "H7225")
            ).firstMatch.exists,
            "the study popup did not open on H7225"
        )
    }

    /// A tap on either side of the space in “In the beginning God” opens
    /// the nearer word's entry. The link frames locate the space on screen.
    @MainActor
    func testSpaceBetweenStrongsWordsOpensTheNearerEntry() {
        let readerArguments = app.launchArguments + [
            "-fontNamePreference", "Georgia",
            "-fontSizePreference", "26",
        ]
        app.launchArguments = readerArguments + ["-vplPreference_KJV", "YES"]
        openGenesis1WithStrongsNumbers(shownAs: .invisible)

        func tapGap(at fraction: CGFloat, expecting reference: String) {
            let beginning = strongsWordLink("pslink://strongsword/H07225")
            let god = strongsWordLink("pslink://strongsword/H0430")
            XCTAssertTrue(beginning.waitForExistence(timeout: 10))
            XCTAssertTrue(god.exists)
            let left = beginning.frame
            let right = god.frame
            XCTAssertEqual(left.midY, right.midY, accuracy: 1, "The links must share a line.")
            let gap = right.minX - left.maxX
            XCTAssertGreaterThan(gap, 0, "The two links must have a visible space between them.")
            beginning.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                .withOffset(CGVector(dx: gap * fraction, dy: 0))
                .tap()

            let popup = app.descendants(matching: .any)["study.popup"].firstMatch
            XCTAssertTrue(popup.waitForExistence(timeout: 10), "Tapping the space opened no entry.")
            XCTAssertTrue(popup.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", reference)
            ).firstMatch.exists, "The tap at \(fraction) of the gap should open \(reference).")
        }

        tapGap(at: 0.25, expecting: "H7225")
        app.launchArguments = readerArguments + ["-vplPreference_KJV", "NO"]
        openGenesis1WithStrongsNumbers(shownAs: .underlinedWords)
        tapGap(at: 0.75, expecting: "H430")
    }

    /// At 26 pt, Genesis 1:1 wraps with "and" below "In the beginning".
    /// Tap at the same horizontal position in the blank area below the
    /// letters of the upper word and above the letters of the lower word.
    @MainActor
    func testTapsBetweenWrappedLinesOpenTheNearerStrongsWord() throws {
        try skipOnAnIPad("its page is too wide for the verse to wrap before \"and\", "
                         + "at the largest size too.")
        let font = try XCTUnwrap(UIFont(name: "Georgia", size: 26))
        let readerArguments = app.launchArguments + [
            "-fontNamePreference", "Georgia",
            "-fontSizePreference", "26",
            "-morphPreference_KJV", "NO",
            "-footnotesPreference_KJV", "NO",
        ]
        func tapBetweenLines(nearUpperWord: Bool) {
            let beginning = strongsWordLink("pslink://strongsword/H07225")
            let and = strongsWordLink("pslink://strongsword/H0853")
            XCTAssertTrue(beginning.waitForExistence(timeout: 10))
            XCTAssertTrue(and.exists)
            XCTAssertEqual(and.label, "and")
            let upper = beginning.frame
            let lower = and.frame
            let left = max(upper.minX, lower.minX)
            let right = min(upper.maxX, lower.maxX)
            XCTAssertGreaterThan(right - left, 4, "The two words must overlap horizontally.")
            // The upper accessibility frame includes the interline leading.
            // The typographic gap ends at the lower frame's top edge.
            let pitch = lower.minY - upper.minY
            XCTAssertLessThan(pitch, 2 * font.lineHeight, "The words must be on adjacent lines.")
            let leading = min(font.pointSize * 0.4, pitch - font.lineHeight)
            XCTAssertGreaterThan(leading, 4, "Expected interline leading between \(upper) and \(lower).")
            let y = lower.minY - leading * (nearUpperWord ? 0.75 : 0.25)
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: (left + right) / 2 - app.frame.minX, dy: y - app.frame.minY))
                .tap()

            let reference = nearUpperWord ? "H7225" : "H853"
            let popup = app.descendants(matching: .any)["study.popup"].firstMatch
            XCTAssertTrue(popup.waitForExistence(timeout: 10), "A tap between the lines opened no entry.")
            XCTAssertTrue(popup.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", reference)
            ).firstMatch.exists, "Expected the nearer word’s entry, \(reference).")
        }

        app.launchArguments = readerArguments + ["-vplPreference_KJV", "YES"]
        openGenesis1WithStrongsNumbers(shownAs: .invisible)
        tapBetweenLines(nearUpperWord: true)
        app.launchArguments = readerArguments + ["-vplPreference_KJV", "NO"]
        openGenesis1WithStrongsNumbers(shownAs: .underlinedWords)
        tapBetweenLines(nearUpperWord: false)
    }

    /// A tap with words selected puts the selection away and opens no entry,
    /// wherever it lands, and the next tap opens one as usual. iOS puts a
    /// selection away only for a tap on unlinked text in the same `Text`, and
    /// in Invisible nearly every word is a link.
    @MainActor
    func testATapWithWordsSelectedOnlyPutsTheSelectionAway() {
        openGenesis1ToSelectText(versePerLine: true)
        assertATapOnlyPutsTheSelectionAway("a word in the same verse") {
            beginning.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        }
        assertATapOnlyPutsTheSelectionAway("a word in another verse") {
            otherVerse
        }
        assertATapOnlyPutsTheSelectionAway("the selected word") {
            created.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        }
    }

    /// The same for a tap that lands on no word: in the space beside one, which
    /// otherwise opens the nearer word's entry, and in the page's margin.
    @MainActor
    func testATapOffTheWordsPutsTheSelectionAway() {
        openGenesis1ToSelectText(versePerLine: true)
        assertATapOnlyPutsTheSelectionAway("the space after a word") {
            beginning.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                .withOffset(CGVector(dx: 2, dy: 0))
        }
        assertATapOnlyPutsTheSelectionAway("the margin") {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
        }
    }

    /// The same in flowing text, where the verses of a paragraph are one `Text`.
    @MainActor
    func testATapWithWordsOfAParagraphSelectedOnlyPutsTheSelectionAway() {
        openGenesis1ToSelectText(versePerLine: false)
        assertATapOnlyPutsTheSelectionAway("a word in the same verse") {
            beginning.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        }
        assertATapOnlyPutsTheSelectionAway("a word in another verse") {
            otherVerse
        }
        assertATapOnlyPutsTheSelectionAway("the space after a word") {
            beginning.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                .withOffset(CGVector(dx: 2, dy: 0))
        }
    }

    /// A press let go as soon as it has selected a word still ends as a tap. It
    /// does not put away the selection it made, nor one it made in place of
    /// another, and it opens nothing (issue #55).
    ///
    /// With the app slowed, iOS can take such a press for a tap itself: it draws the
    /// selection and drops it, with nothing asked of the app. Then there is nothing
    /// to judge, and the press is made again. An entry that opens is not that, and
    /// fails at once.
    @MainActor
    func testAShortPressKeepsTheSelectionItMakes() {
        openGenesis1ToSelectText(versePerLine: true)
        XCTAssertTrue(beginning.waitForExistence(timeout: 10))
        for (place, point) in [
            ("a word", created.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))),
            ("a word in another verse", otherVerse),
        ] {
            for _ in 0..<4 {
                point.press(forDuration: 0.6)
                if waitUntil(timeout: 4, { copy.exists || popup.exists }) { break }
            }
            XCTAssertFalse(popup.exists, "A short press on \(place) opened an entry.")
            XCTAssertTrue(copy.exists, "A short press on \(place) selected nothing.")
            XCTAssertFalse(copy.waitForNonExistence(timeout: 2),
                           "A short press on \(place) put its own selection away.")
            XCTAssertFalse(popup.exists)
        }
    }

    /// Only a selection the reader can see takes a tap: not one scrolled off the
    /// screen after Copy, nor one in the pane that is not showing.
    @MainActor
    func testASelectionOutOfSightTakesNoTap() {
        openGenesis1ToSelectText(versePerLine: true)
        select(created)
        copy.tap()
        XCTAssertTrue(copy.waitForNonExistence(timeout: 15))
        dragTheReaderUp(times: 1)
        XCTAssertLessThan(created.frame.maxY, 0, "The selected word is still on screen.")
        let word = app.links.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "pslink://strongsword/")
        ).allElementsBoundByIndex.first { $0.frame.minY > 200 && $0.frame.height < 45 }
        guard let word else { return XCTFail("No word stands on one line.") }
        word.tap()
        XCTAssertTrue(popup.waitForExistence(timeout: 10),
                      "A selection scrolled off the screen took the tap.")
        closePopup()

        selectReadingMode("Commentary")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
            .press(forDuration: 1)
        XCTAssertTrue(copy.waitForExistence(timeout: 15), "The long press selected nothing.")
        selectReadingMode("Bible")
        XCTAssertTrue(word.waitForExistence(timeout: 10))
        word.tap()
        XCTAssertTrue(popup.waitForExistence(timeout: 10),
                      "A selection in the hidden commentary took the tap.")
    }

    /// With a word of an entry selected, a tap on a cross-link puts the selection
    /// away and stays on the entry.
    @MainActor
    func testATapInAnEntryWithAWordSelectedFollowsNoCrossLink() {
        openGenesis1WithStrongsNumbers(shownAs: .invisible)
        XCTAssertTrue(beginning.waitForExistence(timeout: 10))
        beginning.tap()
        let definition = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "firstfruit")
        ).firstMatch
        XCTAssertTrue(definition.waitForExistence(timeout: 10))
        // "firstfruit", on the third of its four lines. A press on the element
        // goes to the cross-link in it.
        definition.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.6))
            .press(forDuration: 1)
        XCTAssertTrue(copy.waitForExistence(timeout: 15), "The long press selected nothing.")
        // Copy leaves the selection and takes away the menu, which covers the link.
        copy.tap()
        XCTAssertTrue(copy.waitForNonExistence(timeout: 15))

        let crossLink = app.links["pslink://lexicon/StrongsRealHebrew?key=07218"]
        let back = app.buttons["Back"]
        crossLink.tap()
        XCTAssertFalse(back.waitForExistence(timeout: 2),
                       "The tap that put the selection away followed the cross-link.")
        crossLink.tap()
        XCTAssertTrue(back.waitForExistence(timeout: 10),
                      "The cross-link was dead once the selection was gone.")
    }

    /// Search is offered for the chapter's text and not for a study entry's.
    @MainActor
    func testTextSelectedInAnEntryOffersNoSearch() {
        openGenesis1WithStrongsNumbers(shownAs: .invisible)
        XCTAssertTrue(beginning.waitForExistence(timeout: 10))
        beginning.tap()
        let definition = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "firstfruit")
        ).firstMatch
        XCTAssertTrue(definition.waitForExistence(timeout: 10))
        definition.press(forDuration: 1)
        XCTAssertTrue(copy.waitForExistence(timeout: 15),
                      "The long press selected nothing.")
        XCTAssertFalse(app.menuItems["Search"].exists)
    }

    // MARK: - Helpers

    private var popup: XCUIElement {
        app.descendants(matching: .any)["study.popup"].firstMatch
    }
    private var copy: XCUIElement { app.menuItems["Copy"] }
    /// Genesis 1:1's "In the beginning" and "created", and a point on 1:2's
    /// "Spirit", in a link whose frame spans two lines.
    private var beginning: XCUIElement { strongsWordLink("pslink://strongsword/H07225") }
    private var created: XCUIElement { strongsWordLink("pslink://strongsword/H0853/H01254") }
    private var otherVerse: XCUICoordinate {
        strongsWordLink("pslink://strongsword/H07307")
            .coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.25))
    }

    /// Genesis 1 in Invisible, in letters large enough to aim between.
    @MainActor
    private func openGenesis1ToSelectText(versePerLine: Bool) {
        app.launchArguments += [
            "-fontNamePreference", "Georgia",
            "-fontSizePreference", "26",
            "-vplPreference_KJV", versePerLine ? "YES" : "NO",
        ]
        openGenesis1WithStrongsNumbers(shownAs: .invisible)
    }

    @MainActor
    private func select(_ word: XCUIElement) {
        XCTAssertTrue(word.waitForExistence(timeout: 10))
        word.press(forDuration: 1)
        XCTAssertTrue(copy.waitForExistence(timeout: 15), "The long press selected nothing.")
    }

    /// Selects "created", taps `point` and expects no entry; then taps a word and
    /// expects its entry, which is closed again.
    @MainActor
    private func assertATapOnlyPutsTheSelectionAway(
        _ place: String, at point: () -> XCUICoordinate
    ) {
        select(created)
        point().tap()
        XCTAssertFalse(popup.waitForExistence(timeout: 2),
                       "A tap on \(place) with a word selected opened an entry.")
        XCTAssertFalse(copy.exists, "A tap on \(place) left the edit menu up.")
        beginning.tap()
        XCTAssertTrue(popup.waitForExistence(timeout: 10),
                      "A tap on \(place) left the selection, which took the next tap.")
        closePopup()
    }

    /// Taps the page above the half-height sheet.
    @MainActor
    private func closePopup() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        XCTAssertTrue(popup.waitForNonExistence(timeout: 15), "The popup did not close.")
    }

    /// What `openGenesis1WithStrongsNumbers` shows, each a full set of the
    /// three keys `StrongsDisplay` reads.
    enum StrongsShown {
        case numbers, underlinedWords, invisible

        var launchArguments: [String] {
            [
                "-strongsPreference_KJV", "YES",
                "-strongsUnderlinePreference_KJV", self == .underlinedWords ? "YES" : "NO",
                "-strongsInvisiblePreference_KJV", self == .invisible ? "YES" : "NO",
            ]
        }
    }

    /// Relaunches at the top of Genesis 1 with the KJV's Strong's numbers
    /// shown as `shown`: the numbers, or the words they tag as links.
    ///
    /// By launch argument, so the lexicon tests need nothing from the
    /// container or from the test before them. The numbers are not shown until
    /// someone chooses them (every fresh install and every simulator clone
    /// `xcodebuild` makes has Invisible), and with them off the marker tests
    /// used to skip and report green.
    /// An argument shadows its key for the run and writes nothing; a tap on the
    /// menu's toggle would leave the numbers on for every later test and run.
    ///
    /// The place is seeded the same way, as
    /// `testReaderControlsStayVisibleAfterTapsAndScrolling` seeds it. That suits
    /// a test that opens a popup over the chapter and goes nowhere: a seeded
    /// `lastRef` hides every chapter change from the app for the whole run, so
    /// do not page or pick a reference after this. It is also why the reference
    /// picker is not used here. MEASURED (iOS 27.2): relaunched into Genesis 3
    /// flowing with the numbers on, every element query took 2.2 s where it
    /// takes 0.35 s, and the four taps to Genesis 1 took 31 s.
    ///
    /// `shown` picks Underlined Words or Invisible over the numbers, by
    /// argument too, and all three keys every time: a run that left the
    /// choice on either must not take the markers away from the tests that
    /// tap them.
    @MainActor
    private func openGenesis1WithStrongsNumbers(shownAs shown: StrongsShown = .numbers) {
        app.terminate()
        app.launchArguments += shown.launchArguments + [
            "-lastRef", "Genesis 1",
            "-bibleScrollPosition", "0",
            "-bibleVersePosition", "1",
        ]
        app.launch()
        // A launch always starts in the Read workspace, in the Bible.
    }
}
