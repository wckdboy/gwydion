import Foundation
import Testing
import GwydionCore
@testable import GwydionFeatures

/// Listen (issue #54): what is read, in which voice, at which speed, and the queue rules.
@Suite("Listen script")
struct ListenScriptTests {
    private func item(title: String = "A title", body: String, summary: String = "", language: String? = nil) -> FeedItem {
        FeedItem(
            id: "item-1",
            sourceID: "s",
            externalID: "e",
            publishedAt: .now,
            ingestedAt: .now,
            title: title,
            summary: summary,
            sanitizedBody: body,
            contentHash: "h",
            language: language
        )
    }

    @Test("The title is read first, then each reader paragraph, with line breaks inside a paragraph spoken as spaces")
    func segments() throws {
        let script = try #require(ListenScript(item: item(body: "First line\nstill first.\n\n  Second   paragraph.  \n\n\n\nThird."), sourceTitle: "Source"))
        #expect(script.segments.map(\.text) == ["A title", "First line still first.", "Second paragraph.", "Third."])
        #expect(script.segments.map(\.paragraphIndex) == [nil, 0, 1, 2])
        #expect(script.displayTitle == "A title")
        #expect(script.sourceTitle == "Source")
    }

    @Test("Segments map onto the reader's own paragraphs, so the spoken one can be highlighted")
    func alignsWithReader() throws {
        let body = "One.\n\n* * *\n\nTwo.\n\n   \n\nThree."
        let reader = ReaderText.paragraphs(of: item(body: body))
        let script = try #require(ListenScript(item: item(body: body), sourceTitle: ""))
        // The separator has nothing to say and is skipped, but the indexes still point at the reader's paragraphs.
        #expect(reader == ["One.", "* * *", "Two.", "Three."])
        #expect(script.segments.compactMap(\.paragraphIndex) == [0, 2, 3])
        for segment in script.segments {
            guard let index = segment.paragraphIndex else { continue }
            #expect(ListenScript.speakable(reader[index]) == segment.text)
        }
    }

    @Test("Social posts without a title read the post, shown by its first words")
    func untitled() throws {
        let script = try #require(ListenScript(item: item(title: "", body: "", summary: "Just a short post about birds."), sourceTitle: "@alice"))
        #expect(script.segments.map(\.text) == ["Just a short post about birds."])
        #expect(script.displayTitle == "Just a short post about birds.")
    }

    @Test("Nothing to read gives no script")
    func empty() {
        #expect(ListenScript(item: item(body: "", summary: ""), sourceTitle: "") == nil)
        #expect(ListenScript(item: item(body: "—\n\n…"), sourceTitle: "") == nil)
    }

    @Test("The article's language picks the voice; a malformed tag falls back to the system voice")
    func languages() {
        #expect(ListenVoice.languageCode("da") == "da")
        #expect(ListenVoice.languageCode("en_us") == "en-US")
        #expect(ListenVoice.languageCode(" EN-gb ") == "en-GB")
        #expect(ListenVoice.languageCode("es-419") == "es-419")
        #expect(ListenVoice.languageCode("zh-Hant-TW") == "zh")
        #expect(ListenVoice.languageCode(nil) == nil)
        #expect(ListenVoice.languageCode("") == nil)
        #expect(ListenVoice.languageCode("english") == nil)
        #expect(ListenVoice.languageCode("1x") == nil)
        #expect(ListenScript(item: item(body: "Hej.", language: "da_DK"), sourceTitle: "")?.languageCode == "da-DK")
    }
}

@Suite("Listen speed")
struct ListenSpeedTests {
    @Test("Speeds stay within 0.8×–2×")
    func clamping() {
        #expect(ListenSpeed.clamped(0.5) == 0.8)
        #expect(ListenSpeed.clamped(3) == 2)
        #expect(ListenSpeed.clamped(.nan) == 1)
        #expect(ListenSpeed.steps.first == 0.8 && ListenSpeed.steps.last == 2)
        #expect(ListenSpeed.steps.contains(1))
    }

    @Test("1× is the synthesizer's normal rate and faster speeds rise steadily inside its range")
    func rates() {
        #expect(ListenSpeed.utteranceRate(for: 1) == 0.5)
        #expect(ListenSpeed.utteranceRate(for: 0.8) == 0.4)
        #expect(ListenSpeed.utteranceRate(for: 2) == 0.75)
        let rates = ListenSpeed.steps.map(ListenSpeed.utteranceRate(for:))
        #expect(rates == rates.sorted())
        #expect(rates.allSatisfy { (0...1).contains($0) })
    }
}

@Suite("Speech queue")
struct SpeechQueueTests {
    @Test("Play starts at the top, pause and resume keep the place")
    func playPause() {
        var queue = SpeechQueue(count: 3)
        #expect(queue.play() == .speak(0))
        #expect(queue.status == .playing)
        #expect(queue.play() == nil)
        #expect(queue.pause() == .pause)
        #expect(queue.pause() == nil)
        #expect(queue.togglePlayPause() == .resume)
        #expect(queue.togglePlayPause() == .pause)
        #expect(queue.index == 0)
    }

    @Test("Each finished paragraph moves to the next; the end of the article stops, with no next item")
    func advancesAndStopsAtTheEnd() {
        var queue = SpeechQueue(count: 2)
        _ = queue.play()
        #expect(queue.segmentFinished() == .speak(1))
        #expect(queue.segmentFinished() == .stop(finished: true))
        #expect(queue.status == .finished)
        #expect(!queue.isActive)
        // A late callback after the end does nothing.
        #expect(queue.segmentFinished() == nil)
        // Playing again starts the same article over.
        #expect(queue.play() == .speak(0))
    }

    @Test("Skipping moves one paragraph and plays; back at the start restarts, forward at the end does nothing")
    func skipping() {
        var queue = SpeechQueue(count: 3)
        _ = queue.play()
        #expect(queue.skip(by: 1) == .speak(1))
        #expect(queue.skip(by: 1) == .speak(2))
        #expect(queue.skip(by: 1) == nil)
        #expect(queue.index == 2)
        #expect(queue.skip(by: -1) == .speak(1))
        #expect(queue.skip(by: -5) == .speak(0))
        #expect(queue.skip(by: -1) == .speak(0))
        _ = queue.pause()
        #expect(queue.skip(by: 1) == .speak(1))
        #expect(queue.status == .playing)
    }

    @Test("Stop resets; a finish callback while paused is ignored; an interruption shows paused")
    func stopAndInterruptions() {
        var queue = SpeechQueue(count: 2)
        #expect(queue.stop() == nil)
        _ = queue.play()
        queue.interrupted()
        #expect(queue.status == .paused)
        #expect(queue.segmentFinished() == nil)
        #expect(queue.stop() == .stop(finished: false))
        #expect(queue.status == .idle && queue.index == 0)
    }

    @Test("An empty queue never plays")
    func empty() {
        var queue = SpeechQueue(count: 0)
        #expect(queue.play() == nil)
        #expect(queue.skip(by: 1) == nil)
    }
}

@Suite("Listen controller", .serialized)
@MainActor
struct ListenControllerTests {
    @Test("Speed changes are clamped and stored through the callback")
    func speedIsPersisted() {
        var stored: [Double] = []
        let controller = ListenController(speed: 5) { stored.append($0) }
        #expect(controller.speed == 2)
        controller.setSpeed(1.25)
        controller.setSpeed(1.25)
        controller.setSpeed(0.1)
        #expect(stored == [1.25, 0.8])
        #expect(!controller.isActive)
    }
}
