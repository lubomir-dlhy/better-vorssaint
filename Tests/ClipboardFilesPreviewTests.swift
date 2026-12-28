// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// The production preview of an entry with several files, against thumbnails
/// that record which files were asked for.
enum ClipboardFilesPreviewTests {
    enum ClipboardImageStore {
        static var asked = Set<String>()
        static func isImageFile(atPath path: String) -> Bool {
            asked.insert(path)
            return true
        }
    }

    struct ClipboardThumbnailImage: View {
        enum Source { case file(path: String, maxPixelSize: CGFloat) }
        let source: Source
        var body: some View { Color.gray }
    }

    struct Sidebar: View {
        typealias ClipboardImageStore = ClipboardFilesPreviewTests.ClipboardImageStore
        typealias ClipboardThumbnailImage = ClipboardFilesPreviewTests.ClipboardThumbnailImage
        struct Strings { let fileCountFormat = "%d files" }
        let text = Strings()
        let entry: ClipboardHistoryEntry

        func previewContent(_ entry: ClipboardHistoryEntry) -> some View { multipleFilesPreview(entry) }
        var body: some View { contentScrollView(entry) }
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    static func run(_ suite: TestSuite) {
        func paths(_ count: Int) -> [String] { (0..<count).map { "/Pictures/IMG_\($0).jpg" } }
        func show(_ paths: [String]) -> (window: NSWindow, host: NSHostingView<Sidebar>, scroll: NSScrollView?) {
            ClipboardImageStore.asked = []
            let host = NSHostingView(rootView: Sidebar(entry: ClipboardHistoryEntry(text: "", kind: .files, filePaths: paths)))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 280, height: 420),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            settle(host)
            return (window, host, scrollView(in: host))
        }
        func settle(_ host: NSView) {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            host.layoutSubtreeIfNeeded()
        }

        let few = paths(4)
        _ = show(few)
        suite.expect(ClipboardImageStore.asked == Set(few), "a preview of a few files shows them all")

        let many = paths(600)
        let shown = show(many)
        suite.expect(ClipboardImageStore.asked.contains(many[0]) && ClipboardImageStore.asked.count <= 60,
                     "a preview of 600 files reads only the ones on screen, found \(ClipboardImageStore.asked.count)")

        guard let scroll = shown.scroll, let document = scroll.documentView else {
            suite.expect(false, "the files preview scrolls")
            return
        }
        var steps = 0
        while scroll.contentView.bounds.maxY < document.frame.height - 1, steps < 400 {
            let next = min(scroll.contentView.bounds.minY + 300, document.frame.height - scroll.contentView.bounds.height)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: next))
            scroll.reflectScrolledClipView(scroll.contentView)
            settle(shown.host)
            steps += 1
        }
        suite.expect(steps < 400 && ClipboardImageStore.asked == Set(many),
                     "scrolling to the end shows every file, found \(ClipboardImageStore.asked.count) after \(steps) steps of \(document.frame.height) pt")
    }
}
