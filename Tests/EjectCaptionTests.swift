// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Combine
import Foundation

/// The real eject caption and its volume count against a disk that answers late.
enum EjectCaptionTests {
    enum Action { case ejectDisks }
    enum RunState { case running, failed, needsPermission }

    /// Stands in for the mounted volumes. Held volumes keep every reader waiting.
    enum Volumes {
        static let condition = NSCondition()
        static var held = false
        static var mounted: [URL] = []
        static var reads = 0
        static var mainReads = 0

        static func list() -> [URL] {
            condition.lock()
            defer { condition.unlock() }
            reads += 1
            if Thread.isMainThread { mainReads += 1 }
            let result = mounted
            condition.broadcast()
            let deadline = Date(timeIntervalSinceNow: Thread.isMainThread ? 0.2 : 5)
            while held, condition.wait(until: deadline) {}
            return result
        }

        static func change(_ body: () -> Void) {
            condition.lock()
            body()
            condition.broadcast()
            condition.unlock()
        }

        static func waitForReads(_ count: Int) -> Bool {
            condition.lock()
            defer { condition.unlock() }
            let deadline = Date(timeIntervalSinceNow: 5)
            while reads < count { if !condition.wait(until: deadline) { return false } }
            return true
        }
    }

    class ServiceState: ObservableObject {
        var state: RunState?
        func state(for action: Action) -> RunState? { state }
        static func ejectableVolumeURLs() -> [URL] { Volumes.list() }
    }

    struct QuickToggleFeatureStrings { let ejectCaption = "Ejects every external disk" }
    struct Localized {
        struct Strings {
            let diskEjecting = "Ejecting", diskEjectFailed = "Failed", diskNoExternal = "No external disk"
        }
        let s = Strings()
    }

    private static func settle(_ done: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }
        return done()
    }

    static func run(_ suite: TestSuite) {
        let service = Service()
        let row = Row(toggles: service)
        let disk = URL(fileURLWithPath: "/Volumes/Disk"), other = URL(fileURLWithPath: "/Volumes/Other")
        var publishes = 0
        let watch = service.objectWillChange.sink { publishes += 1 }
        defer { watch.cancel() }

        Volumes.change { Volumes.held = true }
        suite.expect(row.caption == "Ejects every external disk", "the row describes itself until the disks answer")
        service.refreshEjectableVolumeCount()
        suite.expect(Volumes.waitForReads(1), "showing the row counts the disks")

        // Drawn and refreshed repeatedly, with a disk plugged in, while the first count is stuck.
        for _ in 0..<5 {
            service.refreshEjectableVolumeCount()
            _ = row.caption
        }
        suite.expect(Volumes.mainReads == 0 && Volumes.reads == 1,
                     "neither drawing nor refreshing the row waits for a disk on the main thread")
        Volumes.change { Volumes.mounted = [disk]; Volumes.held = false }
        suite.expect(settle { Volumes.reads == 2 && service.ejectableVolumeCount == 1 },
                     "a disk plugged in during a stalled count is found by one more count")
        suite.expect(row.caption == "Ejects every external disk", "a disk that can leave keeps the description")

        publishes = 0
        service.refreshEjectableVolumeCount()
        _ = settle { Volumes.reads == 3 }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        suite.expect(publishes == 0, "an unchanged count does not redraw the row")

        for (mounted, caption) in [([], "No external disk"), ([disk, other], "Ejects every external disk"), ([], "No external disk")] {
            Volumes.change { Volumes.mounted = mounted }
            service.refreshEjectableVolumeCount()
            suite.expect(settle { service.ejectableVolumeCount == mounted.count } && row.caption == caption,
                         "\(mounted.count) external disks read \(caption)")
        }
        for (state, caption) in [(RunState.running, "Ejecting"), (.failed, "Failed"), (.needsPermission, "No external disk")] {
            service.state = state
            suite.expect(row.caption == caption, "the \(state) state reads \(caption)")
        }
        suite.expect(Volumes.mainReads == 0, "no count ran on the main thread")
    }
}
