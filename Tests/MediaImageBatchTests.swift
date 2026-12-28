// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A batch of photos must cost the memory of one photo, however long it is.
enum MediaImageBatchTests {
    private final class Peak: @unchecked Sendable {
        private let lock = NSLock()
        private var highest = 0
        private var stopped = false
        private let finished = DispatchSemaphore(value: 0)

        init() {
            highest = Peak.footprint()
            Thread.detachNewThread { [self] in
                while !lock.withLock({ stopped }) {
                    let now = Peak.footprint()
                    lock.withLock { highest = max(highest, now) }
                    usleep(500)
                }
                finished.signal()
            }
        }

        func stop() -> Int {
            lock.withLock { stopped = true }
            finished.wait()
            return highest
        }

        static func footprint() -> Int {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
        }
    }

    static func run(_ suite: TestSuite) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("media-image-batch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let width = 2_400, height = 1_800
        var inputs: [URL] = []
        for index in 0..<16 {
            let url = folder.appendingPathComponent("in/photo \(index).jpg")
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard writePhoto(to: url, width: width, height: height, shade: CGFloat(index) / 16) else {
                suite.expect(false, "image batch fixture could not be written")
                return
            }
            inputs.append(url)
        }
        let broken = folder.appendingPathComponent("in/broken.jpg")
        try? Data("not a photo".utf8).write(to: broken)
        inputs.insert(broken, at: 5)

        for format in [MediaImageFormat.jpeg, .pdf] {
            let options = MediaImageOptions(quality: 0.72, maxDimension: 1600, format: format,
                                            stripMetadata: true, resizeMode: MediaImageResizeMode.none)
            // Loads the codecs, so the batch is not charged for them.
            _ = convert([inputs[0]], into: folder.appendingPathComponent("warm-\(format)"), options)

            let before = Peak.footprint()
            let peak = Peak()
            let result = convert(inputs, into: folder.appendingPathComponent("out-\(format)"), options)
            let growth = peak.stop() - before
            let photo = width * height * 4
            suite.expect(growth < photo * 8,
                         "a batch of 16 photos frees each one before the next: \(format), grew \(growth / photo) photos")

            suite.expect(result?.imageBatchItems.map(\.inputURL) == inputs
                         && result?.imageBatchItems.map { $0.failure == nil } == inputs.map { $0 != broken },
                         "a batch reports every photo in order, and the unreadable one alone fails: \(format)")
            suite.expect(result?.outputURLs.count == 16
                         && result?.outputURLs.allSatisfy { size(of: $0) == CGSize(width: width, height: height) } == true,
                         "a batch writes every readable photo: \(format)")
        }
    }

    private static func convert(_ inputs: [URL], into folder: URL, _ options: MediaImageOptions) -> MediaResult? {
        let service = MediaService()
        service.processImages(inputURLs: inputs, outputDirectory: folder, options: options)
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
            switch service.state {
            case let .completed(result): return result
            case .failed, .cancelled: return nil
            case .idle, .ready, .running: continue
            }
        }
        service.cancel()
        return nil
    }

    private static func size(of url: URL) -> CGSize? {
        if url.pathExtension == "pdf" {
            return CGPDFDocument(url as CFURL)?.page(at: 1)?.getBoxRect(.mediaBox).size
        }
        return MediaSupport.imageDisplaySize(at: url)
    }

    private static func writePhoto(to url: URL, width: Int, height: Int, shade: CGFloat) -> Bool {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return false }
        context.setFillColor(red: shade, green: 0.4, blue: 0.6, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }
}
