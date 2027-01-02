import XCTest
import UIKit

/// The Read workspace's chrome: the four workspaces, the Bible and commentary
/// modes, the reader edge to edge under the bars, controls that stay put, and
/// the display menu.
final class ReaderChromeUITests: SimpleScriptureUITestCase {
    @MainActor
    func testAllFourWorkspacesAreReachable() throws {
        XCTAssertTrue(
            app.descendants(matching: .any)["reading.chapter-content"]
                .waitForExistence(timeout: 15)
        )
        XCTAssertTrue(app.buttons["reading.previous-chapter"].exists)
        XCTAssertTrue(app.buttons["reading.next-chapter"].exists)
        XCTAssertFalse(app.buttons["reading.focus-mode"].exists)

        selectWorkspace("Search")
        XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["search.module-menu"].exists)
        XCTAssertTrue(app.buttons["search.options"].exists)
        XCTAssertTrue(app.segmentedControls["search.scope"].exists)

        selectWorkspace("Library")
        // The Library sections set no `navigationTitle`: the `library.section`
        // menu sits in the principal slot and names the active section itself.
        XCTAssertTrue(
            app.buttons["library.section"].waitForExistence(timeout: 15)
        )
        XCTAssertTrue(app.buttons["bookmarks.add-folder"].exists)

        selectWorkspace("Settings")
        XCTAssertTrue(
            app.navigationBars["Preferences"].waitForExistence(timeout: 15)
        )
        XCTAssertTrue(app.sliders["settings.font-size"].exists)
        XCTAssertTrue(app.buttons["settings.font"].exists)
        XCTAssertTrue(app.switches["settings.keep-awake"].exists)
        XCTAssertTrue(app.switches["settings.rotation-lock"].exists)
        XCTAssertFalse(app.switches["settings.automatic-fullscreen"].exists)
        XCTAssertFalse(app.staticTexts["Automatic Full Screen"].exists)
    }

    /// Each mode shows its own module's text for the chapter, and only its own.
    ///
    /// Judged by text only one pane can show. Both panes carry
    /// `reading.chapter-content` for the app's lifetime, so that identifier is
    /// there in either mode, rendered or not. A verse number is a link only in
    /// the Bible, and the sentence is how MHCC opens Genesis 1; the pane that is
    /// not showing is hidden from accessibility, so neither can be found in it.
    @MainActor
    func testBibleAndCommentaryModesBothRender() throws {
        // setUp leaves the app in the Read workspace, in the Bible.
        selectGenesisChapter(1)
        let bibleVerse = app.links["pslink://versemenu/1"]
        XCTAssertTrue(
            bibleVerse.waitForExistence(timeout: 15),
            "The Bible pane does not show Genesis 1."
        )

        selectReadingMode("Commentary")
        let commentary = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS %@",
                        "The first verse of the Bible gives us")
        ).firstMatch
        XCTAssertTrue(
            commentary.waitForExistence(timeout: 15),
            "The commentary pane does not show MHCC on Genesis 1."
        )
        XCTAssertFalse(
            bibleVerse.exists,
            "The Bible's text is still showing in the commentary."
        )

        selectReadingMode("Bible")
        XCTAssertTrue(
            bibleVerse.waitForExistence(timeout: 15),
            "The Bible pane did not come back with Genesis 1."
        )
        XCTAssertFalse(
            commentary.exists,
            "The commentary's text is still showing in the Bible."
        )
    }

    /// The chapter is EDGE-TO-EDGE: a full-height scroll view whose content is
    /// inset, so text flows to the physical edges and scrolls beneath the
    /// translucent bars with no line obscured at rest. Both halves are asserted —
    /// dropping either paints text under the tab bar or letterboxes the chapter.
    ///
    /// The `reading.chapter-content` identifier is on the `ScrollView` ITSELF, so
    /// its frame is meaningful.
    @MainActor
    func testChapterScrollsUnderTheChromeEdgeToEdge() throws {
        // This checks the chapter at its start, not a saved scroll position
        // restored from an earlier test or an interactive reading session.
        selectWorkspace("Read")
        selectReadingMode("Bible")
        selectGenesisChapter(1)

        // `.firstMatch` is required, not incidental: BOTH panes carry this
        // identifier because both stay in the hierarchy for the app's lifetime (the
        // inactive one at `opacity(0)`), which is what lets `displayChapter` defer a
        // render into the pane that is not on screen. A bare subscript throws
        // "multiple matching elements".
        let reader = app.descendants(matching: .any)
            .matching(identifier: "reading.chapter-content")
            .firstMatch
        XCTAssertTrue(reader.waitForExistence(timeout: 10))

        let readerFrame = reader.frame
        let window = app.windows.firstMatch.frame

        // The scroll view fills the window vertically. Letterboxing shows up here as
        // a frame that stops at the chrome.
        XCTAssertEqual(readerFrame.minY, window.minY, accuracy: 1,
                       "the reader does not reach the top edge — letterboxed")
        XCTAssertEqual(readerFrame.maxY, window.maxY, accuracy: 1,
                       "the reader does not reach the bottom edge — letterboxed")

        // ...and the CONTENT is inset, so the first verse is not hidden behind the
        // navigation bar. A full-height scroll view with no content inset is the
        // other failure.
        let navigationBarBottom = app.navigationBars.firstMatch.frame.maxY
        let firstVerse = app.links["pslink://versemenu/1"]
        XCTAssertTrue(
            firstVerse.waitForExistence(timeout: 15),
            "Genesis 1 shows no verse 1 link"
        )
        XCTAssertGreaterThanOrEqual(
            firstVerse.frame.minY, navigationBarBottom - 1,
            "verse 1 is painted behind the navigation bar"
        )
    }

    /// The chapter is blurred under the status bar and nowhere else: the text
    /// between the bar's glass buttons, and the first line under the bar, are drawn
    /// as crisp as the rest of the page. With the reader's own soft edge effect both
    /// were blurred and dimmed.
    ///
    /// Judged by how dark the darkest ink gets (or how light, on a dark page),
    /// because blurring a letter spreads its ink into the page. The best of several
    /// places in the chapter, so that a gap between paragraphs decides nothing.
    @MainActor
    func testOnlyTheStatusBarBlursTheChapter() throws {
        selectGenesisChapter(1)
        let bar = app.navigationBars.firstMatch.frame
        // The gap between two buttons: after the book switch, or on an iPad, whose
        // reference stands against it, after the tabs.
        let left = isPad ? workspaceTab("Search") : app.buttons["reading.mode"]
        let right = app.buttons[isPad ? "reading.fullscreen" : "reading.previous-chapter"]
        let gap = (from: left.frame.maxX, to: right.frame.minX)
        let width = app.windows.firstMatch.frame.width
        // Clear of the glass, whose edges bend and shade what is behind them, and
        // which reaches further past an iPad's last tab than past a button.
        let clearance: CGFloat = isPad ? 24 : 12
        let betweenTheButtons = CGRect(
            x: gap.from + clearance, y: bar.minY + 2,
            width: gap.to - gap.from - 2 * clearance, height: bar.height - 4
        )
        XCTAssertGreaterThan(betweenTheButtons.width, 20, "The buttons leave no gap to look in.")

        var overTheClock = 0.0, inTheBar = 0.0, underTheBar = 0.0
        for _ in 0..<3 {
            dragTheReaderUp(times: 1)
            let page = try PagePixels(app.screenshot())
            overTheClock = max(overTheClock, page.ink(in: topOfThePage))
            inTheBar = max(inTheBar, page.ink(in: betweenTheButtons))
            underTheBar = max(underTheBar, page.ink(in: CGRect(
                x: 16, y: bar.maxY, width: width - 32, height: 14
            )))
        }

        XCTAssertGreaterThan(inTheBar, 0.9, "The text beside the bar's buttons is blurred.")
        XCTAssertGreaterThan(underTheBar, 0.9, "The first line under the bar is blurred.")
        XCTAssertLessThan(overTheClock, 0.7, "The text under the status bar is not blurred.")
        XCTAssertGreaterThan(overTheClock, 0.02, "No text reached the top of the screen.")
    }

    /// In fullscreen the status bar goes and its blur with it: the battery is not drawn
    /// over an empty top of the page, and text that reaches the top is as crisp there as
    /// anywhere.
    @MainActor
    func testFullscreenTakesTheStatusBarAndItsBlur() throws {
        selectGenesisChapter(1)
        let width = app.windows.firstMatch.frame.width
        let battery = isPad
            ? CGRect(x: width - 58, y: 8, width: 34, height: 16)
            : CGRect(x: width - 80, y: 18, width: 60, height: 28)
        XCTAssertGreaterThan(try PagePixels(app.screenshot()).ink(in: battery), 0.5,
                             "There is no status bar to hide.")
        enterFullscreen()
        XCTAssertLessThan(try PagePixels(app.screenshot()).ink(in: battery), 0.1,
                          "The status bar is showing in fullscreen.")

        var atTheTop = 0.0
        for _ in 0..<3 {
            dragTheReaderUp(times: 1)
            atTheTop = max(atTheTop, try PagePixels(app.screenshot()).ink(in: topOfThePage))
        }
        XCTAssertGreaterThan(atTheTop, 0.9, "The top of the page is blurred in fullscreen.")
    }

    /// A part of the status bar with nothing of the system's in it. On an iPhone it
    /// is above the clock, between the screen's rounded corner, which a screenshot
    /// draws black, and the camera housing. On an iPad it is between the date, which
    /// the name of the app can follow, and the battery.
    @MainActor
    private var topOfThePage: CGRect {
        let width = app.windows.firstMatch.frame.width
        return isPad
            ? CGRect(x: 300, y: 0, width: width - 450, height: 18)
            : CGRect(x: 80, y: 0, width: width / 2 - 150, height: 18)
    }

    /// A screenshot, asked how strong the ink in a part of it is.
    private struct PagePixels {
        private let pixels: [UInt8]
        private let width: Int
        private let height: Int
        private let scale: CGFloat

        init(_ screenshot: XCUIScreenshot) throws {
            let image = try XCTUnwrap(screenshot.image.cgImage)
            width = image.width
            height = image.height
            scale = screenshot.image.scale
            var grey = [UInt8](repeating: 0, count: width * height)
            let context = CGContext(
                data: &grey, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
            try XCTUnwrap(context).draw(
                image, in: CGRect(x: 0, y: 0, width: width, height: height)
            )
            pixels = grey
        }

        /// From 0, nothing but the page, to 1, black on white or white on black.
        /// The page's colour is read from the gutter beside the text.
        func ink(in rect: CGRect) -> Double {
            let page = Int(pixels[height / 2 * width + Int(4 * scale)])
            var strongest = 0
            for y in max(0, Int(rect.minY * scale))..<min(height, Int(rect.maxY * scale)) {
                for x in max(0, Int(rect.minX * scale))..<min(width, Int(rect.maxX * scale)) {
                    strongest = max(strongest, abs(Int(pixels[y * width + x]) - page))
                }
            }
            return Double(strongest) / Double(max(page, 255 - page))
        }
    }

    @MainActor
    func testReaderControlsStayVisibleAfterTapsAndScrolling() throws {
        // A previously enabled preference must have no effect after upgrading.
        app.terminate()
        app.launchArguments += [
            "-fullscreenModePreference", "YES",
            "-lastRef", "Genesis 1",
            "-bibleScrollPosition", "0",
            "-commentaryScrollPosition", "0",
            "-bibleVersePosition", "1",
            "-commentaryVersePosition", "1",
        ]
        app.launch()
        selectWorkspace("Read")

        let reader = app.descendants(matching: .any)
            .matching(identifier: "reading.chapter-content")
            .firstMatch
        XCTAssertTrue(reader.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["reading.focus-mode"].exists)
        defer { selectReadingMode("Bible") }

        for mode in ["Bible", "Commentary"] {
            selectReadingMode(mode)
            assertWorkspaceTabsVisible()
            let tabBarFrame = workspaceTab("Read").frame
            let navigationBarFrame = app.navigationBars.firstMatch.frame
            let reference = app.buttons["reading.reference-picker"]
            let initialReference = try XCTUnwrap(reference.value as? String)

            for _ in 0..<2 {
                reader.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.02, dy: 0.55)
                ).tap()
                assertWorkspaceTabsVisible()
                XCTAssertTrue(reference.isHittable)
                XCTAssertEqual(reference.value as? String, initialReference)
            }

            // One swipe does not always move the reference on. A commentary record
            // covers a run of verses, and MHCC's first in Genesis 1 is several
            // screens long, so the commentary pane needs more than one.
            var advanced = false
            for _ in 0..<6 where !advanced {
                reader.swipeUp()
                advanced = waitUntil(timeout: 3) {
                    (reference.value as? String) != initialReference
                }
            }
            XCTAssertTrue(advanced,
                          "Scrolling the \(mode) pane never moved the reference on.")
            assertWorkspaceTabsVisible()
            XCTAssertTrue(reference.isHittable)
            XCTAssertTrue(app.buttons["reading.mode"].isHittable)
            XCTAssertTrue(app.buttons["reading.previous-chapter"].isHittable)
            XCTAssertTrue(app.buttons["reading.next-chapter"].isHittable)
            XCTAssertEqual(workspaceTab("Read").frame.height,
                           tabBarFrame.height, accuracy: 1)
            XCTAssertEqual(workspaceTab("Read").frame.minY,
                           tabBarFrame.minY, accuracy: 1)
            XCTAssertEqual(app.navigationBars.firstMatch.frame.height,
                           navigationBarFrame.height, accuracy: 1)
            XCTAssertEqual(app.navigationBars.firstMatch.frame.minY,
                           navigationBarFrame.minY, accuracy: 1)
            XCTAssertFalse(
                app.descendants(matching: .any)["reading.chapter-toast"].exists
            )
        }
    }

    /// The reader's ••• menu is the active module's display toggles and nothing
    /// else, and a module with none has no ••• button at all.
    ///
    /// Only a UI run can see the button: it is the system's, drawn while a
    /// `ToolbarOverflowMenu` is declared. Declared with nothing in it, it was
    /// still drawn for the commentary, where this test used to find it, tap it
    /// and get an empty menu. MEASURED (iOS 27.2) with no menu declared: no
    /// button, and the rest of the bar stays where it was.
    @MainActor
    func testDisplayTogglesAppearForBibleAndNotCommentary() throws {
        // NB: UIKit renders a SwiftUI menu's rows as cells that expose their LABEL
        // but drop the `accessibilityIdentifier` (verified in the iOS 27
        // hierarchy), so these rows are matched by their localized titles. The
        // exhaustive id/pref/order assertions live in
        // AppStateStoresTests.testDisplayTogglesMatchBakedFeatureSets, which reads
        // the same pure builder this menu is populated from.
        selectWorkspace("Read")
        selectReadingMode("Bible")
        openReadingOverflowMenu()
        // KJV earns seven rows; cross-references is deliberately absent (no
        // OSISScripref filter, no Feature=Scripref). The last, Interlinear, is
        // there while the app has the original words. The Strong's row is a
        // submenu whose label carries its choice, `Strong's Numbers, Off`
        // (MEASURED, iOS 27.2: the subtitle is folded into the label).
        let titles = ["Strong's Numbers", "Morphological Tags", "Headings",
                      "Footnotes", "Red Letter", "Verse Per Line", "Interlinear"]
        let strongsRow = strongsDisplayRow
        XCTAssertTrue(strongsRow.waitForExistence(timeout: 15))
        for title in titles.dropFirst() {
            XCTAssertTrue(app.buttons[title].exists,
                          "The Bible's display menu is missing \(title).")
        }
        XCTAssertFalse(app.buttons["Cross-references"].exists)
        // The toggles are the whole menu. Its "History and Search" action went
        // with Focus mode: Search is a tab, and the tab bar no longer hides.
        XCTAssertFalse(app.buttons["History and Search"].exists)
        // The open menu is the one collection view on screen (iOS 27.2
        // hierarchy), so its buttons are the rows, in order.
        let rows = app.collectionViews.buttons.allElementsBoundByIndex.map(\.label)
        XCTAssertEqual(
            rows.map { $0.hasPrefix("\(titles[0]), ") ? titles[0] : $0 },
            titles,
            "The Bible's display menu is not exactly its seven toggles: \(rows)"
        )
        dismissMenu()
        XCTAssertTrue(
            strongsRow.waitForNonExistence(timeout: 15),
            "The display menu did not close."
        )

        // Where the bar and the Bible pane rest, to compare below. The pane by
        // one of its verse numbers, which only the Bible has, and not through
        // `reading.chapter-content`: which of the two panes that query lists
        // first is not fixed. MEASURED (iOS 27.2): back in the Bible after a
        // visit to the commentary, the first match was the hidden commentary
        // pane, which exposes no text.
        let overflow = readingOverflowButton
        let reference = app.buttons["reading.reference-picker"]
        let referenceMidX = reference.frame.midX
        let topVerse = app.links.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "pslink://versemenu/")
        ).firstMatch
        XCTAssertTrue(topVerse.waitForExistence(timeout: 15))
        let topVerseIdentifier = topVerse.identifier
        let topVerseY = topVerse.frame.minY

        // MHCC advertises nothing, so the commentary has no display menu, and no
        // button offering one.
        selectReadingMode("Commentary")
        XCTAssertTrue(
            overflow.waitForNonExistence(timeout: 15),
            "The commentary has a ••• button with no menu behind it."
        )
        // Nothing else left with it, and the reference did not slide over into
        // the space.
        for identifier in ["reading.mode", "reading.previous-chapter",
                           "reading.reference-picker", "reading.next-chapter"] {
            XCTAssertTrue(app.buttons[identifier].exists,
                          "The commentary's bar lost \(identifier).")
        }
        XCTAssertEqual(reference.frame.midX, referenceMidX, accuracy: 1,
                       "The reference moved when the ••• button went.")

        // The button comes back with a module that has toggles, still opens its
        // menu, and the Bible pane is where it was left: the toolbar's content
        // changed, not the panes under it.
        selectReadingMode("Bible")
        XCTAssertTrue(
            overflow.waitForExistence(timeout: 15),
            "The Bible's ••• button did not come back after the commentary."
        )
        let sameVerse = app.links[topVerseIdentifier].firstMatch
        XCTAssertTrue(
            sameVerse.waitForExistence(timeout: 15),
            "The Bible pane lost its place across a visit to the commentary."
        )
        XCTAssertEqual(sameVerse.frame.minY, topVerseY, accuracy: 1,
                       "The Bible pane moved across a visit to the commentary.")
        openReadingOverflowMenu()
        XCTAssertTrue(strongsRow.waitForExistence(timeout: 15))
        dismissMenu()
    }

    /// The Strong's row offers Off, Numbers, Underlined Words and Invisible,
    /// says which is chosen, and the reader follows each choice: the markers
    /// with Numbers, the words as links with Underlined Words and Invisible,
    /// neither with Off.
    ///
    /// Chosen through the menu, so the keys are not launch arguments (an
    /// argument would shadow the menu's writes), and the test ends on
    /// Invisible: what a fresh clone shows, so a test that runs after this one
    /// on its clone sees what it would on any other. MEASURED (iOS 27.2):
    /// before the words' text was keyed on whether it links them
    /// (`ChapterRunsText.linksWords`), Off to Underlined Words drew the
    /// underlines with no link in the hierarchy, and back to Off left all 73
    /// of Genesis 1's. Underlined Words to Invisible changes the underline
    /// alone, not the key, so the word is tapped after it: its link has to be
    /// live, not one left over in the hierarchy.
    ///
    /// The place is a launch argument: the test pages nowhere.
    @MainActor
    func testStrongsChoiceSwitchesAmongItsFourDisplays() throws {
        app.terminate()
        app.launchArguments += [
            "-lastRef", "Genesis 1",
            "-bibleScrollPosition", "0",
            "-bibleVersePosition", "1",
        ]
        app.launch()
        XCTAssertTrue(
            app.buttons["reading.reference-picker"].waitForExistence(timeout: 20),
            "SimpleScripture did not finish initialization."
        )
        let word = strongsWordLink("pslink://strongsword/H07225")
        let marker = app.links["pslink://strongs/Hebrew/07225"]
        let invisibleLabel = "Invisible (tap words for Strong's)"

        chooseStrongsDisplay("Underlined Words")
        XCTAssertTrue(word.waitForExistence(timeout: 10),
                      "Underlined Words did not make \"In the beginning\" a link")
        XCTAssertEqual(word.label, "In the beginning")
        XCTAssertFalse(marker.exists, "Underlined Words drew the numbers")

        chooseStrongsDisplay("Numbers", from: "Underlined Words")
        XCTAssertTrue(marker.waitForExistence(timeout: 10),
                      "Numbers did not draw the H07225 marker")
        XCTAssertFalse(word.exists, "Numbers left the words linked")

        chooseStrongsDisplay("Off", from: "Numbers")
        XCTAssertTrue(marker.waitForNonExistence(timeout: 10),
                      "Off left the markers")
        XCTAssertFalse(word.exists, "Off left the words linked")

        // Invisible from Off puts the links in, and Off takes them out again.
        chooseStrongsDisplay(invisibleLabel, from: "Off")
        XCTAssertTrue(word.waitForExistence(timeout: 10),
                      "Invisible did not make \"In the beginning\" a link")
        XCTAssertFalse(marker.exists, "Invisible drew the numbers")
        chooseStrongsDisplay("Off", from: invisibleLabel)
        XCTAssertTrue(word.waitForNonExistence(timeout: 10),
                      "Off from Invisible left the words' links in the hierarchy")

        // Underlined Words to Invisible keeps the links, and they still work.
        chooseStrongsDisplay("Underlined Words", from: "Off")
        XCTAssertTrue(word.waitForExistence(timeout: 10))
        chooseStrongsDisplay(invisibleLabel, from: "Underlined Words")
        XCTAssertTrue(word.waitForExistence(timeout: 10),
                      "Underlined Words to Invisible took the words' links away")
        XCTAssertFalse(marker.exists, "Invisible drew the numbers")

        // The row reads the choice it was left on.
        openReadingOverflowMenu()
        XCTAssertTrue(strongsDisplayRow.waitForExistence(timeout: 15))
        XCTAssertEqual(strongsDisplayRow.label, "Strong's Numbers, \(invisibleLabel)")
        dismissMenu()

        word.tap()
        let popup = app.descendants(matching: .any)["study.popup"]
        XCTAssertTrue(popup.firstMatch.waitForExistence(timeout: 10),
                      "a word's link did not open the study popup after Underlined "
                      + "Words to Invisible")
        XCTAssertTrue(
            app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", "H7225")
            ).firstMatch.exists,
            "the study popup did not open on H7225"
        )
    }

    /// A long commentary record is drawn at its start, at its end and in between
    /// (issue #50): SwiftUI shows nothing of a drawing over 8,192 px tall
    /// (`TextDrawingBand`), and John 3:1's is 18,974 on an iPhone 18 Pro at the
    /// default size. The page was blank with the whole record in the hierarchy, so
    /// this reads the screen. The larger size is the one that was blank on an iPad.
    @MainActor
    func testALongCommentaryRecordIsDrawnThroughout() throws {
        let record = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "Nicodemus was afraid")
        )
        for size in [20, 36] {
            try assertDrawnThroughout(record, fontSize: size, start: "John 3:1",
                                      next: "John 3:22", query: "type=commentary")
        }
    }

    /// The same of the KJV's longest paragraph, Jeremiah 51:1-58, with Verse Per
    /// Line off: 21,124 px on an iPhone 18 Pro at the default size.
    @MainActor
    func testALongFlowingParagraphIsDrawnThroughout() throws {
        let paragraph = app.staticTexts.containing(
            .link, identifier: "pslink://versemenu/58"
        )
        for size in [20, 36] {
            try assertDrawnThroughout(paragraph, fontSize: size, start: "Jeremiah 51:1",
                                      next: "Jeremiah 51:59", query: nil)
        }
    }

    // MARK: - Fullscreen
    //
    // These run on an iPad as well. On an iPhone XCTest now and then waits a minute for
    // the app to be idle after the tab bar goes (see CLAUDE.md); nothing is wrong then.

    /// Only the controls go in fullscreen. Every piece of text on the page has the same
    /// frame before, during and after, at the top of a chapter, in the middle and at its
    /// foot, and the reference names the same verse.
    @MainActor
    func testFullscreenLeavesTheTextWhereItIs() throws {
        for (name, isVersePerLine, query) in [
            ("a row per verse", true, nil), ("flowing text", false, nil),
            ("the commentary", true, "type=commentary"),
        ] as [(String, Bool, String?)] {
            // No words to tap: a link a word makes every look at the page a slow one.
            app.launchArguments += ["-vplPreference_KJV", isVersePerLine ? "YES" : "NO",
                                    "-strongsPreference_KJV", "NO"]
            try openLink("Genesis 3", query: query)
            for place in ["the top", "the middle", "the foot"] {
                switch place {
                case "the middle": dragTheReaderUp(times: 1)
                case "the foot": for _ in 0..<7 { app.swipeUp(velocity: 5000) }
                default: break
                }
                let before = try restingText()
                XCTAssertFalse(before.isEmpty, "\(name) shows no text at \(place).")
                let reference = try XCTUnwrap(
                    app.buttons["reading.reference-picker"].value as? String
                )

                enterFullscreen()
                XCTAssertEqual(try restingText(), before,
                               "Entering moved \(name) at \(place).")
                XCTAssertEqual(app.buttons["reading.exit-fullscreen"].value as? String, reference)
                leaveFullscreen()
                XCTAssertEqual(try restingText(), before,
                               "Leaving moved \(name) at \(place).")
                XCTAssertEqual(app.buttons["reading.reference-picker"].value as? String, reference)
            }
        }
    }

    /// Fullscreen lasts through a chapter swipe and a turn of the device, on the verse
    /// being read, and its pill can be tapped in either.
    @MainActor
    func testFullscreenLastsThroughASwipeAndATurn() throws {
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        app.launchArguments += ["-vplPreference_KJV", "YES", "-rotationLockedPosition", "0"]
        try openLink("Genesis 1", query: nil)
        enterFullscreen()
        let pill = app.buttons["reading.exit-fullscreen"]
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.6))
        middle.press(forDuration: 0.05,
                     thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.6)),
                     withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(waitUntil { pill.value as? String == "Gen 2:1" },
                      "The swipe did not turn the page: \(pill.value ?? "").")
        assertOnlyThePillShows()

        dragTheReaderUp(times: 1)
        _ = try restingText()
        let verse = try XCTUnwrap(pill.value as? String)
        XCTAssertNotEqual(verse, "Gen 2:1")
        let number = try XCTUnwrap(verse.split(separator: ":").last.flatMap { Int($0) })
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            turnTheDevice(to: orientation)
            _ = try restingText()
            assertOnlyThePillShows()
            XCTAssertEqual(pill.value as? String, verse, "The turn moved the reader.")
            // By the text as well, which the title can be wrong about. The chapter begins
            // 32 pt under the pill's middle; part-way down a verse, its number is above.
            let top = pill.frame.midY + 30
            let first = try verseNumbersInTheReader().first { $0.frame.minY >= top }?.verse
            XCTAssertTrue([number, number + 1].contains(first),
                          "Verse \(first.map(String.init) ?? "none") is at the top, not \(number).")
        }
        // The bars come back to a page turned since they went, which has their space
        // ready for them: an iPad mini has one row of them here and two in portrait.
        turnTheDevice(to: .landscapeLeft)
        let turned = try restingText()
        leaveFullscreen()
        XCTAssertEqual(try restingText(), turned, "Leaving moved the turned page.")
        XCTAssertEqual(app.buttons["reading.reference-picker"].value as? String, verse)
    }

    /// The reference can be used as soon as it looks like itself again. A double tap near
    /// the end of the pill leaves fullscreen and then lands on the chevron coming out from
    /// under the finger. It used to go through to the word under the bar.
    @MainActor
    func testTheReferenceTakesATapOnItsWayBack() throws {
        app.launchArguments += ["-vplPreference_KJV", "YES"]
        try openLink("Genesis 3", query: nil)
        enterFullscreen()
        let pill = app.buttons["reading.exit-fullscreen"].frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: pill.maxX - 2, dy: pill.midY)).doubleTap()
        let reference = app.buttons["reading.reference-picker"]
        XCTAssertTrue(reference.waitForExistence(timeout: 15), "The first tap did not leave.")
        XCTAssertEqual(reference.value as? String, "Gen 4:1", "The second tap was lost.")
        XCTAssertFalse(app.descendants(matching: .any)["study.popup"].firstMatch.exists)
    }

    /// Leaving Read from fullscreen leaves it: Search comes up with its tabs, and so
    /// does Read on the way back.
    @MainActor
    func testFindingAllOccurrencesFromFullscreenShowsTheTabs() throws {
        app.launchArguments += [
            "-vplPreference_KJV", "YES", "-strongsPreference_KJV", "YES",
            "-strongsUnderlinePreference_KJV", "NO", "-strongsInvisiblePreference_KJV", "YES",
        ]
        try openLink("Genesis 1", query: nil)
        enterFullscreen()
        strongsWordLink("pslink://strongsword/H07225").tap()
        let findAll = app.buttons["study.find-all"]
        XCTAssertTrue(findAll.waitForExistence(timeout: 10), "The word opened no entry.")
        findAll.tap()
        XCTAssertTrue(app.buttons["search.options"].waitForExistence(timeout: 10),
                      "Search did not open.")
        XCTAssertTrue(app.buttons["Library"].firstMatch.isHittable, "Search has no tabs.")
        selectWorkspace("Read")
        XCTAssertTrue(app.buttons["reading.mode"].waitForExistence(timeout: 15),
                      "Read came back without its controls.")
        XCTAssertFalse(app.buttons["reading.exit-fullscreen"].exists)
        XCTAssertTrue(app.buttons["Library"].firstMatch.isHittable)
    }

    @MainActor
    private func enterFullscreen() {
        let button = app.buttons["reading.fullscreen"]
        XCTAssertTrue(button.waitForExistence(timeout: 15), "There is no Full Screen button.")
        button.tap()
        XCTAssertTrue(app.buttons["reading.exit-fullscreen"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["reading.mode"].waitForNonExistence(timeout: 15))
        assertOnlyThePillShows()
    }

    @MainActor
    private func leaveFullscreen() {
        app.buttons["reading.exit-fullscreen"].tap()
        for name in ["reading.mode", "reading.fullscreen", "reading.reference-picker"] {
            XCTAssertTrue(app.buttons[name].wait(for: \.isHittable, toEqual: true, timeout: 15),
                          "\(name) did not come back.")
        }
        XCTAssertTrue(app.buttons["reading.exit-fullscreen"].waitForNonExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Library"].firstMatch.isHittable, "The tabs did not come back.")
    }

    @MainActor
    private func assertOnlyThePillShows(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.buttons["reading.exit-fullscreen"].isHittable, file: file, line: line)
        for name in ["reading.mode", "reading.fullscreen", "reading.reference-picker",
                     "reading.next-chapter"] {
            XCTAssertFalse(app.buttons[name].exists, "\(name) is showing.", file: file, line: line)
        }
        XCTAssertFalse(readingOverflowButton.exists, "The ••• button is showing.",
                       file: file, line: line)
        let tab = app.buttons["Library"].firstMatch
        XCTAssertFalse(tab.exists && tab.isHittable, "The tabs are showing.", file: file, line: line)
    }

    /// Opens a chapter by a link, which launches the app again with its arguments.
    @MainActor
    private func openLink(_ reference: String, query: String?) throws {
        app.terminate()
        app.launchArguments += ["-bibleScrollPosition", "0", "-commentaryScrollPosition", "0"]
        var link = URLComponents()
        link.scheme = "sword"
        link.host = "Bible"
        link.path = "/\(reference)"
        link.query = query
        app.open(try XCTUnwrap(link.url))
        XCTAssertTrue(app.buttons["reading.reference-picker"].waitForExistence(timeout: 20))
    }

    /// Every piece of the page's text with where it is, once two looks agree.
    @MainActor
    private func restingText() throws -> [String] {
        func look() throws -> [String] {
            var found: [String] = []
            func collect(_ element: XCUIElementSnapshot, inReader: Bool) {
                let inReader = inReader || element.identifier == "reading.chapter-content"
                if inReader, [.staticText, .link].contains(element.elementType) {
                    found.append("\(element.label.prefix(40)) \(element.frame)")
                }
                element.children.forEach { collect($0, inReader: inReader) }
            }
            collect(try app.snapshot(), inReader: false)
            return found
        }
        var last = try look()
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.5)
            let now = try look()
            if now == last { return now }
            last = now
        }
        XCTFail("The page did not come to rest.")
        return last
    }

    // MARK: - Helpers

    /// Opens a text at its start and then, from the row after it, at its end and
    /// partway up, and looks for ink all over it each time. `start` and `next` are
    /// the verses that open its row and the row after. It is in the hierarchy once:
    /// what draws a tall text is a copy of it, which VoiceOver must not read.
    @MainActor
    private func assertDrawnThroughout(_ texts: XCUIElementQuery, fontSize: Int, start: String,
                                       next: String, query: String?) throws {
        let text = texts.firstMatch
        app.terminate()
        app.launchArguments += [
            "-strongsPreference_KJV", "NO",
            "-vplPreference_KJV", "NO",
            "-fontSizePreference", String(fontSize),
            // No place to restore, so the link alone decides where the reader is.
            "-bibleScrollPosition", "0",
            "-commentaryScrollPosition", "0",
        ]
        func open(_ reference: String) throws {
            var link = URLComponents()
            link.scheme = "sword"
            link.host = "Bible"
            link.path = "/\(reference)"
            link.query = query
            app.open(try XCTUnwrap(link.url))
            XCTAssertTrue(text.waitForExistence(timeout: 20), "\(reference) did not open.")
        }
        let reader = app.descendants(matching: .any)
            .matching(identifier: "reading.chapter-content").firstMatch

        try open(start)
        XCTAssertEqual(texts.count, 1, "The text is in the hierarchy more than once.")
        try assertInk(allOver: text, "the start at \(fontSize) pt")

        try open(next)
        let top = reader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        top.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 300)),
                  withVelocity: .slow, thenHoldForDuration: 0.5)
        try assertInk(allOver: text, "the end at \(fontSize) pt")

        reader.swipeDown(velocity: .fast)
        reader.swipeDown(velocity: .fast)
        try assertInk(allOver: text, "the middle at \(fontSize) pt")
    }

    /// Checks that `text` is drawn wherever it is on the screen, once it is at rest:
    /// each strip across it, a few lines tall, has ink in it.
    @MainActor
    private func assertInk(allOver text: XCUIElement, _ place: String) throws {
        var frame = text.frame
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.5)
            let now = text.frame
            if now == frame { break }
            frame = now
        }
        let bar = app.tabBars.firstMatch
        let bottom = bar.exists ? bar.frame.minY : app.frame.maxY - 20
        let top = app.navigationBars.firstMatch.frame.maxY
        let area = frame.intersection(
            CGRect(x: 0, y: top, width: app.frame.width, height: bottom - top)
        )
        XCTAssertGreaterThan(area.height, 200, "Too little of \(place) is on the screen.")

        let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let scale = CGFloat(image.width) / app.frame.width
        let strip: CGFloat = 200
        for y in stride(from: area.minY, through: area.maxY - strip, by: strip / 2) {
            let ink = try inkShare(of: image, in: CGRect(
                x: area.minX * scale, y: y * scale,
                width: area.width * scale, height: strip * scale
            ))
            XCTAssertGreaterThan(ink, 0.02, "Nothing is drawn at y \(y) of \(place).")
        }
    }

    /// How much of a part of a picture is not in its background's colour.
    private func inkShare(of image: CGImage, in area: CGRect) throws -> Double {
        let part = try XCTUnwrap(image.cropping(to: area.integral))
        let width = part.width, height = part.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        context?.draw(part, in: CGRect(x: 0, y: 0, width: width, height: height))
        // The background is the commonest brightness, on a light page and a dark one.
        var counts = [Int](repeating: 0, count: 256)
        for pixel in 0..<(width * height) { counts[Int(pixels[pixel * 4 + 1])] += 1 }
        let background = counts.indices.max { counts[$0] < counts[$1] } ?? 0
        let ink = counts.indices.filter { abs($0 - background) > 60 }
            .reduce(0) { $0 + counts[$1] }
        return Double(ink) / Double(width * height)
    }

    /// The ••• menu's Strong's row, whose label carries the choice.
    private var strongsDisplayRow: XCUIElement {
        app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Strong's Numbers")
        ).firstMatch
    }

    /// Chooses `label` in the ••• menu's Strong's submenu, checking first that
    /// the row reads `current` when given. The menu closes on the choice.
    @MainActor
    private func chooseStrongsDisplay(
        _ label: String, from current: String? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        openReadingOverflowMenu()
        let row = strongsDisplayRow
        XCTAssertTrue(row.waitForExistence(timeout: 15),
                      "The display menu has no Strong's row", file: file, line: line)
        if let current {
            XCTAssertEqual(row.label, "Strong's Numbers, \(current)",
                           "The Strong's row does not read its choice",
                           file: file, line: line)
        }
        row.tap()
        let choice = app.buttons[label].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 15),
                      "The Strong's submenu offers no \(label)", file: file, line: line)
        choice.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 15),
                      "The menu stayed open after choosing \(label)",
                      file: file, line: line)
    }
}
