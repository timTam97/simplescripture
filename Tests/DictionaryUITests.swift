import XCTest

/// The Library's Dictionary: its lists, its search, an entry's page, the words
/// saved, and the ways to it from the reader and from it to Search.
///
/// **Runs on an iPad as well as an iPhone.** An iPad has the list and the page
/// side by side, so what a test asks of the list after opening a page it asks
/// after `showTheList()`, which goes back on an iPhone and does nothing there.
final class DictionaryUITests: SimpleScriptureUITestCase {

    @MainActor
    func testEachListShowsItsWords() throws {
        openTheDictionary()
        choose("Greek")
        assertRow("G1", reads: "Alpha")
        choose("Hebrew")
        // The first word of the first letter: its Roman spelling, its number and
        // the KJV's words for it.
        assertRow("H1", reads: "father")
        choose("Grammar")
        XCTAssertTrue(app.staticTexts["Verbs"].firstMatch.waitForExistence(timeout: 5),
                      "The grammar codes are not under their parts of speech.")
        choose("Greek")
    }

    @MainActor
    func testASearchFindsAWordInEveryListAndOpensIt() throws {
        openTheDictionary()
        choose("Greek")
        search(for: "elohim")
        // Found by its sound, with the Greek list showing.
        let god = row("H430")
        XCTAssertTrue(god.waitForExistence(timeout: 10), "elohim did not find H430.")
        XCTAssertFalse(app.segmentedControls["dictionary.tab"].exists,
                       "The lists' switch is up while the search looks in all of them.")
        god.tap()
        assertPage("H430")
        XCTAssertTrue(app.staticTexts["2,606 times in 2,249 verses"].waitForExistence(timeout: 5))
    }

    /// A link in an entry opens the entry it names on a page of its own, and Back
    /// returns.
    @MainActor
    func testALinkInAnEntryOpensAPageAndBackReturns() throws {
        openTheDictionary()
        open("G26")
        let link = app.links["pslink://lexicon/StrongsRealGreek?key=00025"]
        XCTAssertTrue(link.waitForExistence(timeout: 5), "G26's entry has no link to G25.")
        link.tap()
        assertPage("G25")

        app.navigationBars["G25"].buttons.element(boundBy: 0).tap()
        assertPage("G26")

        // And the other way: G25's page leads to the words made from it.
        link.tap()
        assertPage("G25")
        let related = app.buttons["dictionary.related.G26"]
        for _ in 0..<6 where !related.isHittable { app.swipeUp() }
        XCTAssertTrue(related.isHittable, "G25's page does not lead to G26.")
        related.tap()
        assertPage("G26")
    }

    @MainActor
    func testASavedWordIsUnderTheStar() throws {
        openTheDictionary()
        choose("Saved and Recent")
        let clear = app.buttons["dictionary.clear-recent"]
        if clear.exists { clear.tap() }

        open("H2617")
        let save = app.buttons["dictionary.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        if save.label != "Save" { save.tap() }
        XCTAssertEqual(save.label, "Save")
        save.tap()
        XCTAssertTrue(save.wait(for: \.label, toEqual: "Remove from Saved", timeout: 5))

        showTheList()
        endTheSearch()
        choose("Saved and Recent")
        // Once as a word saved and once as one read.
        let rows = app.buttons.matching(identifier: "dictionary.row.H2617")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 2)
        clear.tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 5))
        XCTAssertEqual(rows.count, 1, "Clearing the words read took the saved one too.")

        rows.firstMatch.swipeLeft()
        app.buttons["Remove from Saved"].firstMatch.tap()
        XCTAssertTrue(rows.firstMatch.waitForNonExistence(timeout: 5))
        choose("Greek")
    }

    @MainActor
    func testAPopupInTheReaderOpensTheDictionary() throws {
        app.terminate()
        app.launchArguments += [
            "-strongsPreference_KJV", "YES",
            "-strongsUnderlinePreference_KJV", "NO",
            "-strongsInvisiblePreference_KJV", "NO",
            "-lastRef", "Genesis 1",
            "-bibleScrollPosition", "0",
            "-bibleVersePosition", "1",
        ]
        app.launch()
        // Leaves a search in the Dictionary. A keyboard that is drawn has the tab
        // bar behind it, so a scroll puts it away, once it is up: it can come up
        // after the rows do. With none drawn the field keeps its focus, and the
        // Library is left with it.
        openTheDictionary()
        search(for: "mercy")
        XCTAssertTrue(row("H2617").waitForExistence(timeout: 10))
        if waitForKeyboard(onScreen: true) {
            row("H2617").swipeUp()
            XCTAssertTrue(waitForKeyboard(onScreen: false), "A scroll left the keyboard up.")
        }
        selectTab("Read")

        let marker = app.links["pslink://strongs/Hebrew/07225"]
        XCTAssertTrue(marker.waitForExistence(timeout: 20))
        marker.tap()
        let open = app.buttons["study.open-dictionary"]
        XCTAssertTrue(open.waitForExistence(timeout: 10), "The popup has no way to the Dictionary.")
        XCTAssertTrue(app.buttons["study.find-all"].exists)
        open.tap()

        // Over the section Settings opens the Library on, which is Bookmarks here.
        assertPage("H7225")
        XCTAssertTrue(open.waitForNonExistence(timeout: 5), "The popup stayed up.")
        showTheList()
        let listed = row("H7225")
        XCTAssertTrue(listed.waitForExistence(timeout: 5) && listed.isHittable,
                      "The list behind the page is not at the word.")
        // The search is over. Its field had the keyboard again after Back.
        XCTAssertTrue(app.segmentedControls["dictionary.tab"].exists, "The search is still on.")
        XCTAssertTrue(waitForKeyboardFocus(searchField, false), "The search field took the keyboard.")
    }

    /// Only as far as the search: a clone would build its index for the results,
    /// which `SearchUITests` does once for all of them. That there are as many as
    /// the page says is `testQueriesReturnNonVacuousResults`'s.
    @MainActor
    func testFindAllOccurrencesSearchesForTheWordsNumber() throws {
        openTheDictionary()
        open("H2617")
        let findAll = app.buttons["dictionary.find-all"]
        for _ in 0..<6 where !findAll.isHittable { app.swipeUp() }
        findAll.tap()

        let searched = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", "H2617"),
            object: app.searchFields.firstMatch
        )
        XCTAssertEqual(XCTWaiter().wait(for: [searched], timeout: 10), .completed,
                       "Search did not take the word's number.")
    }

    // MARK: - Helpers

    @MainActor
    private func openTheDictionary() {
        selectTab("Library")
        selectLibrarySection("Dictionary")
        XCTAssertTrue(app.segmentedControls["dictionary.tab"].waitForExistence(timeout: 5),
                      "The Dictionary has no switch between its lists.")
    }

    @MainActor
    private func choose(_ list: String) {
        let segment = app.segmentedControls["dictionary.tab"].buttons[list]
        XCTAssertTrue(segment.waitForExistence(timeout: 5), "There is no \(list) list.")
        segment.tap()
        XCTAssertTrue(segment.wait(for: \.isSelected, toEqual: true, timeout: 5))
    }

    @MainActor
    private func search(for query: String) {
        let field = searchField
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(query)
    }

    /// Opens a word's page through the search.
    @MainActor
    private func open(_ reference: String) {
        search(for: reference)
        let found = row(reference)
        XCTAssertTrue(found.waitForExistence(timeout: 10), "\(reference) was not found.")
        found.tap()
        assertPage(reference)
    }

    /// Goes back to the list on an iPhone. An iPad has it beside the page.
    @MainActor
    private func showTheList() {
        let field = searchField
        guard !field.exists || !field.isHittable else { return }
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
    }

    @MainActor
    private func endTheSearch() {
        let ours = app.buttons["dictionary.search.clear"]
        (ours.exists ? ours : searchField.buttons.firstMatch).tap()
        XCTAssertTrue(app.segmentedControls["dictionary.tab"].waitForExistence(timeout: 5))
    }

    /// The system's on an iPhone, and one of the list's own on an iPad.
    private var searchField: XCUIElement {
        let ours = app.textFields["dictionary.search"]
        return ours.exists ? ours : app.searchFields["Search Dictionary"]
    }

    private func row(_ reference: String) -> XCUIElement {
        app.buttons["dictionary.row.\(reference)"].firstMatch
    }

    @MainActor
    private func assertRow(_ reference: String, reads text: String) {
        let row = row(reference)
        XCTAssertTrue(row.waitForExistence(timeout: 5), "\(reference) is not in the list.")
        XCTAssertTrue(row.label.contains(text), "\(reference) reads \"\(row.label)\".")
    }

    @MainActor
    private func assertPage(_ reference: String) {
        XCTAssertTrue(app.navigationBars[reference].waitForExistence(timeout: 10),
                      "\(reference)'s page did not open.")
        XCTAssertTrue(app.descendants(matching: .any)["dictionary.entry"].firstMatch
            .waitForExistence(timeout: 5), "\(reference)'s page has no entry.")
    }
}
