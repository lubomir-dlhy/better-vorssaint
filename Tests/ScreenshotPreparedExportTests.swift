// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Combine

/// The editor's own Copy and Save, counting the pictures rendered while the
/// person waits.
enum ScreenshotPreparedExportTests {
    final class Model: ObservableObject {
        @Published var inputs: ScreenshotExportInputs
        var rendersOnClick = 0
        var exported = 0

        init(_ inputs: ScreenshotExportInputs) { self.inputs = inputs }

        func exportInputs() -> ScreenshotExportInputs { inputs }
        func exportImage() -> ScreenshotRenderer.Export? {
            rendersOnClick += 1
            return inputs.render()
        }
        func markExported() { exported += 1 }
    }

    final class Window {
        var closes = 0
        func close() { closes += 1 }
    }

    class State {
        let model: Model
        let sourceFormat: MediaImageFormat
        let strings = ScreenshotFeatureStrings.enUS
        var window: Window? = Window()
        var prepared: ScreenshotPreparedExport?
        var modelChanges: AnyCancellable?
        static var copied: (export: ScreenshotRenderer.Export, png: Data?)?

        init(_ inputs: ScreenshotExportInputs, format: MediaImageFormat = .png) {
            model = Model(inputs)
            sourceFormat = format
        }
        static func copyImage(_ export: ScreenshotRenderer.Export, fileNamePrefix: String,
                              savedFile: URL? = nil, png: Data? = nil) -> Bool {
            copied = (export, png)
            return true
        }
    }

    enum NSSound { static func beep() {} }
    enum QuickToolHUD { static func show(icon: String, message: String) {} }
    enum ScreenshotService {
        static var folder = FileManager.default.temporaryDirectory
        static func saveDestination(strings: ScreenshotFeatureStrings,
                                    fileExtension: String) -> (url: URL, consumedNumber: Int?) {
            (folder.appendingPathComponent("saved.\(fileExtension)"), nil)
        }
        static func rewindNumberSequence(toReuse: Int) {}
        /// What a drag or the share sheet was handed, encoded here only if it did not come ready.
        static var sent: ScreenshotImageFile?
        static var encodes = 0
        static func temporaryExportFile(image: CGImage, scale: CGFloat, strings: ScreenshotFeatureStrings,
                                        preferredFormat: MediaImageFormat = .png,
                                        encoded: ScreenshotImageFile? = nil) -> URL? {
            if encoded == nil { encodes += 1 }
            sent = encoded ?? ScreenshotImageFile.encode(.init(image: image, scale: scale), preferredFormat: preferredFormat)
            return sent.map { folder.appendingPathComponent("sent.\($0.format.fileExtension)") }
        }
        static func dragItemProvider(image: CGImage, scale: CGFloat, strings: ScreenshotFeatureStrings,
                                     preferredFormat: MediaImageFormat = .png,
                                     encoded: ScreenshotImageFile? = nil) -> NSItemProvider? {
            temporaryExportFile(image: image, scale: scale, strings: strings, preferredFormat: preferredFormat,
                                encoded: encoded).map { NSItemProvider(object: $0 as NSURL) }
        }
    }

    private static func image(_ width: Int, _ height: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    private static func inputs(_ image: CGImage, _ annotations: [ScreenshotSupport.Annotation]) -> ScreenshotExportInputs {
        ScreenshotExportInputs(
            baseImage: image, annotations: annotations,
            mosaics: [2: ScreenshotRenderer.pixelatedImage(from: image, level: 2)!],
            softBlurs: [2: ScreenshotRenderer.softBlurredImage(from: image, level: 2)!],
            textRuns: [CGRect(x: 20, y: 60, width: 50, height: 12)], scale: 2, annotationShadowsEnabled: true,
            watermark: .init(), watermarkImage: nil, style: .init(kind: .none), fill: .none,
            downscaleTo1x: false, spotlightDimStrength: 0.5)
    }

    private static func png(_ inputs: ScreenshotExportInputs) -> Data? {
        inputs.render().flatMap { ScreenshotRenderer.pngData(from: $0.image, scale: $0.scale) }
    }

    private static func waitUntilPrepared(_ editor: Editor) {
        let end = Date().addingTimeInterval(5)
        while editor.prepared == nil, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    }

    static func run(_ suite: TestSuite) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("prepared-export-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        ScreenshotService.folder = folder
        defer { try? FileManager.default.removeItem(at: folder) }
        let picture = image(200, 120), other = image(210, 120)
        let marks: [ScreenshotSupport.Annotation] = [
            .init(tool: .rect, rect: CGRect(x: 10, y: 10, width: 60, height: 40)),
            .init(tool: .arrow, points: [CGPoint(x: 20, y: 20), CGPoint(x: 90, y: 70)]),
            .init(tool: .pixelate, rect: CGRect(x: 80, y: 10, width: 60, height: 40), blurLevel: 2),
            .init(tool: .pixelate, rect: CGRect(x: 80, y: 60, width: 60, height: 40), blurLevel: 2, blurStyle: .blur),
            .init(tool: .pixelate, rect: CGRect(x: 10, y: 55, width: 60, height: 30), blurLevel: 2, blurStyle: .erase),
            .init(tool: .pixelate, rect: CGRect(x: 10, y: 50, width: 60, height: 60), blurLevel: 2, blurTextOnly: true),
            .init(tool: .text, rect: CGRect(x: 100, y: 80, width: 80, height: 30), text: "Text"),
            .init(tool: .spotlight, rect: CGRect(x: 5, y: 5, width: 150, height: 100)),
        ]
        let base = inputs(picture, marks), expected = png(base)

        // Saved bytes must always be the ones the click itself would make.
        func saved(_ editor: Editor) -> Data? {
            editor.save()
            return try? Data(contentsOf: folder.appendingPathComponent("saved.png"))
        }

        let editor = Editor(inputs(picture, []))
        editor.prepareExports()
        editor.model.inputs.annotations = [marks[0]]
        editor.model.inputs = base
        suite.expect(editor.prepared == nil, "nothing is prepared while the capture is being edited")
        waitUntilPrepared(editor)
        editor.copyToClipboard()
        suite.expect(editor.model.rendersOnClick == 0, "Copy finds the picture ready once the edits rest")
        suite.expect(expected != nil && Editor.copied?.png == expected
                     && Editor.copied.map { ScreenshotRenderer.pngData(from: $0.export.image, scale: $0.export.scale) } == expected,
                     "Copy publishes the picture and the bytes it would have made itself")
        suite.expect(saved(editor) == expected && editor.model.rendersOnClick == 0
                     && editor.model.exported == 2 && editor.window?.closes == 2,
                     "Save writes the prepared bytes")
        for (name, send) in [("a drag", { editor.dragItem() != nil }), ("the share sheet", { editor.shareFile() != nil })] {
            ScreenshotService.sent = nil
            suite.expect(send() && ScreenshotService.sent?.data == expected && ScreenshotService.encodes == 0
                         && editor.model.rendersOnClick == 0, "\(name) takes the prepared picture and its bytes")
        }
        let ready = editor.prepared
        editor.model.objectWillChange.send()
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        suite.expect(ready != nil && editor.prepared === ready,
                     "a change that leaves the picture alone, like a selection, does not make it again")
        let sends: [() -> Bool] = [{ editor.dragItem() != nil }, { editor.shareFile() != nil }]
        for (index, send) in sends.enumerated() {
            editor.model.inputs.annotations.removeLast()
            suite.expect(send() && ScreenshotService.sent?.data == png(editor.model.inputs)
                         && editor.model.rendersOnClick == index + 1, "a drag or share right after an edit carries that edit")
        }
        editor.model.rendersOnClick = 0
        editor.model.inputs.annotations.removeLast()
        suite.expect(saved(editor) == png(editor.model.inputs)
                     && editor.model.rendersOnClick == 1, "Save right after an edit renders that edit")
        editor.model.inputs.annotations.append(.init(tool: .image, imageAsset: .init(image: other)))
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        suite.expect(editor.prepared == nil, "a picture that cannot be prepared lets go of the last one")

        // One change per input. A new input needs one here too.
        let solid = ScreenshotSupport.BackdropStyle(kind: .solid, colors: [[1, 0, 0]])
        let changes: [String: (inout ScreenshotExportInputs) -> Void] = [
            "baseImage": { $0.baseImage = other },
            "annotations": { $0.annotations.append(.init(tool: .pixelate, rect: CGRect(x: 0, y: 0, width: 40, height: 40),
                                                         blurLevel: 2, blurStyle: .erase)) },
            "mosaics": { $0.mosaics = [2: ScreenshotRenderer.pixelatedImage(from: other, level: 2)!] },
            "softBlurs": { $0.softBlurs = [2: ScreenshotRenderer.softBlurredImage(from: other, level: 2)!] },
            "textRuns": { $0.textRuns = [CGRect(x: 12, y: 90, width: 50, height: 12)] },
            "scale": { $0.scale = 1 },
            "annotationShadowsEnabled": { $0.annotationShadowsEnabled = false },
            "watermark": { $0.watermark = .init(kind: .text, text: "Mark") },
            "watermarkImage": { $0.watermarkImage = other },
            "style": { $0.style = solid },
            "fill": { $0.fill = .colors([(red: 1, green: 0, blue: 0)]) },
            "downscaleTo1x": { $0.downscaleTo1x = true },
            "spotlightDimStrength": { $0.spotlightDimStrength = 0.9 },
        ]
        let fields = Mirror(reflecting: base).children.compactMap(\.label)
        suite.expect(Set(fields) == Set(changes.keys) && fields.count == changes.count,
                     "every input of the picture is checked here, unlike \(Set(fields).symmetricDifference(changes.keys))")
        for (name, change) in changes.sorted(by: { $0.key < $1.key }) {
            let stale = Editor(base)
            // No notification reaches this editor: the comparison stands alone.
            stale.prepared = ScreenshotPreparedExport(base, format: .png)
            stale.prepared?.start()
            change(&stale.model.inputs)
            suite.expect(saved(stale) == png(stale.model.inputs) && stale.model.rendersOnClick == 1,
                         "a changed \(name) never leaves with the picture prepared before it")
        }

        let early = Editor(base)
        early.prepared = ScreenshotPreparedExport(base, format: .png)
        early.copyToClipboard()
        suite.expect(early.model.rendersOnClick == 0 && Editor.copied?.png == expected,
                     "a click before the preparation began still gets it")

        let photo = Editor(inputs(picture, [marks[0]]), format: .jpeg)
        photo.prepared = ScreenshotPreparedExport(photo.model.inputs, format: .jpeg)
        photo.copyToClipboard()
        suite.expect(photo.model.rendersOnClick == 0 && Editor.copied?.png == nil,
                     "a photo's JPEG never stands in for the clipboard's PNG")

        var pasted = base
        pasted.annotations.append(.init(tool: .image, rect: CGRect(x: 0, y: 0, width: 50, height: 50),
                                        imageAsset: .init(image: other)))
        suite.expect(ScreenshotPreparedExport.accepts(base) && !ScreenshotPreparedExport.accepts(pasted)
                     && !ScreenshotPreparedExport.accepts(inputs(image(8064, 6048), [])),
                     "pasted images and very large photos are left to the click")
    }
}
