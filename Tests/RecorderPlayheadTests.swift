// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// Hosts the editor's real timeline views around a counting parent, without a
/// window, and moves the playhead the way playback does.
enum RecorderPlayheadTests {
    class EditorState: ObservableObject {
        @Published var document = RecorderEditDocument()
        @Published var duration: Double = 100
        @Published var outputDuration: Double = 100
        @Published var thumbnails: [CGImage] = []
        @Published var cutSelection: ClosedRange<Double>?
        var pointerTrack = RecorderPointerTrack()
        var undoStack: [RecorderEditDocument] = []
        var redoStack: [RecorderEditDocument] = []
        var interactionSnapshot: RecorderEditDocument?
        var currentPosition: Double { 0 }
        var trim: RecorderSupport.Trim { document.trim(duration: duration) }
        var sourceTime: Double {
            RecorderTimeline.sourceTime(forOutput: currentPosition, trim: trim, cuts: [])
        }
        func persist() {}
        func rebuildPreview() {}
        func seek(to seconds: Double) {}
        func restoreCut(at time: Double) {}
        func setCutSelection(_ range: ClosedRange<Double>?) {}
        func setTrimStart(_ seconds: Double) {}
        func setTrimEnd(_ seconds: Double) {}
    }

    private final class Counter { var bodies = 0 }

    private struct Editor: View {
        @ObservedObject var model: RecorderEditorModel
        let counter: Counter

        var body: some View {
            let _ = counter.bodies += 1
            VStack(spacing: 0) {
                PlayheadTimeLabel(model: model, playhead: model.playhead).frame(height: 20)
                ClickRuler(model: model).frame(height: 12)
                Filmstrip(model: model).frame(height: 40)
            }
            .background(Color.black)
        }
    }

    private static let size = CGSize(width: 400, height: 72)

    private static func image(_ view: NSView) -> NSBitmapImageRep? {
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    /// The label's pixels, and where the white line is in the ruler and strip.
    private static func reading(_ view: NSView) -> (label: [Bool], ruler: Int?, strip: Int?) {
        guard let rep = image(view) else { return ([], nil, nil) }
        let scale = CGFloat(rep.pixelsWide) / size.width
        func white(_ x: Int, _ y: CGFloat) -> Bool {
            guard let color = rep.colorAt(x: Int((CGFloat(x) + 0.5) * scale), y: Int(y * scale))?
                .usingColorSpace(.deviceRGB) else { return false }
            return min(color.redComponent, color.greenComponent, color.blueComponent) > 0.9
        }
        let label = (0..<Int(size.width)).flatMap { x in
            stride(from: CGFloat(4), to: 17, by: 1).map { y in
                (rep.colorAt(x: Int((CGFloat(x) + 0.5) * scale), y: Int(y * scale))?.brightnessComponent ?? 0) > 0.4
            }
        }
        let columns = 0..<Int(size.width)
        return (label, columns.first { white($0, 22) }, columns.first { white($0, 38) })
    }

    private static func settle(_ done: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while !done() {
            guard Date() < deadline else { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        return true
    }

    static func run(_ suite: TestSuite) {
        let model = RecorderEditorModel()
        let counter = Counter()
        let host = NSHostingView(rootView: Editor(model: model, counter: counter))
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: .darkAqua)
        func lines(at x: Int) -> Bool {
            let now = reading(host)
            guard let ruler = now.ruler, let strip = now.strip else { return false }
            return abs(ruler - x) <= 2 && abs(strip - x) <= 2
        }

        model.tick(25)
        suite.expect(settle { lines(at: 100) }, "the ruler and the filmstrip draw the playhead at its time")
        let label = reading(host).label
        suite.expect(label.contains(true), "the transport shows the time")

        let bodies = counter.bodies
        for step in 1...30 {
            model.tick(25 + Double(step) * 25 / 30)
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        suite.expect(settle { lines(at: 200) }, "a playing recording moves the playhead in both places")
        suite.expect(reading(host).label != label, "a playing recording counts the time up")
        suite.expect(counter.bodies == bodies, "a playhead tick redraws nothing else in the editor")

        var next = model.document
        next.trimStart = 25
        next.trimEnd = 100
        model.document = next
        suite.expect(settle { lines(at: 300) },
                     "an edit that moves the recording under the playhead moves the line without a tick")

        var notices = 0
        let watch = model.objectWillChange.sink { notices += 1 }
        model.commitZoomEdit()
        suite.expect(notices == 0 && model.undoStack.isEmpty, "releasing without a drag changes nothing")
        model.interactionSnapshot = RecorderEditDocument()
        model.commitZoomEdit()
        suite.expect(notices == 1 && model.undoStack.count == 1,
                     "the end of a drag tells the undo button itself instead of waiting for a playhead tick")
        watch.cancel()
    }
}
