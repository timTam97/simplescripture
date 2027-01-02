import XCTest

/// The Library's sections, dictionary and bookmark folders, and Settings with
/// its About pages.
final class LibraryAndSettingsUITests: SimpleScriptureUITestCase {
    @MainActor
    func testSettingsFontPickerAndAbout() throws {
        func capture(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        selectWorkspace("Settings")
        XCTAssertTrue(
            app.navigationBars["Preferences"].waitForExistence(timeout: 15)
        )

        let font = app.buttons["settings.font"]
        let fontSheet = app.navigationBars["Font"]
        font.tap()
        XCTAssertTrue(fontSheet.waitForExistence(timeout: 15))
        let arial = app.buttons["Arial"]
        XCTAssertTrue(arial.waitForExistence(timeout: 15))
        arial.tap()
        // The sheet's own bar going is the return, and the row naming the font
        // is what shows the pick was taken. "Preferences" is no sign of either:
        // its bar is under the sheet the whole time the sheet is up.
        XCTAssertTrue(fontSheet.waitForNonExistence(timeout: 15))
        XCTAssertTrue(font.label.hasSuffix("Arial"),
                      "Settings names \"\(font.label)\" after Arial was picked.")

        // The font is saved. Put the default back, or the app goes on reading in
        // Arial after this run. Georgia is some way down a lazy list, so its row
        // is not there until the list is scrolled to it. Slowly, so that one
        // swipe moves the list less than a screen and cannot carry the row past
        // (MEASURED, iOS 27.2: 528 pt of a list 742 pt tall), and only until the
        // row is clear of the sheet's bar and the foot of the screen.
        // `isHittable` is not that test: it was true of the row while it sat
        // under the bar.
        font.tap()
        XCTAssertTrue(fontSheet.waitForExistence(timeout: 15))
        let georgia = app.buttons["Georgia"]
        let screenBottom = app.windows.firstMatch.frame.maxY
        func georgiaIsInTheClear() -> Bool {
            georgia.exists
                && georgia.frame.minY >= fontSheet.frame.maxY
                && georgia.frame.maxY <= screenBottom
        }
        var inTheClear = georgiaIsInTheClear()
        for _ in 0..<4 where !inTheClear {
            app.swipeUp(velocity: .slow)
            inTheClear = georgiaIsInTheClear()
        }
        XCTAssertTrue(inTheClear,
                      "Scrolling the font list did not bring Georgia up.")
        georgia.tap()
        XCTAssertTrue(fontSheet.waitForNonExistence(timeout: 15))
        XCTAssertTrue(font.label.hasSuffix("Georgia"),
                      "The font was left on \"\(font.label)\".")

        app.buttons["workspace.settings.about"].tap()
        XCTAssertTrue(app.navigationBars["About"].waitForExistence(timeout: 15))
        XCTAssertTrue(
            app.descendants(matching: .any)["about.header"]
                .waitForExistence(timeout: 15)
        )
        capture("SimpleScripture About")
        app.buttons["about.acknowledgements"].tap()
        XCTAssertTrue(
            app.navigationBars["Credits & licenses"].waitForExistence(timeout: 15)
        )
        capture("SimpleScripture Credits")
        app.buttons["about.notice.gpl"].tap()
        let license = app.scrollViews["about.document.gpl"]
        XCTAssertTrue(license.waitForExistence(timeout: 15))
        XCTAssertTrue(
            license.staticTexts.containing(NSPredicate(
                format: "label CONTAINS %@", "GNU GENERAL PUBLIC LICENSE"
            )).firstMatch.waitForExistence(timeout: 15)
        )
        capture("SimpleScripture GPL")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["about.notice.Robinson"].tap()
        let robinson = app.scrollViews["about.document.Robinson"]
        XCTAssertTrue(robinson.waitForExistence(timeout: 15))
        capture("SimpleScripture Robinson")
        let ccLink = app.buttons["about.robinson.license"]
        for _ in 0..<6 {
            if ccLink.isHittable { break }
            robinson.swipeUp()
        }
        XCTAssertTrue(ccLink.isHittable)
        ccLink.tap()
        XCTAssertTrue(
            app.scrollViews["about.document.cc-by-sa"].waitForExistence(timeout: 15)
        )
        capture("SimpleScripture Creative Commons")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["about.notice.ezra"].tap()
        let ezra = app.scrollViews["about.document.ezra"]
        XCTAssertTrue(ezra.waitForExistence(timeout: 15))
        XCTAssertTrue(
            ezra.staticTexts.containing(NSPredicate(
                format: "label CONTAINS %@", "MIT/X11"
            )).firstMatch.waitForExistence(timeout: 15)
        )
        capture("SimpleScripture Ezra")
    }

    @MainActor
    func testLibrarySectionsSwitch() throws {
        selectWorkspace("Library")
        XCTAssertTrue(app.buttons["bookmarks.add-folder"].waitForExistence(timeout: 15))

        selectLibrarySection("History")
        XCTAssertTrue(app.buttons["history.clear"].waitForExistence(timeout: 15))
        // History is a workspace section, so there is no Close button.
        XCTAssertFalse(app.buttons["history.close"].exists)

        selectLibrarySection("Dictionary")
        XCTAssertTrue(
            waitUntil { dictionarySearchField.exists }
        )
        XCTAssertTrue(app.segmentedControls["dictionary.tab"].exists)

        selectLibrarySection("Bookmarks")
        XCTAssertTrue(
            app.buttons["bookmarks.add-folder"].waitForExistence(timeout: 15)
        )
    }

    @MainActor
    func testLibraryOpensToTheSectionChosenInSettings() throws {
        app.terminate()
        app.launchArguments += ["-librarySectionPreference", "history"]
        app.launch()

        selectWorkspace("Library")
        XCTAssertTrue(app.buttons["history.clear"].waitForExistence(timeout: 15))

        selectWorkspace("Settings")
        let picker = app.buttons["settings.library-section"]
        XCTAssertTrue(picker.waitForExistence(timeout: 15))
        picker.tap()
        let dictionary = app.buttons["Dictionary"].firstMatch
        XCTAssertTrue(dictionary.waitForExistence(timeout: 15))
        dictionary.tap()

        selectWorkspace("Library")
        XCTAssertTrue(
            waitUntil { dictionarySearchField.exists }
        )

        // The choice is saved. Put the default back, or the app goes on opening
        // its Library on the dictionary after this run: the launch argument
        // decides what this run reads, not what it writes.
        selectWorkspace("Settings")
        picker.tap()
        let bookmarks = app.buttons["Bookmarks"].firstMatch
        XCTAssertTrue(bookmarks.waitForExistence(timeout: 15))
        bookmarks.tap()
        XCTAssertTrue(picker.label.hasSuffix("Bookmarks"),
                      "The Library section was left on \"\(picker.label)\".")
    }

    /// A dictionary entry left open in the Library follows a font size changed
    /// in Settings.
    ///
    /// The Library is a persistent workspace, so the entry is still up when the
    /// reader comes back from Settings. Whether it is redrawn in the new size is
    /// SwiftUI's invalidation, which no unit test can see.
    ///
    /// The entry follows because its body reads the font settings
    /// (`Style.current(observing:)`); coming back to the tab rebuilds nothing.
    /// MEASURED (iOS 27.2): with that read in place the line goes from 16 pt
    /// tall to 41. With the style read from `UserDefaults` instead, it was 16 pt
    /// at size 10 and still 16 pt at 36, and this failed.
    ///
    /// Judged by the height of a line of the entry that fits on one line at
    /// either size. From the bottom of the slider, where an entry is drawn at its
    /// 14 pt floor, to the top, 36 pt.
    ///
    /// No `-fontSizePreference` argument: it would shadow every size this run
    /// sets, and the entry could not change. The size is therefore saved, and
    /// put back in a teardown block, which runs when the test fails as well.
    /// Picking the lexicon is saved too (`lastDictionary`), and stays: it is
    /// where the Library's dictionary next opens, as the chapter is for the
    /// reader.
    @MainActor
    func testOpenDictionaryEntryFollowsAFontSizeChange() throws {
        selectWorkspace("Settings")
        let slider = app.sliders["settings.font-size"]
        XCTAssertTrue(slider.waitForExistence(timeout: 15))
        let savedSize = try XCTUnwrap(
            (slider.value as? String).flatMap { Int($0) },
            "The font size slider does not say what size it is on."
        )
        addTeardownBlock { @MainActor [self] in
            self.selectWorkspace("Settings")
            self.setFontSize(savedSize)
        }
        setFontSize(10)

        selectWorkspace("Library")
        selectLibrarySection("Dictionary")
        let lists = app.segmentedControls["dictionary.tab"]
        XCTAssertTrue(lists.waitForExistence(timeout: 15))
        lists.buttons["Hebrew"].tap()
        let row = app.buttons["dictionary.row.H1"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let entryBar = app.navigationBars["H1"]
        XCTAssertTrue(entryBar.waitForExistence(timeout: 15))
        // H1, "ab": "A primitive word; father…". The first clause is a line of
        // its own in the entry.
        let line = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "primitive word")
        ).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 15))
        let smallHeight = line.frame.height

        selectWorkspace("Settings")
        setFontSize(36)
        selectWorkspace("Library")
        XCTAssertTrue(
            entryBar.waitForExistence(timeout: 15),
            "The entry did not stay open across a visit to Settings."
        )
        let outcome = waitUntil {
            line.exists && line.frame.height > smallHeight * 1.5
        }
        let height = line.exists ? "\(line.frame.height)" : "nothing"
        XCTAssertTrue(
            outcome,
            "The open entry's line was \(smallHeight) pt tall with the font size "
                + "at 10 and is \(height) pt tall after it was set to 36."
        )
    }

    @MainActor
    func testBookmarkFolderCrudAndReordering() throws {
        let firstName = "UI Drag A"
        let secondName = "UI Drag B"

        selectWorkspace("Library")
        // Prefix sweep, not two exact names: it also collects any truncated
        // leftover ("UI Drag ") from an earlier interrupted or raced run.
        deleteFoldersIfPresent(withPrefix: "UI Drag")
        defer {
            deleteFoldersIfPresent(withPrefix: "UI Drag")
        }

        createFolder(named: firstName)
        createFolder(named: secondName)

        let first = app.buttons[firstName]
        let second = app.buttons[secondName]
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        XCTAssertTrue(second.waitForExistence(timeout: 15))
        XCTAssertGreaterThan(second.frame.minY, first.frame.minY)

        // Slowly, and held over its new place before the finger lifts. Dragged at
        // the usual speed and let go at once, the row was picked up and put back
        // where it was on Xcode Cloud: the finger had gone before the list had
        // drawn it anywhere else (build 50, 2026-12-30).
        second.press(
            forDuration: 1, thenDragTo: first,
            withVelocity: .slow, thenHoldForDuration: 1
        )

        XCTAssertTrue(
            waitUntil(timeout: 15) { second.frame.minY < first.frame.minY },
            "The drag did not put the second folder above the first."
        )
    }

    // MARK: - Helpers

    /// Moves the font-size slider in Settings to `size`, and checks it got there.
    ///
    /// By drags of our own, each held still before the finger lifts, and not by
    /// `adjust(toNormalizedSliderPosition:)`, which lets go as it arrives. On
    /// Xcode Cloud, aimed at the top of the range, that left the slider on 33 of
    /// 36 six times in six: the finger had lifted before the last of its moves
    /// was taken (build 50, 2026-12-30).
    ///
    /// An end is reached by a drag past it, in one. Any other size is come to
    /// from the end further from it, which keeps the drag long: one of a step or
    /// two can leave the thumb where it is. Where a drag lands is a step or two out
    /// and not always the same way (MEASURED, iOS 27.3: aimed at 20 from 36 it
    /// landed on 20 and on 21, and aimed at 19, on 19 and on 20). So a miss moves
    /// the aim by what it missed by, and once one aim has fallen short and another
    /// gone over, the next is halfway between them.
    @MainActor
    private func setFontSize(_ size: Int) {
        let slider = app.sliders["settings.font-size"]
        XCTAssertTrue(slider.waitForExistence(timeout: 15))
        func reading() -> Int? {
            (slider.value as? String).flatMap { Int($0) }
        }
        /// Drags the thumb to where it stands for `target`, which can be past
        /// either end of the slider's 10 to 36.
        func drag(to target: Double) {
            guard let current = reading() else { return }
            let frame = slider.frame
            // The thumb stays inside the slider, so its middle stops short of
            // the slider's ends by half its width.
            let inset: CGFloat = 19
            func place(_ size: Double) -> XCUICoordinate {
                let along = CGFloat((size - 10) / 26) * (frame.width - 2 * inset)
                return app.coordinate(withNormalizedOffset: .zero).withOffset(
                    CGVector(dx: frame.minX + inset + along, dy: frame.midY)
                )
            }
            place(Double(current)).press(
                forDuration: 0.1, thenDragTo: place(target),
                withVelocity: .default, thenHoldForDuration: 0.5
            )
        }
        let pastTheBottom = 7.0, pastTheTop = 39.0
        switch size {
        case 10: drag(to: pastTheBottom)
        case 36: drag(to: pastTheTop)
        default:
            var aim = Double(size)
            var short: Double?
            var over: Double?
            for _ in 0..<6 where reading() != size {
                drag(to: size - 10 < 36 - size ? pastTheTop : pastTheBottom)
                drag(to: aim)
                guard let landed = reading() else { break }
                if landed < size { short = max(short ?? aim, aim) }
                if landed > size { over = min(over ?? aim, aim) }
                if let short, let over {
                    aim = (short + over) / 2
                } else {
                    aim += Double(size - landed)
                }
            }
        }
        XCTAssertEqual(reading(), size,
                       "The font size slider could not be put on \(size).")
    }
}
