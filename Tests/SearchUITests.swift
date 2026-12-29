import XCTest

/// The Search workspace: results, the keyboard, the header's count, and
/// opening a result in the reader.
///
/// One class, so the search index is built once, on the clone that runs them,
/// and not on several: a clone is a fresh install, with no index.
final class SearchUITests: SimpleScriptureUITestCase {
    /// Tapping a search result while the keyboard is still up opens the reader ON
    /// that verse.
    ///
    /// The ordinary way to open a result — type, tap — leaves the keyboard up. If
    /// it is still up when the Read workspace appears, the reader is laid out once
    /// at the keyboard's height and again without it, which `ReaderScreen` takes
    /// for a rotation: its size hook re-anchors on the offset the reader was at
    /// BEFORE the result was opened, over the top of the scroll to the result's
    /// verse. MEASURED (iOS 27.2): the title read "Gen 5:29" over verses 2–4.
    ///
    /// The reader has to start part-way down a chapter. From the top there is no
    /// earlier offset to replay, and the hook re-issues the verse instead.
    ///
    /// Asserts on reader CONTENT, not the navigation-bar title: the title was
    /// right even when the position was wrong.
    @MainActor
    func testOpeningASearchResultWithTheKeyboardUpLandsOnItsVerse() throws {
        selectWorkspace("Read")
        selectReadingMode("Bible")
        selectGenesisChapter(1)
        // One row per verse, so verse 29's link exists only once the reader has
        // actually scrolled to it.
        setVersePerLine(true)
        selectGenesisChapter(5, verse: 3)

        selectWorkspace("Search")
        let buildIndex = app.buttons["search.index-build"]
        if buildIndex.waitForExistence(timeout: 2) {
            buildIndex.tap()
            XCTAssertTrue(
                app.staticTexts["Search Scripture"].waitForExistence(timeout: 60),
                "The search index did not finish building."
            )
        }

        let field = app.searchFields["Search"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Noah")

        // The first match in canonical order: "And he called his name Noah".
        let result = app.buttons["search.result.Genesis 5:29"]
        XCTAssertTrue(
            result.waitForExistence(timeout: 10),
            "Search did not produce Genesis 5:29 for 'Noah'."
        )
        XCTAssertTrue(
            app.keyboards.firstMatch.exists,
            "The keyboard has to be up for this to test anything."
        )
        result.tap()

        let verse = app.links["pslink://versemenu/29"]
        XCTAssertTrue(
            verse.waitForExistence(timeout: 5),
            "The reader did not scroll to the result's verse."
        )
        let navigationBarBottom = app.navigationBars.firstMatch.frame.maxY
        let tabBarTop = app.tabBars.firstMatch.frame.minY
        XCTAssertGreaterThanOrEqual(verse.frame.minY, navigationBarBottom - 1)
        XCTAssertLessThan(
            verse.frame.minY, tabBarTop,
            "Verse 29 is in the hierarchy but not on screen."
        )
    }

    /// What Search does with the keyboard focus, with its bars while the results
    /// scroll, and with a long press.
    ///
    /// Judged by the keyboard FOCUS, not by the keyboard. Which control is typed
    /// into is the part the app decides — typing leaves it in the field, leaving
    /// Search takes it away, reselecting the Search tab puts it back — and it is
    /// there to read whether or not a software keyboard is drawn. The one thing
    /// that needs a keyboard on screen, a scroll putting it away, is
    /// `testScrollingSearchResultsDismissesTheKeyboard`.
    @MainActor
    func testSearchResultKeyboardAndCopyInteractions() throws {
        let field = search(for: "beginning")
        let results = searchResults
        let firstResult = results.firstMatch
        XCTAssertTrue(
            firstResult.waitForExistence(timeout: 10),
            "Search did not produce a result for 'beginning'."
        )
        XCTAssertTrue(
            waitForKeyboardFocus(field, true),
            "The search field is not holding the keyboard focus it was typed with."
        )

        firstResult.swipeUp()
        // Where a keyboard was drawn, the scroll puts it away, and the tab bar
        // is behind it until it has gone. Not asserted here.
        _ = waitForKeyboard(onScreen: false)
        assertWorkspaceTabsVisible()
        XCTAssertTrue(app.searchFields["Search"].isHittable)

        let tabBarFrame = app.tabBars.firstMatch.frame
        let navigationBarFrame = app.navigationBars["Search"].frame
        let scopeFrame = app.segmentedControls["search.scope"].frame
        let visibleResult = try XCTUnwrap(
            results.allElementsBoundByIndex.first(where: \.isHittable)
        )
        visibleResult.swipeUp()
        assertWorkspaceTabsVisible()
        XCTAssertEqual(app.tabBars.firstMatch.frame.height,
                       tabBarFrame.height, accuracy: 1)
        XCTAssertEqual(app.tabBars.firstMatch.frame.minY,
                       tabBarFrame.minY, accuracy: 1)
        XCTAssertEqual(app.navigationBars["Search"].frame.height,
                       navigationBarFrame.height, accuracy: 1)
        XCTAssertEqual(app.segmentedControls["search.scope"].frame, scopeFrame)

        // Scrolled list rows remain in the accessibility tree beneath the inset,
        // so isHittable can reject its menus. Exercise the visible menu directly.
        app.buttons["search.module-menu"].coordinate(
            withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)
        ).tap()
        XCTAssertTrue(
            app.buttons["MHCC"].waitForExistence(timeout: 5),
            "The Search module menu did not open after scrolling."
        )
        dismissMenu()
        XCTAssertTrue(
            app.buttons["MHCC"].waitForNonExistence(timeout: 5),
            "The Search module menu did not close."
        )

        // Leaving Search takes the keyboard focus out of the field and nothing
        // else: the query and its results are there to come back to. (It also
        // makes the reselection below mean something where no keyboard is drawn
        // and the scroll above has therefore left the field focused.)
        selectWorkspace("Read")
        selectWorkspace("Search")
        XCTAssertTrue(
            waitForKeyboardFocus(field, false),
            "The search field still held the keyboard focus after Search was left."
        )
        XCTAssertEqual(field.value as? String, "beginning",
                       "Leaving Search changed the query.")
        XCTAssertTrue(results.firstMatch.waitForExistence(timeout: 5),
                      "Leaving Search dropped the results.")

        app.tabBars.buttons["Search"].tap()
        XCTAssertTrue(
            waitForKeyboardFocus(field, true),
            "Reselecting the Search workspace did not focus the search field."
        )

        guard let resultToCopy = results.allElementsBoundByIndex.first(
            where: \.isHittable
        ) else {
            XCTFail("No visible search result was available to long-press.")
            return
        }

        resultToCopy.press(forDuration: 1)

        let copyVerse = app.buttons["Copy Verse"]
        XCTAssertTrue(
            copyVerse.waitForExistence(timeout: 5),
            "Long-pressing a search result did not show Copy Verse."
        )
        copyVerse.tap()
        XCTAssertTrue(copyVerse.waitForNonExistence(timeout: 5))
    }

    /// Focusing the search field selects the query, so what is typed next
    /// replaces it: by a tap on the Search tab, already selected, and by a tap on
    /// the field. A tap in the focused field past the end of the text puts the
    /// caret there, to add to the query.
    ///
    /// Judged by typing. The selection itself is not in the hierarchy.
    @MainActor
    func testFocusingTheSearchFieldSelectsTheQuery() throws {
        let field = search(for: "mercy and truth")
        /// Return searches and puts the keyboard away, which covers an iPhone's
        /// tab bar.
        func submit() {
            app.typeText("\n")
            XCTAssertTrue(waitForKeyboardFocus(field, false),
                          "Return left the search field focused.")
            XCTAssertTrue(waitForKeyboard(onScreen: false))
        }
        func tapTheFirstWord() {
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
            XCTAssertTrue(waitForKeyboardFocus(field, true),
                          "The search field did not take the keyboard focus.")
        }

        submit()
        app.tabBars.buttons["Search"].tap()
        XCTAssertTrue(waitForKeyboardFocus(field, true),
                      "Reselecting the Search workspace did not focus the search field.")
        app.typeText("light and darkness")
        XCTAssertEqual(field.value as? String, "light and darkness",
                       "Reselecting the Search workspace did not select the query.")

        submit()
        tapTheFirstWord()
        app.typeText("bread and wine")
        XCTAssertEqual(field.value as? String, "bread and wine",
                       "A tap on the search field did not select the query.")

        // Clear of the text, and of the button that clears the field.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)).tap()
        app.typeText(" and")
        XCTAssertEqual(field.value as? String, "bread and wine and",
                       "A tap past the end of the query did not put the caret there.")
    }

    /// Scrolling the search results puts the software keyboard away, and
    /// reselecting the Search tab brings it back.
    ///
    /// The one Search behaviour that needs a keyboard ON SCREEN. Without one
    /// this SKIPS — check the skip count — because there is nothing to judge it
    /// by instead: `scrollDismissesKeyboard` dismisses a keyboard that is
    /// showing, and with none showing a scroll leaves the field alone. MEASURED
    /// (iOS 27.2, keyboard parked below the screen): the field held the keyboard
    /// focus before a scroll of the results and still held it two seconds after.
    ///
    /// A simulator booted by `simctl` with no Simulator window does not draw the
    /// keyboard, and setting the per-device `ConnectHardwareKeyboard` preference
    /// to false and rebooting made no difference to that (MEASURED).
    @MainActor
    func testScrollingSearchResultsDismissesTheKeyboard() throws {
        let field = search(for: "beginning")
        let firstResult = searchResults.firstMatch
        XCTAssertTrue(
            firstResult.waitForExistence(timeout: 10),
            "Search did not produce a result for 'beginning'."
        )
        guard waitForKeyboard(onScreen: true) else {
            throw XCTSkip(
                "The software keyboard is not on screen, so there is nothing for "
                    + "a scroll to dismiss. The simulator is behaving as if a "
                    + "hardware keyboard is connected (in a Simulator window: "
                    + "I/O > Keyboard > Connect Hardware Keyboard)."
            )
        }

        firstResult.swipeUp()
        XCTAssertTrue(
            waitForKeyboard(onScreen: false),
            "Scrolling the search results did not dismiss the keyboard."
        )
        XCTAssertEqual(field.value as? String, "beginning",
                       "Dismissing the keyboard changed the query.")

        app.tabBars.buttons["Search"].tap()
        XCTAssertTrue(
            waitForKeyboard(onScreen: true),
            "Reselecting the Search workspace did not bring the keyboard back."
        )
    }

    /// The header over the results counts the verses found, or says the list was
    /// cut.
    ///
    /// A search lists at most 1,000 verses, and the header used to print that cap
    /// as the count. The model's unit test proves a list longer than the cap is
    /// cut and flagged. That the default query asks the engine for one row past
    /// the cap, which is the only way the model can know there were more, and
    /// what the header then says, are only here. Asked for exactly the cap, the
    /// model is never handed more than it lists and the header goes back to
    /// "1,000 Results" with every unit test passing. MEASURED (iOS 27.2) with
    /// the query asking for exactly the cap: the header for "the" read "1,000
    /// Results", and this failed.
    ///
    /// "Melchizedek" is in two verses of the KJV (the New Testament spells it
    /// "Melchisedec"), and "the" in far more than a thousand.
    @MainActor
    func testSearchHeaderSaysWhenTheListWasCut() throws {
        func header() -> String {
            app.staticTexts.matching(
                NSPredicate(format: "label ENDSWITH %@", "Results")
            ).allElementsBoundByIndex.map(\.label).joined(separator: " | ")
        }

        let field = search(for: "Melchizedek")
        XCTAssertTrue(
            app.staticTexts["2 Results"].waitForExistence(timeout: 15),
            "The header over the results for 'Melchizedek' reads \"\(header())\"."
        )

        field.typeText(String(
            repeating: XCUIKeyboardKey.delete.rawValue, count: "Melchizedek".count
        ))
        field.typeText("the")
        XCTAssertTrue(
            app.staticTexts["First 1,000 Results"].waitForExistence(timeout: 15),
            "The header over the results for 'the' reads \"\(header())\"."
        )
    }

    /// Search in the edit menu of a word selected in the reader (issue #11):
    /// it searches the whole Bible for the word, and does it again for the next
    /// word selected.
    ///
    /// "neighbour" is in 122 verses of the KJV, 16 of them in the New Testament,
    /// which is the scope saved here.
    @MainActor
    func testSearchingForAWordSelectedInTheReader() throws {
        relaunch(versePerLine: true, strongs: "strongsInvisiblePreference_KJV",
                 arguments: ["-DefaultsLastSearchRange", "2"])
        selectChapter(13, verse: 10, ofBook: "Rom", named: "Romans")

        searchForSelection(pressing: strongsWordLink("pslink://strongsword/G4139"))
        buildTheIndexIfAsked()
        XCTAssertTrue(app.staticTexts["122 Results"].waitForExistence(timeout: 15),
                      "The search for the selected word did not list its 122 verses.")
        let field = app.searchFields["Search"]
        XCTAssertEqual(field.value as? String, "neighbour")

        // Exodus 3:22, "But every woman shall borrow of her neighbour".
        let result = app.buttons["search.result.Exodus 3:22"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()
        searchForSelection(pressing: strongsWordLink("pslink://strongsword/H07592"))
        XCTAssertTrue(app.buttons["search.result.Exodus 3:22"].waitForExistence(timeout: 15))
        XCTAssertEqual(field.value as? String, "borrow")
        XCTAssertFalse(app.staticTexts["122 Results"].exists,
                       "The second selection did not replace the first one's results.")
    }

    /// A phrase selected with the Strong's numbers showing is searched for
    /// without them, and words of several verses offer no Search: the index
    /// has a row per verse. Opens nothing by the tab bar, so it runs on an iPad.
    @MainActor
    func testSearchingForAPhraseSelectedAmongMarkers() throws {
        relaunch(versePerLine: false, strongs: nil, arguments: [
            "-lastRef", "Genesis 1", "-bibleScrollPosition", "0", "-bibleVersePosition", "1",
        ])
        /// Selects from "beginning" to the first `marker`, which follows its
        /// word.
        func select(to marker: String) {
            let beginning = app.links["pslink://strongs/Hebrew/07225"].firstMatch
            XCTAssertTrue(beginning.waitForExistence(timeout: 10))
            beginning.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
                .withOffset(CGVector(dx: -30, dy: 0))
                .press(
                    forDuration: 1,
                    thenDragTo: app.links["pslink://strongs/Hebrew/\(marker)"].firstMatch
                        .coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)),
                    withVelocity: .slow, thenHoldForDuration: 0.5
                )
            XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: 5),
                          "The drag selected nothing.")
        }

        // "And God said<0559>": verse 3.
        select(to: "0559")
        XCTAssertFalse(app.menuItems["Search"].exists,
                       "Search was offered for words of three verses.")

        // Again from the start. A drag that begins in a selection moves it.
        app.terminate()
        app.launch()
        select(to: "0430")
        let search = app.menuItems["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        buildTheIndexIfAsked()
        let result = app.buttons["search.result.Genesis 1:1"]
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        XCTAssertEqual(app.searchFields["Search"].value as? String, "\"beginning God\"")
    }

    /// The commentary is searched for a word selected in the commentary. Its
    /// index is one no other test builds, so this is also the word being kept
    /// for an index that is not there.
    @MainActor
    func testSearchingForAWordSelectedInTheCommentary() throws {
        relaunch(versePerLine: true, strongs: nil, arguments: [
            "-lastRef", "Genesis 1", "-commentaryScrollPosition", "0",
            "-commentaryVersePosition", "1",
        ])
        selectReadingMode("Commentary")
        let texts = app.scrollViews.matching(identifier: "reading.chapter-content").staticTexts
        XCTAssertTrue(texts.firstMatch.waitForExistence(timeout: 10))
        let passages = texts.allElementsBoundByIndex.map(\.label)
        // By a place on the screen. A passage is taller than the reader and can
        // start above it, where a press on the text itself would land.
        searchForSelection(pressing: app)
        XCTAssertTrue(
            app.buttons["search.index-build"].waitForExistence(timeout: 5)
                || app.staticTexts.matching(
                    NSPredicate(format: "label ENDSWITH %@", "Results")
                ).firstMatch.exists
        )
        if app.buttons["search.index-build"].exists {
            XCTAssertTrue(app.staticTexts["MHCC"].exists,
                          "Search is not on the commentary.")
        }
        let words = try XCTUnwrap(app.searchFields["Search"].value as? String)
        XCTAssertTrue(!words.isEmpty && passages.contains { $0.contains(words) },
                      "\"\(words)\" is not what was selected.")
    }

    /// A Strong's row whose number tags a word of a Psalm's title shows the
    /// title, above the verse (issue #34).
    ///
    /// The index holds no title text, and the row a search for H4210 ("A
    /// Psalm") listed for Psalms 3:1 was the verse alone, "LORD, how are they
    /// increased…", with nothing marked, as were all 57 of H4210's rows. The
    /// row now brings the title it marks (`PSSearchResult.strongsHeadings`).
    /// The marks are attributes, which no XCUITest can see
    /// (`testAStrongsRowMarksEachTaggedWordWhereItsChapterDoes` pins them); the
    /// title is text, in the row's label.
    @MainActor
    func testAStrongsRowShowsTheTitleItsNumberTags() throws {
        _ = search(for: "H4210")
        turnOnStrongsSearch()

        let row = app.buttons["search.result.Psalms 3:1"]
        XCTAssertTrue(row.waitForExistence(timeout: 15),
                      "H4210 lists no Psalms 3:1.")
        XCTAssertTrue(
            row.label.contains("A Psalm of David, when he fled from Absalom his son."),
            "The row for Psalms 3:1 shows no title: \"\(row.label)\"."
        )
        XCTAssertTrue(row.label.contains("LORD, how are they increased"),
                      "The row for Psalms 3:1 lost its verse: \"\(row.label)\".")
    }

    /// A Strong's search lists the verses whose original words have the number,
    /// tagged in the KJV or not, and says in the row which word it was. H8674,
    /// Tattenai, is tagged nowhere and used to find nothing (issue #51).
    @MainActor
    func testAStrongsSearchListsVersesTheKJVDoesNotTag() throws {
        relaunch(versePerLine: true, strongs: "strongsInvisiblePreference_KJV", arguments: [])
        _ = search(for: "H8674")
        turnOnStrongsSearch()

        XCTAssertTrue(app.staticTexts["4 Results"].waitForExistence(timeout: 15),
                      "H8674 does not list its four verses.")
        let row = app.buttons["search.result.Ezra 5:6"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "H8674 lists no Ezra 5:6.")
        XCTAssertTrue(row.label.contains("The copy of the letter that Tatnai"), row.label)
        XCTAssertTrue(row.label.contains("Tattenai"),
                      "The row does not show the word it was found by: \"\(row.label)\".")

        // The keyboard may cover the later rows.
        app.typeText("\n")
        row.tap()
        XCTAssertTrue(app.buttons["reading.reference-picker"]
            .wait(for: \.label, toEqual: "Ezra 5", timeout: 10))
        XCTAssertEqual(try verseAtTheTopOfTheReader()?.verse, 6,
                       "The result did not open on its verse.")
    }

    /// "Find all occurrences" on an original word the KJV does not tag lists the
    /// verse it was tapped in: the object marker in Genesis 1:7 (issue #51).
    @MainActor
    func testFindAllOnAnUntaggedOriginalWordListsItsVerse() throws {
        relaunch(versePerLine: true, strongs: "strongsInvisiblePreference_KJV", arguments: [
            "-interlinearPreference_KJV", "YES",
            "-lastRef", "Genesis 1", "-bibleVersePosition", "7", "-bibleScrollPosition", "100",
        ])
        let word = app.buttons["interlinear.word.7.2"]
        XCTAssertTrue(word.waitForExistence(timeout: 10))
        XCTAssertTrue(word.label.hasPrefix("obj., "), word.label)
        word.tap()
        let findAll = app.buttons["study.find-all"]
        XCTAssertTrue(findAll.waitForExistence(timeout: 10),
                      "The word's entry does not offer Find all occurrences.")
        findAll.tap()
        buildTheIndexIfAsked()

        XCTAssertTrue(app.staticTexts["First 1,000 Results"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.searchFields["Search"].value as? String, "H853")
        let row = app.buttons["search.result.Genesis 1:7"]
        XCTAssertTrue(row.waitForExistence(timeout: 5),
                      "The list leaves out the verse the word was tapped in.")
        XCTAssertTrue(row.label.contains("obj."), row.label)
    }

    // MARK: - Helpers

    /// Relaunches with the KJV's Strong's numbers showing, or, with `strongs`,
    /// as the display that key chooses.
    @MainActor
    private func relaunch(versePerLine: Bool, strongs: String?, arguments: [String]) {
        app.terminate()
        for key in ["strongsUnderlinePreference_KJV", "strongsInvisiblePreference_KJV"] {
            app.launchArguments += ["-\(key)", key == strongs ? "YES" : "NO"]
        }
        app.launchArguments += [
            "-strongsPreference_KJV", "YES",
            "-morphPreference_KJV", "NO",
            "-footnotesPreference_KJV", "NO",
            "-vplPreference_KJV", versePerLine ? "YES" : "NO",
            "-fontNamePreference", "Georgia",
            "-fontSizePreference", "18",
        ] + arguments
        app.launch()
        XCTAssertTrue(
            app.buttons["reading.reference-picker"].waitForExistence(timeout: 20),
            "SimpleScripture did not finish initialization."
        )
    }

    /// Long-presses a word in the reader and chooses Search in its edit menu.
    @MainActor
    private func searchForSelection(
        pressing element: XCUIElement,
        at point: CGVector = CGVector(dx: 0.5, dy: 0.5),
        offset: CGVector = .zero
    ) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        element.coordinate(withNormalizedOffset: point).withOffset(offset)
            .press(forDuration: 1)
        XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: 5),
                      "The long press selected nothing.")
        let search = app.menuItems["Search"]
        XCTAssertTrue(search.exists, "The edit menu has no Search.")
        search.tap()
        XCTAssertTrue(app.searchFields["Search"].waitForExistence(timeout: 5),
                      "Search did not open.")
    }

    /// Builds the index if the query is waiting for one.
    @MainActor
    private func buildTheIndexIfAsked() {
        let buildIndex = app.buttons["search.index-build"]
        guard buildIndex.waitForExistence(timeout: 2) else { return }
        buildIndex.tap()
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", ".*Results?"))
                .firstMatch.waitForExistence(timeout: 90),
            "The query did not run when its index was built."
        )
    }

    /// Turns on the Strong's option in the search options menu, which the
    /// field's text is then searched as. It is not saved, so every launch
    /// starts with it off.
    @MainActor
    private func turnOnStrongsSearch() {
        let options = app.buttons["search.options"]
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        // A menu row exposes its label, not an identifier.
        let strongs = app.descendants(matching: .any)["Strong's Numbers"].firstMatch
        XCTAssertTrue(strongs.waitForExistence(timeout: 5),
                      "The search options offer no Strong's Numbers.")
        strongs.tap()
    }

    /// Opens Search and types `query` into its field, which is returned still
    /// holding the keyboard focus.
    ///
    /// Over the whole Bible: the scope is persisted, and a run that starts from
    /// a container left on "Book" would search whatever book the reader is in.
    @MainActor
    private func search(for query: String) -> XCUIElement {
        selectWorkspace("Search")

        let buildIndex = app.buttons["search.index-build"]
        if buildIndex.waitForExistence(timeout: 2) {
            buildIndex.tap()
            XCTAssertTrue(
                app.staticTexts["Search Scripture"].waitForExistence(timeout: 60),
                "The search index did not finish building."
            )
        }

        let wholeBible = app.segmentedControls["search.scope"].buttons["All"]
        XCTAssertTrue(wholeBible.waitForExistence(timeout: 5))
        wholeBible.tap()

        let field = app.searchFields["Search"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(query)
        return field
    }

    /// The rows of the Search result list.
    @MainActor
    private var searchResults: XCUIElementQuery {
        app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "search.result.")
        )
    }

    /// Waits for `element` to hold the keyboard focus, or to have let go of it.
    ///
    /// Focus is what the app decides — which control is typed into — and it is
    /// there to read whether or not a software keyboard is drawn. The attribute
    /// is the one the hierarchy dump prints as "Keyboard Focused"; XCTest has no
    /// public accessor for it, hence the key.
    @MainActor
    private func waitForKeyboardFocus(
        _ element: XCUIElement, _ focused: Bool, timeout: TimeInterval = 5
    ) -> Bool {
        let settled = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                guard element.exists else { return false }
                let hasFocus = element.value(forKey: "hasKeyboardFocus") as? Bool
                return hasFocus == focused
            },
            object: nil
        )
        return XCTWaiter().wait(for: [settled], timeout: timeout) == .completed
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
    private func waitForKeyboard(
        onScreen: Bool, timeout: TimeInterval = 5
    ) -> Bool {
        let keyboard = app.keyboards.firstMatch
        let screenBottom = app.windows.firstMatch.frame.maxY
        let settled = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                let isOnScreen = keyboard.exists
                    && keyboard.frame.minY < screenBottom - 1
                return isOnScreen == onScreen
            },
            object: nil
        )
        return XCTWaiter().wait(for: [settled], timeout: timeout) == .completed
    }
}
