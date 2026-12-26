// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// Lays out the production export chip inside a band like the editor's top
/// band, without a window or any input, and reads the size the chip settles at.
enum RecorderExportChipTests {
    enum Phase { case saving, compressing, uploading }
    class ExportState: ObservableObject {
        @Published var exportPhase = Phase.saving
        func cancelExport() {}
    }
    struct Strings {
        let exportingLabel = "Saving…"
        let cancelButton = "Cancel"
    }

    private struct Band: View {
        @ObservedObject var model: Model
        let report: (CGSize) -> Void

        var body: some View {
            HStack(spacing: 8) {
                Color.clear.frame(width: 60, height: 20)
                Spacer(minLength: 10)
                Chip(model: model).background(GeometryReader { proxy in
                    Color.clear
                        .onAppear { report(proxy.size) }
                        .onChange(of: proxy.size) { report(proxy.size) }
                })
                Color.clear.frame(width: 60, height: 20)
            }
        }
    }

    private static func chipSize(bandWidth: CGFloat) -> CGSize {
        var reported = CGSize.zero
        let host = NSHostingView(rootView: Band(model: Model(), report: { reported = $0 }))
        host.sizingOptions = []
        host.frame = CGRect(x: 0, y: 0, width: bandWidth, height: 60)
        host.layoutSubtreeIfNeeded()
        let deadline = Date().addingTimeInterval(2)
        while reported == .zero, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        return reported
    }

    private struct Editor: View {
        @ObservedObject var model: Model
        let redraw: () -> Void

        var body: some View {
            let _ = redraw()
            Band(model: model) { _ in }.background(Color.black)
        }
    }

    private static func editor(_ model: Model, bandWidth: CGFloat, redraw: @escaping () -> Void = {}) -> NSView {
        let host = NSHostingView(rootView: Editor(model: model, redraw: redraw))
        host.sizingOptions = []
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = CGRect(x: 0, y: 0, width: bandWidth, height: 60)
        return host
    }

    private static func image(_ view: NSView) -> Data? {
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.tiffRepresentation
    }

    private static func steps(bandWidth: CGFloat, expect: (Bool, String) -> Void) {
        let model = Model(), finished = Model()
        finished.exportProgress = 0.8
        let expected = image(editor(finished, bandWidth: bandWidth))
        var redraws = 0
        let host = editor(model, bandWidth: bandWidth) { redraws += 1 }
        expect(expected != nil && image(host) != expected, "the chip draws how far the export is")
        let before = redraws
        for step in 1...20 {
            model.exportProgress = Double(step) / 25
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        let deadline = Date().addingTimeInterval(3)
        while image(host) != expected, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        expect(image(host) == expected, "each export step moves the bar, in a wide band and in a narrow one")
        expect(redraws == before, "an export step redraws nothing else in the editor")
        model.exportPhase = .uploading
        while redraws == before, Date() < deadline.addingTimeInterval(3) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        expect(redraws > before, "a new export phase still redraws the editor")
    }

    static func run(expect: (Bool, String) -> Void) {
        let roomy = chipSize(bandWidth: 500)
        let squeezed = chipSize(bandWidth: 330)
        expect(roomy != .zero && squeezed != .zero, "the export chip reports its laid-out size")
        expect(squeezed.width < roomy.width && squeezed.width <= 176,
               "a narrow band shrinks the chip into the room the band leaves it")
        expect(squeezed.height == roomy.height,
               "the squeezed chip keeps one line of text: the progress bar gives way instead of the words wrapping")
        for bandWidth: CGFloat in [500, 330] { steps(bandWidth: bandWidth, expect: expect) }
    }
}
