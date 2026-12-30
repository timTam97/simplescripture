import Foundation

struct LaunchResult: Equatable {
    let shouldDisableIdleTimer: Bool
}

final class LaunchCoordinator {
    struct Paths {
        let moduleRoot: String
        let appSupportRoot: String
        let installerRoot: String
        let temporaryRoot: String

        static var live: Paths {
            Paths(
                moduleRoot: AppPaths.modulePath,
                appSupportRoot: AppPaths.appSupportPath,
                installerRoot: AppPaths.installerPath,
                temporaryRoot: AppPaths.mmmPath
            )
        }
    }

    private static let localesVersion = "loadedSWORDLocales-130708"

    /// Every per-module key a row of the reader's display menu writes. The
    /// Strong's row writes three (`StrongsDisplay`).
    ///
    /// Held to `ReaderDisplayToggle.toggles` by
    /// `testResetClearsEveryDisplayToggleTheReaderOffers`: a new row, or a new key
    /// behind one, has to be added here too.
    private static let displayMenuPreferences = [
        Defaults.strongsPreference,
        Defaults.strongsUnderlinePreference,
        Defaults.strongsInvisiblePreference,
        Defaults.morphPreference,
        Defaults.headingsPreference,
        Defaults.footnotesPreference,
        Defaults.redLetterPreference,
        Defaults.vplPreference,
        Defaults.interlinearPreference,
    ]

    private let defaults: UserDefaults
    private let notificationCenter: NotificationCenter
    private let fileManager: FileManager
    private let paths: Paths
    private let moduleControllerAvailable: () -> Bool
    private let resetModuleSelections: () -> Void
    private let currentReference: () -> String
    private let referenceResolves: (String) -> Bool

    init(
        defaults: UserDefaults = .standard,
        notificationCenter: NotificationCenter = .default,
        fileManager: FileManager = .default,
        paths: Paths = .live,
        moduleControllerAvailable: @escaping () -> Bool = {
            PSModuleController.default() != nil
        },
        resetModuleSelections: @escaping () -> Void = {
            guard let moduleController = PSModuleController.default() else {
                return
            }
            moduleController.primaryBibleName = nil
            moduleController.primaryCommentaryName = nil
            moduleController.primaryDictionaryName = nil
            // Re-resolve the two READING primaries straight away. The singleton
            // already exists by the time a reset runs, and it only resolves them in
            // `init`, so without this the reader stays BLANK for the rest of the
            // session (and the display menu, search module choices and history all
            // go empty with it).
            //
            // `reloadLast*` rather than assigning `BundledModules.bible`: it owns the
            // fallback rule, and lands on the same state the next launch would.
            //
            // `primaryDictionaryName` is deliberately left nil: "no lexicon selected"
            // IS the fresh-install state.
            moduleController.reloadLastBible()
            moduleController.reloadLastCommentary()
        },
        currentReference: @escaping () -> String = {
            PSModuleController.getCurrentBibleRef() ?? ""
        },
        referenceResolves: @escaping (String) -> Bool = {
            PSBookOSISResolver.shared?.resolve(ref: $0) != nil
        }
    ) {
        self.defaults = defaults
        self.notificationCenter = notificationCenter
        self.fileManager = fileManager
        self.paths = paths
        self.moduleControllerAvailable = moduleControllerAvailable
        self.resetModuleSelections = resetModuleSelections
        self.currentReference = currentReference
        self.referenceResolves = referenceResolves
    }

    func prepare() -> LaunchResult? {
        guard moduleControllerAvailable() else {
            return nil
        }

        if defaults.bool(forKey: "reset_PocketSword") {
            resetPreferences()
        }

        retireModuleChoice()
        retirePerModuleFonts()
        introduceInterlinear()
        validatePersistedReference()
        clearDictionaryKeyCaches()
        removeRetiredSwordFiles()
        try? fileManager.removeItem(atPath: paths.temporaryRoot)

        return LaunchResult(
            shouldDisableIdleTimer: defaults.bool(
                forKey: Defaults.insomniaPreference
            )
        )
    }

    @discardableResult
    func resetPreferences() -> Bool {
        guard moduleControllerAvailable() else {
            return false
        }

        dlog("\nResetting PocketSword")
        defaults.removeObject(forKey: "reset_PocketSword")
        defaults.removeObject(forKey: Defaults.lastRef)
        defaults.removeObject(forKey: Defaults.lastBible)
        defaults.removeObject(forKey: Defaults.lastCommentary)
        defaults.removeObject(forKey: Defaults.lastDictionary)
        // The words lately read go, as the reading history does. The words saved
        // (`dictionarySavedWords`) stay, as bookmarks do.
        defaults.removeObject(forKey: Defaults.dictionaryRecentWords)
        defaults.removeObject(forKey: Defaults.fontNamePreference)
        defaults.removeObject(forKey: Defaults.fontSizePreference)
        defaults.removeObject(forKey: Defaults.vplPreference)
        defaults.removeObject(forKey: Defaults.redLetterPreference)
        defaults.removeObject(forKey: Defaults.insomniaPreference)
        defaults.removeObject(forKey: "bibleHistory")
        defaults.removeObject(forKey: "commentaryHistory")
        defaults.removeObject(forKey: Defaults.moduleCipherKeysKey)
        defaults.removeObject(forKey: Self.localesVersion)
        defaults.synchronize()

        // The per-module keys ("<pref>_<module>"): every row of the reader's
        // display menu, and the legacy options that have no row.
        //
        // The legacy list did not have Verse Per Line. It has been per-module
        // since 2010, but the reset went on removing only the unsuffixed key
        // above, which nothing reads, so a reset left that row as it was.
        let modulePreferences = Self.displayMenuPreferences + [
            Defaults.greekAccentsPreference,
            Defaults.hvpPreference,
            Defaults.hebrewCantillationPreference,
            Defaults.scriptRefsPreference,
            Defaults.glossesPreference,
            Defaults.fontSizePreference,
            Defaults.fontNamePreference,
        ]
        for module in BundledModules.all {
            for preference in modulePreferences {
                defaults.psRemove(preference, forModule: module)
            }
        }
        defaults.synchronize()

        resetModuleSelections()
        notificationCenter.post(name: .appStateDidReset, object: nil)
        notificationCenter.post(name: .redisplayPrimaryBible, object: nil)
        return true
    }

    private func retireModuleChoice() {
        guard !defaults.bool(forKey: Defaults.moduleChoiceRetired) else {
            return
        }

        for flag in Defaults.bundledModuleRemovedFlags {
            defaults.removeObject(forKey: flag)
        }
        for key in Defaults.retiredLexiconKeys {
            defaults.removeObject(forKey: key)
        }
        for key in defaults.dictionaryRepresentation().keys
            where key.hasSuffix("_") {
            dlog("Module-choice retirement: dropping orphaned pref key \(key)")
            defaults.removeObject(forKey: key)
        }
        defaults.set(true, forKey: Defaults.moduleChoiceRetired)
        defaults.synchronize()
    }

    private func retirePerModuleFonts() {
        guard !defaults.bool(forKey: Defaults.globalFontOnly) else {
            return
        }

        for module in BundledModules.all {
            defaults.psRemove(Defaults.fontNamePreference, forModule: module)
            defaults.psRemove(Defaults.fontSizePreference, forModule: module)
            defaults.psRemove(
                Defaults.fontDefaultsPreference,
                forModule: module
            )
        }
        defaults.removeObject(forKey: "moduleMaintainerModePreference")
        defaults.set(true, forKey: Defaults.globalFontOnly)
        defaults.synchronize()
    }

    /// Puts the Bible's display menu back to its defaults, once, so that a reader
    /// who updates to 1.2 sees what it added: the original words under each verse
    /// with their parsings, and the words that open their Strong's entries.
    ///
    /// The owner's decision (2026-12-30): every row, the reader's own choices with
    /// the rest. It removes the keys and writes none, so an updated app is in the
    /// same state as a new one (`UserDefaults.psDefaultOnPrefs`,
    /// `StrongsDisplay.initial`) and as one that has been reset. What the reader
    /// chooses afterwards is kept.
    private func introduceInterlinear() {
        guard !defaults.bool(forKey: Defaults.interlinearIntroduced) else {
            return
        }

        for preference in Self.displayMenuPreferences {
            defaults.psRemove(preference, forModule: BundledModules.bible)
        }
        defaults.set(true, forKey: Defaults.interlinearIntroduced)
        defaults.synchronize()
    }

    /// Resets a `lastRef` the reader cannot resolve to Genesis 1 — at EVERY
    /// launch, unlike the migrations around it.
    ///
    /// It was one-shot, gated on `DefaultsLastRefValidated`, on the assumption
    /// that nothing after it could persist such a ref. The `sword://` router then
    /// did ("MALACH1 3", from a book in capitals) on installs whose flag was
    /// already set, and nothing repaired it once the router was fixed: a blank
    /// reader at every launch, and in Debug the store's assertion before a held
    /// URL is replayed, until some other navigation overwrote the ref. Don't put
    /// the guard back.
    ///
    /// It cannot reset a chapter the reader would have shown: this is the lookup
    /// the launch render makes (`PSContentReader.chapterDocument`), on the same
    /// string. A ref that resolves is not rewritten, whatever its spelling —
    /// "Gen 3", which the router stores as the link wrote it, stays "Gen 3".
    ///
    /// The scroll offsets go with the verse positions. All four describe the
    /// chapter read before the bad ref, and launch restores by offset
    /// (`ReadingWorkspaceModel.start()`), so Genesis 1 would open at that
    /// chapter's offset. The offset keys are raw literals; they have no
    /// `Defaults` constant (see `ReaderPaneModel`).
    ///
    /// `DefaultsLastRefValidated` is still written. Nothing reads it; the key
    /// stays declared so the name is not reused.
    private func validatePersistedReference() {
        let reference = currentReference()
        if !referenceResolves(reference) {
            alog(
                "lastRef '\(reference)' does not resolve against the "
                    + "versification table; resetting to Genesis 1"
            )
            defaults.set("Genesis 1", forKey: Defaults.lastRef)
            defaults.set("1", forKey: Defaults.bibleVersePosition)
            defaults.set("1", forKey: Defaults.commentaryVersePosition)
            defaults.set("0", forKey: "bibleScrollPosition")
            defaults.set("0", forKey: "commentaryScrollPosition")
        }
        defaults.set(true, forKey: Defaults.lastRefValidated)
        defaults.synchronize()
    }

    private func clearDictionaryKeyCaches() {
        guard !defaults.bool(forKey: Defaults.dictKeyCaseFixed) else {
            return
        }

        // Swept by `cache-` PREFIX, not by name, so a cache written under any
        // older module version string is caught too.
        var deleted: [String] = []
        if let entries = try? fileManager.contentsOfDirectory(
            atPath: paths.appSupportRoot
        ) {
            for entry in entries where entry.hasPrefix("cache-") {
                let path = (paths.appSupportRoot as NSString)
                    .appendingPathComponent(entry)
                try? fileManager.removeItem(atPath: path)
                deleted.append(entry)
            }
        }
        if !deleted.isEmpty {
            dlog("Dictionary-key casing fix: cleared key caches \(deleted)")
        }
        defaults.set(true, forKey: Defaults.dictKeyCaseFixed)
        defaults.synchronize()
    }

    private func removeRetiredSwordFiles() {
        guard !defaults.bool(forKey: Defaults.swordRetired) else {
            return
        }

        for directory in ["mods.d", "modules", "locales.d", "unused"] {
            let path = (paths.moduleRoot as NSString)
                .appendingPathComponent(directory)
            guard fileManager.fileExists(atPath: path) else {
                continue
            }
            do {
                try fileManager.removeItem(atPath: path)
                dlog("SWORD retirement: removed Documents/\(directory)")
            } catch {
                alog(
                    "SWORD retirement: could not remove Documents/"
                        + "\(directory): \(error)"
                )
            }
        }
        try? fileManager.removeItem(atPath: paths.installerRoot)
        defaults.set(true, forKey: Defaults.swordRetired)
        defaults.synchronize()
    }
}
