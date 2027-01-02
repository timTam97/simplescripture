import XCTest
import UIKit

/// What every UI test shares: the launch in `setUpWithError` and the helpers
/// that drive the four workspaces — Read, Search, Library, Settings:
///
/// - Bible and Commentary are two modes of the Read workspace (`reading.mode`).
/// - Search is a workspace with `TabRole.search`.
/// - Dictionary, Bookmarks and History are Library sections.
/// - Settings is a workspace, with About pushed from its toolbar.
///
/// The tests themselves are in one class per part of the app, each in a file
/// of its own, because parallel testing hands each simulator clone whole
/// classes, never single tests. As one class they all ran on one clone, one
/// after another. A clone is a fresh install and runs the classes it is given
/// one after another, so a test can still find what an earlier test on the
/// same clone left behind, and cannot know which tests those were: a test
/// that needs a place, a layout or a setting brings it.
///
/// Holds no tests of its own.
class SimpleScriptureUITestCase: XCTestCase {
    var app: XCUIApplication!

    /// Whether the app is launched on whatever Interlinear setting its container
    /// has, which is on until a reader turns it off. Every other class has it
    /// off, by launch argument: with the original
    /// words shown every verse is a row of its own and Verse Per Line has no say,
    /// so a test that brings its layout with `-vplPreference_KJV` alone would not
    /// get it on a container left with the mode on. An argument writes nothing,
    /// and hides the app's own writes, so the class that taps the row opts out.
    var launchesOnSavedInterlinear: Bool { false }

    /// The link a word carries in Underlined Words or Invisible. Its identifier is
    /// its `pslink://strongsword/…` URL with the word's place in the chapter as a
    /// query (`?at=n`), so a word is found by the numbers it opens.
    func strongsWordLink(_ numbersURL: String) -> XCUIElement {
        app.links.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", numbersURL + "?")
        ).firstMatch
    }

    override func setUpWithError() throws {
        continueAfterFailure = false

        app = XCUIApplication()
        app.launchArguments += [
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
            "-librarySectionPreference", "bookmarks",
            // On in a new install. A tag is a link in the middle of the verse's
            // text, where the tests read the words and tap the space between
            // them. No test changes the row.
            "-morphPreference_KJV", "NO",
        ]
        if !launchesOnSavedInterlinear {
            app.launchArguments += ["-interlinearPreference_KJV", "NO"]
        }
        app.launch()

        XCTAssertTrue(
            app.wait(for: .runningForeground, timeout: 20),
            "SimpleScripture did not reach the foreground."
        )
        // The reader's own controls, not a tab title: the Read workspace draws its
        // chrome with a SwiftUI NavigationStack and has no navigation-bar title.
        XCTAssertTrue(
            app.buttons["reading.reference-picker"].waitForExistence(timeout: 20),
            "SimpleScripture did not finish initialization."
        )
    }

    // MARK: - Helpers shared by the test classes

    /// Waits for `condition`, and says whether it came to hold.
    ///
    /// Use this and not an `XCTNSPredicateExpectation`, which has timed out once
    /// its deadline has passed, though the look it was in the middle of finds the
    /// condition true. One look takes a moment here and up to 30 s on Xcode Cloud,
    /// where five simulators share a machine: there, tests failed saying that a
    /// row starting at y 86 was not at the top of a page starting at y 86 (build
    /// 50, 2026-12-30). So a look counts however long it takes, and there are at
    /// least three of them.
    @MainActor
    func waitUntil(timeout: TimeInterval = 15, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var looks = 0
        while true {
            if condition() { return true }
            looks += 1
            if looks >= 3, Date() >= deadline { return false }
            Thread.sleep(forTimeInterval: 0.25)
        }
    }

    /// The Dictionary's search field. Where an iPad has its list and its page side
    /// by side the list has a field of its own, and not the system's.
    @MainActor
    var dictionarySearchField: XCUIElement {
        let ours = app.textFields["dictionary.search"]
        return ours.exists ? ours : app.searchFields["Search Dictionary"]
    }

    /// Where the page ends, for what has to be on the screen: at an iPhone's tab
    /// bar, and at the foot of an iPad, whose tabs are at the top.
    @MainActor
    var footOfThePage: CGFloat {
        isPad ? app.frame.maxY : workspaceTab("Read").frame.minY
    }

    /// Skips a test on an iPad, for what only an iPhone's layout can show. A skip
    /// asserts nothing, so the number of them is in CLAUDE.md.
    func skipOnAnIPad(_ reason: String) throws {
        try XCTSkipIf(isPad, "For an iPhone: " + reason)
    }

    /// Goes to the Home Screen and comes back.
    ///
    /// That the app was left is judged by the Home Screen's icons as well as by
    /// `app.state`. On Xcode Cloud XCTest had not noticed the app go to the
    /// background 10 s after it did, with the Home Screen up all that time in the
    /// recording (build 50, 2026-12-30). The icons are not in the hierarchy while
    /// the app is up. By `exists`: the first is not hittable on an iPhone's Home
    /// Screen either (MEASURED, iOS 27.3).
    @MainActor
    func leaveTheAppAndComeBack() {
        let icon = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            .icons.firstMatch
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(
            waitUntil(timeout: 10) {
                app.state != .runningForeground || icon.exists
            },
            "The Home button did not leave SimpleScripture."
        )
        // For the app to finish what it does on its way out.
        Thread.sleep(forTimeInterval: 2)
        app.activate()
        XCTAssertTrue(
            app.wait(for: .runningForeground, timeout: 20),
            "SimpleScripture did not come back to the foreground."
        )
    }

    /// Relaunches into the Bible with the KJV's markers off, in the given layout
    /// and with Headings on or off.
    ///
    /// At 18 pt, or on an iPad at `sizeOnAnIPad`, for a test that needs a chapter
    /// to go on past the page: a verse nearer the chapter's end than that cannot be
    /// brought to the top, and most of Genesis 1 fits on an iPad's page at 18.
    ///
    /// The layout and the toggles are launch arguments: nothing that uses this
    /// changes them, and an argument writes nothing.
    @MainActor
    func relaunchWithMarkersOff(
        _ arguments: [String], versePerLine: Bool, headings: Bool, sizeOnAnIPad: Int = 18
    ) {
        app.terminate()
        app.launchArguments = arguments + [
            "-strongsPreference_KJV", "NO",
            "-morphPreference_KJV", "NO",
            "-footnotesPreference_KJV", "NO",
            "-headingsPreference_KJV", headings ? "YES" : "NO",
            "-vplPreference_KJV", versePerLine ? "YES" : "NO",
            "-fontSizePreference", String(isPad ? sizeOnAnIPad : 18),
        ]
        app.launch()
        // A launch always starts in the Read workspace, in the Bible.
        XCTAssertTrue(
            app.buttons["reading.reference-picker"].waitForExistence(timeout: 20),
            "SimpleScripture did not finish initialization."
        )
    }

    @MainActor
    func setVersePerLine(_ enabled: Bool) {
        // Genesis 1 and 3 put verses 1 and 2 in the same prose paragraph.
        // Inspect that rendered structure: native menu checkmarks do not expose
        // a reliable `isSelected` value.
        let firstVerse = app.staticTexts.containing(
            .link, identifier: "pslink://versemenu/1"
        ).firstMatch
        XCTAssertTrue(firstVerse.waitForExistence(timeout: 15))
        let isVersePerLine = !firstVerse.links["pslink://versemenu/2"].exists
        if isVersePerLine != enabled {
            openReadingOverflowMenu()
            let toggle = app.buttons["Verse Per Line"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 15))
            toggle.tap()
        }
        XCTAssertTrue(firstVerse.waitForExistence(timeout: 15))
        XCTAssertEqual(!firstVerse.links["pslink://versemenu/2"].exists, enabled)
    }

    /// Picks a chapter and verse of Genesis in the reference picker, from
    /// whatever book the reader is in.
    ///
    /// The picker opens with the reader's own book in the middle of a lazy list
    /// of sixty-six, so Genesis is only there to tap when the reader is near the
    /// front of the Bible. Most tests leave it in Genesis;
    /// `testStrongsLinkInAPsalmTitleOpensItsLexiconEntry` and a reading session
    /// on the same simulator do not. MEASURED (iOS 27.2) with the app left in
    /// Psalms 3: no `reference.book.Gen` in the hierarchy, and this failed at
    /// its first assertion.
    ///
    /// So the list is swiped down until Genesis is clear of the picker's bar. A
    /// row under the bar exists and cannot be tapped. MEASURED: one swipe from
    /// Psalms 3 and four from Revelation 22, and the sheet stayed up. A swipe is
    /// only made while Genesis is out of reach, which is with the list away from
    /// its top; a drag that pulls the sheet down starts with the list at its
    /// top.
    @MainActor
    func selectGenesisChapter(_ chapter: Int, verse verseNumber: Int = 1) {
        selectChapter(chapter, verse: verseNumber, ofBook: "Gen", named: "Genesis")
    }

    /// Picks a chapter and verse of any book in the reference picker, from
    /// whatever book the reader is in. `bookID` is the book's OSIS name, which
    /// identifies its row, and `bookName` the name the picker's bar gives it.
    ///
    /// A book off screen in the lazy list is not in the hierarchy, so which way
    /// it lies cannot be asked. Genesis is brought up first, as
    /// `selectGenesisChapter` describes, which puts every other book below. The
    /// list is then dragged up until the book can be tapped, each drag held
    /// still before the finger lifts so the list moves the drag's own length
    /// and does not coast: under half of what the list shows at once, so the
    /// book cannot pass through the screen between two looks. MEASURED (iOS
    /// 27.2, iPhone 18 Pro): one drag brings Psalms, the nineteenth book, into
    /// reach, with the reader in Genesis 1 and, after the one swipe down, in
    /// Psalms 3.
    @MainActor
    func selectChapter(
        _ chapter: Int, verse verseNumber: Int = 1,
        ofBook bookID: String, named bookName: String
    ) {
        app.buttons["reading.reference-picker"].tap()
        let bookList = app.navigationBars["Select Book"]
        XCTAssertTrue(bookList.waitForExistence(timeout: 15))
        let genesis = app.buttons["reference.book.Gen"]
        func genesisIsInTheClear() -> Bool {
            genesis.exists && genesis.frame.minY >= bookList.frame.maxY
        }
        var inTheClear = genesisIsInTheClear()
        // Inside the picker: an iPad's is a popover, and a touch beside it closes it.
        func inTheList(_ fraction: CGFloat) -> XCUICoordinate {
            let bar = bookList.frame
            let foot = isPad ? bar.maxY + 500 : app.frame.maxY
            return app.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: bar.midX, dy: bar.maxY + (foot - bar.maxY) * fraction)
            )
        }
        for _ in 0..<8 where !inTheClear {
            inTheList(0.2).press(
                forDuration: 0.05, thenDragTo: inTheList(0.8),
                withVelocity: .fast, thenHoldForDuration: 0
            )
            inTheClear = genesisIsInTheClear()
        }
        XCTAssertTrue(inTheClear,
                      "Scrolling the book list did not bring Genesis up.")

        let book = app.buttons["reference.book.\(bookID)"]
        func bookIsInReach() -> Bool {
            book.exists && book.frame.minY >= bookList.frame.maxY && book.isHittable
        }
        var inReach = bookID == "Gen" || bookIsInReach()
        for _ in 0..<12 where !inReach {
            inTheList(0.7).press(
                forDuration: 0.05, thenDragTo: inTheList(0.25),
                withVelocity: .slow, thenHoldForDuration: 0.5
            )
            inReach = bookIsInReach()
        }
        XCTAssertTrue(inReach,
                      "Scrolling the book list did not bring \(bookName) into reach.")
        book.tap()
        let chapterButton = app.buttons["reference.chapter.\(chapter)"]
        XCTAssertTrue(chapterButton.waitForExistence(timeout: 15))
        chapterButton.tap()
        let verse = app.buttons["reference.verse.\(verseNumber)"]
        XCTAssertTrue(verse.waitForExistence(timeout: 15))
        verse.tap()
        // The bar of the verse page itself. The picker is one navigation stack
        // whose bar takes the page's title, so by now "Select Book" is two pushes
        // gone and waiting for it to go waits for nothing.
        XCTAssertTrue(
            app.navigationBars["\(bookName) \(chapter)"].waitForNonExistence(timeout: 15),
            "Choosing a verse did not close the reference picker."
        )
    }

    /// The reading toolbar's ••• button, where there is one.
    ///
    /// `ToolbarOverflowMenu` is system-provided, so its button carries the system's
    /// own identity rather than one we set: confirmed on the iOS 27 simulator as
    /// identifier `OverflowBarButtonItem` / label "More", and on iOS 27.2 as
    /// `TopOverflowBarButtonItem`. Matched by the identifier's suffix, which both
    /// share, since the label is localized.
    @MainActor
    var readingOverflowButton: XCUIElement {
        app.buttons.matching(
            NSPredicate(format: "identifier ENDSWITH %@", "OverflowBarButtonItem")
        ).firstMatch
    }

    /// Scrolls the reader up by finger, each drag held still before the finger
    /// lifts so the reader moves the drag's own length and does not coast.
    @MainActor
    func dragTheReaderUp(times: Int) {
        let reader = app.descendants(matching: .any)
            .matching(identifier: "reading.chapter-content").firstMatch
        XCTAssertTrue(reader.waitForExistence(timeout: 15))
        for _ in 0..<times {
            let start = reader.coordinate(
                withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)
            )
            let end = reader.coordinate(
                withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)
            )
            start.press(
                forDuration: 0.05, thenDragTo: end,
                withVelocity: .slow, thenHoldForDuration: 0.5
            )
        }
    }

    /// Opens the reading toolbar's iOS 27 overflow menu.
    @MainActor
    func openReadingOverflowMenu() {
        let overflow = readingOverflowButton
        XCTAssertTrue(
            overflow.waitForExistence(timeout: 15),
            "Could not find the reading toolbar's overflow menu."
        )
        overflow.tap()
    }

    @MainActor
    func dismissMenu() {
        // A menu is dismissed by tapping outside it. The reader fills the screen,
        // but tapping its centre would hit a verse link, so use a corner well clear
        // of the menu (which anchors to the trailing side of the top bar).
        app.coordinate(
            withNormalizedOffset: CGVector(dx: 0.08, dy: 0.75)
        ).tap()
    }

    /// A workspace's tab, by its LABEL, not an identifier.
    ///
    /// `Tab`'s `accessibilityIdentifier` does not reach the tab-bar button —
    /// verified in the iOS 27 hierarchy, where the four buttons carry only their
    /// localized labels. Note the on-screen order is Read, Library, Settings,
    /// Search: `TabRole.search` moves Search to the trailing position regardless of
    /// where it is declared.
    ///
    /// An iPad's tabs are in the row at the top, which is not one of
    /// `app.tabBars`.
    @MainActor
    func workspaceTab(_ label: String) -> XCUIElement {
        isPad ? app.buttons[label].firstMatch : app.tabBars.buttons[label]
    }

    var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// Selects a workspace by its tab, on an iPhone and on an iPad.
    @MainActor
    func selectWorkspace(_ label: String) {
        let tab = workspaceTab(label)
        XCTAssertTrue(
            tab.waitForExistence(timeout: 15),
            "Missing workspace \(label)"
        )
        tab.tap()
        XCTAssertTrue(waitUntil { tab.isSelected },
                      "Workspace \(label) was not selected")
    }

    @MainActor
    func assertWorkspaceTabsVisible(
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for label in ["Read", "Library", "Settings", "Search"] {
            XCTAssertTrue(
                workspaceTab(label).isHittable,
                "Workspace \(label) was hidden or minimised.",
                file: file,
                line: line
            )
        }
    }

    /// Switches the Read workspace between Bible and commentary, through the
    /// `reading.mode` menu in the toolbar's leading slot.
    @MainActor
    func selectReadingMode(_ label: String) {
        let control = app.buttons["reading.mode"]
        XCTAssertTrue(
            control.waitForExistence(timeout: 15),
            "Missing the reading-mode control"
        )
        control.tap()
        let option = app.buttons[label].firstMatch
        XCTAssertTrue(
            option.waitForExistence(timeout: 15),
            "Missing reading mode \(label)"
        )
        option.tap()
    }

    /// Switches the Library workspace's section, through the `library.section`
    /// menu that occupies the navigation bar's principal slot.
    @MainActor
    func selectLibrarySection(_ label: String) {
        let control = app.buttons["library.section"]
        XCTAssertTrue(
            control.waitForExistence(timeout: 15),
            "Missing the library section control"
        )
        control.tap()
        let option = app.buttons[label].firstMatch
        XCTAssertTrue(
            option.waitForExistence(timeout: 15),
            "Missing library section \(label)"
        )
        option.tap()
    }

    /// The reader's verse numbers and where each is drawn, top to bottom.
    ///
    /// From ONE snapshot of the hierarchy, so the frames belong to the same
    /// instant. Asking each link for its frame is a query apiece, and a reader
    /// that is still settling moves between them.
    @MainActor
    func verseNumbersInTheReader() throws -> [(verse: Int, frame: CGRect)] {
        let prefix = "pslink://versemenu/"
        var found: [(verse: Int, frame: CGRect)] = []
        func collect(_ element: XCUIElementSnapshot) {
            if element.elementType == .link, element.identifier.hasPrefix(prefix),
               let verse = Int(element.identifier.dropFirst(prefix.count)) {
                found.append((verse: verse, frame: element.frame))
            }
            element.children.forEach(collect)
        }
        collect(try app.snapshot())
        return found.sorted { $0.frame.minY < $1.frame.minY }
    }

    /// The first verse number inside the reading area, and where it is, once
    /// the reader has come to rest: two looks half a second apart that agree.
    ///
    /// The reading area starts under the navigation bar. The scroll view itself
    /// runs to the top of the screen, so a row scrolled part-way out still has
    /// its number in the hierarchy, above that line.
    @MainActor
    func verseAtTheTopOfTheReader(
        timeout: TimeInterval = 10
    ) throws -> (verse: Int, origin: CGPoint)? {
        var last: (verse: Int, origin: CGPoint)?
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            let top = app.navigationBars.firstMatch.frame.maxY
            let first = try verseNumbersInTheReader()
                .first { $0.frame.minY >= top - 1 }
                .map { (verse: $0.verse, origin: $0.frame.origin) }
            if let first, let last, first.verse == last.verse,
               abs(first.origin.x - last.origin.x) <= 0.5,
               abs(first.origin.y - last.origin.y) <= 0.5 {
                return first
            }
            last = first
            Thread.sleep(forTimeInterval: 0.5)
        } while Date() < deadline
        return nil
    }

    /// Makes a bookmark folder in the Library, which must be showing its
    /// Bookmarks. `colour` is the highlight its bookmarks give their verses, by
    /// the name of its swatch (`#FF0000`).
    @MainActor
    func createFolder(named name: String, colour: String? = nil) {
        app.buttons["bookmarks.add-folder"].tap()
        let field = app.textFields["bookmarks.folder-name"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        field.typeText(name)

        // Commit the field before tapping Save, and verify the commit landed.
        //
        // Without it the folder is created under a TRUNCATED name (typing
        // "UI Drag B" persisted "UI Drag ", on every run): a SwiftUI `TextField`'s
        // binding is not necessarily current for the final keystroke until the
        // field commits, and tapping Save takes focus in the same beat.
        // `XCUIElement.value` is NOT a usable check — it reported the full text
        // while the app saved the prefix. Typing the newline commits the field;
        // the row assertion below reads the name back from the app's own list.
        field.typeText("\n")

        if let colour {
            let swatch = app.buttons[colour]
            XCTAssertTrue(swatch.waitForExistence(timeout: 15),
                          "The folder editor offers no \(colour).")
            swatch.tap()
        }
        app.buttons["bookmarks.folder-save"].tap()
        XCTAssertTrue(
            app.buttons[name].waitForExistence(timeout: 15),
            "The folder was not created as \"\(name)\" — check for a truncated "
                + "name in PSBookmarks.plist."
        )
    }

    /// Deletes leftover test folders, matched by **prefix** rather than by exact
    /// name, so a folder saved under a slightly different name cannot accumulate in
    /// `PSBookmarks.plist` and later trip the store's duplicate-name guard.
    @MainActor
    func deleteFoldersIfPresent(withPrefix prefix: String) {
        let matches = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", prefix)
        )
        // Bounded rather than `while`: a row that will not delete would
        // otherwise spin here until the test times out with no diagnosis.
        for _ in 0..<8 {
            let row = matches.firstMatch
            guard row.waitForExistence(timeout: 1) else { return }
            row.swipeLeft()

            let deleteAction = app.buttons["Delete"].firstMatch
            guard deleteAction.waitForExistence(timeout: 2) else { return }
            deleteAction.tap()

            let confirmation = app.buttons["Delete"].firstMatch
            guard confirmation.waitForExistence(timeout: 2) else { return }
            confirmation.tap()
            _ = row.waitForNonExistence(timeout: 15)
        }
    }

    /// Waits for `element` to hold the keyboard focus, or to have let go of it.
    ///
    /// Focus is what the app decides — which control is typed into — and it is
    /// there to read whether or not a software keyboard is drawn. The attribute
    /// is the one the hierarchy dump prints as "Keyboard Focused"; XCTest has no
    /// public accessor for it, hence the key.
    @MainActor
    func waitForKeyboardFocus(
        _ element: XCUIElement, _ focused: Bool, timeout: TimeInterval = 5
    ) -> Bool {
        waitUntil(timeout: timeout) {
            guard element.exists else { return false }
            let hasFocus = element.value(forKey: "hasKeyboardFocus") as? Bool
            return hasFocus == focused
        }
    }

    /// Waits for the software keyboard to be on screen, or to be off it.
    ///
    /// By FRAME, not `exists`. `exists` asks whether the element is in the
    /// hierarchy, and a keyboard that is not showing is still in it, parked
    /// below the screen. MEASURED on an iOS 27.2 simulator booted by `simctl`
    /// with no Simulator window: `Keyboard {{0, 918}, {402, 226}}` on an
    /// 874-point screen from the moment the field is tapped, not hittable, and
    /// unmoved by typing and by a scroll. Judged by `exists`, "the keyboard is
    /// up" cannot fail there and "the keyboard went away" cannot pass.
    @MainActor
    func waitForKeyboard(
        onScreen: Bool, timeout: TimeInterval = 5
    ) -> Bool {
        let keyboard = app.keyboards.firstMatch
        let screenBottom = app.windows.firstMatch.frame.maxY
        return waitUntil(timeout: timeout) {
            let isOnScreen = keyboard.exists
                && keyboard.frame.minY < screenBottom - 1
            return isOnScreen == onScreen
        }
    }

    /// Turns the device and waits for the reader to have turned with it.
    @MainActor
    func turnTheDevice(to orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        let reader = app.descendants(matching: .any)
            .matching(identifier: "reading.chapter-content").firstMatch
        XCTAssertTrue(
            waitUntil(timeout: 10) {
                guard reader.exists else { return false }
                let frame = reader.frame
                return orientation.isLandscape
                    ? frame.width > frame.height
                    : frame.height > frame.width
            },
            "The reader did not turn with the device."
        )
    }
}
