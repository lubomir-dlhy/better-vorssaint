// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// The editor's real text and QR reads, with Vision replaced by a slow counter.
enum ScreenshotEditorReadsTests {
    class State {
        var baseImage: CGImage
        var textWords: [ScreenshotSupport.RecognizedWord] = []
        var textRuns: [CGRect]?
        var carriedRuns: [ObjectIdentifier: [CGRect]] = [:]
        var qrReading: Int?
        init(_ image: CGImage) { baseImage = image }
    }

    final class Load {
        private let lock = NSLock()
        private var running = 0
        private(set) var most = 0
        private(set) var total = 0
        func read() {
            lock.lock(); running += 1; total += 1; most = max(most, running); lock.unlock()
            Thread.sleep(forTimeInterval: 0.02)
            lock.lock(); running -= 1; lock.unlock()
        }
    }

    static var text = Load(), codes = Load()

    enum BarcodeDetector {
        static func read(_ image: CGImage) -> Int? { codes.read(); return image.width }
    }
    struct Box { let boundingBox = CGRect(x: 0, y: 0, width: 0.5, height: 0.5) }
    struct Candidate {
        let string: String
        func boundingBox(for range: Range<String.Index>) throws -> Box? { Box() }
    }
    struct Observation {
        let boundingBox = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        let word: String
        func topCandidates(_ count: Int) -> [Candidate] { [Candidate(string: word)] }
    }
    final class VNRecognizeTextRequest {
        enum Level { case accurate }
        var recognitionLevel = Level.accurate
        var usesLanguageCorrection = false, automaticallyDetectsLanguage = false
        var results: [Observation]?
    }
    struct VNImageRequestHandler {
        let cgImage: CGImage
        init(cgImage: CGImage, options: [String: Any]) { self.cgImage = cgImage }
        func perform(_ requests: [VNRecognizeTextRequest]) throws {
            text.read()
            requests.forEach { $0.results = [Observation(word: "width\(cgImage.width)")] }
        }
    }

    static func run(_ suite: TestSuite) {
        text = Load(); codes = Load()
        let images = (1...200).map { width in
            CGContext(data: nil, width: width, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        }
        let editor = Editor(images[0])
        for image in images {
            editor.baseImage = image
            editor.recognizeText()
            editor.recognizeQRCodes()
            Thread.sleep(forTimeInterval: 0.001)
        }
        let limit = Date(timeIntervalSinceNow: 10)
        while editor.textWords.isEmpty || editor.qrReading == nil, Date() < limit {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        suite.expect(text.most == 1 && codes.most == 1,
                     "a held undo reads one picture at a time (text \(text.most), codes \(codes.most) at once)")
        suite.expect(text.total < 100, "pictures already undone are skipped (\(text.total) of 200 read)")
        suite.expect(editor.textWords.map(\.text) == ["width200"] && editor.qrReading == 200,
                     "the picture left on the canvas is the one read")
    }
}
