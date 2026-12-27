// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// The System page's changing value, in a window that is never ordered onscreen.
enum NotchSystemValueTests {
    private final class Model: ObservableObject {
        @Published var value = 0
    }

    private struct Host: View {
        @ObservedObject var model: Model

        var body: some View {
            Text("\(model.value)%")
                .font(.system(size: 22, weight: .medium))
                .monospacedDigit()
                .contentTransition(NotchSystemValueTests.valueTransition)
                .animation(.smooth(duration: 0.25), value: model.value)
                .frame(width: 160, height: 60)
        }
    }

    static func run(_ suite: TestSuite) {
        MainActor.assumeIsolated { check(suite) }
    }

    @MainActor private static func check(_ suite: TestSuite) {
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
        func change() {
            model.value = (model.value + 11) % 100
            let end = Date(timeIntervalSinceNow: 0.3)
            while Date() < end {
                autoreleasepool {
                    window.contentView?.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.008))
                }
            }
        }

        for _ in 0..<10 { change() }
        // The median, so memory other tests let go of meanwhile does not count.
        let growth = (0..<21).map { _ in
            let before = Int(mstats().bytes_used)
            change()
            return Int(mstats().bytes_used) - before
        }.sorted()
        suite.expect(growth[10] < 1_000_000, "a changing System page value leaves no memory behind (\(growth[10]) bytes a change)")
    }
}
