// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Random edits around a held trim handle, against an editor that rebuilds the
/// player's recording on every mouse move and waits for it. Once nothing is
/// held or being built, both must be in the same state.
enum RecorderTrimSequenceTests {
    typealias Model = RecorderTrimDragTests.Model
    typealias Composition = RecorderTrimDragTests.RecorderComposition

    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &self) < percent }
        mutating func second(_ range: ClosedRange<Int> = 0...60) -> Double {
            Double(Int.random(in: (range.lowerBound * 4)...(range.upperBound * 4), using: &self)) / 4
        }
    }

    static func run(_ suite: TestSuite) {
        let environment = ProcessInfo.processInfo.environment
        let count = environment["TRIM_SEQUENCES"].flatMap(Int.init) ?? 2000
        let first = environment["TRIM_FIRST"].flatMap(Int.init) ?? 0
        var failures: [String] = []
        for seed in first..<(first + count) {
            var sequence = Sequence(seed: UInt64(seed))
            if let failure = sequence.run() { failures.append("\(seed): \(failure)") }
        }
        suite.expect(failures.isEmpty, "\(count) random edits around a held trim handle end as without holding it, "
                     + "\(failures.count) do not: \(failures.prefix(3).joined(separator: " | "))")
    }

    struct Sequence {
        var random: Seeded
        let held: Model
        let plain: Model
        /// Whether a build may fail in this sequence. What the player is left
        /// with then depends on which one did.
        let fails: Bool
        var log: [String] = []
        /// The drag going on in `plain`, whose undo steps are joined at its end.
        var drag: (undo: [RecorderEditDocument], redo: [RecorderEditDocument], before: RecorderEditDocument)?

        init(seed: UInt64) {
            random = Seeded(state: seed)
            fails = random.chance(20)
            let start = random.second(0...40)
            let cuts = random.chance(40) ? [RecorderTimeline.Cut(start: start, end: start + random.second(1...15))] : []
            held = RecorderTrimDragTests.opened(cuts: cuts)
            plain = RecorderTrimDragTests.opened(cuts: cuts)
            held.sourceAsset = 1
        }

        mutating func run() -> String? {
            for _ in 0..<Int.random(in: 3...12, using: &random) {
                let closes = step()
                if let last = log.last, held.trimHold != nil,
                   ["undo", "redo", "lane", "play", "pause", "seek", "close"].contains(where: last.hasPrefix) {
                    return "still held after \(log)"
                }
                if held.document != plain.document { return "document differs after \(log)" }
                if random.chance(50) { finishBuilds() }
                if let wrong = wrongFrame() { return wrong + " after \(log)" }
                if closes { break }
            }
            log.append("idle")
            held.commitTrim()
            endDrag()
            settle()
            if let difference = difference(everything: !fails) { return difference + " after \(log)" }
            guard fails else { return nil }
            // One build that works is enough to be right again.
            let to = held.trim.start > 20 ? 5.0 : 40.0
            for model in [held, plain] { model.document.cuts = [] }
            held.setTrimStart(to)
            held.commitTrim()
            move(plain, start: true, to: to)
            settle()
            return difference(everything: false)
                ?? (held.player.currentItem?.asset.ranges == plain.player.currentItem?.asset.ranges
                    ? nil : "item differs after recovering from \(log)")
        }

        private var keepsNothing: Bool { held.document.keptRanges(duration: 60).isEmpty }

        private func difference(everything: Bool) -> String? {
            let pairs: [(String, Bool)] = [
                ("document", held.document == plain.document), ("saved file", held.saved == plain.saved),
                ("undo", held.undoStack == plain.undoStack), ("redo", held.redoStack == plain.redoStack)]
            if let wrong = pairs.first(where: { !$0.1 }) { return wrong.0 + " differs" }
            guard everything, !keepsNothing else { return nil }
            guard held.player.currentItem?.asset.ranges == held.document.keptRanges(duration: 60) else {
                return "the player's recording is not the document's"
            }
            let state = { (model: Model) in
                "\(model.player.currentItem?.asset.ranges ?? []) at \(model.player.time) label \(model.currentTime) "
                    + "of \(model.outputDuration) playing \(model.isPlaying) \(model.player.isRunning)"
            }
            return state(held) == state(plain) ? nil : "\(state(held)) is not \(state(plain))"
        }

        /// Held with nothing being built, the player shows the frame at the handle.
        private func wrongFrame() -> String? {
            guard held.trimHold != nil, held.compositionTask == nil, !fails, !keepsNothing,
                  abs(held.player.shown - held.sourceTime) > 0.01 else { return nil }
            let shown = RecorderTimeline.outputTime(forSource: held.player.shown, trim: held.trim, cuts: held.document.cuts)
            return shown.map { abs($0 - held.currentTime) < 0.01 } == true
                ? nil : "shows \(held.player.shown) for \(held.sourceTime)"
        }

        /// One mouse move as it is without a hold.
        private func move(_ model: Model, start: Bool, to seconds: Double) {
            var next = model.document
            if start {
                next.trimStart = seconds
                if next.trimEnd == 0 { next.trimEnd = 60 }
            } else {
                next.trimEnd = seconds
            }
            model.document = next.sanitized(duration: 60)
            model.seek(to: start ? model.trim.start : max(model.trim.start, model.trim.end - 0.05))
            RecorderTrimDragTests.settle(model)
        }

        private mutating func endDrag() {
            guard let drag else { return }
            self.drag = nil
            plain.undoStack = drag.undo
            plain.redoStack = drag.redo
            if plain.document != drag.before {
                plain.undoStack.append(drag.before)
                plain.redoStack = []
            }
        }

        /// Ends some of the builds, in any order.
        private mutating func finishBuilds() {
            RecorderTrimDragTests.turn()
            for _ in 0..<Int.random(in: 1...3, using: &random) where !Composition.waiting.isEmpty {
                let index = Int.random(in: 0..<Composition.waiting.count, using: &random)
                Composition.waiting.remove(at: index).resume(returning: !(fails && random.chance(50)))
                RecorderTrimDragTests.turn()
                RecorderTrimDragTests.turn()
            }
        }

        private func settle() {
            repeat {
                RecorderTrimDragTests.turn()
                let waiting = Composition.waiting
                Composition.waiting = []
                waiting.forEach { $0.resume(returning: true) }
            } while held.compositionTask != nil || !Composition.waiting.isEmpty
            RecorderTrimDragTests.settle(plain)
            held.player.tick()
            plain.player.tick()
        }

        private mutating func both(_ name: String, _ edit: (Model) -> Void) {
            log.append(name)
            edit(held)
            // An edit that changes nothing leaves the handle held.
            if held.trimHold == nil { endDrag() }
            edit(plain)
            RecorderTrimDragTests.settle(plain)
        }

        /// True when the editor was closed.
        private mutating func step() -> Bool {
            switch Int.random(in: 0..<19, using: &random) {
            case 0..<8:
                let start = random.chance(50)
                if drag == nil { drag = (plain.undoStack, plain.redoStack, plain.document) }
                for _ in 0..<Int.random(in: 1...4, using: &random) {
                    let rests = random.chance(20)
                    let to = rests ? (start ? held.trim.start : held.trim.end) : random.second(-5...65)
                    log.append("\(start ? "start" : "end") \(to)")
                    if start { held.setTrimStart(to) } else { held.setTrimEnd(to) }
                    move(plain, start: start, to: to)
                    if random.chance(40) { finishBuilds() }
                }
                if random.chance(65) {
                    log.append("release")
                    held.commitTrim()
                    endDrag()
                }
            case 8: both("undo") { $0.undo() }
            case 9: both("redo") { $0.redo() }
            case 10:
                let start = random.second(0...50)
                let length = random.second(1...20)
                both("cut \(start)+\(length)") {
                    $0.document.cuts = RecorderTimeline.normalized(
                        cuts: $0.document.cuts + [.init(start: start, end: start + length)], duration: 60)
                }
            case 11:
                let speed = random.chance(50) ? 2.0 : 1.5
                both("speed \(speed)") { $0.document.exportSpeed = speed }
            case 12:
                let look: RecorderEditDocument.Look = random.chance(50) ? .raw : .clean
                both("look") { $0.document = $0.document.applying(look) }
            case 13:
                let amount = 1.5 + random.second(0...2)
                both("lane drag") {
                    $0.beginInteraction()
                    var next = $0.document
                    next.zoomAmount = amount
                    $0.applyDuringInteraction(next)
                    $0.commitZoomEdit()
                }
            case 14: both("play") { $0.play() }
            case 15: both("pause or export") { $0.pause() }
            case 16:
                // A seek is lost to a build in flight, with or without a hold.
                if held.trimHold == nil { settle() }
                let to = random.second()
                both("seek \(to)") { $0.seek(to: to) }
            case 17:
                guard held.trimHold == nil, !fails, !keepsNothing else { break }
                settle()
                let seconds = random.second(0...30)
                both("watch \(seconds)") { $0.player.tick(after: seconds) }
            default:
                guard random.chance(20) else { break }
                both("close") { $0.pause() }
                return true
            }
            return false
        }
    }
}
