import FountainCore
import Foundation

// The reading as a state machine: events in, effects out. It owns no audio, no task and no clip, so that every order of
// events can be tried in a test. A clip that arrives late (after stop, pause, a skip or a change of voices) carries an
// old generation and is dropped.

/// What went wrong, as the reading bar says it. The controller builds it; the player only keeps it.
public struct ReadingFailure: Equatable, Sendable {
    public enum Fix: Equatable, Sendable { case retry, key, settings, voices }
    public var title: String
    public var hint: String
    /// The provider's own words; often empty.
    public var detail: String
    public var fix: Fix

    public init(title: String, hint: String = "", detail: String = "", fix: Fix = .retry) {
        self.title = title
        self.hint = hint
        self.detail = detail
        self.fix = fix
    }
}

public struct ReadAloudPlayer: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle, preparing, playing, paused
        case failed(ReadingFailure)
    }

    /// Units prepared (or being prepared) beyond what is playing, at most (R1).
    public static let ahead = 3

    public enum Event: Equatable, Sendable {
        /// A new reading of `count` units from `at`.
        case load(count: Int, at: Int)
        /// Other units or other voices for the reading in progress: every clip is void, the intent stays.
        case replace(count: Int, at: Int)
        case play, pause, stop, retry
        case seek(Int)
        /// The script changed: the units no longer describe it.
        case edited
        case prepared(Int, generation: Int)
        case failed(Int, ReadingFailure, generation: Int)
        /// The clip of take `take` was heard to its end.
        case finished(take: Int)
        case playbackFailed(ReadingFailure, take: Int)
    }

    public enum Effect: Equatable, Sendable {
        /// Cancel the request in flight.
        case cancel
        case prepare(Int, generation: Int)
        case play(Int, take: Int)
        case pauseAudio, resumeAudio, stopAudio
        /// The script was edited: compute the units again, then send `replace` and `play`.
        case reload
        /// The last unit was heard.
        case ended
    }

    public private(set) var phase: Phase = .idle
    public private(set) var count = 0
    /// The unit being prepared, heard or paused on.
    public private(set) var index = 0
    /// Of the requests: bumped whenever those in flight are void.
    public private(set) var generation = 0
    /// Of the audio: bumped whenever a "finished" of an earlier clip must be ignored.
    public private(set) var take = 0
    /// Indices whose clip is held.
    public private(set) var ready: Set<Int> = []
    public private(set) var inFlight: Int?
    public private(set) var stale = false
    /// The output holds the clip of `index`, paused midway.
    private var audioHeld = false
    /// That clip reached its end just as it was paused: the next Play goes on to the following unit.
    private var heardOut = false
    /// A unit ahead could not be prepared: said when the reading gets there, not before (nothing is skipped).
    private var held: (index: Int, failure: ReadingFailure)?

    public init() {}

    public static func == (a: ReadAloudPlayer, b: ReadAloudPlayer) -> Bool {
        a.phase == b.phase && a.count == b.count && a.index == b.index && a.generation == b.generation && a.take == b.take
            && a.ready == b.ready && a.inFlight == b.inFlight && a.stale == b.stale && a.audioHeld == b.audioHeld && a.heardOut == b.heardOut
            && a.held?.index == b.held?.index && a.held?.failure == b.held?.failure
    }

    public var isActive: Bool { phase != .idle }
    /// Sound is wanted: playing or on the way to it.
    public var isRunning: Bool { phase == .playing || phase == .preparing }

    public mutating func send(_ event: Event) -> [Effect] {
        switch event {
        case .load(let n, let at):
            voidEverything()
            count = n
            index = max(0, min(at, n - 1))
            guard n > 0 else { phase = .idle; return [.cancel, .stopAudio] }
            phase = .preparing
            return [.cancel, .stopAudio] + topUp()

        case .replace(let n, let at):
            guard isActive else { return [] }
            guard n > 0 else { return send(.stop) }
            let running = isRunning
            voidEverything()
            count = n
            index = max(0, min(at, n - 1))
            phase = running ? .preparing : .paused
            return [.cancel, .stopAudio] + topUp()

        case .play:
            if case .failed = phase { return send(.retry) }
            guard phase == .paused else { return [] }
            if stale { return [.reload] }
            if audioHeld {
                audioHeld = false
                phase = .playing
                if heardOut {
                    heardOut = false
                    return send(.finished(take: take))
                }
                return [.resumeAudio] + topUp()
            }
            if ready.contains(index) {
                phase = .playing
                take += 1
                return [.play(index, take: take)] + topUp()
            }
            phase = .preparing
            return topUp()

        case .pause:
            guard isRunning else { return [] }
            let playing = phase == .playing
            generation += 1
            inFlight = nil
            held = nil
            phase = .paused
            audioHeld = playing
            heardOut = false
            return playing ? [.cancel, .pauseAudio] : [.cancel]

        case .stop:
            guard isActive else { return [] }
            voidEverything()
            phase = .idle
            count = 0
            index = 0
            return [.cancel, .stopAudio]

        case .seek(let to):
            guard isActive else { return [] }
            if stale { return [.reload] }
            let running = isRunning
            let target = max(0, min(to, count - 1))
            generation += 1
            take += 1
            index = target
            inFlight = nil
            held = nil
            audioHeld = false
            ready = ready.filter { $0 >= target && $0 <= target + Self.ahead }
            if !running {
                phase = .paused
                return [.cancel, .stopAudio]
            }
            if ready.contains(target) {
                phase = .playing
                take += 1
                return [.cancel, .stopAudio, .play(target, take: take)] + topUp()
            }
            phase = .preparing
            return [.cancel, .stopAudio] + topUp()

        case .retry:
            guard case .failed = phase else { return [] }
            if stale { return [.reload] }
            generation += 1
            held = nil
            inFlight = nil
            phase = .preparing
            return topUp()

        case .edited:
            guard isActive, !stale else { return [] }
            voidEverything()
            stale = true
            phase = .paused
            return [.cancel, .stopAudio]

        case .prepared(let i, let g):
            guard g == generation, inFlight == i else { return [] }
            inFlight = nil
            ready.insert(i)
            var effects: [Effect] = []
            if phase == .preparing, i == index {
                phase = .playing
                take += 1
                effects.append(.play(i, take: take))
            }
            return effects + topUp()

        case .failed(let i, let failure, let g):
            guard g == generation, inFlight == i else { return [] }
            inFlight = nil
            if phase == .preparing, i == index {
                generation += 1
                phase = .failed(failure)
            } else {
                held = (i, failure)
            }
            return []

        case .finished(let t):
            guard t == take else { return [] }
            if phase == .paused, audioHeld {
                heardOut = true
                return []
            }
            guard phase == .playing else { return [] }
            ready.remove(index)
            guard index + 1 < count else {
                voidEverything()
                phase = .idle
                count = 0
                index = 0
                return [.stopAudio, .ended]
            }
            index += 1
            if ready.contains(index) {
                take += 1
                return [.play(index, take: take)] + topUp()
            }
            if let held, held.index == index {
                generation += 1
                self.held = nil
                phase = .failed(held.failure)
                return [.stopAudio]
            }
            phase = .preparing
            return topUp()

        case .playbackFailed(let failure, let t):
            guard t == take, phase == .playing else { return [] }
            generation += 1
            inFlight = nil
            ready.remove(index)
            phase = .failed(failure)
            return [.cancel, .stopAudio]
        }
    }

    private mutating func voidEverything() {
        generation += 1
        take += 1
        ready = []
        inFlight = nil
        held = nil
        audioHeld = false
        stale = false
    }

    /// One request at a time: the next missing unit of the window.
    private mutating func topUp() -> [Effect] {
        guard isRunning, inFlight == nil, held == nil else { return [] }
        let first = phase == .playing ? index + 1 : index
        let end = min(count, first + Self.ahead)
        guard first < end, let next = (first..<end).first(where: { !ready.contains($0) }) else { return [] }
        inFlight = next
        return [.prepare(next, generation: generation)]
    }
}

// MARK: - What a reading covers

/// Where the units of a reading come from and where it ends. Ranges are UTF-16 offsets of the script.
public enum ReadingSpan {
    /// The first unit at or after the caret (with the name announced before it); the last when the caret is past them all.
    public static func start(_ units: [ReadingUnit], caret: Int) -> Int {
        guard var i = units.firstIndex(where: { $0.range.to >= caret }) else { return max(0, units.count - 1) }
        if i > 0, units[i - 1].kind == .name { i -= 1 }
        return i
    }

    /// The units up to the end of the scene of `from`.
    public static func endOfScene(_ units: [ReadingUnit], from: Int) -> [ReadingUnit] {
        guard units.indices.contains(from) else { return units }
        let scene = units[from].scene
        var end = from
        while end + 1 < units.count, units[end + 1].scene == scene { end += 1 }
        return Array(units[...end])
    }

    /// The units the selection touches, whole, with the name announced before the first.
    public static func selection(_ units: [ReadingUnit], from: Int, to: Int) -> [ReadingUnit] {
        units.enumerated().filter { i, u in
            if u.kind == .name {
                // Announced with the speech it introduces.
                guard units.indices.contains(i + 1) else { return false }
                let next = units[i + 1].range
                return next.from < to && next.to > from
            }
            return u.range.from < to && u.range.to > from
        }.map(\.element)
    }
}
