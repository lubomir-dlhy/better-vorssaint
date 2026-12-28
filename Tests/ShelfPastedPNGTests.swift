// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import UniformTypeIdentifiers

/// The shelf's own reading of a picture dropped as data, counting the ones
/// decoded and encoded again.
enum ShelfPastedPNGTests {
    enum ImageThumbnailer {
        static var reencoded = 0
        static func thumbnail(for image: NSImage, pointSize: CGFloat) -> NSImage? {
            reencoded += 1
            return image
        }
    }

    class State {
        var stored: [(data: Data, fileExtension: String)] = []
        func storePayloadData(_ data: Data, fileExtension: String) -> URL? {
            stored.append((data, fileExtension))
            return URL(fileURLWithPath: "/tmp/stored.\(fileExtension)")
        }
        func symbol(_ name: String) -> NSImage { NSImage() }
        func gifData(from pasteboard: NSPasteboard) -> Data? { nil }
        func gifItem(for data: Data) -> Service.Item? { nil }
        func fileURLs(from pasteboard: NSPasteboard) -> [URL] { [] }
        func fileItem(for file: ShelfFileResolution.Candidate, deferImageThumbnail: Bool = false) -> Service.Item { fatalError("no files here") }
        func linkItem(for url: URL) -> Service.Item { fatalError("no links here") }
        func textItem(for string: String) -> Service.Item? {
            .init(payload: .text(string), title: string, icon: NSImage(), isImage: false)
        }
    }

    private static func picture(_ width: Int, space: CFString = CGColorSpace.sRGB, bits: Int = 8, alpha: Bool = true) -> CGImage {
        let info = (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue
            | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        let context = CGContext(data: nil, width: width, height: 60, bitsPerComponent: bits, bytesPerRow: 0,
                                space: CGColorSpace(name: space)!, bitmapInfo: info)!
        for step in 0..<30 {
            context.setFillColor(CGColor(colorSpace: context.colorSpace!, components: [
                CGFloat(step % 7) / 6, CGFloat(step % 5) / 4, CGFloat(step % 3) / 2, alpha ? CGFloat(step % 4) / 3 : 1])!)
            context.fillEllipse(in: CGRect(x: step * 5, y: step * 2 % 50, width: 24, height: 18))
        }
        return context.makeImage()!
    }

    private static func encoded(_ images: [CGImage], _ type: UTType = .png, _ properties: [CFString: Any] = [:]) -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, images.count, nil)!
        for image in images { CGImageDestinationAddImage(destination, image, properties as CFDictionary) }
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    private static func pixels(_ data: Data) -> [UInt8]? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 16,
                                      bytesPerRow: image.width * 8, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: bytes, count: image.width * image.height * 8))
    }

    static func run(_ suite: TestSuite) {
        func drop(_ contents: [(UTType, Data)]) -> (service: Service, items: [Service.Item], reencoded: Int) {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.clearContents()
            let item = NSPasteboardItem()
            for (type, data) in contents { item.setData(data, forType: .init(type.identifier)) }
            board.writeObjects([item])
            ImageThumbnailer.reencoded = 0
            let service = Service()
            let items = service.singlePasteboardItems(from: board)
            return (service, items, ImageThumbnailer.reencoded)
        }
        // The picture AppKit would have decoded and encoded again.
        func reencoded(_ png: Data) -> Data? {
            let service = Service()
            _ = NSImage(data: png).flatMap(service.imageItem)
            return service.stored.first?.data
        }

        let retina: [CFString: Any] = [kCGImagePropertyDPIWidth: 144.0, kCGImagePropertyDPIHeight: 144.0]
        let ordinary: [(String, Data)] = [
            ("transparent", encoded([picture(160)])),
            ("opaque Retina", encoded([picture(160, alpha: false)], .png, retina)),
            ("Display P3", encoded([picture(160, space: CGColorSpace.displayP3)])),
            ("16-bit", encoded([picture(160, space: CGColorSpace.displayP3, bits: 16)])),
        ]
        for (name, png) in ordinary {
            let result = drop([(.png, png)])
            suite.expect(result.service.stored.map(\.data) == [png] && result.reencoded == 0
                         && result.service.stored.first?.fileExtension == "png",
                         "a dropped \(name) PNG is stored as it came")
            suite.expect(pixels(png) != nil && pixels(png) == reencoded(png).flatMap(pixels),
                         "a \(name) PNG keeps the pixels encoding it again would give")
            suite.expect(result.items.count == 1 && result.items[0].isImage && !result.items[0].hasContentThumbnail
                         && result.items[0].title == L10n.shared.s.shelfItemImage,
                         "the \(name) picture's tile waits for its thumbnail")
        }

        let png = ordinary[0].1, tiff = encoded([picture(90)], .tiff)
        suite.expect(drop([(.png, png), (.tiff, tiff)]).service.stored.map(\.data) == [png],
                     "a PNG offered before a TIFF is the picture AppKit reads")
        let left: [(String, [(UTType, Data)])] = [
            ("TIFF offered first", [(.tiff, tiff), (.png, png)]),
            ("JPEG", [(.jpeg, encoded([picture(160, alpha: false)], .jpeg))]),
            ("turned PNG", [(.png, encoded([picture(160)], .png, [kCGImagePropertyOrientation: 6]))]),
            ("PNG with a location", [(.png, encoded([picture(160)], .png, [
                kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 48.1, kCGImagePropertyGPSLatitudeRef: "N"]]))]),
            ("animated PNG", [(.png, encoded([picture(160), picture(160, alpha: false)], .png,
                                             [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: 0.1]]))]),
            ("JPEG called PNG", [(.png, encoded([picture(160, alpha: false)], .jpeg))]),
        ]
        for (name, contents) in left {
            let result = drop(contents)
            suite.expect(result.reencoded == 1 && result.service.stored.first.map { !contents.map(\.1).contains($0.data) } == true,
                         "a \(name) is still encoded by the shelf")
        }
        for (name, data) in [("cut short", png.prefix(png.count / 2)), ("empty", Data()), ("not a picture", Data("text".utf8))] {
            suite.expect(!drop([(.png, data)]).service.stored.contains { $0.data == data },
                         "a PNG that is \(name) is never stored as it came")
        }
    }
}
