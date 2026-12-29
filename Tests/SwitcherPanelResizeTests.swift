// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// The switcher's real resizing on a panel that is never ordered in.
enum SwitcherPanelResizeTests {
    final class Panel: NSPanel {
        /// AppKit's own animated resize, which returns only once it is over.
        var waits = 0
        override var isVisible: Bool { true }
        override func setFrame(_ frame: NSRect, display: Bool, animate: Bool) {
            if animate { waits += 1 }
            super.setFrame(frame, display: display, animate: animate)
        }
        override func orderFrontRegardless() {}
    }

    final class Host {
        let panel: Panel? = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: true)
        var usesIconRowLayout = false
        var hoverAnchor: NSPoint?
        var panelDestination: NSRect?
        var currentPanelSize = CGSize(width: 1000, height: 500)

        func ensurePanel() -> NSPanel { panel! }
        func centeredFrame(for size: CGSize) -> NSRect {
            NSRect(x: 700 - size.width / 2, y: 450 - size.height / 2, width: size.width, height: size.height)
        }
        var goal: NSRect { centeredFrame(for: currentPanelSize) }

        func resize(to size: CGSize, animated: Bool = true) {
            currentPanelSize = size
            resizePanel(animated: animated)
        }

        func settle() {
            let limit = ProcessInfo.processInfo.systemUptime + 10
            while panelDestination != nil, ProcessInfo.processInfo.systemUptime < limit {
                _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
            }
        }
    }

    static func run(_ suite: TestSuite) {
        _ = NSApplication.shared
        let wide = CGSize(width: 1000, height: 500), narrow = CGSize(width: 330, height: 280)
        let host = Host()
        host.showPanel()
        suite.expect(host.panel?.frame == host.goal, "the switcher opens at its full size at once")

        host.hoverAnchor = nil
        host.resize(to: narrow)
        suite.expect(host.hoverAnchor != nil, "cards moving under a still pointer do not take the selection")
        host.settle()
        suite.expect(host.panel?.frame == host.goal, "the panel arrives at the size of the search result")

        host.resize(to: wide)
        host.resize(to: narrow)
        host.settle()
        suite.expect(host.panel?.frame == host.goal, "undoing a letter at once brings the panel back")

        host.resize(to: wide)
        host.resize(to: CGSize(width: 600, height: 280))
        host.settle()
        suite.expect(host.panel?.frame == host.goal, "the last of several letters decides the size")

        host.resize(to: wide)
        host.currentPanelSize = narrow
        host.showPanel()
        let reopened = host.panel?.frame
        for _ in 0..<30 { _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02)) }
        suite.expect(reopened == host.goal && host.panel?.frame == host.goal,
                     "a resize left over from the last session does not move the next one")

        host.resize(to: wide, animated: false)
        suite.expect(host.panel?.frame == host.goal, "instant selection still resizes at once")

        suite.expect(host.panel?.waits == 0, "a typed letter does not wait for the panel to finish resizing")

        host.usesIconRowLayout = true
        host.hoverAnchor = nil
        host.resize(to: narrow)
        host.settle()
        suite.expect(host.hoverAnchor == nil, "the icon row, which stays put, keeps following the pointer")
    }
}
