// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AVFoundation
import CoreImage
import Foundation
import ImageIO
import ObjectiveC
import UniformTypeIdentifiers

/// The GIF maker reads its frames in one batch request. Its files must stay
/// the bytes that one request per frame produced.
enum MediaGIFMakerTests {
    private typealias BatchHandler = @convention(block) (CMTime, CGImage?, CMTime, Int, NSError?) -> Void
    private typealias SingleHandler = @convention(block) (CGImage?, CMTime, NSError?) -> Void

    private final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var counts = (batch: 0, single: 0)
        var all: (batch: Int, single: Int) { lock.withLock { counts } }
        func addBatch() { lock.withLock { counts.batch += 1 } }
        func addSingle() { lock.withLock { counts.single += 1 } }
    }

    static func run(_ suite: TestSuite) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("media-gif-maker-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let quarterTurn = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 240, ty: 0)
        let cases: [(name: String, transform: CGAffineTransform, skips: Bool, start: Double, end: Double, fps: Double)] = [
            ("steady", .identity, false, 0, 0, 12),
            ("rotated and trimmed", quarterTurn, false, 0.37, 2.21, 30),
            ("variable frame rate", .identity, true, 0.1, 0, 12),
        ]
        for item in cases {
            let video = folder.appendingPathComponent("\(item.name).mov")
            guard writeVideo(to: video, transform: item.transform, skipsFrames: item.skips) else {
                suite.expect(false, "GIF maker fixture could not be written: \(item.name)")
                continue
            }
            let options = MediaGIFOptions(start: item.start, end: item.end, quality: 0.74,
                                          width: 200, fps: item.fps, loops: true)
            let output = folder.appendingPathComponent("\(item.name).gif")
            let expected = framePerRequestGIF(video, options: options, to: folder)
            suite.expect(expected != nil, "GIF maker reference is written: \(item.name)")

            let healthy = counting { make(video, output, options) }
            suite.expect(healthy.state == "completed" && (try? Data(contentsOf: output)) == expected,
                         "GIF frames read in one batch match one request per frame: \(item.name)")
            suite.expect(healthy.requests.batch == 1 && healthy.requests.single == 0,
                         "GIF maker decodes forward once: \(item.name), \(healthy.requests)")

            let shuffled = counting(disturbsBatch: true) { make(video, output, options) }
            suite.expect(shuffled.state == "completed" && (try? Data(contentsOf: output)) == expected,
                         "GIF frames missing from the batch or out of order are still the right ones: \(item.name)")
            suite.expect(shuffled.requests.single > 0, "GIF maker asks again for a frame the batch missed")
        }

        let video = folder.appendingPathComponent("steady.mov")
        let output = folder.appendingPathComponent("cancelled.gif")
        let service = MediaService()
        service.makeGIF(inputURL: video, outputURL: output,
                        options: MediaGIFOptions(start: 0, end: 0, quality: 0.74, width: 200, fps: 30, loops: true))
        while case .running(let progress, _) = service.state, progress == 0 { pump() }
        service.cancel()
        pump()
        suite.expect(service.state == .cancelled && !FileManager.default.fileExists(atPath: output.path),
                     "Cancelling between batch frames leaves no GIF")
        suite.expect(make(video, output, MediaGIFOptions(start: 0, end: 1, quality: 0.74, width: 200, fps: 6, loops: true),
                          with: service) == "completed", "GIF maker runs again after a cancel")
    }

    private static func pump() { RunLoop.main.run(mode: .default, before: Date() + 0.002) }

    private static func make(_ input: URL, _ output: URL, _ options: MediaGIFOptions,
                             with service: MediaService = MediaService()) -> String {
        service.makeGIF(inputURL: input, outputURL: output, options: options)
        let deadline = Date() + 60
        while Date() < deadline {
            pump()
            switch service.state {
            case .completed: return "completed"
            case let .failed(failure): return "failed \(failure)"
            case .cancelled: return "cancelled"
            default: break
            }
        }
        return "timed out"
    }

    /// Counts generator requests, and on demand loses every fifth image of a
    /// batch and hands the rest over backwards.
    private static func counting(disturbsBatch: Bool = false, _ body: () -> String)
        -> (state: String, requests: (batch: Int, single: Int)) {
        let type: AnyClass = AVAssetImageGenerator.self
        let batchName = NSSelectorFromString("generateCGImagesAsynchronouslyForTimes:completionHandler:")
        let singleName = NSSelectorFromString("generateCGImageAsynchronouslyForTime:completionHandler:")
        guard let batch = class_getInstanceMethod(type, batchName),
              let single = class_getInstanceMethod(type, singleName) else { return ("no generator methods", (0, 0)) }
        let requests = Requests()
        let batchOriginal = method_getImplementation(batch), singleOriginal = method_getImplementation(single)
        let callBatch = unsafeBitCast(batchOriginal, to: (@convention(c) (AnyObject, Selector, NSArray, @escaping BatchHandler) -> Void).self)
        let callSingle = unsafeBitCast(singleOriginal, to: (@convention(c) (AnyObject, Selector, CMTime, @escaping SingleHandler) -> Void).self)
        let batchBlock: @convention(block) (AnyObject, NSArray, @escaping BatchHandler) -> Void = { generator, times, handler in
            requests.addBatch()
            guard disturbsBatch else { return callBatch(generator, batchName, times, handler) }
            let lock = NSLock()
            nonisolated(unsafe) var held: [(CMTime, CGImage?, CMTime, Int, NSError?)] = []
            callBatch(generator, batchName, times) { time, image, actual, result, error in
                lock.withLock {
                    held.append((time, held.count % 5 == 2 ? nil : image, actual, result, error))
                    guard held.count == times.count else { return }
                    held.reversed().forEach { handler($0.0, $0.1, $0.2, $0.3, $0.4) }
                }
            }
        }
        let singleBlock: @convention(block) (AnyObject, CMTime, @escaping SingleHandler) -> Void = { generator, time, handler in
            requests.addSingle()
            callSingle(generator, singleName, time, handler)
        }
        method_setImplementation(batch, imp_implementationWithBlock(batchBlock))
        method_setImplementation(single, imp_implementationWithBlock(singleBlock))
        defer {
            method_setImplementation(batch, batchOriginal)
            method_setImplementation(single, singleOriginal)
        }
        let state = body()
        return (state, requests.all)
    }

    private static func framePerRequestGIF(_ video: URL, options: MediaGIFOptions, to folder: URL) -> Data? {
        let asset = AVURLAsset(url: video)
        let loaded = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var duration = 0.0
        Task.detached {
            duration = (try? await asset.load(.duration).seconds) ?? 0
            loaded.signal()
        }
        loaded.wait()
        let trim = MediaSupport.sanitizedTrim(start: options.start, end: options.end, assetDuration: duration)
        let file = folder.appendingPathComponent("reference.gif")
        try? FileManager.default.removeItem(at: file)
        guard let count = MediaSupport.safeGIFFrameCount(duration: trim.duration, fps: options.fps),
              let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.gif.identifier as CFString, count, nil)
        else { return nil }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
        ] as CFDictionary)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: options.width, height: options.width)
        for index in 0..<count {
            let time = CMTime(seconds: min(trim.end, trim.start + Double(index) / options.fps), preferredTimescale: 600)
            let arrived = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var image: CGImage?
            generator.generateCGImageAsynchronously(for: time) { frame, _, _ in
                image = frame
                arrived.signal()
            }
            arrived.wait()
            guard let image else { return nil }
            CGImageDestinationAddImage(destination, image, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / options.fps],
                kCGImageDestinationLossyCompressionQuality: options.quality,
            ] as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else { return nil }
        return try? Data(contentsOf: file)
    }

    /// Three seconds at 30 fps with a single keyframe; each frame looks different.
    private static func writeVideo(to url: URL, transform: CGAffineTransform, skipsFrames: Bool) -> Bool {
        let width = 320, height = 240
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return false }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 1_000],
        ])
        input.transform = transform
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)
        let context = CIContext()
        for index in 0..<90 where !skipsFrames || index % 7 == 0 || index % 40 < 12 {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { return false }
                usleep(500)
            }
            var buffer: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool,
                  CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return false }
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            let picture = CIImage(color: CIColor(red: CGFloat(index) / 90, green: 0.4, blue: 0.7))
                .cropped(to: CGRect(x: index * 3, y: index * 2, width: 50, height: 40))
                .composited(over: CIImage(color: CIColor(red: 0.2, green: CGFloat(index % 9) / 9, blue: 0.3)).cropped(to: bounds))
            context.render(picture, to: buffer, bounds: bounds, colorSpace: CGColorSpace(name: CGColorSpace.itur_709))
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 30)) else { return false }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 90, timescale: 30))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        return writer.status == .completed
    }
}
