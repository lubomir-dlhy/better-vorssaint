// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// Real panel resizes, on panels that are never ordered in.
enum PanelResizeTests {
    final class Launcher {
        final class Panel: NSPanel {
            var waits = 0
            override var isVisible: Bool { true }
            override func setFrame(_ frame: NSRect, display: Bool, animate: Bool) {
                if animate { waits += 1 }
                super.setFrame(frame, display: display, animate: animate)
            }
        }
        struct NSScreen { static let pointerVisibleFrame = CGRect(x: 0, y: 25, width: 1512, height: 920) }

        final class Content: NSView {
            var size = NSSize(width: 420, height: 380)
            override var fittingSize: NSSize { size }
        }
        let content = Content()
        let panel: Panel?
        var panelDestination: NSRect?

        init() {
            let made = Panel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
            panel = made
            let controller = NSViewController()
            controller.view = content
            made.contentViewController = controller
        }
    }

    static func settle(_ done: () -> Bool) {
        let limit = ProcessInfo.processInfo.systemUptime + 60
        repeat { _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02)) }
        while !done() && ProcessInfo.processInfo.systemUptime < limit
    }

    static func run(_ suite: TestSuite) {
        _ = NSApplication.shared
        launcher(suite)
        clipboard(suite)
    }

    private static func launcher(_ suite: TestSuite) {
        let host = Launcher()
        guard let panel = host.panel else { return }
        host.position(panel)
        let opened = panel.frame
        suite.expect(opened.size == host.content.size, "the launcher opens at its full size at once")

        host.content.size.height = 640
        host.refreshPanelLayout()
        settle { host.panelDestination != nil }
        host.content.size.height = 460
        host.refreshPanelLayout()
        settle { host.panelDestination == nil }
        suite.expect(panel.waits == 0, "the launcher takes keys while it resizes")
        suite.expect(panel.frame.height == 460 && panel.frame.maxY == opened.maxY && panel.frame.midX == opened.midX,
                     "a second resize on top of the first keeps the launcher's top edge and center")

        host.content.size.height = 640
        host.refreshPanelLayout()
        settle { host.panelDestination != nil }
        host.content.size.height = 380
        host.position(panel)
        for _ in 0..<30 { settle { true } }
        suite.expect(panel.frame == opened, "a resize left over from before closing does not move the reopened launcher")
    }

    private static func clipboard(_ suite: TestSuite) {
        let host = ClipboardFeatureTests.PanelPlacementHost()
        let panel = host.openingPanel
        let defaults = ClipboardFeatureTests.PanelPlacementHost.UserDefaults.standard
        defaults.removePersistentDomain(forName: ClipboardFeatureTests.PanelPlacementHost.UserDefaults.name)
        defer { defaults.removePersistentDomain(forName: ClipboardFeatureTests.PanelPlacementHost.UserDefaults.name) }
        host.quickLayout = .list
        host.position(panel)
        host.observePanelGeometry(panel)
        panel.shown = true
        let compact = panel.frame

        host.setQuickPreviewPresented(true)
        let saved = { defaults.object(forKey: DefaultsKey.clipboardHistoryWindowX) != nil }
        suite.expect(panel.waits == 0, "the clipboard list takes keys while its preview opens")
        settle { host.panelDestination == nil }
        suite.expect(panel.frame.width > compact.width && !saved() && !host.adjustingPanelFrame,
                     "opening the preview saves no place along the way")

        host.setQuickPreviewPresented(false)
        settle { true }
        host.setQuickPreviewPresented(true)
        settle { true }
        host.setQuickPreviewPresented(false)
        suite.expect(host.adjustingPanelFrame, "places on the way stay unsaved until the last resize lands")
        settle { host.panelDestination == nil }
        suite.expect(panel.frame == compact && !saved(), "toggling the preview quickly ends at the compact window")

        host.setQuickPreviewPresented(true)
        settle { true }
        host.quickPreviewPresented = false
        host.position(panel)
        let reopened = panel.frame
        for _ in 0..<30 { settle { true } }
        suite.expect(reopened == compact && panel.frame == compact && !host.adjustingPanelFrame,
                     "a resize left over from before closing does not move the reopened window")
        for token in [host.panelMoveObserver, host.panelResizeObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(token)
        }
    }
}
