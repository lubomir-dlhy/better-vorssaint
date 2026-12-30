// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AVFoundation
import Combine

/// Runs the editor's real trim, seek and undo code against a player that
/// records what it is asked for.
enum RecorderTrimDragTests {
    enum NSEvent { nonisolated(unsafe) static var pressedMouseButtons = 1 }
    final class AVPlayerItem {
        let asset: Asset
        var audioMix: Int?
        var videoComposition: String?
        init(asset: Asset) { self.asset = asset }
    }
    struct Asset {
        let ranges: [ClosedRange<Double>]
        var length: Double { ranges.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
        func loadTracks(withMediaType type: AVMediaType) async throws -> [Int] { [1] }
    }
    enum RecorderComposition {
        struct Result {
            let asset: Asset
            let audioTrackIDs: [RecorderAudioSource: CMPersistentTrackID] = [:]
            let duration: CMTime
        }
        nonisolated(unsafe) static var builds = 0
        /// Builds of the asset 1 wait here until the test ends them, well or badly.
        nonisolated(unsafe) static var waiting: [CheckedContinuation<Bool, Never>] = []
        @MainActor static func build(from asset: Int, ranges: [ClosedRange<Double>], includesAudio: Bool) async -> Result? {
            builds += 1
            if asset == 1 {
                guard await withCheckedContinuation({ waiting.append($0) }) else { return nil }
            }
            guard !ranges.isEmpty else { return nil }
            let length = ranges.reduce(CMTime.zero) {
                $0 + CMTime(seconds: $1.upperBound - $1.lowerBound, preferredTimescale: 600)
            }
            return Result(asset: Asset(ranges: ranges), duration: length)
        }
        static func audioMix(trackIDs: [RecorderAudioSource: CMPersistentTrackID],
                             document: RecorderEditDocument) -> Int? { nil }
    }
    struct RecorderComposer {
        let plan: Int
        let canvasSize = CGSize.zero
        static func makePlan(document: RecorderEditDocument, track: Int, sourceSize: CGSize,
                             frameRate: Int, duration: Double) -> Int? {
            planned.append(document)
            return nil
        }
        nonisolated(unsafe) static var planned: [RecorderEditDocument] = []
        static func videoComposition(track: Int, asset: Asset, duration: CMTime, frameRate: Int,
                                     composer: RecorderComposer, sourceSize: CGSize,
                                     outputSize: CGSize) async -> String? { nil }
    }
    final class Player {
        var currentItem: AVPlayerItem?
        var isMuted = true
        var isRunning = false
        var time = 0.0
        func play() { isRunning = true }
        func pause() { isRunning = false }
        func replaceCurrentItem(with item: AVPlayerItem) {
            currentItem = item
            time = 0
        }
        func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime) { self.time = time.seconds }
        private var observer: ((CMTime) -> Void)?
        func addPeriodicTimeObserver(forInterval: CMTime, queue: DispatchQueue?,
                                     using block: @escaping (CMTime) -> Void) -> Any {
            observer = block
            return 0
        }
        func tick(after seconds: Double = 0) {
            if isRunning { time = min(time + seconds, currentItem?.asset.length ?? 0) }
            observer?(CMTime(seconds: time, preferredTimescale: 600))
        }
        /// The moment of the recording on screen.
        var shown: Double {
            var left = time
            for range in currentItem?.asset.ranges ?? [] {
                let span = range.upperBound - range.lowerBound
                if left < span - 0.001 { return range.lowerBound + left }
                left -= span
            }
            return currentItem?.asset.ranges.last?.upperBound ?? -1
        }
    }
    class State: ObservableObject {
        let player = Player()
        let duration = 60.0
        var sourceAsset = 0
        var sourceSize = CGSize.zero
        var timeObserver: Any?
        let sourceFrameRate = 60
        let pointerTrack = 0
        let isPickingBlurArea = false
        let isAimingZoom = false
        var isPlaying = false
        var currentTime = 0.0
        var outputDuration = 0.0
        var audioTrackIDs: [RecorderAudioSource: CMPersistentTrackID] = [:]
        var compositionTask: Task<Void, Never>?
        var previewTask: Task<Void, Never>?
        var undoStack: [RecorderEditDocument] = []
        var redoStack: [RecorderEditDocument] = []
        var suppressUndo = false
        var interactionSnapshot: RecorderEditDocument?
        var selectedZoomID: UUID?
        var selectedBlurID: UUID?
        var saves = 0
        var saved: RecorderEditDocument?
        func persist() {
            saves += 1
            saved = (self as? Model)?.document
        }
        func zoom(_ id: UUID) -> RecorderTimeline.ZoomSegment? { nil }
        func endPickingBlurArea() {}
        func applyAudioMix() {}
    }

    /// Runs what the main actor has been given so far.
    static func turn(_ task: Task<Void, Never>? = nil) {
        var done = false
        Task { @MainActor in
            await task?.value
            done = true
        }
        while !done { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
    }
    static func settle(_ model: Model) {
        while let task = model.compositionTask { turn(task) }
    }

    static func opened(cuts: [RecorderTimeline.Cut] = []) -> Model {
        let model = Model()
        model.suppressUndo = true
        model.document.cuts = cuts
        model.document = model.document.sanitized(duration: model.duration)
        model.suppressUndo = false
        model.observeTime()
        model.rebuildComposition()
        settle(model)
        RecorderComposition.builds = 0
        return model
    }

    static func run(_ suite: TestSuite) {
        let model = opened()
        let before = model.document
        var follows = true
        for step in 1...180 {
            model.setTrimStart(Double(step) / 10)
            settle(model)
            follows = follows && abs(model.player.shown - Double(step) / 10) < 0.01
        }
        suite.expect(follows, "every step of a trim drag shows the frame at the handle")
        suite.expect(RecorderComposition.builds == 0 && model.saves == 180,
                     "a held trim handle builds no composition and saves every step")
        suite.expect(model.outputDuration == 42 && model.currentTime == 0, "the transport follows a held handle")
        model.commitTrim()
        settle(model)
        suite.expect(RecorderComposition.builds == 1 && model.saves == 180
                     && model.player.currentItem?.asset.ranges == [18...60],
                     "letting go gives the player the trimmed recording once")
        model.commitTrim()
        settle(model)
        suite.expect(RecorderComposition.builds == 1 && model.undoStack.count == 1, "letting go twice changes nothing")

        model.setTrimStart(5)
        suite.expect(RecorderComposition.builds == 0 || model.player.currentItem?.asset.ranges == [18...60],
                     "a handle dragged back out waits for the wider recording")
        settle(model)
        model.setTrimStart(4)
        settle(model)
        suite.expect(RecorderComposition.builds == 2 && abs(model.player.shown - 4) < 0.01,
                     "a handle dragged back out widens the player's recording once")
        model.commitTrim()
        settle(model)
        suite.expect(model.player.currentItem?.asset.ranges == [4...60], "the wider recording is trimmed on release")
        model.undo()
        settle(model)
        suite.expect(model.document.trimStart == 18, "undo takes back a whole drag")
        model.undo()
        settle(model)
        suite.expect(model.document == before && model.undoStack.isEmpty
                     && model.player.currentItem?.asset.ranges == [0...60], "a second undo takes back the first drag")

        model.setTrimEnd(30)
        model.undo()
        settle(model)
        suite.expect(model.document == before && model.redoStack.count == 1,
                     "undo in the middle of a drag takes the drag back")

        model.play()
        model.setTrimEnd(40)
        suite.expect(!model.player.isRunning && model.isPlaying, "a held handle stills the picture")
        model.commitTrim()
        settle(model)
        suite.expect(model.player.isRunning, "a playing recording goes on after the release")
        model.pause()
        model.setTrimEnd(70)
        settle(model)
        model.setTrimEnd(80)
        settle(model)
        model.commitTrim()
        settle(model)
        suite.expect(abs(model.player.shown - 59.95) < 0.01, "a handle resting at the edge keeps its frame")

        let cut = opened(cuts: [.init(start: 20, end: 30)])
        cut.setTrimStart(25)
        settle(cut)
        suite.expect(abs(cut.player.shown - 30) < 0.01, "a handle inside a cut shows the first kept frame")
        cut.setTrimEnd(24)
        settle(cut)
        cut.setTrimEnd(23)
        settle(cut)
        suite.expect(RecorderComposition.builds == 0, "a held trim that keeps nothing does not build over and over")
        cut.commitTrim()
        settle(cut)
        suite.expect(cut.outputDuration == 50 && cut.player.currentItem?.asset.ranges == [0...20, 30...60],
                     "a trim that keeps nothing leaves the player's recording and its length")
        cut.setTrimEnd(40)
        cut.commitTrim()
        settle(cut)
        suite.expect(cut.player.currentItem?.asset.ranges == [30...40], "the next drag recovers from it")
        overlaps(suite)
        preview(suite)
        RecorderTrimSequenceTests.run(suite)
    }

    /// Everything that can happen before an earlier build has reached the player.
    private static func overlaps(_ suite: TestSuite) {
        func trimmed() -> Model {
            let model = opened()
            model.setTrimStart(30)
            model.commitTrim()
            settle(model)
            return model
        }
        let released = trimmed()
        released.setTrimStart(10)
        released.commitTrim()
        settle(released)
        suite.expect(released.player.currentItem?.asset.ranges == [10...60] && released.undoStack.count == 2,
                     "a release while the wider recording is being built still trims it")

        let returned = trimmed()
        returned.setTrimStart(10)
        returned.setTrimStart(30)
        returned.commitTrim()
        settle(returned)
        returned.player.seek(to: CMTime(seconds: 3, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        returned.togglePlay()
        suite.expect(returned.player.currentItem?.asset.ranges == [30...60] && returned.undoStack.count == 1
                     && returned.player.isRunning, "a drag that ends where it began adds no undo step and ends the hold")

        let twice = opened()
        twice.setTrimStart(10)
        twice.commitTrim()
        twice.setTrimEnd(50)
        suite.expect(abs(twice.player.shown - 49.95) < 0.01, "a second drag shows its frames before the first one landed")
        twice.commitTrim()
        settle(twice)
        suite.expect(twice.player.currentItem?.asset.ranges == [10...50] && twice.undoStack.count == 2,
                     "two drags at once leave both trims and two undo steps")

        let lost = opened()
        lost.play()
        lost.setTrimStart(10)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        suite.expect(RecorderComposition.builds == 0 && !lost.player.isRunning,
                     "a handle held still stays held while the button is down")
        NSEvent.pressedMouseButtons = 0
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        settle(lost)
        NSEvent.pressedMouseButtons = 1
        suite.expect(lost.player.currentItem?.asset.ranges == [10...60] && lost.undoStack.count == 1
                     && lost.player.isRunning, "a release that was never reported still ends the hold")
        lost.commitTrim()
        settle(lost)
        suite.expect(RecorderComposition.builds == 1 && lost.undoStack.count == 1, "a late release changes nothing")

        let edited = opened()
        let before = edited.document
        edited.setTrimStart(10)
        let held = edited.document
        edited.document.exportSpeed = 2
        edited.setTrimStart(20)
        edited.commitTrim()
        settle(edited)
        suite.expect(edited.document.exportSpeed == 2 && edited.undoStack.prefix(2) == [before, held]
                     && edited.undoStack.count == 3 && edited.player.currentItem?.asset.ranges == [20...60],
                     "another edit during a drag keeps its own place in the undo order")
    }

    /// The picture drawn while a handle is held is planned for the item the player has.
    private static func preview(_ suite: TestSuite) {
        let model = opened()
        model.sourceSize = CGSize(width: 100, height: 100)
        model.setTrimStart(30)
        model.commitTrim()
        settle(model)
        model.setTrimStart(10)
        settle(model)
        RecorderComposer.planned = []
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        suite.expect(RecorderComposer.planned.last?.keptRanges(duration: 60) == [0...60]
                     && model.player.currentItem?.asset.ranges == [0...60], "a held handle's picture fits the player's item")
        model.commitTrim()
        settle(model)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        suite.expect(RecorderComposer.planned.last?.keptRanges(duration: 60) == [10...60],
                     "after the release the picture is planned for the trimmed recording")
    }
}
