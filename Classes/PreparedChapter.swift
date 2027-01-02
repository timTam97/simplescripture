//
//  PreparedChapter.swift
//  SimpleScripture
//
//  A chapter read and built, ready for a pane to show.
//
//  Building one is a few milliseconds of work: the document, the words each
//  Strong's number tags, and the original words. At a page turn it stood between
//  the tap and the first frame of the slide, where a ProMotion display has 8 ms
//  for everything. So once a chapter has been on the page for a moment, the ones
//  either side of it are prepared in the background, and a turn finds its chapter
//  ready.
//

import Foundation

/// A chapter as a pane shows it, but for what belongs to the reader and not the chapter:
/// the colours of bookmarks and the marks of a search result.
struct PreparedChapter: Sendable {
    /// Which chapter, and every setting that decides what is in it. A setting changed
    /// since is another request, so nothing prepared can be out of date: the stores it is
    /// read from never change.
    struct Request: Hashable, Sendable {
        let module: String
        /// As `createRefString` spells it, whatever spelling it was asked for in.
        let ref: String
        let mode: ReadingMode
        /// What the display menu asks for. The KJV line has no morphology tags while the
        /// original words are shown (`PreparedChapter.options`).
        let options: PSChapterExpander.Options
        let strongs: StrongsDisplay
        let showsOriginal: Bool
    }

    let document: ChapterDocument
    let interlinear: InterlinearChapter?

    /// Reads and builds it, on any thread.
    init(_ request: Request) {
        interlinear = request.showsOriginal
            ? PSInterlinearStore.shared?.chapter(module: request.module, ref: request.ref) : nil
        let built = PSContentReader.shared.chapterDocument(
            module: request.module,
            ref: request.ref,
            kind: request.mode == .bible ? .bible : .commentary,
            options: Self.options(request.options, withOriginal: interlinear != nil),
            applyBookmarkHighlights: false
        ) ?? ChapterDocument()
        document = request.strongs.linksWords
            ? Self.annotating(built, for: request, highlighting: []) : built
    }

    /// With the original words shown, the Morph row puts each word's parsing
    /// under it, and the KJV line is drawn without its own tags: they are the
    /// same parsings again, in the middle of the sentence.
    static func options(_ options: PSChapterExpander.Options,
                        withOriginal: Bool) -> PSChapterExpander.Options {
        var options = options
        if withOriginal { options.morphs = false }
        return options
    }

    /// `document` with its Strong's annotations: the words that have one of `numbers`
    /// marked, and in Underlined Words or Invisible mode (`StrongsDisplay.linksWords`)
    /// every tagged word linked to its numbers.
    static func annotating(_ document: ChapterDocument, for request: Request,
                           highlighting numbers: [String]) -> ChapterDocument {
        guard !document.verses.isEmpty else { return document }
        let reader = PSContentReader.shared
        let wordMaps = reader.wordMaps(module: request.module, ref: request.ref)
        // A word is found by the chapter's own Strong's markers, so the chapter
        // is read with the numbers on: `document` itself when it has them, and
        // otherwise the same chapter built again with them — always, in
        // Underlined Words mode. Not for a chapter with no word maps (a
        // commentary's), which has nothing to annotate.
        let tagged: ChapterDocument
        if wordMaps.isEmpty
            || document.verses.contains(where: \.carriesStrongsMarkers) {
            tagged = document
        } else {
            // And with nothing else that stands among the words: none of it is looked at.
            var options = request.options
            options.strongs = true
            options.morphs = false
            options.footnotes = false
            options.redLetter = false
            guard let built = reader.chapterDocument(
                module: request.module,
                ref: request.ref,
                kind: request.mode == .bible ? .bible : .commentary,
                options: options,
                applyBookmarkHighlights: false
            ) else { return document }
            tagged = built
        }
        return ChapterTextRenderer.annotatingStrongs(
            highlighting: Set(numbers),
            linkingWords: request.strongs.linksWords,
            underliningWords: request.strongs != .invisible,
            wordMaps: wordMaps,
            taggedIn: tagged,
            in: document
        )
    }
}

/// The last chapters a pane showed and the ones it may show next.
@MainActor
final class PreparedChapters {
    /// The one showing, the one before it, and the two either side.
    private static let limit = 4
    /// Least recently asked for first.
    private var chapters: [(request: PreparedChapter.Request, chapter: PreparedChapter)] = []

    /// The chapter if it is there, and nil if it would have to be built.
    func ready(_ request: PreparedChapter.Request) -> PreparedChapter? {
        chapters.first { $0.request == request }?.chapter
    }

    /// The chapter, built here and now if it has not been.
    func chapter(_ request: PreparedChapter.Request) -> PreparedChapter {
        let chapter = ready(request) ?? PreparedChapter(request)
        keep(chapter, for: request)
        return chapter
    }

    func keep(_ chapter: PreparedChapter, for request: PreparedChapter.Request) {
        chapters.removeAll { $0.request == request }
        chapters.append((request, chapter))
        if chapters.count > Self.limit { chapters.removeFirst() }
    }
}
