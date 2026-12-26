// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// The image converter's own preview section, redrawn the way its sliders and
/// text fields redraw it, against a decoder that counts what it is asked for.
enum MediaImagePreviewTests {
    enum ImageThumbnailer {
        static var decodes: [URL] = []
        static var mainThreadDecodes = 0
        static let backingScale: CGFloat = 2

        static func thumbnail(for url: URL, pointSize: CGFloat) -> NSImage? {
            decodes.append(url)
            mainThreadDecodes += 1
            return image(url)
        }

        static func thumbnail(for url: URL, pointSize: CGFloat) async -> NSImage? {
            await MainActor.run { decodes.append(url) }
            return image(url)
        }

        private static func image(_ url: URL) -> NSImage? {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let image = NSImage(size: NSSize(width: 4, height: 3))
            image.accessibilityDescription = url.lastPathComponent
            return image
        }
    }

    enum PanelSurface {
        static func border(for scheme: ColorScheme) -> Color { .gray }
    }

    final class Fixture: ObservableObject {
        @Published var inputURL: URL?
        @Published var quality = 0.0
        var redraws = 0
        var shown: String?
    }

    /// The controls and measurements around the picture, which decide nothing
    /// about when it is decoded.
    protocol PreviewFixtures {
        var fixture: Fixture { get }
    }

    static func run(_ suite: TestSuite) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("media-preview-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("first.jpg")
        let second = directory.appendingPathComponent("second.jpg")
        for file in [first, second] { try? Data([1]).write(to: file) }

        let fixture = Fixture()
        fixture.inputURL = first
        let host = NSHostingView(rootView: Preview(fixture: fixture))
        host.frame = CGRect(x: 0, y: 0, width: 400, height: 120)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        func turn() {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
            host.layoutSubtreeIfNeeded()
        }
        func settle(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(2)
            while !condition(), Date() < deadline { turn() }
            return condition()
        }

        suite.expect(settle { fixture.shown == "first.jpg" }, "the image converter previews the chosen photo")
        let redraws = fixture.redraws
        let opened = ImageThumbnailer.decodes.count
        for step in 1...20 {
            fixture.quality = Double(step)
            turn()
        }
        suite.expect(fixture.redraws >= redraws + 20, "every option change redraws the preview")
        suite.expect(ImageThumbnailer.decodes.count == opened,
                     "redrawing never decodes the photo again, found \(ImageThumbnailer.decodes.count - opened)")
        suite.expect(ImageThumbnailer.mainThreadDecodes == 0, "the preview decodes off the main thread")

        fixture.inputURL = second
        fixture.shown = nil
        host.layoutSubtreeIfNeeded()
        suite.expect(fixture.shown != "first.jpg", "a new photo never shows the previous one")
        suite.expect(settle { fixture.shown == "second.jpg" }, "another photo replaces the preview")

        let before = ImageThumbnailer.decodes.count
        try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)],
                                               ofItemAtPath: second.path)
        fixture.quality += 1
        suite.expect(settle { ImageThumbnailer.decodes.count == before + 1 }, "a photo edited in place is read again")

        fixture.inputURL = nil
        fixture.shown = nil
        for _ in 0..<5 { turn() }
        suite.expect(fixture.shown == nil && ImageThumbnailer.decodes.count == before + 1,
                     "no photo leaves no preview and nothing to decode")
    }
}

extension MediaImagePreviewTests.PreviewFixtures {
    var colorScheme: ColorScheme { .dark }
    var imageText: (preview: String, outputName: String) { ("Preview", "Name") }
    var previewOutputName: String { "\(fixture.quality)" }
    var previewBackgroundColor: Color { .white }
    var previewAlignment: Alignment { .center }
    var previewWatermarkMargin: CGFloat { 0 }
    var previewWatermarkOverlay: EmptyView { EmptyView() }
    var currentWatermark: (usesLogo: Bool, opacity: Double) { (false, 1) }
    var imageWatermarkLogoPath: String { "" }
    var previewFrameSize: CGSize {
        fixture.redraws += 1
        return CGSize(width: 100, height: 75)
    }
    func previewImage(_ image: NSImage) -> Image {
        fixture.shown = image.accessibilityDescription
        return Image(nsImage: image)
    }
}
