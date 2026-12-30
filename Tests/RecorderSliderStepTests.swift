// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Combine
import Foundation

/// Drags the editor's style sliders through its real model code and compares
/// the document with one edited step by step.
enum RecorderSliderStepTests {
    final class Player { var isMuted = false }
    class State: ObservableObject {
        let player = Player()
        let duration = 60.0
        let trim = RecorderSupport.Trim(start: 0, end: 60)
        var suppressUndo = false
        var undoStack: [RecorderEditDocument] = []
        var redoStack: [RecorderEditDocument] = []
        var selectedZoomID: UUID?
        var selectedBlurID: UUID?
        var saves = 0
        var previews = 0
        func persist() { saves += 1 }
        func rebuildPreview() { previews += 1 }
        func rebuildComposition() {}
        func applyAudioMix() {}
        func commitTrim() {}
        func seek(to seconds: Double) {}
        func endPickingBlurArea() {}
        func zoom(_ id: UUID) -> RecorderTimeline.ZoomSegment? { nil }
    }

    private static func padding(_ value: Double) -> (inout RecorderEditDocument) -> Void {
        { document in
            var style = document.resolvedBackdrop
            style.padding = value
            document.setBackdrop(style)
        }
    }

    private static let before = RecorderEditDocument().applying(.studio)
    private static func studio() -> Model { Model(before) }
    /// An encoded backdrop's keys come in any order, so the same look can be two strings.
    private static func same(_ first: RecorderEditDocument, _ second: RecorderEditDocument) -> Bool {
        var other = second
        other.backdrop = first.backdrop
        return first == other && first.resolvedBackdrop == second.resolvedBackdrop
    }
    private static func amount(_ model: Model) -> Double { model.document.resolvedBackdrop.padding }

    static func run(_ suite: TestSuite) {
        let model = studio()
        var expected = before
        var notices = 0
        var steps = 0
        let watches = [model.objectWillChange.sink { notices += 1 },
                       model.sliderSteps.objectWillChange.sink { steps += 1 }]
        defer { watches.forEach { $0.cancel() } }

        model.setSliding(true)
        var follows = true
        for step in 1...100 {
            model.slide(padding(Double(step) / 200))
            padding(Double(step) / 200)(&expected)
            follows = follows && same(model.document, expected)
        }
        suite.expect(follows, "the document has every step of a dragged slider at once")
        suite.expect(notices == 1 && steps == 99, "a dragged slider redraws the editor once and itself every step")
        suite.expect(model.previews == 100, "every step restarts the wait for the preview")
        model.setSliding(false)
        suite.expect(same(model.document, expected) && model.previews == 100 && model.saves == 100 && notices == 2,
                     "letting go redraws the editor; every step was already saved")
        suite.expect(model.undoStack == [before], "a slider drag is one undo step")
        model.setSliding(false)
        suite.expect(model.saves == 100 && notices == 2, "letting go twice changes nothing")
        model.undo()
        suite.expect(model.document == before, "undo takes back the whole drag")
        model.redo()
        suite.expect(same(model.document, expected), "redo brings the whole drag back")

        let undone = studio()
        undone.setSliding(true)
        for value in [0.1, 0.2] { undone.slide(padding(value)) }
        undone.undo()
        suite.expect(undone.document == before && undone.redoStack.map(\.resolvedBackdrop.padding) == [0.2],
                     "undo in the middle of a drag takes back what was dragged so far")
        for value in [0.3, 0.4] { undone.slide(padding(value)) }
        undone.setSliding(false)
        suite.expect(amount(undone) == 0.4 && undone.undoStack == [before] && undone.redoStack.isEmpty,
                     "the rest of that drag is one undo step of its own")

        let keys = studio()
        for value in [0.1, 0.2, 0.3] { keys.slide(padding(value)) }
        suite.expect(amount(keys) == 0.3 && keys.undoStack.count == 3 && keys.saves == 3,
                     "a slider moved without a drag edits and saves the document each time")
        keys.setSliding(true)
        keys.slide(padding(0.4))
        keys.setSliding(false)
        keys.slide(padding(0.5))
        suite.expect(amount(keys) == 0.5 && keys.undoStack.count == 5 && keys.saves == 5,
                     "a double click's reset after a drag is an edit of its own")

        // The release never comes: the slider went away while it was held.
        let lost = studio()
        var caughtUp = 0
        let watch = lost.objectWillChange.sink { caughtUp += 1 }
        defer { watch.cancel() }
        lost.setSliding(true)
        for value in [0.1, 0.2] { lost.slide(padding(value)) }
        suite.expect(caughtUp == 1 && lost.saves == 2, "a held slider's steps are saved before its release")
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        suite.expect(caughtUp == 2, "the editor catches up when a held slider rests, without a release")
        lost.setSliding(false)
        lost.setSliding(false)
        lost.slide(padding(0.3))
        suite.expect(caughtUp == 4 && lost.saves == 3 && lost.undoStack.count == 2,
                     "once the drag is ended for it, the next step is an edit of its own")

        let resting = studio()
        resting.setSliding(true)
        resting.slide { _ in }
        for value in [0.7, 0.8] { resting.slide(padding(value)) }
        resting.setSliding(false)
        suite.expect(amount(resting) == 0.8 && resting.undoStack == [before],
                     "a drag whose first step changes nothing is still one undo step")

        let preset = studio()
        preset.setSliding(true)
        for value in [0.1, 0.2] { preset.slide(padding(value)) }
        let dragged = preset.document
        preset.document = preset.document.applying(.raw)
        preset.setSliding(false)
        suite.expect(preset.document == dragged.applying(.raw) && preset.undoStack == [before, dragged],
                     "a look applied during a drag wins, with its own undo step")

        let cut = studio()
        cut.setSliding(true)
        for value in [0.1, 0.2] { cut.slide(padding(value)) }
        cut.document.cuts = [.init(start: 1, end: 2)]
        let edited = cut.document
        for value in [0.3, 0.4] { cut.slide(padding(value)) }
        cut.setSliding(false)
        suite.expect(amount(cut) == 0.4 && cut.document.cuts.count == 1 && cut.undoStack.count == 3
                     && cut.undoStack.last == edited, "steps after another edit do not join its undo step")
    }
}
