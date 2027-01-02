//
//  ReaderPerformanceTests.swift
//  SimpleScriptureTests
//
//  How much main-thread time the app spends on each frame while it moves: the
//  reader scrolled in every layout it has, the chapter turned, a word tapped, the
//  text resized, the lists scrolled.
//
//  Not part of the default run. Nothing here passes or fails on a time: a time
//  depends on the machine, and a test that did would be red on a busy one. It
//  prints a table, and with `PSPERF_OUT` writes it as JSON, for one build to be
//  compared with another on the same machine.
//
//      TEST_RUNNER_PSPERF=1 xcodebuild test -configuration Release \
//        ENABLE_TESTABILITY=YES -parallel-testing-enabled NO \
//        -only-testing:SimpleScriptureTests/ReaderPerformanceTests …
//
//  Release, because unoptimised Swift spends its time in other places.
//
//  WHAT IS MEASURED. The app's own window, with its own bars. Every frame a
//  display link moves the scroll view by as much as a finger's fling would in
//  1/120 s, and the time the main thread is awake until the next one is the
//  frame's cost: SwiftUI's update, layout, drawing and Core Animation's commit.
//  A ProMotion display gives a frame 8.3 ms, the render server's share included.
//  What the GPU does is not in it.
//

import SwiftUI
import XCTest
@testable import SimpleScripture

/// What the calling thread has retired so far. A time moves with the clock the
/// processor happens to be at, by a third from one run to the next; a count of
/// instructions hardly does, so it is the better of the two to compare builds by. The
/// cycles are the time it was on a processor: what is left of a frame's time was spent
/// waiting, on a simulator mostly for the Mac's own Metal.
///
/// The system has no public call for one thread's counters. Without the private one
/// the count is 0, and the times stand alone.
private func threadCounts() -> (instructions: UInt64, cycles: UInt64) {
    typealias Function = @convention(c) (Int32, UnsafeMutableRawPointer, Int) -> Int32
    struct Symbol { nonisolated(unsafe) static let read: Function? = dlsym(
        UnsafeMutableRawPointer(bitPattern: -2), "thread_selfcounts"
    ).map { unsafeBitCast($0, to: Function.self) } }
    var counts: (instructions: UInt64, cycles: UInt64) = (0, 0)
    guard let read = Symbol.read,
          read(1, &counts, MemoryLayout.size(ofValue: counts)) == 0 else { return (0, 0) }
    return counts
}

/// The main thread's work, frame by frame.
@MainActor
final class FrameProbe: NSObject {
    struct Frame {
        /// Time awake between one display-link tick and the next.
        var seconds: Double
        var instructions: UInt64
        var cycles: UInt64
        /// Whatever the step noted, for a frame that stands out to be looked into.
        var place: Double
    }
    private(set) var frames: [Frame] = []
    /// Set by a step: where the scroll view is, say.
    var place = 0.0
    private var counted: (instructions: UInt64, cycles: UInt64) = (0, 0)
    /// Called at every tick, before the frame's work. Returns whether to go on.
    private var step: () -> Bool = { false }

    private var link: CADisplayLink?
    private var observers: [CFRunLoopObserver] = []
    private var awakeSince = CACurrentMediaTime()
    private var busy = 0.0
    private var finished: CheckedContinuation<Void, Never>?

    func run(_ step: @escaping () -> Bool) async {
        self.step = step
        frames = []
        busy = 0
        awakeSince = CACurrentMediaTime()
        counted = threadCounts()
        // First of the observers as the run loop wakes, and last as it goes to
        // sleep: Core Animation commits from an observer of its own.
        add(.afterWaiting, order: .min) { $0.awakeSince = CACurrentMediaTime() }
        add(.beforeWaiting, order: .max) { $0.busy += CACurrentMediaTime() - $0.awakeSince }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        await withCheckedContinuation { finished = $0 }
        link.invalidate()
        observers.forEach { CFRunLoopRemoveObserver(CFRunLoopGetMain(), $0, .commonModes) }
        observers = []
        // The first tick's frame began before the probe did.
        if !frames.isEmpty { frames.removeFirst() }
    }

    private func add(_ activity: CFRunLoopActivity, order: CFIndex,
                     _ body: @escaping @MainActor (FrameProbe) -> Void) {
        let observer = CFRunLoopObserverCreateWithHandler(
            nil, activity.rawValue, true, order
        ) { [unowned self] _, _ in
            MainActor.assumeIsolated { body(self) }
        }!
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        observers.append(observer)
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        let count = threadCounts()
        frames.append(Frame(seconds: busy + now - awakeSince,
                            instructions: count.instructions - counted.instructions,
                            cycles: count.cycles - counted.cycles, place: place))
        counted = count
        busy = 0
        awakeSince = now
        if !step() {
            finished?.resume()
            finished = nil
        }
    }
}

/// What a list of frame times comes to.
struct FrameSummary: Codable {
    var name: String
    var frames: Int
    var median: Double
    var p95: Double
    var p99: Double
    var worst: Double
    /// Frames of more than 8.33 ms, which a 120 Hz display drops, and of more than half
    /// that, which a phone slower than this machine would.
    var over8: Int
    var over4: Int
    /// Milliseconds past 8.33 in each second of scrolling at 120 Hz.
    var hitchPerSecond: Double
    var totalMs: Double
    /// Millions of instructions: in all, in the worst frame and at the 99th percentile.
    var instructions: Double
    var worstInstructions: Double
    var p99Instructions: Double
    /// Milliseconds on a processor at 4 GHz, in all, at the 99th percentile and in the
    /// worst frame, and how many frames had more than 8.33 and half that.
    var cpuTotal: Double
    var cpuP99: Double
    var cpuWorst: Double
    var cpuOver8: Int
    var cpuOver4: Int

    @MainActor
    init(name: String, frames: [FrameProbe.Frame]) {
        let counts = frames.map { Double($0.instructions) / 1e6 }.sorted()
        instructions = counts.reduce(0, +)
        worstInstructions = counts.last ?? 0
        p99Instructions = counts.isEmpty ? 0 : counts[min(counts.count - 1, counts.count * 99 / 100)]
        let cpu = frames.map { Double($0.cycles) / 4e6 }.sorted()
        cpuTotal = cpu.reduce(0, +)
        cpuP99 = cpu.isEmpty ? 0 : cpu[min(cpu.count - 1, cpu.count * 99 / 100)]
        cpuWorst = cpu.last ?? 0
        cpuOver8 = cpu.count { $0 > 1000.0 / 120 }
        cpuOver4 = cpu.count { $0 > 500.0 / 120 }
        let ms = frames.map { $0.seconds * 1000 }.sorted()
        func at(_ share: Double) -> Double {
            ms.isEmpty ? 0 : ms[min(ms.count - 1, Int(Double(ms.count) * share))]
        }
        let budget = 1000.0 / 120
        self.name = name
        self.frames = ms.count
        median = at(0.5)
        p95 = at(0.95)
        p99 = at(0.99)
        worst = ms.last ?? 0
        over8 = ms.count { $0 > budget }
        over4 = ms.count { $0 > budget / 2 }
        totalMs = ms.reduce(0, +)
        let over = ms.reduce(0) { $0 + max(0, $1 - budget) }
        hitchPerSecond = ms.isEmpty ? 0 : over / (Double(ms.count) / 120)
    }

    var line: String {
        String(format: "PSPERF %@ n %3d | wall med %.1f p95 %4.1f p99 %4.1f max %4.1f"
               + " >4:%3d >8:%3d hitch %5.1f | cpu@4GHz p99 %4.1f max %4.1f >4:%3d >8:%3d"
               + " sum %4.0f | Minstr %5.0f p99 %5.1f max %5.1f",
               name.padding(toLength: 46, withPad: " ", startingAt: 0),
               frames, median, p95, p99, worst, over4, over8, hitchPerSecond,
               cpuP99, cpuWorst, cpuOver4, cpuOver8, cpuTotal,
               instructions, p99Instructions, worstInstructions)
    }
}

final class ReaderPerformanceTests: XCTestCase {

    private var saved: [String: Any] = [:]
    private var results: [FrameSummary] = []

    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PSPERF"] == "1",
                          "Set PSPERF=1 to take the timings.")
        // The app's own reader is the one measured, on its own settings. They go
        // back as they were.
        let domain = Bundle.main.bundleIdentifier ?? ""
        saved = UserDefaults.standard.persistentDomain(forName: domain) ?? [:]
    }

    override func tearDown() async throws {
        guard !results.isEmpty else { return }
        UserDefaults.standard.setPersistentDomain(saved, forName: Bundle.main.bundleIdentifier ?? "")
        for result in results { print(result.line) }
        if let path = ProcessInfo.processInfo.environment["PSPERF_OUT"] {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let url = URL(fileURLWithPath: "\(path)-\(name.filter(\.isLetter)).json")
            try encoder.encode(results).write(to: url)
        }
    }

    // MARK: - The reader, scrolled

    /// How a chapter is shown.
    struct Page {
        var name: String
        var book: String
        var chapter: Int
        var mode: ReadingMode = .bible
        var interlinear = false
        var versePerLine = true
        /// `strongsPreference`, `strongsUnderlinePreference`, `strongsInvisiblePreference`.
        var strongs: (shown: Bool, underlined: Bool, invisible: Bool) = (true, false, true)
        var morph = true
        var fontSize = 20
    }

    static let pages = [
        Page(name: "Hebrew interlinear, Genesis 1", book: "Genesis", chapter: 1, interlinear: true),
        Page(name: "Hebrew interlinear, Psalms 119", book: "Psalms", chapter: 119, interlinear: true),
        Page(name: "Hebrew interlinear, 1 Kings 8", book: "I Kings", chapter: 8, interlinear: true),
        Page(name: "Greek interlinear, Matthew 26", book: "Matthew", chapter: 26, interlinear: true),
        Page(name: "Greek interlinear, Ephesians 1", book: "Ephesians", chapter: 1, interlinear: true),
        Page(name: "Verse per line, Psalms 119", book: "Psalms", chapter: 119),
        Page(name: "Verse per line, Matthew 26", book: "Matthew", chapter: 26),
        Page(name: "Verse per line, numbers, Matthew 26", book: "Matthew", chapter: 26,
             strongs: (true, false, false)),
        Page(name: "Verse per line, underlined, Matthew 26", book: "Matthew", chapter: 26,
             strongs: (true, true, false)),
        Page(name: "Flowing, Genesis 1", book: "Genesis", chapter: 1, versePerLine: false),
        Page(name: "Flowing, Numbers 7", book: "Numbers", chapter: 7, versePerLine: false),
        Page(name: "Flowing, Jeremiah 51", book: "Jeremiah", chapter: 51, versePerLine: false),
        Page(name: "Flowing, John 3", book: "John", chapter: 3, versePerLine: false),
        Page(name: "Commentary, John 3", book: "John", chapter: 3, mode: .commentary),
        Page(name: "Commentary, Matthew 26", book: "Matthew", chapter: 26, mode: .commentary),
    ]

    /// At a reading pace, and at a fling's.
    @MainActor
    func testScrollingTheReader() async throws {
        for page in chosen(Self.pages, by: \.name) {
            let scroll = try await open(page)
            for (pace, speed, seconds) in [("slow", 700.0, 1.5), ("fling", 5000.0, 2.0)] {
                scroll.contentOffset.y = -scroll.adjustedContentInset.top
                try await settle()
                await record("\(page.name), \(pace)") { probe in
                    await self.scrollDown(scroll, pointsPerSecond: speed, seconds: seconds, probe)
                }
                try await settle()
            }
        }
    }

    // MARK: - The chapter turned

    /// From the frame the chevron is answered in to the end of the slide, a few chapters
    /// on end with time to read a little of each. The worst frame is the one the slide
    /// waits for.
    @MainActor
    func testTurningPages() async throws {
        let turns = [
            Page(name: "Hebrew interlinear, Genesis 1-5", book: "Genesis", chapter: 1,
                 interlinear: true),
            Page(name: "Greek interlinear, Luke 19-23", book: "Luke", chapter: 19,
                 interlinear: true),
            Page(name: "Verse per line, Romans 5-9", book: "Romans", chapter: 5),
            Page(name: "Flowing, Numbers 4-8", book: "Numbers", chapter: 4, versePerLine: false),
            Page(name: "Commentary, John 1-5", book: "John", chapter: 1, mode: .commentary),
        ]
        for page in chosen(turns, by: \.name) {
            _ = try await open(page)
            let reading = try self.reading
            try await settle()
            await record("Turn: \(page.name)") { probe in
                var frame = -1
                await probe.run {
                    frame += 1
                    if frame.isMultiple(of: 150), frame < 600 { reading.nextChapter() }
                    probe.place = Double(frame % 150)
                    return frame < 600
                }
            }
        }
    }

    /// The first time the commentary is shown in a launch, and the second.
    @MainActor
    func testSwitchingToTheCommentary() async throws {
        let reading = try self.reading
        for time in ["first", "second"] {
            _ = try await open(Page(name: "", book: "John", chapter: time == "first" ? 3 : 4,
                                    interlinear: true))
            await record("Switch to the commentary, \(time) time") { probe in
                var frame = -1
                await probe.run {
                    frame += 1
                    if frame == 3 { reading.mode = .commentary }
                    probe.place = Double(frame)
                    return frame < 80
                }
            }
            reading.mode = .bible
            try await settle()
        }
    }

    // MARK: - A word tapped

    /// The flash on a tapped word, on and off again, with no popup over it.
    @MainActor
    func testTappingAWord() async throws {
        let pages = [
            Page(name: "Greek interlinear, John 3", book: "John", chapter: 3, interlinear: true),
            Page(name: "Verse per line, John 3", book: "John", chapter: 3),
            Page(name: "Flowing, Romans 8", book: "Romans", chapter: 8, versePerLine: false),
        ]
        for page in chosen(pages, by: \.name) {
            _ = try await open(page)
            let pane = try self.reading.activePane
            await record("Flash a word: \(page.name)") { probe in
                var frame = -1
                await probe.run {
                    frame += 1
                    if frame.isMultiple(of: 90), frame < 270 {
                        pane.flashStrongsWord(4 + frame / 90)
                    }
                    probe.place = Double(frame % 90)
                    return frame < 270
                }
            }
        }
    }

    // MARK: - The text resized

    /// The size slider dragged from one end to the other, two frames to a step, in
    /// Settings with the reader behind it.
    @MainActor
    func testDraggingTheSizeSlider() async throws {
        let session = try self.session
        _ = try await open(Page(name: "", book: "Matthew", chapter: 26, interlinear: true))
        session.selectedWorkspace = .settings
        try await settle()
        let size = session.settings.fontSize
        await record("Size slider, Matthew 26 interlinear behind it") { probe in
            var frame = -1
            await probe.run {
                frame += 1
                if frame.isMultiple(of: 2), frame / 2 <= 26 {
                    session.settings.fontSize = 10 + frame / 2
                }
                probe.place = Double(frame)
                return frame < 120
            }
        }
        session.settings.fontSize = size
        session.selectedWorkspace = .read
        try await settle()
    }

    // MARK: - The lists

    @MainActor
    func testScrollingTheDictionary() async throws {
        let session = try self.session
        session.selectedWorkspace = .library
        try await settle()
        session.showInDictionary(LexiconEntryID(module: BundledModules.strongsHebrew, key: "00001"))
        try await settle()
        session.dictionary.path = []
        try await settle()
        let list = try XCTUnwrap(tallestScrollView())
        await record("Dictionary, Hebrew, fling") { probe in
            await self.scrollDown(list, pointsPerSecond: 5000, seconds: 2, probe)
        }
        // As fast as a quick typist.
        await record("Dictionary, typing a search") { probe in
            var frame = -1
            let typed = ["l", "lo", "lov", "love", "lovi", "lovin", "loving", "lov", "lo"]
            await probe.run {
                frame += 1
                if frame.isMultiple(of: 30), frame / 30 < typed.count {
                    session.dictionary.query = typed[frame / 30]
                }
                probe.place = Double(frame)
                return frame < 330
            }
        }
        session.dictionary.query = ""
        session.selectedWorkspace = .read
        try await settle()
    }

    /// Needs each module's search index, which the first run builds.
    @MainActor
    func testScrollingSearchResults() async throws {
        let session = try self.session
        let searches = [("KJV", "the"), ("KJV", "lord"), ("MHCC", "faith")]
        session.selectedWorkspace = .search
        try await settle(.seconds(1))
        for (module, query) in searches {
            session.search.startTextQuery(query, module: module)
            try await settle()
            if session.search.indexCoordinator.state != .ready {
                _ = session.search.indexCoordinator.build(module: module)
                for _ in 0..<200 where session.search.indexCoordinator.state != .ready {
                    try await settle(.milliseconds(500))
                }
                session.search.startTextQuery(query, module: module)
            }
            try await settle(.seconds(1))
            XCTAssertGreaterThan(session.search.results.count, 100)
            let list = try XCTUnwrap(tallestScrollView())
            await record("Search results, \(module), \(query), fling") { probe in
                await self.scrollDown(list, pointsPerSecond: 5000, seconds: 2, probe)
            }
        }
        session.selectedWorkspace = .read
        try await settle()
    }

    // MARK: - Helpers

    @MainActor
    private var session: AppSession {
        get throws {
            let held = Mirror(reflecting: try reading).descendant("session")
            return try XCTUnwrap(held as? AppSession)
        }
    }

    /// The list on screen: of the scroll views in the window, the one with most in it
    /// that is not in the reader.
    @MainActor
    private func tallestScrollView() -> UIScrollView? {
        var found: [UIScrollView] = []
        func look(in view: UIView) {
            guard !view.isHidden, view.alpha > 0 else { return }
            if let scroll = view as? UICollectionView ?? view as? UITableView { found.append(scroll) }
            view.subviews.forEach(look)
        }
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }.forEach(look)
        return found.max { $0.contentSize.height < $1.contentSize.height }
    }

    @MainActor
    private var reading: ReadingWorkspaceModel {
        get throws { try XCTUnwrap(ReaderEditMenu.reading) }
    }

    /// The pages whose names have `PSPERF_ONLY` in them, or all of them.
    private func chosen<Item>(_ items: [Item], by name: (Item) -> String) -> [Item] {
        guard let only = ProcessInfo.processInfo.environment["PSPERF_ONLY"], !only.isEmpty
        else { return items }
        return items.filter { name($0).localizedCaseInsensitiveContains(only) }
    }

    @MainActor
    private func record(_ name: String, _ body: (FrameProbe) async -> Void) async {
        let probe = FrameProbe()
        await body(probe)
        let summary = FrameSummary(name: name, frames: probe.frames)
        print(summary.line)
        for (index, frame) in probe.frames.enumerated()
            .sorted(by: { $0.element.seconds > $1.element.seconds }).prefix(3) {
            print(String(format: "PSPERF-WORST %@ frame %d at %.0f: %.1f ms, %.1f Minstr", name,
                         index, frame.place, frame.seconds * 1000, Double(frame.instructions) / 1e6))
        }
        results.append(summary)
    }

    /// Sets the display as `page` asks, opens its chapter at the top and gives back the
    /// scroll view it is in.
    @MainActor
    private func open(_ page: Page) async throws -> UIScrollView {
        let reading = try self.reading
        let defaults = UserDefaults.standard
        for (key, value) in [
            ("interlinearPreference", page.interlinear), ("vplPreference", page.versePerLine),
            ("strongsPreference", page.strongs.shown),
            ("strongsUnderlinePreference", page.strongs.underlined),
            ("strongsInvisiblePreference", page.strongs.invisible),
            ("morphPreference", page.morph),
        ] {
            defaults.set(value, forKey: "\(key)_KJV")
        }
        defaults.set(page.fontSize, forKey: Defaults.fontSizePreference)
        reading.mode = page.mode
        reading.selectReference(bookName: page.book, chapter: page.chapter, verse: 1)
        reading.redisplayWithDefaults()
        try await settle()
        // The landing on verse 1 stays open until something moves the reader.
        reading.activePane.userBeganScrolling()
        XCTAssertFalse(reading.activePane.document.verses.isEmpty, "\(page.name) is not open.")
        return try XCTUnwrap(readerScrollView())
    }

    /// The pane on screen is the first scroll view in the reader (`readerPanes`).
    @MainActor
    private func readerScrollView() -> UIScrollView? {
        func find(in view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView, scroll.contentSize.height > 0,
               !(scroll is UITextView) { return scroll }
            for subview in view.subviews {
                if let found = find(in: subview) { return found }
            }
            return nil
        }
        return UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first.flatMap(find)
    }

    @MainActor
    private func scrollDown(_ scroll: UIScrollView, pointsPerSecond: Double, seconds: Double,
                            _ probe: FrameProbe) async {
        var left = Int(seconds * 120)
        let step = pointsPerSecond / 120
        // As a finger does. SwiftUI holds a scroll view that nothing is dragging to the
        // position it last had, and takes it back there whenever a row is measured.
        scroll.delegate?.scrollViewWillBeginDragging?(scroll)
        scroll.delegate?.scrollViewDidEndDragging?(scroll, willDecelerate: true)
        scroll.delegate?.scrollViewWillBeginDecelerating?(scroll)
        defer { scroll.delegate?.scrollViewDidEndDecelerating?(scroll) }
        await probe.run {
            left -= 1
            let end = scroll.contentSize.height + scroll.adjustedContentInset.bottom
                - scroll.bounds.height
            guard left > 0, scroll.contentOffset.y < end else { return false }
            scroll.contentOffset.y = min(end, scroll.contentOffset.y + step)
            probe.place = scroll.contentOffset.y
            return true
        }
    }

    private func settle(_ duration: Duration = .milliseconds(700)) async throws {
        try await Task.sleep(for: duration)
    }
}
