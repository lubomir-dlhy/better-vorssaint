// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Vision

/// Screen OCR: the user picks an area on the app's own capture surface, the
/// text in it is recognized offline with Vision and lands on the clipboard.
/// Needs Screen Recording, requested contextually on first use.
///
/// The picking and the capture both happen here rather than through the
/// system's capture command. A separate command is judged by macOS on its own
/// standing, which on recent versions can be refused even while this app is
/// allowed, and a refused command writes no file and says nothing: the tool
/// looked dead with no crosshair, no message and nothing to fix (issue #364).
final class ScreenTextService: ObservableObject {
    static let shared = ScreenTextService()

    private var recognitionGeneration = 0
    private var triedPreparingRecognition = false

    private init() {}

    func syncWithPreferences() {
        guard AppFeature.screenOCR.isAvailable else {
            cancelSession()
            return
        }
        if UserDefaults.standard.bool(forKey: DefaultsKey.screenOCRShortcutEnabled) {
            prepareRecognition()
        }
    }

    /// macOS compiles its text model for an app on first use and again after a
    /// system update, which takes about half a minute. Done once per system
    /// build, ahead of the first capture that needs it. A failure waits for
    /// the next launch.
    func prepareRecognition() {
        guard AppFeature.screenOCR.isAvailable, !triedPreparingRecognition,
              let build = Self.systemBuild(),
              UserDefaults.standard.string(forKey: DefaultsKey.screenOCRPreparedSystem) != build,
              !ProcessInfo.processInfo.isLowPowerModeEnabled,
              !ScreenRecorderService.shared.hasActiveCapture else { return }
        triedPreparingRecognition = true
        // Later, to stay clear of the launch or the capture overlay's first draw.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) {
            guard Self.readsSample() else { return }
            UserDefaults.standard.set(build, forKey: DefaultsKey.screenOCRPreparedSystem)
        }
    }

    private static func systemBuild() -> String? {
        var bytes = [CChar](repeating: 0, count: 64)
        var size = bytes.count
        return sysctlbyname("kern.osversion", &bytes, &size, nil, 0) == 0 ? String(cString: bytes) : nil
    }

    /// The sample holds a word, because an empty image never loads the model.
    private static func readsSample() -> Bool {
        guard let context = CGContext(data: nil, width: 160, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 160, height: 48))
        context.textPosition = CGPoint(x: 12, y: 12)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(
            string: "Text", attributes: [.font: NSFont.systemFont(ofSize: 28)])), context)
        guard let image = context.makeImage() else { return false }
        return !recognizedLines(in: image, level: .accurate, automaticallyDetectLanguage: true).isEmpty
    }

    func suspend() {
        cancelSession()
    }

    private func cancelSession() {
        recognitionGeneration += 1
    }

    func capture() {
        ScreenCaptureService.shared.capture(initial: .text)
    }

    /// The QR shortcut. It uses the same selection surface as screen text,
    /// then reads codes only, so a region of text is never sent through OCR.
    func captureQR() {
        ScreenCaptureService.shared.capture(initial: .qr)
    }

    /// Text capture opened any way other than the Copy text shortcut.
    /// Read QR codes is the combined mode, and only this path consults it.
    func receiveUnifiedCapture(_ capture: ScreenshotSelectionController.Capture) {
        recognize(capture.image,
                  detectQRCodes: UserDefaults.standard.bool(
                    forKey: DefaultsKey.screenOCRDetectQRCodes))
    }

    /// The Copy text shortcut. OCR only, so a code beside the paragraph
    /// cannot replace the text even when Read QR codes is on.
    func receiveDedicatedTextCapture(_ capture: ScreenshotSelectionController.Capture) {
        recognize(capture.image, detectQRCodes: false)
    }

    func receiveQRCapture(_ capture: ScreenshotSelectionController.Capture) {
        recognizeQR(capture.image)
    }

    /// Copies text from an image that has already been captured. Screenshot
    /// previews expose QR results separately, so this path deliberately runs
    /// text recognition even when the image also contains a code.
    func copyText(from image: CGImage) {
        recognize(image, detectQRCodes: false)
    }

    /// What a captured region turned out to hold.
    enum Outcome: Equatable {
        case qr(BarcodeDetector.Reading)
        case text(String)
        case empty
    }

    /// A QR-only pass. A code is copied and shown at the top of the screen.
    /// A single web address can also be opened from that card.
    private func recognizeQR(_ image: CGImage) {
        guard AppFeature.screenOCR.isAvailable else { return }
        recognitionGeneration += 1
        let generation = recognitionGeneration
        let pasteboardChangeCount = NSPasteboard.general.changeCount
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let reading = BarcodeDetector.read(Self.recognitionImage(image))
            DispatchQueue.main.async { [weak self] in
                guard self?.recognitionGeneration == generation,
                      AppFeature.screenOCR.isAvailable,
                      NSPasteboard.general.changeCount == pasteboardChangeCount else { return }
                if let reading {
                    Self.copyAndConfirm(reading.payload, openURL: reading.url)
                } else {
                    QuickToolHUD.show(icon: "qrcode", message: L10n.shared.s.qrScanNone)
                }
            }
        }
    }

    private func recognize(_ image: CGImage, detectQRCodes: Bool) {
        guard AppFeature.screenOCR.isAvailable else { return }
        recognitionGeneration += 1
        let generation = recognitionGeneration
        let pasteboardChangeCount = NSPasteboard.general.changeCount
        let removeLineBreaks = UserDefaults.standard.bool(forKey: DefaultsKey.screenOCRRemoveLineBreaks)
        let fallbackLanguages = MediaSupport.recognitionLanguages(for: L10n.shared.language.rawValue)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = ScreenTextService.outcome(for: ScreenTextService.recognitionImage(image),
                                                    detectQRCodes: detectQRCodes,
                                                    removeLineBreaks: removeLineBreaks,
                                                    fallbackLanguages: fallbackLanguages)
            DispatchQueue.main.async { [weak self] in
                // A later copy belongs to the user, even if this recognition
                // is still the latest OCR request. Never replace it with a
                // result from an earlier capture.
                guard self?.recognitionGeneration == generation,
                      AppFeature.screenOCR.isAvailable,
                      NSPasteboard.general.changeCount == pasteboardChangeCount else { return }
                let strings = L10n.shared.s
                switch outcome {
                case .qr(let reading):
                    QRResultController.shared.show(reading: reading)
                case .text(let text):
                    Self.copyRecognizedText(text)
                case .empty:
                    QuickToolHUD.show(icon: "text.viewfinder", message: strings.ocrNoText)
                }
            }
        }
    }

    /// A capture can run to tens of megapixels, like a long scrolling
    /// capture in a screenshot preview or a large area on an 8K display.
    /// Past the bound the clipboard history's Copy text uses, either is
    /// scaled down here, off the main thread, before Vision reads it.
    private static func recognitionImage(_ image: CGImage) -> CGImage {
        guard let size = ClipboardImageRecognition.scaledSize(width: image.width, height: image.height),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil,
                                      width: size.width,
                                      height: size.height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        return context.makeImage() ?? image
    }

    /// Decides what a captured region holds. A QR code wins over the text:
    /// it is the thing the user pointed at, and the scan is a fast pass that
    /// falls through to text recognition when no code is found. Pure enough
    /// to exercise directly on a known image.
    static func outcome(for image: CGImage,
                        detectQRCodes: Bool,
                        removeLineBreaks: Bool,
                        fallbackLanguages: [String] = ["en-US"]) -> Outcome {
        if detectQRCodes, let reading = BarcodeDetector.read(image) {
            return .qr(reading)
        }

        var lines = recognizedLines(in: image,
                                    level: .accurate,
                                    automaticallyDetectLanguage: true,
                                    preferredLanguages: fallbackLanguages)
        if lines.isEmpty {
            // The fast path uses a different recognition model. It is a
            // separate second chance when the accurate model returns no text.
            lines = recognizedLines(in: image,
                                    level: .fast,
                                    automaticallyDetectLanguage: false,
                                    preferredLanguages: fallbackLanguages)
        }
        let text = QuickToolsSupport.joinedRecognizedText(lines,
                                                         removingLineBreaks: removeLineBreaks)
        return text.isEmpty ? .empty : .text(text)
    }

    private static func recognizedLines(
        in image: CGImage,
        level: VNRequestTextRecognitionLevel,
        automaticallyDetectLanguage: Bool,
        preferredLanguages: [String] = []
    ) -> [QuickToolsSupport.RecognizedLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = automaticallyDetectLanguage
        if !preferredLanguages.isEmpty,
           let supported = try? request.supportedRecognitionLanguages() {
            let available = preferredLanguages.filter { supported.contains($0) }
            if !available.isEmpty { request.recognitionLanguages = available }
        }

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil else { return [] }

        return (request.results ?? []).compactMap { observation -> QuickToolsSupport.RecognizedLine? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return QuickToolsSupport.RecognizedLine(text: candidate.string,
                                                    x: observation.boundingBox.minX,
                                                    y: observation.boundingBox.midY)
        }
    }

    /// Only OCR text follows this preference. A QR code can have no URL
    /// and still needs its own confirmation.
    static func copyRecognizedText(_ text: String) {
        let showConfirmation = UserDefaults.standard.bool(forKey: DefaultsKey.screenOCRShowCopyConfirmation)
        copyAndConfirm(text, showConfirmation: showConfirmation)
    }

    /// Shows the copied value only after the pasteboard accepts it. A QR
    /// result panel uses the return value to stay open when copying fails.
    @discardableResult
    static func copyAndConfirm(_ value: String, openURL: URL? = nil, showConfirmation: Bool = true) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.declareVorssaintSource()
        guard pasteboard.setString(value, forType: .string) else { return false }
        if showConfirmation {
            QuickToolHUD.showCopied(title: L10n.shared.s.copiedToClipboard,
                                    detail: value,
                                    openURL: openURL)
        }
        return true
    }
}
