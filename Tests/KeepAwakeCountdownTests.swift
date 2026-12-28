// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// The production countdown of a timed session, in and out of sight.
enum KeepAwakeCountdownTests {
    static func run(_ suite: TestSuite) {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        func redraws(isShown: Bool) -> Int {
            var entries = KeepAwakeCountdown<EmptyView>.schedule(isShown: isShown, from: start)
                .entries(from: start, mode: .normal).makeIterator()
            var count = 0
            while let next = entries.next(), next <= start.addingTimeInterval(600) { count += 1 }
            return count
        }
        suite.expect(redraws(isShown: true) == 601, "a countdown in sight moves every second")
        suite.expect(redraws(isShown: false) <= 1,
                     "a countdown behind a closed panel does not redraw, found \(redraws(isShown: false)) in ten minutes")

        var minute = 9
        var drawn: [Int] = []
        func countdown(_ isShown: Bool) -> some View {
            KeepAwakeCountdown(isShown: isShown) {
                let _ = drawn.append(minute)
                Text("\(minute)")
            }
        }
        let host = NSHostingView(rootView: countdown(false))
        host.frame = NSRect(x: 0, y: 0, width: 100, height: 20)
        host.layoutSubtreeIfNeeded()
        minute = 5
        host.rootView = countdown(true)
        host.layoutSubtreeIfNeeded()
        suite.expect(drawn.last == 5, "opening the panel shows the time left at once")

        for page in ["MenuPanel/MenuPanelView", "Settings/EnergySettings"] {
            let source = (try? String(contentsOfFile: "Sources/Vorssaint/UI/\(page).swift", encoding: .utf8)) ?? ""
            suite.expect(source.contains("KeepAwakeCountdown(isShown:") && !source.contains("by: 1)"),
                         "\(page) counts down only while it can be seen")
        }
    }
}
