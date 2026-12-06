import Foundation
import IssaEPUB
import Testing
@testable import IssaAsk

@Suite("AskVoiceAlternative and spoiler-safe speechHintNames")
struct AskVoiceAlternativeTests {
    @Test("surfaces Apple N-best alternative containing a read name and replaces only the aligned word")
    func matchesFullAndTailOnlyAlternatives() {
        let names = ["Maren", "Corbin", "Kestrel"]

        // Full-sentence alternative
        let full = AskVoiceAlternative.suggestions(
            for: "Who is coastal?",
            segments: [.init(text: "Who is coastal?", alternatives: ["Who is Kestrel?"])],
            readNames: names,
        )
        #expect(full.count == 1)
        #expect(full[0].original == "coastal")
        #expect(full[0].replacement == "Kestrel")
        #expect(full[0].applied(to: "Who is coastal?") == "Who is Kestrel?")

        // Tail-only alternative emitted by Apple DictationTranscriber
        let tail = AskVoiceAlternative.suggestions(
            for: "Who is coastal?",
            segments: [
                .init(text: "Who is", alternatives: ["Who is"]),
                .init(text: "coastal?", alternatives: ["coastal?", "Kestrel?"]),
            ],
            readNames: names,
        )
        #expect(tail.count == 1)
        #expect(tail[0].applied(to: "Who is coastal?") == "Who is Kestrel?")
    }

    @Test("aligns alternatives to their own segment in multi-sentence dictation")
    func multiSentenceSegmentAlignment() {
        let chips = AskVoiceAlternative.suggestions(
            for: "Who is coastal? Where did she go?",
            segments: [
                .init(text: "Who is coastal?", alternatives: ["Who is Kestrel?"]),
                .init(text: "Where did she go?", alternatives: ["Where did she go?"]),
            ],
            readNames: ["Kestrel", "Maren"],
        )
        #expect(chips.count == 1)
        #expect(chips[0].original == "coastal")
        #expect(chips[0].applied(to: "Who is coastal? Where did she go?") == "Who is Kestrel? Where did she go?")
    }

    @Test("never surfaces unread names, already-present names, or common stop/honorific words")
    func ignoresUnreadOrAlreadyPresentOrCommonWords() {
        let unread = AskVoiceAlternative.suggestions(
            for: "Who is quarrel?",
            segments: [.init(text: "Who is quarrel?", alternatives: ["Who is SecretVillain?"])],
            readNames: ["Maren", "Corbin"],
        )
        #expect(unread.isEmpty)

        let already = AskVoiceAlternative.suggestions(
            for: "Who is Maren?",
            segments: [.init(text: "Who is Maren?", alternatives: ["Who is Maren?"])],
            readNames: ["Maren"],
        )
        #expect(already.isEmpty)

        let common = AskVoiceAlternative.suggestions(
            for: "Who is a doctor?",
            segments: [.init(text: "Who is a doctor?", alternatives: ["Who is The Professor?"])],
            readNames: ["The Harbor", "Professor Maren", "Order of the Lantern"],
        )
        #expect(common.isEmpty)
    }

    @Test("speechHintNames stays strictly before ReadingBoundary and excludes unread chapters")
    func speechHintNamesRespectsBoundary() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-hints-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let epubURL = dir.appending(path: "book.epub")
        try TestEPUB.write(
            to: epubURL,
            title: "Harbor Watch",
            authors: ["Elena Vance"],
            chapters: [
                .init(href: "ch1.xhtml", navTitle: "Chapter 1", bodyText: "Maren met Corbin at the harbor. Maren spoke to Corbin again. Maren trusted Corbin."),
                .init(href: "ch2.xhtml", navTitle: "Chapter 2", bodyText: "Zephira arrived in secret. Zephira met Zephira's twin. Zephira hid."),
            ],
        )
        let source = try BookSource(bookUUID: "voice-book-1", fileURL: epubURL)
        let store = AskIndexStore(directory: dir)
        try await store.prepare(source: source)

        let ch1End = ReadingBoundary(spineIndex: 0, charOffset: 99_999, chapterTitle: "Chapter 1", pageNumber: 1, kind: .pageEnd)
        let scope = AskScope(current: AskScope.Volume(source: source, boundary: ch1End))
        let res = await store.speechHintNames(in: scope)
        #expect(res.hints.contains("Maren"))
        #expect(res.hints.contains("Corbin"))
        #expect(!res.hints.contains("Zephira"))
        #expect(!res.allReadNames.contains("Zephira"))
    }

    @Test("speechHintNames reads a guarded earlier book behind the open one, and never its next-book preview")
    func speechHintNamesAcrossASeries() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-series-hints-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let filler = String(
            repeating: "The northern sea carried cold spray across the timber deck while the lanterns swung in the wind. ",
            count: 35,
        )
        let earlierURL = dir.appending(path: "book1.epub")
        try TestEPUB.write(
            to: earlierURL,
            title: "The First Tide",
            authors: ["Elena Vance"],
            chapters: [
                .init(href: "ch1.xhtml", navTitle: "Chapter 1", bodyText: "Thomas met Eleanor at the harbor. Thomas spoke to Eleanor again. Thomas trusted Eleanor. \(filler)"),
                .init(href: "ch2.xhtml", navTitle: "Chapter 2", bodyText: "Waves broke over the prow as the fleet rounded the headland. \(filler)"),
                .init(href: "ch3.xhtml", navTitle: "Chapter 3", bodyText: "Watchfires flickered along the high ridge above the harbor mouth. \(filler)"),
                .init(href: "ch4.xhtml", navTitle: "Chapter 4", bodyText: "The fleet escaped through the ice channel toward the southern coast. \(filler)"),
                .init(
                    href: "preview.xhtml",
                    navTitle: "Excerpt from The Second Tide",
                    bodyText: """
                    Read on for an excerpt from the next book in the series, The Second Tide, \
                    available now! Margaret arrived in secret. Margaret met Margaret's twin. Margaret hid.
                    """,
                ),
            ],
        )
        let currentURL = dir.appending(path: "book2.epub")
        try TestEPUB.write(
            to: currentURL,
            title: "The Second Tide",
            authors: ["Elena Vance"],
            chapters: [
                .init(href: "ch1.xhtml", navTitle: "Chapter 1", bodyText: "Maren met Corbin at the harbor. Maren spoke to Corbin again. Maren trusted Corbin."),
                .init(href: "ch2.xhtml", navTitle: "Chapter 2", bodyText: "Zephira arrived in secret. Zephira met Zephira's twin. Zephira hid."),
            ],
        )
        let earlier = try BookSource(bookUUID: "voice-series-1", fileURL: earlierURL)
        let current = try BookSource(bookUUID: "voice-series-2", fileURL: currentURL)
        let store = AskIndexStore(directory: dir)
        try await store.prepare(source: earlier)
        try await store.prepare(source: current)

        // As the sheet hands it over before anything has been asked: the
        // earlier book not yet guarded, which the read does for itself.
        let ch1End = ReadingBoundary(spineIndex: 0, charOffset: 99_999, chapterTitle: "Chapter 1", pageNumber: 1, kind: .pageEnd)
        let scope = AskScope(
            current: AskScope.Volume(source: current, boundary: ch1End, bookNumber: 2),
            earlier: [.earlier(source: earlier, bookNumber: 1)],
        )
        let res = await store.speechHintNames(in: scope)
        #expect(res.allReadNames.contains("Thomas"))
        #expect(res.allReadNames.contains("Eleanor"))
        #expect(!res.allReadNames.contains("Margaret"))
        #expect(!res.allReadNames.contains("Zephira"))
        let maren = try #require(res.hints.firstIndex(of: "Maren"))
        let thomas = try #require(res.hints.firstIndex(of: "Thomas"))
        #expect(maren < thomas)

        // Short of room, the open book keeps half and the earlier book the rest.
        let tight = await store.speechHintNames(in: scope, hintLimit: 2)
        #expect(tight.hints.count == 2)
        #expect(Set(tight.hints).intersection(["Maren", "Corbin"]).count == 1)
        #expect(Set(tight.hints).intersection(["Thomas", "Eleanor"]).count == 1)
        #expect(tight.allReadNames == res.allReadNames)
    }
}
