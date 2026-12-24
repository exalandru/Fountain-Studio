import FountainCore
import Testing

@testable import FountainAppModel

/// The player as event tables: what each order of events does, late answers included.
struct ReadAloudPlayerTests {
    typealias P = ReadAloudPlayer

    private func loaded(_ count: Int = 8, at: Int = 0) -> P {
        var p = P()
        _ = p.send(.load(count: count, at: at))
        return p
    }

    /// Answers every request with a clip, as a provider that never fails would.
    @discardableResult
    private func deliver(_ p: inout P) -> [P.Effect] {
        var effects: [P.Effect] = []
        while let i = p.inFlight { effects += p.send(.prepared(i, generation: p.generation)) }
        return effects
    }

    private let failure = ReadingFailure(title: "no", fix: .retry)

    @Test func aReadingPreparesPlaysAndGoesOn() {
        var p = P()
        #expect(p.send(.load(count: 2, at: 0)) == [.cancel, .stopAudio, .prepare(0, generation: p.generation)])
        #expect(p.phase == .preparing)
        let first = p.send(.prepared(0, generation: p.generation))
        #expect(first == [.play(0, take: p.take), .prepare(1, generation: p.generation)])
        #expect(p.phase == .playing)
        #expect(p.send(.prepared(1, generation: p.generation)).isEmpty)
        #expect(p.send(.finished(take: p.take)) == [.play(1, take: p.take)])
        #expect(p.send(.finished(take: p.take)) == [.stopAudio, .ended])
        #expect(p.phase == .idle)
    }

    @Test func neverMoreThanThreeAheadAndOneRequestAtATime() {
        var p = loaded(20)
        var asked: [Int] = [0]
        for _ in 0..<20 {
            guard let i = p.inFlight else { break }
            for effect in p.send(.prepared(i, generation: p.generation)) { if case .prepare(let j, _) = effect { asked.append(j) } }
        }
        #expect(asked == [0, 1, 2, 3])  // the one heard and three ahead
        #expect(p.ready == [0, 1, 2, 3] && p.inFlight == nil)
        let effects = p.send(.finished(take: p.take))
        #expect(effects == [.play(1, take: p.take), .prepare(4, generation: p.generation)])
        #expect(p.ready.filter { $0 > p.index }.count + (p.inFlight == nil ? 0 : 1) == P.ahead)
    }

    @Test(arguments: ["stop", "pause", "seek", "replace", "edited"])
    func aLateClipIsDropped(_ cut: String) {
        var p = loaded()
        let old = p.generation
        let events: [String: P.Event] = ["stop": .stop, "pause": .pause, "seek": .seek(5), "replace": .replace(count: 8, at: 0), "edited": .edited]
        #expect(p.send(events[cut]!).contains(.cancel))
        let before = p
        #expect(p.send(.prepared(0, generation: old)).isEmpty)
        #expect(p == before)
        #expect(p.send(.failed(0, failure, generation: old)).isEmpty)
        #expect(p == before)
    }

    @Test func aLateEndOfAClipIsIgnored() {
        var p = loaded()
        deliver(&p)
        let old = p.take
        _ = p.send(.seek(3))
        #expect(p.send(.finished(take: old)).isEmpty)
        #expect(p.index == 3)
    }

    @Test func pauseWhilePreparingThenPlayAsksAgain() {
        var p = loaded()
        #expect(p.send(.pause) == [.cancel])
        #expect(p.phase == .paused && p.inFlight == nil)
        #expect(p.send(.play) == [.prepare(0, generation: p.generation)])
        #expect(p.phase == .preparing)
    }

    @Test func pauseAndResumeKeepTheClipMidway() {
        var p = loaded()
        deliver(&p)
        #expect(p.send(.pause) == [.cancel, .pauseAudio])
        let take = p.take
        // (An end received during the pause is another case: `anEndReceivedJustAsItIsPausedIsRemembered`.)
        #expect(p.send(.play).first == .resumeAudio)
        #expect(p.phase == .playing && p.take == take)
    }

    @Test func aFailureStopsAndRetryAsksAgain() {
        var p = loaded()
        #expect(p.send(.failed(0, failure, generation: p.generation)).isEmpty)
        #expect(p.phase == .failed(failure))
        #expect(p.send(.retry) == [.prepare(0, generation: p.generation)])
        #expect(p.phase == .preparing)
        deliver(&p)
        #expect(p.phase == .playing)
    }

    @Test func aFailureAheadIsSaidWhenTheReadingGetsThere() {
        var p = loaded()
        _ = p.send(.prepared(0, generation: p.generation))
        _ = p.send(.failed(1, failure, generation: p.generation))
        #expect(p.phase == .playing && p.inFlight == nil)  // nothing more is asked, nothing is skipped
        #expect(p.send(.finished(take: p.take)) == [.stopAudio])
        #expect(p.phase == .failed(failure) && p.index == 1)
    }

    @Test func changingTheProviderWhilePreparingAsksAgainAndKeepsTheLine() {
        var p = loaded(8, at: 2)
        let old = p.generation
        #expect(p.send(.replace(count: 8, at: 2)) == [.cancel, .stopAudio, .prepare(2, generation: p.generation)])
        #expect(p.generation > old && p.phase == .preparing)
        // While paused or failed, nothing is asked until Play.
        _ = p.send(.pause)
        #expect(p.send(.replace(count: 8, at: 2)) == [.cancel, .stopAudio])
        #expect(p.phase == .paused)
    }

    @Test func theScriptEndsWithTheLastUnit() {
        var p = loaded(3, at: 2)
        deliver(&p)
        #expect(p.send(.finished(take: p.take)) == [.stopAudio, .ended])
        #expect(!p.isActive)
        #expect(p.send(.play).isEmpty && p.send(.seek(0)).isEmpty)
    }

    @Test func anEditPausesAndPlayAsksForTheUnitsAgain() {
        var p = loaded()
        deliver(&p)
        #expect(p.send(.edited) == [.cancel, .stopAudio])
        #expect(p.phase == .paused && p.stale && p.ready.isEmpty)
        #expect(p.send(.play) == [.reload])
        #expect(p.send(.seek(1)) == [.reload])
        _ = p.send(.replace(count: 9, at: 4))
        #expect(!p.stale && p.phase == .paused && p.index == 4)
        #expect(p.send(.play) == [.prepare(4, generation: p.generation)])
    }

    @Test func nextAndPreviousStayInTheScriptAndKeepTheIntent() {
        var p = loaded(5)
        deliver(&p)
        #expect(p.send(.seek(1)).contains(.play(1, take: p.take)))  // already there: heard at once
        _ = p.send(.seek(-1))
        #expect(p.index == 0)
        _ = p.send(.seek(99))
        #expect(p.index == 4 && p.phase == .preparing)
        _ = p.send(.pause)
        #expect(p.send(.seek(2)) == [.cancel, .stopAudio])
        #expect(p.phase == .paused && p.index == 2)
    }

    @Test func aDeadOutputIsAFailure() {
        var p = loaded()
        deliver(&p)
        _ = p.send(.playbackFailed(failure, take: p.take))
        #expect(p.phase == .failed(failure))
    }

    @Test func anEndReceivedJustAsItIsPausedIsRemembered() {
        var p = loaded(2)
        deliver(&p)
        let take = p.take
        _ = p.send(.pause)
        #expect(p.send(.finished(take: take)).isEmpty && p.index == 0)
        // Play goes on to the next line instead of resuming an empty output.
        #expect(p.send(.play).contains(.play(1, take: p.take)))
        #expect(p.phase == .playing && p.index == 1)
        _ = p.send(.pause)
        _ = p.send(.finished(take: p.take))
        #expect(p.send(.play) == [.stopAudio, .ended])
    }

    // MARK: What a reading covers

    @Test func theStartTheSceneAndTheSelection() {
        let text = "INT. A - DAY\n\nHe waits.\n\nMARA\nHello.\n\nINT. B - DAY\n\nShe leaves.\n"
        let units = readingUnits(parseScreenplay(text), options: ReadingOptions(announceNames: true))
        #expect(units.map(\.text) == ["INT. A - DAY", "He waits.", "Mara", "Hello.", "INT. B - DAY", "She leaves."])
        let ns = text as String
        func offset(_ s: String) -> Int { ns.utf16.distance(from: ns.utf16.startIndex, to: ns.range(of: s)!.lowerBound) }
        #expect(ReadingSpan.start(units, caret: 0) == 0)
        #expect(ReadingSpan.start(units, caret: offset("llo.")) == 2)  // with the name said before it
        #expect(ReadingSpan.start(units, caret: offset("MARA")) == 2)
        #expect(ReadingSpan.start(units, caret: 10_000) == units.count - 1)
        #expect(ReadingSpan.endOfScene(units, from: 1).map(\.text).last == "Hello.")
        #expect(ReadingSpan.selection(units, from: offset("Hello"), to: offset("Hello") + 2).map(\.text) == ["Mara", "Hello."])
        #expect(ReadingSpan.selection(units, from: offset("waits"), to: offset("INT. B") + 3).count == 4)
    }
}
