// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation
import ImageIO

/// Everything an edited picture is made of. Rendering reads nothing else, so
/// equal inputs give the same picture and a new input is compared as well.
struct ScreenshotExportInputs: Equatable {
    var baseImage: CGImage
    var annotations: [ScreenshotSupport.Annotation]
    var mosaics: [Int: CGImage]
    var softBlurs: [Int: CGImage]
    var textRuns: [CGRect]?
    var scale: CGFloat
    var annotationShadowsEnabled: Bool
    var watermark: ScreenshotSupport.WatermarkStyle
    var watermarkImage: CGImage?
    var style: ScreenshotSupport.BackdropStyle
    var fill: ScreenshotRenderer.BackdropFill
    var downscaleTo1x: Bool
    var spotlightDimStrength: CGFloat

    /// The canvas's caches belong to the main thread.
    func render(eraseCache: ScreenshotRenderer.EraseCache? = nil,
                imageLayerCache: ScreenshotRenderer.ImageLayerCache? = nil) -> ScreenshotRenderer.Export? {
        ScreenshotRenderer.renderExport(
            baseImage: baseImage,
            annotations: annotations,
            blurSources: .init(mosaics: mosaics, softBlurs: softBlurs, image: baseImage,
                               eraseCache: eraseCache, textRuns: textRuns, imageLayerCache: imageLayerCache),
            scale: scale,
            annotationShadowsEnabled: annotationShadowsEnabled,
            watermark: watermark,
            watermarkImage: watermarkImage,
            style: style,
            fill: fill,
            downscaleTo1x: downscaleTo1x,
            spotlightDimStrength: spotlightDimStrength)
    }
}

extension ScreenshotRenderer.BackdropFill: Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.none, .none): return true
        case let (.colors(a), .colors(b)): return a.elementsEqual(b, by: ==)
        case let (.image(a), .image(b)): return a === b
        default: return false
        }
    }
}

/// The editor's picture, rendered and encoded before Copy or Save asks for it.
/// An earlier click waits only for the rest.
final class ScreenshotPreparedExport {
    typealias Output = (export: ScreenshotRenderer.Export, file: ScreenshotImageFile)
    /// Above this a waiting copy of the picture would cost too much memory.
    static let maximumPixels = 24_000_000

    /// A blur over a pasted image carries random noise that only the canvas's
    /// cache keeps, so those pictures are left to the click.
    static func accepts(_ inputs: ScreenshotExportInputs) -> Bool {
        inputs.baseImage.width * inputs.baseImage.height <= maximumPixels
            && !inputs.annotations.contains { $0.imageAsset != nil }
    }

    private let queue = DispatchQueue(label: "com.vorssaint.utils.screenshot-prepared-export", qos: .utility)
    let inputs: ScreenshotExportInputs
    private let format: MediaImageFormat
    private lazy var encoded: Output? = autoreleasepool {
        guard let export = inputs.render(),
              let file = ScreenshotImageFile.encode(export, preferredFormat: format) else { return nil }
        return (export, file)
    }

    init(_ inputs: ScreenshotExportInputs, format: MediaImageFormat) {
        self.inputs = inputs
        self.format = format
    }

    func output(matching current: ScreenshotExportInputs) -> Output? {
        current == inputs ? queue.sync { encoded } : nil
    }

    func start() { queue.async { [weak self] in _ = self?.encoded } }
}

/// One payload and extension for every editor file output; clipboard images stay PNG/TIFF.
struct ScreenshotImageFile {
    let data: Data
    let format: MediaImageFormat
    var png: Data? { format == .png ? data : nil }

    static func encode(_ export: ScreenshotRenderer.Export,
                       preferredFormat: MediaImageFormat) -> ScreenshotImageFile? {
        let supported = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        if [.jpeg, .heic].contains(preferredFormat),
           supported.contains(preferredFormat.contentType.identifier),
           !hasTransparency(export.image) {
            let data = NSMutableData()
            if let destination = CGImageDestinationCreateWithData(
                data, preferredFormat.contentType.identifier as CFString, 1, nil) {
                let properties = [
                    kCGImageDestinationLossyCompressionQuality: 1.0,
                    kCGImagePropertyDPIWidth: Double(export.scale) * 72,
                    kCGImagePropertyDPIHeight: Double(export.scale) * 72
                ] as CFDictionary
                CGImageDestinationAddImage(destination, export.image, properties)
                if CGImageDestinationFinalize(destination) {
                    return ScreenshotImageFile(data: data as Data, format: preferredFormat)
                }
            }
        }
        guard let data = ScreenshotRenderer.pngData(from: export.image, scale: export.scale) else { return nil }
        return ScreenshotImageFile(data: data, format: .png)
    }

    private static func hasTransparency(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: break
        }
        guard image.bitsPerComponent == 8, image.bitsPerPixel == 32,
              let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data),
              image.bytesPerRow <= CFDataGetLength(data) / image.height else { return true }
        var offset: Int
        switch image.alphaInfo {
        case .first, .premultipliedFirst: offset = 0
        case .last, .premultipliedLast: offset = 3
        default: return true
        }
        let order = image.bitmapInfo.intersection(.byteOrderMask)
        if order == .byteOrder32Little { offset = 3 - offset }
        else if order != .byteOrderDefault && order != .byteOrder32Big { return true }
        for row in 0..<image.height {
            for column in 0..<image.width {
                if bytes[row * image.bytesPerRow + column * 4 + offset] != 255 { return true }
            }
        }
        return false
    }
}

/// Encodes a preview's capture before Copy or Save asks for it. An earlier
/// click waits only for the rest of the encode.
final class ScreenshotPreparedPNG {
    private let queue = DispatchQueue(label: "com.vorssaint.utils.screenshot-prepared-png", qos: .userInitiated)
    private lazy var encoded: Data? = autoreleasepool(invoking: encode)
    private let encode: () -> Data?

    init(_ encode: @escaping () -> Data?) { self.encode = encode }

    /// The first read encodes, so a click before `start` still gets its data.
    var data: Data? { queue.sync { encoded } }

    func start() { queue.async { [weak self] in _ = self?.encoded } }
}
