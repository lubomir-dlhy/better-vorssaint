// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// The production reader is compiled here against a buffer that counts the
/// bytes it looks at, and a small size cap.
enum NotchMusicPipeReaderTests {
    typealias Data = CountingData

    enum RadialNowPlayingSupport {
        static var maximumAdapterReplyBytes = 64
    }

    struct CountingData: RandomAccessCollection, RangeReplaceableCollection {
        static var reads = 0
        private(set) var bytes: [UInt8] = []
        var startIndex: Int { bytes.startIndex }
        var endIndex: Int { bytes.endIndex }
        subscript(position: Int) -> UInt8 {
            Self.reads += 1
            return bytes[position]
        }
        mutating func replaceSubrange<C: Collection>(_ range: Range<Int>, with new: C) where C.Element == UInt8 {
            bytes.replaceSubrange(range, with: new)
        }
        mutating func append(_ other: CountingData) { bytes += other.bytes }
        init() {}
        init(bytes: [UInt8]) { self.bytes = bytes }
    }

    /// The search over the whole buffer that the reader used before.
    private final class WholeBufferReader {
        var buffer: [UInt8] = []
        var lines: [[UInt8]] = []
        func append(_ data: [UInt8]) {
            buffer += data
            if buffer.count > RadialNowPlayingSupport.maximumAdapterReplyBytes { buffer = []; return }
            while let end = buffer.firstIndex(of: 0x0A) {
                lines.append(Array(buffer[..<end]))
                buffer.removeSubrange(...end)
            }
        }
    }

    private static func lines(_ chunks: [[UInt8]]) -> [[UInt8]] {
        var lines: [[UInt8]] = []
        let reader = NotchMusicPipeReader { lines.append($0.bytes) }
        chunks.forEach { reader.append(CountingData(bytes: $0)) }
        return lines
    }

    private static func text(_ chunks: [String]) -> [String] {
        lines(chunks.map { Array($0.utf8) }).map { String(decoding: $0, as: UTF8.self) }
    }

    static func run(_ suite: TestSuite) {
        let cap = RadialNowPlayingSupport.maximumAdapterReplyBytes
        defer { RadialNowPlayingSupport.maximumAdapterReplyBytes = cap }

        suite.expect(text(["a\nb\n\nc", "d\ne"]) == ["a", "b", "", "cd"],
                     "several replies in one chunk arrive in order and an unfinished one waits")
        suite.expect(text(["ab\n", "cd", "\n", "\nef\n"]) == ["ab", "cd", "", "ef"],
                     "a line ending at either edge of a chunk still ends its reply")
        let full = String(repeating: "x", count: cap)
        suite.expect(text([full, "y", "ab\ncd\n"]) == ["ab", "cd"]
                     && text(["ab", full + "\n", "c\n"]) == ["c"],
                     "an oversized reply is dropped and the next chunk is searched from its first byte")
        suite.expect(text(["unfinished"]).isEmpty && text(["new\n"]) == ["new"],
                     "a restarted adapter starts from an empty buffer")

        var seed: UInt64 = 42
        func random(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(bound))
        }
        var differing = 0
        for _ in 0..<2_000 {
            let ending = 2 + random(40)
            let chunks = (0..<random(12)).map { _ in
                (0..<random(30)).map { _ in random(ending) == 0 ? UInt8(0x0A) : UInt8(random(256)) }
            }
            let old = WholeBufferReader()
            chunks.forEach(old.append)
            if lines(chunks) != old.lines { differing += 1 }
        }
        suite.expect(differing == 0,
                     "random chunks split into the same replies as searching the whole buffer (\(differing) differ)")

        RadialNowPlayingSupport.maximumAdapterReplyBytes = 1 << 20
        let chunk = [UInt8](repeating: 0x41, count: 1_024)
        CountingData.reads = 0
        let cover = lines(Array(repeating: chunk, count: 64) + [[0x0A]])
        let reads = CountingData.reads
        suite.expect(cover.map(\.count) == [65_536] && reads <= 3 * 65_536,
                     "a cover split over many chunks has each byte searched once (\(reads) reads for 65536 bytes)")
    }
}
