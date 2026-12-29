// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Combine
import Foundation

/// Reads about copied files against a volume that answers only when told to.
enum ClipboardFileReadsTests {
    /// Holds a read until opened, as a sleeping disk does.
    private final class Gate {
        private let gate = DispatchSemaphore(value: 0)
        func hold() { gate.wait(); gate.signal() }
        func open() { gate.signal() }
    }

    static func run(_ suite: TestSuite) {
        func settle(until done: () -> Bool) {
            let deadline = Date(timeIntervalSinceNow: 10)
            repeat { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) } while !done() && Date() < deadline
        }
        /// Every main queue block queued so far has run.
        func turn() {
            var turned = false
            DispatchQueue.main.async { turned = true }
            settle { turned }
        }

        suite.expect(ClipboardFileReads.volumeName(of: "/Volumes/Disk/a/b.txt") == "Disk"
                        && ClipboardFileReads.volumeName(of: "/Volumes/Disk") == "Disk"
                        && ClipboardFileReads.volumeName(of: "/Users/me/Volumes/b.txt").isEmpty
                        && ClipboardFileReads.volumeName(of: "").isEmpty,
                     "each mounted volume is told apart by its folder")

        // Long enough for any machine: a disk that answers is never late here.
        let healthy = ClipboardFileReads(patience: 30)
        var healthyDraws = 0
        let healthyDraw = healthy.objectWillChange.sink { healthyDraws += 1 }
        var contents: Int? = 1
        var same = true
        for value in [1, 2, nil, nil, 3] as [Int?] {
            contents = value
            let current = contents
            same = same && healthy.answer("size", about: ["/a"]) { current } == value
        }
        turn()
        suite.expect(same && healthyDraws == 0,
                     "a disk that answers is read on every draw, and the answer is in that same draw")
        suite.expect(healthy.answer("size", about: ["/a", "/b"]) { 7 } == 7 && healthy.answer("name", about: ["/a"]) { "x" } == "x"
                        && healthy.answer("size", about: ["/a"]) { 3 } == 3,
                     "different questions and files keep their own answers")

        let patience = 0.2
        let reads = ClipboardFileReads(patience: patience)
        var draws = 0
        let draw = reads.objectWillChange.sink { draws += 1 }
        let asleep = Gate()
        let lock = NSLock()
        var asked = 0
        func size(_ path: String, _ value: Int) -> Int? {
            reads.answer("size", about: [path]) {
                asleep.hold()
                lock.withLock { asked += 1 }
                return value
            }
        }
        let started = ProcessInfo.processInfo.systemUptime
        let answers = (0..<40).map { size("/Volumes/Asleep/\($0)", $0) } + (0..<40).map { size("/Volumes/Asleep/\($0)", $0) }
        let waited = ProcessInfo.processInfo.systemUptime - started
        suite.expect(answers.allSatisfy { $0 == nil } && lock.withLock { asked } == 0,
                     "a volume that does not answer leaves its files unknown")
        suite.expect(waited < patience * 20,
                     "80 questions to it cost one wait, not one each, took \(waited) s")
        turn()
        suite.expect(draws == 0, "nothing is drawn again before there is an answer")
        var other: Int?
        settle { other = reads.answer("size", about: ["/Users/me/a"]) { 5 }; return other == 5 }
        suite.expect(other == 5, "files on another volume are still answered meanwhile")

        draws = 0
        asleep.open()
        settle { draws >= 40 }
        turn()
        suite.expect(draws == 40 && lock.withLock { asked } == 40,
                     "each file is read once and drawn once when the disk wakes, found \(draws) and \(lock.withLock { asked })")

        let redrawn = (0..<40).map { size("/Volumes/Asleep/\($0)", -1) }
        suite.expect(redrawn == Array(0..<40) && lock.withLock { asked } == 40,
                     "the redraw after a late answer does not read the volume again")

        // A volume that is slow every time must not redraw itself forever.
        draws = 0
        var kept = true
        for _ in 0..<2 {
            let before = lock.withLock { asked }
            settle {
                kept = kept && reads.answer("size", about: ["/Volumes/Asleep/7"]) {
                    usleep(300_000)
                    lock.withLock { asked += 1 }
                    return 7
                } == 7
                return lock.withLock { asked } > before
            }
            turn()
        }
        suite.expect(kept && draws == 0, "an unchanged late answer keeps the last one on screen without another draw")

        var fresh: Int?
        settle { fresh = reads.answer("size", about: ["/Volumes/Asleep/7"]) { 8 }; return fresh == 8 }
        suite.expect(fresh == 8, "once the disk is quick again its answers are current")
        withExtendedLifetime((healthyDraw, draw)) {}
    }
}
