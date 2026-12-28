// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

typealias ScreenshotPreviewProductionRenderer = ScreenshotRenderer

/// The preview's production Copy and Save with a private pasteboard, defaults
/// domain and folder. The renderer counts encodes and the thread they ran on.
enum ScreenshotPreviewEncodeTests {
    static let domain = "com.vorssaint.tests.screenshot-preview-encode.\(UUID().uuidString)"
    static var copyDirectory: URL?

    enum UserDefaults {
        static let standard = Foundation.UserDefaults(suiteName: domain)!
    }

    enum NSPasteboard {
        static let general = AppKit.NSPasteboard(name: .init(domain))
    }

    enum NSSound {
        static var beeps = 0
        static func beep() { beeps += 1 }
    }

    enum QuickToolHUD {
        static var messages: [String] = []
        static func show(icon: String, message: String) { messages.append(message) }
    }

    enum ScreenshotRenderer {
        typealias Export = ScreenshotPreviewProductionRenderer.Export
        private static let lock = NSLock()
        private static var main = 0
        private static var background = 0
        static var fails = false
        static var delay: TimeInterval = 0
        static var encodes: (main: Int, background: Int) { lock.withLock { (main, background) } }

        static func reset() {
            lock.withLock { (main, background) = (0, 0) }
            fails = false
            delay = 0
        }

        static func pngData(from image: CGImage, scale: CGFloat) -> Data? {
            let onMain = Thread.isMainThread
            lock.withLock { if onMain { main += 1 } else { background += 1 } }
            if !onMain { Thread.sleep(forTimeInterval: delay) }
            return fails ? nil : ScreenshotPreviewProductionRenderer.pngData(from: image, scale: scale)
        }

        static func tiffData(from image: CGImage, scale: CGFloat) -> Data? {
            ScreenshotPreviewProductionRenderer.tiffData(from: image, scale: scale)
        }

        static func renderExport(baseImage: CGImage, annotations: [ScreenshotSupport.Annotation],
                                 blurSources: ScreenshotPreviewProductionRenderer.BlurSources, scale: CGFloat,
                                 annotationShadowsEnabled: Bool, watermark: ScreenshotSupport.WatermarkStyle,
                                 watermarkImage: CGImage?, style: ScreenshotSupport.BackdropStyle,
                                 fill: ScreenshotPreviewProductionRenderer.BackdropFill, downscaleTo1x: Bool) -> Export? {
            ScreenshotPreviewProductionRenderer.renderExport(
                baseImage: baseImage, annotations: annotations, blurSources: blurSources, scale: scale,
                annotationShadowsEnabled: annotationShadowsEnabled, watermark: watermark,
                watermarkImage: watermarkImage, style: style, fill: fill, downscaleTo1x: downscaleTo1x)
        }
    }

    enum ScreenshotPinController {
        static let shared = Pins()
        final class Pins {
            func pin(image: CGImage, scale: CGFloat) {}
            func remove(_ pin: NSWindow) {}
            func refreshEscapeMonitor() {}
            func closeAll() {}
        }
    }

    final class ScreenshotQuickPreviewController {
        enum Action { case edit, pin, copy, save, saveAndCopy, discard }
        let action: (Action) -> Set<Action>
        let shareFile: () -> URL?

        init(capture: ScreenshotSelectionController.Capture, strings: ScreenshotFeatureStrings,
             defaultAction: ScreenshotDefaultAction, completedActions: Set<Action>,
             dismissInterval: TimeInterval?, action: @escaping (Action) -> Set<Action>,
             share: @escaping (ScreenshotShareDuration,
                               @escaping @MainActor (ScreenshotShareRecord?) -> Void) -> Void,
             shareFile: @escaping () -> URL?, onClose: @escaping () -> Void) {
            self.action = action
            self.shareFile = shareFile
        }

        func show() {}
    }

    class State {
        let strings = ScreenshotFeatureStrings.enUS
        var preview: ScreenshotQuickPreviewController?
        func editFromPreview(_ capture: ScreenshotSelectionController.Capture, latestCapture: UUID?) {}
        func unshelve(_ capture: UUID?) {}
        func discardLatestCapture(_ capture: UUID?) {}
        func shareDirect(_ capture: ScreenshotSelectionController.Capture, duration: ScreenshotShareDuration,
                         completion: @escaping @MainActor (ScreenshotShareRecord?) -> Void) {}
        static var exported: (image: CGImage, encoded: ScreenshotImageFile?)?
        static func temporaryExportFile(image: CGImage, scale: CGFloat, strings: ScreenshotFeatureStrings,
                                        encoded: ScreenshotImageFile? = nil) -> URL? {
            exported = (image, encoded)
            return URL(fileURLWithPath: "/shared.png")
        }
    }

    enum ScreenshotService {
        static var dragged: ScreenshotImageFile?
        static func dragItemProvider(image: CGImage, scale: CGFloat, strings: ScreenshotFeatureStrings,
                                     encoded: ScreenshotImageFile? = nil) -> NSItemProvider? {
            dragged = encoded
            return NSItemProvider()
        }
    }

    class DragState {
        let capture: ScreenshotSelectionController.Capture
        let strings = ScreenshotFeatureStrings.enUS
        var pointerInside = false
        var dismissWork: DispatchWorkItem?
        init(_ capture: ScreenshotSelectionController.Capture) { self.capture = capture }
        func scheduleAutoDismiss() {}
    }

    static func run(_ suite: TestSuite) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(domain, isDirectory: true)
        let saves = folder.appendingPathComponent("Saves"), copies = folder.appendingPathComponent("Copies")
        defer {
            ScreenshotRenderer.reset()
            NSPasteboard.general.releaseGlobally()
            UserDefaults.standard.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: folder)
        }
        do {
            try FileManager.default.createDirectory(at: saves, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
        } catch {
            suite.expect(false, "the preview fixture can be written: \(error)")
            return
        }
        copyDirectory = copies
        let defaults = UserDefaults.standard, pasteboard = NSPasteboard.general
        defaults.set(saves.path, forKey: DefaultsKey.screenshotSaveFolder)
        defaults.set("shot-%#", forKey: DefaultsKey.screenshotFileNamePattern)
        defaults.set(1, forKey: DefaultsKey.screenshotFileNumberNext)

        func present(_ gray: CGFloat, completed: Set<ScreenshotQuickPreviewController.Action> = [])
            -> (service: Service, png: Data) {
            let capture = ScreenshotSelectionController.Capture(image: image(gray), scale: 2, anchorRect: .zero)
            let service = Service()
            service.presentPreview(capture, defaultAction: .none, initialSaved: nil, completedActions: completed,
                                   dismissInterval: nil, latestCapture: nil)
            let export = Service.flatten(capture,
                                         downscaleTo1x: defaults.bool(forKey: DefaultsKey.screenshotDownscale))!
            return (service, ScreenshotPreviewProductionRenderer.pngData(from: export.image, scale: export.scale)!)
        }
        func waitForEncode() {
            let deadline = Date().addingTimeInterval(5)
            while ScreenshotRenderer.encodes.background == 0, Date() < deadline { usleep(500) }
        }
        func saved(_ number: Int) -> Data? {
            try? Data(contentsOf: saves.appendingPathComponent("shot-\(number).png"))
        }

        // The second is clicked while its encode is still running.
        for (number, delay) in [(1, 0), (2, 0.05)] {
            ScreenshotRenderer.reset()
            ScreenshotRenderer.delay = delay
            let (service, png) = present(CGFloat(number) / 10)
            waitForEncode()
            suite.expect(service.preview?.action(.save) == [.save] && saved(number) == png,
                         "a preview's Save writes the capture under the next number before it reports success")
            suite.expect(service.preview?.action(.copy) == [.copy] && pasteboard.data(forType: .png) == png
                && pasteboard.string(forType: .fileURL).flatMap { URL(string: $0) }?.lastPathComponent
                    == "shot-\(number).png",
                         "a preview's Copy publishes the same bytes, with the saved file, before it returns")
            suite.expect(service.preview?.action(.saveAndCopy) == [.save, .copy]
                && pasteboard.data(forType: .png) == png,
                         "a preview's Save and copy delivers both halves")
            suite.expect(ScreenshotRenderer.encodes == (0, 1),
                         "one background encode serves every button of a preview")
            defaults.set(number + 1, forKey: DefaultsKey.screenshotFileNumberNext)
            try? FileManager.default.removeItem(at: saves.appendingPathComponent("shot-\(number + 1).png"))
        }

        ScreenshotRenderer.reset()
        let (sharing, sharedPNG) = present(0.4)
        waitForEncode()
        suite.expect(sharing.preview?.shareFile() != nil && State.exported?.encoded?.data == sharedPNG
            && State.exported?.encoded?.format == .png && ScreenshotRenderer.encodes == (0, 1),
                     "the share sheet gets the picture Copy and Save use without encoding it again")

        let raw = image(0.45)
        let rawPNG = ScreenshotPreviewProductionRenderer.pngData(from: raw, scale: 2)!
        for hovers in [true, false] {
            for downscale in [false, true] {
                ScreenshotRenderer.reset()
                ScreenshotService.dragged = nil
                defaults.set(downscale, forKey: DefaultsKey.screenshotDownscale)
                let drag = Drag(.init(image: raw, scale: 2, anchorRect: .zero))
                if hovers {
                    drag.hoverChanged(true)
                    waitForEncode()
                }
                suite.expect(drag.dragItem() != nil && ScreenshotService.dragged?.data == rawPNG
                    && ScreenshotRenderer.encodes == (hovers ? (0, 1) : (1, 0)),
                             "a drag carries the capture at full size, encoded once when the pointer arrives")
            }
        }
        defaults.set(false, forKey: DefaultsKey.screenshotDownscale)

        ScreenshotRenderer.reset()
        let pin = ScreenshotPinWindow(image: raw, scale: 2, controller: ScreenshotPinController.shared)
        usleep(20_000)
        suite.expect(ScreenshotRenderer.encodes == (0, 0), "a pin nobody touches is not encoded")
        let click = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                       windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        suite.expect(pin.contentView?.menu(for: click)?.items.isEmpty == false, "a pin still offers its menu")
        waitForEncode()
        for _ in 0..<2 { pin.copyImage() }
        suite.expect(pasteboard.data(forType: .png) == rawPNG && ScreenshotRenderer.encodes == (0, 1),
                     "opening a pin's menu encodes it once for every copy that follows")

        ScreenshotRenderer.reset()
        let (resized, large) = present(0.5)
        waitForEncode()
        defaults.set(true, forKey: DefaultsKey.screenshotDownscale)
        suite.expect(resized.preview?.shareFile() != nil && State.exported?.encoded == nil
            && State.exported?.image.width == 32,
                     "sharing after a downscale choice sends the smaller picture")
        suite.expect(resized.preview?.action(.copy) == [.copy]
            && pasteboard.data(forType: .png).flatMap(NSBitmapImageRep.init(data:))?.pixelsWide == 32
            && pasteboard.data(forType: .png) != large,
                     "a downscale choice made while the preview is up still applies")
        defaults.set(false, forKey: DefaultsKey.screenshotDownscale)

        ScreenshotRenderer.reset()
        ScreenshotRenderer.fails = true
        let failing = present(0.6).service
        let count = pasteboard.changeCount, messages = QuickToolHUD.messages.count
        let next = defaults.integer(forKey: DefaultsKey.screenshotFileNumberNext)
        suite.expect(failing.preview?.action(.copy) == [] && failing.preview?.action(.save) == []
            && pasteboard.changeCount == count && QuickToolHUD.messages.count == messages
            && defaults.integer(forKey: DefaultsKey.screenshotFileNumberNext) == next,
                     "a failed encode leaves the clipboard and numbering alone and claims nothing")

        ScreenshotRenderer.reset()
        let confirmation = present(0.7, completed: [.save])
        usleep(20_000)
        suite.expect(ScreenshotRenderer.encodes == (0, 0),
                     "a confirmation of an automatic save does not encode the capture again")
        suite.expect(confirmation.service.preview?.action(.copy) == [.copy]
            && pasteboard.data(forType: .png) == confirmation.png,
                     "copying from a confirmation still works")
    }

    private static func image(_ gray: CGFloat) -> CGImage {
        let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        return context.makeImage()!
    }
}
