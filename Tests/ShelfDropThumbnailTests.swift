// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// The shelf's own drop reading, against a decoder that records which photos
/// were decoded before the drop returned.
enum ShelfDropThumbnailTests {
    enum ImageThumbnailer {
        static var inline: [URL] = []
        static func thumbnail(for url: URL, pointSize: CGFloat) -> NSImage? {
            inline.append(url)
            return NSImage()
        }
        static func thumbnail(for image: NSImage) -> NSImage? { image }
    }

    class State {
        var patched: [URL] = []
    }

    static func run(_ suite: TestSuite) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("shelf-drop-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = ["a.jpg", "b.heic", "c.txt", "d.png", "e.mov", "f.dng"].map { directory.appendingPathComponent($0) }
        for file in files { try? Data([1]).write(to: file) }

        func drop(_ objects: [NSPasteboardWriting]) -> (inline: [URL], service: Service, items: [Service.Item]) {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.clearContents()
            board.writeObjects(objects)
            ImageThumbnailer.inline = []
            let service = Service()
            let items = service.items(from: board)
            service.startContentThumbnails(for: items)
            return (ImageThumbnailer.inline, service, items)
        }
        func names(_ urls: [URL]) -> [String] { urls.map(\.lastPathComponent) }

        let single = drop([files[0] as NSURL])
        suite.expect(names(single.inline) == ["a.jpg"] && single.service.patched.isEmpty,
                     "a single dropped photo shows its thumbnail at once")
        suite.expect(single.items.map(\.hasContentThumbnail) == [true], "the single photo's tile holds its thumbnail")

        let many = drop(files.map { $0 as NSURL })
        suite.expect(many.inline.isEmpty,
                     "a drop of several photos decodes none while it is dropped, found \(many.inline.count)")
        suite.expect(names(many.service.patched) == ["a.jpg", "b.heic", "d.png", "e.mov", "f.dng"],
                     "every photo and video of the drop gets its thumbnail afterwards, found \(names(many.service.patched))")
        suite.expect(many.items.map(\.title) == files.map(\.lastPathComponent)
                     && many.items.map(\.isImage) == [true, true, false, true, false, true],
                     "the drop keeps its files, their order and their kinds")

        let mixed = drop([files[0] as NSURL, "note" as NSString])
        suite.expect(mixed.inline.isEmpty && names(mixed.service.patched) == ["a.jpg"]
                     && mixed.items.map(\.title) == ["a.jpg", "note"],
                     "a photo dropped with a note decodes afterwards too")

        let legacy = NSPasteboard.withUniqueName()
        defer { legacy.releaseGlobally() }
        let type = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        legacy.declareTypes([type], owner: nil)
        legacy.setPropertyList([files[0].path, files[3].path], forType: type)
        ImageThumbnailer.inline = []
        let service = Service()
        suite.expect(service.items(from: legacy).map(\.title) == ["a.jpg", "d.png"] && ImageThumbnailer.inline.isEmpty,
                     "a list of file names on one pasteboard item decodes afterwards as well")
    }
}
