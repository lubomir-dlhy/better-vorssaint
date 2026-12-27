// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Metal
import SwiftUI

/// Real rolling digits in a window that is never ordered onscreen.
enum NotchRollingDigitsTests {
    private final class Model: ObservableObject {
        @Published var value = 0
    }

    private struct Host: View {
        @ObservedObject var model: Model

        var body: some View {
            Text("\(model.value)%")
                .font(.system(size: 22, weight: .medium))
                .monospacedDigit()
                .rollingDigits()
                .animation(.easeOut(duration: 0.14), value: model.value)
                .frame(width: 160, height: 60)
        }
    }

    static func run(_ suite: TestSuite) {
        MainActor.assumeIsolated { check(suite) }
    }

    @MainActor private static func check(_ suite: TestSuite) {
        // Without a GPU a drawing group falls back to CoreGraphics.
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        _ = NSApplication.shared
        let model = Model()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 160, height: 60),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host(model: model))
        defer {
            window.contentView = nil
            window.close()
        }
        func roll() {
            model.value = (model.value + 11) % 100
            let end = Date(timeIntervalSinceNow: 0.18)
            while Date() < end {
                autoreleasepool {
                    window.contentView?.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.008))
                }
            }
        }

        for _ in 0..<10 { roll() }
        // The median, so memory other tests let go of meanwhile does not count.
        let growth = (0..<21).map { _ in
            let before = Int(mstats().bytes_used)
            roll()
            return Int(mstats().bytes_used) - before
        }.sorted()
        suite.expect(growth[10] < 1_000_000, "a digit roll leaves no memory behind (\(growth[10]) bytes a roll)")
    }
}
