// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// The editor footer lays its controls out exactly as the two rows it
/// replaced, and measures them less often while a drag redraws the editor.
enum ScreenshotEditorFooterTests {
    private final class Model: ObservableObject {
        @Published var width: CGFloat = 900
        @Published var bar = CGSize(width: 480, height: 40)
        @Published var info = CGSize(width: 150, height: 28)
        @Published var step = 0
    }

    private final class Log {
        var height: CGFloat = 0
        var measured = 0
    }

    private struct Control: NSViewRepresentable {
        let name: String
        let step: Int
        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            view.identifier = .init(name)
            return view
        }
        func updateNSView(_ view: NSView, context: Context) {}
    }

    private struct Counted: Layout {
        let ideal: CGSize
        let shrinks: Bool
        let log: Log
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            log.measured += 1
            // Shrinks in steps, as a label does, and further each time it is asked.
            if shrinks, let width = proposal.width, width < ideal.width {
                return CGSize(width: ((width - 1) / 30).rounded(.down) * 30, height: ideal.height)
            }
            return ideal
        }
        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            let size = sizeThatFits(proposal: proposal, subviews: subviews, cache: &cache)
            subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(size))
        }
    }

    private struct Footer: View {
        @ObservedObject var model: Model
        let log: Log
        let old: Bool

        private func item(_ name: String, _ size: CGSize) -> some View {
            Counted(ideal: size, shrinks: name == "bar", log: log) {
                Control(name: name, step: model.step)
            }
        }

        private var info: some View { item("info", model.info) }
        private var bar: some View { item("bar", model.bar) }
        private var zoom: some View { item("zoom", CGSize(width: 97.5, height: 31)) }

        var body: some View {
            Group {
                if old {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 10) {
                            info
                            Spacer(minLength: 6)
                            bar
                            Spacer(minLength: 6)
                            zoom
                        }
                        VStack(spacing: 6) {
                            bar
                            HStack {
                                info
                                Spacer()
                                zoom
                            }
                        }
                    }
                } else {
                    ScreenshotEditorFooterLayout {
                        VStack(spacing: 0) { bar }
                        info
                        zoom
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { log.height = $0 }
            .frame(width: model.width)
            .frame(height: 200, alignment: .top)
        }
    }

    private static func settle(_ host: NSView) {
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date())
        }
    }

    /// Where the controls on screen are, to half a point.
    private static func frames(in host: NSView) -> [String] {
        func controls(_ view: NSView) -> [String] {
            let own = view.identifier.flatMap { ["info", "bar", "zoom"].contains($0.rawValue) ? $0.rawValue : nil }
            let frame = view.convert(view.bounds, to: host)
            let place = [frame.minX, frame.minY, frame.width, frame.height].map { ($0 * 2).rounded() / 2 }
            return (own.map { ["\($0) \(place)"] } ?? []) + view.subviews.flatMap(controls)
        }
        return controls(host).sorted()
    }

    static func run(_ suite: TestSuite) {
        let model = Model()
        let logs = [Log(), Log()]
        let hosts = [true, false].enumerated().map {
            let host = NSHostingView(rootView: Footer(model: model, log: logs[$0.offset], old: $0.element))
            host.frame = CGRect(x: 0, y: 0, width: 1400, height: 200)
            return host
        }
        // One row needs the three widths and 52 points between them.
        let bars = [CGSize(width: 480, height: 40), CGSize(width: 333.5, height: 24), CGSize(width: 640, height: 40)]
        var different: [String] = []
        var narrow = 0
        var wrapped = 0
        for bar in bars {
            for info in [CGSize(width: 150, height: 28), CGSize(width: 201.5, height: 45)] {
                let threshold = bar.width + info.width + 97.5 + 52
                for offset: CGFloat in [-400, -301.5, -120, -1, -0.5, 0, 0.5, 1, 90, 301] {
                    model.bar = bar
                    model.info = info
                    // Narrower than the two chips, which the window never is.
                    guard threshold + offset > info.width + 110 else { continue }
                    model.width = threshold + offset
                    hosts.forEach(settle)
                    let placed = hosts.map(frames)
                    if offset < 0 { narrow += 1 }
                    if logs[1].height > max(bar.height, info.height, 31) { wrapped += 1 }
                    if placed[0] != placed[1] || placed[0].count != 3 || logs[0].height != logs[1].height {
                        different.append("\(offset): \(placed) \(logs.map(\.height))")
                    }
                }
            }
        }
        suite.expect(different.isEmpty, "the editor footer places its controls as before: \(different.prefix(2))")
        suite.expect(narrow > 20 && wrapped == narrow, "a footer too narrow for one row wraps")

        for width: CGFloat in [1300, 500] {
            model.width = width
            hosts.forEach(settle)
            logs.forEach { $0.measured = 0 }
            for _ in 1...20 {
                model.step += 1
                hosts.forEach(settle)
            }
            suite.expect(logs[1].measured < logs[0].measured,
                         "a redraw at \(width) measures the controls less: \(logs[1].measured), before \(logs[0].measured)")
        }
    }
}
