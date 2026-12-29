import XCTest

/// Where the reader rests: after a pick in the reference picker, a drag, a
/// rotation, a relaunch, and a tap on the Read tab.
final class ReaderPositionUITests: SimpleScriptureUITestCase {
    /// Choosing book, chapter and verse in the reference picker closes it and
    /// moves the reader to that verse.
    ///
    /// The reader starts in another chapter, so the choice has to move it, and
    /// the verse is one that does not open its chapter in either layout: flowing,
    /// the reader rests on the paragraph a chosen verse is in, and Genesis 1:10
    /// is in the third (verses 9-13).
    ///
    /// Judged by where that text is: the row, or the paragraph, holding verse 10
    /// starts at the top of the reading area. Not by the verse's number being
    /// there, which it is wherever the reader rests. MEASURED (iOS 27.2, flowing,
    /// 18 pt): at the top of Genesis 1 it is in the hierarchy and on screen, 769 pt
    /// down an 874 pt one.
    @MainActor
    func testReferencePickerSelectsVerse() throws {
        // setUp leaves the app in the Read workspace, in the Bible.
        selectGenesisChapter(3)

        let referenceButton = app.buttons["reading.reference-picker"]
        referenceButton.tap()

        XCTAssertTrue(
            app.navigationBars["Select Book"].waitForExistence(timeout: 5)
        )
        let genesis = app.buttons["reference.book.Gen"]
        XCTAssertTrue(genesis.waitForExistence(timeout: 5))
        genesis.tap()

        XCTAssertTrue(app.navigationBars["Genesis"].waitForExistence(timeout: 5))
        let chapter = app.buttons["reference.chapter.1"]
        XCTAssertTrue(chapter.waitForExistence(timeout: 5))
        chapter.tap()

        let versePage = app.navigationBars["Genesis 1"]
        XCTAssertTrue(versePage.waitForExistence(timeout: 5))
        let verse = app.buttons["reference.verse.10"]
        XCTAssertTrue(verse.waitForExistence(timeout: 5))
        verse.tap()

        // The verse page's own bar. "Select Book" went two pushes ago.
        XCTAssertTrue(
            versePage.waitForNonExistence(timeout: 5),
            "Choosing a verse did not close the reference picker."
        )
        // The label is the chapter the reader is in. The value is the title,
        // which carries the verse, and is not asserted on.
        let chosenText = app.staticTexts.containing(
            .link, identifier: "pslink://versemenu/10"
        ).firstMatch
        let readingAreaTop = app.navigationBars.firstMatch.frame.maxY
        let landed = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                referenceButton.label == "Genesis 1"
                    && chosenText.exists
                    && abs(chosenText.frame.minY - readingAreaTop) <= 10
            },
            object: nil
        )
        let outcome = XCTWaiter().wait(for: [landed], timeout: 5)
        let rest = chosenText.exists
            ? "starts at y \(chosenText.frame.minY)" : "is not in the hierarchy"
        XCTAssertEqual(
            outcome, .completed,
            "After Genesis 1:10 was chosen the reader is in \(referenceButton.label) "
                + "and the text holding verse 10 \(rest); the reading area starts "
                + "at y \(readingAreaTop)."
        )
    }

    /// Flowing prose still tracks the exact inline verse at the viewport top.
    ///
    /// Genesis 1's first paragraph contains verses 1-5 in one `Text`. A drag that
    /// stays inside that paragraph leaves a row-level tracker stuck at verse 1;
    /// the per-verse text-layout tracker must move the reference on, and to the
    /// verse whose text is on the line now at the top.
    ///
    /// The test brings its own chapter and its own layout. It used to start
    /// wherever the test before it had left the reader, and with Verse Per Line
    /// on — an absent key reads as on — every verse is a row of its own, so it
    /// passed without going near the text-layout tracker.
    ///
    /// The drag is held still before the finger lifts, so the reader moves the
    /// drag's own length and no further. MEASURED (iOS 27.2, iPhone 18 Pro, 18 pt):
    /// let go while moving, a drag of 149 pt coasted to 332 pt, past the foot of
    /// the paragraph (304 pt tall), and the reference read verse 6 — the first
    /// verse of the next ROW, which a row-level tracker reports just the same.
    @MainActor
    func testFlowingReaderTracksTheVisibleVerseWithinAParagraph() throws {
        app.terminate()
        app.launchArguments += [
            "-strongsPreference_KJV", "NO",
            "-morphPreference_KJV", "NO",
            "-footnotesPreference_KJV", "NO",
            "-vplPreference_KJV", "NO",
            "-fontSizePreference", "18",
        ]
        app.launch()
        // A launch always starts in the Read workspace, in the Bible.
        let reference = app.buttons["reading.reference-picker"]
        XCTAssertTrue(
            reference.waitForExistence(timeout: 20),
            "SimpleScripture did not finish initialization."
        )
        selectGenesisChapter(1)

        let reader = app.descendants(matching: .any)
            .matching(identifier: "reading.chapter-content")
            .firstMatch
        let firstParagraph = app.staticTexts.containing(
            .link, identifier: "pslink://versemenu/1"
        ).firstMatch
        XCTAssertTrue(firstParagraph.waitForExistence(timeout: 5))
        XCTAssertTrue(
            firstParagraph.links["pslink://versemenu/2"].exists,
            "The reader is not in flowing prose."
        )
        let initialValue = try XCTUnwrap(reference.value as? String)

        let start = reader.coordinate(
            withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)
        )
        let end = start.withOffset(CGVector(dx: 0, dy: -200))
        start.press(
            forDuration: 0.05, thenDragTo: end,
            withVelocity: .slow, thenHoldForDuration: 0.5
        )

        let advanced = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                (reference.value as? String) != initialValue
            },
            object: nil
        )
        wait(for: [advanced], timeout: 10)
        XCTAssertNotEqual(reference.value as? String, initialValue)

        // The reading area starts under the navigation bar, and the tracker reads
        // the line 1 pt into it (MEASURED: a paragraph whose top was 0.4 pt below
        // the bar had already taken the reference).
        let topLine = app.navigationBars.firstMatch.frame.maxY + 1
        XCTAssertGreaterThan(
            firstParagraph.frame.maxY, topLine,
            "The drag left the first paragraph, so the row it landed in "
                + "accounts for the new reference without the inline tracker."
        )

        // The verse in the reference has text on that line: its number is on the
        // line or above it, and the next verse's number is on it or below. A
        // number in mid-line shares the line with the end of the verse before,
        // and either may be named; a verse wholly above or below may not. The
        // frames are the lines': a number's frame is as tall as the line it is
        // on. MEASURED with the fragments recorded at twice their depth, as they
        // once were: the reference read verse 2 with verse 4 on the line.
        func verseInTheReference() -> Int? {
            (reference.value as? String)?.split(separator: ":").last
                .flatMap { Int($0) }
        }
        func isOnTheTopLine(_ verse: Int) -> Bool {
            let number = app.links["pslink://versemenu/\(verse)"]
            let next = app.links["pslink://versemenu/\(verse + 1)"]
            guard number.exists, next.exists else { return false }
            return number.frame.minY <= topLine + 1.5
                && next.frame.maxY > topLine - 1.5
        }
        let named = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                verseInTheReference().map(isOnTheTopLine) ?? false
            },
            object: nil
        )
        let outcome = XCTWaiter().wait(for: [named], timeout: 5)
        let numbers = (1...6).map { verse -> String in
            let number = app.links["pslink://versemenu/\(verse)"]
            return "\(verse) at y \(number.exists ? "\(number.frame.minY)" : "?")"
        }
        XCTAssertEqual(
            outcome, .completed,
            "The reference reads \(reference.value as? String ?? "nothing") with "
                + "the top line at y \(topLine); the verse numbers are "
                + numbers.joined(separator: ", ") + "."
        )
    }

    /// Turning the phone leaves the reader on the verse it was on, there and back.
    ///
    /// Only a rotation on a device can answer this. A width change re-wraps every
    /// row, so the offset the reader held names different text afterwards, and
    /// the reader re-anchors on the verse at its top instead
    /// (`ReaderPaneModel.restoreAfterSizeChange`). The unit test for that proves
    /// what the model tells `ScrollPosition`; where the scroll view comes to rest
    /// once the system has resized it is measured here.
    ///
    /// The position is reached by finger, so the verse is one the view reported
    /// and the row at the top is scrolled part-way out. MEASURED (iOS 27.2,
    /// iPhone 18 Pro, 18 pt): three drags leave verse 15 with 68 pt of its row
    /// under the navigation bar and verse 16 the first whole verse. Turned, verse
    /// 15's number rests 0.1 pt above the bar's bottom edge, in landscape and
    /// back in portrait, and the same on each of three turns there and back.
    /// That snap to the top of the row being read is why the verse before the
    /// first whole one is accepted, and no other.
    ///
    /// With the offset replayed, as it used to be, landscape came to rest with
    /// verse 27 the first whole verse, eleven on: portrait's 1278 pt names verse
    /// 26 in a chapter whose rows are half as tall.
    ///
    /// Judged by the verse numbers, not by the reference in the navigation bar.
    @MainActor
    func testRotatingTheReaderKeepsTheVerseBeingRead() throws {
        // Registered before anything turns: a failure must not leave the device
        // on its side for every test after this one.
        addTeardownBlock { @MainActor in
            XCUIDevice.shared.orientation = .portrait
        }
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments += [
            "-strongsPreference_KJV", "NO",
            "-morphPreference_KJV", "NO",
            "-footnotesPreference_KJV", "NO",
            "-vplPreference_KJV", "YES",
            "-fontSizePreference", "18",
            // Rotation Lock is a saved setting, and a locked app does not turn.
            "-rotationLockedPosition", "0",
        ]
        app.launch()
        selectWorkspace("Read")
        selectReadingMode("Bible")
        selectGenesisChapter(1)
        XCTAssertTrue(app.links["pslink://versemenu/1"].waitForExistence(timeout: 5))

        dragTheReaderUp(times: 3)
        let reading = try XCTUnwrap(
            try verseAtTheTopOfTheReader(),
            "The reader shows no verse number after scrolling."
        )
        XCTAssertGreaterThan(
            reading.verse, 5,
            "The drags did not take the reader into the chapter, so there is "
                + "no position for a rotation to lose."
        )

        turnTheDevice(to: .landscapeLeft)
        let onItsSide = try XCTUnwrap(
            try verseAtTheTopOfTheReader(),
            "The reader shows no verse number in landscape."
        )
        XCTAssertTrue(
            (reading.verse - 1...reading.verse).contains(onItsSide.verse),
            "Verse \(reading.verse) was the first whole verse in the reader; "
                + "turned to landscape, verse \(onItsSide.verse) is."
        )

        turnTheDevice(to: .portrait)
        let upright = try XCTUnwrap(
            try verseAtTheTopOfTheReader(),
            "The reader shows no verse number back in portrait."
        )
        XCTAssertTrue(
            (reading.verse - 1...reading.verse).contains(upright.verse),
            "Verse \(reading.verse) was the first whole verse in the reader; "
                + "turned to landscape and back, verse \(upright.verse) is."
        )
        XCTAssertEqual(
            upright.origin.x, reading.origin.x, accuracy: 1,
            "The chapter came back from landscape shifted sideways."
        )
    }

    /// A position restored at launch keeps its side gutter when the app is left
    /// and come back to, launch after launch.
    ///
    /// The restore hands SwiftUI a scroll offset. Left in the scroll position
    /// after the scroll view had gone to it, the offset was applied again
    /// whenever the content size changed, and as a RAW content offset: the
    /// chapter one top inset further on and flush against the left screen edge.
    /// The reader saved that as its position, so the next launch started from it
    /// and moved on again. The lazy rows are re-measured when the app goes to
    /// the background, and on the first accessibility read of the reader — which
    /// any query here is. So nothing is asked of the app between a launch and
    /// leaving it, and the look that follows is the first. MEASURED (iOS 27.3,
    /// iPhone 18 Pro) without the fix: the paragraph at x 0 after the first
    /// relaunch, where the gutter puts it at x 16.
    ///
    /// Flowing, because with a row per verse a launch goes to the saved verse and
    /// hands SwiftUI no offset (`testARelaunchOpensOnTheVerseBeingRead`). And the
    /// reader is dragged on into the paragraph before the first launch. Left at
    /// its top, the moved page shows a later verse than the one saved, the launch
    /// goes back to the paragraph's row for it, and the gutter comes back with
    /// that: the test passed with the offset left in.
    ///
    /// For an iPhone. On an iPad Pro 11-inch (M5) it passes with the offset left in
    /// too.
    ///
    /// Judged by the gutter. The raw offset moves the text sideways and down
    /// together, so a paragraph standing at the gutter is a reader that was not
    /// moved by it. WHICH verse the restore lands on is not asserted, beyond its
    /// being one deep in the chapter: under XCUITest about one launch in seven
    /// issues the restore before the scroll view's first layout and lands some
    /// two verses further on (MEASURED: 2 of 14 launches, one with the fix and
    /// one without). That is another defect, and it would fail this test for the
    /// wrong reason.
    @MainActor
    func testARestoredPositionKeepsItsGutterWhenTheAppIsLeft() throws {
        relaunchWithMarkersOff(
            app.launchArguments, versePerLine: false, headings: false
        )
        // Its paragraph is verses 9 to 13. The next one is too near the end of
        // the chapter for an iPad's page to bring it to the top.
        selectGenesisChapter(1, verse: 9)
        XCTAssertTrue(app.links["pslink://versemenu/9"].waitForExistence(timeout: 5))
        let picked = try XCTUnwrap(
            try verseAtTheTopOfTheReader(),
            "The reader shows no verse number after picking Genesis 1:9."
        )
        XCTAssertEqual(
            picked.verse, 9,
            "Picking Genesis 1:9 did not put it at the top of the reader, so "
                + "there is no position deep in the chapter to restore."
        )
        // Held still before it lifts, so that it does not coast.
        let reader = app.descendants(matching: .any)
            .matching(identifier: "reading.chapter-content")
            .firstMatch
        let finger = reader.coordinate(
            withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)
        )
        finger.press(
            forDuration: 0.05,
            thenDragTo: finger.withOffset(CGVector(dx: 0, dy: -260)),
            withVelocity: .slow, thenHoldForDuration: 0.5
        )
        let left = try XCTUnwrap(
            try verseAtTheTopOfTheReader(),
            "The reader shows no verse number after the drag."
        )
        XCTAssertGreaterThan(
            left.verse, 9,
            "The drag did not move the reader into the paragraph."
        )

        /// The left edge of the paragraph that has `verse` in it.
        @MainActor func leftEdge(ofTheParagraphWith verse: Int) -> CGFloat {
            app.staticTexts.containing(
                .link, identifier: "pslink://versemenu/\(verse)"
            ).firstMatch.frame.minX
        }
        let gutter = leftEdge(ofTheParagraphWith: left.verse)
        XCTAssertGreaterThan(
            gutter, 8,
            "The text stands at the screen edge before anything is restored, so "
                + "there is no gutter to lose."
        )

        // Twice: the moved position was saved, and the second launch began there.
        for launch in 1...2 {
            app.terminate()
            app.launch()
            XCTAssertTrue(
                app.wait(for: .runningForeground, timeout: 20),
                "SimpleScripture did not reach the foreground."
            )
            // Time for the restore to land, with nothing asked of the app.
            Thread.sleep(forTimeInterval: 3)
            XCUIDevice.shared.press(.home)
            Thread.sleep(forTimeInterval: 3)
            app.activate()
            XCTAssertTrue(
                app.wait(for: .runningForeground, timeout: 20),
                "SimpleScripture did not come back to the foreground."
            )

            let restored = try XCTUnwrap(
                try verseAtTheTopOfTheReader(),
                "The reader shows no verse number after relaunch \(launch)."
            )
            XCTAssertGreaterThan(
                restored.verse, 5,
                "Relaunch \(launch) opened at the top of the chapter, so no "
                    + "position was restored and nothing here was tested."
            )
            let edge = leftEdge(ofTheParagraphWith: restored.verse)
            XCTAssertEqual(
                edge, gutter, accuracy: 1,
                "After relaunch \(launch) and a trip to the Home Screen, the "
                    + "paragraph being read is at x \(edge) where the gutter put it "
                    + "at \(gutter): the restored offset was applied again as a raw "
                    + "content offset."
            )
        }
    }

    /// A launch opens on the verse that was being read, deep in a long chapter,
    /// and it is still there when the app is left and come back to.
    ///
    /// Issue #49. The launch went to a saved offset, and the lazy stack counted
    /// the rows above it at estimated heights. MEASURED here (2026-12-29, iOS
    /// 27.3, iPhone 18 Pro) before the fix: Numbers 7:60 opened on 54. On an iPad
    /// Pro 11-inch (M5) it opened on 39 in 3 runs of 9, and on 60 in the rest.
    ///
    /// Each look at the page is an accessibility read, and the first one has the
    /// lazy stack measure every row. The verse has to stay at the top through
    /// that: with its row asked for again only once, the reader went from 60 to 24
    /// here, on the iPad, in 2 runs of 9.
    ///
    /// The verse comes by a link, so this runs on an iPad too, and it is one a
    /// tall page can still bring to the top: the chapter goes on for more than a
    /// page after it.
    @MainActor
    func testARelaunchOpensOnTheVerseBeingRead() throws {
        relaunchWithMarkersOff(
            app.launchArguments, versePerLine: true, headings: false
        )
        // Launches the app again with the link.
        app.open(URL(string: "sword://Bible/Numbers%207:60")!)
        XCTAssertTrue(app.links["pslink://versemenu/60"].waitForExistence(timeout: 20))
        let reading = try XCTUnwrap(verseAtTheTopOfTheReader())
        XCTAssertEqual(reading.verse, 60, "The link did not open on its verse.")

        // Twice: what the first launch saves is where the second one starts.
        for launch in 1...2 {
            app.terminate()
            app.launch()
            XCTAssertTrue(app.buttons["reading.reference-picker"].waitForExistence(timeout: 20))
            for place in ["Launched", "Come back to"] {
                let restored = try XCTUnwrap(verseAtTheTopOfTheReader())
                XCTAssertEqual(restored.verse, 60, "\(place), launch \(launch)")
                XCTAssertEqual(restored.origin.y, reading.origin.y, accuracy: 2)
                XCTAssertEqual(restored.origin.x, reading.origin.x, accuracy: 1,
                               "\(place), launch \(launch): off the page's gutter.")
                guard place == "Launched" else { continue }
                XCUIDevice.shared.press(.home)
                XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10)
                                  || app.state == .runningBackgroundSuspended)
                app.activate()
                XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
            }
        }
    }

    /// The commentary comes back, after a relaunch, to the record that was being
    /// read.
    ///
    /// Issue #49, its other half: a commentary's place is an offset still, since
    /// a record can be many screens long, and that offset was in another record.
    /// MEASURED here (2026-12-29, iOS 27.3, iPhone 18 Pro) before the fix: MHCC
    /// left at its record for Romans 8:26 came back on the one for 18, in both
    /// launches. On an iPad Pro 11-inch (M5) it passed before the fix as well.
    ///
    /// A launch starts in the Bible, so the commentary is restored when it is
    /// switched to.
    @MainActor
    func testTheCommentaryComesBackToTheRecordBeingRead() throws {
        relaunchWithMarkersOff(
            app.launchArguments, versePerLine: true, headings: false
        )
        app.open(URL(string: "sword://Bible/Romans%208:26?type=commentary")!)
        // MHCC's record for Romans 8:26-27.
        let record = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@",
                        "Though the infirmities of Christians")
        ).firstMatch
        XCTAssertTrue(record.waitForExistence(timeout: 20))
        let gutter = record.frame.minX

        for launch in 1...2 {
            app.terminate()
            app.launch()
            XCTAssertTrue(app.buttons["reading.reference-picker"].waitForExistence(timeout: 20))
            selectReadingMode("Commentary")
            let isBeingRead = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in
                    let top = self.app.navigationBars.firstMatch.frame.maxY
                    return record.exists && record.frame.minY <= top + 10
                        && record.frame.maxY > top
                },
                object: nil
            )
            let outcome = XCTWaiter().wait(for: [isBeingRead], timeout: 5)
            XCTAssertEqual(
                outcome, .completed,
                "Launch \(launch): the record for verse 26 "
                    + (record.exists ? "is at \(record.frame)" : "is not in the hierarchy")
            )
            guard record.exists else { return }
            XCTAssertEqual(record.frame.minX, gutter, accuracy: 1,
                           "Launch \(launch): off the page's gutter.")
        }
    }

    /// A tap on the Read tab while it is selected takes the pane on screen to
    /// the top of its chapter, the commentary included, and leaves the other
    /// pane where it was.
    ///
    /// Issue #31. The system's own scroll to the top went to one scroll view,
    /// the Bible's, whichever pane showed: with the commentary on screen the
    /// tap moved nothing there and took the hidden Bible to the top instead.
    /// MEASURED (2026-11-21, iOS 27.2, iPhone 18 Pro, 18 pt) before the fix:
    /// the commentary stayed on record 14 through two taps, and the Bible, left
    /// on verse 14, came back on verse 1. This test failed there at the summary.
    ///
    /// The Bible's own tap is checked last, after the round trip through the
    /// commentary: there, with the panes reordered and only the system's scroll
    /// to move it, it came to rest 33 pt short, verse 1's first line behind the
    /// bar.
    ///
    /// The top of a commentary chapter is its summary, above record 1. Judged
    /// by where the text is, not by the reference in the navigation bar.
    @MainActor
    func testReselectingReadReturnsThePaneOnScreenToTheTopOfItsChapter() throws {
        relaunchWithMarkersOff(
            app.launchArguments, versePerLine: true, headings: false
        )
        selectGenesisChapter(1, verse: 14)
        XCTAssertEqual(
            try verseAtTheTopOfTheReader()?.verse, 14,
            "Picking Genesis 1:14 did not put it at the top of the reader, so "
                + "there is no place in the Bible for the commentary's tap to keep."
        )

        selectReadingMode("Commentary")
        let readingAreaTop = app.navigationBars.firstMatch.frame.maxY
        // MHCC's record for Genesis 1:14-19, and the chapter's summary above
        // record 1.
        let record14 = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@",
                        "the creation of the sun, moon, and stars")
        ).firstMatch
        let summary = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@",
                        "Genesis is a name taken from the Greek")
        ).firstMatch
        func isAtTheTop(_ text: XCUIElement) -> Bool {
            text.exists && abs(text.frame.minY - readingAreaTop) <= 10
        }
        func rest(of text: XCUIElement) -> String {
            text.exists ? "starts at y \(text.frame.minY)" : "is not in the hierarchy"
        }
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in isAtTheTop(record14) },
                object: nil
            )], timeout: 5),
            .completed,
            "The commentary did not open on the record for verse 14, so there "
                + "is nothing for the tap to move: it \(rest(of: record14)) with "
                + "the reading area starting at y \(readingAreaTop)."
        )

        selectWorkspace("Read")
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in isAtTheTop(summary) },
                object: nil
            )], timeout: 5),
            .completed,
            "Tapping the selected Read tab did not take the commentary to the "
                + "top of Genesis 1: its summary \(rest(of: summary)) and the "
                + "record for verse 14 \(rest(of: record14)), with the reading "
                + "area starting at y \(readingAreaTop)."
        )

        selectReadingMode("Bible")
        XCTAssertEqual(
            try verseAtTheTopOfTheReader()?.verse, 14,
            "The commentary's tap moved the Bible, which was not on screen."
        )

        selectWorkspace("Read")
        let top = try XCTUnwrap(
            try verseAtTheTopOfTheReader(),
            "The reader shows no verse number after the Bible's tap."
        )
        XCTAssertEqual(
            top.verse, 1,
            "Tapping the selected Read tab did not take the Bible to the top "
                + "of the chapter."
        )
        XCTAssertEqual(
            top.origin.y, readingAreaTop, accuracy: 1,
            "Verse 1 is not at the top of the reading area after the Bible's tap."
        )
    }

    /// Turning the device at the top of a commentary chapter leaves its summary
    /// there, there and back.
    ///
    /// Issue #42. The summary and the record under it are both verse 1, and the
    /// turn went to the record. MEASURED (2026-12-29, iOS 27.3, iPhone 18 Pro,
    /// 18 pt) before the fix: the summary of Genesis 1 ended at the navigation
    /// bar's foot, all 497 pt of it scrolled off.
    ///
    /// The top is reached by paging back into the chapter. The chapter comes by a
    /// link, and the chevrons are in the navigation bar on an iPad too, so this
    /// runs on either.
    @MainActor
    func testTurningTheDeviceAtTheTopOfTheCommentaryKeepsItsSummary() throws {
        addTeardownBlock { @MainActor in
            XCUIDevice.shared.orientation = .portrait
        }
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        // Rotation Lock is a saved setting, and a locked app does not turn.
        relaunchWithMarkersOff(
            app.launchArguments + ["-rotationLockedPosition", "0"],
            versePerLine: true, headings: false
        )
        // Launches the app again with the link.
        app.open(URL(string: "sword://Bible/Genesis%202:4?type=commentary")!)
        let reference = app.buttons["reading.reference-picker"]
        XCTAssertTrue(reference.wait(for: \.label, toEqual: "Genesis 2", timeout: 20))
        app.buttons["reading.previous-chapter"].tap()
        XCTAssertTrue(reference.wait(for: \.label, toEqual: "Genesis 1", timeout: 5))

        let summary = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@",
                        "Genesis is a name taken from the Greek")
        ).firstMatch
        @MainActor func assertAtTheTop(_ place: String) {
            let atTheTop = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in
                    summary.exists && abs(
                        summary.frame.minY - self.app.navigationBars.firstMatch.frame.maxY
                    ) <= 10
                },
                object: nil
            )
            let outcome = XCTWaiter().wait(for: [atTheTop], timeout: 5)
            let rest = summary.exists
                ? "starts at y \(summary.frame.minY)" : "is not in the hierarchy"
            XCTAssertEqual(
                outcome, .completed,
                "\(place), the summary \(rest), with the reading area starting at y "
                    + "\(app.navigationBars.firstMatch.frame.maxY)."
            )
        }
        assertAtTheTop("Paged into Genesis 1")
        turnTheDevice(to: .landscapeLeft)
        assertAtTheTop("Turned to landscape")
        turnTheDevice(to: .portrait)
        assertAtTheTop("Turned back to portrait")
    }
}
