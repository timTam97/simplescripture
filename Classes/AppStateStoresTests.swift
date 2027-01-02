import XCTest
import Observation
import SwiftUI
import UIKit
import os
@testable import SimpleScripture

/// Collects the FTS5 expressions a `SearchModel` actually queried with.
///
/// `SearchModel.runSearch` dispatches to a global queue, so a test cannot read a
/// plain captured array immediately after calling in — that races, and reads 1
/// where it wants 2. This holds them behind a lock and lets the test await a
/// count.
private final class ExpressionCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var expressions: [String] = []

    func record(_ expression: String) {
        lock.lock()
        expressions.append(expression)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return expressions
    }

    func wait(forCount count: Int, in testCase: XCTestCase) async {
        let reached = XCTNSPredicateExpectation(
            predicate: NSPredicate { [weak self] _, _ in
                (self?.snapshot().count ?? 0) >= count
            },
            object: nil
        )
        await testCase.fulfillment(of: [reached], timeout: 5)
    }
}

private final class HistoryCloudStoreStub: HistoryCloudStoring {
    private(set) var values: [String: Any] = [:]

    func array(forKey defaultName: String) -> [Any]? {
        values[defaultName] as? [Any]
    }

    func set(_ value: Any?, forKey defaultName: String) {
        values[defaultName] = value
    }

    func removeObject(forKey defaultName: String) {
        values.removeValue(forKey: defaultName)
    }

    func synchronize() -> Bool {
        true
    }
}

final class AppStateStoresTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        suiteName = "AppStateStoresTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        try super.tearDownWithError()
    }

    func testSettingsStoreUsesLegacyKeysAndDefaults() {
        let store = SettingsStore(defaults: defaults)

        let initial = store.snapshot()

        XCTAssertEqual(initial.fontName, AppConstants.defaultFontName)
        XCTAssertEqual(initial.fontSize, 20)
        XCTAssertFalse(initial.keepScreenAwake)
        XCTAssertEqual(initial.rotationLock, .unlocked)
        XCTAssertEqual(initial.librarySection, .bookmarks)
        XCTAssertNil(defaults.object(forKey: Defaults.fontSizePreference))

        store.ensureFontSizeDefault()

        XCTAssertEqual(defaults.integer(forKey: Defaults.fontSizePreference), 20)
    }

    @MainActor
    func testSettingsModelPersistsMutationsAndRunsSideEffects() {
        let model = SettingsModel(store: SettingsStore(defaults: defaults))
        var appearanceChanges = 0
        var idleTimerValues: [Bool] = []
        model.onReadingAppearanceChanged = {
            appearanceChanges += 1
        }
        model.onKeepScreenAwakeChanged = {
            idleTimerValues.append($0)
        }

        model.fontName = "Gentium Plus"
        model.fontSize = 18
        model.keepScreenAwake = true
        model.rotationLock = .landscape
        model.librarySection = .dictionary

        XCTAssertEqual(
            defaults.string(forKey: Defaults.fontNamePreference),
            "Gentium Plus"
        )
        XCTAssertEqual(defaults.integer(forKey: Defaults.fontSizePreference), 18)
        XCTAssertTrue(defaults.bool(forKey: Defaults.insomniaPreference))
        XCTAssertEqual(
            defaults.integer(forKey: Defaults.rotationLockPosition),
            RotationLock.landscape.rawValue
        )
        XCTAssertEqual(
            defaults.string(forKey: Defaults.librarySectionPreference),
            "dictionary"
        )
        XCTAssertEqual(appearanceChanges, 2)
        XCTAssertEqual(idleTimerValues, [true])
    }

    @MainActor
    func testSettingsModelRestoresLibrarySection() {
        defaults.set("history", forKey: Defaults.librarySectionPreference)
        XCTAssertEqual(
            SettingsModel(store: SettingsStore(defaults: defaults)).librarySection,
            .history
        )

        defaults.set("unknown", forKey: Defaults.librarySectionPreference)
        XCTAssertEqual(
            SettingsModel(store: SettingsStore(defaults: defaults)).librarySection,
            .bookmarks
        )
    }

    @MainActor
    func testSettingsModelSwiftUIBindingsPreserveLegacyValues() {
        let model = SettingsModel(store: SettingsStore(defaults: defaults))

        model.fontSizeValue = 19
        model[rotationLockedFor: .landscape] = true

        XCTAssertEqual(model.fontSize, 19)
        XCTAssertEqual(model.rotationLock, .landscape)
        XCTAssertEqual(defaults.integer(forKey: Defaults.fontSizePreference), 19)
        XCTAssertEqual(
            defaults.integer(forKey: Defaults.rotationLockPosition),
            RotationLock.landscape.rawValue
        )

        model[rotationLockedFor: .portrait] = false

        XCTAssertEqual(model.rotationLock, .unlocked)
        XCTAssertEqual(
            defaults.integer(forKey: Defaults.rotationLockPosition),
            RotationLock.unlocked.rawValue
        )
    }

    /// Every font the picker offers is one the system can supply.
    ///
    /// The list was carried over from the old app. A name with no font behind it
    /// still takes the checkmark and is named in Settings, while `Font.custom`
    /// draws a substitute face that is neither that font nor the app default.
    ///
    /// The lookup is spelled out here rather than borrowed from `StudyFonts`, so
    /// the picker's list is checked against the system and not against itself.
    func testFontPickerOffersOnlyFontsTheSystemCanSupply() {
        func systemHas(_ name: String) -> Bool {
            UIFont(name: name, size: 17) != nil
                || !UIFont.fontNames(forFamilyName: name).isEmpty
        }

        XCTAssertEqual(
            StudyFonts.all.filter { !systemHas($0) }, [],
            "the picker offers fonts this system does not have"
        )

        // Against an over-eager filter. The two bundled faces resolve because the
        // app registers them (`UIAppFonts`); "HelveticaNeue-Light" is one face's
        // PostScript name, and Menlo, Optima and Bodoni 72 are families with no
        // face of that name.
        for name in [
            AppConstants.defaultFontName, "Gentium Plus", "Ezra SIL",
            "Times New Roman", "Arial", "Helvetica Neue", "HelveticaNeue-Light",
            "Menlo", "Optima", "Bodoni 72",
        ] {
            XCTAssertTrue(StudyFonts.all.contains(name), "\(name) is no longer offered")
        }

        // A missing font file is not the test. These four have none on iOS 27.2,
        // but the system answers for them with their successors (PingFang SC / TC,
        // Kohinoor Bangla / Telugu). Where it does, they still work and stay.
        for name in ["Heiti SC", "Heiti TC", "Bangla Sangam MN", "Telugu Sangam MN"]
        where systemHas(name) {
            XCTAssertTrue(StudyFonts.all.contains(name), "\(name) is no longer offered")
        }
    }

    /// A saved font the system cannot supply renders as an absent key renders: in
    /// the app default, not in whatever face `Font.custom` substitutes.
    ///
    /// The stored preference is left alone. Saved font preferences are not
    /// migrated, so the font comes back if the system ever supplies it again.
    func testASavedFontTheSystemLacksRendersAsTheDefault() {
        withPreservedFontKeys { standard in
            // Code2000 is no longer bundled, so no system has it.
            XCTAssertNil(UIFont(name: "Code2000", size: 17))
            standard.set("Code2000", forKey: Defaults.fontNamePreference)
            XCTAssertEqual(
                ChapterTextRenderer.Style.current().fontName,
                AppConstants.defaultFontName
            )
            XCTAssertEqual(
                standard.string(forKey: Defaults.fontNamePreference),
                "Code2000",
                "resolving the font rewrote the saved preference"
            )

            standard.set("Gentium Plus", forKey: Defaults.fontNamePreference)
            XCTAssertEqual(
                ChapterTextRenderer.Style.current().fontName,
                "Gentium Plus"
            )

            standard.removeObject(forKey: Defaults.fontNamePreference)
            XCTAssertEqual(
                ChapterTextRenderer.Style.current().fontName,
                AppConstants.defaultFontName
            )
        }
    }

    /// Settings names the font in effect, so its row, its preview line and the
    /// picker's checkmark agree with what the reader draws — and showing it does
    /// not write it back over the saved preference.
    @MainActor
    func testSettingsSnapshotShowsTheFontInEffect() {
        defaults.set("Code2000", forKey: Defaults.fontNamePreference)
        let store = SettingsStore(defaults: defaults)

        XCTAssertEqual(store.snapshot().fontName, AppConstants.defaultFontName)

        let model = SettingsModel(store: store)
        model.reload()

        XCTAssertEqual(model.fontName, AppConstants.defaultFontName)
        XCTAssertEqual(
            defaults.string(forKey: Defaults.fontNamePreference),
            "Code2000",
            "showing the font in effect rewrote the saved preference"
        )
    }

    /// The two global font keys, which `ChapterTextRenderer.Style.current()` reads
    /// from the standard defaults only.
    private func withPreservedFontKeys(_ body: (UserDefaults) -> Void) {
        let standard = UserDefaults.standard
        let keys = [Defaults.fontNamePreference, Defaults.fontSizePreference]
        let saved = keys.map { standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value {
                    standard.set(value, forKey: key)
                } else {
                    standard.removeObject(forKey: key)
                }
            }
        }
        body(standard)
    }

    /// What ties an open dictionary entry to the font settings.
    ///
    /// `Style.current()` reads `UserDefaults`, which SwiftUI does not track, so a
    /// view body that resolves its style that way does not depend on the font: an
    /// entry left open in the Library follows a Settings change only if something
    /// else rebuilds it. `current(observing:)` reads the two observable
    /// properties, and those reads are the subscription. Drop either and the
    /// entry no longer depends on that setting, with nothing else to say so.
    @MainActor
    func testEntryStyleReadSubscribesToTheFontSettings() {
        let settings = SettingsModel(store: SettingsStore(defaults: defaults))
        let changes: [(String, () -> Void)] = [
            ("size", { settings.fontSize = 31 }),
            ("name", { settings.fontName = "Gentium Plus" }),
        ]
        for (what, change) in changes {
            let changed = OSAllocatedUnfairLock(initialState: false)
            withObservationTracking {
                _ = ChapterTextRenderer.Style.current(observing: settings)
            } onChange: {
                changed.withLock { $0 = true }
            }

            change()

            XCTAssertTrue(
                changed.withLock { $0 },
                "a font \(what) change does not invalidate a body that read the style"
            )
        }

        // And the style a re-run body resolves is the new one: the model's setter
        // has saved the value before SwiftUI gets to re-evaluate anything.
        withPreservedFontKeys { _ in
            let live = SettingsModel(store: SettingsStore())
            live.fontSize = 31
            live.fontName = "Gentium Plus"

            let style = ChapterTextRenderer.Style.current(observing: live)
            XCTAssertEqual(style.fontSize, 31)
            XCTAssertEqual(style.fontName, "Gentium Plus")
        }
    }

    func testRotationLockUsesInterfaceOrientationRatherThanWindowShape() {
        XCTAssertEqual(
            RotationLock(interfaceOrientation: .landscapeLeft),
            .landscape
        )
        XCTAssertEqual(
            RotationLock(interfaceOrientation: .landscapeRight),
            .landscape
        )
        XCTAssertEqual(
            RotationLock(interfaceOrientation: .portrait),
            .portrait
        )
        XCTAssertEqual(
            RotationLock(interfaceOrientation: .portraitUpsideDown),
            .portrait
        )
    }

    func testAboutFeedbackUsesTheForkIssueTracker() throws {
        let information = AboutInformation.current()
        let components = try XCTUnwrap(
            URLComponents(url: information.feedbackURL, resolvingAgainstBaseURL: false)
        )

        XCTAssertEqual(components.scheme, "https")
        XCTAssertEqual(components.host, "github.com")
        XCTAssertEqual(components.path, "/timTam97/pocketsword/issues/new")
        XCTAssertTrue(
            components.queryItems?.contains {
                $0.name == "title"
                    && $0.value == "SimpleScripture feedback"
            } ?? false
        )
        XCTAssertTrue(
            components.queryItems?.contains {
                $0.name == "body"
                    && ($0.value?.contains("\(information.version) (\(information.build))") ?? false)
            } ?? false
        )
    }

    func testAboutNoticesAreBundledAndMatchTheShippedComponents() throws {
        let store = try XCTUnwrap(PSContentStore.shared)
        XCTAssertEqual(Set(AboutNotice.modules.map(\.id)), Set(BundledModules.all))
        for module in AboutNotice.modules {
            XCTAssertEqual(module.version, store.moduleVersion(module.id), module.id)
        }
        // Read the installed app bundle, so missing Copy Resources membership fails.
        for notice in AboutNotice.all {
            XCTAssertGreaterThan(try notice.text().count, 100, notice.id)
        }
        let robinson = try XCTUnwrap(AboutNotice.modules.first { $0.id == "Robinson" })
        let robinsonText = try robinson.text()
        XCTAssertTrue(robinsonText.contains("CrossWire Bible Society"))
        XCTAssertTrue(robinsonText.contains("2002"))
        XCTAssertTrue(robinsonText.contains("2009"))
        XCTAssertTrue(robinsonText.contains("https://creativecommons.org/licenses/by-sa/3.0/"))
        XCTAssertTrue(robinsonText.contains("converted"))
        // What the interlinear data's licence asks for: the two credits, the link to
        // the source, the licence, and that it was changed.
        let stepBible = try AboutNotice.interlinear.text()
        XCTAssertTrue(stepBible.contains("STEPBible.org"))
        XCTAssertTrue(stepBible.contains("Tyndale House"))
        XCTAssertTrue(stepBible.contains("https://STEPBible.github.io/STEPBible-Data"))
        XCTAssertTrue(stepBible.contains("https://creativecommons.org/licenses/by/4.0/"))
        XCTAssertTrue(stepBible.contains("Changes made for this app"))
        let ezra = try XCTUnwrap(AboutNotice.fonts.first { $0.id == "ezra" })
        let ezraText = try ezra.text()
        XCTAssertTrue(ezraText.contains("Ralph Hancock and John Hudson"))
        XCTAssertTrue(ezraText.contains("MIT/X11 License"))
        XCTAssertTrue(ezraText.contains("SIL OPEN FONT LICENSE Version 1.1"))
        XCTAssertTrue(try AboutNotice.gpl.text().contains("NO WARRANTY"))
        XCTAssertTrue(try AboutNotice.creativeCommons.text().contains("8. Miscellaneous"))
    }

    @MainActor
    func testReferencePickerUsesStableBookIDsAndValidatedSelection() {
        let genesis = ReferencePickerBook(
            id: "Gen",
            name: "Genesis",
            shortName: "Gen",
            verseCounts: [31, 25]
        )
        let john = ReferencePickerBook(
            id: "John",
            name: "John",
            shortName: "Joh",
            verseCounts: [51, 25, 36]
        )
        let model = ReferencePickerModel(
            books: [genesis, john],
            currentReference: "John 3:16"
        )
        var selection: ReferencePickerSelection?
        model.onSelection = {
            selection = $0
        }

        XCTAssertEqual(model.currentBookID, "John")
        XCTAssertEqual(model.currentChapter, 3)
        XCTAssertEqual(
            model.indexEntries,
            [
                ReferencePickerIndexEntry(
                    shortName: "Gen",
                    bookID: "Gen"
                ),
                ReferencePickerIndexEntry(
                    shortName: "Joh",
                    bookID: "John"
                ),
            ]
        )

        model.openChapters(for: "John")
        model.openVerses(for: "John", chapter: 3)
        XCTAssertEqual(
            model.path,
            [
                .chapters(bookID: "John"),
                .verses(bookID: "John", chapter: 3),
            ]
        )

        model.select(bookID: "John", chapter: 3, verse: 16)
        XCTAssertEqual(
            selection,
            ReferencePickerSelection(
                bookName: "John",
                chapter: 3,
                verse: 16
            )
        )

        model.select(bookID: "John", chapter: 4, verse: 1)
        XCTAssertEqual(selection?.chapter, 3)
    }

    /// The iPad grid heads its books "Old Testament" and "New Testament": the
    /// versification's own testament numbers, each group in canonical order.
    @MainActor
    func testReferencePickerGroupsTheBooksByTestament() throws {
        let resolver = try XCTUnwrap(PSBookOSISResolver.shared)
        let model = ReferencePickerModel(
            books: resolver.books.map(ReferencePickerBook.init),
            layout: .grid
        )

        let testaments = model.testaments
        XCTAssertEqual(testaments.map(\.id), [1, 2])
        XCTAssertEqual(testaments.map(\.books.count), [39, 27])
        XCTAssertEqual(testaments.first?.books.first?.id, "Gen")
        XCTAssertEqual(testaments.first?.books.last?.id, "Mal")
        XCTAssertEqual(testaments.last?.books.first?.id, "Matt")
        XCTAssertEqual(testaments.last?.books.last?.id, "Rev")
        XCTAssertEqual(
            testaments.flatMap(\.books),
            model.books,
            "every book in exactly one group, in versification order"
        )
        // The iPhone sheet keeps its list unless asked otherwise.
        XCTAssertEqual(ReferencePickerModel().layout, .list)
    }

    func testReadingStateStoreLoadsLegacyPositionAndModules() throws {
        defaults.set("John 3", forKey: Defaults.lastRef)
        defaults.set("KJV-Test", forKey: Defaults.lastBible)
        defaults.set("MHCC-Test", forKey: Defaults.lastCommentary)
        defaults.set("16", forKey: Defaults.bibleVersePosition)
        defaults.set("17", forKey: Defaults.commentaryVersePosition)
        let store = ReadingStateStore(defaults: defaults)

        let snapshot = store.snapshot()

        XCTAssertEqual(snapshot.reference?.chapterRef, "John 3")
        XCTAssertEqual(snapshot.bibleModule, "KJV-Test")
        XCTAssertEqual(snapshot.commentaryModule, "MHCC-Test")
        XCTAssertEqual(snapshot.bibleVerse, 16)
        XCTAssertEqual(snapshot.commentaryVerse, 17)
    }

    func testReadingStateStorePersistsRouteWithoutChangingWireTypes() throws {
        let router = try XCTUnwrap(URLRouter())
        let store = ReadingStateStore(defaults: defaults)
        defaults.set("9", forKey: Defaults.commentaryVersePosition)

        let bibleRoute = try XCTUnwrap(router.route(
            for: URL(string: "sword://KJV/John+3:16")
        ))
        store.persist(bibleRoute)

        XCTAssertEqual(defaults.string(forKey: Defaults.lastRef), "John 3")
        XCTAssertEqual(
            defaults.string(forKey: Defaults.bibleVersePosition),
            "16"
        )
        XCTAssertEqual(
            defaults.string(forKey: Defaults.commentaryVersePosition),
            "9"
        )

        let commentaryRoute = try XCTUnwrap(router.route(
            for: URL(string: "sword://MHCC/Psalms+23:4")
        ))
        store.persist(commentaryRoute)

        XCTAssertEqual(defaults.string(forKey: Defaults.lastRef), "Psalms 23")
        XCTAssertEqual(
            defaults.string(forKey: Defaults.bibleVersePosition),
            "4"
        )
        XCTAssertEqual(
            defaults.string(forKey: Defaults.commentaryVersePosition),
            "4"
        )
    }

    func testBookmarkRuntimeIdentityIsExcludedFromPersistedSchema() throws {
        let bookmark = PSBookmark(
            name: "Hope",
            dateAdded: Date(timeIntervalSince1970: 10),
            dateLastAccessed: Date(timeIntervalSince1970: 20),
            bibleReference: "Romans 5:5"
        )

        let persisted = try XCTUnwrap(PSBookmarks.parseBookmarkObject(bookmark))
        let decoded = try XCTUnwrap(
            PSBookmarks.default().parseArray(persisted as? [Any]) as? PSBookmark
        )

        XCTAssertEqual(persisted.count, 5)
        XCTAssertNotEqual(decoded.id, bookmark.id)
        XCTAssertEqual(decoded.ref, bookmark.ref)
    }

    func testBookmarkStoreBuildsStableTypedTreeAndColor() throws {
        let bookmark = PSBookmark(
            name: "Hope",
            dateAdded: nil,
            dateLastAccessed: nil,
            bibleReference: "Romans 5:5"
        )
        let folder = PSBookmarkFolder(
            name: "Study",
            dateAdded: nil,
            dateLastAccessed: nil,
            rgbHexString: "#12ABEF",
            children: [bookmark]
        )
        let root = PSBookmarkFolder(
            name: "Bookmarks",
            dateAdded: nil,
            dateLastAccessed: nil,
            rgbHexString: nil,
            children: [folder]
        )
        let store = BookmarkStore(rootProvider: { root })

        let first = try XCTUnwrap(store.snapshot().first)
        let second = try XCTUnwrap(store.snapshot().first)

        XCTAssertEqual(first.id, folder.id)
        XCTAssertEqual(second.id, first.id)
        guard case .folder(let color, let children) = first.kind else {
            return XCTFail("Expected a folder snapshot")
        }
        XCTAssertEqual(color?.hexString, "#12ABEF")
        XCTAssertEqual(children.first?.id, bookmark.id)
        XCTAssertEqual(
            children.first?.kind,
            .bookmark(reference: "Romans 5:5")
        )
    }

    /// `updateFolder` throws having changed NOTHING when the id is not a folder.
    ///
    /// Validating after `renameObject` would leave the live `PSBookmarks` tree
    /// carrying the new name with no `commit()` behind it, for the next unrelated
    /// `commit()` to persist. Mutation-checked: moving the guard below
    /// `renameObject` turns this red on the name assertion.
    func testUpdateFolderOnANonFolderChangesNothing() throws {
        let bookmark = PSBookmark(
            name: "First",
            dateAdded: Date(timeIntervalSince1970: 10),
            dateLastAccessed: Date(timeIntervalSince1970: 20),
            bibleReference: "John 1:1"
        )
        let root = PSBookmarkFolder(
            name: "Bookmarks",
            dateAdded: nil,
            dateLastAccessed: nil,
            rgbHexString: nil,
            children: [bookmark]
        )
        var saveCount = 0
        let store = BookmarkStore(
            rootProvider: { root },
            save: {
                saveCount += 1
                return true
            },
            notificationCenter: NotificationCenter()
        )

        let accessedBefore = bookmark.dateLastAccessed

        // A bookmark id, not a folder id.
        XCTAssertThrowsError(
            try store.updateFolder(
                id: bookmark.id,
                name: "Renamed",
                color: BookmarkColor(hexString: "#12ABEF")
            )
        ) { error in
            XCTAssertEqual(error as? BookmarkMutationError, .missingNode)
        }

        XCTAssertEqual(
            bookmark.name, "First",
            "the rename must not have been applied to the live tree"
        )
        XCTAssertEqual(
            bookmark.dateLastAccessed, accessedBefore,
            "dateLastAccessed must not have been bumped either"
        )
        XCTAssertEqual(saveCount, 0, "nothing may be committed on the throwing path")
    }

    func testBookmarkStoreMutatesNestedTreeAndPreservesObjectIdentity() throws {
        let first = PSBookmark(
            name: "First",
            dateAdded: Date(timeIntervalSince1970: 10),
            dateLastAccessed: Date(timeIntervalSince1970: 20),
            bibleReference: "John 1:1"
        )
        let second = PSBookmark(
            name: "Second",
            dateAdded: Date(timeIntervalSince1970: 30),
            dateLastAccessed: Date(timeIntervalSince1970: 40),
            bibleReference: "John 1:2"
        )
        let folder = PSBookmarkFolder(
            name: "Study",
            dateAdded: nil,
            dateLastAccessed: nil,
            rgbHexString: nil,
            children: [first, second]
        )
        let root = PSBookmarkFolder(
            name: "Bookmarks",
            dateAdded: nil,
            dateLastAccessed: nil,
            rgbHexString: nil,
            children: [folder]
        )
        let center = NotificationCenter()
        var saveCount = 0
        var changeCount = 0
        let observer = center.addObserver(
            forName: .bookmarksChanged,
            object: nil,
            queue: nil
        ) { _ in
            changeCount += 1
        }
        defer { center.removeObserver(observer) }
        let store = BookmarkStore(
            rootProvider: { root },
            save: {
                saveCount += 1
                return true
            },
            notificationCenter: center
        )

        try store.addFolder(
            name: "Notes",
            color: BookmarkColor(hexString: "#12ABEF"),
            to: folder.id
        )
        let notes = try XCTUnwrap(
            store.children(in: folder.id).first { $0.name == "Notes" }
        )
        try store.updateFolder(
            id: notes.id,
            name: "Notes 2",
            color: BookmarkColor(hexString: "#FF0000")
        )
        store.reorder(
            parentID: folder.id,
            sources: [second.id],
            before: first.id
        )
        try store.rename(id: first.id, to: "Opening")

        let children = store.children(in: folder.id)
        XCTAssertEqual(children.map(\.id), [second.id, first.id, notes.id])
        XCTAssertEqual(children[1].name, "Opening")
        XCTAssertEqual(store.node(id: notes.id)?.name, "Notes 2")
        XCTAssertEqual(
            (folder.children?[1] as? PSBookmarkObject)?.id,
            first.id
        )
        XCTAssertEqual(
            (folder.children?[2] as? PSBookmarkFolder)?.rgbHexString,
            "#FF0000"
        )
        XCTAssertEqual(store.markAccessed(id: first.id), "John 1:1")
        XCTAssertTrue(store.remove(id: second.id))
        XCTAssertEqual(store.children(in: folder.id).map(\.id), [first.id, notes.id])
        XCTAssertEqual(saveCount, 6)
        XCTAssertEqual(changeCount, 5)
    }

    func testBookmarkStoreRejectsDuplicateAndInvalidFolderNames() throws {
        let folder = PSBookmarkFolder(
            name: "Study",
            dateAdded: nil,
            dateLastAccessed: nil,
            rgbHexString: nil,
            children: nil
        )
        let root = PSBookmarkFolder(
            name: "Bookmarks",
            dateAdded: nil,
            dateLastAccessed: nil,
            rgbHexString: nil,
            children: [folder]
        )
        let store = BookmarkStore(
            rootProvider: { root },
            save: { true },
            notificationCenter: NotificationCenter()
        )

        XCTAssertThrowsError(
            try store.addFolder(name: "Study", color: nil, to: nil)
        ) {
            XCTAssertEqual($0 as? BookmarkMutationError, .duplicateFolder)
        }
        XCTAssertThrowsError(
            try store.addFolder(
                name: "Bad\(AppConstants.folderSeparatorString)Name",
                color: nil,
                to: nil
            )
        ) {
            XCTAssertEqual($0 as? BookmarkMutationError, .invalidFolderName)
        }
    }

    /// A folder needs a name the reader can see.
    ///
    /// A blank one is a folder icon with no label; a second one beside it is refused
    /// as a "duplicate" of nothing visible; and at the top level its picker path is
    /// "", which the bookmark editor reads as the root, so nothing can be filed in
    /// it. Both Save buttons stay enabled — a `TextField` binding lags the last
    /// keystroke, so a `.disabled` bound to it would refuse a name typed quickly —
    /// which leaves the store as the place a blank name is turned away: with the
    /// error the separator already gets, and having changed NOTHING.
    ///
    /// The name is stored as typed (no trimming), and a BOOKMARK renamed to "" still
    /// falls back to its reference — that is a different rule, and it stays.
    func testBookmarkStoreRejectsBlankFolderNames() throws {
        let bookmark = PSBookmark(
            name: "Hope",
            dateAdded: nil,
            dateLastAccessed: nil,
            bibleReference: "Romans 5:5"
        )
        // The folder that is renamed sits one level below where the new one is
        // added, so neither call can be refused as a duplicate of a blank name the
        // other let through: each has to be refused for being blank.
        let notes = PSBookmarkFolder(
            name: "Notes",
            dateAdded: nil,
            dateLastAccessed: nil,
            rgbHexString: "#12ABEF",
            children: nil
        )
        let study = PSBookmarkFolder(
            name: "Study",
            dateAdded: nil,
            dateLastAccessed: nil,
            rgbHexString: nil,
            children: [notes]
        )
        let root = PSBookmarkFolder(
            name: "Bookmarks",
            dateAdded: nil,
            dateLastAccessed: nil,
            rgbHexString: nil,
            children: [study, bookmark]
        )
        var saveCount = 0
        let store = BookmarkStore(
            rootProvider: { root },
            save: {
                saveCount += 1
                return true
            },
            notificationCenter: NotificationCenter()
        )

        for blank in ["", " ", "\n\t "] {
            XCTAssertThrowsError(
                try store.addFolder(name: blank, color: nil, to: nil),
                "addFolder accepted \(blank.debugDescription)"
            ) {
                XCTAssertEqual($0 as? BookmarkMutationError, .invalidFolderName)
            }
            XCTAssertThrowsError(
                try store.rename(id: notes.id, to: blank),
                "rename accepted \(blank.debugDescription)"
            ) {
                XCTAssertEqual($0 as? BookmarkMutationError, .invalidFolderName)
            }
            XCTAssertThrowsError(
                try store.updateFolder(id: notes.id, name: blank, color: nil),
                "updateFolder accepted \(blank.debugDescription)"
            ) {
                XCTAssertEqual($0 as? BookmarkMutationError, .invalidFolderName)
            }
        }

        XCTAssertEqual(root.children?.count, 2)
        XCTAssertEqual(notes.name, "Notes")
        XCTAssertEqual(notes.rgbHexString, "#12ABEF")
        XCTAssertEqual(saveCount, 0, "nothing may be committed on the throwing path")

        // Only an all-blank name is refused; one with whitespace around it is kept
        // exactly as typed.
        try store.rename(id: notes.id, to: " Study notes ")
        XCTAssertEqual(notes.name, " Study notes ")

        try store.rename(id: bookmark.id, to: "")
        XCTAssertEqual(bookmark.name, "Romans 5:5")
    }

    /// The bookmark editor's folder picker hands `PSBookmarks.addBookmark` a NAME
    /// path, and that path has to resolve to the folder it names.
    ///
    /// The walk used to match ANY child by name. Folders are appended, so a bookmark
    /// described "Prayer" always sits before a folder "Prayer" created later: the
    /// bookmark matched, the walk stopped without descending, and every bookmark
    /// filed under "Prayer" — or under anything inside it — landed in the root, with
    /// no error and without the folder's highlight colour. A top-level folder called
    /// "Bookmarks" went the same way: its path is the root's own title, which was
    /// read as the root.
    ///
    /// `getBookmarkFolder` resolves against the singleton, so its children are
    /// swapped for the test and put back. Nothing here saves or posts.
    func testBookmarkFolderPathResolvesToTheFolderItNames() {
        func bookmark(_ name: String) -> PSBookmark {
            PSBookmark(
                name: name,
                dateAdded: nil,
                dateLastAccessed: nil,
                bibleReference: "Romans 5:5"
            )
        }
        func folder(_ name: String, _ children: [Any]? = nil) -> PSBookmarkFolder {
            PSBookmarkFolder(
                name: name,
                dateAdded: nil,
                dateLastAccessed: nil,
                rgbHexString: nil,
                children: children
            )
        }
        func resolve(_ path: String?) -> PSBookmarkFolder {
            PSBookmarks.getBookmarkFolder(forFolderString: path)
        }
        let bookmarks = PSBookmarks.default()
        let saved = bookmarks.children
        defer { bookmarks.children = saved }

        // A bookmark and a folder of the same name, in the order the app leaves them.
        let inner = folder("Inner")
        let prayer = folder("Prayer", [inner])
        bookmarks.children = [bookmark("Prayer"), prayer]
        let innerPath = "Prayer\(AppConstants.folderSeparatorString)Inner"

        XCTAssertEqual(
            BookmarkFolderPath.all(root: bookmarks).map(\.path),
            ["Prayer", innerPath],
            "the paths the picker offers"
        )
        XCTAssertIdentical(resolve("Prayer"), prayer)
        XCTAssertIdentical(resolve(innerPath), inner)

        // A top-level folder that shares the root's title.
        let title = NSLocalizedString("BookmarksTitle", comment: "")
        let titled = folder(title)
        bookmarks.children = [titled]

        XCTAssertIdentical(resolve(title), titled)

        // No path, and a path naming no folder, still mean the root.
        XCTAssertIdentical(resolve(nil), bookmarks)
        XCTAssertIdentical(resolve(""), bookmarks)
        XCTAssertIdentical(resolve("Nope"), bookmarks)
    }

    @MainActor
    func testLibraryBookmarkChildrenParticipateInObservation() throws {
        let root = PSBookmarkFolder(
            name: "Bookmarks",
            dateAdded: nil,
            dateLastAccessed: nil,
            rgbHexString: nil,
            children: nil
        )
        let library = LibraryModel(
            bookmarkStore: BookmarkStore(
                rootProvider: { root },
                save: { true },
                notificationCenter: NotificationCenter()
            ),
            historyStore: HistoryStore(
                defaults: defaults,
                cloudStore: HistoryCloudStoreStub(),
                notificationCenter: NotificationCenter()
            )
        )
        let changed = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = library.bookmarkChildren(in: nil).count
        } onChange: {
            changed.withLock { $0 = true }
        }

        try library.addBookmarkFolder(
            name: "Study",
            color: nil,
            parentID: nil
        )

        XCTAssertTrue(changed.withLock { $0 })
        XCTAssertEqual(library.bookmarkChildren(in: nil).first?.name, "Study")
    }

    func testHistoryStoreUsesNaturalIDsAndPersistsRemoval() throws {
        let firstDate = Date(timeIntervalSince1970: 200)
        let secondDate = Date(timeIntervalSince1970: 100)
        defaults.set(
            [
                ["John 3:16", "0", "KJV", firstDate],
                ["Psalms 23:4", "0", "KJV", secondDate],
            ],
            forKey: AppConstants.historyName
        )
        let cloud = HistoryCloudStoreStub()
        let center = NotificationCenter()
        var changeCount = 0
        let token = center.addObserver(
            forName: .historyChanged,
            object: nil,
            queue: nil
        ) { _ in
            changeCount += 1
        }
        defer { center.removeObserver(token) }
        let store = HistoryStore(
            defaults: defaults,
            cloudStore: cloud,
            notificationCenter: center
        )

        let entries = store.snapshot()

        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].id.reference, "John 3:16")
        XCTAssertEqual(entries[0].id.moduleName, "KJV")
        XCTAssertEqual(entries[0].id.dateAdded, firstDate)
        XCTAssertTrue(store.remove(id: entries[0].id))
        XCTAssertEqual(
            defaults.array(forKey: AppConstants.historyName)?.count,
            1
        )
        XCTAssertEqual(
            (cloud.values[AppConstants.historyName] as? [Any])?.count,
            1
        )
        XCTAssertEqual(changeCount, 1)
    }

    func testHistoryStoreOwnsExternalCloudNotificationAndInitialMerge() {
        let localDate = Date(timeIntervalSince1970: 100)
        let cloudDate = Date(timeIntervalSince1970: 200)
        defaults.set(
            [["Genesis 1:1", "0", "KJV", localDate]],
            forKey: AppConstants.historyName
        )
        let cloud = HistoryCloudStoreStub()
        cloud.set(
            [["John 3:16", "0", "KJV", cloudDate]],
            forKey: AppConstants.historyName
        )
        let center = NotificationCenter()
        let store = HistoryStore(
            defaults: defaults,
            cloudStore: cloud,
            notificationCenter: center
        )
        store.startCloudSync()
        defer { store.stopCloudSync() }

        center.post(
            name: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: cloud,
            userInfo: [
                NSUbiquitousKeyValueStoreChangeReasonKey:
                    NSNumber(
                        value: NSUbiquitousKeyValueStoreInitialSyncChange
                    ),
                NSUbiquitousKeyValueStoreChangedKeysKey:
                    [AppConstants.historyName],
            ]
        )

        let merged = defaults.array(forKey: AppConstants.historyName)
        XCTAssertEqual(merged?.count, 2)
        XCTAssertEqual((merged?.first as? [Any])?.first as? String, "John 3:16")
        XCTAssertEqual(
            (cloud.values[AppConstants.historyName] as? [Any])?.count,
            2
        )
    }

    /// A cloud store that counts what `HistoryStore` asks of it, and lets a test
    /// stand in for the system's answer to `synchronize()`.
    private final class LaunchSyncCloudStore: HistoryCloudStoring {
        private(set) var values: [String: Any] = [:]
        private(set) var writeCount = 0
        private(set) var synchronizeCount = 0
        var onSynchronize: (() -> Void)?

        func array(forKey defaultName: String) -> [Any]? {
            values[defaultName] as? [Any]
        }

        func set(_ value: Any?, forKey defaultName: String) {
            values[defaultName] = value
            writeCount += 1
        }

        func removeObject(forKey defaultName: String) {
            values.removeValue(forKey: defaultName)
        }

        func synchronize() -> Bool {
            synchronizeCount += 1
            onSynchronize?()
            return true
        }
    }

    /// iCloud reports what changed while the app was not running only when it is
    /// asked: `synchronize()`, called once the observer is registered, with the
    /// answer arriving as the change notification. Without the call a launch
    /// keeps its stale local list, and the next `addEntry` writes that list over
    /// the entries the other device made.
    func testStartingCloudSyncAsksForChangesMadeWhileTheAppWasNotRunning() {
        let sharedRow: [Any] = [
            "Genesis 1:1", "0", "KJV", Date(timeIntervalSince1970: 100),
        ]
        defaults.set([sharedRow], forKey: AppConstants.historyName)
        let cloud = LaunchSyncCloudStore()
        // The other device read John 3:16 while this one was not running. The
        // two lists share a tail, so the pinned merge loses nothing here.
        let otherDeviceRow: [Any] = [
            "John 3:16", "0", "KJV", Date(timeIntervalSince1970: 200),
        ]
        cloud.set(
            [otherDeviceRow, sharedRow],
            forKey: AppConstants.historyName
        )
        let center = NotificationCenter()
        let store = HistoryStore(
            defaults: defaults,
            cloudStore: cloud,
            notificationCenter: center
        )
        // The system answering `synchronize()` with the changes since the last
        // launch.
        cloud.onSynchronize = { [unowned cloud] in
            center.post(
                name: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                object: cloud,
                userInfo: [
                    NSUbiquitousKeyValueStoreChangeReasonKey:
                        NSNumber(value: NSUbiquitousKeyValueStoreServerChange),
                    NSUbiquitousKeyValueStoreChangedKeysKey:
                        [AppConstants.historyName],
                ]
            )
        }
        let writesBeforeLaunch = cloud.writeCount

        store.startCloudSync()
        defer { store.stopCloudSync() }

        XCTAssertEqual(cloud.synchronizeCount, 1)
        let merged = defaults.array(forKey: AppConstants.historyName)
        XCTAssertEqual(
            merged?.count,
            2,
            "The answer arrives while synchronize() is running, so it is "
                + "heard only if the observer was registered first."
        )
        XCTAssertEqual((merged?.first as? [Any])?.first as? String, "John 3:16")
        XCTAssertEqual((merged?.last as? [Any])?.first as? String, "Genesis 1:1")
        XCTAssertEqual(
            cloud.writeCount,
            writesBeforeLaunch,
            "The merged list is the cloud's own, so nothing is written back."
        )
        XCTAssertEqual(
            (cloud.values[AppConstants.historyName] as? [Any])?.count,
            2
        )

        // The observer is already registered, so a second start asks nothing.
        store.startCloudSync()
        XCTAssertEqual(cloud.synchronizeCount, 1)
    }

    /// `addEntry` seeds the app's persistent domain before a first entry, and
    /// those two calls address the domain by NAME whichever `UserDefaults` they
    /// are made on. Through an injected store they replaced the host app's own
    /// `bibleHistory` with an empty array, so a run of these tests emptied the
    /// reading history of the install that hosted them.
    func testAddEntryThroughAnInjectedStoreLeavesTheAppsOwnHistoryAlone() {
        let standard = UserDefaults.standard
        let saved = standard.array(forKey: AppConstants.historyName)
        defer {
            if let saved {
                standard.set(saved, forKey: AppConstants.historyName)
            } else {
                standard.removeObject(forKey: AppConstants.historyName)
            }
        }
        standard.set(
            [["Psalms 23:1", "0", "KJV", Date(timeIntervalSince1970: 1)]],
            forKey: AppConstants.historyName
        )

        defaults.set("Genesis 5", forKey: Defaults.lastRef)
        defaults.set("9", forKey: Defaults.bibleVersePosition)
        defaults.removeObject(forKey: AppConstants.historyName)
        XCTAssertNil(
            defaults.array(forKey: AppConstants.historyName),
            "The seeding is the first-entry path: the injected store must "
                + "start with no history, and must not see the app's."
        )

        let store = HistoryStore(
            defaults: defaults,
            cloudStore: HistoryCloudStoreStub(),
            notificationCenter: NotificationCenter(),
            moduleNameProvider: { _ in BundledModules.bible }
        )
        store.addEntry(mode: .bible)

        let appHistory = standard.array(forKey: AppConstants.historyName)
        XCTAssertEqual(appHistory?.count, 1)
        XCTAssertEqual(
            (appHistory?.first as? [Any])?.first as? String,
            "Psalms 23:1"
        )
        let injectedHistory = defaults.array(forKey: AppConstants.historyName)
        XCTAssertEqual(injectedHistory?.count, 1)
        XCTAssertEqual(
            (injectedHistory?.first as? [Any])?.first as? String,
            "Genesis 5:9"
        )
    }

    func testLaunchCoordinatorRunsOneShotMigrationsOffUIKit() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let documents = root.appendingPathComponent("Documents")
        let caches = root.appendingPathComponent("Caches")
        let installer = root.appendingPathComponent("InstallMgr")
        let temporary = root.appendingPathComponent("MMM")
        for directory in [documents, caches, installer, temporary] {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
        }
        for name in ["mods.d", "modules", "locales.d", "unused"] {
            try FileManager.default.createDirectory(
                at: documents.appendingPathComponent(name),
                withIntermediateDirectories: true
            )
        }
        let cachePath = caches.appendingPathComponent(
            "cache-\(BundledModules.morphGreek)-1.0"
        )
        XCTAssertTrue(
            FileManager.default.createFile(
                atPath: cachePath.path,
                contents: Data()
            )
        )

        defaults.set(true, forKey: Defaults.kjvRemoved)
        defaults.set("None", forKey: Defaults.strongsGreekModule)
        defaults.set("orphan", forKey: "fontNamePreference_")
        defaults.psSet(
            "Legacy Font",
            forPref: Defaults.fontNamePreference,
            module: BundledModules.bible
        )
        defaults.set("Nonsense 9", forKey: Defaults.lastRef)
        defaults.set("42", forKey: Defaults.bibleVersePosition)
        defaults.set(true, forKey: Defaults.insomniaPreference)
        var resetCount = 0
        let coordinator = LaunchCoordinator(
            defaults: defaults,
            notificationCenter: NotificationCenter(),
            paths: LaunchCoordinator.Paths(
                moduleRoot: documents.path,
                appSupportRoot: caches.path,
                installerRoot: installer.path,
                temporaryRoot: temporary.path
            ),
            moduleControllerAvailable: { true },
            resetModuleSelections: { resetCount += 1 },
            currentReference: { "Nonsense 9" },
            referenceResolves: { _ in false }
        )

        let result = coordinator.prepare()

        XCTAssertEqual(result, LaunchResult(shouldDisableIdleTimer: true))
        XCTAssertEqual(resetCount, 0)
        XCTAssertTrue(defaults.bool(forKey: Defaults.moduleChoiceRetired))
        XCTAssertTrue(defaults.bool(forKey: Defaults.globalFontOnly))
        XCTAssertTrue(defaults.bool(forKey: Defaults.lastRefValidated))
        XCTAssertTrue(defaults.bool(forKey: Defaults.dictKeyCaseFixed))
        XCTAssertTrue(defaults.bool(forKey: Defaults.swordRetired))
        XCTAssertTrue(defaults.bool(forKey: Defaults.interlinearIntroduced))
        XCTAssertNil(defaults.object(forKey: Defaults.kjvRemoved))
        XCTAssertNil(defaults.object(forKey: Defaults.strongsGreekModule))
        XCTAssertNil(defaults.object(forKey: "fontNamePreference_"))
        XCTAssertNil(
            defaults.psString(
                Defaults.fontNamePreference,
                forModule: BundledModules.bible
            )
        )
        XCTAssertEqual(defaults.string(forKey: Defaults.lastRef), "Genesis 1")
        XCTAssertEqual(
            defaults.string(forKey: Defaults.bibleVersePosition),
            "1"
        )
        XCTAssertEqual(
            defaults.string(forKey: Defaults.commentaryVersePosition),
            "1"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: cachePath.path))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: installer.path)
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: temporary.path)
        )
        for name in ["mods.d", "modules", "locales.d", "unused"] {
            XCTAssertFalse(
                FileManager.default.fileExists(
                    atPath: documents.appendingPathComponent(name).path
                )
            )
        }
    }

    /// A new install, an updated one and a reset one all show the same display
    /// menu, and an updated one is put there once.
    ///
    /// The update is from every row the opposite of its default, which no reader
    /// of 1.1 could have for the rows it did not have, and is the hardest case.
    @MainActor
    func testANewInstallAndAnUpdateShowTheInterlinearDisplay() throws {
        let store = try XCTUnwrap(PSContentStore.shared)
        let module = BundledModules.bible
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).path
        let coordinator = LaunchCoordinator(
            defaults: defaults,
            notificationCenter: NotificationCenter(),
            paths: LaunchCoordinator.Paths(
                moduleRoot: root, appSupportRoot: root,
                installerRoot: root + "/InstallMgr", temporaryRoot: root + "/MMM"
            ),
            moduleControllerAvailable: { true },
            resetModuleSelections: {},
            currentReference: { "Genesis 1" },
            referenceResolves: { _ in true }
        )
        let chrome = ReaderChromeModel()
        func assertTheDefaultDisplay(_ when: String, line: UInt = #line) {
            chrome.reloadDisplayToggles(
                forModule: module, store: store, defaults: defaults
            )
            XCTAssertEqual(chrome.strongsDisplay, .invisible, when, line: line)
            XCTAssertEqual(
                // The Strong's row shows its choice and not this value.
                chrome.displayToggleValues.filter { $0.key != "strongs" },
                ["morph": true, "headings": false, "footnotes": false,
                 "redLetter": true, "vpl": true, "interlinear": true],
                when, line: line
            )
        }
        func chooseTheOpposite() {
            StrongsDisplay.write(.off, forModule: module, defaults: defaults)
            for (id, value) in ["morph": false, "headings": true, "footnotes": true,
                                "redLetter": false, "vpl": false, "interlinear": false] {
                let row = chrome.displayToggles.first { $0.id == id }
                defaults.psSet(value, forPref: row!.preference, module: module)
            }
        }

        assertTheDefaultDisplay("Before anything is stored")
        XCTAssertNotNil(coordinator.prepare())
        assertTheDefaultDisplay("A new install's first launch")

        // An update: choices saved, and no flag yet.
        defaults.removeObject(forKey: Defaults.interlinearIntroduced)
        chooseTheOpposite()
        XCTAssertNotNil(coordinator.prepare())
        assertTheDefaultDisplay("The first launch after an update")

        // The reader's own choices from here on are theirs.
        chooseTheOpposite()
        XCTAssertNotNil(coordinator.prepare())
        chrome.reloadDisplayToggles(forModule: module, store: store, defaults: defaults)
        XCTAssertEqual(chrome.strongsDisplay, .off)
        XCTAssertEqual(
            chrome.displayToggleValues.filter { $0.key != "strongs" },
            ["morph": false, "headings": true, "footnotes": true,
             "redLetter": false, "vpl": false, "interlinear": false],
            "A later launch undid what the reader chose"
        )

        XCTAssertTrue(coordinator.resetPreferences())
        assertTheDefaultDisplay("After a reset")
    }

    /// The `lastRef` check runs at EVERY launch, not once.
    ///
    /// It was gated on `DefaultsLastRefValidated`, on the assumption that
    /// nothing after it could persist a ref the reader cannot resolve. The
    /// `sword://` router then did: a book in capitals was tested as "MALACHI 3"
    /// and stored as "MALACH1 3", on installs whose flag was long set. The
    /// router is fixed, but nothing repaired what it had stored — a blank reader
    /// at every launch, and in Debug the store's assertion before a held URL is
    /// replayed — until some other navigation overwrote the ref.
    ///
    /// The real resolver, because the rule is the reader's: the check resets
    /// exactly the refs the launch render would fail on. A ref it resolves is
    /// left byte for byte, with its positions — "Gen 3" included, the
    /// abbreviation the router stores as the link spelled it.
    func testLaunchCoordinatorRepairsAnUnresolvableReferenceAtEveryLaunch() throws {
        let resolver = try XCTUnwrap(PSBookOSISResolver.shared)
        let suite: UserDefaults = defaults
        // Nothing is created under it; the file sweeps find nothing to remove.
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let coordinator = LaunchCoordinator(
            defaults: suite,
            notificationCenter: NotificationCenter(),
            paths: LaunchCoordinator.Paths(
                moduleRoot: root.appendingPathComponent("Documents").path,
                appSupportRoot: root.appendingPathComponent("Caches").path,
                installerRoot: root.appendingPathComponent("InstallMgr").path,
                temporaryRoot: root.appendingPathComponent("MMM").path
            ),
            moduleControllerAvailable: { true },
            resetModuleSelections: {},
            currentReference: { suite.string(forKey: Defaults.lastRef) ?? "" },
            referenceResolves: { resolver.resolve(ref: $0) != nil }
        )
        let positionKeys = [
            Defaults.bibleVersePosition,
            Defaults.commentaryVersePosition,
            "bibleScrollPosition",
            "commentaryScrollPosition",
        ]

        // An install that has launched before: the one-shot this used to be has
        // run, and the old router has since stored a ref nothing resolves.
        suite.set(true, forKey: Defaults.lastRefValidated)
        suite.set("MALACH1 3", forKey: Defaults.lastRef)
        suite.set("10", forKey: Defaults.bibleVersePosition)
        suite.set("10", forKey: Defaults.commentaryVersePosition)
        suite.set("2400", forKey: "bibleScrollPosition")
        suite.set("900", forKey: "commentaryScrollPosition")

        XCTAssertNotNil(coordinator.prepare())

        XCTAssertEqual(suite.string(forKey: Defaults.lastRef), "Genesis 1")
        // All four describe the chapter read before the bad ref, and the launch
        // restore is by offset.
        XCTAssertEqual(
            positionKeys.map { suite.string(forKey: $0) },
            ["1", "1", "0", "0"]
        )
        XCTAssertTrue(suite.bool(forKey: Defaults.lastRefValidated))

        // A ref the reader resolves is not touched, and neither is its position.
        for reference in ["John 3", "Gen 3", "1 Corinthians 13"] {
            suite.set(reference, forKey: Defaults.lastRef)
            suite.set("16", forKey: Defaults.bibleVersePosition)
            suite.set("4", forKey: Defaults.commentaryVersePosition)
            suite.set("640", forKey: "bibleScrollPosition")
            suite.set("320", forKey: "commentaryScrollPosition")

            XCTAssertNotNil(coordinator.prepare())

            XCTAssertEqual(suite.string(forKey: Defaults.lastRef), reference)
            XCTAssertEqual(
                positionKeys.map { suite.string(forKey: $0) },
                ["16", "4", "640", "320"],
                "'\(reference)' resolves, and its position was reset"
            )
        }
    }

    func testLaunchCoordinatorResetPreservesLegacyKeysAndNotifications() {
        defaults.set(true, forKey: "reset_PocketSword")
        defaults.set("John 3", forKey: Defaults.lastRef)
        defaults.set(["history"], forKey: AppConstants.historyName)
        defaults.set("value", forKey: "loadedSWORDLocales-130708")
        defaults.psSet(
            true,
            forPref: Defaults.redLetterPreference,
            module: BundledModules.bible
        )
        let center = NotificationCenter()
        var resetNotifications = 0
        var redisplayNotifications = 0
        let resetObserver = center.addObserver(
            forName: .appStateDidReset,
            object: nil,
            queue: nil
        ) { _ in resetNotifications += 1 }
        let redisplayObserver = center.addObserver(
            forName: .redisplayPrimaryBible,
            object: nil,
            queue: nil
        ) { _ in redisplayNotifications += 1 }
        defer {
            center.removeObserver(resetObserver)
            center.removeObserver(redisplayObserver)
        }
        var resetSelections = 0
        let coordinator = LaunchCoordinator(
            defaults: defaults,
            notificationCenter: center,
            moduleControllerAvailable: { true },
            resetModuleSelections: { resetSelections += 1 }
        )

        XCTAssertTrue(coordinator.resetPreferences())

        XCTAssertNil(defaults.object(forKey: "reset_PocketSword"))
        XCTAssertNil(defaults.object(forKey: Defaults.lastRef))
        XCTAssertNil(defaults.object(forKey: AppConstants.historyName))
        XCTAssertNil(
            defaults.object(forKey: "loadedSWORDLocales-130708")
        )
        XCTAssertNil(
            defaults.object(
                forKey: defaults.psModuleKey(
                    Defaults.redLetterPreference,
                    BundledModules.bible
                )
            )
        )
        XCTAssertEqual(resetSelections, 1)
        XCTAssertEqual(resetNotifications, 1)
        XCTAssertEqual(redisplayNotifications, 1)
    }

    /// A reset returns EVERY row of the reader's display menu to its default.
    ///
    /// Verse Per Line was left behind. The reset removed the unsuffixed
    /// `vplPreference`, a key nothing has read since the toggle became per-module,
    /// and its per-module sweep did not list it. So Strong's, Morph, Headings,
    /// Footnotes and Red Letter went back to their defaults while a reader who had
    /// switched Verse Per Line off stayed in prose — although an absent key reads
    /// as ON, and `psDefaultOnPrefs` says so with the reset in mind.
    ///
    /// The keys come from `ReaderDisplayToggle.toggles`, not from a list written
    /// here, so an eighth row cannot be left out of the reset unnoticed.
    func testResetClearsEveryDisplayToggleTheReaderOffers() throws {
        let store = try XCTUnwrap(
            PSContentStore.shared,
            "PSContentStore.shared is required for the baked feature set."
        )
        let toggles = ReaderDisplayToggle.toggles(
            forModule: BundledModules.bible,
            store: store,
            hasInterlinear: true
        )
        XCTAssertEqual(toggles.count, 7)
        // Every key a row writes: the Strong's row writes three (`StrongsDisplay`).
        let preferences = toggles.flatMap(\.preferences)
        XCTAssertTrue(preferences.contains(Defaults.strongsUnderlinePreference))
        XCTAssertTrue(preferences.contains(Defaults.strongsInvisiblePreference))
        for preference in preferences {
            defaults.psSet(
                false,
                forPref: preference,
                module: BundledModules.bible
            )
        }
        let coordinator = LaunchCoordinator(
            defaults: defaults,
            notificationCenter: NotificationCenter(),
            moduleControllerAvailable: { true },
            resetModuleSelections: {}
        )

        XCTAssertTrue(coordinator.resetPreferences())

        for toggle in toggles {
            for preference in toggle.preferences {
                XCTAssertNil(
                    defaults.object(
                        forKey: defaults.psModuleKey(
                            preference,
                            BundledModules.bible
                        )
                    ),
                    "\(toggle.id)'s \(preference) survived the reset"
                )
            }
        }
        // The wire key spelled out, and what the reader then renders with.
        XCTAssertNil(defaults.object(forKey: "vplPreference_KJV"))
        XCTAssertTrue(
            defaults.psBool(
                Defaults.vplPreference,
                forModule: BundledModules.bible
            )
        )
        // Strong's was Off (every key written false) and is the default again:
        // the reader has not chosen since the reset.
        XCTAssertEqual(
            StrongsDisplay.current(forModule: BundledModules.bible, defaults: defaults),
            .invisible
        )
    }

    /// The primaries resolved at launch are a Bible and a commentary, not merely
    /// two modules that ship.
    ///
    /// `reloadLast*` used to honour any persisted name the store had a type for, so
    /// a `lastCommentary` naming a lexicon — which `sword://StrongsRealGreek/John+3:16`
    /// could write, before the router learned to ignore such a host — came back as
    /// the commentary at every launch. A lexicon has no chapters and there is no
    /// module picker, so the commentary pane stayed empty. A name of the wrong kind
    /// now falls back to the bundled module and is rewritten, exactly like a name
    /// that is not shipped at all.
    ///
    /// `reloadLast*` resolves against `UserDefaults.standard` (the singleton has no
    /// injectable defaults), so both keys and both primaries are put back.
    func testAPersistedLexiconIsNotRestoredAsAReadingModule() {
        let controller: PSModuleController = PSModuleController.default()
        let standard = UserDefaults.standard
        let previousBible = controller.primaryBibleName
        let previousCommentary = controller.primaryCommentaryName
        let previousLastBible = standard.string(forKey: Defaults.lastBible)
        let previousLastCommentary = standard.string(forKey: Defaults.lastCommentary)
        defer {
            controller.primaryBibleName = previousBible
            controller.primaryCommentaryName = previousCommentary
            standard.set(previousLastBible, forKey: Defaults.lastBible)
            standard.set(previousLastCommentary, forKey: Defaults.lastCommentary)
        }

        standard.set(BundledModules.strongsGreek, forKey: Defaults.lastCommentary)
        standard.set(BundledModules.commentary, forKey: Defaults.lastBible)
        controller.reloadLastCommentary()
        controller.reloadLastBible()

        XCTAssertEqual(controller.primaryCommentaryName, BundledModules.commentary)
        XCTAssertEqual(
            standard.string(forKey: Defaults.lastCommentary),
            BundledModules.commentary
        )
        XCTAssertEqual(controller.primaryBibleName, BundledModules.bible)
        XCTAssertEqual(
            standard.string(forKey: Defaults.lastBible),
            BundledModules.bible
        )
    }

    /// A reset has to TAKE in the live models, not just in the defaults plist.
    ///
    /// `resetPreferences()` removes `fontNamePreference` / `fontSizePreference` /
    /// `insomniaPreference` / `bibleHistory` from under models that have cached them
    /// — at launch, AFTER `AppSession.start()` has run, because `didFinishLaunching`
    /// precedes `RootView`'s `.task`.
    ///
    /// Also pins the half that is easy to get wrong: the reload must NOT write the
    /// cached values back. `SettingsModel`'s properties persist themselves from
    /// `didSet`, so assigning them individually would re-create the deleted keys.
    @MainActor
    func testAppStateResetReloadsTheModelsThatCachedRemovedPreferences() {
        defaults.set("John 3", forKey: Defaults.lastRef)
        defaults.set("Gentium Plus", forKey: Defaults.fontNamePreference)
        defaults.set(18, forKey: Defaults.fontSizePreference)
        defaults.set(true, forKey: Defaults.insomniaPreference)
        defaults.set(
            [[
                "John 3:16",
                "0",
                BundledModules.bible,
                Date(timeIntervalSince1970: 1),
            ]],
            forKey: AppConstants.historyName
        )

        let settings = SettingsModel(store: SettingsStore(defaults: defaults))
        let library = LibraryModel(
            bookmarkStore: BookmarkStore(
                rootProvider: { PSBookmarkFolder() },
                save: { true },
                notificationCenter: NotificationCenter()
            ),
            historyStore: HistoryStore(
                defaults: defaults,
                cloudStore: HistoryCloudStoreStub(),
                notificationCenter: NotificationCenter()
            ),
            notificationCenter: NotificationCenter()
        )
        let saved = LexiconEntryID(module: BundledModules.strongsGreek, key: "26")
        let read = LexiconEntryID(module: BundledModules.strongsHebrew, key: "430")
        let dictionaryStore = DictionaryStore(
            defaults: defaults, moduleProvider: { nil }, moduleLoader: { _ in }
        )
        dictionaryStore.setSaved(true, saved)
        dictionaryStore.addRecent(read)
        let dictionary = DictionaryModel(store: dictionaryStore)
        dictionary.reload()
        let session = AppSession(
            settings: settings,
            library: library,
            dictionary: dictionary,
            readingStore: ReadingStateStore(defaults: defaults)
        )
        session.start()

        XCTAssertEqual(settings.fontName, "Gentium Plus")
        XCTAssertEqual(settings.fontSize, 18)
        XCTAssertTrue(settings.keepScreenAwake)
        XCTAssertEqual(library.history.count, 1)
        XCTAssertEqual(session.reading.reference?.chapterRef, "John 3")

        // The handler is delivered on `OperationQueue.main`, so the test has to wait
        // for it. This probe is registered on the same center AFTER `start()`:
        // NotificationCenter delivers to observers in registration order and both
        // blocks land on the same serial queue, so by the time it fulfils the
        // session's handler has finished. (Deliberately NOT an
        // `XCTNSPredicateExpectation` — XCTest does not promise to evaluate the
        // predicate on the main thread, and reading these `@MainActor` models from
        // it would need `MainActor.assumeIsolated`, which traps rather than fails.)
        let handled = expectation(description: "appStateDidReset handled")
        let probe = NotificationCenter.default.addObserver(
            forName: .appStateDidReset,
            object: nil,
            queue: .main
        ) { _ in handled.fulfill() }
        defer { NotificationCenter.default.removeObserver(probe) }

        // The real coordinator, on the real center — the observer is registered
        // there — with only `defaults` and the module-controller seams stubbed.
        let coordinator = LaunchCoordinator(
            defaults: defaults,
            moduleControllerAvailable: { true },
            resetModuleSelections: {}
        )
        XCTAssertTrue(coordinator.resetPreferences())
        wait(for: [handled], timeout: 5)

        XCTAssertEqual(settings.fontName, AppConstants.defaultFontName)
        XCTAssertEqual(settings.fontSize, 20)
        XCTAssertFalse(settings.keepScreenAwake)
        XCTAssertTrue(library.history.isEmpty)
        XCTAssertEqual(dictionary.recent, [])
        XCTAssertEqual(dictionary.saved.map(\.id), [saved])
        XCTAssertEqual(session.reading.reference?.chapterRef, "Genesis 1")
        // The reload read the defaults; it must not have written them back.
        XCTAssertNil(defaults.object(forKey: Defaults.fontNamePreference))
        XCTAssertNil(defaults.object(forKey: Defaults.insomniaPreference))
    }

    /// The reset must leave a USABLE module selection behind.
    ///
    /// `resetModuleSelections` clears all three primaries, and the singleton only
    /// resolves them in `init`, so without re-resolving the reading ones the reader
    /// is blank until the next launch.
    ///
    /// Uses a private center so the reset's posts cannot reach an `AppSession`
    /// another test started. `reloadLast*` resolves against
    /// `UserDefaults.standard` (the singleton has no injectable defaults), so the
    /// two keys are cleared there first — the same writes the app makes at every
    /// launch, which makes the bundled-default fallback deterministic.
    @MainActor
    func testResetRestoresThePrimaryReadingModules() {
        let controller: PSModuleController = PSModuleController.default()
        let previousDictionary = controller.primaryDictionaryName
        defer { controller.primaryDictionaryName = previousDictionary }
        UserDefaults.standard.removeObject(forKey: Defaults.lastBible)
        UserDefaults.standard.removeObject(forKey: Defaults.lastCommentary)
        let coordinator = LaunchCoordinator(
            defaults: defaults,
            notificationCenter: NotificationCenter()
        )

        XCTAssertTrue(coordinator.resetPreferences())

        XCTAssertEqual(controller.primaryBibleName, BundledModules.bible)
        XCTAssertEqual(
            controller.primaryCommentaryName,
            BundledModules.commentary
        )
        // The lexicon is deliberately NOT restored: `lastDictionary` is gone, and
        // "none selected" is the fresh-install state.
        XCTAssertNil(controller.primaryDictionaryName)
    }

    func testSearchOptionsStorePreservesLegacyKeysAndEnumOrdinals() {
        let store = SearchOptionsStore(defaults: defaults)
        store.save(
            SearchOptionsSnapshot(
                fuzzy: true,
                matchType: .ExactSearch,
                range: .BookRange
            )
        )

        let snapshot = store.snapshot()

        XCTAssertTrue(snapshot.fuzzy)
        XCTAssertEqual(snapshot.matchType, .ExactSearch)
        XCTAssertEqual(snapshot.range, .BookRange)
        XCTAssertEqual(
            defaults.integer(forKey: Defaults.lastSearchType),
            PSSearchType.ExactSearch.rawValue
        )
        XCTAssertEqual(
            defaults.integer(forKey: Defaults.lastSearchRange),
            PSSearchRange.BookRange.rawValue
        )
    }

    @MainActor
    func testSearchWorkspaceReselectionRequestsKeyboardFocus() {
        let session = AppSession(selectedWorkspace: .search)

        XCTAssertEqual(session.searchFocusRequest, 0)

        session.selectedWorkspace = .search
        XCTAssertEqual(session.searchFocusRequest, 1)

        session.selectedWorkspace = .read
        session.selectedWorkspace = .search
        XCTAssertEqual(
            session.searchFocusRequest,
            1,
            "Entering Search from another workspace is not a reselection."
        )
    }

    @MainActor
    func testSearchResultClipboardCopiesReferenceAndNormalizedText() {
        XCTAssertEqual(
            SearchResultClipboardText.make(
                reference: "John 3:16",
                text: "For God so loved\n  the world"
            ),
            "John 3:16 For God so loved the world"
        )
        XCTAssertEqual(
            SearchResultClipboardText.make(
                reference: "John 3:16",
                text: nil
            ),
            "John 3:16"
        )

        let pasteboard = UIPasteboard.general
        defer { pasteboard.string = nil }

        SearchResultClipboard.copy(
            reference: "John 3:16",
            text: "For God so loved\n  the world",
            to: pasteboard
        )
        XCTAssertEqual(
            pasteboard.string,
            "John 3:16 For God so loved the world"
        )
    }

    @MainActor
    func testSearchModelUsesNaturalResultIdentity() {
        let model = SearchModel(
            optionsStore: SearchOptionsStore(defaults: defaults),
            indexCoordinator: SearchIndexCoordinator(
                freshnessProvider: { _ in true },
                buildOperation: { _, _ in }
            )
        )
        let result = PSSearchResult(
            reference: "John 3:16",
            fullText: "For God so loved the world"
        )
        result.strongsMarks = [11..<16]
        result.strongsHeadings = [PSMarkedText(text: "A Psalm", marks: [0..<7])]
        let word = FoundOriginalWord(original: "כָּל־", gloss: "all", script: .hebrew)
        result.originalWords = [word]

        model.setResults([result])

        XCTAssertEqual(model.results.first?.id, "John 3:16")
        XCTAssertEqual(model.results.first?.text, "For God so loved the world")
        // The marks the query made, carried onto the row as they are.
        XCTAssertEqual(model.results.first?.strongsMarks, [11..<16])
        XCTAssertEqual(model.results.first?.strongsHeadings,
                       [PSMarkedText(text: "A Psalm", marks: [0..<7])])
        XCTAssertEqual(model.results.first?.originalWords, [word])
    }

    /// A SECOND "Find all occurrences" must run the new term, not re-show the
    /// previous one's results.
    ///
    /// `SearchView.configure(...)` runs once per launch behind a `@State` guard, so
    /// seeding it would only work for the first Strong's search (tapping H1254
    /// showed H430's results). `startStrongsQuery` drives the model directly.
    @MainActor
    func testRepeatedStrongsQueriesEachRunTheirOwnTerm() async {
        // The query runs on a global queue, so the expressions are collected
        // behind a lock and awaited rather than read straight after the call.
        let collector = ExpressionCollector()
        let model = SearchModel(
            optionsStore: SearchOptionsStore(defaults: defaults),
            indexCoordinator: SearchIndexCoordinator(
                freshnessProvider: { _ in true },
                buildOperation: { _, _ in }
            ),
            debounceInterval: 0,
            featureProvider: { _, _ in true },
            queryOperation: { _, expression, _, _, _ in
                collector.record(expression)
                return [
                    PSSearchResult(
                        reference: "Genesis 1:1",
                        fullText: "In the beginning"
                    ),
                ]
            }
        )
        model.configure(
            modules: [SearchModuleChoice(id: "KJV", kind: .bible)],
            preferredModule: "KJV",
            currentBookName: "Genesis",
            restoring: nil
        )

        model.startStrongsQuery("H430", currentBookName: "Genesis")
        XCTAssertEqual(model.query, "H430")
        XCTAssertTrue(model.strongsSearch)
        await collector.wait(forCount: 1, in: self)

        // The second lookup is the one that matters.
        model.startStrongsQuery("H1254", currentBookName: "Genesis")
        XCTAssertEqual(
            model.query,
            "H1254",
            "A second Strong's lookup must replace the query, not keep the first."
        )
        await collector.wait(forCount: 2, in: self)

        let expressions = collector.snapshot()
        XCTAssertTrue(
            expressions[0].contains("430"),
            "First query should search H430; got \(expressions[0])"
        )
        XCTAssertTrue(
            expressions[1].contains("1254"),
            "Second query should search H1254; got \(expressions[1])"
        )

        // An empty or whitespace-only term is ignored rather than clearing the
        // query, so a malformed link cannot wipe a good search.
        model.startStrongsQuery("   ", currentBookName: "Genesis")
        XCTAssertEqual(model.query, "H1254")
        XCTAssertEqual(collector.snapshot().count, 2)
    }

    /// A Strong's lookup made BEFORE the Search workspace has ever appeared must
    /// still turn Strong's mode on.
    ///
    /// `strongsAvailable` is only resolved by `applyModule` during `configure(...)`,
    /// which has not run if the user went straight from the reader to a Strong's
    /// link on a fresh launch. Reading its `false` default would switch the mode
    /// off and search for the literal text "H430".
    ///
    /// So this test deliberately does NOT call `configure(...)` first. That absence
    /// is the whole point.
    @MainActor
    func testStrongsQueryEnablesStrongsModeBeforeTheWorkspaceIsConfigured() {
        let model = SearchModel(
            optionsStore: SearchOptionsStore(defaults: defaults),
            indexCoordinator: SearchIndexCoordinator(
                freshnessProvider: { _ in true },
                buildOperation: { _, _ in }
            ),
            debounceInterval: 0,
            // Would be `true` for KJV, but it is never consulted here: nothing has
            // resolved a module yet, which is exactly the unconfigured state.
            featureProvider: { _, _ in true },
            queryOperation: { _, _, _, _, _ in [] }
        )

        XCTAssertFalse(
            model.strongsAvailable,
            "Precondition: an unconfigured model has not resolved its module."
        )

        model.startStrongsQuery("H430", currentBookName: nil)

        XCTAssertEqual(model.query, "H430")
        XCTAssertTrue(
            model.strongsSearch,
            "Strong's mode must be on — the term IS a Strong's number, and with the "
                + "mode off the query searches for the literal text \"H430\"."
        )

        // A genuine user edit still runs its side effects immediately, and must not
        // undo the seeded mode before a module has been resolved.
        model.fuzzySearch = true
        XCTAssertTrue(
            model.strongsSearch,
            "an option mutation must not clear the mode before a module is resolved."
        )
    }

    /// A model-originated seed must run exactly one search.
    ///
    /// Search input side effects run in the properties' `didSet` observers, while
    /// `startStrongsQuery` marks its writes as internal and schedules once
    /// explicitly.
    @MainActor
    func testSeededStrongsQueryRunsExactlyOnce() async {
        let collector = ExpressionCollector()
        let model = SearchModel(
            optionsStore: SearchOptionsStore(defaults: defaults),
            indexCoordinator: SearchIndexCoordinator(
                freshnessProvider: { _ in true },
                buildOperation: { _, _ in }
            ),
            debounceInterval: 0,
            featureProvider: { _, _ in true },
            queryOperation: { _, expression, _, _, _ in
                collector.record(expression)
                return []
            }
        )
        model.configure(
            modules: [SearchModuleChoice(id: "KJV", kind: .bible)],
            preferredModule: "KJV",
            currentBookName: "Genesis",
            restoring: nil
        )

        model.startStrongsQuery("H430", currentBookName: "Genesis")
        await collector.wait(forCount: 1, in: self)
        try? await Task.sleep(for: .milliseconds(150))

        XCTAssertEqual(
            collector.snapshot().count, 1,
            "the seeded query must run once; the onChange echoes are not user edits"
        )
        XCTAssertTrue(model.strongsSearch)
        XCTAssertEqual(model.query, "H430")
    }

    /// A genuine user edit still schedules after a model-originated mutation.
    ///
    /// The user write is handled synchronously by the property's observer, so a later
    /// internal write cannot erase its provenance before an `.onChange` callback.
    @MainActor
    func testUserEditAfterAnInternalMutationStillRunsASearch() async {
        let collector = ExpressionCollector()
        let model = SearchModel(
            optionsStore: SearchOptionsStore(defaults: defaults),
            indexCoordinator: SearchIndexCoordinator(
                freshnessProvider: { _ in true },
                buildOperation: { _, _ in }
            ),
            debounceInterval: 0,
            featureProvider: { _, _ in true },
            queryOperation: { _, expression, _, _, _ in
                collector.record(expression)
                return []
            }
        )
        model.configure(
            modules: [SearchModuleChoice(id: "KJV", kind: .bible)],
            preferredModule: "KJV",
            currentBookName: "Genesis",
            restoring: nil
        )

        model.startStrongsQuery("H430", currentBookName: "Genesis")
        await collector.wait(forCount: 1, in: self)

        // The user now types over it.
        model.query = "light"
        await collector.wait(forCount: 2, in: self)

        XCTAssertEqual(
            collector.snapshot().count, 2,
            "a real edit after a suppressed echo must still search"
        )
    }

    // MARK: Text selected in the reader (issue #11)

    /// The edit menu's Search comes from `buildMenu(with:)` on `UIWindowScene`,
    /// which has none from UIKit. Two of them would mean UIKit now has one too,
    /// and that the app's is hiding it.
    ///
    /// On the class every scene has, and not a subclass: a scene restored from
    /// before an update is a plain `UIWindowScene`, and had no Search.
    @MainActor
    func testTheWindowSceneAddsSearchToTheEditMenu() throws {
        var count: UInt32 = 0
        let methods = try XCTUnwrap(class_copyMethodList(UIWindowScene.self, &count))
        defer { free(methods) }
        let own = (0..<Int(count)).filter {
            method_getName(methods[$0]) == #selector(UIResponder.buildMenu(with:))
        }
        XCTAssertEqual(own.count, 1)
        XCTAssertNotNil(ReaderEditMenu.reading)
    }

    /// Searching for selected text searches the module it was selected in, all
    /// of it, for text, whatever Search was last used for. What the user chose
    /// stays: the match type and Fuzzy on screen, and every saved option.
    @MainActor
    func testATextQueryLeavesTheUsersOptionsAlone() async {
        defaults.set(PSSearchRange.NTRange.rawValue, forKey: Defaults.lastSearchRange)
        defaults.set(PSSearchType.OrSearch.rawValue, forKey: Defaults.lastSearchType)
        let saved = SearchOptionsStore(defaults: defaults).snapshot()
        let collector = ExpressionCollector()
        let model = strongsLookupModel(recordingInto: collector)
        model.configure(
            modules: [
                SearchModuleChoice(id: "KJV", kind: .bible),
                SearchModuleChoice(id: "MHCC", kind: .commentary),
            ],
            preferredModule: "KJV",
            currentBookName: "Genesis",
            restoring: nil
        )
        // The searches before it: a Strong's number, then the commentary.
        model.startStrongsQuery("H430", currentBookName: "Genesis")
        await collector.wait(forCount: 1, in: self)
        XCTAssertTrue(model.strongsSearch)

        model.startTextQuery("\"his neighbour\"", module: "MHCC")
        XCTAssertEqual(model.module, "MHCC")
        XCTAssertEqual(model.moduleKind, .commentary)
        await collector.wait(forCount: 2, in: self)

        model.startTextQuery("neighbour", module: "KJV")
        XCTAssertEqual(model.module, "KJV")
        XCTAssertEqual(model.moduleKind, .bible)
        XCTAssertFalse(model.strongsSearch)
        XCTAssertEqual(model.query, "neighbour")
        XCTAssertEqual(model.highlightTerms, ["neighbour"])
        await collector.wait(forCount: 3, in: self)

        XCTAssertEqual(collector.snapshot(), [
            "KJV|lemmas:((\"H430\" OR \"H0430\"))|0|-",
            "MHCC|text_norm:\"his neighbour\"|0|-",
            "KJV|text_norm:\"neighbour\"|0|-",
        ])
        XCTAssertEqual(model.range, .AllRange)
        XCTAssertEqual(model.matchType, .OrSearch)
        XCTAssertEqual(SearchOptionsStore(defaults: defaults).snapshot(), saved)
    }

    /// The same, before Search has ever been shown: `configure(...)` runs the
    /// query it finds waiting.
    @MainActor
    func testATextQueryBeforeSearchAppearsRunsWhenItDoes() async {
        defaults.set(PSSearchRange.NTRange.rawValue, forKey: Defaults.lastSearchRange)
        let collector = ExpressionCollector()
        let model = strongsLookupModel(recordingInto: collector)
        model.startTextQuery("\"his neighbour\"", module: "MHCC")
        model.configure(
            modules: [
                SearchModuleChoice(id: "KJV", kind: .bible),
                SearchModuleChoice(id: "MHCC", kind: .commentary),
            ],
            // The pane the reader is on, which is where the text was selected.
            preferredModule: "MHCC",
            currentBookName: "Genesis",
            restoring: nil
        )
        await collector.wait(forCount: 1, in: self)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(collector.snapshot(), ["MHCC|text_norm:\"his neighbour\"|0|-"])
    }

    /// A module cannot change while an index is being built, so a query for the
    /// other one waits for the build, keeps its text, and then runs where it was
    /// meant to. One for the module being built just waits.
    @MainActor
    func testATextQueryForAnotherModuleWaitsForTheIndexBuild() async {
        for (requested, others) in [("MHCC", []), ("KJV", ["MHCC"])] {
            let collector = ExpressionCollector()
            let releaseBuild = DispatchSemaphore(value: 0)
            let buildStarted = expectation(description: "Index build started")
            let coordinator = SearchIndexCoordinator(
                freshnessProvider: { $0 == "MHCC" },
                buildGate: SearchIndexBuildGate(),
                buildOperation: { _, _ in
                    buildStarted.fulfill()
                    releaseBuild.wait()
                }
            )
            let model = SearchModel(
                optionsStore: SearchOptionsStore(defaults: defaults),
                indexCoordinator: coordinator,
                debounceInterval: 0,
                featureProvider: { _, _ in false },
                queryOperation: { module, expression, _, _, _ in
                    collector.record("\(module)|\(expression)")
                    return []
                }
            )
            model.configure(
                modules: [
                    SearchModuleChoice(id: "KJV", kind: .bible),
                    SearchModuleChoice(id: "MHCC", kind: .commentary),
                ],
                preferredModule: "KJV",
                currentBookName: "Genesis",
                restoring: nil
            )
            model.startIndexBuild()
            await fulfillment(of: [buildStarted], timeout: 2)

            // Only the last one asked for counts.
            for other in others { model.startTextQuery("law", module: other) }
            model.startTextQuery("neighbour", module: requested)
            XCTAssertEqual(model.module, "KJV")
            XCTAssertEqual(coordinator.state, .building(progress: 0))
            XCTAssertEqual(model.query, "neighbour")
            XCTAssertEqual(collector.snapshot(), [])

            releaseBuild.signal()
            await collector.wait(forCount: 1, in: self)
            XCTAssertEqual(collector.snapshot(), ["\(requested)|text_norm:\"neighbour\""])
            XCTAssertEqual(model.module, requested)
        }
    }

    /// The reader's half: the search is for the pane on screen, and Search is
    /// shown.
    @MainActor
    func testSearchingForASelectionShowsSearchInItsPanesModule() async throws {
        let collector = ExpressionCollector()
        let model = strongsLookupModel(recordingInto: collector)
        model.configure(
            modules: [
                SearchModuleChoice(id: "KJV", kind: .bible),
                SearchModuleChoice(id: "MHCC", kind: .commentary),
            ],
            preferredModule: "KJV",
            currentBookName: "Genesis",
            restoring: nil
        )
        let session = AppSession(selectedWorkspace: .read, search: model,
                                 dismissKeyboard: {})
        let workspace = ReadingWorkspaceModel(session: session)
        XCTAssertEqual(workspace.commentary.moduleName, "MHCC")

        workspace.searchSelection("neighbour")
        XCTAssertEqual(session.selectedWorkspace, .search)
        XCTAssertEqual(model.module, "KJV")
        await collector.wait(forCount: 1, in: self)

        session.selectedWorkspace = .read
        workspace.mode = .commentary
        workspace.searchSelection("grace")
        XCTAssertEqual(session.selectedWorkspace, .search)
        XCTAssertEqual(model.module, "MHCC")
        await collector.wait(forCount: 2, in: self)
        XCTAssertEqual(collector.snapshot(), [
            "KJV|text_norm:\"neighbour\"|0|-", "MHCC|text_norm:\"grace\"|0|-",
        ])
    }

    /// A module that genuinely has no Strong's index still clears the mode: once a
    /// module IS resolved and does not advertise Strong's, the mode goes off.
    @MainActor
    func testStrongsQueryRespectsAModuleWithoutStrongs() {
        let model = SearchModel(
            optionsStore: SearchOptionsStore(defaults: defaults),
            indexCoordinator: SearchIndexCoordinator(
                freshnessProvider: { _ in true },
                buildOperation: { _, _ in }
            ),
            debounceInterval: 0,
            featureProvider: { _, _ in false },
            queryOperation: { _, _, _, _, _ in [] }
        )
        model.configure(
            modules: [SearchModuleChoice(id: "MHCC", kind: .commentary)],
            preferredModule: "MHCC",
            currentBookName: nil,
            restoring: nil
        )
        XCTAssertFalse(model.strongsAvailable)

        model.startStrongsQuery("H430", currentBookName: nil)

        XCTAssertEqual(model.query, "H430")
        XCTAssertFalse(
            model.strongsSearch,
            "MHCC advertises no Strong's, so the mode must stay off."
        )
    }

    @MainActor
    func testUserOptionMutationPersistsAndScopesImmediately() {
        let model = SearchModel(
            optionsStore: SearchOptionsStore(defaults: defaults),
            indexCoordinator: SearchIndexCoordinator(
                freshnessProvider: { _ in true },
                buildOperation: { _, _ in }
            )
        )
        model.configure(
            modules: [SearchModuleChoice(id: "KJV", kind: .bible)],
            preferredModule: "KJV",
            currentBookName: "Genesis",
            restoring: nil
        )

        model.range = .BookRange

        XCTAssertEqual(model.bookName, "Genesis")
        XCTAssertEqual(
            defaults.integer(forKey: Defaults.lastSearchRange),
            PSSearchRange.BookRange.rawValue
        )
    }

    @MainActor
    func testModuleCannotChangeWhileItsIndexBuildIsRunning() async {
        let buildStarted = expectation(description: "Index build started")
        let buildFinished = expectation(description: "Index build finished")
        let releaseBuild = DispatchSemaphore(value: 0)
        let coordinator = SearchIndexCoordinator(
            freshnessProvider: { _ in false },
            buildGate: SearchIndexBuildGate(),
            buildOperation: { module, _ in
                XCTAssertEqual(module, "KJV")
                buildStarted.fulfill()
                releaseBuild.wait()
            }
        )
        var startedModules: [String] = []
        var finishedModules: [String] = []
        let model = SearchModel(
            optionsStore: SearchOptionsStore(defaults: defaults),
            indexCoordinator: coordinator,
            indexBuildStarted: {
                startedModules.append($0)
            },
            indexBuildFinished: {
                finishedModules.append($0)
                buildFinished.fulfill()
            }
        )
        let kjv = SearchModuleChoice(id: "KJV", kind: .bible)
        let mhcc = SearchModuleChoice(id: "MHCC", kind: .commentary)
        model.configure(
            modules: [kjv, mhcc],
            preferredModule: "KJV",
            currentBookName: "Genesis",
            restoring: nil
        )

        model.startIndexBuild()
        await fulfillment(of: [buildStarted], timeout: 2)
        model.selectModule(mhcc)
        coordinator.refresh(module: "MHCC")

        XCTAssertEqual(model.module, "KJV")
        XCTAssertEqual(coordinator.state, .building(progress: 0))
        XCTAssertEqual(startedModules, ["KJV"])

        releaseBuild.signal()
        await fulfillment(of: [buildFinished], timeout: 2)

        XCTAssertEqual(finishedModules, ["KJV"])
        XCTAssertEqual(coordinator.state, .ready)
    }

    @MainActor
    func testSearchIndexCoordinatorReportsProgressAndCompletion() async {
        let completed = expectation(description: "Index build completed")
        let coordinator = SearchIndexCoordinator(
            freshnessProvider: { $0 == "KJV" },
            buildOperation: { _, progress in
                var cancel = false
                progress?(0.5, &cancel)
            }
        )
        var states: [SearchIndexState] = []
        coordinator.onStateChange = {
            states.append($0)
        }
        coordinator.onCompletion = { success, cancelled in
            XCTAssertTrue(success)
            XCTAssertFalse(cancelled)
            completed.fulfill()
        }

        coordinator.refresh(module: "KJV")
        coordinator.build(module: "KJV")
        await fulfillment(of: [completed], timeout: 2)

        XCTAssertEqual(coordinator.state, .ready)
        XCTAssertTrue(states.contains(.building(progress: 0)))
        XCTAssertTrue(states.contains(.building(progress: 0.5)))
        XCTAssertEqual(states.last, .ready)
    }

    @MainActor
    func testSearchModelRejectsAStaleCompletion() async {
        let newestSearchCompleted = expectation(
            description: "Newest search completed"
        )
        let coordinator = SearchIndexCoordinator(
            freshnessProvider: { _ in true },
            buildOperation: { _, _ in }
        )
        let model = SearchModel(
            optionsStore: SearchOptionsStore(defaults: defaults),
            indexCoordinator: coordinator,
            debounceInterval: 0,
            featureProvider: { _, _ in false },
            queryOperation: { _, expression, _, _, _ in
                if expression.contains("first") {
                    Thread.sleep(forTimeInterval: 0.15)
                    return [
                        PSSearchResult(
                            reference: "Genesis 1:1",
                            fullText: "first"
                        ),
                    ]
                }
                Thread.sleep(forTimeInterval: 0.01)
                return [
                    PSSearchResult(
                        reference: "John 3:16",
                        fullText: "second"
                    ),
                ]
            }
        )
        model.onHistoryChange = { _ in
            if model.results.first?.reference == "John 3:16" {
                newestSearchCompleted.fulfill()
            }
        }
        model.configure(
            modules: [
                SearchModuleChoice(id: "KJV", kind: .bible),
            ],
            preferredModule: "KJV",
            currentBookName: "John",
            restoring: nil
        )

        model.query = "first"
        model.query = "second"

        await fulfillment(of: [newestSearchCompleted], timeout: 2)
        try? await Task.sleep(for: .milliseconds(250))

        XCTAssertEqual(model.results.map(\.reference), ["John 3:16"])
        XCTAssertEqual(model.results.first?.text, "second")
    }

    @MainActor
    func testSearchModelRestoresHistoryAndStrongHighlights() throws {
        let coordinator = SearchIndexCoordinator(
            freshnessProvider: { _ in false },
            buildOperation: { _, _ in }
        )
        let model = SearchModel(
            optionsStore: SearchOptionsStore(defaults: defaults),
            indexCoordinator: coordinator,
            featureProvider: { module, feature in
                module == "KJV" && feature == "Strongs"
            }
        )
        let historyItem = try XCTUnwrap(
            PSSearchHistoryItem(
                searchTermToDisplay: "H430",
                strongs: true,
                fuzzy: false,
                type: .OrSearch,
                range: .BookRange,
                book: "Genesis"
            )
        )
        historyItem.results = [
            PSVerseTextEntry(
                key: "Genesis 1:1",
                text: "In the beginning God created"
            ),
        ]

        model.configure(
            modules: [
                SearchModuleChoice(id: "KJV", kind: .bible),
                SearchModuleChoice(id: "MHCC", kind: .commentary),
            ],
            preferredModule: "KJV",
            currentBookName: "John",
            restoring: historyItem
        )

        XCTAssertEqual(model.query, "H430")
        XCTAssertTrue(model.strongsSearch)
        XCTAssertEqual(model.range, .BookRange)
        XCTAssertEqual(model.bookName, "Genesis")
        XCTAssertEqual(model.results.first?.reference, "Genesis 1:1")
        XCTAssertEqual(
            SearchModel.highlightTerms(
                query: "love \"the world\" a",
                matchType: .AndSearch,
                fuzzy: false,
                strongs: false
            ),
            ["love", "the world", "a"]
        )
    }

    /// The Book scope means the book the reader is in NOW, each time Search is
    /// entered.
    ///
    /// `SearchView` configures the model once per launch, so the book it took
    /// then went stale as soon as the reader moved: open Search at Genesis, read
    /// on to John, come back, and a Book-scoped "love" listed Genesis's 3 verses
    /// instead of John's 19 — for the rest of the launch. The reader can only
    /// move while another workspace is selected, so
    /// `AppSession.selectedWorkspace`'s setter hands the book over again on the
    /// way into Search.
    @MainActor
    func testEnteringSearchHandsOverTheReadersCurrentBook() {
        withPreservedReadingKeys { standard in
            standard.set("Genesis 1", forKey: Defaults.lastRef)
            defaults.set(
                PSSearchRange.BookRange.rawValue,
                forKey: Defaults.lastSearchRange
            )
            let model = SearchModel(
                optionsStore: SearchOptionsStore(defaults: defaults),
                indexCoordinator: SearchIndexCoordinator(
                    freshnessProvider: { _ in true },
                    buildOperation: { _, _ in }
                ),
                debounceInterval: 0,
                featureProvider: { _, _ in true },
                queryOperation: { _, _, _, _, _ in [] }
            )
            let session = AppSession(
                selectedWorkspace: .read,
                search: model,
                dismissKeyboard: {}
            )
            let workspace = ReadingWorkspaceModel(session: session)

            // The first visit, and what `SearchView`'s one-shot task does on it.
            session.selectedWorkspace = .search
            model.configure(
                modules: [SearchModuleChoice(id: "KJV", kind: .bible)],
                preferredModule: "KJV",
                currentBookName: workspace.currentSearchBookName,
                restoring: nil
            )
            XCTAssertEqual(model.bookName, "Genesis")

            // The reader moves on, and the user comes back to Search.
            session.selectedWorkspace = .read
            standard.set("John 3", forKey: Defaults.lastRef)
            session.selectedWorkspace = .search

            // Read AFTER the selection moved, which also keeps the workspace
            // alive across it: the session's edge to it is weak.
            XCTAssertEqual(workspace.currentSearchBookName, "John")
            XCTAssertEqual(
                model.bookName,
                "John",
                "The Book scope kept the book open when Search first appeared."
            )
        }
    }

    /// The hand-over itself: it changes what the Book scope means and searches
    /// nothing.
    ///
    /// The results on screen stay until the next search — re-running one on the
    /// way in would rebuild the list inside the tab bar's selection animation,
    /// and replace results a tab change is meant to preserve. The next search,
    /// by a keystroke or an option, is scoped to the book handed over.
    @MainActor
    func testBookScopeUsesTheBookHandedOverOnEntry() async {
        let collector = ExpressionCollector()
        let model = SearchModel(
            optionsStore: SearchOptionsStore(defaults: defaults),
            indexCoordinator: SearchIndexCoordinator(
                freshnessProvider: { _ in true },
                buildOperation: { _, _ in }
            ),
            debounceInterval: 0,
            featureProvider: { _, _ in true },
            queryOperation: { _, _, _, bookName, _ in
                collector.record(bookName ?? "-")
                return []
            }
        )
        model.configure(
            modules: [SearchModuleChoice(id: "KJV", kind: .bible)],
            preferredModule: "KJV",
            currentBookName: "Genesis",
            restoring: nil
        )

        // Handed over under another scope, it is what choosing Book then means.
        model.readerBookDidChange("John")
        model.range = .BookRange
        XCTAssertEqual(model.bookName, "John")

        model.query = "love"
        await collector.wait(forCount: 1, in: self)
        XCTAssertEqual(collector.snapshot(), ["John"])

        // Handed over with the scope already on Book, it moves the scope...
        model.readerBookDidChange("Romans")
        XCTAssertEqual(model.bookName, "Romans")
        // ...and runs nothing by itself.
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(
            collector.snapshot(),
            ["John"],
            "Entering Search re-ran the query that was on screen."
        )

        model.query = "loved"
        await collector.wait(forCount: 2, in: self)
        XCTAssertEqual(collector.snapshot(), ["John", "Romans"])
    }

    /// A `SearchModel` over a ready index that records, for every query it runs,
    /// `module|expression|scope|book` — everything that decides which verses a
    /// "Find all occurrences" lists.
    @MainActor
    private func strongsLookupModel(
        recordingInto collector: ExpressionCollector,
        strongsModules: Set<String> = ["KJV"]
    ) -> SearchModel {
        SearchModel(
            optionsStore: SearchOptionsStore(defaults: defaults),
            indexCoordinator: SearchIndexCoordinator(
                freshnessProvider: { _ in true },
                buildOperation: { _, _ in }
            ),
            debounceInterval: 0,
            featureProvider: { module, feature in
                strongsModules.contains(module)
                    && (feature == "Strongs" || feature == "StrongsNumbers")
            },
            queryOperation: { module, expression, range, bookName, _ in
                collector.record(
                    "\(module)|\(expression)|\(range.rawValue)|\(bookName ?? "-")"
                )
                return []
            }
        )
    }

    /// "Find all occurrences" is offered from the Bible, and only a module that
    /// carries Strong's numbers can answer it.
    ///
    /// Search's module is sticky for the launch: it is the commentary if Search
    /// first appeared while the reader was on the commentary, or if the user
    /// picked it in the menu. The lookup then switched Strong's mode off and
    /// searched MHCC for the literal text "H430" — no results for a number the
    /// KJV has in 2,249 verses — and picking KJV by hand afterwards did not
    /// help, because nothing switched the mode back on.
    @MainActor
    func testStrongsQueryMovesSearchToTheModuleThatCarriesStrongs() async {
        let collector = ExpressionCollector()
        let model = strongsLookupModel(recordingInto: collector)
        model.configure(
            modules: [
                SearchModuleChoice(id: "KJV", kind: .bible),
                SearchModuleChoice(id: "MHCC", kind: .commentary),
            ],
            preferredModule: "MHCC",
            currentBookName: "Genesis",
            restoring: nil
        )
        XCTAssertEqual(model.module, "MHCC")
        XCTAssertFalse(model.strongsAvailable)

        model.startStrongsQuery("H430", currentBookName: "Genesis")

        XCTAssertEqual(model.module, "KJV")
        // What a tapped result opens in.
        XCTAssertEqual(model.moduleKind, .bible)
        XCTAssertTrue(model.strongsSearch)
        await collector.wait(forCount: 1, in: self)
        XCTAssertEqual(
            collector.snapshot(),
            ["KJV|lemmas:((\"H430\" OR \"H0430\"))|0|-"]
        )
    }

    /// A Strong's search hands the reader its numbers, as a text search hands it
    /// its terms: what a tapped result marks in the chapter it opens
    /// (`ReadingWorkspaceModel.openSearchResult`). Each search hands over one or
    /// the other, set when it runs, and both go when the field is emptied.
    @MainActor
    func testAStrongsSearchHandsTheReaderItsNumbers() async {
        let collector = ExpressionCollector()
        let model = strongsLookupModel(recordingInto: collector)
        model.configure(
            modules: [SearchModuleChoice(id: "KJV", kind: .bible)],
            preferredModule: "KJV",
            currentBookName: "Genesis",
            restoring: nil
        )

        model.startStrongsQuery("H430", currentBookName: "Genesis")
        await collector.wait(forCount: 1, in: self)
        // Both forms, as the rows' words were picked out with.
        XCTAssertEqual(model.highlightStrongsNumbers, ["H430", "H0430"])
        XCTAssertEqual(model.highlightTerms, [])

        // A plain word ends Strong's mode: terms, and no numbers.
        model.query = "God"
        XCTAssertFalse(model.strongsSearch)
        XCTAssertEqual(model.highlightTerms, ["God"])
        XCTAssertEqual(model.highlightStrongsNumbers, [])

        model.query = "G2316"
        model.strongsSearch = true
        XCTAssertEqual(model.highlightStrongsNumbers, ["G2316"])
        XCTAssertEqual(model.highlightTerms, [])

        model.query = ""
        XCTAssertEqual(model.highlightStrongsNumbers, [])
        XCTAssertEqual(model.highlightTerms, [])
    }

    /// "Find ALL occurrences" searches the whole Bible, whatever scope the last
    /// text search left.
    ///
    /// The scope is saved across launches. Under a saved New Testament scope a
    /// Hebrew number listed nothing, and under Book the list was silently
    /// confined to the book being read (189 of H430's 2,249 verses in Genesis).
    ///
    /// The last assertion pins the other half of the decision: the lookup moves
    /// the scope on screen and does NOT rewrite the saved one. A text search on
    /// the next launch gets the scope the user chose, not one a lookup picked.
    @MainActor
    func testStrongsQuerySearchesTheWholeBibleWhateverScopeWasSaved() async {
        for saved in [PSSearchRange.NTRange, .BookRange] {
            defaults.set(saved.rawValue, forKey: Defaults.lastSearchRange)
            let collector = ExpressionCollector()
            let model = strongsLookupModel(recordingInto: collector)
            model.configure(
                modules: [SearchModuleChoice(id: "KJV", kind: .bible)],
                preferredModule: "KJV",
                currentBookName: "Genesis",
                restoring: nil
            )
            XCTAssertEqual(model.range, saved)

            model.startStrongsQuery("H430", currentBookName: "Genesis")

            XCTAssertEqual(
                model.range,
                .AllRange,
                "The lookup kept saved scope \(saved.rawValue)."
            )
            XCTAssertNil(model.bookName)
            await collector.wait(forCount: 1, in: self)
            XCTAssertEqual(
                collector.snapshot(),
                ["KJV|lemmas:((\"H430\" OR \"H0430\"))|0|-"]
            )
            XCTAssertEqual(
                defaults.integer(forKey: Defaults.lastSearchRange),
                saved.rawValue,
                "The lookup rewrote the saved scope."
            )
        }
    }

    /// The same lookup made before the Search workspace has ever appeared: the
    /// scope it set has to survive the `configure(...)` that follows, which is
    /// what runs the search.
    @MainActor
    func testStrongsQuerySeededBeforeSearchAppearsSearchesTheWholeBible() async {
        defaults.set(
            PSSearchRange.NTRange.rawValue,
            forKey: Defaults.lastSearchRange
        )
        let collector = ExpressionCollector()
        let model = strongsLookupModel(recordingInto: collector)

        model.startStrongsQuery("H430", currentBookName: "Genesis")
        model.configure(
            modules: [
                SearchModuleChoice(id: "KJV", kind: .bible),
                SearchModuleChoice(id: "MHCC", kind: .commentary),
            ],
            preferredModule: "KJV",
            currentBookName: "Genesis",
            restoring: nil
        )

        await collector.wait(forCount: 1, in: self)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(
            collector.snapshot(),
            ["KJV|lemmas:((\"H430\" OR \"H0430\"))|0|-"]
        )
        XCTAssertTrue(model.strongsSearch)
        XCTAssertEqual(model.range, .AllRange)
    }

    /// Strong's mode survives a number being typed into it, one character at a
    /// time.
    ///
    /// The mode is sticky and clears itself when the text stops looking like a
    /// Strong's number. A lone "H" used to count as not looking like one, and it
    /// is where every typed number starts: on an iPhone the first digit is two
    /// taps away (123, then the digit), which ordinary typing does not fit
    /// inside the 0.25 s debounce, so the search for the bare letter ran,
    /// switched the mode off, and nothing switched it back on. "H430" was then
    /// searched as literal text: no results, with the toggle silently off.
    ///
    /// Asserts on `model.expression`, which `runSearch` sets synchronously here
    /// (`debounceInterval: 0`); the queries themselves run on a global queue.
    @MainActor
    func testStrongsModeSurvivesANumberTypedOneCharacterAtATime() {
        let model = SearchModel(
            optionsStore: SearchOptionsStore(defaults: defaults),
            indexCoordinator: SearchIndexCoordinator(
                freshnessProvider: { _ in true },
                buildOperation: { _, _ in }
            ),
            debounceInterval: 0,
            featureProvider: { _, _ in true },
            queryOperation: { _, _, _, _, _ in [] }
        )
        model.configure(
            modules: [SearchModuleChoice(id: "KJV", kind: .bible)],
            preferredModule: "KJV",
            currentBookName: "Genesis",
            restoring: nil
        )

        // The options-menu toggle, on an empty field.
        model.strongsSearch = true

        model.query = "H"
        XCTAssertTrue(
            model.strongsSearch,
            "The prefix letter alone switched Strong's mode off."
        )
        XCTAssertEqual(model.expression, "lemmas:(\"H\")")

        model.query = "H4"
        model.query = "H430"
        XCTAssertTrue(model.strongsSearch)
        XCTAssertEqual(
            model.expression,
            "lemmas:((\"H430\" OR \"H0430\"))"
        )

        // The rule this must not weaken: a plain word still clears the mode, at
        // its second letter.
        model.query = "G"
        XCTAssertTrue(model.strongsSearch)
        model.query = "Go"
        XCTAssertFalse(
            model.strongsSearch,
            "A plain word kept Strong's mode, which searches the lemmas column."
        )
        XCTAssertEqual(model.expression, "text_norm:\"go\"")
    }

    /// A query that has been typed and not yet searched is pending, not empty.
    ///
    /// Typing is debounced (0.25 s in production), and `isSearching` is raised
    /// only when the query starts. Until the timer fired, nothing told the empty
    /// state a search was owed, so with no rows on screen it read "No Results
    /// for …" about text that had not been searched: on every keystroke of a
    /// search typed into an empty list, and for the debounce after the last one.
    ///
    /// The wait has its own flag, and `isSearching` stays down through it on
    /// purpose. The result list's corner spinner reads `isSearching`; raised at
    /// arming, it would spin over the previous query's rows on every keystroke.
    @MainActor
    func testATypedQueryIsPendingThroughTheDebounce() {
        // 60 s, so the timer cannot fire during the test: every state read below
        // is the debounce window's.
        func makeModel(indexIsBuilt: Bool) -> SearchModel {
            let model = SearchModel(
                optionsStore: SearchOptionsStore(defaults: defaults),
                indexCoordinator: SearchIndexCoordinator(
                    freshnessProvider: { _ in indexIsBuilt },
                    buildOperation: { _, _ in }
                ),
                debounceInterval: 60,
                featureProvider: { _, _ in true },
                queryOperation: { _, _, _, _, _ in [] }
            )
            model.configure(
                modules: [SearchModuleChoice(id: "KJV", kind: .bible)],
                preferredModule: "KJV",
                currentBookName: "Genesis",
                restoring: nil
            )
            return model
        }

        let model = makeModel(indexIsBuilt: true)
        XCTAssertFalse(model.isSearchPending)

        model.query = "beginning"
        XCTAssertTrue(
            model.isSearchPending,
            "Nothing says a search is owed, so the empty state reads No Results."
        )
        XCTAssertFalse(
            model.isSearching,
            "The debounce raised the flag the result list's spinner reads."
        )
        XCTAssertTrue(model.results.isEmpty)

        // Every way out of the wait ends it. Nothing left to search:
        model.query = ""
        XCTAssertFalse(model.isSearchPending)

        // The results being cleared, which is also what a module change does:
        model.query = "x"
        XCTAssertTrue(model.isSearchPending)
        model.clearResults()
        XCTAssertFalse(model.isSearchPending)

        // And the search starting — here by the Search key, through the same
        // `runSearch` the timer calls. This also leaves no timer behind.
        model.query = "light"
        XCTAssertTrue(model.isSearchPending)
        model.searchNow()
        XCTAssertFalse(model.isSearchPending)
        XCTAssertTrue(model.isSearching)

        // An index that is not built owes no search.
        let unbuilt = makeModel(indexIsBuilt: false)
        unbuilt.query = "beginning"
        XCTAssertFalse(unbuilt.isSearchPending)
        XCTAssertFalse(unbuilt.isSearching)
    }

    /// An Exact search highlights the phrase the query ran, not the field text.
    ///
    /// `PSSearchQuery.fts5Expression` trims the input and strips one pair of
    /// surrounding quotes before it builds the phrase. The highlight term was
    /// the field text as typed, and both highlighters — the result row and the
    /// reader — matched it character for character. So "Jesus wept " (the
    /// trailing space the keyboard's predictive bar leaves) or a phrase typed
    /// in quotes found its verses and marked nothing, in the row and in the
    /// opened chapter alike.
    ///
    /// The term is the builder's own now, and terms compare as the words they
    /// match, so a stray space or quote cannot cost the highlight again. What
    /// this still holds is that an Exact search is ONE term: the whole phrase.
    @MainActor
    func testExactSearchHighlightsThePhraseTheQueryRan() {
        func terms(_ query: String) -> [SearchHighlightTerm] {
            SearchModel.highlightTerms(
                query: query,
                matchType: .ExactSearch,
                fuzzy: false,
                strongs: false
            )
        }
        func expression(_ query: String) -> String? {
            PSSearchQuery.fts5Expression(
                fromUserInput: query,
                matchType: .ExactSearch,
                fuzzy: false,
                strongs: false
            )
        }

        XCTAssertEqual(terms("Jesus wept"), ["Jesus wept"])
        XCTAssertEqual(terms("Jesus wept "), ["Jesus wept"])
        XCTAssertEqual(terms(" Jesus wept"), ["Jesus wept"])
        XCTAssertEqual(terms("\"Jesus wept\""), ["Jesus wept"])
        // A space left inside the quotes: still the one term. (Terms compare
        // as the words they match, so this no longer tells a kept space from a
        // trimmed one; the expression below does.)
        XCTAssertEqual(terms(" \"in the beginning \" "), ["in the beginning"])
        // Nothing left to mark.
        XCTAssertEqual(terms("\"\""), [])
        // One letter is a term like any other. It was dropped as noise when a
        // term was looked for anywhere in the text — every a in the verse — and
        // as a whole word it marks the word.
        XCTAssertEqual(terms(" a "), ["a"])

        // The builder's side of the same rule, so the two cannot drift apart
        // unnoticed: each of these inputs runs as the one phrase.
        for query in ["Jesus wept", "Jesus wept ", " Jesus wept", "\"Jesus wept\""] {
            XCTAssertEqual(
                expression(query),
                "text_norm:\"jesus wept\"",
                "query \(query.debugDescription)"
            )
        }
    }

    /// A quoted phrase in All or Any mode highlights the phrase the query ran,
    /// without a space left inside its quotes.
    ///
    /// The Exact arm's rule (`testExactSearchHighlightsThePhraseTheQueryRan`),
    /// for the scanner's quoted-phrase branch. The builder trims the input and
    /// the tokenizer ignores a space at either end of a phrase, so `"Jesus wept `
    /// — the quote not closed yet, with the trailing space the keyboard's
    /// predictive bar leaves — finds John 11:35. Both highlighters matched the
    /// term character for character, and "Jesus wept " is not in "Jesus wept.":
    /// the verse was listed and marked nowhere, in the row or in the chapter it
    /// opened. (They match a term's words now, and the terms are the builder's
    /// own. What this still holds is that a quoted phrase is ONE term.)
    @MainActor
    func testAQuotedPhraseHighlightsWithoutTheSpacesInsideItsQuotes() {
        func terms(
            _ query: String,
            _ matchType: PSSearchType = .AndSearch
        ) -> [SearchHighlightTerm] {
            SearchModel.highlightTerms(
                query: query,
                matchType: matchType,
                fuzzy: false,
                strongs: false
            )
        }

        // Unclosed, with the predictive bar's trailing space: one term, the
        // phrase. (Terms compare as the words they match, so the space itself
        // is not what these tell apart; the second fails if a typographic
        // quote stops opening a phrase.)
        XCTAssertEqual(terms("\"Jesus wept "), ["Jesus wept"])
        XCTAssertEqual(terms("\u{201C}Jesus wept "), ["Jesus wept"])
        // Closed, with a space inside the quotes at either end: one term.
        XCTAssertEqual(terms("\"Jesus wept \""), ["Jesus wept"])
        XCTAssertEqual(terms("\" Jesus wept\""), ["Jesus wept"])
        XCTAssertEqual(terms("\"Jesus wept \"", .OrSearch), ["Jesus wept"])
        // Among other words, which are untouched.
        XCTAssertEqual(
            terms("\" in the beginning \" God"),
            ["in the beginning", "God"]
        )
        // One letter is a term like any other: a whole word, it marks the
        // word (see `testExactSearchHighlightsThePhraseTheQueryRan`).
        XCTAssertEqual(terms("\" a \""), ["a"])
        // Nothing left to mark.
        XCTAssertEqual(terms("\"  \""), [])
        // A phrase with no stray space is the term it always was.
        XCTAssertEqual(terms("love \"the world\" a"), ["love", "the world", "a"])

        // The builder's side of the same rule: the unclosed phrase runs
        // without the trailing space.
        XCTAssertEqual(
            PSSearchQuery.fts5Expression(
                fromUserInput: "\"Jesus wept ",
                matchType: .AndSearch,
                fuzzy: false,
                strongs: false
            ),
            "text_norm:\"jesus wept\""
        )

        // What the rule is for: the reader marks the phrase in the verse the
        // query found.
        var style = ChapterTextRenderer.Style(
            fontName: "Georgia", fontSize: 20, lineSpacingMultiple: 1.4
        )
        style.highlightTerms = terms("\"Jesus wept ")
        let verse = ChapterTextRenderer.text(
            for: ChapterVerse(number: 35, runs: [InlineRun(text: "Jesus wept.")]),
            style: style
        )
        var jacketed = ""
        for run in verse.runs where run.backgroundColor != nil {
            jacketed += String(verse[run.range].characters)
        }
        XCTAssertEqual(jacketed, "Jesus wept")
    }

    /// A phrase in typographic quotes is highlighted as a phrase, and the quotes
    /// stay in the field.
    ///
    /// Smart Punctuation turns a typed " into “ or ” wherever it is in effect,
    /// and pasted text carries them regardless. The highlight scanner knew only
    /// the straight quote, so the curly ones became part of the first and last
    /// words — terms that occur nowhere in the text — and an Exact search's
    /// term kept them at both ends.
    ///
    /// The straightening is local to the query and the highlight: what the user
    /// typed is still what the field shows and what the history saves.
    @MainActor
    func testTypographicQuotesHighlightThePhrase() {
        func terms(_ query: String, _ matchType: PSSearchType) -> [SearchHighlightTerm] {
            SearchModel.highlightTerms(
                query: query,
                matchType: matchType,
                fuzzy: false,
                strongs: false
            )
        }
        let curly = "\u{201C}in the beginning\u{201D}"

        XCTAssertEqual(terms(curly, .AndSearch), ["in the beginning"])
        XCTAssertEqual(terms(curly, .OrSearch), ["in the beginning"])
        XCTAssertEqual(terms(curly, .ExactSearch), ["in the beginning"])
        XCTAssertEqual(
            terms("God \u{201C}the world\u{201D} loved", .AndSearch),
            ["God", "the world", "loved"]
        )
        // The low and reversed forms other keyboards open a quotation with.
        XCTAssertEqual(
            terms("\u{201E}the world\u{201F}", .AndSearch),
            ["the world"]
        )

        let model = SearchModel(
            optionsStore: SearchOptionsStore(defaults: defaults),
            indexCoordinator: SearchIndexCoordinator(
                freshnessProvider: { _ in true },
                buildOperation: { _, _ in }
            ),
            debounceInterval: 0,
            featureProvider: { _, _ in true },
            queryOperation: { _, _, _, _, _ in [] }
        )
        model.configure(
            modules: [SearchModuleChoice(id: "KJV", kind: .bible)],
            preferredModule: "KJV",
            currentBookName: "Genesis",
            restoring: nil
        )

        model.query = curly

        XCTAssertEqual(model.expression, "text_norm:\"in the beginning\"")
        XCTAssertEqual(model.highlightTerms, ["in the beginning"])
        XCTAssertEqual(model.query, curly)
        XCTAssertEqual(model.historyItem()?.searchTermToDisplay, curly)
    }

    /// A term with "ae" in it also highlights the æ spelling, and the other way
    /// round.
    ///
    /// The KJV prints Cæsar, Judæa and a dozen other names with the ligature,
    /// and the query finds them from a typed "ae". Both highlighters — the
    /// result row and the reader — match a term as the index holds it, and the
    /// index does not take `ae` for `æ`: "Caesar" is no word of "Render
    /// therefore unto Cæsar". So the list carries both
    /// spellings, or the verses the search found would be marked nowhere.
    @MainActor
    func testAnAeTermAlsoHighlightsItsLigatureSpelling() {
        func terms(
            _ query: String,
            _ matchType: PSSearchType = .AndSearch
        ) -> [SearchHighlightTerm] {
            SearchModel.highlightTerms(
                query: query,
                matchType: matchType,
                fuzzy: false,
                strongs: false
            )
        }

        XCTAssertEqual(terms("Caesar"), ["Caesar", "C\u{00E6}sar"])
        XCTAssertEqual(
            terms("render unto Caesar", .OrSearch),
            ["render", "unto", "Caesar", "C\u{00E6}sar"]
        )
        XCTAssertEqual(
            terms("\"unto Caesar\" tribute"),
            ["unto Caesar", "unto C\u{00E6}sar", "tribute"]
        )
        XCTAssertEqual(
            terms("unto Caesar ", .ExactSearch),
            ["unto Caesar", "unto C\u{00E6}sar"]
        )
        // Typed with the ligature, or pasted from a verse.
        XCTAssertEqual(terms("C\u{00E6}sar"), ["C\u{00E6}sar", "Caesar"])
        // The ligature on its own is a term too. As a whole word it marks only
        // a word that is one; it was dropped when it would have marked the æ
        // inside every word that has one, and with it went the only mark on
        // the three verses a fuzzy `Ae` finds (Ænon, Æneas).
        XCTAssertEqual(terms("ae"), ["ae", "\u{00E6}"])
        // Terms without an "ae" are the list they always were.
        XCTAssertEqual(terms("God so loved"), ["God", "so", "loved"])
        XCTAssertEqual(terms("God so loved", .ExactSearch), ["God so loved"])

        let model = SearchModel(
            optionsStore: SearchOptionsStore(defaults: defaults),
            indexCoordinator: SearchIndexCoordinator(
                freshnessProvider: { _ in true },
                buildOperation: { _, _ in }
            ),
            debounceInterval: 0,
            featureProvider: { _, _ in true },
            queryOperation: { _, _, _, _, _ in [] }
        )
        model.configure(
            modules: [SearchModuleChoice(id: "KJV", kind: .bible)],
            preferredModule: "KJV",
            currentBookName: "Genesis",
            restoring: nil
        )

        model.query = "Caesar"

        // The query and the highlight agree on the spellings.
        XCTAssertEqual(
            model.expression,
            "(text_norm:\"caesar\" OR text_norm:\"c\u{00E6}sar\")"
        )
        XCTAssertEqual(model.highlightTerms, ["Caesar", "C\u{00E6}sar"])
    }

    /// Under Fuzzy a term is a prefix exactly where the query ran one, and the
    /// terms are the ones the query ran under.
    ///
    /// With Fuzzy on, a bare word in All or Any mode runs as `word*`: every
    /// word that begins with it. The result row was told about the option
    /// separately — the live toggle, not the search the rows came from — and
    /// stretched each mark to the end of its word wherever in the word the
    /// letters had been found, for a quoted phrase and an Exact search too,
    /// which the query matches as typed. The reader was not told at all, so
    /// the chapter a fuzzy result opened marked the typed letters only.
    ///
    /// The option now travels in the term, and the term is the query
    /// builder's own: the spelling it rendered as `word*`.
    @MainActor
    func testAFuzzyTermIsAPrefixExactlyWhereTheQueryRanOne() {
        func terms(
            _ query: String,
            _ matchType: PSSearchType = .AndSearch,
            fuzzy: Bool = true
        ) -> [SearchHighlightTerm] {
            SearchModel.highlightTerms(
                query: query,
                matchType: matchType,
                fuzzy: fuzzy,
                strongs: false
            )
        }
        func prefix(_ text: String) -> SearchHighlightTerm {
            SearchHighlightTerm(text, matchesPrefix: true)
        }

        XCTAssertEqual(terms("lov"), [prefix("lov")])
        XCTAssertEqual(terms("lov", .OrSearch), [prefix("lov")])
        XCTAssertEqual(terms("lov", fuzzy: false), ["lov"])
        // Punctuation around a word is not inside it: still one word.
        XCTAssertEqual(terms("God,"), [prefix("God,")])
        // A quoted phrase is matched as typed, and its neighbour is a prefix.
        XCTAssertEqual(terms("\"so loved\" God"), ["so loved", prefix("God")])
        XCTAssertEqual(terms("\"lov\""), ["lov"])
        // So is a word with punctuation inside it.
        XCTAssertEqual(terms("God\u{2019}s word"), ["God\u{2019}s", prefix("word")])
        XCTAssertEqual(terms("Beer-sheba"), ["Beer-sheba"])
        // The Exact arm ignores the option.
        XCTAssertEqual(terms("lov", .ExactSearch), ["lov"])
        // Each spelling of an ae word is the prefix the query made of it.
        XCTAssertEqual(terms("Caesar"), [prefix("Caesar"), prefix("C\u{00E6}sar")])

        // The builder's side of the same rule, so the two cannot drift apart
        // unnoticed: a one-word query's term is a prefix exactly when its
        // expression is one.
        for word in ["lov", "God,", "(God)", "sons'", "God's", "God\u{2019}s",
                     "Beer-sheba", "Baal-", "Caesar", "C\u{00E6}sar\u{2019}s", "x1"] {
            for matchType in [PSSearchType.AndSearch, .OrSearch, .ExactSearch] {
                for fuzzy in [false, true] {
                    let expression = PSSearchQuery.fts5Expression(
                        fromUserInput: word,
                        matchType: matchType,
                        fuzzy: fuzzy,
                        strongs: false
                    ) ?? ""
                    let made = terms(word, matchType, fuzzy: fuzzy)
                    XCTAssertFalse(made.isEmpty, word)
                    for term in made {
                        XCTAssertEqual(
                            term.matchesPrefix,
                            expression.contains("*"),
                            "\(word), fuzzy \(fuzzy): \(expression)"
                        )
                    }
                }
            }
        }

        // The terms belong to the search that ran. The option is read when the
        // query runs, not when a row is drawn.
        let model = SearchModel(
            optionsStore: SearchOptionsStore(defaults: defaults),
            indexCoordinator: SearchIndexCoordinator(
                freshnessProvider: { _ in true },
                buildOperation: { _, _ in }
            ),
            debounceInterval: 0,
            featureProvider: { _, _ in true },
            queryOperation: { _, _, _, _, _ in [] }
        )
        model.configure(
            modules: [SearchModuleChoice(id: "KJV", kind: .bible)],
            preferredModule: "KJV",
            currentBookName: "Genesis",
            restoring: nil
        )
        model.fuzzySearch = false
        model.query = "lov"
        XCTAssertEqual(model.expression, "text_norm:\"lov\"")
        XCTAssertEqual(model.highlightTerms, ["lov"])

        model.fuzzySearch = true
        XCTAssertEqual(model.expression, "text_norm:lov*")
        XCTAssertEqual(model.highlightTerms, [prefix("lov")])
    }

    /// A result row marks a search term as a whole word, and a Strong's row
    /// its tagged words likewise.
    ///
    /// The row looked for the term's letters anywhere in the verse. Genesis
    /// 46:3 has one "the" and three more words with those letters in them, and
    /// all four were marked; under Fuzzy the mark ran on to the end of each
    /// word, "ther" in "father" included. The query matched none of that: FTS5
    /// matches whole words, and under Fuzzy the words that begin with the term.
    ///
    /// The marks are read back from the row's own attributed string, so this
    /// fails if the row stops asking `PSSearchQuery.highlightRanges`.
    @MainActor
    func testAResultRowMarksASearchTermAsAWholeWord() {
        func marked(_ terms: [SearchHighlightTerm], in verse: String) -> [String] {
            let text = NSAttributedString(
                SearchHighlightedText.make(verse, terms: terms)
            )
            XCTAssertEqual(text.string, verse, "marking \(terms) changed the text")
            var out: [String] = []
            text.enumerateAttribute(
                .backgroundColor,
                in: NSRange(location: 0, length: text.length)
            ) { value, range, _ in
                if value != nil {
                    out.append((text.string as NSString).substring(with: range))
                }
            }
            return out
        }
        let genesis46v3 = "And he said, I am God, the God of thy father: fear not to go"
            + " down into Egypt; for I will there make of thee a great nation:"

        XCTAssertEqual(marked(["the"], in: genesis46v3), ["the"])
        XCTAssertEqual(marked(["he"], in: genesis46v3), ["he"])
        XCTAssertEqual(marked(["God", "the"], in: genesis46v3), ["God", "the", "God"])
        XCTAssertEqual(
            marked([SearchHighlightTerm("the", matchesPrefix: true)], in: genesis46v3),
            ["the", "there", "thee"]
        )
        // A phrase across the comma the verse prints inside it.
        XCTAssertEqual(marked(["am God the"], in: genesis46v3), ["am God, the"])
        // Nothing to mark leaves the text unmarked.
        XCTAssertEqual(marked([], in: genesis46v3), [])
        XCTAssertEqual(marked(["fat"], in: genesis46v3), [])

        // The KJV text has non-ASCII characters before a match in 86 verses
        // (the æ words) and in every verse with a possessive: the mark is
        // placed by UTF-16 offset in the row's string and must not drift.
        let luke20v25 = "And he said unto them, Render therefore unto C\u{00E6}sar the things"
            + " which be C\u{00E6}sar\u{2019}s, and unto God the things which be God\u{2019}s."
        XCTAssertEqual(marked(["the"], in: luke20v25), ["the", "the"])
        XCTAssertEqual(marked(["God's"], in: luke20v25), ["God\u{2019}s"])
    }

    /// A Strong's row marks the words its number tags, each where the number
    /// tags it: the words the chapter it opens marks (issue #34).
    ///
    /// The index has no positions — its text has no markers and its word map
    /// no places — and the row had only the tagged spellings, which it marked
    /// wherever they stood: Psalm 10:4's supplied "*after God*" for H0430 as
    /// well as the God the number tags, both of John 3:16's "that"s whichever
    /// of G5620 and G2443 was searched, both of Job 30:14's "in"s for H08478.
    /// A word of a Psalm's title, which the row's text does not hold, was
    /// marked nowhere. `PSSearchEngine.markStrongsWords` finds them as the
    /// reader does, in a copy of the chapter with the numbers on.
    ///
    /// What the row had right before stays: whole words — `I` under G1473 is
    /// the word, not the i in "saith", "him" and "life" — the divine name,
    /// which the index stores in markup (`that the <divineName>Lord</divineName>`;
    /// a search for H3068 once listed 5,521 verses and marked a word in one),
    /// and a row that chooses between its own marks and the query's terms by
    /// what it holds, not by the Strong's toggle as it stands.
    ///
    /// The rows are the index's: each verse's plain text as the index build
    /// cleans it, and its word map, from the store.
    @MainActor
    func testAStrongsRowMarksEachTaggedWordWhereItsChapterDoes() throws {
        let store = try XCTUnwrap(PSContentStore.shared)

        /// The row a search for `input` lists for `ref`, marked as `runQuery`
        /// marks it.
        func row(_ ref: String, _ input: String,
                 line: UInt = #line) throws -> SearchResultRow {
            let text = PSSearchQuery.cleanDisplayText(try XCTUnwrap(
                store.plainText(module: "KJV", osisRef: ref), ref, line: line))
            let colon = try XCTUnwrap(ref.lastIndex(of: ":"), line: line)
            let verse = try XCTUnwrap(Int(ref[ref.index(after: colon)...]), line: line)
            let map = try XCTUnwrap(PSContentReader.shared.wordMaps(
                module: "KJV", ref: String(ref[..<colon]))[verse], ref, line: line)
            let result = PSSearchResult(reference: ref, fullText: text)
            PSSearchEngine.markStrongsWords(
                in: [result], wordMaps: [map],
                numbers: Set(PSSearchQuery.strongsTokens(fromUserInput: input)),
                module: "KJV")
            return SearchResultRow(reference: ref, text: text,
                                   strongsMarks: result.strongsMarks,
                                   strongsHeadings: result.strongsHeadings)
        }
        /// `text` as a row draws it, with what is marked in brackets.
        func drawn(_ text: String, terms: [SearchHighlightTerm] = [],
                   marks: [Range<Int>]) -> String {
            let string = NSAttributedString(
                SearchHighlightedText.make(text, terms: terms, marks: marks))
            var out = ""
            string.enumerateAttribute(
                .backgroundColor, in: NSRange(location: 0, length: string.length)
            ) { value, range, _ in
                let piece = (string.string as NSString).substring(with: range)
                out += value != nil ? "[\(piece)]" : piece
            }
            return out
        }
        /// The verse of the row for `input` at `ref`, as the row draws it.
        func marked(_ ref: String, _ input: String,
                    line: UInt = #line) throws -> String {
            let row = try row(ref, input, line: line)
            return drawn(row.text ?? "", terms: row.highlightTerms(orQuery: []),
                         marks: row.strongsMarks)
        }

        // The first God is the translators' (italic); H0430 tags the second.
        XCTAssertTrue(try marked("Psalms 10:4", "H430")
            .hasSuffix("will not seek after God: [God] is not in all his thoughts."))
        // John 3:16 has "that" twice: G5620 "so loved the world, that", G2443
        // "that whosoever". Each search marks its own.
        XCTAssertTrue(try marked("John 3:16", "G2443")
            .contains("the world, that he gave his only begotten Son, [that] whosoever"))
        XCTAssertTrue(try marked("John 3:16", "G5620")
            .contains("the world, [that] he gave his only begotten Son, that whosoever"))
        // "breaking in of waters: in the desolation": H08478 is the second in.
        XCTAssertTrue(try marked("Job 30:14", "H08478")
            .contains("breaking in of waters: [in] the desolation"))
        // "find them, even them that contended": H0582 is the second them.
        XCTAssertTrue(try marked("Isaiah 41:12", "H582")
            .contains("not find them, even [them] that contended"))

        // The divine name, which the index stores in markup, marked whole.
        XCTAssertTrue(try marked("Genesis 2:4", "H3068")
            .contains("in the day [that the LORD] God made"))
        // Two runs of words under one number, each where it is in the verse.
        XCTAssertTrue(try marked("Genesis 2:4", "H776")
            .contains("heavens [and of the earth] when they were created, in the day"
                      + " that the LORD God made [the earth] and the heavens"))
        // One letter, and the word only.
        let john14v6 = try marked("John 14:6", "G1473")
        XCTAssertTrue(john14v6.hasPrefix("Jesus saith unto him, [I] am the way"), john14v6)
        XCTAssertEqual(john14v6.filter { $0 == "[" }.count, 1, john14v6)
        // A tagged run of words is marked whole.
        XCTAssertTrue(try marked("John 14:6", "G846").hasPrefix("Jesus saith [unto him], I am"))

        // A word of a Psalm's title is in its first verse's word map and not
        // in the row's text, so the row brings the title with its marks.
        let psalm = try row("Psalms 3:1", "H4210")
        XCTAssertEqual(psalm.strongsMarks, [])
        XCTAssertEqual(psalm.strongsHeadings.map(\.text),
                       ["A Psalm of David, when he fled from Absalom his son."])
        if let title = psalm.strongsHeadings.first {
            XCTAssertTrue(drawn(title.text, marks: title.marks).hasPrefix("[A Psalm] of David"))
        }
        XCTAssertTrue(psalm.isMarkedByStrongs)
        // A number that tags nothing of the title brings no title.
        let lord = try row("Psalms 3:1", "H3068")
        XCTAssertEqual(lord.strongsHeadings, [])
        XCTAssertTrue(drawn(lord.text ?? "", marks: lord.strongsMarks).hasPrefix("[LORD], how"))

        // Which terms a row marks is the row's to say: none of the query's
        // when a Strong's search marked it — a Strong's search has no terms,
        // and whatever the list holds is some other query's — and the query's
        // when it holds no marks, as every row of a text search does.
        let query: [SearchHighlightTerm] = ["the", SearchHighlightTerm("lov", matchesPrefix: true)]
        let strongsRow = try row("Genesis 2:4", "H3068")
        XCTAssertTrue(strongsRow.isMarkedByStrongs)
        XCTAssertEqual(strongsRow.highlightTerms(orQuery: query), [])
        XCTAssertEqual(psalm.highlightTerms(orQuery: query), [],
                       "a row marked in its title alone is still a Strong's row")
        let textRow = SearchResultRow(reference: "Genesis 2:4", text: strongsRow.text)
        XCTAssertFalse(textRow.isMarkedByStrongs)
        XCTAssertEqual(textRow.highlightTerms(orQuery: query), query)
        XCTAssertEqual(textRow.highlightTerms(orQuery: []), [])
        // A Strong's row whose word map has no word for the number (683 of
        // G3588's rows) has nothing of its own to mark, and a Strong's search
        // has no terms to lend it.
        let bare = try row("John 14:6", "G9999")
        XCTAssertFalse(bare.isMarkedByStrongs)
        XCTAssertEqual(bare.highlightTerms(orQuery: []), [])
        // It has the original words it was found by instead, which make it a
        // Strong's row like the others.
        let original = SearchResultRow(reference: "Genesis 2:4", text: strongsRow.text,
                                       originalWords: [FoundOriginalWord(
                                           original: "כָּל־", gloss: "all", script: .hebrew)])
        XCTAssertTrue(original.isMarkedByStrongs)
        XCTAssertEqual(original.highlightTerms(orQuery: query), [])
    }

    /// The original words of a row whose verse has no word of the KJV to mark:
    /// each once, with its gloss.
    @MainActor
    func testARowsOriginalWordsAreEachShownOnceWithTheirGloss() {
        func word(_ original: String, _ gloss: String,
                  _ script: InterlinearChapter.Script = .hebrew) -> FoundOriginalWord {
            FoundOriginalWord(original: original, gloss: gloss, script: script)
        }
        // The same letters with the same gloss are one word, whatever its accents.
        // Another gloss is another word, and so is another form.
        let words = PSSearchEngine.distinctWords([
            word("כָּל־", "all"), word("כֹּ֖ל", "all"), word("כָּל־", "every"),
            word("וְכָל־", "and all"), word("כָּל־", "all"),
        ])
        XCTAssertEqual(words, [word("כָּל־", "all"), word("כָּל־", "every"), word("וְכָל־", "and all")])
        // The stops of the verse are left behind. A maqaf is part of the word, and
        // so is the mark of a Greek elision.
        XCTAssertEqual(
            PSSearchEngine.distinctWords([
                word("הָאָֽרֶץ׃", "the earth"), word("אֲלֵהֶ֥ם ׀", "to them"),
                word("μου·", "of me", .greek), word("Θεός,", "God", .greek),
                word("θεὸς", "God", .greek), word("ἀλλ᾽", "but", .greek),
            ]).map(\.original),
            ["הָאָֽרֶץ", "אֲלֵהֶ֥ם", "μου", "Θεός", "ἀλλ᾽"]
        )

        let line = SearchOriginalWordsText.make([
            word("אֶת־", "<obj.>"), word("וְכָל־", "[are] to all"), word("μου", "", .greek),
        ])
        // Each word is isolated, and only the angle brackets go, as in the reader.
        XCTAssertEqual(String(line.characters),
                       "\u{2068}אֶת־\u{2069} \u{B7} obj.; \u{2068}וְכָל־\u{2069} \u{B7} [are] to all; "
                           + "\u{2068}μου\u{2069}")
    }

    /// One verse found is "1 Result".
    ///
    /// The header's count had the one form, and a search that found a single
    /// verse read "1 Results" — as an Exact phrase often does (`light and there
    /// was light` finds Genesis 1:3 and nothing else). Seen on the simulator
    /// while checking the search highlight.
    func testASingleResultIsCountedInTheSingular() {
        func header(_ count: Int, truncated: Bool = false) -> String {
            String(localized: SearchResultCountText.resource(count: count, truncated: truncated))
        }

        XCTAssertEqual(header(1), "1 Result")
        XCTAssertEqual(header(2), "2 Results")
        XCTAssertEqual(header(471), "471 Results")
        // The cut list keeps its own words; it is never one row long.
        XCTAssertEqual(header(1_000, truncated: true),
                       "First \(1_000.formatted()) Results")
    }

    /// A search that matches more verses than the list holds is cut at the cap,
    /// and says it was cut.
    ///
    /// The list has always stopped at 1,000 rows, in canonical order, so the cut
    /// takes the end of the Bible. The header gave the cap as the count: "God"
    /// is in 3,892 verses, and the list read as 1,000 results ending at
    /// 1 Kings 15:3, with nothing to say the New Testament was missing or that a
    /// narrower scope would show it. The query now asks for one row past the
    /// cap; `setResults` drops that row and records that it was there.
    @MainActor
    func testResultsPastTheCapAreCutAndReportedAsTruncated() throws {
        func rows(_ count: Int) -> [PSSearchResult] {
            (0..<count).map {
                PSSearchResult(reference: "Ref \($0)", fullText: "t")
            }
        }
        // No index, so nothing here can start a search: every row arrives
        // through `setResults`, as it does from a finished query.
        let model = SearchModel(
            optionsStore: SearchOptionsStore(defaults: defaults),
            indexCoordinator: SearchIndexCoordinator(
                freshnessProvider: { _ in false },
                buildOperation: { _, _ in }
            ),
            featureProvider: { _, _ in false },
            queryOperation: { _, _, _, _, _ in [] }
        )
        let kjv = SearchModuleChoice(id: "KJV", kind: .bible)
        model.configure(
            modules: [kjv],
            preferredModule: "KJV",
            currentBookName: "Genesis",
            restoring: nil
        )

        XCTAssertEqual(SearchModel.resultLimit, 1000)

        // The row past the cap is the query's evidence of more. It is dropped,
        // and the list is marked.
        model.setResults(rows(1001))
        XCTAssertEqual(model.results.count, 1000)
        XCTAssertEqual(model.results.last?.reference, "Ref 999")
        XCTAssertTrue(model.resultsWereTruncated)

        // Exactly the cap is every match there is.
        model.setResults(rows(1000))
        XCTAssertEqual(model.results.count, 1000)
        XCTAssertEqual(model.results.last?.reference, "Ref 999")
        XCTAssertFalse(model.resultsWereTruncated)

        // The mark describes the rows on screen, so it goes when they do:
        // cleared results, ...
        model.setResults(rows(1001))
        model.clearResults()
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertFalse(model.resultsWereTruncated)

        // ... an emptied field, ...
        model.query = "God"
        model.setResults(rows(1001))
        model.query = ""
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertFalse(model.resultsWereTruncated)

        // ... and a saved search put back, which holds its rows and no record
        // of whether they were cut.
        let saved = try XCTUnwrap(
            PSSearchHistoryItem(
                searchTermToDisplay: "God",
                strongs: false,
                fuzzy: false,
                type: .AndSearch,
                range: .AllRange,
                book: nil
            )
        )
        saved.results = [
            PSVerseTextEntry(key: "Genesis 1:1", text: "In the beginning God"),
        ]
        model.setResults(rows(1001))
        model.configure(
            modules: [kjv],
            preferredModule: "KJV",
            currentBookName: "Genesis",
            restoring: saved
        )
        XCTAssertEqual(model.results.map(\.reference), ["Genesis 1:1"])
        XCTAssertFalse(model.resultsWereTruncated)
    }

    /// The Settings-bundle reset is handled on activation only once launch
    /// preparation has finished.
    ///
    /// `reset_PocketSword` is flipped in the Settings app, so it can be waiting
    /// at a cold launch as well as on a return from the background. At a cold
    /// launch `LaunchCoordinator.prepare()` handles it, off the main actor. The
    /// activation handler read the same flag with no readiness check, so an
    /// activation arriving during preparation would run the reset a second
    /// time, on the main thread, alongside the first — the one main-thread path
    /// that could first-touch `PSModuleController` before `prepare()` had
    /// returned. From the `.ready` transition (`replayPendingURL()`) on, the
    /// handler is the only reader of the flag, as it always was on a warm
    /// return.
    @MainActor
    func testActivationResetWaitsForLaunchPreparation() {
        defaults.set(true, forKey: "reset_PocketSword")
        let session = AppSession(
            settings: SettingsModel(store: SettingsStore(defaults: defaults)),
            library: LibraryModel(
                bookmarkStore: BookmarkStore(
                    rootProvider: { PSBookmarkFolder() },
                    save: { true },
                    notificationCenter: NotificationCenter()
                ),
                historyStore: HistoryStore(
                    defaults: defaults,
                    cloudStore: HistoryCloudStoreStub(),
                    notificationCenter: NotificationCenter()
                ),
                notificationCenter: NotificationCenter()
            ),
            dictionary: DictionaryModel(store: DictionaryStore(
                defaults: defaults, moduleProvider: { nil }, moduleLoader: { _ in }
            )),
            readingStore: ReadingStateStore(defaults: defaults)
        )
        var resets = 0

        // Launch preparation is still running: the flag is `prepare()`'s.
        session.resetOnActivationIfRequested(defaults: defaults) { resets += 1 }
        XCTAssertEqual(
            resets,
            0,
            "An activation during launch preparation ran the reset itself."
        )

        // The `.ready` transition. The stand-in reset leaves the flag set, as a
        // flag flipped while the app was suspended would be.
        session.replayPendingURL()
        session.resetOnActivationIfRequested(defaults: defaults) { resets += 1 }
        XCTAssertEqual(resets, 1)

        // The real reset clears the flag, and without it an activation resets
        // nothing.
        defaults.removeObject(forKey: "reset_PocketSword")
        session.resetOnActivationIfRequested(defaults: defaults) { resets += 1 }
        XCTAssertEqual(resets, 1)
    }

    /// Search re-checks its index when the app becomes active.
    ///
    /// A foreground build that dies with the app is finished later by a
    /// background task (`SearchIndexBackgroundManager`), which can run inside
    /// this process while it is suspended and reports to no one. A Search
    /// workspace left on "No Search Index Installed" kept saying so over the
    /// finished index — nothing looked again short of a module switch or a
    /// relaunch — and its Build button dropped that index and spent tens of
    /// seconds rebuilding it. `indexMayHaveChanged()` is the activation hook:
    /// it adopts the index and runs the query left waiting in the field.
    ///
    /// Two things it must NOT do are pinned with it. Before `configure(...)`
    /// there is no module and nothing is asked: the first activation can
    /// arrive during launch preparation, when the engine is off limits. And a
    /// build still running is not asked either: coming back to the app is when
    /// the system expires a background build, and the engine would be queried
    /// on the main thread about a connection that build is about to close.
    @MainActor
    func testSearchAdoptsAnIndexBuiltOutsideTheWorkspace() async {
        // What the engine would answer, and how often it was asked.
        var fresh = false
        var freshnessChecks = 0
        let buildGate = SearchIndexBuildGate()
        let collector = ExpressionCollector()
        let model = SearchModel(
            optionsStore: SearchOptionsStore(defaults: defaults),
            indexCoordinator: SearchIndexCoordinator(
                freshnessProvider: { _ in
                    freshnessChecks += 1
                    return fresh
                },
                buildGate: buildGate,
                buildOperation: { _, _ in }
            ),
            debounceInterval: 0,
            featureProvider: { _, _ in true },
            queryOperation: { _, expression, _, _, _ in
                collector.record(expression)
                return []
            }
        )

        // An activation before `configure(...)`: no module, nothing asked.
        model.indexMayHaveChanged()
        XCTAssertEqual(freshnessChecks, 0)
        XCTAssertEqual(model.indexCoordinator.state, .unavailable)

        // Search opens on the build prompt, and a query typed there waits.
        model.configure(
            modules: [SearchModuleChoice(id: "KJV", kind: .bible)],
            preferredModule: "KJV",
            currentBookName: "Genesis",
            restoring: nil
        )
        XCTAssertEqual(model.indexCoordinator.state, .unavailable)
        XCTAssertEqual(freshnessChecks, 1)
        model.query = "love"
        XCTAssertTrue(collector.snapshot().isEmpty)

        // The background recovery build, through the gate it shares with the
        // coordinator, held open mid-build.
        defaults.set("KJV", forKey: Defaults.pendingSearchIndexModule)
        let backgroundStarted = expectation(description: "Background build started")
        let backgroundFinished = expectation(description: "Background build finished")
        let releaseBackground = DispatchSemaphore(value: 0)
        let manager = SearchIndexBackgroundManager(
            defaults: defaults,
            taskIdentifier: "test.search-index",
            scheduler: SearchIndexBackgroundManager.Scheduler(
                register: { _, _ in true },
                submit: { _, completion in completion(nil) },
                cancel: { _ in }
            ),
            buildGate: buildGate,
            buildOperation: { _, _ in
                backgroundStarted.fulfill()
                releaseBackground.wait()
            }
        )
        manager.performPendingBuild(cancellationRequested: { false }) { _, _ in
            backgroundFinished.fulfill()
        }
        await fulfillment(of: [backgroundStarted], timeout: 2)

        // An activation while it is still running leaves the engine alone.
        model.indexMayHaveChanged()
        XCTAssertEqual(
            freshnessChecks,
            1,
            "The engine was asked about an index a build was still writing."
        )
        XCTAssertEqual(model.indexCoordinator.state, .unavailable)

        // The build finishes after that activation: the index is fresh, nothing
        // has told Search, and the look that was skipped is not repeated. The
        // build prompt stays up over it — the gap `indexMayHaveChanged`
        // documents and leaves.
        releaseBackground.signal()
        await fulfillment(of: [backgroundFinished], timeout: 2)
        fresh = true
        XCTAssertEqual(model.indexCoordinator.state, .unavailable)
        XCTAssertTrue(collector.snapshot().isEmpty)

        // The next activation, whenever it comes, adopts it and runs the waiting
        // query.
        model.indexMayHaveChanged()
        XCTAssertEqual(
            model.indexCoordinator.state,
            .ready,
            "Search kept the build prompt over an index built in the background."
        )
        await collector.wait(forCount: 1, in: self)
        XCTAssertEqual(collector.snapshot().count, 1)
        XCTAssertTrue(collector.snapshot().first?.contains("love") ?? false)

        // A later activation finds nothing new and runs nothing.
        model.indexMayHaveChanged()
        XCTAssertEqual(model.indexCoordinator.state, .ready)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(
            collector.snapshot().count,
            1,
            "An activation with nothing changed re-ran the query on screen."
        )

        // An index that has gone missing becomes the build prompt again, rather
        // than a ready state that answers every query with nothing.
        fresh = false
        model.indexMayHaveChanged()
        XCTAssertEqual(model.indexCoordinator.state, .unavailable)
    }

    func testSearchIndexBackgroundManagerPersistsRecoveryRequest() {
        var submittedIdentifiers: [String] = []
        var cancelledIdentifiers: [String] = []
        let scheduler = SearchIndexBackgroundManager.Scheduler(
            register: { _, _ in true },
            submit: { request, completion in
                submittedIdentifiers.append(request.identifier)
                completion(nil)
            },
            cancel: {
                cancelledIdentifiers.append($0)
            }
        )
        let manager = SearchIndexBackgroundManager(
            defaults: defaults,
            taskIdentifier: "test.search-index",
            scheduler: scheduler,
            buildOperation: { _, _ in }
        )

        manager.beginForegroundBuild(module: "KJV")

        XCTAssertEqual(
            defaults.string(forKey: Defaults.pendingSearchIndexModule),
            "KJV"
        )
        XCTAssertEqual(submittedIdentifiers, ["test.search-index"])

        manager.finishForegroundBuild(module: "KJV")

        XCTAssertNil(
            defaults.string(forKey: Defaults.pendingSearchIndexModule)
        )
        XCTAssertEqual(cancelledIdentifiers, ["test.search-index"])
    }

    func testSearchIndexBackgroundManagerPerformsPendingBuild() {
        let completed = expectation(description: "Pending index build completed")
        defaults.set("KJV", forKey: Defaults.pendingSearchIndexModule)
        var builtModules: [String] = []
        let scheduler = SearchIndexBackgroundManager.Scheduler(
            register: { _, _ in true },
            submit: { _, completion in completion(nil) },
            cancel: { _ in }
        )
        let manager = SearchIndexBackgroundManager(
            defaults: defaults,
            taskIdentifier: "test.search-index",
            scheduler: scheduler,
            buildOperation: { module, progress in
                builtModules.append(module)
                var cancel = false
                progress?(1, &cancel)
                XCTAssertFalse(cancel)
            }
        )

        manager.performPendingBuild(
            cancellationRequested: { false }
        ) { success, shouldRetry in
            XCTAssertTrue(success)
            XCTAssertFalse(shouldRetry)
            completed.fulfill()
        }

        wait(for: [completed], timeout: 2)
        XCTAssertEqual(builtModules, ["KJV"])
        XCTAssertNil(
            defaults.string(forKey: Defaults.pendingSearchIndexModule)
        )
    }

    @MainActor
    func testForegroundAndBackgroundIndexBuildsAreSerialized() async {
        defaults.set("KJV", forKey: Defaults.pendingSearchIndexModule)
        let buildGate = SearchIndexBuildGate()
        let backgroundStarted = expectation(description: "Background build started")
        let backgroundFinished = expectation(description: "Background build finished")
        let foregroundStarted = expectation(description: "Foreground build started")
        let foregroundFinished = expectation(description: "Foreground build finished")
        let releaseBackground = DispatchSemaphore(value: 0)
        let stateLock = NSLock()
        var activeBuilds = 0
        var maximumActiveBuilds = 0
        var didStartForeground = false

        func enterBuild() {
            stateLock.withLock {
                activeBuilds += 1
                maximumActiveBuilds = max(maximumActiveBuilds, activeBuilds)
            }
        }

        func leaveBuild() {
            stateLock.withLock {
                activeBuilds -= 1
            }
        }

        let manager = SearchIndexBackgroundManager(
            defaults: defaults,
            taskIdentifier: "test.search-index",
            scheduler: SearchIndexBackgroundManager.Scheduler(
                register: { _, _ in true },
                submit: { _, completion in completion(nil) },
                cancel: { _ in }
            ),
            buildGate: buildGate,
            buildOperation: { _, _ in
                enterBuild()
                backgroundStarted.fulfill()
                releaseBackground.wait()
                leaveBuild()
            }
        )
        let coordinator = SearchIndexCoordinator(
            freshnessProvider: { _ in false },
            buildGate: buildGate,
            buildOperation: { _, _ in
                enterBuild()
                stateLock.withLock {
                    didStartForeground = true
                }
                foregroundStarted.fulfill()
                leaveBuild()
            }
        )
        coordinator.onCompletion = { success, cancelled in
            XCTAssertTrue(success)
            XCTAssertFalse(cancelled)
            foregroundFinished.fulfill()
        }

        manager.performPendingBuild(cancellationRequested: { false }) {
            success, shouldRetry in
            XCTAssertTrue(success)
            XCTAssertFalse(shouldRetry)
            backgroundFinished.fulfill()
        }
        await fulfillment(of: [backgroundStarted], timeout: 2)

        coordinator.build(module: "KJV")
        try? await Task.sleep(for: .milliseconds(100))

        let (startedBeforeRelease, activeBeforeRelease) = stateLock.withLock {
            (didStartForeground, maximumActiveBuilds)
        }
        XCTAssertFalse(startedBeforeRelease)
        XCTAssertEqual(activeBeforeRelease, 1)

        releaseBackground.signal()
        await fulfillment(
            of: [backgroundFinished, foregroundStarted, foregroundFinished],
            timeout: 2
        )

        let finalMaximum = stateLock.withLock { maximumActiveBuilds }
        XCTAssertEqual(finalMaximum, 1)
    }

    /// A FAILED background build keeps its recovery record and asks for a retry, then
    /// gives up at `maxBuildAttempts`.
    ///
    /// Dropping the record on the first failure would leave the user with no index
    /// and no retry. The bound matters as much as the retry — unbounded, a
    /// deterministic failure would re-run a ~30 s build on every cold launch.
    func testFailedBackgroundIndexBuildRetriesThenGivesUp() {
        defaults.set("KJV", forKey: Defaults.pendingSearchIndexModule)
        let manager = SearchIndexBackgroundManager(
            defaults: defaults,
            taskIdentifier: "test.search-index",
            scheduler: SearchIndexBackgroundManager.Scheduler(
                register: { _, _ in true },
                submit: { _, completion in completion(nil) },
                cancel: { _ in }
            ),
            buildOperation: { _, _ in
                throw PSSearchEngineError.sqlite("disk I/O error")
            }
        )

        for attempt in 1..<SearchIndexBackgroundManager.maxBuildAttempts {
            let done = expectation(description: "attempt \(attempt)")
            manager.performPendingBuild(cancellationRequested: { false }) {
                success, shouldRetry in
                XCTAssertFalse(success)
                XCTAssertTrue(
                    shouldRetry,
                    "attempt \(attempt) must ask for another background slot"
                )
                done.fulfill()
            }
            wait(for: [done], timeout: 5)
            XCTAssertEqual(
                defaults.string(forKey: Defaults.pendingSearchIndexModule),
                "KJV",
                "the recovery record must survive a retryable failure"
            )
        }

        let exhausted = expectation(description: "retry budget exhausted")
        manager.performPendingBuild(cancellationRequested: { false }) {
            success, shouldRetry in
            XCTAssertFalse(success)
            XCTAssertFalse(shouldRetry)
            exhausted.fulfill()
        }
        wait(for: [exhausted], timeout: 5)

        XCTAssertNil(
            defaults.string(forKey: Defaults.pendingSearchIndexModule),
            "the record must be dropped once the budget is spent"
        )
        XCTAssertEqual(
            defaults.integer(forKey: Defaults.pendingSearchIndexAttempts), 0,
            "the counter is meaningless without its module and must be cleared too"
        )
    }

    /// A background failure must not RESURRECT a record someone else has cleared.
    ///
    /// The interleaving: the user's own foreground build of the same module finishes
    /// (clearing the record) while a background build is still running, and the
    /// background build then fails. A resurrected retry would call
    /// `PSSearchEngine.build`, which opens with `dropIndex()`, DESTROYING the index
    /// the user just waited for. Mutation-checked: without the `stillPending` check
    /// this reports `shouldRetry: true` and writes the attempts counter.
    func testBackgroundFailureDoesNotResurrectAClearedRecoveryRecord() {
        defaults.set("KJV", forKey: Defaults.pendingSearchIndexModule)
        // Bound to a non-optional local: `defaults` is an implicitly-unwrapped
        // optional, and a capture list re-wraps it as `UserDefaults?`.
        let suite: UserDefaults = defaults
        let manager = SearchIndexBackgroundManager(
            defaults: suite,
            taskIdentifier: "test.search-index",
            scheduler: SearchIndexBackgroundManager.Scheduler(
                register: { _, _ in true },
                submit: { _, completion in completion(nil) },
                cancel: { _ in }
            ),
            buildOperation: { _, _ in
                // The foreground build lands mid-flight and clears the record.
                suite.removeObject(forKey: Defaults.pendingSearchIndexModule)
                throw PSSearchEngineError.sqlite("late failure")
            }
        )

        let done = expectation(description: "late failure")
        manager.performPendingBuild(cancellationRequested: { false }) {
            success, shouldRetry in
            XCTAssertFalse(success)
            XCTAssertFalse(
                shouldRetry,
                "a cleared record means someone else owns this module now"
            )
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        XCTAssertNil(
            defaults.string(forKey: Defaults.pendingSearchIndexModule),
            "the record must NOT be resurrected"
        )
        XCTAssertEqual(
            defaults.integer(forKey: Defaults.pendingSearchIndexAttempts), 0,
            "no budget may be spent on a module this manager no longer owns"
        )
    }

    /// An EXPIRED background build is not billed as a failure.
    ///
    /// `PSSearchEngine.build` throws `.cancelled` on expiry, so an expired run arrives
    /// with both an error and the cancellation flag set. Billing the error first would
    /// spend retry budget on work that was merely interrupted — which is why the expiry
    /// arm comes before the failure arm and reports `shouldRetry: true` with the record
    /// intact.
    func testExpiredBackgroundIndexBuildKeepsItsRecordWithoutSpendingBudget() {
        defaults.set("KJV", forKey: Defaults.pendingSearchIndexModule)
        let manager = SearchIndexBackgroundManager(
            defaults: defaults,
            taskIdentifier: "test.search-index",
            scheduler: SearchIndexBackgroundManager.Scheduler(
                register: { _, _ in true },
                submit: { _, completion in completion(nil) },
                cancel: { _ in }
            ),
            buildOperation: { _, _ in throw PSSearchEngineError.cancelled }
        )

        let done = expectation(description: "expired build")
        manager.performPendingBuild(cancellationRequested: { true }) {
            success, shouldRetry in
            XCTAssertFalse(success)
            XCTAssertTrue(shouldRetry, "expired work must be resubmitted")
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        XCTAssertEqual(
            defaults.string(forKey: Defaults.pendingSearchIndexModule), "KJV"
        )
        XCTAssertEqual(
            defaults.integer(forKey: Defaults.pendingSearchIndexAttempts), 0,
            "an expiration must not spend retry budget"
        )
    }

    /// A background build that RETURNED has built the index, even if its task
    /// expired on the way out.
    ///
    /// `PSSearchEngine.build` can only see a cancel at its 500-row progress
    /// poll. After the last one (row 31,000 of the KJV's 31,102) the remaining
    /// inserts, the COMMIT and the meta stamp cannot be stopped, so an expiry
    /// that lands there leaves a complete, stamped index and a build that
    /// returns normally with the flag set. Classified by the flag first, that
    /// was reported as an interrupted run: the recovery record stayed, the
    /// request was resubmitted, and the next background slot opened with
    /// `dropIndex()` on the finished index.
    ///
    /// So the order is success, then expiry, then failure. The flag is raised
    /// inside the operation, as it is on a device, rather than passed as
    /// `{ true }`: a build that was never allowed to start is not what this
    /// pins.
    func testBackgroundBuildThatFinishesAfterExpiryCountsAsBuilt() {
        defaults.set("KJV", forKey: Defaults.pendingSearchIndexModule)
        let flagLock = NSLock()
        var expired = false
        let manager = SearchIndexBackgroundManager(
            defaults: defaults,
            taskIdentifier: "test.search-index",
            scheduler: SearchIndexBackgroundManager.Scheduler(
                register: { _, _ in true },
                submit: { _, completion in completion(nil) },
                cancel: { _ in }
            ),
            buildGate: SearchIndexBuildGate(),
            buildOperation: { _, progress in
                // The engine's last poll finds nothing to stop for ...
                var cancel = false
                progress?(0.99, &cancel)
                XCTAssertFalse(cancel)
                // ... and the task expires after it, in the tail.
                flagLock.withLock { expired = true }
            }
        )

        let done = expectation(description: "late expiry")
        manager.performPendingBuild(
            cancellationRequested: { flagLock.withLock { expired } }
        ) { success, shouldRetry in
            XCTAssertTrue(
                success,
                "a build that returned has committed its index"
            )
            XCTAssertFalse(
                shouldRetry,
                "a retry would open with dropIndex() on the finished index"
            )
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        XCTAssertNil(
            defaults.string(forKey: Defaults.pendingSearchIndexModule),
            "nothing is left to recover"
        )
        XCTAssertEqual(
            defaults.integer(forKey: Defaults.pendingSearchIndexAttempts), 0
        )
    }

    /// A background build that finishes just as the user starts their own build
    /// of the same module leaves the recovery record alone.
    ///
    /// `beginForegroundBuild` writes the record for the build the user asked
    /// for and tells the background one to stop. Landing in the background
    /// build's tail, that stops nothing: the build returns, and counts as
    /// built. But the record is no longer its to clear. The foreground build is
    /// waiting at the gate, opens with `dropIndex()`, and needs the record if
    /// the app is killed before it finishes. Without the `foregroundModule`
    /// check the success arm clears it.
    func testALateBackgroundBuildLeavesTheRecordOfAForegroundBuild() {
        defaults.set("KJV", forKey: Defaults.pendingSearchIndexModule)
        let flagLock = NSLock()
        var cancelled = false
        // The operation needs the manager it belongs to; cleared at the end so
        // the two do not keep each other alive.
        var foreground: SearchIndexBackgroundManager?
        let manager = SearchIndexBackgroundManager(
            defaults: defaults,
            taskIdentifier: "test.search-index",
            scheduler: SearchIndexBackgroundManager.Scheduler(
                register: { _, _ in true },
                submit: { _, completion in completion(nil) },
                cancel: { _ in }
            ),
            buildGate: SearchIndexBuildGate(),
            buildOperation: { module, _ in
                // Build is tapped in the tail: the record is rewritten for the
                // foreground build and this one is told to stop, too late.
                foreground?.beginForegroundBuild(module: module)
                flagLock.withLock { cancelled = true }
            }
        )
        foreground = manager
        defer { foreground = nil }

        let done = expectation(description: "late background build")
        manager.performPendingBuild(
            cancellationRequested: { flagLock.withLock { cancelled } }
        ) { success, shouldRetry in
            XCTAssertTrue(success)
            XCTAssertFalse(shouldRetry)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        XCTAssertEqual(
            defaults.string(forKey: Defaults.pendingSearchIndexModule), "KJV",
            "the record belongs to the foreground build now"
        )

        // ... which clears it when it finishes.
        manager.finishForegroundBuild(module: "KJV")
        XCTAssertNil(
            defaults.string(forKey: Defaults.pendingSearchIndexModule)
        )
    }

    /// A foreground build that RETURNED is ready, even if Cancel was tapped on
    /// its way out.
    ///
    /// The Cancel button is up for the whole build and the engine stops only at
    /// a progress poll, so a tap in the tail cancels nothing: the index is
    /// committed and stamped. Classified by the flag first, the coordinator
    /// said `.cancelled` — no search ran, and the screen offered only "Build
    /// Index", which drops the finished index and spends another ~30 s
    /// rebuilding it. Nothing re-reads freshness until a relaunch or a module
    /// switch.
    @MainActor
    func testAnIndexBuildThatFinishesAfterALateCancelIsReady() async {
        let outcome = await outcomeOfAnIndexBuildCancelledMidFlight(
            endingWith: nil
        )

        XCTAssertEqual(outcome.state, .ready)
        XCTAssertEqual(outcome.success, true)
        XCTAssertEqual(outcome.cancelled, false)
    }

    /// The companion: a cancel the build DID see still ends cancelled.
    ///
    /// `PSSearchEngine.build` rolls back, drops the partial index and throws
    /// `.cancelled`, which arrives with the flag set. That throw, not the flag,
    /// is what makes a build cancelled.
    @MainActor
    func testAnIndexBuildThatStopsForACancelIsCancelled() async {
        let outcome = await outcomeOfAnIndexBuildCancelledMidFlight(
            endingWith: PSSearchEngineError.cancelled
        )

        XCTAssertEqual(outcome.state, .cancelled)
        XCTAssertEqual(outcome.success, false)
        XCTAssertEqual(outcome.cancelled, true)
    }

    /// Starts a foreground build, cancels it while the operation is running,
    /// then lets the operation end: by returning, or by throwing `error`.
    @MainActor
    private func outcomeOfAnIndexBuildCancelledMidFlight(
        endingWith error: Error?
    ) async -> (state: SearchIndexState, success: Bool?, cancelled: Bool?) {
        let started = expectation(description: "Index build started")
        let completed = expectation(description: "Index build completed")
        let release = DispatchSemaphore(value: 0)
        let coordinator = SearchIndexCoordinator(
            freshnessProvider: { _ in false },
            buildGate: SearchIndexBuildGate(),
            buildOperation: { _, _ in
                started.fulfill()
                release.wait()
                if let error {
                    throw error
                }
            }
        )
        var success: Bool?
        var cancelled: Bool?
        coordinator.onCompletion = {
            success = $0
            cancelled = $1
            completed.fulfill()
        }

        coordinator.build(module: "KJV")
        await fulfillment(of: [started], timeout: 2)
        coordinator.cancel()
        XCTAssertEqual(coordinator.state, .cancelling)

        release.signal()
        await fulfillment(of: [completed], timeout: 2)

        return (coordinator.state, success, cancelled)
    }

    /// Every chapter link survives the round trip to the URL the text carries.
    ///
    /// `AttributedString.link` is the only way SwiftUI makes a span of `Text`
    /// tappable, so a typed `InlineLink` has to become a URL and come back. A lossy
    /// encoding would not fail to build; it would open the wrong lexicon entry.
    func testChapterLinksSurviveTheURLRoundTrip() throws {
        let cases: [InlineLink] = [
            .strongs(type: "Hebrew", value: "0430"),
            .strongs(type: "Greek", value: "2222"),
            // The `-` flag bakes an EMPTY type, which is the case an encoding that
            // assumes two path components would drop.
            .strongs(type: "", value: "1254"),
            .morph(type: "robinson%3AN-ASF", value: "N-ASF"),
            // The reconstructed `strongMorph%3A…` form, which carries a percent
            // escape of its own.
            .morph(type: "strongMorph%3ATH8804", value: "TH8804"),
            // `passage` arrives URL-encoded off the anchor and is decoded downstream
            // by `PSContentReader.noteBody`, so it must survive as-is rather than
            // being decoded in transit.
            .note(kind: "n", value: "1", module: "KJV", passage: "Genesis+4%3A1"),
            .scriptRef(value: "Gen 1:1"),
            .verseMenu(verse: 16),
            // A word in Underlined Words mode, with one number and with two.
            .strongsWord(numbers: ["H07225"]),
            .strongsWord(numbers: ["H0853", "H01254"]),
            .strongsWord(numbers: ["G3588", "G2316"]),
        ]

        for link in cases {
            let url = try XCTUnwrap(link.url, "\(link) produced no URL")
            let decoded = try XCTUnwrap(
                InlineLink(url: url),
                "\(link) did not decode back from \(url)"
            )
            XCTAssertEqual(decoded, link, "round trip changed \(link) via \(url)")
        }

        // Anything that is not ours must decode to nil, so the view's `openURL`
        // handler falls through to `.systemAction` — which is what lets MHCC's own
        // `sword://` scripture links keep working.
        XCTAssertNil(InlineLink(url: try XCTUnwrap(URL(string: "sword://Bible/John%203:16"))))
        XCTAssertNil(InlineLink(url: try XCTUnwrap(URL(string: "https://crosswire.org"))))
        XCTAssertNil(InlineLink(url: try XCTUnwrap(URL(string: "pslink://nonsense/1"))))
        XCTAssertNil(InlineLink(url: try XCTUnwrap(URL(string: "pslink://strongsword"))),
                     "A word link with no number is no link.")
    }

    /// The per-module display toggles a module's BAKED feature set earns it:
    /// **KJV yields exactly seven rows, and Cross-references is not among them** (no
    /// `OSISScripref` filter, no `Feature=Scripref`), while **MHCC yields zero**,
    /// which hides the control instead of presenting an empty menu.
    ///
    /// The seventh, Interlinear, is not the feature set's: its words are in a file
    /// of their own (`PSInterlinearStore`). Without that file KJV has the other
    /// six, in the same order.
    func testDisplayTogglesMatchBakedFeatureSets() throws {
        let store = try XCTUnwrap(
            PSContentStore.shared,
            "PSContentStore.shared is required for the baked feature set."
        )

        let kjv = ReaderDisplayToggle.toggles(
            forModule: BundledModules.bible,
            store: store,
            hasInterlinear: true
        )
        XCTAssertEqual(
            kjv.map(\.id),
            ["strongs", "morph", "headings", "footnotes", "redLetter", "vpl",
             "interlinear"],
            "KJV earns seven rows in this order, with no cross-references row."
        )
        XCTAssertEqual(
            ReaderDisplayToggle.toggles(
                forModule: BundledModules.bible,
                store: store,
                hasInterlinear: false
            ),
            Array(kjv.dropLast()),
            "Without the original words there is no Interlinear row, and no other change."
        )
        XCTAssertFalse(kjv.contains { $0.id == "xref" })
        // Strong's is a choice of four (`StrongsDisplay`) over three keys; every
        // other row is a flip of one.
        XCTAssertEqual(kjv.map(\.control),
                       [.strongsDisplay, .toggle, .toggle, .toggle, .toggle, .toggle,
                        .toggle])
        XCTAssertEqual(kjv.first?.preferences,
                       [Defaults.strongsPreference, Defaults.strongsUnderlinePreference,
                        Defaults.strongsInvisiblePreference])
        // Each row must carry the same unsuffixed pref name the UIKit menu wrote,
        // because the persisted key is "<pref>_<ModuleName>".
        XCTAssertEqual(
            kjv.map(\.preference),
            [
                Defaults.strongsPreference,
                Defaults.morphPreference,
                Defaults.headingsPreference,
                Defaults.footnotesPreference,
                Defaults.redLetterPreference,
                Defaults.vplPreference,
                Defaults.interlinearPreference,
            ]
        )
        XCTAssertEqual(Defaults.interlinearPreference, "interlinearPreference")

        XCTAssertTrue(
            ReaderDisplayToggle.toggles(
                forModule: BundledModules.commentary,
                store: store,
                hasInterlinear: false
            ).isEmpty,
            "MHCC declares no Feature= and no GlobalOptionFilter, so it earns no rows."
        )

        // A nil module or a nil store yields nothing rather than crashing — the
        // old `guard let ... else { setSettingsMenu(nil) }` path.
        XCTAssertTrue(
            ReaderDisplayToggle.toggles(
                forModule: nil, store: store, hasInterlinear: true
            ).isEmpty
        )
        XCTAssertTrue(
            ReaderDisplayToggle.toggles(
                forModule: BundledModules.bible,
                store: nil,
                hasInterlinear: true
            ).isEmpty
        )
    }

    /// The chrome model reads each toggle's CURRENT per-module value, so the
    /// checkmark reflects the pref rather than a stale snapshot.
    @MainActor
    func testChromeModelReflectsPerModuleToggleValues() throws {
        let store = try XCTUnwrap(PSContentStore.shared)
        defaults.psSet(
            true,
            forPref: Defaults.strongsPreference,
            module: BundledModules.bible
        )
        defaults.psSet(
            false,
            forPref: Defaults.vplPreference,
            module: BundledModules.bible
        )
        defaults.psSet(
            false,
            forPref: Defaults.interlinearPreference,
            module: BundledModules.bible
        )

        let chrome = ReaderChromeModel()
        chrome.reloadDisplayToggles(
            forModule: BundledModules.bible,
            store: store,
            defaults: defaults
        )

        // Interlinear last. Off, it leaves Verse Per Line to the reader.
        XCTAssertEqual(chrome.displayToggles.count, 7)
        XCTAssertEqual(chrome.displayToggleValues["interlinear"], false)
        XCTAssertTrue(chrome.displayToggles.allSatisfy(chrome.isEnabled))
        XCTAssertEqual(chrome.displayToggleValues["strongs"], true)
        XCTAssertEqual(chrome.displayToggleValues["vpl"], false)
        XCTAssertEqual(chrome.strongsDisplay, .numbers)

        defaults.psSet(
            true,
            forPref: Defaults.strongsUnderlinePreference,
            module: BundledModules.bible
        )
        chrome.reloadDisplayToggles(
            forModule: BundledModules.bible,
            store: store,
            defaults: defaults
        )
        XCTAssertEqual(chrome.strongsDisplay, .words)

        // With Interlinear on every verse has a row, so Verse Per Line has nothing
        // to say: its row is disabled, still showing the value it has saved.
        for saved in [false, true] {
            defaults.psSet(saved, forPref: Defaults.vplPreference,
                           module: BundledModules.bible)
            defaults.psSet(true, forPref: Defaults.interlinearPreference,
                           module: BundledModules.bible)
            chrome.reloadDisplayToggles(
                forModule: BundledModules.bible,
                store: store,
                defaults: defaults
            )
            XCTAssertEqual(chrome.displayToggleValues["interlinear"], true)
            XCTAssertEqual(chrome.displayToggleValues["vpl"], saved)
            XCTAssertEqual(
                chrome.displayToggles.filter { !chrome.isEnabled($0) }.map(\.id), ["vpl"]
            )
        }

        // Without the original words there is no row to turn on.
        chrome.reloadDisplayToggles(
            forModule: BundledModules.bible,
            store: store,
            interlinearStore: nil,
            defaults: defaults
        )
        XCTAssertEqual(chrome.displayToggles.count, 6)

        // Switching to a module with no features empties both, which is what hides
        // the control.
        chrome.reloadDisplayToggles(
            forModule: BundledModules.commentary,
            store: store,
            defaults: defaults
        )
        XCTAssertTrue(chrome.displayToggles.isEmpty)
        XCTAssertTrue(chrome.displayToggleValues.isEmpty)
        XCTAssertEqual(chrome.strongsDisplay, .off)
    }

    /// The Strong's choice reads every saved boolean as it always read, writes
    /// the three keys it reads, and is Invisible until the reader chooses.
    ///
    /// `strongsPreference` keeps its meaning — Strong's shown at all — so a saved
    /// `true`, and the `-strongsPreference_KJV YES` launch argument the
    /// XCUITests pass, still mean the numbers. The underline and invisible keys
    /// mean nothing while it is off or absent, and the invisible key wins over
    /// the underline key. Absent, it is the reader never having chosen (a first
    /// launch, or after a reset): `StrongsDisplay.initial`, Invisible.
    func testStrongsDisplayReadsAndWritesItsThreeKeys() {
        let module = BundledModules.bible
        let strongs = defaults.psModuleKey(Defaults.strongsPreference, module)
        let underline = defaults.psModuleKey(Defaults.strongsUnderlinePreference, module)
        let invisible = defaults.psModuleKey(Defaults.strongsInvisiblePreference, module)
        XCTAssertEqual(strongs, "strongsPreference_KJV")
        XCTAssertEqual(underline, "strongsUnderlinePreference_KJV")
        XCTAssertEqual(invisible, "strongsInvisiblePreference_KJV")
        func current() -> StrongsDisplay {
            StrongsDisplay.current(forModule: module, defaults: defaults)
        }
        func stored() -> [Bool?] {
            [strongs, underline, invisible].map { defaults.object(forKey: $0) as? Bool }
        }

        // Nothing stored: the reader has never chosen, and gets the default.
        XCTAssertEqual(StrongsDisplay.initial, .invisible)
        XCTAssertEqual(current(), .invisible)
        // The other two keys alone are no choice.
        defaults.set(true, forKey: underline)
        XCTAssertEqual(current(), .invisible)
        defaults.set(false, forKey: invisible)
        XCTAssertEqual(current(), .invisible)
        defaults.removeObject(forKey: underline)
        defaults.removeObject(forKey: invisible)

        defaults.set(false, forKey: strongs)
        XCTAssertEqual(current(), .off, "An explicit Off wins over the default")
        defaults.set(true, forKey: strongs)
        XCTAssertEqual(current(), .numbers)
        // As a launch argument writes it: the string "YES".
        defaults.set("YES", forKey: strongs)
        XCTAssertEqual(current(), .numbers)
        defaults.set(true, forKey: underline)
        XCTAssertEqual(current(), .words)
        defaults.set(true, forKey: invisible)
        XCTAssertEqual(current(), .invisible, "The underline key won over the invisible key")
        defaults.set(false, forKey: underline)
        XCTAssertEqual(current(), .invisible)
        defaults.set("NO", forKey: invisible)
        XCTAssertEqual(current(), .numbers, "A NO argument for the invisible key is the numbers")
        defaults.set(true, forKey: invisible)
        defaults.set(true, forKey: underline)
        defaults.set(false, forKey: strongs)
        XCTAssertEqual(current(), .off, "The underline and invisible keys alone show nothing.")

        StrongsDisplay.write(.numbers, forModule: module, defaults: defaults)
        XCTAssertEqual(stored(), [true, false, false])
        StrongsDisplay.write(.words, forModule: module, defaults: defaults)
        XCTAssertEqual(stored(), [true, true, false])
        StrongsDisplay.write(.invisible, forModule: module, defaults: defaults)
        XCTAssertEqual(stored(), [true, false, true])
        StrongsDisplay.write(.off, forModule: module, defaults: defaults)
        XCTAssertEqual(stored(), [false, false, false],
                       "Off left a key on for the next thing to turn Strong's on")
        XCTAssertEqual(current(), .off)
        defaults.set(true, forKey: strongs)
        XCTAssertEqual(current(), .numbers, "Strong's turned on after Off is the numbers")
        for display in StrongsDisplay.allCases {
            StrongsDisplay.write(display, forModule: module, defaults: defaults)
            XCTAssertEqual(current(), display)
        }

        // A reset removes all three (`LaunchCoordinator.resetPreferences`).
        for key in [strongs, underline, invisible] {
            defaults.removeObject(forKey: key)
        }
        XCTAssertEqual(current(), .invisible)
    }

    /// The accessibility-identifier prefix keeps the UIKit menu's per-tab spelling
    /// ("bible." / "commentary."), so the identifiers do not change meaning.
    @MainActor
    func testChromeIdentifierPrefixFollowsTab() {
        let chrome = ReaderChromeModel()
        chrome.isBibleTab = true
        XCTAssertEqual(chrome.identifierPrefix, "bible")
        chrome.isBibleTab = false
        XCTAssertEqual(chrome.identifierPrefix, "commentary")
    }

    /// `AppSession.start()` restores the persisted reading position and wires the
    /// settings side effects: the restored snapshot must carry both verse positions
    /// independently, and a font change must reach the reader.
    @MainActor
    func testSessionStartRestoresReadingStateAndWiresSettingsEffects() {
        defaults.set("John 3", forKey: Defaults.lastRef)
        defaults.set("16", forKey: Defaults.bibleVersePosition)
        defaults.set("17", forKey: Defaults.commentaryVersePosition)
        let settings = SettingsModel(store: SettingsStore(defaults: defaults))
        let session = AppSession(
            settings: settings,
            readingStore: ReadingStateStore(defaults: defaults)
        )

        session.start()

        XCTAssertEqual(session.reading.reference?.chapterRef, "John 3")
        XCTAssertEqual(session.reading.bibleVerse, 16)
        XCTAssertEqual(session.reading.commentaryVerse, 17)

        // A font change must post the redisplay the reader observes; that post IS
        // the whole mechanism by which Preferences reaches the reading surface.
        let redisplayed = expectation(
            forNotification: .resetBibleAndCommentaryView,
            object: nil
        )
        settings.fontName = "Gentium Plus"
        wait(for: [redisplayed], timeout: 2)
        XCTAssertEqual(
            defaults.string(forKey: Defaults.fontNamePreference),
            "Gentium Plus"
        )
    }

    /// `LibraryModel` refreshes its snapshots off `bookmarksChanged` /
    /// `historyChanged`: a mutation behind the store's back, announced by
    /// notification, must reach the published arrays, because that is what makes the
    /// SwiftUI lists update.
    @MainActor
    func testLibraryModelReloadsSnapshotsOnChangeNotifications() {
        let firstBookmark = PSBookmark(
            name: "First",
            dateAdded: nil,
            dateLastAccessed: nil,
            bibleReference: "John 1:1"
        )
        let root = PSBookmarkFolder(
            name: "Bookmarks",
            dateAdded: nil,
            dateLastAccessed: nil,
            rgbHexString: nil,
            children: [firstBookmark]
        )
        let center = NotificationCenter()
        let library = LibraryModel(
            bookmarkStore: BookmarkStore(rootProvider: { root }),
            historyStore: HistoryStore(
                defaults: defaults,
                cloudStore: HistoryCloudStoreStub(),
                notificationCenter: center
            ),
            notificationCenter: center
        )
        library.startObservingChanges()

        XCTAssertEqual(library.bookmarks.count, 1)

        root.children = [
            firstBookmark,
            PSBookmark(
                name: "Second",
                dateAdded: nil,
                dateLastAccessed: nil,
                bibleReference: "John 1:2"
            ),
        ]
        defaults.set(
            [["John 1:1", "0", "KJV", Date(timeIntervalSince1970: 1)]],
            forKey: AppConstants.historyName
        )
        center.post(name: .bookmarksChanged, object: nil)
        center.post(name: .historyChanged, object: nil)

        XCTAssertEqual(library.bookmarks.count, 2)
        XCTAssertEqual(library.history.count, 1)
    }

    /// `HistoryStore.addEntry` writes the byte-exact persisted row shape
    /// `[ref, "0", module, NSDate]` — positional, with `"0"` a literal string.
    /// `PersistedFormatTests` locks the reader side; this locks the writer.
    @MainActor
    func testHistoryStoreAddEntryWritesThePersistedRowShape() throws {
        defaults.set("Genesis 5", forKey: Defaults.lastRef)
        defaults.set("9", forKey: Defaults.bibleVersePosition)
        defaults.removeObject(forKey: AppConstants.historyName)

        let store = HistoryStore(
            defaults: defaults,
            cloudStore: HistoryCloudStoreStub(),
            notificationCenter: NotificationCenter(),
            moduleNameProvider: { _ in BundledModules.bible }
        )
        store.addEntry(mode: .bible)

        let history = try XCTUnwrap(
            defaults.array(forKey: AppConstants.historyName)
        )
        XCTAssertEqual(history.count, 1)
        let row = try XCTUnwrap(history[0] as? [Any])
        XCTAssertEqual(row.count, 4)
        XCTAssertEqual(row[0] as? String, "Genesis 5:9")
        XCTAssertEqual(
            row[1] as? String,
            "0",
            "The scroll slot is the literal string \"0\", not a number."
        )
        XCTAssertEqual(row[2] as? String, BundledModules.bible)
        XCTAssertNotNil(row[3] as? Date)

        // Re-recording the same reference in the same module REPLACES the row
        // rather than appending, which is what keeps the list from filling with
        // one entry per scroll.
        store.addEntry(mode: .bible)
        XCTAssertEqual(
            defaults.array(forKey: AppConstants.historyName)?.count,
            1
        )
    }

    /// A page turn records the chapter it goes to before the new page is drawn, and
    /// does not wait there for the defaults to be written out. They are written as the
    /// app is left.
    @MainActor
    func testRecordingAChapterDoesNotWaitForTheDefaultsToBeWritten() throws {
        final class WaitedDefaults: UserDefaults {
            var waits = 0
            override func synchronize() -> Bool {
                waits += 1
                return super.synchronize()
            }
        }
        let name = "WaitedDefaults"
        let waited = try XCTUnwrap(WaitedDefaults(suiteName: name))
        defer { waited.removePersistentDomain(forName: name) }
        waited.set("Genesis 5", forKey: Defaults.lastRef)
        HistoryStore(
            defaults: waited,
            cloudStore: HistoryCloudStoreStub(),
            notificationCenter: NotificationCenter(),
            moduleNameProvider: { _ in BundledModules.bible }
        ).addEntry(mode: .bible)
        XCTAssertEqual(waited.array(forKey: AppConstants.historyName)?.count, 1)
        XCTAssertEqual(waited.waits, 0)
    }

    func testVerseLayoutStoreTracksTheInlineVerseAtTheViewportTop() {
        let store = VerseLayoutStore()
        store.replace(
            with: [
                VerseLayoutFragment(
                    verse: 1,
                    rect: CGRect(x: 0, y: 0, width: 180, height: 20),
                    order: 0
                ),
                VerseLayoutFragment(
                    verse: 2,
                    rect: CGRect(x: 180, y: 0, width: 80, height: 20),
                    order: 1
                ),
                VerseLayoutFragment(
                    verse: 2,
                    rect: CGRect(x: 0, y: 20, width: 260, height: 20),
                    order: 2
                ),
                VerseLayoutFragment(
                    verse: 3,
                    rect: CGRect(x: 0, y: 40, width: 260, height: 20),
                    order: 3
                ),
            ]
        )

        XCTAssertEqual(store.verse(at: 10, fallback: 1), 1)
        XCTAssertEqual(store.verse(at: 25, fallback: 1), 2)
        XCTAssertEqual(store.verse(at: 45, fallback: 1), 3)
        XCTAssertEqual(store.verse(at: 100, fallback: 1), 3)
    }

    /// Renders ten verses, each as wide as a line, through the reader's own text renderer and asks
    /// the store for the verse at the middle of each line.
    ///
    /// The test above hands the store text-view coordinates directly; this pins
    /// that the RENDERER records them in that space. With a line's origin added to
    /// bounds that already include it, every fragment sat at about twice its real y
    /// and this read `[1, 1, 2, 2, 3, 3, 4, 4, 5, 5]`: the toolbar title and
    /// `bibleVersePosition` moved through a flowing paragraph at half speed and
    /// never reached its second half.
    @MainActor
    func testVerseTrackingRendererRecordsFragmentsInTextViewCoordinates() throws {
        var text = ""
        var verses: [VerseStart] = []
        for verse in 1...10 {
            verses.append(VerseStart(verse: verse, offset: text.utf16.count))
            text += "Verse\u{A0}\(verse)" + (verse == 10 ? "" : " ")
        }
        let store = VerseLayoutStore()
        let renderer = ImageRenderer(
            content: Text(verbatim: text)
                .font(.system(size: 20))
                .textRenderer(VerseTrackingTextRenderer(layoutStore: store, verses: verses))
                .frame(width: 100, alignment: .leading)
        )
        renderer.scale = 1
        let height = try XCTUnwrap(renderer.uiImage).size.height

        XCTAssertEqual(
            (0..<10).map {
                store.verse(at: height * (CGFloat($0) + 0.5) / 10, fallback: 0)
            },
            Array(1...10)
        )
    }

    /// Scrolls a flowing paragraph past the top half a point at a time and collects
    /// every change of verse the tracker reports: 1 to 12, each once, in order.
    ///
    /// The text is built the way `ParagraphRow` builds it — superscript label, body,
    /// the reader's line spacing — because the label is what made
    /// the tracker step backwards. A label's own bounds start about 2 pt above the
    /// body text's, so with each fragment at its run's height the gap above a line
    /// holding the tail of verse N-1 and the start of verse N read N, and the line
    /// itself read N-1 again: one backward step of the title, and two defaults
    /// writes, per verse. Correcting the fragments' position alone doubles those
    /// steps, which is why this is pinned beside the test above.
    @MainActor
    func testFlowingVerseTrackerNeverStepsBackwards() throws {
        let style = ChapterTextRenderer.Style(
            fontName: "Georgia", fontSize: 20, lineSpacingMultiple: 1.4
        )
        var text = AttributedString()
        var verses: [VerseStart] = []
        for verse in 1...12 {
            verses.append(VerseStart(verse: verse, offset: text.utf16.count))
            text += ChapterTextRenderer.verseLabel(verse, style: style)
            text += ChapterTextRenderer.attributed(
                runs: [
                    InlineRun(
                        text: "In the beginning God created the heaven and the earth "
                            + "and so on and so forth for a while. "
                    ),
                ],
                style: style
            )
        }
        let store = VerseLayoutStore()
        let renderer = ImageRenderer(
            content: Text(text)
                .lineSpacing(style.fontSize * (style.lineSpacingMultiple - 1))
                .textRenderer(VerseTrackingTextRenderer(layoutStore: store, verses: verses))
                .frame(width: 360, alignment: .leading)
        )
        renderer.scale = 1
        let height = try XCTUnwrap(renderer.uiImage).size.height

        // Each element is one retitle on the way down the paragraph.
        var reported: [Int] = []
        for offset in stride(from: CGFloat(0), to: height, by: 0.5) {
            let verse = store.verse(at: offset, fallback: 0)
            if verse != reported.last { reported.append(verse) }
        }
        XCTAssertEqual(reported, Array(1...12))
    }

    // MARK: Drawing a tall text

    /// The band covers the screen and a good way past it wherever the reader is, on
    /// every size of screen, and is never taller than can be drawn (issue #50).
    func testTheDrawnBandCoversTheScreenWhereverTheReaderIs() {
        // An iPhone 18 Pro and Pro Max, a small iPhone, and an iPad Pro 13-inch.
        for (screen, scale) in [(874, 3), (956, 3), (667, 2), (1376, 2)] as [(CGFloat, CGFloat)] {
            let tallest = TextDrawingBand.tallest / scale
            let limit = TextDrawingBand.tallestWhole / scale
            for height in [limit + 1, limit * 1.5, 180_000] {
                XCTAssertFalse(TextDrawingBand.fits(height, displayScale: scale))
                var bands: Set<Range<CGFloat>> = []
                // From the text's top at the foot of the screen to its foot at the top.
                let places = stride(from: -screen, through: height, by: height / 997)
                for top in places {
                    let band = TextDrawingBand.band(
                        ofTextHeight: height, visible: top...(top + screen),
                        displayScale: scale
                    )
                    bands.insert(band)
                    XCTAssertEqual(band.upperBound - band.lowerBound, tallest, accuracy: 0.01)
                    XCTAssertLessThanOrEqual(band.lowerBound, max(0, top - 400))
                    XCTAssertGreaterThanOrEqual(band.upperBound,
                                                min(height, top + screen + 400) - 0.01)
                }
                // It moves in steps, not with every point scrolled.
                XCTAssertLessThanOrEqual(CGFloat(bands.count),
                                         height * scale / TextDrawingBand.step + 2)
            }
            XCTAssertTrue(TextDrawingBand.fits(limit, displayScale: scale))
            XCTAssertEqual(
                TextDrawingBand.band(ofTextHeight: 180_000, visible: nil, displayScale: scale),
                0..<tallest, "A text whose place is not known is drawn from its top."
            )
        }
    }

    /// A text is drawn by its row's renderer or by the band's, never by both and
    /// never by neither, on either side of the height that parts them. The row's
    /// records every verse either way.
    @MainActor
    func testATextIsDrawnByOneRendererOnEitherSideOfTheLimit() throws {
        let font = try XCTUnwrap(UIFont(name: "Menlo-Regular", size: 20))
        let scale: CGFloat = 2
        func text(lines: Int) -> Text {
            Text(verbatim: Array(repeating: "MMMM", count: lines).joined(separator: " "))
        }
        // Room for one word, so that each takes a line.
        let width = ("MMMMMM" as NSString).size(withAttributes: [.font: font]).width
            .rounded(.up)
        /// The ink in each line's part of the picture.
        func ink(_ renderer: some TextRenderer, lines: Int) throws -> [Int] {
            let image = ImageRenderer(content: text(lines: lines)
                .font(.custom(font.fontName, fixedSize: font.pointSize))
                .foregroundStyle(.black)
                .textRenderer(renderer)
                .frame(width: width, alignment: .leading)
                // Something is always drawn: a picture of nothing came back as the
                // picture before it.
                .background(.white))
            image.scale = scale
            let picture = try XCTUnwrap(image.cgImage)
            // Nor is one drawn whole that is taller than a renderer's drawing can be.
            XCTAssertLessThan(picture.height, 8192)
            let across = picture.width, grey = greyPixels(of: picture)
            return (0..<lines).map { line in
                let rows = (picture.height * line / lines)..<(picture.height * (line + 1) / lines)
                return grey[(rows.lowerBound * across)..<(rows.upperBound * across)]
                    .count { $0 < 128 }
            }
        }
        let lineHeight = font.lineHeight
        let limit = Int(TextDrawingBand.tallestWhole / scale / lineHeight)
        for lines in [limit - 1, limit, limit + 1, limit + 2] {
            let store = VerseLayoutStore()
            let verses = (0..<lines).map { VerseStart(verse: $0 + 1, offset: $0 * 5) }
            let row = try ink(VerseTrackingTextRenderer(layoutStore: store, verses: verses),
                              lines: lines)
            let band = try ink(TextBandRenderer(band: 0..<CGFloat.infinity), lines: lines)
            let fits = lines <= limit
            XCTAssertTrue(row.allSatisfy { fits ? $0 > 0 : $0 == 0 }, "\(lines) lines, by the row")
            XCTAssertTrue(band.allSatisfy { fits ? $0 == 0 : $0 > 0 }, "\(lines) lines, by the band")
            XCTAssertEqual(store.verse(at: lineHeight * (CGFloat(lines) - 0.5), fallback: 0), lines)
        }

        // The lines the band touches, and no others.
        let lines = limit + 5
        let band = try ink(TextBandRenderer(band: (lineHeight * 10.5)..<(lineHeight * 20.5)),
                           lines: lines)
        XCTAssertEqual(band.indices.filter { band[$0] > 0 }, Array(10...20))
    }

    /// A paragraph many times too tall to be drawn whole is drawn wherever the
    /// scroll view is, and drawing it moves the scroll view nowhere.
    ///
    /// Moved with no finger, which is when a new layout in the scroll view's content
    /// sends it back: with the band in the row's own layout the second step went
    /// back to the top (`drawsTallText(_:lineSpacing:)`).
    @MainActor
    func testATallParagraphIsDrawnWhereverItIsScrolledTo() throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        try withPreservedPanePositionKeys { _, _ in
            let pane = ReaderPaneModel(mode: .bible)
            pane.versePerLine = false
            // Not the saved size: the paragraph has to be a tall one on an iPad too.
            pane.textStyle = ChapterTextRenderer.Style(
                fontName: "Georgia", fontSize: 28, lineSpacingMultiple: 1.4
            )
            pane.document = ChapterDocument(verses: (1...300).map {
                ChapterVerse(number: $0, runs: [InlineRun(
                    text: "In the beginning God created the heaven and the earth, "
                        + "and so on and so forth for a while."
                )])
            })
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: ChapterTextView(pane: pane))
            window.isHidden = false
            defer { window.isHidden = true }
            func settle() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15)) }
            settle()

            @MainActor func scrollView(in view: UIView) -> UIScrollView? {
                if let view = view as? UIScrollView { return view }
                return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
            }
            let scroll = try XCTUnwrap(scrollView(in: window))
            XCTAssertGreaterThan(scroll.contentSize.height * window.traitCollection.displayScale,
                                 8192 * 3, "The paragraph is not tall enough to ask anything.")
            for step in 0..<12 {
                if step > 0 { scroll.contentOffset.y += 500 }
                let asked = scroll.contentOffset.y
                settle()
                XCTAssertEqual(scroll.contentOffset.y, asked, accuracy: 0.5,
                               "Step \(step) did not stay where it was put.")
                let picture = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
                }
                let middle = CGRect(x: 0, y: window.bounds.height * 0.3,
                                    width: window.bounds.width, height: window.bounds.height * 0.3)
                XCTAssertGreaterThan(try inkShare(of: picture, in: middle), 0.02,
                                     "Nothing is drawn at step \(step).")
            }
        }
    }

    /// A row's text looks the same whichever draws it, the row or the copy over it
    /// (`drawsTallText(_:lineSpacing:)`), to the pixel. The row is what a finger, a
    /// selection and a link go by, so a copy a line out would show one word and open
    /// another, with nothing else to say so.
    ///
    /// Short texts, drawn by the row and then, with the limit lowered to nothing, by
    /// the copy: flowing verses with Strong's numbers, a Psalm's title, and a commentary.
    @MainActor
    func testATallTextsCopyIsDrawnExactlyWhereItsRowWouldBe() throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        func pictures(of ref: String, _ mode: ReadingMode, limit: CGFloat) throws -> [CGImage] {
            let module = mode == .bible ? "KJV" : "MHCC"
            let pane = ReaderPaneModel(mode: mode)
            pane.versePerLine = false
            pane.textStyle = ChapterTextRenderer.Style(
                fontName: "Georgia", fontSize: 20, lineSpacingMultiple: 1.4
            )
            var options = PSChapterExpander.Options()
            options.strongs = mode == .bible
            pane.document = try XCTUnwrap(PSContentReader.shared.chapterDocument(
                module: module, ref: ref, kind: mode == .bible ? .bible : .commentary,
                options: options, applyBookmarkHighlights: false
            ))
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(
                rootView: ChapterTextView(pane: pane).environment(\.tallestWholeText, limit)
            )
            window.isHidden = false
            defer { window.isHidden = true }
            func scrollView(in view: UIView) -> UIScrollView? {
                if let view = view as? UIScrollView { return view }
                return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
            }
            func settle() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2)) }
            settle()
            let scroll = try XCTUnwrap(scrollView(in: window))
            let top = scroll.contentOffset.y
            return try [0, 300].map { offset in
                scroll.contentOffset.y = top + offset
                settle()
                return try XCTUnwrap(UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
                }.cgImage)
            }
        }
        try withPreservedPanePositionKeys { _, _ in
            for (ref, mode) in [
                ("Genesis 1", .bible), ("Psalms 3", .bible), ("Psalms 1", .commentary),
            ] as [(String, ReadingMode)] {
                let byRow = try pictures(of: ref, mode, limit: TextDrawingBand.tallestWhole)
                let byCopy = try pictures(of: ref, mode, limit: 0)
                for (row, copy) in zip(byRow, byCopy) {
                    let row = greyPixels(of: row), copy = greyPixels(of: copy)
                    XCTAssertGreaterThan(row.count { $0 != row[0] }, row.count / 50,
                                         "\(ref) is not drawn.")
                    let different = zip(row, copy).count { abs(Int($0) - Int($1)) > 24 }
                    XCTAssertLessThan(different, row.count / 10_000, "\(ref)")
                }
            }
        }
    }

    /// How much of a part of a picture is not in its commonest brightness.
    private func inkShare(of image: UIImage, in area: CGRect) throws -> Double {
        let part = try XCTUnwrap(image.cgImage?.cropping(to: area.applying(
            CGAffineTransform(scaleX: image.scale, y: image.scale)
        ).integral))
        var counts = [Int](repeating: 0, count: 256)
        for value in greyPixels(of: part) { counts[Int(value)] += 1 }
        let background = counts.indices.max { counts[$0] < counts[$1] } ?? 0
        let ink = counts.indices.filter { abs($0 - background) > 60 }
            .reduce(0) { $0 + counts[$1] }
        return Double(ink) / Double(part.width * part.height)
    }

    private func greyPixels(of image: CGImage) -> [UInt8] {
        let width = image.width, height = image.height
        var grey = [UInt8](repeating: 0, count: width * height)
        let context = CGContext(
            data: &grey, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        )
        context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return grey
    }

    // MARK: Launch scroll restore

    /// Saves and restores the two `UserDefaults.standard` keys the reader pane
    /// persists. `ReaderPaneModel` reads `.standard` directly (it has no injectable
    /// defaults), so a test that writes them has to put them back.
    @MainActor
    private func withPreservedPanePositionKeys(
        _ body: (UserDefaults, String) throws -> Void
    ) rethrows {
        let standard = UserDefaults.standard
        let scrollKey = "bibleScrollPosition"
        let verseKey = Defaults.bibleVersePosition
        let previousScroll = standard.string(forKey: scrollKey)
        let previousVerse = standard.string(forKey: verseKey)
        defer {
            if let previousScroll {
                standard.set(previousScroll, forKey: scrollKey)
            } else {
                standard.removeObject(forKey: scrollKey)
            }
            if let previousVerse {
                standard.set(previousVerse, forKey: verseKey)
            } else {
                standard.removeObject(forKey: verseKey)
            }
        }
        try body(standard, scrollKey)
    }

    /// **An unlaid-out scroll view's zero is not a position, and persisting it
    /// destroys the saved scroll offset.**
    ///
    /// Replays the geometry sequence measured on device. `ChapterTextView`'s first
    /// `onScrollGeometryChange` publish is all zeros and arrives ~130 ms BEFORE the
    /// restore's deferred hop runs. Treating it as a scroll writes `"0"` over the
    /// key, so every later launch opens at the top of the chapter.
    ///
    /// Step 1 is red if the `isLaidOut` guard is removed; steps 2-4 pin the gate's
    /// three exits so it cannot suppress persistence for the rest of the session.
    @MainActor
    func testUnlaidOutGeometryDoesNotOverwriteThePersistedScrollOffset() {
        withPreservedPanePositionKeys { standard, scrollKey in
            standard.set("500", forKey: scrollKey)
            let pane = ReaderPaneModel(mode: .bible)
            pane.pendingRestore = .offset(500)
            pane.applyPendingWork()

            pane.scrollOffsetChanged(
                ReaderScrollSample(offset: 0, contentHeight: 0, containerHeight: 0),
                from: pane.scrollSurface
            )
            XCTAssertEqual(
                standard.string(forKey: scrollKey), "500",
                "A scroll view with no content has not reported a position; "
                    + "persisting its zero is what destroyed the saved offset."
            )

            pane.scrollOffsetChanged(
                ReaderScrollSample(offset: 0, contentHeight: 2138, containerHeight: 675),
                from: pane.scrollSurface
            )
            XCTAssertEqual(
                standard.string(forKey: scrollKey), "500",
                "Laid out, but the restore has not landed — every offset published "
                    + "between the request and the landing is where the view WAS."
            )

            pane.scrollOffsetChanged(
                ReaderScrollSample(offset: 500, contentHeight: 2138, containerHeight: 675),
                from: pane.scrollSurface
            )
            XCTAssertEqual(
                standard.string(forKey: scrollKey), "500",
                "Landed: the key already holds the target, so there is nothing to write."
            )

            pane.scrollOffsetChanged(
                ReaderScrollSample(offset: 700, contentHeight: 2138, containerHeight: 675),
                from: pane.scrollSurface
            )
            XCTAssertEqual(
                standard.string(forKey: scrollKey), "700",
                "The gate must OPEN once the restore has landed, or the reader stops "
                    + "saving the user's position for the rest of the session."
            )
        }
    }

    /// A restore the chapter can no longer honour must give up at the scroll view's
    /// maximum rather than suppressing persistence forever.
    ///
    /// The bigger-font / fewer-rows case: the offset was saved against a taller
    /// chapter. The reachable maximum in the persisted space is
    /// `contentSize.height - containerSize.height` exactly (measured: 1199 = 1874 -
    /// 675), so pinning there IS the position now.
    @MainActor
    func testUnreachableOffsetRestoreGivesUpAtTheScrollViewsMaximum() {
        withPreservedPanePositionKeys { standard, scrollKey in
            standard.set("100000", forKey: scrollKey)
            let pane = ReaderPaneModel(mode: .bible)
            pane.pendingRestore = .offset(100_000)
            pane.applyPendingWork()

            pane.scrollOffsetChanged(
                ReaderScrollSample(offset: 1463, contentHeight: 2138, containerHeight: 675),
                from: pane.scrollSurface
            )
            XCTAssertEqual(
                standard.string(forKey: scrollKey), "1463",
                "Pinned at contentHeight - containerHeight: the target is unreachable, "
                    + "so the truth is what should be persisted."
            )

            pane.scrollOffsetChanged(
                ReaderScrollSample(offset: 1200, contentHeight: 2138, containerHeight: 675),
                from: pane.scrollSurface
            )
            XCTAssertEqual(
                standard.string(forKey: scrollKey), "1200",
                "Having given up on the target, normal persistence must resume."
            )
        }
    }

    /// The offset an offset scroll hands to `ScrollPosition` comes out again once
    /// the scroll view is there, and is not handed to one that already is.
    ///
    /// SwiftUI applies an offset it still holds again whenever the content size
    /// changes, and as a raw content offset where `scrollTo(y:)` landed
    /// inset-relative. MEASURED (iOS 27.2): a launch restore of 1099 rests at
    /// content offset (-16, 983); left in the position, it became (0, 1099) when
    /// the app went to the background — one top inset further on and flush
    /// against the left screen edge — and that was saved, so every launch that
    /// was left walked the reader on by the inset. 3 launches in 3.
    ///
    /// What is pinned, in the order a launch meets them:
    ///
    ///  * the offset is in the position while the scroll is on its way, and out
    ///    of it as the landing is reported;
    ///  * the size hook's replay does not put it back. The bars settle after the
    ///    landing as well as before it, and a scroll view asked to go where it
    ///    is reports nothing, so nothing would take it out again;
    ///  * a size change the scroll view DID move through is still answered, and
    ///    an arrival reported during one — when the pane is not taking reports
    ///    for scrolls — still counts;
    ///  * an offset past the end of the chapter comes out where the pane gives
    ///    up on it;
    ///  * everything else is as it was: a finger releases the gate and leaves
    ///    the position to SwiftUI, a verse scroll's row is not disturbed by a
    ///    late report, and a page turn's new scroll view has reported nothing.
    @MainActor
    func testAnOffsetIsTakenOutOfTheScrollPositionOnceTheScrollViewIsThere() async {
        let standard = UserDefaults.standard
        let scrollKey = "bibleScrollPosition"
        let verseKey = Defaults.bibleVersePosition
        // By hand: `withPreservedPanePositionKeys` takes a synchronous closure.
        let previousScroll = standard.string(forKey: scrollKey)
        let previousVerse = standard.string(forKey: verseKey)
        defer {
            if let previousScroll {
                standard.set(previousScroll, forKey: scrollKey)
            } else {
                standard.removeObject(forKey: scrollKey)
            }
            if let previousVerse {
                standard.set(previousVerse, forKey: verseKey)
            } else {
                standard.removeObject(forKey: verseKey)
            }
        }
        let sample = { (y: CGFloat) in
            ReaderScrollSample(offset: y, contentHeight: 2999, containerHeight: 675)
        }
        // The hop a pane defers its scroll to.
        let hop = { for _ in 0..<10 { await Task.yield() } }

        // A launch: the scroll view is laid out at the top, then the restore.
        standard.set("1099", forKey: scrollKey)
        standard.set("14", forKey: verseKey)
        let pane = ReaderPaneModel(mode: .bible)
        let surface = pane.scrollSurface
        pane.pendingRestore = .offset(1099)
        pane.applyPendingWork()
        pane.scrollOffsetChanged(sample(0), from: surface)
        // Read on the turn the report was made on, and not carried over the hop.
        // This bundle is app-hosted: the host app's own reader is alive in the
        // same process, on the same position keys, and saves its place on
        // main-actor turns of its own. A hop yields to them, so a key read
        // across one may hold the HOST's position.
        XCTAssertEqual(standard.string(forKey: scrollKey), "1099",
                       "The top, where the scroll view was before the restore "
                           + "reached it, was saved over the offset being restored.")
        await hop()
        XCTAssertEqual(pane.scrollPosition.y, 1099,
                       "The restore was not handed to the scroll view.")
        // Written again for that reason, so that what is read once the restore
        // has landed is what the two reports after the hop did to it.
        standard.set("1099", forKey: scrollKey)
        pane.scrollOffsetChanged(sample(400), from: surface)
        XCTAssertEqual(pane.scrollPosition.y, 1099,
                       "The offset was taken out before the scroll view got there.")

        pane.scrollOffsetChanged(sample(1099), from: surface)
        XCTAssertNil(pane.scrollPosition.y,
                     "The restore has landed and its offset is still in the scroll "
                         + "position, where the next content-size change applies it "
                         + "again as a raw content offset.")
        XCTAssertTrue(pane.scrollPosition.isPositionedByUser)
        XCTAssertEqual(standard.string(forKey: scrollKey), "1099")

        // The bars settle: height only, and the scroll view has not moved.
        await sizeChange(pane, widthChanged: false)
        XCTAssertNil(pane.scrollPosition.y,
                     "The size hook put the offset back into a scroll view that "
                         + "was already there, which reports nothing to end it.")

        // A size change that moves the scroll view. What it publishes on the way
        // is not a scroll, but it is where the scroll view is.
        //
        // The key is written first and read before the hop, with no await from
        // the one to the other. The size change above yielded to the host app's
        // reader, which shares the key and saves its place on turns of its own,
        // and the hop below does again.
        standard.set("1099", forKey: scrollKey)
        pane.prepareForSizeChange()
        pane.scrollOffsetChanged(sample(700), from: surface)
        pane.restoreAfterSizeChange(widthChanged: false)
        XCTAssertEqual(standard.string(forKey: scrollKey), "1099",
                       "An offset published during a size change was saved.")
        await hop()
        XCTAssertEqual(pane.scrollPosition.y, 1099,
                       "The scroll view moved during a size change and was not "
                           + "sent back.")
        // The next step of the size change begins before that lands, so the
        // landing arrives while reports are not being taken for scrolls.
        pane.prepareForSizeChange()
        pane.scrollOffsetChanged(sample(1099), from: surface)
        XCTAssertNil(pane.scrollPosition.y,
                     "An arrival reported during a size change did not count.")
        pane.restoreAfterSizeChange(widthChanged: false)
        await hop()
        XCTAssertNil(pane.scrollPosition.y)

        // A saved offset past the end of the chapter: the scroll view pins at
        // its end, the pane gives up on the target, and so does the position.
        // No report before the hop this time, which is the other order a launch
        // runs in.
        standard.set("100000", forKey: scrollKey)
        let short = ReaderPaneModel(mode: .bible)
        short.pendingRestore = .offset(100_000)
        short.applyPendingWork()
        await hop()
        XCTAssertEqual(short.scrollPosition.y, 100_000)
        short.scrollOffsetChanged(sample(2324), from: short.scrollSurface)
        XCTAssertNil(short.scrollPosition.y,
                     "The scroll view is as near as it can get, and the offset "
                         + "it cannot reach is still in the scroll position.")
        XCTAssertEqual(standard.string(forKey: scrollKey), "2324")
        await sizeChange(short, widthChanged: false)
        XCTAssertNil(short.scrollPosition.y)

        // A finger on the reader before the restore lands. The gate opens, as it
        // did; the position is SwiftUI's to change, which it does as the user
        // scrolls.
        standard.set("1099", forKey: scrollKey)
        let touched = ReaderPaneModel(mode: .bible)
        touched.pendingRestore = .offset(1099)
        touched.applyPendingWork()
        touched.scrollOffsetChanged(sample(0), from: touched.scrollSurface)
        await hop()
        touched.userBeganScrolling()
        XCTAssertEqual(touched.scrollPosition.y, 1099)
        touched.scrollOffsetChanged(sample(300), from: touched.scrollSurface)
        XCTAssertEqual(standard.string(forKey: scrollKey), "300")

        // A verse scroll after an offset one replaces it, and a report that
        // matches the old offset leaves the row alone. No verse is saved: with
        // one, a Bible with a row per verse is restored by verse.
        standard.removeObject(forKey: verseKey)
        let rows = ReaderPaneModel(mode: .bible)
        rows.versePerLine = true
        rows.document = ChapterDocument(verses: (1...31).map { ChapterVerse(number: $0) })
        rows.pendingRestore = .offset(1099)
        rows.applyPendingWork()
        rows.scrollOffsetChanged(sample(0), from: rows.scrollSurface)
        await hop()
        rows.scrollToVerse(5)
        await hop()
        XCTAssertNil(rows.scrollPosition.y)
        XCTAssertEqual(targetRow(of: rows), 5)
        rows.scrollOffsetChanged(sample(1099), from: rows.scrollSurface)
        XCTAssertEqual(targetRow(of: rows), 5,
                       "A report at the old offset took the verse scroll's row "
                           + "out of the scroll position.")
        XCTAssertFalse(rows.scrollPosition.isPositionedByUser)

        // A page turn starts a new scroll view, and what the old one last
        // reported says nothing about it: an offset the old one was at is still
        // handed over.
        let paged = ReaderPaneModel(mode: .bible)
        paged.scrollOffsetChanged(sample(1099), from: paged.scrollSurface)
        paged.pendingRestore = .chapterStart
        paged.applyPendingWork()
        XCTAssertEqual(paged.scrollPosition, ScrollPosition(idType: Int.self))
        paged.pendingRestore = .offset(1099)
        paged.applyPendingWork()
        await hop()
        XCTAssertEqual(paged.scrollPosition.y, 1099,
                       "A new scroll view was taken to be where the one it "
                           + "replaced had been.")
    }

    /// A bookmark change redraws the chapter where it stands, and asks nothing
    /// of a scroll view that is already there.
    ///
    /// The redraw is an offset restore to the pane's own saved offset. It was
    /// handed to the scroll view all the same, and an offset the scroll view is
    /// already at is never reported as reached, so it stayed in the scroll
    /// position. MEASURED (iOS 27.2): add a bookmark at Genesis 1:16 and leave
    /// the app — the reader came back 116 pt further on, at verse 18, with the
    /// text flush against the left screen edge. With nothing asked, the redraw
    /// holds its place (verse 16 at the same 130.5 pt before the bookmark, after
    /// it, and after leaving the app).
    ///
    /// The last step is why the pane notes which chapter it rendered. An offset
    /// for ANOTHER chapter is not where the scroll view is, whatever it last
    /// reported: that report was about the chapter it had.
    @MainActor
    func testABookmarkRedisplayAsksNothingOfAScrollViewAlreadyThere() async {
        let standard = UserDefaults.standard
        let vplKey = standard.psModuleKey(Defaults.vplPreference, BundledModules.bible)
        let keys = [Defaults.lastRef, Defaults.bibleVersePosition,
                    Defaults.commentaryVersePosition,
                    "bibleScrollPosition", "commentaryScrollPosition", vplKey]
        // By hand: `withPreservedReadingKeys` takes a synchronous closure.
        let saved = keys.map { standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value {
                    standard.set(value, forKey: key)
                } else {
                    standard.removeObject(forKey: key)
                }
            }
        }
        standard.set(true, forKey: vplKey)
        standard.set("Genesis 1", forKey: Defaults.lastRef)
        standard.set("1", forKey: Defaults.bibleVersePosition)
        standard.set("1", forKey: Defaults.commentaryVersePosition)
        let sample = { (y: CGFloat) in
            ReaderScrollSample(offset: y, contentHeight: 4198, containerHeight: 675)
        }

        // Reading Genesis 1 at verse 20, having scrolled there.
        let workspace = ReadingWorkspaceModel()
        workspace.displayChapter("Genesis 1", polling: .bible, restore: .verse)
        let bible = workspace.bible
        for _ in 0..<10 { await Task.yield() }
        bible.scrollOffsetChanged(sample(2700.6), from: bible.scrollSurface)
        bible.topmostVerseChanged(20, from: bible.scrollSurface)
        XCTAssertEqual(standard.string(forKey: "bibleScrollPosition"), "2700")

        // Add Bookmark, Save. The key is read on the turn of the redisplay, ahead
        // of its hop. This bundle is app-hosted: the host app's own reader is
        // alive in the same process, on the same position keys, and saves its
        // place on main-actor turns of its own, which the hop yields to.
        workspace.redisplayAfterBookmarksChange()
        XCTAssertEqual(standard.string(forKey: "bibleScrollPosition"), "2700")
        for _ in 0..<10 { await Task.yield() }
        XCTAssertNil(bible.scrollPosition.y,
                     "A bookmark change handed the scroll view the offset it was "
                         + "already at, where nothing takes it out again.")

        // The same offset in the next chapter is somewhere the scroll view has
        // not been.
        //
        // The offset is written here, and not left as the pane saved it before
        // the hop, because the load below reads it from the key, and the host's
        // reader may have saved its own place there since.
        standard.set("Genesis 2", forKey: Defaults.lastRef)
        standard.set("2700", forKey: "bibleScrollPosition")
        workspace.displayChapter("Genesis 2", polling: .bible, restore: .scroll)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(bible.scrollPosition.y, 2700,
                       "An offset restore into another chapter was dropped on the "
                           + "strength of a report about the chapter before it.")
    }

    /// Picking the top of the chapter already open persists it.
    ///
    /// A verse scroll resets what the pane believes — offset 0, that verse — and
    /// leaves the saving to the view's report of where it landed. The chapter's
    /// first row lands on exactly those values, so neither report reads as a
    /// change, and the keys kept the position the reader had just LEFT: a display
    /// toggle, a bookmark or a relaunch went back there.
    ///
    /// Jude, because verse 1 is its first row whatever the host's Headings
    /// setting. With Headings off (the default) that is true of every chapter: a
    /// Bible intro with nothing to show gets no row. With Headings on, 1,184 of
    /// the KJV's 1,189 chapters open with an intro row that is only its heading
    /// (`CHAPTER n.`) above verse 1; the five without one are the one-chapter
    /// books. That title is then the first row and where verse 1 lands, saved
    /// the same way (`testALandingOnVerseOneLandsOnTheTitleRowAboveIt`). With
    /// Verse Per Line off the first PARAGRAPH is the first row in every chapter.
    @MainActor
    func testPickingTheTopOfTheOpenChapterPersistsIt() {
        withPreservedReadingKeys { standard in
            standard.set("Jude 1", forKey: Defaults.lastRef)
            standard.set("1", forKey: Defaults.bibleVersePosition)
            let workspace = ReadingWorkspaceModel()
            workspace.displayChapter("Jude 1", polling: .bible, restore: .verse)
            let pane = workspace.bible
            XCTAssertEqual(pane.document.verses.first?.number, 1,
                           "Jude no longer opens on verse 1; this needs another chapter.")

            // Reading at verse 20...
            let surface = pane.scrollSurface
            pane.scrollOffsetChanged(
                ReaderScrollSample(offset: 1500, contentHeight: 3000, containerHeight: 675),
                from: surface
            )
            pane.topmostVerseChanged(20, from: surface)
            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "20")
            XCTAssertEqual(standard.string(forKey: "bibleScrollPosition"), "1500")

            // ...the reader picks Jude 1:1, and the view reports the landing.
            workspace.selectReference(bookName: "Jude", chapter: 1, verse: 1)
            pane.scrollOffsetChanged(
                ReaderScrollSample(offset: 0, contentHeight: 3000, containerHeight: 675),
                from: surface
            )
            pane.topmostVerseChanged(1, from: surface)

            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "1",
                           "A display toggle would jump back to the verse being left.")
            XCTAssertEqual(standard.string(forKey: "bibleScrollPosition"), "0",
                           "A bookmark or a relaunch would restore the offset being left.")
        }
    }

    /// A landing on verse 1 lands on the chapter's title when the title is the
    /// row above it.
    ///
    /// With Headings on, a KJV chapter opens with a row that is only its title
    /// (`CHAPTER 1.`, row 0) and verse 1 is the row under it. A scroll to verse 1
    /// went to verse 1's own row and left the title above the reading area,
    /// behind the navigation bar: after the reference picker, after a display
    /// toggle (Headings itself, turned on at the top of a chapter, changed
    /// nothing on screen), after a link or a search result opened at verse 1,
    /// and at every launch at the top of a chapter, where the size hook
    /// re-issues the row of the verse the pane believes. Only a page turn showed
    /// it. In flowing prose the title heads verse 1's paragraph and was shown —
    /// except in the 117 psalms whose own title starts a new paragraph at verse
    /// 1, which leaves `PSALM n.` a row by itself.
    ///
    /// The row is the title OF the verse under it, so that is where verse 1
    /// starts. Landing there is landing at offset 0, which the view reports as
    /// no change, so it is saved on the spot like any landing on the first row.
    ///
    /// Only a row with no text of its own. A commentary's row 0 is the chapter
    /// summary, a record in its own right, and verse 1 has a record of its own
    /// under it: "Show in Commentary" on verse 1 opens on that one. And only
    /// verse 1: every other verse lands where it did.
    @MainActor
    func testALandingOnVerseOneLandsOnTheTitleRowAboveIt() async {
        let standard = UserDefaults.standard
        let scrollKey = "bibleScrollPosition"
        let verseKey = Defaults.bibleVersePosition
        let headingsKey = standard.psModuleKey(
            Defaults.headingsPreference, BundledModules.bible
        )
        let vplKey = standard.psModuleKey(Defaults.vplPreference, BundledModules.bible)
        let keys = [Defaults.lastRef, verseKey, Defaults.commentaryVersePosition,
                    scrollKey, "commentaryScrollPosition", headingsKey, vplKey]
        // By hand: `withPreservedReadingKeys` takes a synchronous closure.
        let saved = keys.map { standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value {
                    standard.set(value, forKey: key)
                } else {
                    standard.removeObject(forKey: key)
                }
            }
        }
        let sample = { (y: CGFloat) in
            ReaderScrollSample(offset: y, contentHeight: 4198, containerHeight: 675)
        }

        let text = [InlineRun(text: "In the beginning")]
        var verses = (1...31).map { ChapterVerse(number: $0, runs: text) }
        verses[5].startsParagraph = true
        let title = ChapterVerse(number: 0, headings: [
            ChapterHeading(runs: [InlineRun(text: "CHAPTER 1.")], isCanonical: false),
        ])
        // Headings off: no row above verse 1.
        let untitled = ChapterDocument(verses: verses)
        // Headings on: the title's row, then verse 1. Flowing, the title heads
        // the paragraph verse 1 is in (verses 1-5, then 6-31).
        let titled = ChapterDocument(verses: [title] + verses)
        // A psalm with a title of its own on verse 1, which starts a paragraph
        // there: flowing, `PSALM n.` is a row by itself.
        var psalmVerses = verses
        psalmVerses[0].headings = [
            ChapterHeading(runs: [InlineRun(text: "A Psalm of David.")], isCanonical: true),
        ]
        let psalm = ChapterDocument(verses: [title] + psalmVerses)
        XCTAssertEqual(psalm.paragraphs.map(\.id), [0, 1, 6])
        // A commentary: the chapter summary, then a record where each range of
        // verses begins.
        let commentary = ChapterDocument(verses: [
            ChapterVerse(number: 0, runs: [InlineRun(text: "The chapter, in outline.")]),
            ChapterVerse(number: 1, runs: text),
            ChapterVerse(number: 3, runs: text),
        ])

        // Where a scroll to a verse lands, on a pane that has just been given
        // the chapter.
        let cases: [(document: ChapterDocument, name: String, mode: ReadingMode,
                     versePerLine: Bool, verse: Int, row: Int)] = [
            (titled, "a title, a row per verse", .bible, true, 1, 0),
            (titled, "a title, a row per verse", .bible, true, 2, 2),
            (titled, "a title, a row per verse", .bible, true, 31, 31),
            (untitled, "no title, a row per verse", .bible, true, 1, 1),
            (untitled, "no title, a row per verse", .bible, true, 2, 2),
            (titled, "a title, flowing", .bible, false, 1, 0),
            (titled, "a title, flowing", .bible, false, 7, 6),
            (psalm, "a psalm, flowing", .bible, false, 1, 0),
            (psalm, "a psalm, flowing", .bible, false, 2, 1),
            (psalm, "a psalm, flowing", .bible, false, 7, 6),
            (psalm, "a psalm, a row per verse", .bible, true, 1, 0),
            (untitled, "no title, flowing", .bible, false, 1, 1),
            (untitled, "no title, flowing", .bible, false, 7, 6),
            (commentary, "a commentary", .commentary, true, 1, 1),
            (commentary, "a commentary", .commentary, true, 2, 1),
            (commentary, "a commentary", .commentary, true, 3, 3),
        ]
        for testCase in cases {
            let pane = ReaderPaneModel(mode: testCase.mode)
            pane.versePerLine = testCase.versePerLine
            pane.document = testCase.document
            pane.pendingRestore = .verse(testCase.verse)
            pane.applyPendingWork()
            for _ in 0..<10 { await Task.yield() }
            XCTAssertEqual(
                targetRow(of: pane), testCase.row,
                "With \(testCase.name), a scroll to verse \(testCase.verse) went "
                    + "to the wrong row."
            )
        }

        // The landing is offset 0 under verse 1, and what the view reports from
        // there — offset 0, and row 0, which is verse 1 to the pane — changes
        // nothing. So it is saved when it is asked for.
        let reader = ReaderPaneModel(mode: .bible)
        reader.versePerLine = true
        reader.document = titled
        reader.scrollOffsetChanged(sample(1500), from: reader.scrollSurface)
        reader.topmostVerseChanged(20, from: reader.scrollSurface)
        XCTAssertEqual(standard.string(forKey: verseKey), "20")
        XCTAssertEqual(standard.string(forKey: scrollKey), "1500")
        reader.scrollToVerse(1)
        reader.scrollOffsetChanged(sample(0), from: reader.scrollSurface)
        reader.topmostVerseChanged(0, from: reader.scrollSurface)
        XCTAssertEqual(standard.string(forKey: verseKey), "1",
                       "A display toggle would jump back to the verse being left.")
        XCTAssertEqual(standard.string(forKey: scrollKey), "0",
                       "A bookmark or a relaunch would restore the offset being left.")

        // At the top of a chapter the size hook re-issues the row of the verse
        // the pane believes, by id: the bars settling at launch (height alone)
        // and a rotation.
        for widthChanged in [false, true] {
            let resting = ReaderPaneModel(mode: .bible)
            resting.versePerLine = true
            resting.document = titled
            await sizeChange(resting, widthChanged: widthChanged)
            XCTAssertEqual(
                targetRow(of: resting), 0,
                "A size change at the top of the chapter (width changed: "
                    + "\(widthChanged)) scrolled the title off."
            )
            // Any other verse is re-anchored on its own row, as it was.
            resting.topmostVerseChanged(20, from: resting.scrollSurface)
            await sizeChange(resting, widthChanged: true)
            XCTAssertEqual(targetRow(of: resting), 20)
        }
        let flowing = ReaderPaneModel(mode: .bible)
        flowing.versePerLine = false
        flowing.document = psalm
        await sizeChange(flowing, widthChanged: false)
        XCTAssertEqual(targetRow(of: flowing), 0,
                       "Launch's size changes scrolled a psalm's number off.")

        // The store's own chapters, through the workspace: arriving at verse 1
        // (the picker from another chapter, a display toggle, a link), and then
        // the picker's own path for a verse of the chapter already open.
        standard.set(true, forKey: headingsKey)
        let chapters: [(book: String, chapter: Int, versePerLine: Bool)] = [
            ("Genesis", 1, true), ("Psalms", 3, true), ("Psalms", 3, false),
        ]
        for chapter in chapters {
            let ref = "\(chapter.book) \(chapter.chapter)"
            let layout = chapter.versePerLine ? "a row per verse" : "flowing"
            standard.set(chapter.versePerLine, forKey: vplKey)
            standard.set(ref, forKey: Defaults.lastRef)
            standard.set("1", forKey: verseKey)
            let workspace = ReadingWorkspaceModel()
            workspace.displayChapter(ref, polling: .bible, restore: .verse)
            let bible = workspace.bible
            XCTAssertEqual(bible.document.verses.first?.isIntro, true,
                           "\(ref) has no title row with Headings on.")
            for _ in 0..<10 { await Task.yield() }
            XCTAssertEqual(targetRow(of: bible), 0,
                           "\(ref), \(layout): arriving at verse 1 left the title "
                               + "above the reading area.")

            bible.scrollOffsetChanged(sample(700), from: bible.scrollSurface)
            bible.topmostVerseChanged(5, from: bible.scrollSurface)
            XCTAssertEqual(standard.string(forKey: scrollKey), "700")
            workspace.selectReference(
                bookName: chapter.book, chapter: chapter.chapter, verse: 1
            )
            XCTAssertEqual(standard.string(forKey: scrollKey), "0",
                           "\(ref), \(layout): picking verse 1 of the open chapter "
                               + "did not save the top of it.")
            for _ in 0..<10 { await Task.yield() }
            XCTAssertEqual(targetRow(of: bible), 0,
                           "\(ref), \(layout): picking verse 1 of the open chapter "
                               + "left the title above the reading area.")
        }
    }

    /// An offset restore names no verse, so a scroll persisted after it lands
    /// keeps the verse the keys already pair with that offset.
    ///
    /// A pane that has shown nothing believes it is at verse 1, and in flowing text
    /// and the commentary a launch restores an offset. The first offset saved once it had landed —
    /// the rows settling a few points is enough — wrote that 1 over the saved
    /// verse and retitled to `…:1`, with the reader correctly mid-chapter, until
    /// a different row reached the top. A display toggle or a font change in
    /// that window (a `.verse` restore) jumped to verse 1.
    ///
    /// The first assertion is why the saved verse is carried BESIDE what the
    /// pane believes and not written into it: the row at the top before the
    /// scroll lands reports verse 1, and is dropped only because the pane
    /// already believes that.
    @MainActor
    func testAnOffsetRestoreKeepsTheSavedVerseUntilTheViewReportsOne() {
        withPreservedPanePositionKeys { standard, scrollKey in
            let sample = { (y: CGFloat) in
                ReaderScrollSample(offset: y, contentHeight: 5000, containerHeight: 675)
            }
            standard.set("1500", forKey: scrollKey)
            standard.set("16", forKey: Defaults.bibleVersePosition)
            let pane = ReaderPaneModel(mode: .bible)
            pane.pendingRestore = .offset(1500)
            pane.applyPendingWork()
            let surface = pane.scrollSurface

            pane.topmostVerseChanged(1, from: surface)
            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "16",
                           "The row at the top before the restore landed was "
                               + "persisted as the reader's verse.")

            // Landed, and then the rows settle four points.
            pane.scrollOffsetChanged(sample(1500), from: surface)
            pane.scrollOffsetChanged(sample(1504), from: surface)
            XCTAssertEqual(standard.string(forKey: scrollKey), "1504")
            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "16",
                           "A scroll after the restore landed overwrote the saved "
                               + "verse with the one a new pane starts on.")

            // The view's own report takes over from there.
            pane.topmostVerseChanged(17, from: surface)
            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "17")
            pane.scrollOffsetChanged(sample(1600), from: surface)
            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "17",
                           "The saved verse came back after the view had reported one.")

            // A report that CONFIRMS what the pane believes is the view's report
            // too, once the restore has landed, though it persists nothing.
            // Quit with verse 2 just at the top; the landing's own report is
            // dropped (launch's size changes); the reader nudges back a point
            // and row 1 reports — the verse a new pane already believes.
            standard.set("64", forKey: scrollKey)
            standard.set("2", forKey: Defaults.bibleVersePosition)
            let nudged = ReaderPaneModel(mode: .bible)
            nudged.pendingRestore = .offset(64)
            nudged.applyPendingWork()
            nudged.scrollOffsetChanged(sample(64), from: nudged.scrollSurface)
            nudged.topmostVerseChanged(1, from: nudged.scrollSurface)
            nudged.scrollOffsetChanged(sample(60), from: nudged.scrollSurface)
            XCTAssertEqual(standard.string(forKey: scrollKey), "60")
            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "1",
                           "The saved verse was written over the one the view "
                               + "had just reported.")
        }
    }

    /// `ReaderScreen`'s size hook — the two calls, back to back — and then the
    /// hop the pane defers its scroll to.
    ///
    /// **A position key is not carried across this, or across any other
    /// `await` in these tests.** The bundle is app-hosted, so the host app's own
    /// reader is alive in the same process, on the same `UserDefaults.standard`
    /// position keys, and it saves its place on main-actor turns of its own: its
    /// launch restore settling, or a re-render that a notification posted by a
    /// test provoked. Every yield is a turn it may take. So a test writes a key
    /// it is about to read, or about to let a pane read, on the same turn as
    /// the read. A synchronous test cannot be interleaved this way.
    @MainActor
    private func sizeChange(_ pane: ReaderPaneModel, widthChanged: Bool) async {
        pane.prepareForSizeChange()
        pane.restoreAfterSizeChange(widthChanged: widthChanged)
        for _ in 0..<10 { await Task.yield() }
    }

    /// What `pane`'s scroll position was last told, as a row: the row's id after
    /// a `scrollTo(id:)`, nil after a `scrollTo(y:)`. `ScrollPosition` is a value,
    /// so this needs no scroll view.
    @MainActor
    private func targetRow(of pane: ReaderPaneModel) -> Int? {
        pane.scrollPosition.viewID(type: Int.self)
    }

    /// A rotation re-anchors on the verse being read. It does not replay the
    /// offset the old width was scrolled to.
    ///
    /// A width change re-wraps every row, so a pixel offset names different text.
    /// Genesis 1 with Verse Per Line on is 4198 pt tall in portrait and verse 20
    /// sits near 2700; in landscape the rows are about half as tall and 2700 is
    /// past the end of the chapter. The reader was pinned there, that was saved
    /// as the position, and rotating back replayed IT into the portrait layout.
    ///
    /// The offset is still what is replayed wherever it names the same text or
    /// there is no verse to go by. Each of those is pinned here too, because the
    /// change is wrong if it reaches any of them:
    ///
    ///  * a HEIGHT-only change — the bars settling at launch, the keyboard —
    ///    which re-wraps nothing, and where the verse would snap a row scrolled
    ///    part-way to its top;
    ///  * the flowing layout, whose row is a paragraph and not the verse;
    ///  * a verse nobody has measured: after an offset restore the pane goes on
    ///    believing what it did before — verse 1, at every launch — until the
    ///    view reports the row at the top;
    ///  * a pane that owes a render, which is holding a chapter the reader has
    ///    left, under position keys already settled for the next one.
    ///
    /// This is the model's half. Where a scroll view lands after a real rotation
    /// is a simulator check.
    @MainActor
    func testAWidthChangeReanchorsOnTheTopmostVerseInsteadOfReplayingPixels() async {
        let standard = UserDefaults.standard
        let scrollKey = "bibleScrollPosition"
        let verseKey = Defaults.bibleVersePosition
        // By hand: `withPreservedPanePositionKeys` takes a synchronous closure.
        let previousScroll = standard.string(forKey: scrollKey)
        let previousVerse = standard.string(forKey: verseKey)
        defer {
            if let previousScroll {
                standard.set(previousScroll, forKey: scrollKey)
            } else {
                standard.removeObject(forKey: scrollKey)
            }
            if let previousVerse {
                standard.set(previousVerse, forKey: verseKey)
            } else {
                standard.removeObject(forKey: verseKey)
            }
        }
        let chapter = ChapterDocument(verses: (1...31).map { ChapterVerse(number: $0) })
        let portrait = { (y: CGFloat) in
            ReaderScrollSample(offset: y, contentHeight: 4198, containerHeight: 675)
        }
        let landscape = { (y: CGFloat) in
            ReaderScrollSample(offset: y, contentHeight: 2400, containerHeight: 340)
        }

        // Reading at verse 20 in portrait, having scrolled there.
        let pane = ReaderPaneModel(mode: .bible)
        pane.versePerLine = true
        pane.document = chapter
        let surface = pane.scrollSurface
        pane.scrollOffsetChanged(portrait(2700), from: surface)
        pane.topmostVerseChanged(20, from: surface)

        await sizeChange(pane, widthChanged: true)
        XCTAssertEqual(targetRow(of: pane), 20,
                       "Rotating replayed portrait's offset into the landscape "
                           + "layout, where it is past the end of the chapter.")

        // A rotation's size arrives in steps, as the launch's does: the bars
        // settle after the width has changed. Everything published in between is
        // suppressed, so the only offset the pane holds is still portrait's.
        await sizeChange(pane, widthChanged: false)
        XCTAssertEqual(targetRow(of: pane), 20,
                       "The bars settling after the rotation replayed portrait's "
                           + "offset.")

        // Where it lands is the position now, under the same verse.
        pane.scrollOffsetChanged(landscape(1310), from: surface)
        XCTAssertEqual(standard.string(forKey: scrollKey), "1310")
        XCTAssertEqual(standard.string(forKey: verseKey), "20")

        // Height alone, at this width: the offset still names the same text. A
        // scroll view the change has moved is sent back to it, not to the verse.
        pane.prepareForSizeChange()
        pane.scrollOffsetChanged(landscape(1250), from: surface)
        pane.restoreAfterSizeChange(widthChanged: false)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertNil(targetRow(of: pane),
                     "A height change re-wraps nothing, and re-anchoring on the "
                         + "verse snaps a row scrolled part-way to its top.")
        XCTAssertEqual(pane.scrollPosition.y, 1310)
        pane.scrollOffsetChanged(landscape(1310), from: surface)
        // One it has not moved is asked for nothing, the verse included. An
        // offset handed to a scroll view that is already there stays in the
        // scroll position — see
        // `testAnOffsetIsTakenOutOfTheScrollPositionOnceTheScrollViewIsThere`.
        await sizeChange(pane, widthChanged: false)
        XCTAssertNil(targetRow(of: pane),
                     "A height change that moved nothing re-anchored on the verse.")
        XCTAssertNil(pane.scrollPosition.y)

        // And back to portrait.
        await sizeChange(pane, widthChanged: true)
        XCTAssertEqual(targetRow(of: pane), 20,
                       "Rotating back replayed landscape's offset into the "
                           + "portrait layout.")

        // The flowing layout. Its row is the paragraph — one, here, whose id is
        // verse 1 — so the verse is not something it can be scrolled to.
        let prose = ReaderPaneModel(mode: .bible)
        prose.versePerLine = false
        prose.document = chapter
        prose.scrollOffsetChanged(portrait(2700), from: prose.scrollSurface)
        prose.topmostVerseChanged(20, from: prose.scrollSurface)
        await sizeChange(prose, widthChanged: true)
        XCTAssertNil(targetRow(of: prose),
                     "The flowing layout jumped to the first verse of the "
                         + "paragraph being read.")

        // An offset restore names no verse. The row at the top BEFORE it lands
        // reports itself, and that is no measurement: it is where the view was.
        //
        // The commentary, for this and the next: a Bible with a row per verse is
        // restored by verse.
        let commentaryKeys = ["commentaryScrollPosition", Defaults.commentaryVersePosition]
        let previousCommentary = commentaryKeys.map { standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(commentaryKeys, previousCommentary) {
                if let value {
                    standard.set(value, forKey: key)
                } else {
                    standard.removeObject(forKey: key)
                }
            }
        }
        standard.set("600", forKey: "commentaryScrollPosition")
        standard.set("9", forKey: Defaults.commentaryVersePosition)
        let restored = ReaderPaneModel(mode: .commentary)
        restored.versePerLine = true
        restored.document = chapter
        restored.pendingRestore = .offset(600)
        restored.applyPendingWork()
        restored.topmostVerseChanged(1, from: restored.scrollSurface)
        restored.scrollOffsetChanged(portrait(600), from: restored.scrollSurface)
        await sizeChange(restored, widthChanged: true)
        XCTAssertEqual(targetRow(of: restored), 9,
                       "A reader restored mid-chapter was dragged to verse 1, the "
                           + "verse a pane that has shown nothing believes it is on.")

        // Once the view has said which row is at the top, that is the verse. (A
        // finger first: a restore that comes to rest in another row than the one
        // saved goes back to it.)
        restored.userBeganScrolling()
        restored.topmostVerseChanged(10, from: restored.scrollSurface)
        await sizeChange(restored, widthChanged: true)
        XCTAssertEqual(targetRow(of: restored), 10)

        // The row the restore lands ON may report before the landing itself is
        // published. It is told from the row that was at the top by changing
        // what the pane believes. The restore still wins until it has landed —
        // launch's own size changes arrive in that window.
        standard.set("600", forKey: "commentaryScrollPosition")
        standard.set("9", forKey: Defaults.commentaryVersePosition)
        let early = ReaderPaneModel(mode: .commentary)
        early.versePerLine = true
        early.document = chapter
        early.pendingRestore = .offset(600)
        early.applyPendingWork()
        early.topmostVerseChanged(1, from: early.scrollSurface)
        early.topmostVerseChanged(9, from: early.scrollSurface)
        await sizeChange(early, widthChanged: true)
        XCTAssertNil(targetRow(of: early),
                     "A width change re-anchored over an offset restore that had "
                         + "not landed.")
        early.scrollOffsetChanged(portrait(600), from: early.scrollSurface)
        await sizeChange(early, widthChanged: true)
        XCTAssertEqual(targetRow(of: early), 9,
                       "The verse the restore landed on was not taken for a "
                           + "measurement because it was reported before the landing.")

        // A pane that owes a render: it has been paged past while hidden.
        let owing = ReaderPaneModel(mode: .bible)
        owing.versePerLine = true
        owing.document = chapter
        owing.scrollOffsetChanged(portrait(2700), from: owing.scrollSurface)
        owing.topmostVerseChanged(20, from: owing.scrollSurface)
        owing.deferRender(of: "Genesis 2", restore: .chapterStart)
        // The keys are the next chapter's from here.
        XCTAssertEqual(standard.string(forKey: scrollKey), "0")
        XCTAssertEqual(standard.string(forKey: verseKey), "1")
        await sizeChange(owing, widthChanged: true)
        XCTAssertNil(targetRow(of: owing))
        // And are written again, now that the size change's hop is over, so that
        // what is read below is what the landing did to them. This bundle is
        // app-hosted: the host app's own reader is alive in the same process, on
        // the same position keys, and saves its place on main-actor turns of its
        // own, which the hop yields to. MEASURED: 1 run of this class in 5 read
        // "1144" / "9" below — the host reader's place — after a landing that
        // had written nothing.
        standard.set("0", forKey: scrollKey)
        standard.set("1", forKey: verseKey)
        owing.scrollOffsetChanged(portrait(2700), from: owing.scrollSurface)
        XCTAssertEqual(standard.string(forKey: scrollKey), "0",
                       "Re-anchoring the chapter being left moved its scroll view, "
                           + "and the landing was saved over the top of the next one.")
        XCTAssertEqual(standard.string(forKey: verseKey), "1")

        // Nor does it follow its scroll view when that moves by itself, over rows
        // laid out again: with a verse landing open or without, and with the
        // original words, whose landing asks for its row at every new height.
        for (landing, showsWords) in [(false, false), (true, false), (true, true)] {
            let owing = ReaderPaneModel(mode: .bible)
            owing.versePerLine = true
            owing.document = chapter
            if showsWords { owing.interlinear = InterlinearChapter(script: .hebrew, words: [:]) }
            if landing {
                owing.pendingRestore = .verse(20)
                owing.applyPendingWork()
                for _ in 0..<10 { await Task.yield() }
            }
            owing.scrollOffsetChanged(portrait(2700), from: owing.scrollSurface)
            owing.topmostVerseChanged(20, from: owing.scrollSurface)
            for _ in 0..<10 { await Task.yield() }
            owing.deferRender(of: "Genesis 2", restore: .chapterStart)
            let position = owing.scrollPosition
            owing.scrollOffsetChanged(
                ReaderScrollSample(offset: 3400, contentHeight: 5200, containerHeight: 675),
                from: owing.scrollSurface
            )
            owing.topmostVerseChanged(23, from: owing.scrollSurface)
            XCTAssertEqual(standard.string(forKey: scrollKey), "0")
            XCTAssertEqual(standard.string(forKey: verseKey), "1",
                           "The chapter being left saved its verse over the next one's.")
            for _ in 0..<10 { await Task.yield() }
            XCTAssertEqual(owing.scrollPosition, position,
                           "A verse of the chapter being left was asked for again.")
        }
    }

    /// A bookmark change draws the chapter again where it stands, and the verse
    /// the view measured there is still the verse a rotation returns to.
    ///
    /// The redraw arrives as an offset restore to the pane's own saved offset,
    /// which is `"%d"` of the offset the scroll view is at. Nothing moves: the
    /// row at the top stays there and reports nothing (a row reports when it
    /// BECOMES the topmost one), and a scroll view already at the offset
    /// publishes no landing. Taken for a restore, the redraw left the verse
    /// unmeasured and the restore in flight until the reader next put a finger
    /// down, and a rotation in between replayed portrait's offset into the
    /// landscape layout — add a bookmark at Genesis 1:20, turn the phone, and
    /// the reader was pinned past the end of the chapter.
    ///
    /// Both panes: a bookmark edited in the Library redraws the commentary when
    /// that is the pane showing.
    ///
    /// An offset the scroll view is NOT at is still a restore. Where it lands,
    /// no row has reported from.
    @MainActor
    func testABookmarkChangeKeepsTheMeasuredVerseForTheNextRotation() async {
        let standard = UserDefaults.standard
        let vplKey = standard.psModuleKey(Defaults.vplPreference, BundledModules.bible)
        let keys = [Defaults.lastRef, Defaults.bibleVersePosition,
                    Defaults.commentaryVersePosition,
                    "bibleScrollPosition", "commentaryScrollPosition", vplKey]
        // By hand: `withPreservedReadingKeys` takes a synchronous closure.
        let saved = keys.map { standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value {
                    standard.set(value, forKey: key)
                } else {
                    standard.removeObject(forKey: key)
                }
            }
        }
        standard.set(true, forKey: vplKey)
        standard.set("Genesis 1", forKey: Defaults.lastRef)
        standard.set("1", forKey: Defaults.bibleVersePosition)
        standard.set("1", forKey: Defaults.commentaryVersePosition)
        let sample = { (y: CGFloat) in
            ReaderScrollSample(offset: y, contentHeight: 4198, containerHeight: 675)
        }

        // Reading Genesis 1 at verse 20, having scrolled there.
        let workspace = ReadingWorkspaceModel()
        workspace.displayChapter("Genesis 1", polling: .bible, restore: .verse)
        let bible = workspace.bible
        bible.scrollOffsetChanged(sample(2700.6), from: bible.scrollSurface)
        bible.topmostVerseChanged(20, from: bible.scrollSurface)
        XCTAssertEqual(standard.string(forKey: "bibleScrollPosition"), "2700")

        // Add Bookmark, Save. The scroll view is where the key says: it
        // publishes nothing, and no row reports.
        workspace.redisplayAfterBookmarksChange()
        // The redraw's own hop first; the rotation comes after it.
        for _ in 0..<10 { await Task.yield() }
        await sizeChange(bible, widthChanged: true)
        XCTAssertEqual(targetRow(of: bible), 20,
                       "A bookmark added at verse 20 cost the pane its verse, and "
                           + "the rotation after it replayed portrait's offset.")

        // The commentary, read down to its third record, and a bookmark edited
        // in the Library while it shows.
        workspace.mode = .commentary
        let commentary = workspace.commentary
        XCTAssertGreaterThan(commentary.document.verses.count, 2,
                             "No commentary on Genesis 1 to read down.")
        let record = commentary.document.verses[2].number
        commentary.scrollOffsetChanged(sample(900.4), from: commentary.scrollSurface)
        commentary.topmostVerseChanged(record, from: commentary.scrollSurface)
        XCTAssertEqual(standard.string(forKey: "commentaryScrollPosition"), "900")

        workspace.redisplayAfterBookmarksChange()
        for _ in 0..<10 { await Task.yield() }
        // Nothing is in flight either: the rows settling is saved as it was
        // before the edit, with no finger on the reader to release a restore.
        commentary.scrollOffsetChanged(sample(904), from: commentary.scrollSurface)
        XCTAssertEqual(standard.string(forKey: "commentaryScrollPosition"), "904",
                       "The redraw left an offset restore in flight that nothing "
                           + "would see land.")
        await sizeChange(commentary, widthChanged: true)
        XCTAssertEqual(targetRow(of: commentary), record,
                       "A bookmark edited in the Library cost the commentary on "
                           + "screen its verse.")

        // An offset somewhere else moves the scroll view, and names no verse. In
        // the commentary: a Bible with a row per verse goes to the saved verse.
        let moved = ReaderPaneModel(mode: .commentary)
        moved.versePerLine = true
        moved.document = ChapterDocument(verses: (1...31).map { ChapterVerse(number: $0) })
        moved.scrollOffsetChanged(sample(2700), from: moved.scrollSurface)
        moved.topmostVerseChanged(20, from: moved.scrollSurface)
        moved.pendingRestore = .offset(600)
        moved.applyPendingWork()
        for _ in 0..<10 { await Task.yield() }
        await sizeChange(moved, widthChanged: true)
        XCTAssertNil(targetRow(of: moved),
                     "An offset restore to another place in the chapter "
                         + "re-anchored on the verse the reader had left.")
    }

    // MARK: Verse landings

    /// A size change before a verse scroll has landed re-issues the verse. It
    /// does not replay an offset, or re-anchor on a verse, that the scroll view
    /// reported on the way there.
    ///
    /// A `sword://` link parked at launch is rendered before the reader is laid
    /// out, and the bars settle after the reader is. Its first report is the
    /// top of the new chapter, row 1 at offset 0, and the height-only step that
    /// followed re-anchored on that verse 1, after the link's scroll: the reader
    /// opened John 3:16 at the top of John 3, 25 launches in 30 (MEASURED, iOS
    /// 27.2, in a trace of the pane's scrolls). Reported first, the old
    /// chapter's offset republished over the new rows was replayed by
    /// `scrollTo(y:)` wherever the size change had moved the scroll view,
    /// which replaced the row.
    ///
    /// The landing stays open after the scroll view gets there, because no
    /// report says the landing is over, and closes when the reader moves: a
    /// finger, a newer restore, a scroll of the system's own. After those the
    /// size hook is what it was. The two system scrolls are seen two ways
    /// (MEASURED, iOS 27.2): the Read tab reselected reports `.animating`, and
    /// the status bar's scroll to the top reports no phase but writes the row
    /// at the top back into the scroll position as it goes.
    ///
    /// Fails with the landing branch taken out of `restoreAfterSizeChange`
    /// (every step up to the finger, and the last), with `systemScrollBegan()`
    /// closing nothing (the reselect), with `scrollPosition`'s `didSet`
    /// closing nothing (the status bar and the edge), and with what the
    /// position held before the landing was asked for counted against it (the
    /// last).
    @MainActor
    func testASizeChangeBeforeAVerseLandsReissuesTheVerse() async {
        let standard = UserDefaults.standard
        let scrollKey = "bibleScrollPosition"
        let verseKey = Defaults.bibleVersePosition
        // By hand: `withPreservedPanePositionKeys` takes a synchronous closure.
        let previousScroll = standard.string(forKey: scrollKey)
        let previousVerse = standard.string(forKey: verseKey)
        defer {
            if let previousScroll {
                standard.set(previousScroll, forKey: scrollKey)
            } else {
                standard.removeObject(forKey: scrollKey)
            }
            if let previousVerse {
                standard.set(previousVerse, forKey: verseKey)
            } else {
                standard.removeObject(forKey: verseKey)
            }
        }
        let chapter = ChapterDocument(verses: (1...36).map { ChapterVerse(number: $0) })
        let laidOut = { (y: CGFloat) in
            ReaderScrollSample(offset: y, contentHeight: 6636, containerHeight: 675)
        }
        let makePane = { () -> ReaderPaneModel in
            let pane = ReaderPaneModel(mode: .bible)
            pane.versePerLine = true
            pane.document = chapter
            return pane
        }

        // The link parked at launch, as the trace has it: the scroll asked for,
        // the reader laid out at the top of the chapter, and the bars settling.
        let parked = makePane()
        parked.scrollToVerse(16)
        parked.scrollOffsetChanged(laidOut(0), from: parked.scrollSurface)
        parked.topmostVerseChanged(1, from: parked.scrollSurface)
        await sizeChange(parked, widthChanged: false)
        XCTAssertEqual(targetRow(of: parked), 16,
                       "The bars settling re-anchored a link parked at launch on "
                           + "the row at the top before it landed.")

        // The same, with a rotation in that window.
        let turned = makePane()
        turned.scrollToVerse(16)
        turned.topmostVerseChanged(1, from: turned.scrollSurface)
        await sizeChange(turned, widthChanged: true)
        XCTAssertEqual(targetRow(of: turned), 16,
                       "A rotation before the link landed re-anchored on the row "
                           + "at the top before it.")

        // The reader at verse 5 follows a link to verse 20. The new rows first
        // report the offset the reader was at, and a size change then moves
        // the scroll view.
        let reader = makePane()
        reader.scrollOffsetChanged(laidOut(600), from: reader.scrollSurface)
        reader.topmostVerseChanged(5, from: reader.scrollSurface)
        reader.scrollToVerse(20)
        reader.scrollOffsetChanged(
            ReaderScrollSample(offset: 600, contentHeight: 6650, containerHeight: 675),
            from: reader.scrollSurface
        )
        reader.prepareForSizeChange()
        reader.scrollOffsetChanged(laidOut(580), from: reader.scrollSurface)
        reader.restoreAfterSizeChange(widthChanged: false)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(targetRow(of: reader), 20,
                       "A size change before the link landed sent the reader "
                           + "back to the offset it had been at.")
        XCTAssertNil(reader.scrollPosition.y)

        // It lands, and a size change after that moves the scroll view: the
        // row again, and where the change left the scroll view is saved, since
        // a scroll view the row does not move reports nothing.
        reader.scrollOffsetChanged(laidOut(2400), from: reader.scrollSurface)
        reader.topmostVerseChanged(20, from: reader.scrollSurface)
        reader.prepareForSizeChange()
        reader.scrollOffsetChanged(laidOut(2200), from: reader.scrollSurface)
        reader.restoreAfterSizeChange(widthChanged: false)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(targetRow(of: reader), 20)
        XCTAssertNil(reader.scrollPosition.y)
        // Written on this turn and read on it: the key is not carried across the
        // hop (see `sizeChange`). A report where the change left the scroll
        // view saves nothing, because that is already the pane's offset.
        standard.set("999", forKey: scrollKey)
        reader.scrollOffsetChanged(laidOut(2200), from: reader.scrollSurface)
        XCTAssertEqual(standard.string(forKey: scrollKey), "999",
                       "The size change re-issued the row and kept the offset "
                           + "from before it, so the keys held the old place.")

        // A finger closes the landing: height alone replays the offset again.
        reader.userBeganScrolling()
        reader.scrollOffsetChanged(laidOut(1310), from: reader.scrollSurface)
        reader.prepareForSizeChange()
        reader.scrollOffsetChanged(laidOut(1250), from: reader.scrollSurface)
        reader.restoreAfterSizeChange(widthChanged: false)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertNil(targetRow(of: reader),
                     "The verse a link named outlived a finger on the reader.")
        XCTAssertEqual(reader.scrollPosition.y, 1310)

        // So does a newer restore: an offset restore in flight wins, as ever.
        // Flowing, which is restored by offset; with a row per verse the Bible
        // goes to the saved verse.
        standard.set("600", forKey: scrollKey)
        standard.set("9", forKey: verseKey)
        let restored = makePane()
        restored.versePerLine = false
        restored.scrollToVerse(20)
        restored.pendingRestore = .offset(600)
        restored.applyPendingWork()
        await sizeChange(restored, widthChanged: true)
        XCTAssertNil(targetRow(of: restored))
        XCTAssertEqual(restored.scrollPosition.y, 600)

        // And a scroll of the system's own, the Read tab reselected (it reports
        // `.animating`): the reader is at the top, and that is what a rotation
        // keeps.
        let tapped = makePane()
        tapped.scrollToVerse(20)
        for _ in 0..<10 { await Task.yield() }
        tapped.scrollOffsetChanged(laidOut(2400), from: tapped.scrollSurface)
        tapped.topmostVerseChanged(20, from: tapped.scrollSurface)
        tapped.systemScrollBegan()
        tapped.scrollOffsetChanged(laidOut(0), from: tapped.scrollSurface)
        tapped.topmostVerseChanged(1, from: tapped.scrollSurface)
        await sizeChange(tapped, widthChanged: true)
        XCTAssertEqual(targetRow(of: tapped), 1,
                       "A rotation after the Read tab was reselected went back to "
                           + "the verse a link had named.")

        // The status bar tapped: it reports no phase, but SwiftUI writes the row
        // at the top back into the scroll position as the reader goes up.
        let topped = makePane()
        topped.scrollToVerse(20)
        for _ in 0..<10 { await Task.yield() }
        topped.scrollOffsetChanged(laidOut(2400), from: topped.scrollSurface)
        topped.topmostVerseChanged(20, from: topped.scrollSurface)
        topped.scrollPosition.scrollTo(id: 18, anchor: .top)
        topped.scrollOffsetChanged(laidOut(0), from: topped.scrollSurface)
        topped.topmostVerseChanged(1, from: topped.scrollSurface)
        await sizeChange(topped, widthChanged: true)
        XCTAssertEqual(targetRow(of: topped), 1,
                       "A rotation after the status bar took the reader to the "
                           + "top went back to the verse a link had named.")

        // Any other scroll written to the position is the reader leaving the
        // landing too: an edge, here.
        let edged = makePane()
        edged.scrollToVerse(20)
        for _ in 0..<10 { await Task.yield() }
        edged.scrollOffsetChanged(laidOut(2400), from: edged.scrollSurface)
        edged.topmostVerseChanged(20, from: edged.scrollSurface)
        edged.scrollPosition.scrollTo(edge: .top)
        edged.scrollOffsetChanged(laidOut(0), from: edged.scrollSurface)
        edged.topmostVerseChanged(1, from: edged.scrollSurface)
        await sizeChange(edged, widthChanged: true)
        XCTAssertEqual(targetRow(of: edged), 1,
                       "A rotation after a scroll to the top of the chapter went "
                           + "back to the verse a link had named.")

        // What the position held before the landing was asked of the scroll view
        // says nothing about the landing.
        let early = makePane()
        early.scrollToVerse(16)
        early.scrollPosition.scrollTo(id: 1, anchor: .top)
        early.topmostVerseChanged(1, from: early.scrollSurface)
        await sizeChange(early, widthChanged: false)
        XCTAssertEqual(targetRow(of: early), 16,
                       "A row in the scroll position from before the link's scroll "
                           + "was asked for closed its landing.")
    }

    /// The pane keeps the verse a landing came to rest on, whichever row was the
    /// last to report.
    ///
    /// A row reports only when it becomes the topmost one, and a jump can take
    /// a row off the page without its saying that it no longer is; back at the
    /// top, it has nothing new to say. MEASURED (iOS 27.3): a link to Genesis
    /// 1:1, parked at a launch from verse 16, rested at the top of the chapter
    /// with verse 16 in the title and the position key, and the next display
    /// toggle went there.
    ///
    /// Read from the pane and not from the key, which the host's own reader can
    /// write while this one waits (see `sizeChange`).
    ///
    /// Fails with `settleLandingAfterReports()` doing nothing (the first two).
    @MainActor
    func testALandingKeepsItsVerseWhicheverRowReportsLast() async {
        await withPositionKeysPutBack {
            let chapter = ChapterDocument(verses: (1...36).map { ChapterVerse(number: $0) })
            let makePane = { () -> ReaderPaneModel in
                let pane = ReaderPaneModel(mode: .bible)
                pane.versePerLine = true
                pane.document = chapter
                return pane
            }
            @MainActor func report(_ pane: ReaderPaneModel, at y: CGFloat, verse: Int?) {
                pane.scrollOffsetChanged(
                    ReaderScrollSample(offset: y, contentHeight: 6636, containerHeight: 675),
                    from: pane.scrollSurface
                )
                if let verse { pane.topmostVerseChanged(verse, from: pane.scrollSurface) }
            }
            @MainActor func turns() async { for _ in 0..<10 { await Task.yield() } }

            // The top of the chapter, by way of the place left: row 1 reported
            // itself at the launch's first layout, and says nothing now.
            let first = makePane()
            first.scrollToVerse(1)
            await turns()
            report(first, at: 3604, verse: 16)
            report(first, at: 0, verse: nil)
            await turns()
            XCTAssertEqual(first.currentShownVerse, 1,
                           "At the top of the chapter the pane kept the verse it had left.")

            // A row further down, with the last word its neighbour's.
            let further = makePane()
            further.scrollToVerse(16)
            await turns()
            report(further, at: 2700, verse: 16)
            report(further, at: 2690, verse: 15)
            await turns()
            XCTAssertEqual(further.currentShownVerse, 16)

            // The chapter ends before the row can reach the top: the row that is
            // there is the reader's place, as before.
            let pinned = makePane()
            pinned.scrollToVerse(36)
            await turns()
            report(pinned, at: 5961, verse: 33)
            await turns()
            XCTAssertEqual(pinned.currentShownVerse, 33)

            // A finger ends the landing, and its verse with it.
            further.userBeganScrolling()
            report(further, at: 2000, verse: 11)
            await turns()
            XCTAssertEqual(further.currentShownVerse, 11)
        }
    }

    /// A scroll from outside the pane that has no phase and writes no position
    /// closes a verse landing too: the reader is where it put them.
    ///
    /// Told by when it comes, since nothing else marks it. A landing's own steps
    /// follow its request, all within `landingSettleTime`.
    ///
    /// Fails with `closeLandingIfMovedAway` doing nothing.
    @MainActor
    func testAScrollFromOutsideClosesAVerseLanding() async throws {
        try await withPositionKeysPutBack {
            let pane = ReaderPaneModel(mode: .bible)
            pane.interlinear = InterlinearChapter(script: .hebrew, words: [:])
            pane.document = ChapterDocument(
                verses: (1...36).map { ChapterVerse(number: $0) }
            )
            @MainActor func report(_ y: CGFloat, _ height: CGFloat, verse: Int?) {
                pane.scrollOffsetChanged(
                    ReaderScrollSample(offset: y, contentHeight: height, containerHeight: 675),
                    from: pane.scrollSurface
                )
                if let verse { pane.topmostVerseChanged(verse, from: pane.scrollSurface) }
            }
            @MainActor func turns() async { for _ in 0..<10 { await Task.yield() } }

            pane.scrollToVerse(16)
            await turns()
            report(3576, 7376, verse: 15)
            report(3628, 7376, verse: 16)
            await turns()

            // The rows laid out at another height, as late as it may be: still
            // the landing, and the row is asked for again.
            try await Task.sleep(for: ReaderPaneModel.landingSettleTime * 1.1)
            // The stack goes looking for it by itself in the same pass, which is
            // no scroll from outside.
            let asked = pane.scrollPosition
            report(3628, 8241, verse: nil)
            report(511, 8241, verse: 3)
            await turns()
            XCTAssertNotEqual(pane.scrollPosition, asked)
            XCTAssertEqual(targetRow(of: pane), 16,
                           "The rows being measured again ended the landing.")
            report(3628, 8241, verse: 16)
            await turns()

            try await Task.sleep(for: ReaderPaneModel.landingSettleTime * 1.1)
            report(4328, 8241, verse: 18)
            // The rows it came to are measured, which is not the landing's layout.
            report(4328, 8900, verse: nil)
            await turns()
            XCTAssertNil(targetRow(of: pane),
                         "The reader was pulled back to the verse a landing had named.")
            XCTAssertTrue(pane.scrollPosition.isPositionedByUser)
            XCTAssertEqual(pane.currentShownVerse, 18,
                           "The landing's verse was saved over the one on screen.")
        }
    }

    /// Runs a test that waits with the Bible's two position keys put back after
    /// it. `withPreservedPanePositionKeys` takes a synchronous closure.
    @MainActor
    private func withPositionKeysPutBack(
        _ body: @MainActor () async throws -> Void
    ) async rethrows {
        let standard = UserDefaults.standard
        let keys = ["bibleScrollPosition", Defaults.bibleVersePosition]
        let saved = keys.map { standard.string(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value {
                    standard.set(value, forKey: key)
                } else {
                    standard.removeObject(forKey: key)
                }
            }
        }
        try await body()
    }

    /// A verse scroll is asked for again once the new chapter's rows have
    /// reported, once.
    ///
    /// The scroll is asked for from a hop, one main-queue turn after the new
    /// document, and a turn is not a SwiftUI update: the request can reach the
    /// scroll view ahead of the rows it names. MEASURED (iOS 27.2): with the
    /// commentary at its record for John 3:22, a `sword://` link to Genesis
    /// 1:1 in the commentary left the reader 751 pt into record 1, 6 links in
    /// 30, with no scroll of the pane's after the one the link asked for.
    /// Whatever the request did, the first report of a new chapter's rows is
    /// of rows the scroll view has, and the row is asked for again.
    ///
    /// The position goes on naming the row while the scroll view rests
    /// somewhere else (MEASURED: SwiftUI wrote back only the row asked for). A
    /// second request for it is told from the first by the position's own
    /// seed, which every `scrollTo` moves on: the position is equal to the one
    /// before only if nothing was asked of it.
    ///
    /// Only for rows the request may not have seen: not on a later report of the
    /// same height, not after a finger, and not for the same chapter drawn again
    /// at the same height.
    ///
    /// Fails with the re-issue taken out of `scrollOffsetChanged`.
    @MainActor
    func testAVerseScrollIsAskedForAgainOnceTheNewChapterHasLaidOut() async {
        let standard = UserDefaults.standard
        let vplKey = standard.psModuleKey(Defaults.vplPreference, BundledModules.bible)
        let interlinearKey = standard.psModuleKey(
            Defaults.interlinearPreference, BundledModules.bible
        )
        let keys = [Defaults.lastRef, Defaults.bibleVersePosition,
                    Defaults.commentaryVersePosition,
                    "bibleScrollPosition", "commentaryScrollPosition", vplKey,
                    interlinearKey]
        // By hand: `withPreservedReadingKeys` takes a synchronous closure.
        let saved = keys.map { standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value {
                    standard.set(value, forKey: key)
                } else {
                    standard.removeObject(forKey: key)
                }
            }
        }
        let hop = { for _ in 0..<10 { await Task.yield() } }
        let sample = { (y: CGFloat, height: CGFloat) in
            ReaderScrollSample(offset: y, contentHeight: height, containerHeight: 675)
        }
        // Reading Genesis 1 at verse 20.
        standard.set(true, forKey: vplKey)
        standard.set(false, forKey: interlinearKey)
        standard.set("Genesis 1", forKey: Defaults.lastRef)
        standard.set("1", forKey: Defaults.bibleVersePosition)
        standard.set("1", forKey: Defaults.commentaryVersePosition)
        let workspace = ReadingWorkspaceModel()
        workspace.displayChapter("Genesis 1", polling: .bible, restore: .verse)
        let bible = workspace.bible
        await hop()
        bible.scrollOffsetChanged(sample(1500, 3791), from: bible.scrollSurface)
        bible.topmostVerseChanged(20, from: bible.scrollSurface)

        // A link to John 3:16: the route persists the ref and the verse, and its
        // redisplay renders them. Written on the turn of the redisplay, which
        // reads them.
        standard.set("John 3", forKey: Defaults.lastRef)
        standard.set("16", forKey: Defaults.bibleVersePosition)
        workspace.redisplay(pane: .bible, restore: .verse)
        XCTAssertEqual(bible.document.verses.last?.number, 36,
                       "The route did not render John 3.")
        await hop()
        XCTAssertEqual(targetRow(of: bible), 16)
        var asked = bible.scrollPosition

        // The scroll view took the request against the old rows and rests at
        // their offset; the new rows report it there.
        bible.scrollOffsetChanged(sample(1500, 6636), from: bible.scrollSurface)
        await hop()
        XCTAssertEqual(targetRow(of: bible), 16)
        XCTAssertNotEqual(bible.scrollPosition, asked,
                          "The first report of the new chapter's rows did not ask "
                              + "for the verse again.")

        // A later report of the same height is the scroll view on its way there.
        asked = bible.scrollPosition
        bible.scrollOffsetChanged(sample(700, 6636), from: bible.scrollSurface)
        await hop()
        XCTAssertEqual(bible.scrollPosition, asked,
                       "A later report of the same rows asked for the verse again.")

        // The same chapter drawn again at the same height: the request has the
        // rows the scroll view has.
        standard.set("John 3", forKey: Defaults.lastRef)
        standard.set("16", forKey: Defaults.bibleVersePosition)
        workspace.redisplay(pane: .bible, restore: .verse)
        await hop()
        XCTAssertEqual(targetRow(of: bible), 16)
        asked = bible.scrollPosition
        bible.scrollOffsetChanged(sample(900, 6636), from: bible.scrollSurface)
        await hop()
        XCTAssertEqual(bible.scrollPosition, asked,
                       "A redraw of the same rows asked for the verse again.")

        // A finger before the new rows report: the reader's, not the link's.
        standard.set("Genesis 2", forKey: Defaults.lastRef)
        standard.set("4", forKey: Defaults.bibleVersePosition)
        workspace.redisplay(pane: .bible, restore: .verse)
        await hop()
        XCTAssertEqual(targetRow(of: bible), 4)
        asked = bible.scrollPosition
        bible.userBeganScrolling()
        bible.scrollOffsetChanged(sample(300, 3000), from: bible.scrollSurface)
        await hop()
        XCTAssertEqual(bible.scrollPosition, asked,
                       "The link's verse was asked for again over a finger.")
    }

    /// A record picked in another chapter is asked for again once the scroll to it
    /// has had the rows measured, though the new rows reported before that scroll.
    ///
    /// A pane that has a scroll view lays the new chapter out before the hop that
    /// scrolls it. The scroll then has the lazy stack measure the rows it passes,
    /// and that moves the row. MEASURED (iOS 27.3, iPhone, 20 pt, MHCC): asked for
    /// again only at the first report, a pick of Matthew 26:57 from the top of
    /// John 3 rested on the record for 47, 6 times in 8.
    @MainActor
    func testARowIsAskedForAgainWhenTheScrollToItMeasuresTheRows() async {
        await withReadingKeysPutBack { _ in
            let hop = { for _ in 0..<10 { await Task.yield() } }
            let pane = ReaderPaneModel(mode: .commentary)
            pane.versePerLine = true
            pane.document = ChapterDocument(
                verses: [1, 14, 47, 57, 69].map { ChapterVerse(number: $0) }
            )
            @MainActor func report(_ offset: CGFloat, height: CGFloat) {
                pane.scrollOffsetChanged(
                    ReaderScrollSample(offset: offset, contentHeight: height,
                                       containerHeight: 675),
                    from: pane.scrollSurface
                )
            }
            pane.scrollToVerse(57)
            report(0, height: 29459)
            report(0, height: 15079)
            await hop()
            XCTAssertEqual(targetRow(of: pane), 57)

            let asked = pane.scrollPosition
            report(12173, height: 14694)
            await hop()
            XCTAssertNotEqual(pane.scrollPosition, asked,
                              "The rows moved as the scroll measured them, and the "
                                  + "record was not asked for again.")
            XCTAssertEqual(targetRow(of: pane), 57)
        }
    }

    /// A scroll the pane deferred is dropped when a newer restore is applied
    /// before it runs.
    ///
    /// A hop runs a main-queue turn later, and turns queue up: a `sword://`
    /// link parked at launch queued the launch's offset scroll, its own verse
    /// scroll and the size hook's, which ran 190 ms later one after another
    /// (MEASURED, iOS 27.2). Where the newer restore asks nothing of the scroll
    /// view — an offset it is already at, a page turn's new scroll view — the
    /// older scroll ran after it and won.
    ///
    /// Fails with the generation check taken out of the hops.
    @MainActor
    func testARestoreSupersededInTheSameTurnMovesNothing() async {
        let standard = UserDefaults.standard
        let scrollKey = "bibleScrollPosition"
        let verseKey = Defaults.bibleVersePosition
        // By hand: `withPreservedPanePositionKeys` takes a synchronous closure.
        let previousScroll = standard.string(forKey: scrollKey)
        let previousVerse = standard.string(forKey: verseKey)
        defer {
            if let previousScroll {
                standard.set(previousScroll, forKey: scrollKey)
            } else {
                standard.removeObject(forKey: scrollKey)
            }
            if let previousVerse {
                standard.set(previousVerse, forKey: verseKey)
            } else {
                standard.removeObject(forKey: verseKey)
            }
        }
        let hop = { for _ in 0..<10 { await Task.yield() } }
        let chapter = ChapterDocument(verses: (1...31).map { ChapterVerse(number: $0) })
        let sample = { (y: CGFloat) in
            ReaderScrollSample(offset: y, contentHeight: 4198, containerHeight: 675)
        }

        // Measured at 2700, verse 20. A verse scroll, and then in the same turn
        // a redraw at the offset the scroll view is at. Flowing, where the offset
        // is what is restored: it asks nothing, and so would let the row through.
        standard.set("2700", forKey: scrollKey)
        standard.set("20", forKey: verseKey)
        let pane = ReaderPaneModel(mode: .bible)
        pane.versePerLine = false
        pane.document = chapter
        pane.scrollOffsetChanged(sample(2700), from: pane.scrollSurface)
        pane.topmostVerseChanged(20, from: pane.scrollSurface)
        pane.scrollToVerse(5)
        pane.pendingRestore = .offset(2700)
        pane.applyPendingWork()
        await hop()
        XCTAssertNil(targetRow(of: pane),
                     "A verse scroll superseded in the same turn ran after the "
                         + "restore that replaced it.")
        XCTAssertNil(pane.scrollPosition.y)

        // A page turn in the same turn as a verse scroll: the new scroll view
        // starts at the top of the chapter.
        let paged = ReaderPaneModel(mode: .bible)
        paged.versePerLine = true
        paged.document = chapter
        paged.scrollToVerse(20)
        paged.pendingRestore = .chapterStart
        paged.applyPendingWork()
        await hop()
        XCTAssertEqual(paged.scrollPosition, ScrollPosition(idType: Int.self),
                       "The verse scroll before a page turn was handed to the new "
                           + "chapter's scroll view.")

        // A routed switch to a commentary that has never rendered: the top of
        // the chapter, and then the verse the link named. The verse is the
        // scroll that runs.
        let commentary = ReaderPaneModel(mode: .commentary)
        commentary.versePerLine = true
        // Row 0 is the chapter summary, a record with text of its own.
        commentary.document = ChapterDocument(verses: [0, 1, 3].map {
            ChapterVerse(number: $0, runs: [InlineRun(text: "The chapter, in outline.")])
        })
        commentary.pendingRestore = ReaderPaneModel.PaneRestore.none
        commentary.applyPendingWork()
        commentary.pendingRestore = .verse(1)
        commentary.applyPendingWork()
        await hop()
        XCTAssertEqual(targetRow(of: commentary), 1)
        XCTAssertNil(commentary.scrollPosition.edge)
    }

    // MARK: Interlinear

    /// The original words reach the pane beside the chapter, for the Bible only
    /// and only with the row on, and the document is the one it always was.
    ///
    /// The document is what the parity tests compare with the engine's output, so
    /// a word put on it would be a difference they report, or worse, do not.
    @MainActor
    func testInterlinearGivesTheBiblePaneTheChaptersWordsAndLeavesTheDocumentAlone() throws {
        let standard = UserDefaults.standard
        let module = BundledModules.bible
        let interlinearKey = standard.psModuleKey(Defaults.interlinearPreference, module)
        let vplKey = standard.psModuleKey(Defaults.vplPreference, module)
        let morphKey = standard.psModuleKey(Defaults.morphPreference, module)
        let keys = [Defaults.lastRef, Defaults.bibleVersePosition,
                    Defaults.commentaryVersePosition, "bibleScrollPosition",
                    "commentaryScrollPosition", interlinearKey, vplKey, morphKey]
        let saved = keys.map { standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value {
                    standard.set(value, forKey: key)
                } else {
                    standard.removeObject(forKey: key)
                }
            }
        }
        standard.set("Psalms 3", forKey: Defaults.lastRef)
        standard.set("1", forKey: Defaults.bibleVersePosition)
        standard.set(false, forKey: morphKey)
        standard.set(true, forKey: vplKey)
        standard.set(false, forKey: interlinearKey)

        let workspace = ReadingWorkspaceModel()
        let bible = workspace.bible
        let show = { (ref: String) in
            workspace.displayChapter(ref, polling: .bible, restore: .verse)
        }
        show("Psalms 3")
        XCTAssertNil(bible.interlinear, "The words are shown with Interlinear off.")
        XCTAssertEqual(bible.rowLayout, .verses)
        let plain = bible.document

        // Never chosen, it is on.
        standard.removeObject(forKey: interlinearKey)
        show("Psalms 3")
        XCTAssertEqual(bible.rowLayout, .interlinear)

        // Verse Per Line has no say while it is on, either way.
        standard.set(true, forKey: interlinearKey)
        for versePerLine in [true, false] {
            standard.set(versePerLine, forKey: vplKey)
            show("Psalms 3")
            XCTAssertEqual(bible.rowLayout, .interlinear)
        }
        let psalm = try XCTUnwrap(bible.interlinear)
        XCTAssertEqual(psalm.script, .hebrew)
        // The title is verse 0.
        XCTAssertEqual(psalm.words.keys.sorted(), Array(0...8))
        XCTAssertEqual(bible.document, plain, "The words were put on the document.")
        XCTAssertFalse(bible.showsInterlinearParsing)

        standard.set(true, forKey: morphKey)
        show("John 3")
        XCTAssertEqual(bible.interlinear?.script, .greek)
        XCTAssertTrue(bible.showsInterlinearParsing, "The Morph row shows the parsing.")

        workspace.commentary.render(ref: "John 3", restore: .none)
        XCTAssertNil(workspace.commentary.interlinear)

        // Off again, and with no chapter to show, nothing is left over.
        bible.render(ref: nil, restore: .none)
        XCTAssertNil(bible.interlinear)
        show("John 3")
        XCTAssertNotNil(bible.interlinear)
        standard.set(false, forKey: interlinearKey)
        show("John 3")
        XCTAssertNil(bible.interlinear)
        XCTAssertEqual(bible.rowLayout, .paragraphs,
                       "Verse Per Line's own saved value did not come back.")
    }

    /// With the original words shown a verse is a row whatever Verse Per Line
    /// says, so a scroll and a rotation go to the verse and not its paragraph,
    /// and a relaunch goes to the verse saved and not to the offset.
    ///
    /// The offset counts rows the lazy stack has not laid out at an estimated
    /// height, and these rows' heights are nothing alike. MEASURED (iOS 27.3)
    /// with the offset restored: Psalms 119:105 came back on verse 151 on an
    /// iPhone and 147 on an iPad, Numbers 7:84 on 35 and 42.
    @MainActor
    func testInterlinearRestoresGoToTheVerseAndNotTheOffset() async {
        let standard = UserDefaults.standard
        let scrollKey = "bibleScrollPosition"
        let verseKey = Defaults.bibleVersePosition
        // By hand: `withPreservedPanePositionKeys` takes a synchronous closure.
        let previousScroll = standard.string(forKey: scrollKey)
        let previousVerse = standard.string(forKey: verseKey)
        defer {
            if let previousScroll {
                standard.set(previousScroll, forKey: scrollKey)
            } else {
                standard.removeObject(forKey: scrollKey)
            }
            if let previousVerse {
                standard.set(previousVerse, forKey: verseKey)
            } else {
                standard.removeObject(forKey: verseKey)
            }
        }
        let chapter = ChapterDocument(verses: (1...176).map { ChapterVerse(number: $0) })
        let sample = { (y: CGFloat) in
            ReaderScrollSample(offset: y, contentHeight: 75000, containerHeight: 675)
        }
        let makePane = { (showsWords: Bool) -> ReaderPaneModel in
            let pane = ReaderPaneModel(mode: .bible)
            pane.versePerLine = false
            pane.document = chapter
            if showsWords { pane.interlinear = InterlinearChapter(script: .hebrew, words: [:]) }
            return pane
        }

        // A relaunch. The reader is laid out at the top before the scroll runs,
        // and its bars settle, as at every launch.
        standard.set("43000", forKey: scrollKey)
        standard.set("105", forKey: verseKey)
        let launched = makePane(true)
        launched.pendingRestore = .offset(43000)
        launched.applyPendingWork()
        launched.scrollOffsetChanged(sample(0), from: launched.scrollSurface)
        launched.topmostVerseChanged(1, from: launched.scrollSurface)
        await sizeChange(launched, widthChanged: false)
        XCTAssertEqual(targetRow(of: launched), 105,
                       "A relaunch with the original words on did not go to the "
                           + "verse that was being read.")
        XCTAssertNil(launched.scrollPosition.y)

        // Scrolled on from there, and turned.
        launched.userBeganScrolling()
        launched.scrollOffsetChanged(sample(44000), from: launched.scrollSurface)
        launched.topmostVerseChanged(108, from: launched.scrollSurface)
        await sizeChange(launched, widthChanged: true)
        XCTAssertEqual(targetRow(of: launched), 108,
                       "A rotation went to the first verse of the paragraph, or "
                           + "replayed the old width's offset.")

        // A bookmark redraws the chapter where it is, part-way into a verse. That
        // is no relaunch, and going to the verse would move the page.
        let reading = makePane(true)
        reading.scrollOffsetChanged(sample(44000), from: reading.scrollSurface)
        reading.topmostVerseChanged(108, from: reading.scrollSurface)
        reading.pendingRestore = .offset(44000)
        reading.applyPendingWork()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertNil(targetRow(of: reading), "A bookmark moved the page to the verse's top.")

        // With no verse saved the offset is all there is, and in flowing text it
        // is what a relaunch restores.
        for showsWords in [true, false] {
            standard.set("43000", forKey: scrollKey)
            if showsWords {
                standard.removeObject(forKey: verseKey)
            } else {
                standard.set("105", forKey: verseKey)
            }
            let pane = makePane(showsWords)
            pane.pendingRestore = .offset(43000)
            pane.applyPendingWork()
            for _ in 0..<10 { await Task.yield() }
            XCTAssertNil(targetRow(of: pane))
            XCTAssertEqual(pane.scrollPosition.y, 43000)
        }
    }

    /// A verse landing is asked for again every time the lazy stack changes its
    /// mind about the chapter's height, until a finger moves the reader.
    ///
    /// With the original words shown and without. MEASURED (iOS 27.3, iPad Pro
    /// 11-inch): asked for again once, Numbers 7:60 with a row per verse gave way to
    /// 24 at the first accessibility read of the page, in 2 runs of 9.
    ///
    /// A rotation opens a landing only with the words shown.
    @MainActor
    func testALandedVerseIsAskedForAgainWheneverTheRowsAreRemeasured() async {
        let standard = UserDefaults.standard
        let keys = [Defaults.bibleVersePosition, "bibleScrollPosition"]
        let saved = keys.map { standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value {
                    standard.set(value, forKey: key)
                } else {
                    standard.removeObject(forKey: key)
                }
            }
        }
        let hop = { for _ in 0..<10 { await Task.yield() } }
        for showsWords in [true, false] {
            let pane = ReaderPaneModel(mode: .bible)
            pane.versePerLine = true
            pane.document = ChapterDocument(verses: (1...31).map { ChapterVerse(number: $0) })
            if showsWords { pane.interlinear = InterlinearChapter(script: .hebrew, words: [:]) }
            let report = { (y: CGFloat, height: CGFloat) in
                pane.scrollOffsetChanged(
                    ReaderScrollSample(offset: y, contentHeight: height, containerHeight: 675),
                    from: pane.scrollSurface
                )
            }
            pane.pendingRestore = .verse(28)
            pane.applyPendingWork()
            await hop()
            report(0, 11942)
            await hop()
            report(10490, 11942)
            await hop()

            // The first accessibility read of the page measures the rest of it.
            for (offset, height) in [(5942, 13070), (13640, 15790)] as [(CGFloat, CGFloat)] {
                let asked = pane.scrollPosition
                report(offset, height)
                await hop()
                XCTAssertEqual(targetRow(of: pane), 28)
                // Every `scrollTo` moves the position's own seed on.
                XCTAssertNotEqual(pane.scrollPosition, asked,
                                  "The verse was left where the rows had taken it.")
            }

            // A report at the same height is the scroll view on its way there.
            var asked = pane.scrollPosition
            report(13877, 15790)
            await hop()
            XCTAssertEqual(pane.scrollPosition, asked)

            pane.userBeganScrolling()
            asked = pane.scrollPosition
            report(14000, 15900)
            await hop()
            XCTAssertEqual(pane.scrollPosition, asked,
                           "The reader was pulled back to a verse it had scrolled away from.")

            // A rotation lands on the verse being read, and with the words shown
            // that is a landing like any other: asked for again when the rows are
            // measured at the new width. Without them it is asked for once.
            report(9000, 15900)
            pane.topmostVerseChanged(20, from: pane.scrollSurface)
            await sizeChange(pane, widthChanged: true)
            XCTAssertEqual(targetRow(of: pane), 20)
            asked = pane.scrollPosition
            report(5000, 9900)
            await hop()
            XCTAssertEqual(targetRow(of: pane), 20)
            XCTAssertEqual(pane.scrollPosition != asked, showsWords)
        }
    }

    /// A bookmark added to the verse a link opened redraws the page where it is.
    /// Nobody has moved the reader, so with the original words shown the verse
    /// must still be asked for when the rows are measured again.
    @MainActor
    func testABookmarkLeavesAnInterlinearVersesLandingOpen() async {
        let standard = UserDefaults.standard
        let keys = [Defaults.bibleVersePosition, "bibleScrollPosition"]
        let saved = keys.map { standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value {
                    standard.set(value, forKey: key)
                } else {
                    standard.removeObject(forKey: key)
                }
            }
        }
        let hop = { for _ in 0..<10 { await Task.yield() } }
        for scrolledOn in [false, true] {
            let pane = ReaderPaneModel(mode: .bible)
            pane.document = ChapterDocument(verses: (1...31).map { ChapterVerse(number: $0) })
            pane.interlinear = InterlinearChapter(script: .hebrew, words: [:])
            let report = { (y: CGFloat, height: CGFloat) in
                pane.scrollOffsetChanged(
                    ReaderScrollSample(offset: y, contentHeight: height, containerHeight: 675),
                    from: pane.scrollSurface
                )
            }
            pane.pendingRestore = .verse(28)
            pane.applyPendingWork()
            await hop()
            report(10490, 11942)
            pane.topmostVerseChanged(28, from: pane.scrollSurface)
            await hop()
            if scrolledOn {
                pane.userBeganScrolling()
                report(10600, 11942)
            }

            pane.pendingRestore = .offset(scrolledOn ? 10600 : 10490)
            pane.applyPendingWork()
            await hop()
            let asked = pane.scrollPosition
            report(5942, 13070)
            await hop()
            XCTAssertEqual(pane.scrollPosition != asked, !scrolledOn,
                           scrolledOn ? "A verse the reader had scrolled from was asked for."
                               : "The bookmark ended the verse's landing.")
        }
    }

    /// The size slider redisplays the page at every step, each while the one
    /// before it is still landing. A row passed on the way must not become the
    /// place the next step goes to: one drag took John 3:16 to John 3:15.
    @MainActor
    func testAFontSizeDragKeepsTheVerseItStartedOn() {
        withInterlinearOn { standard, workspace in
            workspace.displayChapter("John 3", polling: .bible, restore: .none)
            let pane = workspace.bible
            // Where a finger left the reader.
            pane.topmostVerseChanged(16, from: pane.scrollSurface)
            for passed in [15, 14, 17] {
                workspace.redisplayWithDefaults()
                XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "16")
                pane.topmostVerseChanged(passed, from: pane.scrollSurface)
                XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "\(passed)")
            }

            // The reader has scrolled since: the size changes where they are now.
            pane.userBeganScrolling()
            pane.topmostVerseChanged(20, from: pane.scrollSurface)
            workspace.redisplayWithDefaults()
            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "20")
        }
    }

    /// With Verse Per Line off, turning Interlinear off to read the paragraph and
    /// on again keeps the verse. The paragraph lands at its first verse, which is
    /// then what the page reports.
    @MainActor
    func testADisplayChangeKeepsTheVerseItsLandingWasFor() {
        withInterlinearOn { standard, workspace in
            let pane = workspace.bible
            for change in ["a row", "Strong's"] {
                workspace.displayChapter("Genesis 1", polling: .bible, restore: .none)
                pane.userBeganScrolling()
                pane.topmostVerseChanged(17, from: pane.scrollSurface)
                workspace.redisplay(pane: .bible, restore: .verse)
                // The paragraph Genesis 1:17 is in begins at 14.
                pane.topmostVerseChanged(14, from: pane.scrollSurface)
                XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "14")
                if change == "a row" {
                    pane.chrome.onDisplayToggle?(ReaderDisplayToggle(
                        id: "interlinear", titleKey: "PreferencesInterlinearTitle",
                        preference: Defaults.interlinearPreference
                    ))
                } else {
                    pane.chrome.onStrongsDisplayChange?(.numbers)
                }
                XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "17",
                               "Changing \(change) went to the paragraph's first verse.")
            }
        }
    }

    /// `withSearchResultRoute` with Interlinear on, and every display setting a
    /// test here changes put back.
    @MainActor
    private func withInterlinearOn(
        _ body: (UserDefaults, ReadingWorkspaceModel) throws -> Void
    ) rethrows {
        try withSearchResultRoute { standard, workspace in
            let keys = [
                Defaults.interlinearPreference, Defaults.morphPreference,
                Defaults.strongsPreference, Defaults.strongsUnderlinePreference,
                Defaults.strongsInvisiblePreference, Defaults.redLetterPreference,
            ].map { standard.psModuleKey($0, BundledModules.bible) }
            let saved = keys.map { standard.object(forKey: $0) }
            defer {
                for (key, value) in zip(keys, saved) {
                    if let value {
                        standard.set(value, forKey: key)
                    } else {
                        standard.removeObject(forKey: key)
                    }
                }
            }
            standard.set(true, forKey: keys[0])
            standard.set(false, forKey: keys[1])
            try body(standard, workspace)
        }
    }

    /// With the original words shown, the Morph row's parsings stand under them
    /// and not in the KJV line as well, where they would be the same thing twice
    /// and part the sentence. The line is the one drawn with Morph off, its
    /// Strong's links and a search's marks included.
    @MainActor
    func testInterlinearKeepsMorphTagsOutOfTheKJVLine() throws {
        withInterlinearOn { standard, workspace in
            let module = BundledModules.bible
            let bible = workspace.bible
            @MainActor func draw(morph: Bool, interlinear: Bool) -> ChapterDocument {
                standard.set(morph, forKey: standard.psModuleKey(Defaults.morphPreference, module))
                standard.set(interlinear,
                             forKey: standard.psModuleKey(Defaults.interlinearPreference, module))
                workspace.redisplay(pane: .bible, restore: .verse)
                return bible.document
            }
            func morphTags(_ document: ChapterDocument) -> Int {
                document.verses.flatMap(\.runs).filter {
                    if case .morph = $0.link { return true }
                    return false
                }.count
            }
            // The links of Invisible, and the marks of a result for God.
            StrongsDisplay.write(.invisible, forModule: module, defaults: standard)
            bible.searchHighlightStrongs = PSSearchQuery.strongsTokens(fromUserInput: "G2316")

            XCTAssertGreaterThan(morphTags(draw(morph: true, interlinear: false)), 0,
                                 "John 3 shows no morph tags to take away.")
            XCTAssertFalse(bible.document.verses.filter { !$0.strongsMarks.isEmpty }.isEmpty)
            let plain = draw(morph: false, interlinear: false)
            for morph in [true, false] {
                XCTAssertEqual(draw(morph: morph, interlinear: true), plain)
                XCTAssertEqual(bible.showsInterlinearParsing, morph)
            }
        }
    }

    /// The Red Letter row is read for the glosses as it is for the KJV line. The
    /// words say which are Christ's either way. That a gloss is then drawn red is
    /// for `InterlinearUITests`.
    @MainActor
    func testTheRedLetterRowReachesTheBiblePane() throws {
        try withInterlinearOn { standard, workspace in
            let bible = workspace.bible
            let key = standard.psModuleKey(Defaults.redLetterPreference, BundledModules.bible)
            for isOn in [true, false, true] {
                standard.set(isOn, forKey: key)
                workspace.redisplay(pane: .bible, restore: .verse)
                XCTAssertEqual(bible.showsInterlinearRedLetters, isOn)
                XCTAssertEqual(bible.document.verses.flatMap(\.runs)
                    .contains { $0.style.contains(.wordOfChrist) }, isOn)
                XCTAssertTrue(try words(16, in: workspace).allSatisfy(\.isWordOfChrist))
                XCTAssertFalse(try words(4, in: workspace).contains(where: \.isWordOfChrist))
            }
            // Never chosen, it is on, as the KJV line's is.
            standard.set(false, forKey: key)
            workspace.redisplay(pane: .bible, restore: .verse)
            standard.removeObject(forKey: key)
            workspace.redisplay(pane: .bible, restore: .verse)
            XCTAssertTrue(bible.showsInterlinearRedLetters)
            XCTAssertTrue(bible.document.verses.flatMap(\.runs)
                .contains { $0.style.contains(.wordOfChrist) })
        }
    }

    /// The words of a verse in the Bible pane.
    @MainActor
    private func words(_ verse: Int, in workspace: ReadingWorkspaceModel,
                       file: StaticString = #filePath, line: UInt = #line) throws -> [InterlinearWord] {
        try XCTUnwrap(workspace.bible.interlinear?.words[verse], file: file, line: line)
    }

    /// A tapped word opens the popup on itself, over the entries of the numbers
    /// it carries: one, several, or none.
    @MainActor
    func testATappedOriginalWordOpensItsPopupWithTheEntriesItHas() throws {
        try withInterlinearOn { _, workspace in
            let bible = workspace.bible
            workspace.displayChapter("Genesis 1", polling: .bible, restore: .verse)

            let created = try words(1, in: workspace)[1]
            bible.openInterlinearWord(created)
            var popup = try XCTUnwrap(workspace.studyPopup)
            XCTAssertEqual(popup.word, TappedOriginalWord(word: created, script: .hebrew,
                                                          chapterRef: "Genesis 1"))
            XCTAssertEqual(popup.entries.map(\.reference), ["H1254"])
            XCTAssertEqual(popup.content?.searchTerm, "H1254",
                           "The entry does not offer Find all occurrences.")

            // Whether or not the KJV tags the word: the search goes by the original
            // words too. `et` is tagged in Genesis 1:1 and not in 1:7.
            for verse in [1, 7] {
                let object = try XCTUnwrap(
                    try words(verse, in: workspace).first { $0.strongs == ["H0853"] }
                )
                bible.openInterlinearWord(object)
                XCTAssertEqual(workspace.studyPopup?.content?.reference, "H853")
                XCTAssertEqual(workspace.studyPopup?.content?.searchTerm, "H853", "Genesis 1:\(verse)")
            }

            // "to them" is in no lexicon. The word is still worth its popup.
            let toThem = try words(28, in: workspace)[4]
            XCTAssertEqual(toThem.strongs, [])
            bible.openInterlinearWord(toThem)
            popup = try XCTUnwrap(workspace.studyPopup)
            XCTAssertEqual(popup.word?.word, toThem)
            XCTAssertEqual(popup.entries, [])
            XCTAssertNil(popup.content)
            XCTAssertEqual(popup.initial, 0)

            // So is one whose number the lexicon lacks. No word in the database is
            // like that, so this one is made up.
            bible.openInterlinearWord(InterlinearWord(
                id: 0, verse: 1, original: "אֵת", transliteration: "et", gloss: "<obj.>",
                strongs: ["H099999", "H0853"], parsing: nil
            ))
            popup = try XCTUnwrap(workspace.studyPopup)
            XCTAssertEqual(popup.entries.map(\.reference), ["H853"])

            // Two numbers, on the last, as for a KJV word.
            workspace.displayChapter("Psalms 106", polling: .bible, restore: .verse)
            let hallelujah = try words(1, in: workspace)[0]
            bible.openInterlinearWord(hallelujah)
            popup = try XCTUnwrap(workspace.studyPopup)
            XCTAssertEqual(popup.entries.map(\.reference), ["H1984", "H3050"])
            XCTAssertEqual(popup.entries.map(\.searchTerm), ["H1984", "H3050"])
            XCTAssertEqual(popup.initial, 1)

            // A word of a Psalm's title belongs to no verse.
            workspace.displayChapter("Psalms 3", polling: .bible, restore: .verse)
            bible.openInterlinearWord(try words(0, in: workspace)[0])
            XCTAssertEqual(workspace.studyPopup?.word?.word.verse, 0)
            XCTAssertEqual(workspace.studyPopup?.word?.chapterRef, "Psalms 3")
            XCTAssertEqual(workspace.studyPopup?.content?.searchTerm, "H4210")

            workspace.displayChapter("John 3", polling: .bible, restore: .verse)
            bible.openInterlinearWord(try words(16, in: workspace)[4])
            XCTAssertEqual(workspace.studyPopup?.word?.script, .greek)
            XCTAssertEqual(workspace.studyPopup?.entries.map(\.reference), ["G2316"])

            // A KJV word's popup has no original word over it.
            bible.handle(link: .strongsWord(numbers: ["G2316"]))
            XCTAssertNil(workspace.studyPopup?.word)
            workspace.studyPopup = nil
        }
    }

    /// A tapped original word flashes as a tapped KJV word does, and one tap
    /// flashes one word whichever line it was in.
    @MainActor
    func testATappedOriginalWordFlashesForTheSameTimeAsAKJVWord() async throws {
        let pane = ReaderPaneModel(mode: .bible)
        let word = { (id: Int) in
            InterlinearWord(id: id, verse: 1, original: "אֵת", transliteration: "", gloss: "",
                            strongs: [], parsing: nil)
        }
        pane.openInterlinearWord(word(3))
        XCTAssertNil(pane.flashedInterlinearWord, "There are no words on this page to tap.")

        pane.interlinear = InterlinearChapter(script: .hebrew, words: [1: [word(3), word(4)]])
        let started = ContinuousClock.now
        pane.openInterlinearWord(word(3))
        XCTAssertEqual(pane.flashedInterlinearWord, 3)
        let first = try XCTUnwrap(pane.strongsFlashTimer)
        pane.openInterlinearWord(word(4))
        await first.value
        XCTAssertEqual(pane.flashedInterlinearWord, 4,
                       "The first tap's timer ended the second tap's flash.")

        pane.flashStrongsWord(7)
        XCTAssertNil(pane.flashedInterlinearWord)
        pane.openInterlinearWord(word(3))
        XCTAssertNil(pane.flashedStrongsWord)

        await pane.strongsFlashTimer?.value
        XCTAssertNil(pane.flashedInterlinearWord, "The flash did not end.")
        XCTAssertGreaterThanOrEqual(ContinuousClock.now - started,
                                    ReaderPaneModel.strongsFlashDuration)
    }

    /// A Strong's result marks the original words that carry its number, for as
    /// long as it marks the KJV's.
    @MainActor
    func testAStrongsResultMarksTheOriginalWordsWithItsNumber() throws {
        withInterlinearOn { _, workspace in
            @MainActor func marked() -> [String] {
                let numbers = workspace.bible.searchHighlightStrongs
                return (workspace.bible.interlinear?.words[4] ?? [])
                    .filter { InterlinearText.isMarked($0, forSearch: numbers) }
                    .map(\.transliteration)
            }
            // As typed: the words carry the number with its leading zero.
            workspace.openSearchResult(
                "Psalms 10:4", module: BundledModules.bible, terms: [],
                strongsNumbers: PSSearchQuery.strongsTokens(fromUserInput: "H430"), mode: .bible
            )
            workspace.redisplay(pane: .bible, restore: .verse)
            XCTAssertEqual(marked(), ["elohim"])

            // The same ways out as the KJV's marks: another chapter, or a result
            // of another kind in the same one.
            workspace.openSearchResult(
                "Psalms 10:4", module: BundledModules.bible, terms: ["God"],
                strongsNumbers: [], mode: .bible
            )
            XCTAssertEqual(marked(), [])
            workspace.highlightSearchTerms(
                [], strongsNumbers: PSSearchQuery.strongsTokens(fromUserInput: "H430"), mode: .bible
            )
            XCTAssertEqual(marked(), ["elohim"])
            workspace.nextChapter()
            XCTAssertEqual(workspace.bible.searchHighlightStrongs, [])
            XCTAssertEqual(marked(), [])
        }
    }

    /// Copy Hebrew and Copy Greek are offered while the words are shown, and copy
    /// the verse the menu was opened on.
    @MainActor
    func testTheVerseMenuCopiesTheOriginalOnlyWhileItIsShown() throws {
        try withInterlinearOn { standard, workspace in
            workspace.displayChapter("Genesis 1", polling: .bible, restore: .verse)
            let menu = VerseMenuTarget(verse: 1, chapterRef: "Genesis 1")
            let hebrew = try XCTUnwrap(workspace.originalText(for: menu))
            XCTAssertEqual(hebrew.script, .hebrew)
            XCTAssertEqual(
                hebrew.text,
                "בְּרֵאשִׁ֖ית בָּרָ֣א אֱלֹהִ֑ים אֵ֥ת הַשָּׁמַ֖יִם וְאֵ֥ת הָאָֽרֶץ׃\nGenesis 1:1"
            )

            workspace.displayChapter("John 11", polling: .bible, restore: .verse)
            let greek = try XCTUnwrap(
                workspace.originalText(for: VerseMenuTarget(verse: 35, chapterRef: "John 11"))
            )
            XCTAssertEqual(greek.script, .greek)
            XCTAssertEqual(greek.text, "ἐδάκρυσεν ὁ Ἰησοῦς.\nJohn 11:35")

            standard.set(false, forKey: standard.psModuleKey(
                Defaults.interlinearPreference, BundledModules.bible
            ))
            workspace.redisplay(pane: .bible, restore: .verse)
            XCTAssertNil(workspace.originalText(for: VerseMenuTarget(verse: 35, chapterRef: "John 11")))
        }
    }

    // MARK: Paging

    /// Paging replaces the scroll view and persists the top of the new chapter.
    ///
    /// The persist is the half that is easy to lose. A scroll view that starts at
    /// the top publishes no offset change and no new topmost verse, so nothing
    /// else writes these keys — and they hold the position in the chapter being
    /// LEFT (`setToPreviousChapter` even writes the destination's last verse). Left
    /// alone, a relaunch restores the old offset in the new chapter and a display
    /// toggle jumps to the old verse.
    @MainActor
    func testPagingStartsANewScrollSurfaceAtThePersistedTopOfTheChapter() {
        withPreservedPanePositionKeys { standard, scrollKey in
            standard.set("2289", forKey: scrollKey)
            standard.set("31", forKey: Defaults.bibleVersePosition)
            let pane = ReaderPaneModel(mode: .bible)
            let surface = pane.scrollSurface

            pane.pendingRestore = .chapterStart
            pane.applyPendingWork()

            XCTAssertEqual(pane.scrollSurface, surface + 1,
                           "Paging kept the scroll view of the chapter being left.")
            XCTAssertEqual(standard.string(forKey: scrollKey), "0")
            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "1")

            // Every other restore keeps its scroll view: replacing it on a display
            // toggle or a font change would flash and drop the scroll in flight.
            for restore: ReaderPaneModel.PaneRestore in [.none, .verse(3), .offset(120)] {
                pane.pendingRestore = restore
                pane.applyPendingWork()
            }
            XCTAssertEqual(pane.scrollSurface, surface + 1)
        }
    }

    /// `displayChapter`'s `.none` is paging, and paging is what asks for the new
    /// scroll surface — on the pane it renders now and on the one it defers into.
    @MainActor
    func testPagingDefersAChapterStartIntoTheOtherPane() {
        withPreservedReadingKeys { standard in
            let workspace = ReadingWorkspaceModel()
            let surface = workspace.bible.scrollSurface

            workspace.displayChapter("Genesis 2", polling: .bible, restore: .none)

            XCTAssertEqual(workspace.bible.scrollSurface, surface + 1)
            XCTAssertEqual(workspace.commentary.pendingRestore, .chapterStart)
            XCTAssertEqual(standard.string(forKey: "bibleScrollPosition"), "0")
            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "1")
        }
    }

    /// Everything a page turn through the workspace writes: the reference and
    /// both panes' positions.
    private func withPreservedReadingKeys(_ body: (UserDefaults) -> Void) {
        withPreservedReadingKeysRethrowing(body)
    }

    /// `withPreservedReadingKeys`, for a body that throws.
    private func withPreservedReadingKeysRethrowing(
        _ body: (UserDefaults) throws -> Void
    ) rethrows {
        let standard = UserDefaults.standard
        let keys = [Defaults.lastRef, Defaults.bibleVersePosition,
                    Defaults.commentaryVersePosition,
                    "bibleScrollPosition", "commentaryScrollPosition"]
        let saved = keys.map { standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value {
                    standard.set(value, forKey: key)
                } else {
                    standard.removeObject(forKey: key)
                }
            }
        }
        try body(standard)
    }

    /// The chapter the commentary pane renders for `ref`, built the way the pane
    /// builds it: what a test compares the pane's document against to say WHICH
    /// chapter it is showing.
    @MainActor
    private func commentaryChapter(_ ref: String) throws -> ChapterDocument {
        let module = try XCTUnwrap(PSModuleController.default()?.primaryCommentaryName)
        let document = try XCTUnwrap(PSContentReader.shared.chapterDocument(
            module: module, ref: ref, kind: .commentary
        ))
        XCTAssertFalse(document.verses.isEmpty, "No commentary text for \(ref).")
        return document
    }

    /// A chapter load renders the pane it polls and defers into the other, and a
    /// deferral is drained when its pane APPEARS — which a pane already on screen
    /// never does.
    ///
    /// A bookmark edit in the Library is such a load: it re-renders the Bible
    /// whichever pane is showing. Made while the commentary was up, it left the
    /// commentary owing the chapter it was already on, and paging on did not
    /// clear that. The next Bible → commentary switch then rendered the OLD
    /// chapter and wrote it back to `lastRef`, under a Bible pane still showing
    /// the new one — where Add Bookmark saved the wrong chapter.
    @MainActor
    func testARedisplayOfTheHiddenPaneLeavesNoDeferralOnThePaneOnScreen() throws {
        let john4 = try commentaryChapter("John 4")
        withPreservedReadingKeys { standard in
            standard.set("John 3", forKey: Defaults.lastRef)
            let workspace = ReadingWorkspaceModel()
            workspace.displayChapter("John 3", polling: .bible, restore: .scroll)
            workspace.mode = .commentary
            XCTAssertNil(workspace.commentary.refToShow)

            // What `bookmarksChanged` runs, here with the commentary showing.
            workspace.displayChapter("John 3", polling: .bible, restore: .scroll)
            XCTAssertNil(workspace.commentary.refToShow,
                         "The pane on screen was left owing a render nothing will ask for.")
            XCTAssertNil(workspace.commentary.pendingRestore)

            workspace.nextChapter()
            workspace.mode = .bible
            workspace.mode = .commentary
            XCTAssertEqual(standard.string(forKey: Defaults.lastRef), "John 4",
                           "Switching back to the commentary returned the reader to "
                               + "the chapter it had paged away from.")
            XCTAssertTrue(workspace.commentary.document == john4,
                          "The commentary is not showing the chapter it paged to.")
        }
    }

    /// The other half: a pane that renders drops whatever it had deferred. The
    /// render is the newer instruction, and a deferral left behind it is replayed
    /// over it at the next switch.
    @MainActor
    func testRenderingAPaneDropsWhateverItHadDeferred() {
        withPreservedReadingKeys { standard in
            standard.set("John 3", forKey: Defaults.lastRef)
            let workspace = ReadingWorkspaceModel()
            workspace.mode = .commentary
            workspace.commentary.refToShow = "John 3"
            workspace.commentary.pendingRestore = .offset(800)

            workspace.nextChapter()

            XCTAssertEqual(standard.string(forKey: Defaults.lastRef), "John 4")
            XCTAssertNil(workspace.commentary.refToShow,
                         "The commentary paged to John 4 and still owes John 3.")
            XCTAssertNil(workspace.commentary.pendingRestore)
        }
    }

    /// The same trap from a reset. `resetPreferences()` posts
    /// `.redisplayPrimaryBible` whichever pane is showing; on a warm resume into
    /// the commentary that rendered the hidden Bible and left the commentary on
    /// the old chapter, under a "Genesis 1" title.
    @MainActor
    func testAResetWhileTheCommentaryShowsRerendersTheCommentary() throws {
        let genesis1 = try commentaryChapter("Genesis 1")
        withPreservedReadingKeys { standard in
            standard.set("John 3", forKey: Defaults.lastRef)
            let workspace = ReadingWorkspaceModel()
            workspace.displayChapter("John 3", polling: .bible, restore: .scroll)
            workspace.mode = .commentary

            // The reset: `lastRef` falls back to Genesis 1, and this call is the
            // `.redisplayPrimaryBible` observer's body.
            standard.set("Genesis 1", forKey: Defaults.lastRef)
            workspace.redisplay(pane: .bible, restore: .verse)

            XCTAssertNil(workspace.commentary.refToShow)
            XCTAssertTrue(workspace.commentary.document == genesis1,
                          "The commentary on screen kept the chapter from before the reset.")
        }
    }

    /// A page turn owed to the pane that is not on screen is settled in that
    /// pane's keys when it is deferred, and is still a page turn when it drains.
    ///
    /// Only the rendered pane used to write verse 1 / offset 0. The other pane's
    /// keys went on describing the chapter it last showed, and every later load
    /// rebuilt its deferral from them: a display toggle or a font change turned
    /// the owed chapter start into the old chapter's verse, a bookmark add into
    /// the old chapter's offset, and a relaunch read that offset straight back.
    @MainActor
    func testADeferredPageTurnSurvivesARedisplay() {
        withPreservedReadingKeys { standard in
            standard.set("Genesis 1", forKey: Defaults.lastRef)
            standard.set("20", forKey: Defaults.commentaryVersePosition)
            standard.set("4000", forKey: "commentaryScrollPosition")
            let workspace = ReadingWorkspaceModel()

            workspace.nextChapter()
            XCTAssertEqual(standard.string(forKey: Defaults.commentaryVersePosition), "1",
                           "The commentary's verse is still the one in the chapter being left.")
            XCTAssertEqual(standard.string(forKey: "commentaryScrollPosition"), "0",
                           "A relaunch would open the new chapter at the old one's offset.")

            // Paging BACK needs no earlier visit to the commentary to go wrong:
            // `setToPreviousChapter` writes the destination's LAST verse into the
            // commentary's key itself.
            workspace.previousChapter()
            XCTAssertEqual(standard.string(forKey: Defaults.commentaryVersePosition), "1")

            // A display toggle or a font change...
            workspace.redisplay(pane: .bible, restore: .verse)
            XCTAssertEqual(workspace.commentary.pendingRestore, .chapterStart)
            // ...and a bookmark added from the verse menu.
            workspace.redisplayAfterBookmarksChange()
            XCTAssertEqual(workspace.commentary.pendingRestore, .chapterStart)

            let surface = workspace.commentary.scrollSurface
            workspace.mode = .commentary
            XCTAssertEqual(workspace.commentary.scrollSurface, surface + 1,
                           "The page turn drained as something other than a chapter start.")
            XCTAssertNil(workspace.commentary.pendingRestore)
        }
    }

    /// The mirror: paging in the commentary owes the BIBLE a chapter start.
    ///
    /// Its offset key is what a relaunch restores (the app always relaunches into
    /// the Bible), and a Library bookmark edit used to render the hidden Bible
    /// there and then at that old offset, throwing the owed page turn away. The
    /// edit now re-renders the pane on screen and leaves the Bible what it owes.
    @MainActor
    func testPagingFromTheCommentaryLeavesTheBibleAtTheChapterStart() {
        withPreservedReadingKeys { standard in
            standard.set("John 3", forKey: Defaults.lastRef)
            standard.set("20", forKey: Defaults.bibleVersePosition)
            standard.set("1500", forKey: "bibleScrollPosition")
            let workspace = ReadingWorkspaceModel()
            workspace.mode = .commentary

            workspace.nextChapter()
            XCTAssertEqual(standard.string(forKey: "bibleScrollPosition"), "0",
                           "A relaunch would open John 4 at John 3's offset.")

            // A render re-reads the font size, which is how this tells that one ran:
            // the document it builds is equal to the one it replaces, and an
            // `@Observable` property set to an equal value notifies nobody.
            let fontSize = standard.object(forKey: Defaults.fontSizePreference)
            defer {
                if let fontSize {
                    standard.set(fontSize, forKey: Defaults.fontSizePreference)
                } else {
                    standard.removeObject(forKey: Defaults.fontSizePreference)
                }
            }
            let probe = Int(workspace.commentary.textStyle.fontSize) + 3
            standard.set(probe, forKey: Defaults.fontSizePreference)

            workspace.redisplayAfterBookmarksChange()
            XCTAssertEqual(workspace.bible.pendingRestore, .chapterStart,
                           "A bookmark edit spent the Bible's page turn while it was hidden.")
            XCTAssertEqual(
                PSModuleController.createRefString(workspace.bible.refToShow), "John 4"
            )
            // The pane on screen is polled in the Bible's place, so the edit still
            // goes through `displayChapter` and something is rendered. It has
            // nothing new to draw there: a commentary row carries no bookmark
            // colour (the builder looks one up for a Bible only). So this pins
            // that the render ran, not that the commentary shows the edit.
            XCTAssertEqual(workspace.commentary.textStyle.fontSize, CGFloat(probe),
                           "The bookmark edit re-rendered neither pane.")

            // The keep rule is for a restore that names no verse. A commentary
            // route writes the Bible's verse too (`ReadingStateStore.persist`), and
            // that verse has to win over the owed chapter start: draining
            // `.chapterStart` would persist verse 1 over it.
            standard.set("16", forKey: Defaults.bibleVersePosition)
            workspace.redisplay(pane: .commentary, restore: .verse)
            XCTAssertEqual(workspace.bible.pendingRestore, .verse(16))
        }
    }

    /// A chapter start replaces a verse scroll that was armed before it.
    ///
    /// A `.verse` load arms `verseToShow` on both panes, and the deferred pane's
    /// copy is spent by the `.verse` restore it drains with. Draining a kept
    /// `.chapterStart` instead left it armed, and the next time the pane appeared
    /// with nothing owed it scrolled to that verse.
    @MainActor
    func testAChapterStartDisarmsAVerseScrollArmedBeforeIt() {
        withPreservedPanePositionKeys { standard, scrollKey in
            let pane = ReaderPaneModel(mode: .bible)
            pane.setVerseToShow(7)
            pane.pendingRestore = .chapterStart
            pane.applyPendingWork()

            // The reader scrolls on into the chapter...
            let resting = ReaderScrollSample(
                offset: 700, contentHeight: 2138, containerHeight: 675
            )
            pane.scrollOffsetChanged(resting, from: pane.scrollSurface)
            pane.topmostVerseChanged(9, from: pane.scrollSurface)
            // ...and the pane appears again with nothing owed.
            pane.applyPendingWork()

            // A scroll to verse 7 resets where the pane thinks it is, so the same
            // resting offset then reads as a move and is persisted against verse 7.
            pane.scrollOffsetChanged(resting, from: pane.scrollSurface)
            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "9",
                           "A verse scroll armed before the page turn ran after it.")
            XCTAssertEqual(standard.string(forKey: scrollKey), "700")
        }
    }

    /// A bookmark add re-renders the Bible at its scroll OFFSET, and used to hand
    /// the other pane an offset as well — its own key, which describes whatever
    /// chapter that pane last showed — over the verse it had been sent to in
    /// this one.
    @MainActor
    func testABookmarkChangeKeepsTheVerseADeferredPaneWasSentTo() {
        withPreservedReadingKeys { standard in
            standard.set("Genesis 1", forKey: Defaults.lastRef)
            standard.set("4000", forKey: "commentaryScrollPosition")
            let workspace = ReadingWorkspaceModel()

            workspace.selectReference(bookName: "John", chapter: 3, verse: 16)
            XCTAssertEqual(workspace.commentary.pendingRestore, .verse(16))

            workspace.redisplayAfterBookmarksChange()
            XCTAssertEqual(workspace.commentary.pendingRestore, .verse(16),
                           "The commentary will open John 3 at Genesis 1's offset.")

            // A pane that has never been shown has no offset key at all, and "no
            // position" says no more about this chapter than another one's offset.
            standard.removeObject(forKey: "commentaryScrollPosition")
            workspace.redisplayAfterBookmarksChange()
            XCTAssertEqual(workspace.commentary.pendingRestore, .verse(16),
                           "The commentary will open John 3 at the top, not at the verse.")
        }
    }

    /// A verse a pane was sent to does not outlive the load that sent it there.
    ///
    /// A `.verse` load arms a scroll to that verse on BOTH panes, and the pane
    /// that is not on screen spent it only by draining as that verse. Pick
    /// Romans 8:16, page on, and the commentary opened Romans 9 at the top with
    /// verse 16 still armed: the next Bible → commentary switch, with nothing
    /// navigated in between, scrolled it there and saved verse 16 over the one
    /// the reader had read down to. The same the other way round.
    ///
    /// The stale scroll shows in the persisted verse. It resets where the pane
    /// believes it is, so the next scroll report is saved against that verse.
    @MainActor
    func testASupersededVerseRestoreDoesNotFireOnALaterPaneSwitch() {
        let sample = { (y: CGFloat) in
            ReaderScrollSample(offset: y, contentHeight: 4000, containerHeight: 675)
        }
        // Picked and paged in one pane, read in the other — both ways round.
        for reading in [ReadingMode.commentary, .bible] {
            let picking: ReadingMode = reading == .bible ? .commentary : .bible
            let verseKey = reading == .bible
                ? Defaults.bibleVersePosition
                : Defaults.commentaryVersePosition
            withPreservedReadingKeys { standard in
                standard.set("Romans 7", forKey: Defaults.lastRef)
                let workspace = ReadingWorkspaceModel()
                workspace.mode = picking
                workspace.selectReference(bookName: "Romans", chapter: 8, verse: 16)
                workspace.nextChapter()
                XCTAssertEqual(standard.string(forKey: Defaults.lastRef), "Romans 9")

                workspace.mode = reading
                let pane = workspace.activePane
                pane.topmostVerseChanged(25, from: pane.scrollSurface)
                pane.scrollOffsetChanged(sample(1900), from: pane.scrollSurface)
                XCTAssertEqual(standard.string(forKey: verseKey), "25")

                // A look at the other pane and straight back; then the rows settle.
                workspace.mode = picking
                workspace.mode = reading
                pane.scrollOffsetChanged(sample(1903), from: pane.scrollSurface)
                XCTAssertEqual(standard.string(forKey: verseKey), "25",
                               "Coming back to the \(reading) pane scrolled it to the "
                                   + "verse picked a chapter ago.")
            }
        }
    }

    /// Whatever a pane drains supersedes a verse scroll armed before it — an
    /// offset as much as a verse or a chapter start, and with a chapter owed or
    /// without.
    ///
    /// Only `.verse` and `.chapterStart` spend the armed verse themselves. An
    /// offset drained over it left it armed, and the next time the pane appeared
    /// with nothing owed it scrolled there. `deferRender` no longer hands a pane
    /// an offset over a verse it was sent to, so no load builds this pair today;
    /// the drain is where the rule belongs all the same, or the next producer
    /// of one brings the jump back.
    @MainActor
    func testADrainedOffsetDisarmsAVerseScrollArmedBeforeIt() {
        let sample = { (y: CGFloat) in
            ReaderScrollSample(offset: y, contentHeight: 4000, containerHeight: 675)
        }
        for owedChapter in [nil, "John 3"] as [String?] {
            withPreservedReadingKeys { standard in
                // Verse 1 is restored by its offset in either layout.
                standard.set("1", forKey: Defaults.bibleVersePosition)
                let pane = ReaderPaneModel(mode: .bible)
                pane.setVerseToShow(5)
                pane.refToShow = owedChapter
                pane.pendingRestore = .offset(400)
                pane.applyPendingWork()
                pane.scrollOffsetChanged(sample(400), from: pane.scrollSurface)

                // The reader scrolls on into the chapter...
                pane.topmostVerseChanged(30, from: pane.scrollSurface)
                pane.scrollOffsetChanged(sample(2600), from: pane.scrollSurface)
                // ...and the pane appears again with nothing owed.
                pane.applyPendingWork()

                pane.scrollOffsetChanged(sample(2603), from: pane.scrollSurface)
                XCTAssertEqual(
                    standard.string(forKey: Defaults.bibleVersePosition), "30",
                    "A verse scroll armed before the drain ran after it "
                        + "(chapter owed: \(owedChapter ?? "none"))."
                )
                XCTAssertEqual(standard.string(forKey: "bibleScrollPosition"), "2603")
            }
        }
    }

    /// Paging restores no position on EITHER pane, so it disarms a verse scroll
    /// on both — not only on the pane that is on screen.
    ///
    /// The other pane usually spends its own by draining the chapter start it is
    /// handed. It does not have to drain: a load that polls it renders it where
    /// it stands, at its offset, and an offset leaves an armed verse alone. Here
    /// the Bible was sent to Romans 8:16 while the commentary showed, the reader
    /// paged on, and the Bible was then rendered in place — after which showing
    /// it scrolled Romans 9 to verse 16. (A bookmark edit was that load. It now
    /// leaves a Bible that owes a render alone, so nothing polls one today.)
    @MainActor
    func testPagingDisarmsAPendingVerseOnBothPanes() {
        withPreservedReadingKeys { standard in
            standard.set("Romans 7", forKey: Defaults.lastRef)
            // The top. "0" beside a later verse is that verse.
            standard.set("0", forKey: "bibleScrollPosition")
            standard.set("1", forKey: Defaults.bibleVersePosition)
            let workspace = ReadingWorkspaceModel()
            workspace.displayChapter("Romans 7", polling: .bible, restore: .scroll)
            workspace.mode = .commentary

            workspace.selectReference(bookName: "Romans", chapter: 8, verse: 16)
            workspace.nextChapter()
            workspace.displayChapter("Romans 9", polling: .bible, restore: .scroll)

            workspace.mode = .bible
            workspace.bible.scrollOffsetChanged(
                ReaderScrollSample(offset: 300, contentHeight: 4000, containerHeight: 675),
                from: workspace.bible.scrollSurface
            )
            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "1",
                           "Showing the Bible scrolled the chapter paged to back to "
                               + "the verse picked in the one before it.")
        }
    }

    /// Picking a verse in the chapter already open reaches a pane that has not
    /// rendered that chapter yet.
    ///
    /// The picker's same-chapter path scrolled both panes. In the Bible the
    /// commentary almost always still OWES the chapter — every Bible load defers
    /// into it, launch included — so the scroll moved a document about to be
    /// replaced, and the commentary then opened wherever its old deferral said,
    /// under a title naming the picked verse. Neither verse key was written
    /// either, unlike a pick in any other chapter.
    @MainActor
    func testPickingAVerseInTheOpenChapterReachesThePaneThatHasNotRenderedIt() {
        withPreservedReadingKeys { standard in
            standard.set("John 3", forKey: Defaults.lastRef)
            standard.set("4", forKey: Defaults.bibleVersePosition)
            standard.set("9", forKey: Defaults.commentaryVersePosition)
            standard.set("700", forKey: "commentaryScrollPosition")
            let workspace = ReadingWorkspaceModel()
            // What launch does.
            workspace.displayChapter("John 3", polling: .bible, restore: .scroll)
            XCTAssertEqual(workspace.commentary.pendingRestore, .offset(700))

            workspace.selectReference(bookName: "John", chapter: 3, verse: 16)

            XCTAssertEqual(workspace.commentary.pendingRestore, .verse(16),
                           "The commentary will open John 3 where it was last left, "
                               + "not at the verse picked.")
            XCTAssertNotNil(workspace.commentary.refToShow)
            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "16")
            XCTAssertEqual(standard.string(forKey: Defaults.commentaryVersePosition), "16")

            // A page turn the pane still owes IS the top of the chapter, and stays
            // one: picking verse 1 is no reason to open it on the old scroll view.
            workspace.nextChapter()
            workspace.selectReference(bookName: "John", chapter: 4, verse: 1)
            XCTAssertEqual(workspace.commentary.pendingRestore, .chapterStart)
        }
    }

    /// A highlight on each pane, as two search results opened one after the other
    /// in the two modules leave them.
    @MainActor
    private func highlightBothPanes(of workspace: ReadingWorkspaceModel) {
        workspace.highlightSearchTerms(["Noah"], mode: .bible)
        workspace.highlightSearchTerms(["grace"], mode: .commentary)
    }

    /// A search result's highlight belongs to the chapter the result was opened
    /// in, and ends on every way of leaving it — in BOTH panes.
    ///
    /// Paging was the only exit that ended it, and only on the pane showing. A
    /// jump from the reference picker, a bookmark, a history row or a `sword://`
    /// link carried the terms into the chapter it opened, where every occurrence
    /// was jacketed in yellow, and so did each jump after it, until a page turn in
    /// that same pane or a relaunch. The pane NOT showing kept its terms through
    /// a page turn too, and drew the new chapter with them when it was next shown.
    @MainActor
    func testLeavingASearchResultsChapterEndsItsHighlightInBothPanes() {
        withPreservedReadingKeys { standard in
            standard.set("Genesis 5", forKey: Defaults.lastRef)
            let workspace = ReadingWorkspaceModel()
            // What launch does: the Bible renders, the commentary owes the chapter.
            workspace.displayChapter("Genesis 5", polling: .bible, restore: .scroll)

            // A verse picked in the SAME chapter is a scroll, and keeps it.
            highlightBothPanes(of: workspace)
            workspace.selectReference(bookName: "Genesis", chapter: 5, verse: 29)
            XCTAssertEqual(workspace.bible.searchHighlightTerms, ["Noah"])
            XCTAssertEqual(workspace.commentary.searchHighlightTerms, ["grace"])

            // The reference picker, to another chapter.
            workspace.selectReference(bookName: "Genesis", chapter: 9, verse: 1)
            XCTAssertEqual(standard.string(forKey: Defaults.lastRef), "Genesis 9")
            XCTAssertEqual(workspace.bible.searchHighlightTerms, [],
                           "The highlight followed the reference picker into "
                               + "another chapter.")
            XCTAssertEqual(workspace.bible.textStyle.highlightTerms, [],
                           "The chapter the picker opened was drawn with the "
                               + "result's terms.")
            XCTAssertEqual(workspace.commentary.searchHighlightTerms, [],
                           "The pane not showing kept its highlight for the "
                               + "chapter the picker opened.")

            // A page turn in the Bible ends the commentary's as well...
            highlightBothPanes(of: workspace)
            workspace.nextChapter()
            XCTAssertEqual(workspace.bible.searchHighlightTerms, [])
            XCTAssertEqual(workspace.commentary.searchHighlightTerms, [],
                           "Paging the Bible left the commentary's highlight "
                               + "for the chapter it follows to.")

            // ...and one in the commentary ends the Bible's, which then draws the
            // chapter it was owed without it.
            workspace.mode = .commentary
            highlightBothPanes(of: workspace)
            workspace.nextChapter()
            XCTAssertEqual(workspace.bible.searchHighlightTerms, [],
                           "Paging the commentary left the Bible's highlight "
                               + "for the chapter it follows to.")
            workspace.mode = .bible
            XCTAssertEqual(standard.string(forKey: Defaults.lastRef), "Genesis 11")
            XCTAssertEqual(workspace.bible.textStyle.highlightTerms, [],
                           "The Bible drew the chapter paged to in the "
                               + "commentary with its old result's terms.")

            // An inbound route: a bookmark, a history row, a `sword://` link.
            highlightBothPanes(of: workspace)
            workspace.showRoutedMode(.bible)
            XCTAssertEqual(workspace.bible.searchHighlightTerms, [],
                           "The highlight followed a routed open.")
            XCTAssertEqual(workspace.commentary.searchHighlightTerms, [],
                           "The pane not showing kept its highlight through a "
                               + "routed open.")
        }
    }

    /// Opening a search result ends whatever highlight was showing and THEN puts
    /// the result's own terms on — in that order, which is why the hand-off is
    /// one model method and not two calls at the call site.
    ///
    /// A search result opens through the same route as a bookmark, and the route
    /// ends the highlight in both panes. Terms assigned before the open are wiped
    /// by it, and nothing else fails: the result just opens unhighlighted, as it
    /// did for every release in which the highlighter had no caller at all.
    @MainActor
    func testASearchResultsTermsGoOnAfterTheOpenThatEndsThePreviousHighlight() {
        withSearchResultRoute { standard, workspace in
            // An older result, opened in the commentary.
            workspace.highlightSearchTerms(["grace"], mode: .commentary)
            // A whole word and a word Fuzzy ran as a prefix: how a term was
            // matched has to arrive with it.
            let terms: [SearchHighlightTerm] = [
                "Noah", SearchHighlightTerm("comf", matchesPrefix: true),
            ]
            workspace.openSearchResult(
                "Genesis 5:29",
                module: BundledModules.bible,
                terms: terms,
                strongsNumbers: [],
                mode: .bible
            )

            XCTAssertEqual(standard.string(forKey: Defaults.lastRef), "Genesis 5")
            XCTAssertEqual(workspace.bible.searchHighlightTerms, terms,
                           "The open wiped the terms of the result it was opening.")
            XCTAssertEqual(workspace.bible.textStyle.highlightTerms, terms,
                           "The result's chapter is drawn without its terms.")
            XCTAssertNotEqual(workspace.bible.textStyle.highlightTerms, ["Noah", "comf"],
                              "A fuzzy term reached the reader as a whole word.")
            XCTAssertEqual(workspace.commentary.searchHighlightTerms, [],
                           "An older result's terms outlived the open of a new one.")

            // The same route without terms — a bookmark — ends it again.
            workspace.openLibraryReference("Romans 8:28", module: nil)
            XCTAssertEqual(standard.string(forKey: Defaults.lastRef), "Romans 8")
            XCTAssertEqual(workspace.bible.searchHighlightTerms, [],
                           "The highlight followed a bookmark into another chapter.")
        }
    }

    /// A workspace whose routes open, as a search result's do: a session marked
    /// ready, with a library that records no history, and `John 3` as the place
    /// it starts from. The reading keys and `lastBible` (the route loads the
    /// module it names) are put back afterwards.
    ///
    /// A route posts `redisplayPrimaryBible` on the shared centre, so the host
    /// app's own reader follows every one of them. With the keys back, this
    /// returns it to the chapter they name: left where the routes went, it goes
    /// on saving its scroll position from there, against a `lastRef` that says
    /// otherwise.
    @MainActor
    private func withSearchResultRoute(
        _ body: (UserDefaults, ReadingWorkspaceModel) throws -> Void
    ) rethrows {
        try withIsolatedRoute { standard, _, workspace in try body(standard, workspace) }
    }

    /// A session that can open links, and writes its history and its words to the
    /// test's own defaults and not the app's.
    @MainActor
    private func withIsolatedRoute(
        _ body: (UserDefaults, AppSession, ReadingWorkspaceModel) throws -> Void
    ) rethrows {
        try withPreservedReadingKeysRethrowing { standard in
            let lastBible = standard.object(forKey: Defaults.lastBible)
            defer {
                if let lastBible {
                    standard.set(lastBible, forKey: Defaults.lastBible)
                } else {
                    standard.removeObject(forKey: Defaults.lastBible)
                }
            }
            standard.set("John 3", forKey: Defaults.lastRef)
            let library = LibraryModel(
                bookmarkStore: BookmarkStore(
                    rootProvider: { PSBookmarkFolder() },
                    save: { true },
                    notificationCenter: NotificationCenter()
                ),
                // No module to record against, so the route writes no history.
                historyStore: HistoryStore(
                    defaults: defaults,
                    cloudStore: HistoryCloudStoreStub(),
                    notificationCenter: NotificationCenter(),
                    moduleNameProvider: { _ in nil }
                ),
                notificationCenter: NotificationCenter()
            )
            let session = AppSession(
                library: library,
                dictionary: DictionaryModel(store: DictionaryStore(
                    defaults: defaults, moduleProvider: { nil }, moduleLoader: { _ in }
                )),
                dismissKeyboard: {}
            )
            let workspace = ReadingWorkspaceModel(session: session)
            // Marks the session ready. Until then `open` only parks the URL.
            session.replayPendingURL()
            try body(standard, session, workspace)
        }
        NotificationCenter.default.post(name: .redisplayPrimaryBible, object: nil)
    }

    /// A Strong's search result opens with the words its number tags marked,
    /// throughout the chapter it opens, each where it stands — and the chapter
    /// it opens is the only one.
    ///
    /// A Strong's search has no terms (the match is a lemma), so the result's
    /// chapter used to open with nothing marked at all, while its row in Search
    /// had the word marked (issue #13). The numbers go on after the open, as a
    /// text search's terms do, and end by the same ways out.
    @MainActor
    func testAStrongsResultMarksTheWordsItsNumberTagsInTheChapterItOpens() throws {
        withSearchResultRoute { standard, workspace in
            let numbers = PSSearchQuery.strongsTokens(fromUserInput: "H430")
            // A text result's terms showing in the commentary, ended by the open.
            workspace.highlightSearchTerms(["grace"], mode: .commentary)
            workspace.openSearchResult(
                "Psalms 10:4",
                module: BundledModules.bible,
                terms: [],
                strongsNumbers: numbers,
                mode: .bible
            )
            XCTAssertEqual(standard.string(forKey: Defaults.lastRef), "Psalms 10")
            XCTAssertEqual(workspace.bible.searchHighlightStrongs, numbers,
                           "The open wiped the numbers of the result it was opening.")
            XCTAssertEqual(workspace.commentary.searchHighlightTerms, [])

            /// The verses with a mark, and what verse 4 draws, with what is
            /// jacketed in brackets.
            @MainActor func marks() -> (verses: [Int], verse4: String) {
                let document = workspace.bible.document
                let verse4 = document.verses.first { $0.number == 4 }.map { verse in
                    let text = ChapterTextRenderer.text(
                        for: verse, style: workspace.bible.textStyle)
                    return text.runs.map { run in
                        let piece = String(text[run.range].characters)
                        return run.backgroundColor == .yellow ? "[\(piece)]" : piece
                    }.joined()
                } ?? ""
                return (document.verses.filter { !$0.strongsMarks.isEmpty }.map(\.number),
                        verse4)
            }

            // Every verse of Psalm 10 whose words the number tags, and no other.
            let maps = PSContentReader.shared.wordMaps(module: BundledModules.bible,
                                                       ref: "Psalms 10")
            let tagged = maps.filter { _, map in
                PSWordMapLine.lines(in: map).contains {
                    $0.isTagged(withAnyOf: Set(numbers))
                }
            }.keys.sorted()
            XCTAssertTrue(tagged.contains(4))
            XCTAssertGreaterThan(tagged.count, 1)
            XCTAssertEqual(marks().verses, tagged)
            // In the verse opened, the God the number tags — not the supplied
            // one before it — whether or not Strong's numbers are shown.
            XCTAssertTrue(marks().verse4.contains("God: [God]"), marks().verse4)
            XCTAssertFalse(marks().verse4.contains("[God]:"), marks().verse4)

            // The same chapter drawn again keeps them.
            workspace.redisplay(pane: .bible, restore: .verse)
            XCTAssertEqual(marks().verses, tagged,
                           "A redisplay of the result's chapter lost its marks.")

            // A page turn ends them, in the pane and in the chapter it draws.
            workspace.nextChapter()
            XCTAssertEqual(standard.string(forKey: Defaults.lastRef), "Psalms 11")
            XCTAssertEqual(workspace.bible.searchHighlightStrongs, [])
            XCTAssertEqual(marks().verses, [],
                           "The marks followed a page turn into another chapter.")

            // Opened from another chapter, the route renders the result's
            // chapter by its `redisplayPrimaryBible` post, which this
            // workspace (never started) does not observe: as its observer
            // would. That render comes after the numbers, and marks with them.
            workspace.openSearchResult(
                "Psalms 10:4", module: BundledModules.bible,
                terms: [], strongsNumbers: numbers, mode: .bible)
            workspace.redisplay(pane: .bible, restore: .verse)
            XCTAssertEqual(marks().verses, tagged,
                           "The chapter rendered after the numbers went on is unmarked.")

            // A text result opened after a Strong's one carries no numbers.
            workspace.openSearchResult(
                "Genesis 1:1", module: BundledModules.bible,
                terms: ["God"], strongsNumbers: [], mode: .bible)
            XCTAssertEqual(workspace.bible.searchHighlightStrongs, [])
            XCTAssertEqual(marks().verses, [])
            XCTAssertEqual(workspace.bible.textStyle.highlightTerms, ["God"])
        }
    }

    /// Underlined Words draws the chapter with no Strong's markers and links
    /// every word they tag to its numbers, with a Strong's search's marks on
    /// top; Invisible links the same words with no underline, and is what a
    /// reader who has never chosen gets; Numbers puts the markers back and
    /// takes the links off.
    ///
    /// The pane reads the choice at every render (`annotatingStrongs`), from
    /// `UserDefaults.standard` as the reader does, so the three keys are put
    /// back as they were: all three, or a stored invisible key left behind
    /// turns the host's reader from the default to Off.
    @MainActor
    func testUnderlinedWordsHideTheNumbersAndLinkTheWords() throws {
        withSearchResultRoute { standard, workspace in
            let module = BundledModules.bible
            let keys = [Defaults.strongsPreference, Defaults.strongsUnderlinePreference,
                        Defaults.strongsInvisiblePreference]
                .map { standard.psModuleKey($0, module) }
            let saved = keys.map { standard.object(forKey: $0) }
            defer {
                for (key, value) in zip(keys, saved) {
                    if let value {
                        standard.set(value, forKey: key)
                    } else {
                        standard.removeObject(forKey: key)
                    }
                }
            }
            standard.set("Genesis 1", forKey: Defaults.lastRef)
            let pane = workspace.bible

            @MainActor func links(_ verse: Int) -> [[String]] {
                pane.document.verses.first { $0.number == verse }?
                    .strongsWords.map(\.numbers) ?? []
            }
            @MainActor func showsMarkers() -> Bool {
                pane.document.verses.contains(where: \.carriesStrongsMarkers)
            }

            StrongsDisplay.write(.words, forModule: module, defaults: standard)
            workspace.redisplay(pane: .bible, restore: .verse)
            XCTAssertFalse(showsMarkers(), "Underlined Words drew the numbers.")
            XCTAssertEqual(links(1), [["H07225"], ["H0430"], ["H0853", "H01254"],
                                      ["H08064"], ["H0853"], ["H0776"]])
            XCTAssertTrue(pane.document.verses.filter { !$0.isIntro }
                            .allSatisfy { !$0.strongsWords.isEmpty },
                          "A verse of Genesis 1 has no word linked.")

            XCTAssertTrue(pane.document.verses.allSatisfy {
                $0.strongsWords.allSatisfy(\.isUnderlined)
            }, "An Underlined Words link is drawn with no underline.")
            let underlined = pane.document.verses.map(\.strongsWords)

            // Invisible: the same links, word for word and id for id, none
            // underlined. So is a reader who has never chosen.
            @MainActor func checkInvisible(_ message: String) {
                XCTAssertFalse(showsMarkers(), message)
                let words = pane.document.verses.map(\.strongsWords)
                XCTAssertEqual(words.map { $0.map(\.range) },
                               underlined.map { $0.map(\.range) }, message)
                XCTAssertEqual(words.map { $0.map(\.numbers) },
                               underlined.map { $0.map(\.numbers) }, message)
                XCTAssertEqual(words.map { $0.map(\.id) },
                               underlined.map { $0.map(\.id) }, message)
                XCTAssertTrue(words.allSatisfy { $0.allSatisfy { !$0.isUnderlined } },
                              message)
            }
            StrongsDisplay.write(.invisible, forModule: module, defaults: standard)
            workspace.redisplay(pane: .bible, restore: .verse)
            checkInvisible("Invisible")
            for key in keys { standard.removeObject(forKey: key) }
            workspace.redisplay(pane: .bible, restore: .verse)
            checkInvisible("Nothing chosen")

            // A Strong's search's marks go on with the links, from the same walk.
            StrongsDisplay.write(.words, forModule: module, defaults: standard)
            workspace.redisplay(pane: .bible, restore: .verse)
            pane.searchHighlightStrongs = PSSearchQuery.strongsTokens(fromUserInput: "H430")
            XCTAssertFalse(pane.document.verses.first { $0.number == 1 }?
                            .strongsMarks.isEmpty ?? true)
            XCTAssertEqual(links(1).count, 6, "The search's marks took the links off.")

            // Numbers: the markers back, the links off, the marks kept.
            StrongsDisplay.write(.numbers, forModule: module, defaults: standard)
            workspace.redisplay(pane: .bible, restore: .verse)
            XCTAssertTrue(showsMarkers())
            XCTAssertEqual(links(1), [])
            XCTAssertFalse(pane.document.verses.first { $0.number == 1 }?
                            .strongsMarks.isEmpty ?? true)

            // Off: neither markers nor links.
            pane.searchHighlightStrongs = []
            StrongsDisplay.write(.off, forModule: module, defaults: standard)
            workspace.redisplay(pane: .bible, restore: .verse)
            XCTAssertFalse(showsMarkers())
            XCTAssertEqual(links(1), [])
        }
    }

    /// A word with several numbers opens one popup offering each, in the
    /// markers' order, on the last: the particle's marker comes first
    /// (`StudyPopup`).
    @MainActor
    func testATappedWordWithSeveralNumbersOpensAPopupOfferingEach() throws {
        try withSearchResultRoute { _, workspace in
            workspace.bible.handle(link: .strongsWord(numbers: ["H0853", "H01254"]))
            let popup = try XCTUnwrap(workspace.studyPopup)
            XCTAssertEqual(popup.entries.map(\.reference), ["H853", "H1254"])
            XCTAssertEqual(popup.initial, 1)
            XCTAssertEqual(popup.content?.reference, "H1254")
            XCTAssertTrue(popup.entries.allSatisfy(\.isStrongsEntry))

            // One number is one entry, the popup a marker opens.
            workspace.studyPopup = nil
            workspace.bible.handle(link: .strongsWord(numbers: ["G2316"]))
            XCTAssertEqual(workspace.studyPopup?.entries.map(\.reference), ["G2316"])
            XCTAssertEqual(workspace.studyPopup?.content?.reference, "G2316")
            workspace.studyPopup = nil
        }
    }

    /// A Hebrew entry is repaired wherever it is shown: from a marker, a KJV word
    /// or an original word, by a cross-link out of either lexicon, and in the
    /// Library's dictionary.
    @MainActor
    func testEverySurfaceShowsAHebrewEntryWithItsCommas() throws {
        var shown: [String: String?] = [:]
        try withInterlinearOn { _, workspace in
            let bible = workspace.bible
            bible.handle(link: .strongs(type: "Hebrew", value: "01254"))
            shown["marker"] = workspace.studyPopup?.content?.entryHTML
            // Cleared each time, or a surface that opens nothing shows the last one's.
            workspace.studyPopup = nil
            bible.handle(link: .strongsWord(numbers: ["H01254"]))
            shown["word"] = workspace.studyPopup?.content?.entryHTML
            workspace.studyPopup = nil
            workspace.displayChapter("Genesis 1", polling: .bible, restore: .verse)
            bible.openInterlinearWord(try words(1, in: workspace)[1])
            shown["original word"] = workspace.studyPopup?.content?.entryHTML
            workspace.studyPopup = nil
        }
        shown["cross-link"] = PSInfoPopupContent.lexiconEntry(
            module: BundledModules.strongsHebrew, key: "01254", allowsSearch: false
        )?.entryHTML
        shown["dictionary"] = DictionaryStore(defaults: defaults)
            .entryHTML(LexiconEntryID(module: BundledModules.strongsHebrew, key: "01254"))

        XCTAssertEqual(shown.count, 5)
        for (surface, html) in shown {
            let html = try XCTUnwrap(html, surface)
            XCTAssertTrue(html.contains("(a wood), <i>select</i>, <i>feed</i>"),
                          "\(surface): \(html)")
        }
    }

    /// Only an unlinked word triggers missed-tap feedback. A link can claim
    /// the touch on either side of the tap gesture's callback.
    @MainActor
    func testATapThatOpensNoLinkIsAMiss() async throws {
        let pane = ReaderPaneModel(mode: .bible)
        @MainActor func settle() async {
            // `textTapped` judges a turn later; two hops are past it.
            await Task.yield()
            await Task.yield()
        }

        pane.textTapped(.text)
        await settle()
        XCTAssertEqual(pane.missedWordTaps, 1, "A tap on a plain word was not a miss.")

        pane.textTapped(nil)
        await settle()
        XCTAssertEqual(pane.missedWordTaps, 1, "A tap beside the text was a miss.")

        let nearWord = try XCTUnwrap(InlineLink.strongsWordURL(numbers: ["H0430"], id: 1))
        pane.textTapped(.word(nearWord))
        await settle()
        XCTAssertEqual(pane.flashedStrongsWord, 1, "The tap in the gap did not flash its nearer word.")
        XCTAssertEqual(pane.missedWordTaps, 1)

        // The link's action after the tap's end, in the same turn.
        let otherWord = try XCTUnwrap(InlineLink.strongsWordURL(numbers: ["H07225"], id: 2))
        pane.textTapped(.word(otherWord))
        pane.linkTapped()
        await settle()
        XCTAssertEqual(pane.flashedStrongsWord, 1, "A native link and the fallback both handled the tap.")
        XCTAssertEqual(pane.missedWordTaps, 1, "A tap a link took was a miss.")

        // And before it.
        pane.linkTapped()
        pane.textTapped(.text)
        await settle()
        XCTAssertEqual(pane.missedWordTaps, 1, "A tap a link took first was a miss.")
    }

    /// A gap belongs to the nearer word on its line. A monospaced font lets
    /// the test tap either quarter of a rendered space by its column.
    @MainActor
    func testTheGlyphStoreAnswersWhetherATapLandedOnText() throws {
        let god = try XCTUnwrap(InlineLink.strongsWordURL(numbers: ["H0430"], id: 0))
        let made = try XCTUnwrap(InlineLink.strongsWordURL(numbers: ["H06213"], id: 1))
        let so = try XCTUnwrap(InlineLink.strongsWordURL(numbers: ["H03651"], id: 2))
        var text = AttributedString("God made it, so")
        for (word, url) in [("God", god), ("made", made), ("so", so)] {
            let range = try XCTUnwrap(text.range(of: word))
            text[range].link = url
        }
        let font = try XCTUnwrap(UIFont(name: "Menlo-Regular", size: 20))
        text.font = .custom(font.fontName, fixedSize: font.pointSize)
        let cell = ("M" as NSString).size(withAttributes: [.font: font]).width

        func render(columns: CGFloat) throws -> (store: TextGlyphStore, height: CGFloat) {
            let store = TextGlyphStore()
            let renderer = ImageRenderer(
                content: Text(text)
                    .textRenderer(VerseTrackingTextRenderer(layoutStore: nil, glyphStore: store))
                    .frame(width: columns * cell, alignment: .leading)
            )
            return (store, try XCTUnwrap(renderer.uiImage).size.height)
        }

        let wide = try render(columns: 18)
        func hit(_ column: CGFloat) -> WordTapTarget? {
            wide.store.target(at: CGPoint(x: column * cell, y: wide.height / 2), in: text)
        }
        XCTAssertEqual(hit(3.25), .word(god))
        XCTAssertEqual(hit(3.75), .word(made))
        XCTAssertEqual(hit(8.25), .word(made))
        XCTAssertEqual(hit(8.75), .text)
        XCTAssertEqual(hit(10.5), .text)
        XCTAssertEqual(hit(12.25), .text)
        XCTAssertEqual(hit(12.75), .word(so))
        XCTAssertNil(hit(15.25))

        // The same space after "made" now lies at a line break. The words on
        // the second line must not give the blank end of the first a target.
        let wrapped = try render(columns: 9.5)
        XCTAssertGreaterThan(wrapped.height, wide.height * 1.5)
        XCTAssertNil(wrapped.store.target(at: CGPoint(x: 8.25 * cell, y: wrapped.height / 4),
                                          in: text))
        XCTAssertEqual(wrapped.store.target(at: CGPoint(x: 3.75 * cell, y: wrapped.height * 0.75),
                                            in: text), .word(so))
    }

    /// "God it" wraps above "beginning". At the same x, a tap on either
    /// side of the midpoint between these lines belongs to a different word.
    @MainActor
    func testVerticalWordTapsUseTheNearerWrappedLine() throws {
        struct MeasuringRenderer: TextRenderer {
            let reader: VerseTrackingTextRenderer
            let lineBounds: OSAllocatedUnfairLock<[CGRect]>

            func draw(layout: Text.Layout, in context: inout GraphicsContext) {
                let bounds = layout.map { $0.typographicBounds.rect }
                lineBounds.withLock { $0 = bounds }
                reader.draw(layout: layout, in: &context)
            }
        }

        let god = try XCTUnwrap(InlineLink.strongsWordURL(numbers: ["H0430"], id: 0))
        let beginning = try XCTUnwrap(InlineLink.strongsWordURL(numbers: ["H07225"], id: 1))
        var text = AttributedString("God it beginning")
        for (word, url) in [("God", god), ("beginning", beginning)] {
            let range = try XCTUnwrap(text.range(of: word))
            text[range].link = url
        }
        let font = try XCTUnwrap(UIFont(name: "Menlo-Regular", size: 20))
        text.font = .custom(font.fontName, fixedSize: font.pointSize)
        let cell = ("M" as NSString).size(withAttributes: [.font: font]).width
        let glyphs = TextGlyphStore()
        let bounds = OSAllocatedUnfairLock(initialState: [CGRect]())
        let image = ImageRenderer(content: Text(text)
            .lineSpacing(8)
            .textRenderer(MeasuringRenderer(
                reader: VerseTrackingTextRenderer(layoutStore: nil, glyphStore: glyphs),
                lineBounds: bounds
            ))
            .frame(width: 10 * cell, alignment: .leading))
        _ = try XCTUnwrap(image.uiImage)
        let lines = bounds.withLock { $0 }
        XCTAssertEqual(lines.count, 2)
        // SpatialTapGesture uses text-local coordinates. The renderer's
        // raster layout can begin below the top of that coordinate space.
        let firstLine = try XCTUnwrap(lines.first)
        let upper = firstLine.offsetBy(dx: 0, dy: -firstLine.minY)
        let lower = try XCTUnwrap(lines.last).offsetBy(dx: 0, dy: -firstLine.minY)
        let middle = (upper.maxY + lower.minY) / 2
        func hit(_ column: CGFloat, _ y: CGFloat) -> WordTapTarget? {
            glyphs.target(at: CGPoint(x: column * cell, y: y), in: text)
        }

        XCTAssertEqual(hit(1.5, upper.midY), .word(god))
        XCTAssertEqual(hit(1.5, lower.midY), .word(beginning))
        XCTAssertGreaterThan(lower.minY - upper.maxY, 2)
        XCTAssertEqual(hit(1.5, middle - 0.5), .word(god))
        XCTAssertEqual(hit(1.5, middle + 0.5), .word(beginning))
        XCTAssertEqual(hit(5, upper.midY), .text, "The unlinked word still reports a miss.")
        XCTAssertNil(hit(5, upper.maxY + 1), "Blank space below an unlinked word should stay quiet.")
        XCTAssertNil(hit(8, middle - 0.5), "The longer line must not claim the short line's blank end.")
        XCTAssertNil(hit(1.5, lower.maxY + 7), "A distant tap below the verse should stay quiet.")
    }

    /// Flowing paragraphs need both the word gap and the verse number on each
    /// line. Repeated words have different link IDs in the two verses.
    @MainActor
    func testFlowingParagraphKeepsWordGapTargetsAndVersePositions() throws {
        let font = try XCTUnwrap(UIFont(name: "Menlo-Regular", size: 20))
        let cell = ("M" as NSString).size(withAttributes: [.font: font]).width
        var paragraph = AttributedString()
        var starts: [VerseStart] = []
        var expected: [(verse: Int, god: URL, made: URL)] = []
        for verse in 7...8 {
            let god = try XCTUnwrap(InlineLink.strongsWordURL(numbers: ["H0430"], id: 2 * verse))
            let made = try XCTUnwrap(InlineLink.strongsWordURL(numbers: ["H06213"], id: 2 * verse + 1))
            var text = AttributedString(verse == 7 ? "God made " : "God made")
            for (word, url) in [("God", god), ("made", made)] {
                let range = try XCTUnwrap(text.range(of: word))
                text[range].link = url
            }
            starts.append(VerseStart(verse: verse, offset: paragraph.utf16.count))
            paragraph += text
            expected.append((verse, god, made))
        }
        let glyphs = TextGlyphStore()
        let verses = VerseLayoutStore()
        let renderer = ImageRenderer(
            content: Text(paragraph)
                .font(.custom(font.fontName, fixedSize: font.pointSize))
                .textRenderer(VerseTrackingTextRenderer(layoutStore: verses, verses: starts,
                                                        glyphStore: glyphs))
                .frame(width: 9.5 * cell, alignment: .leading)
        )
        let height = try XCTUnwrap(renderer.uiImage).size.height
        for (row, expectedLine) in expected.enumerated() {
            let y = height * (CGFloat(row) + 0.5) / 2
            XCTAssertEqual(verses.verse(at: y, fallback: 0), expectedLine.verse)
            XCTAssertEqual(glyphs.target(at: CGPoint(x: 3.25 * cell, y: y), in: paragraph),
                           .word(expectedLine.god))
            XCTAssertEqual(glyphs.target(at: CGPoint(x: 3.75 * cell, y: y), in: paragraph),
                           .word(expectedLine.made))
        }
    }

    /// The flash is drawn where the word is, on both of its lines when it is a phrase that
    /// wraps. A layout counts characters in UTF-16, so an accent and an emoji ahead of the
    /// word must not move it.
    @MainActor
    func testTheFlashIsDrawnWhereTheWordWasLaidOut() throws {
        let word = try XCTUnwrap(InlineLink.strongsWordURL(numbers: ["H0430"], id: 3))
        var text = AttributedString("Cæsar e\u{301}😀 God loved the world")
        let range = try XCTUnwrap(text.range(of: "God loved"))
        text[range].link = word
        let font = try XCTUnwrap(UIFont(name: "Menlo-Regular", size: 20))
        text.font = .custom(font.fontName, fixedSize: font.pointSize)
        let cell = ("M" as NSString).size(withAttributes: [.font: font]).width
        let pieces = StrongsWordFlash.pieces(of: 3, in: text, isPainted: false)
        XCTAssertEqual(pieces, [11..<20])
        XCTAssertEqual(StrongsWordFlash.pieces(of: 4, in: text, isPainted: false), [])

        func rects(columns: CGFloat) throws -> (rects: [CGRect], height: CGFloat) {
            let glyphs = TextGlyphStore()
            let renderer = ImageRenderer(
                content: Text(text)
                    .textRenderer(VerseTrackingTextRenderer(layoutStore: nil, glyphStore: glyphs))
                    .frame(width: columns * cell, alignment: .leading)
            )
            let height = try XCTUnwrap(renderer.uiImage).size.height
            return (glyphs.rects(of: pieces), height)
        }
        let whole = try rects(columns: 30)
        XCTAssertEqual(whole.rects.count, 1)
        XCTAssertEqual(try XCTUnwrap(whole.rects.first).width, 9 * cell, accuracy: 0.5)
        // "loved" goes to a line of its own.
        let wrapped = try rects(columns: 16)
        XCTAssertGreaterThan(wrapped.height, whole.height * 1.5)
        XCTAssertEqual(wrapped.rects.count, 2)
        let second = try XCTUnwrap(wrapped.rects.last)
        XCTAssertEqual(second.minX, 0, accuracy: 0.5)
        XCTAssertEqual(second.width, 5 * cell, accuracy: 0.5)
        XCTAssertGreaterThan(second.minY, try XCTUnwrap(wrapped.rects.first).minY)
    }

    /// A tapped word is flashed for `strongsFlashDuration` and then let go; a
    /// second tap moves the flash, and the first tap's timer cannot end the
    /// second one early.
    @MainActor
    func testATappedWordFlashesForItsDuration() async throws {
        let pane = ReaderPaneModel(mode: .bible)
        XCTAssertNil(pane.flashedStrongsWord)

        pane.flashStrongsWord(3)
        XCTAssertEqual(pane.flashedStrongsWord, 3)
        let first = try XCTUnwrap(pane.strongsFlashTimer)
        let started = ContinuousClock.now
        pane.flashStrongsWord(5)
        XCTAssertEqual(pane.flashedStrongsWord, 5)
        // The first timer was cancelled: it returns at once, and leaves the
        // second word flashing.
        await first.value
        XCTAssertEqual(pane.flashedStrongsWord, 5,
                       "The first tap's timer ended the second tap's flash.")

        await pane.strongsFlashTimer?.value
        XCTAssertNil(pane.flashedStrongsWord, "The flash did not end.")
        XCTAssertGreaterThanOrEqual(ContinuousClock.now - started,
                                    ReaderPaneModel.strongsFlashDuration)
    }

    /// A reset leaves the result's chapter too, by the one path that is not a
    /// navigation: it removes `lastRef`, and the `redisplayPrimaryBible` it posts
    /// next renders Genesis 1. A redisplay is otherwise the SAME chapter drawn
    /// again, which is why it carries the highlight across. The reset flag is
    /// set in the Settings app, so it can arrive with a result open.
    @MainActor
    func testAResetEndsTheSearchHighlight() {
        withPreservedReadingKeys { standard in
            standard.set("Genesis 5", forKey: Defaults.lastRef)
            let workspace = ReadingWorkspaceModel()
            // A reset reaches the workspace as a notification, and `start()` is
            // where it starts listening.
            workspace.start()
            highlightBothPanes(of: workspace)

            // Delivered on `OperationQueue.main` in registration order, so by the
            // time this probe fulfils the workspace's own observer has run.
            let handled = expectation(description: "appStateDidReset handled")
            let probe = NotificationCenter.default.addObserver(
                forName: .appStateDidReset,
                object: nil,
                queue: .main
            ) { _ in handled.fulfill() }
            defer { NotificationCenter.default.removeObserver(probe) }
            NotificationCenter.default.post(name: .appStateDidReset, object: nil)
            wait(for: [handled], timeout: 5)

            XCTAssertEqual(workspace.bible.searchHighlightTerms, [],
                           "The highlight followed a reset to Genesis 1.")
            XCTAssertEqual(workspace.bible.textStyle.highlightTerms, [])
            XCTAssertEqual(workspace.commentary.searchHighlightTerms, [])
        }
    }

    // MARK: Read reselect

    /// A tap on the selected Read tab takes the pane on screen to the top of
    /// its chapter, saves that as its place, and leaves the other pane's alone.
    ///
    /// Issue #31: the commentary did not move. The top of a commentary chapter
    /// is its summary, the first row, which a scroll to verse 1 deliberately
    /// passes over for the record under it (`rowID(containing:)`).
    ///
    /// Synchronous throughout, so the host app's reader cannot save its own
    /// place between a write and the read of it (see `sizeChange`).
    @MainActor
    func testReselectingReadReturnsThePaneOnScreenToTheTopOfItsChapter() {
        withPreservedReadingKeys { standard in
            standard.set("Genesis 1", forKey: Defaults.lastRef)
            let session = AppSession(selectedWorkspace: .read, dismissKeyboard: {})
            let workspace = ReadingWorkspaceModel(session: session)
            let bible = workspace.bible
            let commentary = workspace.commentary
            bible.versePerLine = true
            bible.document = ChapterDocument(
                verses: (1...31).map { ChapterVerse(number: $0) }
            )
            commentary.versePerLine = true
            commentary.document = ChapterDocument(verses: [
                ChapterVerse(number: 0, runs: [
                    InlineRun(text: "Genesis is a name taken from the Greek"),
                ]),
                ChapterVerse(number: 1), ChapterVerse(number: 3),
                ChapterVerse(number: 14),
            ])
            let sample = { (y: CGFloat) in
                ReaderScrollSample(offset: y, contentHeight: 9000, containerHeight: 874)
            }
            @MainActor func place(_ pane: ReaderPaneModel, at offset: CGFloat, verse: Int) {
                pane.scrollOffsetChanged(sample(offset), from: pane.scrollSurface)
                pane.topmostVerseChanged(verse, from: pane.scrollSurface)
            }
            func keys(_ mode: ReadingMode) -> [String?] {
                mode == .bible
                    ? [standard.string(forKey: "bibleScrollPosition"),
                       standard.string(forKey: Defaults.bibleVersePosition)]
                    : [standard.string(forKey: "commentaryScrollPosition"),
                       standard.string(forKey: Defaults.commentaryVersePosition)]
            }
            place(bible, at: 1500, verse: 20)
            place(commentary, at: 2700, verse: 14)
            XCTAssertEqual(keys(.bible), ["1500", "20"])
            XCTAssertEqual(keys(.commentary), ["2700", "14"])

            workspace.mode = .commentary
            session.tabBarSelection = .read
            XCTAssertEqual(targetRow(of: commentary), 0,
                           "The commentary went to record 1, under its summary.")
            XCTAssertEqual(keys(.commentary), ["0", "1"],
                           "The commentary's top was not saved as its place.")
            XCTAssertEqual(keys(.bible), ["1500", "20"],
                           "The commentary's tap wrote over the Bible's place.")
            XCTAssertNil(targetRow(of: bible),
                         "The commentary's tap scrolled the Bible.")

            place(commentary, at: 600, verse: 3)
            workspace.mode = .bible
            session.tabBarSelection = .read
            XCTAssertEqual(targetRow(of: bible), 1)
            XCTAssertEqual(keys(.bible), ["0", "1"])
            XCTAssertEqual(keys(.commentary), ["600", "3"],
                           "The Bible's tap wrote over the commentary's place.")
        }
    }

    /// Only the tab bar's write of the selected tab is a reselect.
    ///
    /// `selectedWorkspace = .read` with Read already selected is how a
    /// `sword://` route lands (`open(_:)`, `apply(_:)`, a scripture link in the
    /// commentary) and how "View in Commentary" switches panes. Each had just
    /// persisted the verse it opened; taken for a tap, it would have scrolled
    /// away from it. Entering Read from another workspace is no reselect
    /// either, and Search's own reselect still arrives through the same
    /// binding.
    @MainActor
    func testOnlyATapOnTheSelectedReadTabIsAReselect() {
        withPreservedReadingKeys { standard in
            standard.set("Genesis 1", forKey: Defaults.lastRef)
            var dismissals = 0
            let session = AppSession(
                selectedWorkspace: .read, dismissKeyboard: { dismissals += 1 }
            )
            let workspace = ReadingWorkspaceModel(session: session)
            let bible = workspace.bible
            bible.versePerLine = true
            bible.document = ChapterDocument(
                verses: (1...31).map { ChapterVerse(number: $0) }
            )
            // Mid-chapter, with nothing asked of the scroll view. Before each
            // step, so a step that moves it fails on its own.
            @MainActor func seat() {
                let sample = ReaderScrollSample(
                    offset: 900, contentHeight: 9000, containerHeight: 874
                )
                bible.scrollOffsetChanged(sample, from: bible.scrollSurface)
                bible.topmostVerseChanged(12, from: bible.scrollSurface)
                bible.scrollPosition = ScrollPosition(idType: Int.self)
            }
            @MainActor func assertUnmoved(_ message: String) {
                XCTAssertNil(targetRow(of: bible), message)
                XCTAssertEqual(standard.string(forKey: "bibleScrollPosition"), "900",
                               message)
                XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition),
                               "12", message)
            }

            seat()
            session.selectedWorkspace = .read
            assertUnmoved("A route's selection of Read was taken for a tap.")

            seat()
            session.tabBarSelection = .library
            session.tabBarSelection = .read
            assertUnmoved("Entering Read from the Library was taken for a reselect.")

            let focusRequests = session.searchFocusRequest
            session.tabBarSelection = .search
            XCTAssertEqual(session.searchFocusRequest, focusRequests)
            session.tabBarSelection = .search
            XCTAssertEqual(session.searchFocusRequest, focusRequests + 1,
                           "Reselecting Search through the tab bar did not "
                               + "focus its field.")

            seat()
            // Leaving the Library put it away as well.
            dismissals = 0
            session.tabBarSelection = .read
            XCTAssertEqual(dismissals, 1,
                           "Leaving Search by the tab bar left the keyboard up.")
            XCTAssertEqual(session.selectedWorkspace, .read)
            assertUnmoved("Entering Read from Search was taken for a reselect.")
        }
    }

    /// A tap straight after a launch, with its offset restore still on the
    /// way, goes to the top and stays there: the restore is over, so the next
    /// scroll the view reports is saved.
    ///
    /// Left armed, the restore would have taken every report until one landed
    /// on the old offset for "still in flight", and saved none of them.
    @MainActor
    func testReturningToTheTopEndsAnOffsetRestoreStillInFlight() {
        withPreservedPanePositionKeys { standard, scrollKey in
            standard.set("1099", forKey: scrollKey)
            standard.set("14", forKey: Defaults.bibleVersePosition)
            let pane = ReaderPaneModel(mode: .bible)
            // Flowing: with a row per verse the launch goes to a verse, and there
            // is no offset restore to end.
            pane.versePerLine = false
            pane.document = ChapterDocument(
                verses: (1...31).map { ChapterVerse(number: $0) }
            )
            // Armed here; its hop never runs in a synchronous test.
            pane.pendingRestore = .offset(1099)
            pane.applyPendingWork()

            pane.scrollToChapterTop()
            XCTAssertEqual(targetRow(of: pane), 1)
            XCTAssertEqual(standard.string(forKey: scrollKey), "0")
            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "1")

            pane.scrollOffsetChanged(
                ReaderScrollSample(offset: 300, contentHeight: 4198, containerHeight: 874),
                from: pane.scrollSurface
            )
            XCTAssertEqual(standard.string(forKey: scrollKey), "300",
                           "A scroll after the tap was dropped as the launch "
                               + "restore still in flight.")
        }
    }

    /// A tap on the selected Read tab outranks every scroll queued before it
    /// (issues #31 and #30 together).
    ///
    /// A restore scrolls from a hop, a main-queue turn later, and turns queue
    /// behind a busy main thread (#30 measured a link parked at launch and its
    /// scrolls running 190 ms late). A tap in that window is the newer
    /// instruction: the hop of the restore before it — an offset restore's
    /// `scrollTo(y:)` or a link's row — must not run after it and take the
    /// reader back down.
    ///
    /// Fails with `scrollToChapterTop()` leaving `restoreGeneration` alone.
    @MainActor
    func testAReselectOutranksTheScrollsQueuedBeforeIt() async {
        let standard = UserDefaults.standard
        let keys = ["bibleScrollPosition", Defaults.bibleVersePosition]
        // By hand: `withPreservedPanePositionKeys` takes a synchronous closure.
        let previous = keys.map { standard.string(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previous) {
                if let value { standard.set(value, forKey: key) } else { standard.removeObject(forKey: key) }
            }
        }
        let makePane = { () -> ReaderPaneModel in
            let pane = ReaderPaneModel(mode: .bible)
            pane.versePerLine = true
            pane.document = ChapterDocument(verses: (1...31).map { ChapterVerse(number: $0) })
            return pane
        }

        // A launch's offset restore, its hop still queued, then the tap. Flowing:
        // with a row per verse a launch goes to a verse, as the link below does.
        let launched = makePane()
        launched.versePerLine = false
        launched.pendingRestore = .offset(1099)
        launched.applyPendingWork()
        launched.scrollToChapterTop()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(targetRow(of: launched), 1,
                       "The launch restore's queued scroll ran after the tap and "
                           + "took the reader back to the old offset.")
        XCTAssertNil(launched.scrollPosition.y)

        // A link's verse scroll, its hop still queued, then the tap.
        let linked = makePane()
        linked.scrollToVerse(20)
        linked.scrollToChapterTop()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(targetRow(of: linked), 1,
                       "A link's queued scroll ran after the tap and took the "
                           + "reader back to the linked verse.")
    }

    // MARK: The commentary's summary

    /// Runs a test that waits with every reading key put back after it.
    /// `withPreservedReadingKeys` takes a synchronous closure.
    @MainActor
    private func withReadingKeysPutBack(
        _ body: @MainActor (UserDefaults) async throws -> Void
    ) async rethrows {
        let standard = UserDefaults.standard
        let keys = [Defaults.lastRef, Defaults.bibleVersePosition,
                    Defaults.commentaryVersePosition,
                    "bibleScrollPosition", "commentaryScrollPosition"]
        let saved = keys.map { standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value {
                    standard.set(value, forKey: key)
                } else {
                    standard.removeObject(forKey: key)
                }
            }
        }
        try await body(standard)
    }

    /// A commentary pane showing a chapter that opens with a summary, row 0,
    /// above its records for verses 1, 3 and 14.
    @MainActor
    private func paneWithASummary() -> ReaderPaneModel {
        let pane = ReaderPaneModel(mode: .commentary)
        pane.versePerLine = true
        pane.document = ChapterDocument(verses: [0, 1, 3, 14].map {
            ChapterVerse(number: $0, runs: [InlineRun(text: "Text of its own.")])
        })
        return pane
    }

    /// A report from `pane`'s scroll view, and from the row at its top if that
    /// has something to say. A summary reports itself as verse 0.
    @MainActor
    private func report(_ pane: ReaderPaneModel, at offset: CGFloat, row: Int?) {
        pane.scrollOffsetChanged(
            ReaderScrollSample(offset: offset, contentHeight: 6110, containerHeight: 675),
            from: pane.scrollSurface
        )
        if let row { pane.topmostVerseChanged(row, from: pane.scrollSurface) }
    }

    /// A commentary at the summary its chapter opens with stays there through a
    /// rotation and through the bars settling.
    ///
    /// Issue #42. The summary and the record under it are both verse 1 to the
    /// pane and to its keys, and verse 1 names the record. MEASURED (iOS 27.3,
    /// MHCC Genesis 1, 18 pt): a rotation at the top of the chapter scrolled the
    /// summary's 497 pt off, however the top had been reached.
    ///
    /// Fails with `restingRow` answering with verse 1's row.
    @MainActor
    func testASizeChangeKeepsACommentaryOnItsSummary() async {
        await withReadingKeysPutBack { standard in
            let turns = { for _ in 0..<10 { await Task.yield() } }
            @MainActor func restore(_ pane: ReaderPaneModel,
                                    _ restore: ReaderPaneModel.PaneRestore) {
                pane.pendingRestore = restore
                pane.applyPendingWork()
            }
            // From the record for verse 14, all but the launch, whose pane is new: a
            // pane that has shown nothing takes itself to be at the top.
            let waysToTheTop: [(name: String, go: @MainActor (ReaderPaneModel) -> Void)] = [
                ("a page turn", { pane in
                    self.report(pane, at: 2700, row: 14)
                    restore(pane, .chapterStart)
                }),
                ("a chapter opened with no place", { pane in
                    self.report(pane, at: 2700, row: 14)
                    restore(pane, .none)
                }),
                ("a launch at offset 0", { pane in
                    standard.set("1", forKey: Defaults.commentaryVersePosition)
                    restore(pane, .offset(0))
                }),
                ("a tap on the Read tab", { pane in
                    self.report(pane, at: 2700, row: 14)
                    pane.scrollToChapterTop()
                }),
                ("a finger", { pane in
                    self.report(pane, at: 2700, row: 14)
                    pane.userBeganScrolling()
                    self.report(pane, at: 497, row: 1)
                    self.report(pane, at: 0, row: 0)
                }),
            ]
            for way in waysToTheTop {
                for widthChanged in [true, false] {
                    let pane = paneWithASummary()
                    way.go(pane)
                    await turns()
                    await sizeChange(pane, widthChanged: widthChanged)
                    XCTAssertEqual(
                        targetRow(of: pane), 0,
                        "At the top of the chapter by \(way.name), a size change (width "
                            + "changed: \(widthChanged)) went past the summary."
                    )
                }
            }

            // Part-way down it, and turned: its own top, as any other row's, which
            // is then the place saved. Read on the turn it is written.
            let reading = paneWithASummary()
            report(reading, at: 300, row: 0)
            XCTAssertEqual(standard.string(forKey: "commentaryScrollPosition"), "300")
            reading.prepareForSizeChange()
            reading.restoreAfterSizeChange(widthChanged: true)
            XCTAssertEqual(standard.string(forKey: "commentaryScrollPosition"), "0",
                           "The old width's offset was left saved for the next launch.")
            XCTAssertEqual(standard.string(forKey: Defaults.commentaryVersePosition), "1")
            await turns()
            XCTAssertEqual(targetRow(of: reading), 0)

            // The same after a launch. The summary was at the top before the offset
            // was restored, and says nothing when it lands. With another verse saved
            // it is not where the reader was (`checkRestoredRow`).
            for (verse, row) in [("1", 0), ("14", 14)] {
                standard.set("300", forKey: "commentaryScrollPosition")
                standard.set(verse, forKey: Defaults.commentaryVersePosition)
                let launched = paneWithASummary()
                restore(launched, .offset(300))
                report(launched, at: 0, row: 0)
                await turns()
                report(launched, at: 300, row: nil)
                await sizeChange(launched, widthChanged: true)
                XCTAssertEqual(targetRow(of: launched), row,
                               "Relaunched part-way down, with verse \(verse) saved.")
            }

            // The record for verse 1 is another row, and is kept as it was.
            let record = paneWithASummary()
            report(record, at: 497, row: 1)
            await sizeChange(record, widthChanged: true)
            XCTAssertEqual(targetRow(of: record), 1,
                           "Reading the record for verse 1, a rotation went to the summary.")
        }
    }

    /// The top of the chapter is the summary, whichever row reported last.
    ///
    /// The reports are those of a tap on the Read tab with the commentary at its
    /// record for verse 14 (MEASURED, iOS 27.3). Its scroll jumps to the top and
    /// back before it sets off, and the summary reports only then. Before this,
    /// text made larger there, or a turn, went to the record under it in 8 runs of
    /// 24.
    ///
    /// Fails with offset 0 not taken for the summary's.
    @MainActor
    func testTheTopOfTheChapterIsTheSummaryWhicheverRowReportedLast() async {
        await withReadingKeysPutBack { _ in
            let pane = paneWithASummary()
            report(pane, at: 2249, row: 14)
            pane.scrollToChapterTop()
            report(pane, at: 0, row: 0)
            report(pane, at: 2249, row: 14)
            report(pane, at: 1900, row: 3)
            report(pane, at: 1195, row: 1)
            for offset in [625, 188, 31, 2] { report(pane, at: CGFloat(offset), row: nil) }
            XCTAssertEqual(pane.verseRestore(1, of: nil), .summary)
            // Part-way down it as well, which is no row's news.
            report(pane, at: 300, row: nil)
            await sizeChange(pane, widthChanged: true)
            XCTAssertEqual(targetRow(of: pane), 0,
                           "A turn went past the summary the reader was at.")
        }
    }

    /// A pane with no chapter is asked for no row.
    ///
    /// The commentary has none when the bars settle at launch. The row stayed in
    /// its scroll position and SwiftUI went there once the chapter arrived:
    /// left at the top of Genesis 1, the commentary opened after the next launch
    /// 830 pt down, in the record for verse 1 (MEASURED, iOS 27.3, 3 launches
    /// in 3).
    @MainActor
    func testASizeChangeAsksNothingOfAPaneWithNoChapter() async {
        let pane = ReaderPaneModel(mode: .commentary)
        for widthChanged in [false, true] {
            await sizeChange(pane, widthChanged: widthChanged)
            XCTAssertEqual(pane.scrollPosition, ScrollPosition(idType: Int.self))
        }
    }

    /// Drawing the same chapter again, for another text size or a display toggle,
    /// keeps the commentary on its summary: on screen, and behind the Bible,
    /// where it is owed the chapter until it is next shown.
    ///
    /// Such a load restores the verse in the position key, and "1" is the summary
    /// and the record under it alike (issue #42).
    @MainActor
    func testDrawingTheSameChapterAgainKeepsTheCommentaryOnItsSummary() async {
        await withReadingKeysPutBack { standard in
            let turns = { for _ in 0..<10 { await Task.yield() } }
            standard.set("Genesis 1", forKey: Defaults.lastRef)
            standard.set("1", forKey: Defaults.bibleVersePosition)
            standard.set("1", forKey: Defaults.commentaryVersePosition)
            let workspace = ReadingWorkspaceModel()
            workspace.mode = .commentary
            workspace.displayChapter("Genesis 1", polling: .commentary, restore: .none)
            let commentary = workspace.commentary
            XCTAssertEqual(commentary.document.verses.prefix(2).map(\.number), [0, 1],
                           "MHCC's Genesis 1 no longer opens with a summary and a record.")

            // On screen, and again while the first is still landing.
            for _ in 1...2 {
                await turns()
                commentary.scrollPosition = ScrollPosition(idType: Int.self)
                standard.set("1", forKey: Defaults.commentaryVersePosition)
                workspace.redisplayWithDefaults()
                await turns()
                XCTAssertEqual(targetRow(of: commentary), 0,
                               "Another text size went past the summary.")
            }

            // Behind the Bible, with a bookmark added before it is shown again.
            workspace.mode = .bible
            standard.set("1", forKey: Defaults.commentaryVersePosition)
            workspace.redisplayWithDefaults()
            XCTAssertEqual(commentary.pendingRestore, .summary)
            workspace.redisplayAfterBookmarksChange()
            XCTAssertEqual(commentary.pendingRestore, .summary)
            workspace.mode = .commentary
            await turns()
            XCTAssertEqual(targetRow(of: commentary), 0,
                           "Another text size chosen in the Bible moved the commentary.")

            // At the record under it, the record is what is kept.
            commentary.userBeganScrolling()
            report(commentary, at: 497, row: 1)
            standard.set("1", forKey: Defaults.commentaryVersePosition)
            workspace.redisplayWithDefaults()
            await turns()
            XCTAssertEqual(targetRow(of: commentary), 1)

            // The summary is a place in this chapter, and verse 1 of another is
            // its record.
            commentary.scrollToChapterTop()
            workspace.mode = .bible
            workspace.selectReference(bookName: "Genesis", chapter: 2, verse: 1)
            XCTAssertEqual(commentary.pendingRestore, .verse(1))
        }
    }

    /// What a pane that owes a render makes of the summary: an owed page turn
    /// outlasts it, a verse named after it replaces it, and an offset does not.
    @MainActor
    func testTheSummaryGivesWayToAPageTurnAndToAVerse() {
        withPreservedReadingKeys { _ in
            let pane = paneWithASummary()
            pane.deferRender(of: "Genesis 2", restore: .chapterStart)
            pane.deferRender(of: "Genesis 2", restore: .summary)
            XCTAssertEqual(pane.pendingRestore, .chapterStart)

            for verse in [1, 3] {
                let pane = paneWithASummary()
                for keeping: ReaderPaneModel.PaneRestore in [.summary, .offset(0), .none] {
                    pane.deferRender(of: "Genesis 1", restore: keeping)
                    XCTAssertEqual(pane.pendingRestore, .summary)
                }
                pane.deferRender(of: "Genesis 1", restore: .verse(verse))
                XCTAssertEqual(pane.pendingRestore, .verse(verse))
            }
        }
    }

    /// Whatever names verse 1 in the commentary opens it on the record for verse
    /// 1, from the summary of the same chapter too: "View in Commentary", the
    /// reference picker, and a route (a link, a search result, a bookmark).
    ///
    /// Fails with `showRoutedMode` or `deferRender` leaving the pane at its
    /// summary.
    @MainActor
    func testNamingVerseOneOpensItsRecordAndNotTheSummary() async {
        await withReadingKeysPutBack { standard in
            let turns = { for _ in 0..<10 { await Task.yield() } }
            // What `AppSession.open(_:)` does once it has the route.
            @MainActor func follow(_ workspace: ReadingWorkspaceModel) {
                standard.set("1", forKey: Defaults.bibleVersePosition)
                standard.set("1", forKey: Defaults.commentaryVersePosition)
                workspace.showRoutedMode(.commentary)
                workspace.redisplay(pane: .commentary, restore: .verse)
            }
            let ways: [(name: String, go: @MainActor (ReadingWorkspaceModel) -> Void)] = [
                ("View in Commentary", { workspace in
                    workspace.mode = .bible
                    workspace.showInCommentary(verse: 1)
                }),
                ("View in Commentary, after another text size", { workspace in
                    workspace.mode = .bible
                    workspace.redisplayWithDefaults()
                    workspace.showInCommentary(verse: 1)
                }),
                ("the reference picker", { workspace in
                    workspace.selectReference(bookName: "Genesis", chapter: 1, verse: 1)
                }),
                ("the reference picker in the Bible, between two text sizes", { workspace in
                    workspace.mode = .bible
                    workspace.redisplayWithDefaults()
                    workspace.selectReference(bookName: "Genesis", chapter: 1, verse: 1)
                    workspace.redisplayWithDefaults()
                    workspace.mode = .commentary
                }),
                ("a link", follow),
                ("a link from the Bible", { workspace in
                    workspace.mode = .bible
                    follow(workspace)
                }),
                ("a link straight after another text size", { workspace in
                    workspace.redisplayWithDefaults()
                    follow(workspace)
                }),
            ]
            for way in ways {
                standard.set("Genesis 1", forKey: Defaults.lastRef)
                standard.set("1", forKey: Defaults.bibleVersePosition)
                standard.set("1", forKey: Defaults.commentaryVersePosition)
                let workspace = ReadingWorkspaceModel()
                workspace.mode = .commentary
                workspace.displayChapter("Genesis 1", polling: .commentary, restore: .none)
                await turns()
                report(workspace.commentary, at: 0, row: 0)
                standard.set("1", forKey: Defaults.bibleVersePosition)
                standard.set("1", forKey: Defaults.commentaryVersePosition)
                way.go(workspace)
                await turns()
                XCTAssertEqual(targetRow(of: workspace.commentary), 1,
                               "Verse 1 by \(way.name) opened on the summary.")
            }

            // A commentary that has never been shown is drawn at the top of the
            // chapter first, on its way to the verse.
            standard.set("Genesis 1", forKey: Defaults.lastRef)
            let workspace = ReadingWorkspaceModel()
            follow(workspace)
            await turns()
            XCTAssertEqual(targetRow(of: workspace.commentary), 1)
        }
    }

    /// While a verse landing is open its row says where the pane is, and not a
    /// row reported on the way: the summary is passed on the way to the record
    /// under it, and the record on the way back up.
    ///
    /// Fails with `topmostVerseChanged` settling nothing for a report that keeps
    /// the verse, and with `settleLandingPosition` leaving `restsOnSummary`.
    @MainActor
    func testALandingSaysWhetherThePaneIsAtTheSummary() async {
        await withReadingKeysPutBack { _ in
            let turns = { for _ in 0..<10 { await Task.yield() } }
            for (restore, passed, offset, row) in [
                (.verse(1), 0, 497, 1), (.summary, 1, 0, 0),
            ] as [(ReaderPaneModel.PaneRestore, Int, CGFloat, Int)] {
                let pane = paneWithASummary()
                pane.pendingRestore = restore
                pane.applyPendingWork()
                await turns()
                report(pane, at: 497 - offset, row: passed)
                report(pane, at: offset, row: nil)
                await turns()
                // The row passed can have the last word, with the reader at rest.
                pane.topmostVerseChanged(passed, from: pane.scrollSurface)
                await turns()
                // Over, so what is left is what the pane made of the reports.
                pane.systemScrollBegan()
                await sizeChange(pane, widthChanged: true)
                XCTAssertEqual(targetRow(of: pane), row,
                               "The row passed on the way to \(restore) was kept.")
            }
        }
    }

    // MARK: A relaunch

    /// A relaunch of a Bible with a row per verse opens on the verse saved, and
    /// not at the offset saved with it.
    ///
    /// Issue #49. The offset counts the rows above at heights the lazy stack has
    /// only estimated. MEASURED (iOS 27.3, iPhone, 20 pt, 3 launches each):
    /// Matthew 26:57 opened on 66, Numbers 7:84 on 72, Psalms 119:105 on 103 or
    /// 122.
    ///
    /// Fails with `restoresByVerse` true of Interlinear only (the first), and
    /// with any one of its conditions on the layout or the verse taken out (the
    /// rest). `testTheCommentaryComesBackToTheRecordItWasLeftIn` is for the pane.
    @MainActor
    func testARelaunchWithARowPerVerseGoesToTheSavedVerse() async {
        await withReadingKeysPutBack { standard in
            let sample = { (y: CGFloat) in
                ReaderScrollSample(offset: y, contentHeight: 9000, containerHeight: 675)
            }
            let hop = { for _ in 0..<10 { await Task.yield() } }
            @MainActor func pane(versePerLine: Bool) -> ReaderPaneModel {
                let pane = ReaderPaneModel(mode: .bible)
                pane.versePerLine = versePerLine
                pane.document = ChapterDocument(
                    verses: (1...89).map { ChapterVerse(number: $0) }
                )
                return pane
            }
            /// Restores what a launch does. The keys are written on the turn they
            /// are read (see `sizeChange`).
            @MainActor func launch(
                _ pane: ReaderPaneModel, verse: String?, offset: CGFloat
            ) {
                standard.set("\(Int(offset))", forKey: "bibleScrollPosition")
                if let verse {
                    standard.set(verse, forKey: Defaults.bibleVersePosition)
                } else {
                    standard.removeObject(forKey: Defaults.bibleVersePosition)
                }
                pane.pendingRestore = .offset(offset)
                pane.applyPendingWork()
            }

            // The reader is laid out at the top before the scroll runs, and its
            // bars settle after that.
            let launched = pane(versePerLine: true)
            launch(launched, verse: "84", offset: 7000)
            launched.scrollOffsetChanged(sample(0), from: launched.scrollSurface)
            launched.topmostVerseChanged(1, from: launched.scrollSurface)
            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "84",
                           "The first layout was saved over the place left.")
            XCTAssertEqual(standard.string(forKey: "bibleScrollPosition"), "7000")
            await sizeChange(launched, widthChanged: false)
            XCTAssertEqual(targetRow(of: launched), 84,
                           "A relaunch went to the offset saved, which is another "
                               + "verse by the next launch.")
            XCTAssertNil(launched.scrollPosition.y)

            // What still goes to the offset.
            for (what, versePerLine, verse, offset) in [
                ("part-way into verse 1, whose row is the top of the chapter", true, "1", 60),
                ("no verse saved", true, nil, 7000),
                ("a verse the chapter has not got", true, "99", 7000),
                ("flowing text, whose row is a paragraph", false, "84", 7000),
            ] as [(String, Bool, String?, CGFloat)] {
                let kept = pane(versePerLine: versePerLine)
                launch(kept, verse: verse, offset: offset)
                await hop()
                XCTAssertNil(targetRow(of: kept), what)
                XCTAssertEqual(kept.scrollPosition.y, offset, what)
                // It lands, in a row the pane then hears of.
                kept.scrollOffsetChanged(sample(offset), from: kept.scrollSurface)
                kept.topmostVerseChanged(verse == "1" ? 1 : 80, from: kept.scrollSurface)
                await hop()
                XCTAssertNil(targetRow(of: kept), what)
            }

            // A bookmark draws the chapter again where it is, part-way into a
            // verse. That is no relaunch.
            let reading = pane(versePerLine: true)
            reading.scrollOffsetChanged(sample(7060), from: reading.scrollSurface)
            reading.topmostVerseChanged(84, from: reading.scrollSurface)
            launch(reading, verse: "84", offset: 7060)
            await hop()
            XCTAssertNil(targetRow(of: reading),
                         "A bookmark moved the page to the top of the verse.")
        }
    }

    /// The commentary comes back to its saved offset if that is in the record it
    /// was saved with, and to the top of that record if it is not.
    ///
    /// Issue #49. A record can be over 6,000 pt long, so where in it the reader
    /// was is worth keeping, and only the offset says. MEASURED (iOS 27.3,
    /// iPhone, 20 pt): MHCC left at Matthew 26:57 opened on the record for 69,
    /// and at Luke 1:57 on the one for 26.
    ///
    /// The reports come in the orders seen in traces of those launches.
    ///
    /// Fails with `checkRestoredRow` doing nothing. The third case needs the
    /// check to outlast a first right answer; the fourth, not to wait for the
    /// landing.
    @MainActor
    func testTheCommentaryComesBackToTheRecordItWasLeftIn() async {
        await withReadingKeysPutBack { standard in
            let hop = { for _ in 0..<10 { await Task.yield() } }
            @MainActor func restored(
                verse: String = "3", offset: CGFloat = 2000
            ) async -> ReaderPaneModel {
                let pane = paneWithASummary()
                // Written on the turn it is read (see `sizeChange`).
                standard.set(verse, forKey: Defaults.commentaryVersePosition)
                pane.pendingRestore = .offset(offset)
                pane.applyPendingWork()
                report(pane, at: 0, row: 0)
                await hop()
                XCTAssertEqual(pane.scrollPosition.y, offset)
                return pane
            }

            let right = await restored()
            report(right, at: 2000, row: 3)
            await hop()
            XCTAssertNil(targetRow(of: right),
                         "The place within the right record was given up.")
            XCTAssertNil(right.scrollPosition.y)

            let wrong = await restored()
            report(wrong, at: 2000, row: 14)
            await hop()
            XCTAssertEqual(targetRow(of: wrong), 3,
                           "The commentary opened on another record.")

            // Verse 5 is in the record for 3, and has no row of its own.
            let covered = await restored(verse: "5")
            report(covered, at: 2000, row: 14)
            await hop()
            XCTAssertEqual(targetRow(of: covered), 3)

            // Still in the summary, whose row was at the top before the landing and
            // has nothing to add.
            let above = await restored(verse: "14")
            report(above, at: 2000, row: nil)
            await hop()
            XCTAssertEqual(targetRow(of: above), 14)

            // An offset past the chapter's end, where another record is.
            let pinned = await restored(offset: 20000)
            report(pinned, at: 6110 - 675, row: 14)
            await hop()
            XCTAssertEqual(targetRow(of: pinned), 3)

            // The right record first, and another once the rows are measured.
            let slipped = await restored()
            report(slipped, at: 2000, row: 3)
            report(slipped, at: 2400, row: 14)
            await hop()
            XCTAssertEqual(targetRow(of: slipped), 3)

            // The landing never reported, only a step on the way and the row.
            let unreported = await restored()
            report(unreported, at: 1400, row: 14)
            await hop()
            XCTAssertEqual(targetRow(of: unreported), 3)

            // The record for verse 1, which a new pane believes it is at anyway.
            let first = await restored()
            report(first, at: 2000, row: 1)
            await hop()
            XCTAssertEqual(targetRow(of: first), 3)

            // The summary is verse 1 in the keys, and so is the record under it.
            let summary = paneWithASummary()
            standard.set("1", forKey: Defaults.commentaryVersePosition)
            summary.pendingRestore = .offset(300)
            summary.applyPendingWork()
            report(summary, at: 300, row: 0)
            await hop()
            XCTAssertNil(targetRow(of: summary))
        }
    }

    /// An offset whose landing is not reported is asked for once more, when the
    /// row it came to rest in is.
    ///
    /// SwiftUI can leave out the last report of a frame. The offset then stays
    /// in the scroll position, and SwiftUI applies it again as a raw content
    /// offset. MEASURED (iOS 27.3, MHCC Luke 1 left 1,150 pt into its record for
    /// verse 26): the text rested 116 pt further on and against the left edge of
    /// the screen, 3 launches in 4.
    ///
    /// Fails with the offset not asked for again, and with it asked for every
    /// time.
    @MainActor
    func testARestoredOffsetIsAskedForAgainIfItsLandingIsNotReported() async {
        await withReadingKeysPutBack { standard in
            let hop = { for _ in 0..<10 { await Task.yield() } }
            // Verse 1 is what a new pane believes, so its row's report changes
            // nothing the pane knows.
            for verse in [3, 1] {
                let pane = paneWithASummary()
                standard.set("\(verse)", forKey: Defaults.commentaryVersePosition)
                pane.pendingRestore = .offset(2000)
                pane.applyPendingWork()
                report(pane, at: 0, row: 0)
                await hop()
                // Emptied, so that what is in it afterwards is what the pane asked
                // for.
                pane.scrollPosition = ScrollPosition(idType: Int.self)
                report(pane, at: 2116, row: verse)
                await hop()
                XCTAssertEqual(pane.scrollPosition.y, 2000,
                               "Verse \(verse): the scroll view was left where a second, "
                                   + "raw use of the offset had put it.")

                pane.scrollPosition = ScrollPosition(idType: Int.self)
                report(pane, at: 2116, row: verse)
                await hop()
                XCTAssertNil(pane.scrollPosition.y, "Asked for a third time.")

                // Its landing ends it as any other does.
                report(pane, at: 2000, row: nil)
                standard.set("0", forKey: "commentaryScrollPosition")
                report(pane, at: 2300, row: nil)
                XCTAssertEqual(standard.string(forKey: "commentaryScrollPosition"), "2300")
            }

            // Nor may the scroll there: the row is then all there is to go by.
            let pane = paneWithASummary()
            standard.set("1", forKey: Defaults.commentaryVersePosition)
            pane.pendingRestore = .offset(2000)
            pane.applyPendingWork()
            report(pane, at: 0, row: 0)
            await hop()
            pane.scrollPosition = ScrollPosition(idType: Int.self)
            pane.topmostVerseChanged(1, from: pane.scrollSurface)
            await hop()
            XCTAssertEqual(pane.scrollPosition.y, 2000)
        }
    }

    /// The check on where a restore came to rest ends when anything else moves
    /// the reader, and a second after the landing in any case: a scroll with no
    /// phase, which VoiceOver may make, is told from the restore's own steps only
    /// by when it comes.
    ///
    /// Fails with any one of them left out.
    @MainActor
    func testARestoredRowIsNotGoneBackToOnceTheReaderHasMoved() async throws {
        try await withReadingKeysPutBack { standard in
            let hop = { for _ in 0..<10 { await Task.yield() } }
            let settled = ReaderPaneModel.landingSettleTime * 1.1
            let moves: [(String, @MainActor (ReaderPaneModel) async throws -> Void)] = [
                ("a finger", { $0.userBeganScrolling() }),
                ("the Read tab reselected", { $0.systemScrollBegan() }),
                // It writes the rows it passes into the position.
                ("the status bar", { $0.scrollPosition.scrollTo(id: 3, anchor: .top) }),
                ("a second gone by", { _ in try await Task.sleep(for: settled) }),
            ]
            for (what, move) in moves {
                let pane = paneWithASummary()
                standard.set("14", forKey: Defaults.commentaryVersePosition)
                pane.pendingRestore = .offset(2000)
                pane.applyPendingWork()
                await hop()
                report(pane, at: 2000, row: 14)
                await hop()

                try await move(pane)
                report(pane, at: 900, row: 3)
                await hop()
                XCTAssertNotEqual(targetRow(of: pane), 14,
                                  "\(what): the reader was taken back.")
                XCTAssertEqual(pane.currentShownVerse, 3, what)
            }

            // The second runs from where the offset stopped, at the chapter's end too.
            let pinned = paneWithASummary()
            standard.set("14", forKey: Defaults.commentaryVersePosition)
            pinned.pendingRestore = .offset(20000)
            pinned.applyPendingWork()
            await hop()
            report(pinned, at: 6110 - 675, row: 14)
            await hop()
            try await Task.sleep(for: settled)
            report(pinned, at: 900, row: 3)
            await hop()
            XCTAssertNil(targetRow(of: pinned), "The reader was taken back to the chapter's end.")

            // In the turn of the report itself, with the check still to run: the
            // other pane turns the page, this one does, or the Read tab is tapped.
            for (what, move, row) in [
                ("another chapter owed",
                 { $0.deferRender(of: "Genesis 2", restore: .chapterStart) }, nil),
                ("another chapter", { pane in
                    pane.pendingRestore = .chapterStart
                    pane.applyPendingWork()
                    self.report(pane, at: 60, row: 3)
                }, nil),
                ("the top of the chapter", { $0.scrollToChapterTop() }, 0),
            ] as [(String, @MainActor (ReaderPaneModel) -> Void, Int?)] {
                let pane = paneWithASummary()
                standard.set("14", forKey: Defaults.commentaryVersePosition)
                pane.pendingRestore = .offset(2000)
                pane.applyPendingWork()
                await hop()
                report(pane, at: 2000, row: 3)
                move(pane)
                await hop()
                XCTAssertEqual(targetRow(of: pane), row, what)
            }
        }
    }

    /// Flowing text comes back to its saved offset, unless the first verse of the
    /// saved verse's paragraph is nearer to it than the verse the offset came to
    /// rest on.
    ///
    /// A paragraph can be gone to only at its first verse. MEASURED (iOS 27.3,
    /// iPhone, 20 pt): Matthew 26:42 opened on 68, and now opens on 36; 57, which
    /// starts a paragraph, opened on 68, its last.
    ///
    /// Fails with the paragraphs compared and not the distances, and with nothing
    /// gone to.
    @MainActor
    func testFlowingTextGoesToTheSavedParagraphOnlyWhereThatIsNearer() async {
        await withReadingKeysPutBack { standard in
            // Matthew 26's paragraphs from verse 36 on.
            let chapter = ChapterDocument(verses: (1...75).map { number in
                var verse = ChapterVerse(number: number)
                verse.startsParagraph = [1, 36, 47, 57, 69].contains(number)
                return verse
            })
            for (saved, landed, row) in [
                (42, 68, 36), (67, 69, nil), (67, 68, nil), (57, 68, 57), (42, 45, nil), (69, 42, 69),
            ] as [(Int, Int, Int?)] {
                let pane = ReaderPaneModel(mode: .bible)
                pane.versePerLine = false
                pane.document = chapter
                standard.set("\(saved)", forKey: Defaults.bibleVersePosition)
                pane.pendingRestore = .offset(2000)
                pane.applyPendingWork()
                for _ in 0..<10 { await Task.yield() }
                report(pane, at: 2000, row: landed)
                for _ in 0..<10 { await Task.yield() }
                XCTAssertEqual(targetRow(of: pane), row, "Left at \(saved), landed on \(landed)")
            }

            // Landed on a heading, or between two paragraphs. No verse reports there,
            // and what does is not taken for the reader's place.
            for (saved, beside, row) in [(42, 68, 36), (67, 69, nil)] as [(Int, Int, Int?)] {
                let pane = ReaderPaneModel(mode: .bible)
                pane.versePerLine = false
                pane.document = chapter
                standard.set("\(saved)", forKey: Defaults.bibleVersePosition)
                pane.pendingRestore = .offset(2000)
                pane.applyPendingWork()
                for _ in 0..<10 { await Task.yield() }
                report(pane, at: 2000, row: nil)
                pane.gapAtTop(nextTo: beside, from: pane.scrollSurface)
                XCTAssertEqual(pane.currentShownVerse, 1)
                for _ in 0..<10 { await Task.yield() }
                XCTAssertEqual(targetRow(of: pane), row, "Left at \(saved), beside \(beside)")
            }

            // Nor is one in a page that is being turned away.
            let turned = ReaderPaneModel(mode: .bible)
            turned.versePerLine = false
            turned.document = chapter
            standard.set("42", forKey: Defaults.bibleVersePosition)
            turned.pendingRestore = .offset(2000)
            turned.applyPendingWork()
            for _ in 0..<10 { await Task.yield() }
            report(turned, at: 2000, row: nil)
            turned.gapAtTop(nextTo: 68, from: turned.scrollSurface - 1)
            for _ in 0..<10 { await Task.yield() }
            XCTAssertNil(targetRow(of: turned))
        }
    }

    /// The space between two paragraphs and the headings of flowing text say when
    /// they are at the top, so a restore that comes to rest on one is still checked.
    ///
    /// On screen, because only the rows know where they are. The paragraphs are all
    /// alike, so the content's height says where each one ends.
    ///
    /// Fails with `reportsGapAtTop` taken off either.
    @MainActor
    func testARestoreThatLandsBetweenParagraphsIsChecked() throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        @MainActor func scrollView(in view: UIView) -> UIScrollView? {
            if let view = view as? UIScrollView { return view }
            return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
        }
        // Until it is so, and not for a set time: on a Mac busy with builds 0.3 s was
        // not always enough.
        @MainActor func settle(until isSo: () -> Bool) {
            let deadline = Date(timeIntervalSinceNow: 10)
            repeat {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
            } while !isSo() && Date() < deadline
        }
        withPreservedPanePositionKeys { standard, _ in
            // The space is 11 pt, and the heading about 40 with what is round it.
            for (what, headed, past) in [
                ("the space under a paragraph", false, -5), ("a heading", true, 15),
            ] as [(String, Bool, CGFloat)] {
                let pane = ReaderPaneModel(mode: .bible)
                pane.versePerLine = false
                pane.textStyle = ChapterTextRenderer.Style(
                    fontName: "Georgia", fontSize: 20, lineSpacingMultiple: 1.4
                )
                // Eight paragraphs of five verses, from 11, all of two figures.
                pane.document = ChapterDocument(verses: (11...50).map { number in
                    var verse = ChapterVerse(number: number, runs: [InlineRun(
                        text: "In the beginning God created the heaven and the earth, "
                            + "and so on and so forth for long enough to fill an iPad's page."
                    )])
                    verse.startsParagraph = number % 5 == 1
                    if headed, verse.startsParagraph {
                        verse.headings = [ChapterHeading(
                            runs: [InlineRun(text: "A title.")], isCanonical: false
                        )]
                    }
                    return verse
                })
                let window = UIWindow(windowScene: scene)
                window.rootViewController = UIHostingController(
                    rootView: ChapterTextView(pane: pane)
                )
                window.isHidden = false
                defer { window.isHidden = true }
                var height: CGFloat = 0
                settle {
                    let last = height
                    height = scrollView(in: window)?.contentSize.height ?? 0
                    return height > 1000 && height == last
                }
                let paragraph = height / 8

                // Saved in the seventh paragraph, and landed where the third begins.
                standard.set("41", forKey: Defaults.bibleVersePosition)
                pane.pendingRestore = .offset(paragraph * 2 + past)
                pane.applyPendingWork()
                settle { targetRow(of: pane) != nil }
                XCTAssertEqual(targetRow(of: pane), 41, "Landed on \(what).")
            }
        }
    }

    /// A size change that falls on a restore's landing does not lose the check on
    /// where it came to rest.
    ///
    /// The reader is laid out in steps at a launch, so one often does (MEASURED:
    /// `checkRestoredRow`). Flowing Psalms 119, saved at 97, then stayed on 105 and
    /// had 106 saved over it.
    @MainActor
    func testARestoredRowIsCheckedThoughASizeChangeFallsOnTheLanding() async throws {
        try await withReadingKeysPutBack { standard in
            let hop = { for _ in 0..<10 { await Task.yield() } }
            @MainActor func restored(
                verse: String, offset: CGFloat = 2000
            ) async -> ReaderPaneModel {
                let pane = paneWithASummary()
                standard.set(verse, forKey: Defaults.commentaryVersePosition)
                pane.pendingRestore = .offset(offset)
                pane.applyPendingWork()
                report(pane, at: 0, row: 0)
                await hop()
                return pane
            }
            for widthChanged in [false, true] {
                // The landing heard, and the check still to run.
                let heard = await restored(verse: "3")
                report(heard, at: 2000, row: 14)
                await sizeChange(heard, widthChanged: widthChanged)
                await hop()
                XCTAssertEqual(targetRow(of: heard), 3, "width changed: \(widthChanged)")

                // Nothing heard but while the reports are being dropped.
                let unheard = await restored(verse: "3")
                unheard.prepareForSizeChange()
                report(unheard, at: 2000, row: 14)
                unheard.restoreAfterSizeChange(widthChanged: widthChanged)
                await hop()
                XCTAssertEqual(targetRow(of: unheard), 3, "width changed: \(widthChanged)")

                // The right record: its place is kept, and the second in which the
                // reader can still be taken back has begun.
                let right = await restored(verse: "14")
                right.prepareForSizeChange()
                report(right, at: 2000, row: 14)
                right.restoreAfterSizeChange(widthChanged: widthChanged)
                await hop()
                XCTAssertNil(targetRow(of: right), "The place within the record was given up.")
                XCTAssertNil(right.scrollPosition.y)
                try await Task.sleep(for: ReaderPaneModel.landingSettleTime * 1.1)
                report(right, at: 900, row: 3)
                await hop()
                XCTAssertNil(targetRow(of: right), "The reader was taken back.")
            }

            // Only the row heard while the reports are being dropped, and then the end
            // of the chapter, short of the offset, which is all the landing there is.
            let pinned = await restored(verse: "3", offset: 9000)
            pinned.prepareForSizeChange()
            pinned.topmostVerseChanged(14, from: pinned.scrollSurface)
            pinned.restoreAfterSizeChange(widthChanged: false)
            await hop()
            XCTAssertNil(targetRow(of: pinned))
            report(pinned, at: 6110 - 675, row: nil)
            await hop()
            XCTAssertEqual(targetRow(of: pinned), 3)

            // A newer restore is not over because the scroll view is where the one
            // before it was going.
            let newer = await restored(verse: "14")
            newer.prepareForSizeChange()
            report(newer, at: 2000, row: 14)
            newer.restoreAfterSizeChange(widthChanged: false)
            newer.pendingRestore = .offset(4000)
            newer.applyPendingWork()
            await hop()
            standard.set("4000", forKey: "commentaryScrollPosition")
            report(newer, at: 2100, row: nil)
            XCTAssertEqual(standard.string(forKey: "commentaryScrollPosition"), "4000",
                           "A place passed on the way was saved.")
        }
    }

    /// A commentary restored to its record for verse 1 is known to be there, though
    /// verse 1 is what a new pane takes itself to be at, and a turn keeps it. What
    /// the turn leaves the scroll view at is what is saved.
    ///
    /// MEASURED (iOS 27.3): an iPhone turned there showed the end of the summary, and
    /// an iPad turned there and back opened inside the summary at the next launch,
    /// at landscape's offset.
    @MainActor
    func testATurnAtARestoredRecordForVerseOneKeepsItsPlace() async {
        await withReadingKeysPutBack { standard in
            let hop = { for _ in 0..<10 { await Task.yield() } }
            let pane = paneWithASummary()
            standard.set("1", forKey: Defaults.commentaryVersePosition)
            pane.pendingRestore = .offset(246)
            pane.applyPendingWork()
            report(pane, at: 0, row: 0)
            await hop()
            // The row reports ahead of the landing.
            pane.topmostVerseChanged(1, from: pane.scrollSurface)
            report(pane, at: 246, row: nil)
            await hop()

            for offset in [183, 246] as [CGFloat] {
                pane.prepareForSizeChange()
                pane.restoreAfterSizeChange(widthChanged: true)
                // Its reports are dropped until the hop is over.
                report(pane, at: offset, row: 1)
                await hop()
                XCTAssertEqual(targetRow(of: pane), 1)
                // Saved, so the bars settling ask nothing of a scroll view that is
                // there: an offset not known sends it to the row again. The key is
                // not read, a hop after it was written (`sizeChange`).
                let asked = pane.scrollPosition
                await sizeChange(pane, widthChanged: false)
                XCTAssertEqual(pane.scrollPosition, asked, "The turn's \(offset) was not saved.")
            }
        }
    }

    /// A verse picked while a pane is hidden is where that pane opens after a
    /// relaunch, if the pane was not shown in between.
    ///
    /// Only its verse is saved. The offset beside it is the one the pane was left at,
    /// "0" at the top of a chapter, or none on a new install. MEASURED (iOS 27.3):
    /// John 5:24 picked in the commentary, and the Bible opened on verse 1 under the
    /// title for 24.
    @MainActor
    func testAVersePickedForTheHiddenPaneIsWhereARelaunchOpensIt() async {
        let standard = UserDefaults.standard
        let vplKey = standard.psModuleKey(Defaults.vplPreference, BundledModules.bible)
        let interlinearKey = standard.psModuleKey(
            Defaults.interlinearPreference, BundledModules.bible
        )
        let display = [vplKey, interlinearKey].map { standard.object(forKey: $0) }
        defer {
            for (key, value) in zip([vplKey, interlinearKey], display) {
                standard.set(value, forKey: key)
            }
        }
        standard.set(false, forKey: interlinearKey)
        await withReadingKeysPutBack { standard in
            let hop = { for _ in 0..<10 { await Task.yield() } }
            for (versePerLine, offset) in [(true, "0"), (false, "0"), (true, nil)] as [(Bool, String?)] {
                standard.set(versePerLine, forKey: vplKey)
                // Written on the turn they are read (see `sizeChange`).
                standard.set("John 5", forKey: Defaults.lastRef)
                for (verseKey, scrollKey) in [
                    (Defaults.bibleVersePosition, "bibleScrollPosition"),
                    (Defaults.commentaryVersePosition, "commentaryScrollPosition"),
                ] {
                    standard.set("24", forKey: verseKey)
                    if let offset {
                        standard.set(offset, forKey: scrollKey)
                    } else {
                        standard.removeObject(forKey: scrollKey)
                    }
                }
                let workspace = ReadingWorkspaceModel()
                workspace.displayChapter("John 5", polling: .bible, restore: .scroll)
                XCTAssertEqual(workspace.commentary.pendingRestore, .offset(0))
                workspace.mode = .commentary
                await hop()
                for pane in [workspace.bible, workspace.commentary] {
                    let row = targetRow(of: pane)
                    XCTAssertNotNil(row, "\(pane.mode), Verse Per Line \(versePerLine): the "
                                    + "pane was left at the top of the chapter.")
                    if pane.mode == .bible, versePerLine { XCTAssertEqual(row, 24) }
                    if pane.mode == .commentary { XCTAssertGreaterThan(row ?? 0, 1) }
                }
            }

            // Verse 1 at the top is the top.
            let atTop = paneWithASummary()
            standard.set("1", forKey: Defaults.commentaryVersePosition)
            atTop.pendingRestore = .offset(0)
            atTop.applyPendingWork()
            await hop()
            XCTAssertNil(targetRow(of: atTop))

            // A verse the chapter has not got was not picked in it.
            let short = ReaderPaneModel(mode: .bible)
            short.document = ChapterDocument(
                verses: (1...47).map { ChapterVerse(number: $0) }
            )
            standard.set("99", forKey: Defaults.bibleVersePosition)
            short.pendingRestore = .offset(0)
            short.applyPendingWork()
            await hop()
            XCTAssertNil(targetRow(of: short))
        }
    }

    /// A commentary not shown since the launch keeps the place it was left at when
    /// the Bible is drawn again for another text size or a display toggle.
    ///
    /// Issue #42, by another way. The commentary owes the chapter at its offset, and
    /// the redraw put its verse in place of that: past the summary, for verse 1, and
    /// to the top of a record for a reader part-way down it.
    @MainActor
    func testARedrawKeepsThePlaceOfACommentaryNotShownYet() async {
        await withReadingKeysPutBack { standard in
            for (verse, offset) in [("1", "0"), ("1", "300"), ("36", "4976")] {
                standard.set("Genesis 1", forKey: Defaults.lastRef)
                standard.set("1", forKey: Defaults.bibleVersePosition)
                standard.set(verse, forKey: Defaults.commentaryVersePosition)
                standard.set(offset, forKey: "commentaryScrollPosition")
                let workspace = ReadingWorkspaceModel()
                workspace.displayChapter("Genesis 1", polling: .bible, restore: .scroll)
                workspace.redisplayWithDefaults()
                XCTAssertEqual(workspace.commentary.pendingRestore,
                               .offset(CGFloat(Double(offset) ?? -1)),
                               "Left at verse \(verse), offset \(offset).")

                // A verse picked is another matter, and so is another chapter.
                workspace.selectReference(bookName: "Genesis", chapter: 1, verse: 7)
                XCTAssertEqual(workspace.commentary.pendingRestore, .verse(7))

                let moved = ReadingWorkspaceModel()
                standard.set(offset, forKey: "commentaryScrollPosition")
                moved.displayChapter("Genesis 1", polling: .bible, restore: .scroll)
                standard.set("5", forKey: Defaults.commentaryVersePosition)
                moved.displayChapter("Genesis 2", polling: .bible, restore: .verse)
                XCTAssertEqual(moved.commentary.pendingRestore, .verse(5),
                               "Genesis 2 will open at an offset saved in Genesis 1.")
            }

            // What `verseRestore` answers for a pane that has rows: the summary only
            // for verse 1, and only for a pane nothing has sent to the record.
            let pane = paneWithASummary()
            XCTAssertEqual(pane.verseRestore(1, of: nil), .summary)
            XCTAssertEqual(pane.verseRestore(5, of: nil), .verse(5))
            pane.pendingRestore = .verse(1)
            pane.applyPendingWork()
            for _ in 0..<10 { await Task.yield() }
            report(pane, at: 0, row: 0)
            XCTAssertEqual(pane.verseRestore(1, of: nil), .verse(1),
                           "The row passed on the way was taken for the landing's.")
        }
    }

    // MARK: Chapters prepared ahead

    /// Sets the display menu's keys for the length of `body`, and puts them back.
    private func withDisplay(
        _ values: [String: Bool], _ body: () async throws -> Void
    ) async rethrows {
        let standard = UserDefaults.standard
        let keys = ["strongsPreference", "strongsUnderlinePreference", "strongsInvisiblePreference",
                    "morphPreference", "footnotesPreference", "headingsPreference",
                    "redLetterPreference", "vplPreference", "interlinearPreference"].map { "\($0)_KJV" }
            + [Defaults.lastRef, Defaults.bibleVersePosition, Defaults.commentaryVersePosition,
               "bibleScrollPosition", "commentaryScrollPosition"]
        let saved = keys.map { standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { standard.set(value, forKey: key) } }
        for (key, value) in values { standard.set(value, forKey: "\(key)_KJV") }
        try await body()
    }

    /// A chapter shown from one prepared ahead is the chapter built on the spot, whatever
    /// the display menu asks for: the same text, links, colours and original words.
    @MainActor
    func testAPreparedChapterIsTheChapterBuiltOnTheSpot() async throws {
        let bookmarks = PSBookmarks.default()
        let saved = bookmarks.children
        defer { bookmarks.children = saved }
        bookmarks.children = [PSBookmarkFolder(
            name: "", dateAdded: nil, dateLastAccessed: nil, rgbHexString: "#FF0000",
            children: [PSBookmark(name: "", dateAdded: nil, dateLastAccessed: nil,
                                  bibleReference: "John 3:16")]
        )]
        let reader = PSContentReader.shared
        for (strongs, display) in [
            (["strongsPreference": false], StrongsDisplay.off),
            (["strongsPreference": true, "strongsInvisiblePreference": false,
              "strongsUnderlinePreference": false], .numbers),
            (["strongsPreference": true, "strongsInvisiblePreference": false,
              "strongsUnderlinePreference": true], .words),
            (["strongsPreference": true, "strongsInvisiblePreference": true], .invisible),
        ] {
            for original in [true, false] {
                let settings = strongs.merging([
                    "interlinearPreference": original, "morphPreference": true,
                    "headingsPreference": true, "footnotesPreference": true,
                    "redLetterPreference": true,
                ]) { $1 }
                try await withDisplay(settings) {
                    let workspace = ReadingWorkspaceModel()
                    workspace.selectReference(bookName: "Romans", chapter: 1, verse: 1)
                    workspace.selectReference(bookName: "John", chapter: 3, verse: 1)
                    let shown = workspace.bible

                    var options = reader.options(forModule: "KJV")
                    options.morphs = !original
                    let built = try XCTUnwrap(reader.chapterDocument(
                        module: "KJV", ref: "John 3", kind: .bible, options: options
                    ))
                    XCTAssertEqual(built.verses.filter { $0.highlightColour != nil }.map(\.number), [16])
                    var tagged = options
                    tagged.strongs = true
                    let expected = display.linksWords ? ChapterTextRenderer.annotatingStrongs(
                        highlighting: [], linkingWords: true,
                        underliningWords: display == .words,
                        wordMaps: reader.wordMaps(module: "KJV", ref: "John 3"),
                        taggedIn: try XCTUnwrap(reader.chapterDocument(
                            module: "KJV", ref: "John 3", kind: .bible, options: tagged
                        )),
                        in: built
                    ) : built
                    XCTAssertEqual(shown.document, expected, "\(display), original \(original)")
                    XCTAssertEqual(shown.interlinear != nil, original)
                }
            }
        }
    }

    /// Once a chapter has been on the page for a moment the ones either side of it are
    /// ready, and a page turn builds nothing. A setting changed since is not served what
    /// was made for the old one.
    @MainActor
    func testTheChaptersEitherSideAreReadyForAPageTurn() async throws {
        try await withDisplay([
            "strongsPreference": true, "strongsInvisiblePreference": true,
            "interlinearPreference": true, "morphPreference": true, "headingsPreference": false,
        ]) {
            let workspace = ReadingWorkspaceModel()
            workspace.selectReference(bookName: "John", chapter: 3, verse: 1)
            let pane = workspace.bible
            func request(_ ref: String) -> PreparedChapter.Request {
                PreparedChapter.Request(
                    module: "KJV", ref: ref, mode: .bible,
                    options: PSContentReader.shared.options(forModule: "KJV"),
                    strongs: .current(forModule: "KJV"), showsOriginal: true
                )
            }
            XCTAssertNotNil(pane.preparedChapters.ready(request("John 3")))
            XCTAssertNil(pane.preparedChapters.ready(request("John 4")))
            await pane.neighbourPreparation?.value
            let next = try XCTUnwrap(pane.preparedChapters.ready(request("John 4")))
            XCTAssertNotNil(pane.preparedChapters.ready(request("John 2")))
            // Preparing is not showing.
            XCTAssertEqual(UserDefaults.standard.string(forKey: Defaults.lastRef), "John 3")
            XCTAssertEqual(pane.document, pane.preparedChapters.ready(request("John 3"))?.document)

            workspace.nextChapter()
            XCTAssertEqual(pane.document, next.document)
            XCTAssertEqual(pane.interlinear, next.interlinear)

            UserDefaults.standard.set(true, forKey: "headingsPreference_KJV")
            XCTAssertNil(pane.preparedChapters.ready(request("John 3")))
            workspace.previousChapter()
            XCTAssertTrue(pane.document.verses.contains { !$0.headings.isEmpty },
                          "The chapter was shown as it was prepared, without its title.")

            // The last chapter has one neighbour.
            workspace.selectReference(bookName: "Revelation", chapter: 22, verse: 1)
            await pane.neighbourPreparation?.value
            XCTAssertNotNil(pane.preparedChapters.ready(request("Revelation 21")))
        }
    }

    // MARK: Saving while the scroll view moves

    /// A report at `offset` with `verse` at the top, as a scroll makes them.
    @MainActor
    private func scroll(_ pane: ReaderPaneModel, to offset: CGFloat, verse: Int) {
        pane.scrollOffsetChanged(
            ReaderScrollSample(offset: offset, contentHeight: 5000, containerHeight: 675),
            from: pane.scrollSurface
        )
        pane.topmostVerseChanged(verse, from: pane.scrollSurface)
    }

    /// A scroll view that is moving reports at every frame, and its position is saved when
    /// it stops. The title does not wait.
    @MainActor
    func testAMovingReaderSavesItsPlaceWhenItComesToRest() {
        withPreservedReadingKeys { standard in
            standard.set("Genesis 1", forKey: Defaults.lastRef)
            let pane = ReaderPaneModel(mode: .bible)
            scroll(pane, to: 100, verse: 2)
            XCTAssertEqual(standard.string(forKey: "bibleScrollPosition"), "100")

            pane.scrollPhaseChanged(isMoving: true, from: pane.scrollSurface)
            for step in 1...20 { scroll(pane, to: 100 + CGFloat(step) * 40, verse: 2 + step / 4) }
            XCTAssertEqual(standard.string(forKey: "bibleScrollPosition"), "100",
                           "The position was saved with the reader still moving.")
            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "2")
            XCTAssertEqual(pane.chrome.title, "Gen 1:7")

            pane.scrollPhaseChanged(isMoving: false, from: pane.scrollSurface)
            XCTAssertEqual(standard.string(forKey: "bibleScrollPosition"), "900")
            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "7")

            // At rest every report is saved at once, as one with no phase always is.
            scroll(pane, to: 950, verse: 8)
            XCTAssertEqual(standard.string(forKey: "bibleScrollPosition"), "950")
            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "8")
        }
    }

    /// A scroll that does not stop is saved as it goes: an app that ends with no warning
    /// loses half a second and not the whole of it.
    @MainActor
    func testALongScrollIsSavedAsItGoes() async throws {
        let standard = UserDefaults.standard
        let keys = [Defaults.lastRef, Defaults.bibleVersePosition, "bibleScrollPosition"]
        let saved = keys.map { standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { standard.set(value, forKey: key) } }
        let pane = ReaderPaneModel(mode: .bible)
        pane.scrollPhaseChanged(isMoving: true, from: pane.scrollSurface)
        scroll(pane, to: 340, verse: 5)
        let saving = try XCTUnwrap(pane.savingTask)
        // One wait, however many reports.
        scroll(pane, to: 380, verse: 6)
        XCTAssertEqual(pane.savingTask, saving)
        await saving.value
        XCTAssertEqual(standard.string(forKey: "bibleScrollPosition"), "380")
        XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "6")
        XCTAssertNil(pane.savingTask)
    }

    /// What is waiting to be saved is a place in the past as soon as something else says
    /// where the reader is to be. Saved after it, it would go over the newer place: the
    /// next launch, or the next display toggle, would open at a verse of the chapter left.
    @MainActor
    func testAPlaceNotYetSavedNeverGoesOverANewerOne() {
        withPreservedReadingKeys { standard in
            standard.set("Genesis 1", forKey: Defaults.lastRef)
            let session = AppSession()
            let workspace = ReadingWorkspaceModel(session: session)
            workspace.redisplay(pane: .bible, restore: .verse)
            let pane = workspace.bible
            var moves = 0
            // Each to a place of its own: a report of the same one says nothing new.
            @MainActor func moveMidway() {
                pane.scrollPhaseChanged(isMoving: true, from: pane.scrollSurface)
                pane.userBeganScrolling()
                moves += 1
                scroll(pane, to: 1200 + CGFloat(moves) * 10, verse: 10 + moves)
            }
            @MainActor func settle(_ verse: String, _ offset: String?, _ message: String,
                        line: UInt = #line) {
                XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), verse,
                               message, line: line)
                if let offset {
                    XCTAssertEqual(standard.string(forKey: "bibleScrollPosition"), offset,
                                   message, line: line)
                }
                XCTAssertNil(pane.savingTask, message, line: line)
                pane.savePosition()
                XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), verse,
                               message, line: line)
            }

            moveMidway()
            workspace.nextChapter()
            settle("1", "0", "A page turn")

            moveMidway()
            workspace.selectReference(bookName: "Genesis", chapter: 1, verse: 4)
            settle("4", nil, "The reference picker")

            moveMidway()
            session.replayPendingURL()
            XCTAssertTrue(session.open(URL(string: "sword://Bible/John%203:16")))
            settle("16", nil, "A link")

            // A switch to the commentary leaves the Bible where it had got to.
            moveMidway()
            workspace.mode = .commentary
            settle("14", "1240", "A switch of panes")
            workspace.mode = .bible

            // And a redisplay goes by the place on screen, not the one saved before it.
            pane.scrollPhaseChanged(isMoving: false, from: pane.scrollSurface)
            scroll(pane, to: 300, verse: 3)
            moveMidway()
            workspace.redisplayWithDefaults()
            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "15")
        }
    }

    // MARK: Page-turn slide

    /// The scroll view a page turn leaves stays on screen until its slide ends,
    /// still coasting on any flick it had, and keeps reporting where it is — in
    /// the chapter being LEFT. Measured on the simulator, paging straight after a
    /// flick: 26 such reports in the 420 ms after the new chapter's position was
    /// persisted. One of them getting through reopens the new chapter at the old
    /// one's offset, and titles it with the old one's verse.
    @MainActor
    func testAScrollViewBeingLeftCannotOverwriteTheNewChaptersPosition() {
        withPreservedPanePositionKeys { standard, scrollKey in
            let pane = ReaderPaneModel(mode: .bible)
            let leaving = pane.scrollSurface
            pane.pendingRestore = .chapterStart
            pane.applyPendingWork()

            pane.scrollOffsetChanged(
                ReaderScrollSample(offset: 1594, contentHeight: 2138, containerHeight: 675),
                from: leaving
            )
            pane.topmostVerseChanged(10, from: leaving)
            XCTAssertEqual(standard.string(forKey: scrollKey), "0",
                           "The scroll view being left persisted its offset.")
            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "1",
                           "The scroll view being left persisted its verse.")

            // The scroll view that replaced it reports as usual.
            pane.scrollOffsetChanged(
                ReaderScrollSample(offset: 300, contentHeight: 2138, containerHeight: 675),
                from: pane.scrollSurface
            )
            pane.topmostVerseChanged(4, from: pane.scrollSurface)
            XCTAssertEqual(standard.string(forKey: scrollKey), "300")
            XCTAssertEqual(standard.string(forKey: Defaults.bibleVersePosition), "4")
        }
    }

    /// The slide is keyed on `pageTurn`, and only the pane on screen gets one.
    ///
    /// The other pane is handed the same chapter start and bumps its scroll
    /// surface when it is next shown. That is a pane appearing, not a page
    /// turning: were the slide keyed on the surface, switching Bible ⇄ commentary
    /// after paging would slide in a chapter change made some time ago.
    @MainActor
    func testOnlyThePaneOnScreenTurnsAPage() {
        withPreservedReadingKeys { standard in
            standard.set("Genesis 2", forKey: Defaults.lastRef)
            let workspace = ReadingWorkspaceModel()

            workspace.nextChapter()
            XCTAssertEqual(workspace.bible.pageTurn,
                           ReaderPaneModel.PageTurn(count: 1, forward: true))
            workspace.previousChapter()
            XCTAssertEqual(workspace.bible.pageTurn,
                           ReaderPaneModel.PageTurn(count: 2, forward: false))
            XCTAssertEqual(workspace.commentary.pageTurn.count, 0)

            // Draining the deferred page swaps the commentary's scroll view...
            let surface = workspace.commentary.scrollSurface
            workspace.mode = .commentary
            XCTAssertEqual(workspace.commentary.scrollSurface, surface + 1)
            // ...without a page turn to animate.
            XCTAssertEqual(workspace.commentary.pageTurn.count, 0)

            // Paging the commentary is its own page turn, and not the Bible's.
            workspace.nextChapter()
            XCTAssertEqual(workspace.commentary.pageTurn,
                           ReaderPaneModel.PageTurn(count: 1, forward: true))
            XCTAssertEqual(workspace.bible.pageTurn.count, 2)
        }
    }

    // MARK: Reader bar

    /// Where the blur under the status bar ends: Safari's height for each kind of
    /// status bar (MEASURED, iOS 27.3: 49 pt on an iPhone 18 Pro, 34 on a 17e). On
    /// every one it stops short of the navigation bar, which starts at the inset.
    func testTheStatusBarBlurEndsWhereSafarisDoes() {
        XCTAssertEqual(StatusBarBlur.height(topInset: 62), 49)
        XCTAssertEqual(StatusBarBlur.height(topInset: 47), 34)
        XCTAssertEqual(StatusBarBlur.height(topInset: 32), 32, "An iPad's is covered whole.")
        XCTAssertEqual(StatusBarBlur.height(topInset: 20), 20)
        XCTAssertEqual(StatusBarBlur.height(topInset: 0), 0,
                       "With no status bar there is nothing to blur.")
    }

    /// The strip is a scroll view over the status bar, so it must not take what is
    /// meant for the reader: a touch, or the tap on the status bar that scrolls the
    /// chapter to its top.
    func testTheStatusBarBlurTakesNothingFromTheReader() {
        let view = StatusBarBlur.StripView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        XCTAssertFalse(view.strip.scrollsToTop)
        XCTAssertNil(view.hitTest(CGPoint(x: 200, y: 20), with: nil))
        XCTAssertTrue(view.accessibilityElementsHidden)

        let window = UIWindow(frame: view.frame)
        window.addSubview(view)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        XCTAssertEqual(view.strip.frame, CGRect(
            x: 0, y: 0, width: 402,
            height: StatusBarBlur.height(topInset: window.safeAreaInsets.top)
        ))
        XCTAssertEqual(view.strip.contentSize, view.strip.bounds.size,
                       "UIKit draws no effect for a scroll view with nothing in it.")
        XCTAssertFalse(view.strip.topEdgeEffect.isHidden)
        XCTAssertTrue(view.strip.bottomEdgeEffect.isHidden)
    }

    /// The blur closes upwards and comes back, and the strip under it stays where it is:
    /// UIKit draws no effect for one that is not under the status bar.
    @MainActor
    func testTheStatusBarBlurClosesOverItsStrip() throws {
        let view = StatusBarBlur.StripView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let scene = try XCTUnwrap(ReaderReferenceFit.appWindow?.windowScene)
        let window = UIWindow(windowScene: scene)
        window.addSubview(view)
        view.layoutIfNeeded()
        let strip = view.strip.frame
        let open = view.strip.superview?.frame
        XCTAssertGreaterThan(strip.height, 0, "The window has no status bar to blur.")
        XCTAssertEqual(open?.height, strip.height)
        XCTAssertEqual(view.strip.superview?.clipsToBounds, true,
                       "Closed, it would still show all of the blur.")

        view.isRaised = true
        view.layoutIfNeeded()
        XCTAssertEqual(view.strip.superview?.frame.height, 0)
        XCTAssertEqual(view.strip.frame, strip)

        view.isRaised = false
        view.layoutIfNeeded()
        XCTAssertEqual(view.strip.superview?.frame, open)
    }

    // MARK: Fullscreen

    private func sum(_ live: EdgeInsets, _ padding: EdgeInsets) -> EdgeInsets {
        EdgeInsets(top: live.top + padding.top, leading: live.leading + padding.leading,
                   bottom: live.bottom + padding.bottom, trailing: live.trailing + padding.trailing)
    }

    /// The safe area and the padding together are what the chapter is laid out in, and
    /// they never change: not as the bars go, in however many steps, and not as they
    /// come back. Each case is MEASURED (iOS 27.3) but the last, a side bar that gives
    /// its space up, which an iPhone Duo's was not seen to do.
    func testTheChapterKeepsItsSpaceWhileTheBarsGoAndComeBack() {
        func insets(_ top: CGFloat, _ bottom: CGFloat, _ trailing: CGFloat = 0) -> EdgeInsets {
            EdgeInsets(top: top, leading: 0, bottom: bottom, trailing: trailing)
        }
        let cases: [(String, CGSize, shown: EdgeInsets, steps: [EdgeInsets])] = [
            ("iPhone 18 Pro", CGSize(width: 402, height: 874), insets(116, 83), [insets(116, 34)]),
            ("iPad Pro 11-inch", CGSize(width: 834, height: 1210), insets(86, 20), [insets(64, 20)]),
            ("iPad mini", CGSize(width: 756, height: 1158), insets(144, 20),
             [insets(122, 20), insets(64, 20)]),
            ("iPhone Duo", CGSize(width: 466, height: 678), insets(82, 34, 84), [insets(82, 34, 84)]),
            ("A side bar", CGSize(width: 466, height: 678), insets(82, 34, 84), [insets(82, 34, 0)]),
        ]
        for (name, window, shown, steps) in cases {
            var hold = ReaderInsetHold()
            func check(_ live: EdgeInsets, _ when: String) {
                XCTAssertEqual(sum(live, hold.padding(live: live, in: window)), shown,
                               "\(name), \(when)")
            }
            XCTAssertEqual(hold.padding(live: steps[0], in: window), EdgeInsets(),
                           "\(name): with the bars showing the safe area is the system's own.")

            hold.hide(live: shown, in: window)
            check(shown, "before the bars have gone")
            for live in steps {
                check(live, "as they go")
                hold.measured(live: live, in: window)
                check(live, "once measured")
            }
            hold.bringBack(live: steps.last!, in: window)
            for live in steps.reversed() + [shown] { check(live, "as they come back") }
            // Away again before they are all the way back.
            hold.hide(live: steps[0], in: window)
            check(steps.last!, "as they go a second time")
            hold.bringBack(live: steps.last!, in: window)
            hold.finish()
            XCTAssertEqual(hold.phase, .shown)
            XCTAssertEqual(hold.padding(live: shown, in: window), EdgeInsets(), name)
        }
    }

    /// Turned in fullscreen, an iPhone's page keeps the space the tab bar had under it
    /// and nothing else, and it holds still there as the bars come back. The insets are
    /// MEASURED (iPhone 18 Pro, iOS 27.3), the turn's own included, which come before its
    /// size and are not the bars going.
    func testThePaddingSurvivesATurnOfAnIPhone() {
        let portrait = CGSize(width: 402, height: 874)
        let landscape = CGSize(width: 874, height: 402)
        let hidden = EdgeInsets(top: 116, leading: 0, bottom: 34, trailing: 0)
        let turning = EdgeInsets(top: 78, leading: 62, bottom: 20, trailing: 0)
        let turned = EdgeInsets(top: 78, leading: 62, bottom: 20, trailing: 62)
        let tabBar = EdgeInsets(top: 0, leading: 0, bottom: 49, trailing: 0)
        var hold = ReaderInsetHold()
        hold.hide(live: EdgeInsets(top: 116, leading: 0, bottom: 83, trailing: 0), in: portrait)
        hold.measured(live: hidden, in: portrait)
        hold.measured(live: turning, in: portrait)
        XCTAssertEqual(hold.padding(live: turned, in: landscape), tabBar)
        hold.measured(live: turned, in: landscape)
        XCTAssertEqual(hold.padding(live: turned, in: landscape), tabBar)
        XCTAssertEqual(hold.padding(live: hidden, in: portrait), tabBar, "Turned back.")

        hold.bringBack(live: turned, in: landscape)
        let back = EdgeInsets(top: 78, leading: 62, bottom: 69, trailing: 62)
        XCTAssertEqual(sum(turned, hold.padding(live: turned, in: landscape)), back)
        XCTAssertEqual(hold.padding(live: back, in: landscape), EdgeInsets())
    }

    /// Turned or resized in fullscreen, an iPad's page has the top it will have with the
    /// bars back. An iPad mini has the reference on a second row in portrait and beside
    /// the tabs in landscape. A floating window has no status bar, and a narrow one has
    /// its tabs at the bottom and no second row. MEASURED (iOS 27.3).
    func testThePaddingFollowsTheReferencesRowOnAnIPad() {
        typealias Layout = (window: CGSize, floats: Bool, tabsAreOnTop: Bool, top: CGFloat,
                            centre: CGPoint)
        let portrait = CGSize(width: 756, height: 1158)
        let landscape = CGSize(width: 1158, height: 756)
        func place(_ layout: Layout) -> ReaderPill.Place {
            ReaderPill.Place(width: layout.window.width, hasPadStatusBar: !layout.floats,
                             tabsAreOnTop: layout.tabsAreOnTop)
        }
        func live(_ top: CGFloat) -> EdgeInsets {
            EdgeInsets(top: top, leading: 0, bottom: 20, trailing: 0)
        }
        func check(_ name: String, from start: Layout, _ frame: CGRect, isLeading: Bool,
                   tab: CGFloat?, to end: Layout, goesLeading: Bool) {
            let pill = ReaderPill(
                control: ReaderReferenceFrame(frame: frame, chevronInset: 18),
                isLeading: isLeading, in: place(start), top: start.top, topInset: 32,
                firstTabMinX: tab
            )
            XCTAssertEqual(pill.goesLeading(in: place(start)), isLeading, name)
            XCTAssertEqual(pill.goesLeading(in: place(end)), goesLeading, name)

            var hold = ReaderInsetHold()
            hold.hide(live: live(start.top), in: start.window, rows: pill.rows(in: place(start)))
            hold.measured(live: live(64), in: start.window)
            XCTAssertEqual(64 + hold.padding(live: live(64), in: start.window).top, start.top, name)
            XCTAssertEqual(
                sum(live(64), hold.padding(live: live(64), in: end.window,
                                           rows: pill.rows(in: place(end)))),
                live(end.top), name
            )
            var insets = ReaderInsets()
            insets.window = end.window
            insets.live = live(64)
            XCTAssertEqual(pill.centre(in: insets, top: end.top, place: place(end)), end.centre, name)
        }
        let oneRow: Layout = (landscape, false, true, 86, CGPoint(x: 156, y: 54))
        let narrow: Layout = (CGSize(width: 375, height: 947), true, false, 64,
                              CGPoint(x: 187.5, y: 32))
        let wide: Layout = (CGSize(width: 783, height: 945), true, true, 118,
                            CGPoint(x: 391.5, y: 86))
        // The second row is 4 pt taller in some launches, and it is known in portrait.
        for second in [CGFloat(54), 58] {
            let twoRows: Layout = (portrait, false, true, 86 + second, CGPoint(x: 378, y: 54 + second))
            let control = CGRect(x: 300, y: 32 + second, width: 156, height: 44)
            check("Two rows to one", from: twoRows, control, isLeading: false, tab: 222,
                  to: oneRow, goesLeading: true)
            check("Two rows to a narrow window", from: twoRows, control, isLeading: false,
                  tab: 222, to: narrow, goesLeading: false)
        }
        let twoRows: Layout = (portrait, false, true, 140, CGPoint(x: 378, y: 108))
        check("One row to two", from: oneRow, CGRect(x: 66, y: 32, width: 180, height: 44),
              isLeading: true, tab: 423, to: twoRows, goesLeading: false)
        let inNarrow = CGRect(x: 178, y: 10, width: 126, height: 44)
        check("A narrow window to full screen", from: narrow, inNarrow,
              isLeading: false, tab: nil, to: oneRow, goesLeading: true)
        check("A narrow window to a wide one", from: narrow, inNarrow,
              isLeading: false, tab: nil, to: wide, goesLeading: false)
    }

    /// The bar's control coming back in a turned window does not change what the pill
    /// knows of the window it began in.
    func testAPillTurnedTwiceKeepsItsSecondRow() {
        let portrait = ReaderPill.Place(width: 756, hasPadStatusBar: true, tabsAreOnTop: true)
        let landscape = ReaderPill.Place(width: 1158, hasPadStatusBar: true, tabsAreOnTop: true)
        var pill = ReaderPill(
            control: ReaderReferenceFrame(
                frame: CGRect(x: 300, y: 86, width: 156, height: 44), chevronInset: 18
            ),
            isLeading: false, in: portrait, top: 140, topInset: 32, firstTabMinX: 222
        )
        pill.isLeading = pill.goesLeading(in: landscape)
        pill.centre = CGPoint(x: 156, y: 54)
        pill.stayHere()
        XCTAssertEqual(pill.control.frame, CGRect(x: 66, y: 32, width: 180, height: 44))
        XCTAssertEqual(pill.rows(in: landscape).second, 0)
        XCTAssertEqual(pill.rows(in: portrait).second, 54)
    }

    /// The pill starts where the bar's control is. In a turned iPhone it is as far over
    /// the chapter's first line as it was, and in the middle.
    func testThePillStandsOverTheFirstLineInATurnedWindow() {
        let pill = ReaderPill(
            control: ReaderReferenceFrame(
                frame: CGRect(x: 131.5, y: 62, width: 139, height: 44), chevronInset: 14
            ),
            isLeading: false, in: ReaderPill.Place(width: 402), top: 116, topInset: 62,
            firstTabMinX: nil
        )
        XCTAssertEqual(pill.centre, CGPoint(x: 201, y: 84))
        XCTAssertEqual(pill.control.titleWidth, 95)
        var insets = ReaderInsets()
        insets.window = CGSize(width: 874, height: 402)
        insets.live = EdgeInsets(top: 78, leading: 62, bottom: 20, trailing: 0)
        let turned = ReaderPill.Place(width: 874)
        XCTAssertFalse(pill.goesLeading(in: turned))
        XCTAssertEqual(pill.centre(in: insets, top: 78, place: turned), CGPoint(x: 468, y: 46))
    }

    /// The reference gives way on a phone so that the bar can keep it in the middle, and
    /// never on an iPad's own two layouts.
    func testTheReferenceIsNarrowedOnlyOnAPhone() {
        XCTAssertEqual(ReaderReferenceFit.titleWidths(barWidth: 402, isCompact: true), 95...98)
        XCTAssertEqual(ReaderReferenceFit.titleWidths(barWidth: 390, isCompact: true), 86...86)
        XCTAssertEqual(ReaderReferenceFit.titleWidths(barWidth: 834, isCompact: false),
                       95...CGFloat.infinity)
        XCTAssertEqual(ReaderReferenceFit.titleWidths(barWidth: 0, isCompact: true),
                       95...CGFloat.infinity, "An iPhone turned on its side has room.")
    }

    /// Fullscreen ends on the way to any other tab, by whichever route, and lasts
    /// through everything that stays in Read.
    @MainActor
    func testFullscreenEndsWithTheReadTabAndNotBefore() {
        withIsolatedRoute { standard, session, workspace in
            XCTAssertFalse(workspace.isFullscreen, "A launch starts with the controls showing.")

            let leaving: [(String, @MainActor () -> Void)] = [
                ("Library", { session.tabBarSelection = .library }),
                ("Settings", { session.tabBarSelection = .settings }),
                ("Search", { session.tabBarSelection = .search }),
                ("Find all occurrences", { workspace.startStrongsSearch("H430") }),
                ("Search on selected text", { workspace.searchSelection("beginning") }),
                ("Open in Dictionary", {
                    workspace.openInDictionary(LexiconEntryID(
                        module: BundledModules.strongsHebrew, key: "00430"))
                }),
            ]
            for (name, leave) in leaving {
                session.selectedWorkspace = .read
                workspace.enterFullscreen()
                leave()
                XCTAssertNotEqual(session.selectedWorkspace, .read, name)
                XCTAssertFalse(workspace.isFullscreen, "\(name) left fullscreen on.")
            }

            session.selectedWorkspace = .read
            workspace.enterFullscreen()
            let staying: [(String, @MainActor () -> Void)] = [
                ("The next chapter", { workspace.nextChapter() }),
                ("A swipe back", { _ = workspace.page(.previous) }),
                ("The commentary", { workspace.mode = .commentary }),
                ("The Bible", { workspace.mode = .bible }),
                ("View in Commentary", { workspace.showInCommentary(verse: 3) }),
                ("A link", {
                    XCTAssertTrue(session.open(URL(string: "sword://Bible/Genesis%207:3")!))
                    XCTAssertEqual(standard.string(forKey: Defaults.lastRef), "Genesis 7")
                }),
                ("A popup", { workspace.presentVerseMenu(verse: 2) }),
                ("A tap on the Read tab", { session.tabBarSelection = .read }),
            ]
            for (name, act) in staying {
                act()
                XCTAssertTrue(workspace.isFullscreen, "\(name) ended fullscreen.")
            }
            workspace.exitFullscreen()
            XCTAssertFalse(workspace.isFullscreen)
        }
    }

    /// It is not remembered, by its own key or the one an older version had.
    @MainActor
    func testFullscreenWritesNothing() {
        withPreservedReadingKeys { standard in
            standard.set(true, forKey: "fullscreenModePreference")
            defer { standard.removeObject(forKey: "fullscreenModePreference") }
            let workspace = ReadingWorkspaceModel(session: nil)
            XCTAssertFalse(workspace.isFullscreen)
            let before = standard.dictionaryRepresentation() as NSDictionary
            workspace.enterFullscreen()
            XCTAssertEqual(standard.dictionaryRepresentation() as NSDictionary, before)
            workspace.exitFullscreen()
            XCTAssertEqual(standard.dictionaryRepresentation() as NSDictionary, before)
        }
    }

    /// Where ‹ reference › goes on an iPad: the tab bar's row only where the bar
    /// keeps it there. Getting it wrong one way costs a row of the screen; the
    /// other way the bar drops the control AND the Bible/commentary switch, with
    /// nothing logged and no way left to change chapter (issue #32).
    ///
    /// Every case is a layout MEASURED on iOS 27.2 (2026-11-16), with the first
    /// tab's x read from the hierarchy, and the outcome the bar chose with the
    /// control forced into the leading slot. The test can only hold the arithmetic
    /// to those layouts; that the bar still lays out this way on a later iOS is a
    /// device check.
    func testTheReferenceGoesLeadingOnlyWhereTheBarHasRoomForIt() {
        let clear = RectangleCornerInsets()
        // The window controls, still in the corner after a switch from Windowed
        // Apps to Full-Screen Apps with the app running.
        let windowControls = RectangleCornerInsets(
            topLeading: CGSize(width: 66, height: 75), topTrailing: .zero,
            bottomLeading: .zero, bottomTrailing: .zero
        )
        // The display's own rounding, as an iPad mini reports it: in every corner,
        // and no reason to move anything.
        let rounded = RectangleCornerInsets(
            topLeading: CGSize(width: 15, height: 15),
            topTrailing: CGSize(width: 15, height: 15),
            bottomLeading: CGSize(width: 27, height: 27),
            bottomTrailing: CGSize(width: 27, height: 27)
        )
        func fits(_ width: CGFloat, before tab: CGFloat,
                  _ corners: RectangleCornerInsets) -> Bool {
            ReaderReferenceFit.fitsLeading(
                referenceWidth: width, firstTabMinX: tab, cornerInsets: corners
            )
        }

        XCTAssertEqual(ReaderReferenceFit.leadingStart(cornerInsets: clear), 14)
        XCTAssertEqual(ReaderReferenceFit.leadingStart(cornerInsets: windowControls), 82,
                       "The bar starts its items 16 pt after the window controls.")
        XCTAssertEqual(ReaderReferenceFit.leadingStart(cornerInsets: rounded), 14,
                       "The display's rounding moved the leading items.")

        // iPad Pro 11-inch, 834 pt portrait, first tab at 264.75: the control
        // (180 pt) fits with nothing in the corner, and still did 2 pt wider; 4 pt
        // wider, the bar dropped it.
        XCTAssertTrue(fits(180, before: 264.75, clear))
        XCTAssertTrue(fits(182, before: 264.75, clear))
        XCTAssertFalse(fits(184, before: 264.75, clear))
        // The issue: the same screen with the window controls in the corner.
        XCTAssertFalse(fits(180, before: 264.75, windowControls),
                       "Portrait with the window controls lost both leading items.")
        // ...and in landscape (1210 pt, first tab at 452.75), where it fits after
        // them, at x 134.
        XCTAssertTrue(fits(180, before: 452.75, windowControls))
        // iPad (A16), 820 pt portrait, first tab at 257.75.
        XCTAssertFalse(fits(180, before: 257.75, clear))
        // iPad mini (A20 Pro), 756 pt portrait (first tab at 225.75) and 1158 pt
        // landscape (at 426.75).
        XCTAssertFalse(fits(180, before: 225.75, rounded))
        XCTAssertTrue(fits(180, before: 426.75, rounded))
        // The largest text size: the tab bar grows to 350 pt and the control to
        // 187. iPad Pro portrait (first tab at 246) loses it; landscape (434) keeps it.
        XCTAssertFalse(fits(187, before: 246, clear))
        XCTAssertTrue(fits(187, before: 434, clear))
    }

    /// The bar pads the control's chevrons more in the leading slot than at
    /// `.principal`, so a width measured on the second row is not what the
    /// leading slot would have to hold. MEASURED, iOS 27.2: 156 and 180 pt at the
    /// default text size, 163 and 187 at the largest.
    func testTheReferencesSecondRowWidthIsConvertedToItsLeadingSlotWidth() {
        XCTAssertEqual(ReaderReferenceFit.leadingSlotWidth(measured: 156, inLeadingSlot: false), 180)
        XCTAssertEqual(ReaderReferenceFit.leadingSlotWidth(measured: 163, inLeadingSlot: false), 187)
        XCTAssertEqual(ReaderReferenceFit.leadingSlotWidth(measured: 180, inLeadingSlot: true), 180)
        XCTAssertEqual(ReaderReferenceFit.defaultLeadingWidth, 180)
    }

    // MARK: Chapter swipe

    /// The swipe-versus-scroll decision. The reader is a vertical scroll view, so
    /// every vector here that returns nil is something a reader does all day; one
    /// of them paging would be a chapter change nobody asked for.
    func testChapterSwipeClassifiesAFinishedDrag() {
        func swipe(_ dx: CGFloat, _ dy: CGFloat,
                   projected px: CGFloat, _ py: CGFloat) -> ChapterSwipe? {
            ChapterSwipe(
                translation: CGSize(width: dx, height: dy),
                predictedEndTranslation: CGSize(width: px, height: py)
            )
        }

        // Left pages forward, right pages back.
        XCTAssertEqual(swipe(-120, 8, projected: -300, 20), .next)
        XCTAssertEqual(swipe(120, -8, projected: 300, -20), .previous)
        // A quick flick clears the projected distance on speed alone...
        XCTAssertEqual(swipe(-55, 0, projected: -400, 0), .next)
        // ...and a slow, deliberate drag clears it on distance.
        XCTAssertEqual(swipe(160, 10, projected: 160, 10), .previous)
        // The thresholds are inclusive.
        XCTAssertEqual(swipe(-50, 25, projected: -150, 75), .next)

        XCTAssertNil(swipe(5, -200, projected: 10, -600),
                     "An ordinary vertical scroll paged the chapter.")
        XCTAssertNil(swipe(-80, -60, projected: -250, -180),
                     "A scroll that drifted sideways paged the chapter.")
        XCTAssertNil(swipe(-30, 0, projected: -400, 0),
                     "A flick too short to be deliberate paged the chapter.")
        XCTAssertNil(swipe(-90, 0, projected: -90, 0),
                     "A short, slow drag paged the chapter.")
        XCTAssertNil(swipe(-60, 0, projected: 40, 0),
                     "A drag reversed before release paged the chapter.")
        XCTAssertNil(swipe(0, 0, projected: 0, 0))
    }

    /// A swipe is gated on the flags that disable the chevron buttons.
    ///
    /// `page(forward:)` clears the search highlight before it checks the boundary,
    /// which is harmless behind a disabled button and not behind a swipe: without
    /// the gate, swiping back at Genesis 1 would wipe the highlight and go nowhere.
    @MainActor
    func testChapterSwipeIsInertWhereTheChevronsAreDisabled() {
        let standard = UserDefaults.standard
        let lastRef = standard.string(forKey: Defaults.lastRef)
        let workspace = ReadingWorkspaceModel()
        workspace.bible.searchHighlightTerms = ["beginning"]
        workspace.bible.chrome.isNextEnabled = false
        workspace.bible.chrome.isPreviousEnabled = false

        workspace.page(.next)
        workspace.page(.previous)

        XCTAssertEqual(workspace.bible.searchHighlightTerms, ["beginning"])
        XCTAssertEqual(standard.string(forKey: Defaults.lastRef), lastRef,
                       "A gated swipe changed the persisted reference.")
    }

    /// A swipe's haptic fires on what `page(_:)` returns, so it has to be true
    /// exactly when the chapter changed. A tap for a swipe that went nowhere says
    /// the page turned when it did not.
    @MainActor
    func testASwipeReportsWhetherItTurnedThePage() {
        withPreservedReadingKeys { standard in
            standard.set("Genesis 1", forKey: Defaults.lastRef)
            let workspace = ReadingWorkspaceModel()

            // Nothing precedes Genesis 1. The chevron flags have not been computed
            // for this workspace, so this is the boundary check answering, not the gate.
            XCTAssertFalse(workspace.page(.previous))
            workspace.bible.chrome.isNextEnabled = false
            XCTAssertFalse(workspace.page(.next))
            XCTAssertEqual(workspace.bible.pageTurn.count, 0,
                           "A swipe that went nowhere turned a page.")
            XCTAssertEqual(standard.string(forKey: Defaults.lastRef), "Genesis 1")

            workspace.bible.chrome.isNextEnabled = true
            XCTAssertTrue(workspace.page(.next))
            XCTAssertEqual(standard.string(forKey: Defaults.lastRef), "Genesis 2")
            XCTAssertTrue(workspace.page(.previous))
            XCTAssertEqual(standard.string(forKey: Defaults.lastRef), "Genesis 1")
        }
    }
}
