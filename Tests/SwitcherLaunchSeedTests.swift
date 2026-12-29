// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation

/// Runs the production start of the window history, recording which thread
/// asks the system for each running app's process number.
enum SwitcherLaunchSeedTests {
    final class App {
        static var reads: [Bool] = []
        private let pid: pid_t
        init(_ pid: pid_t) { self.pid = pid }
        var processIdentifier: pid_t {
            App.reads.append(Thread.isMainThread)
            return pid
        }
    }

    final class Workspace {
        static let shared = Workspace()
        static let didActivateApplicationNotification = Notification.Name("launch-seed-activated")
        static let didTerminateApplicationNotification = Notification.Name("launch-seed-terminated")
        let notificationCenter = NotificationCenter()
        var runningApplications: [App] = []
        var frontmostApplication: App?
    }

    class Tracker: NSObject {
        typealias NSWorkspace = SwitcherLaunchSeedTests.Workspace
        struct FocusHistory {
            var revision = 0
            mutating func activate(_ pid: pid_t) { revision += 1 }
        }
        let stateLock = NSLock()
        let lifecycleLock = NSLock()
        var started = false
        var recording = false
        var focusHistory = FocusHistory()
        var seedRunningApps: [App] = []
        var seeded: (running: Set<pid_t>, revision: Int)?
        /// Process numbers already read when the history's revision was taken.
        var readsBeforeRevision = 0
        var historyRevision: Int {
            readsBeforeRevision = App.reads.count
            return stateLock.withLock { focusHistory.revision }
        }

        static func allWindows() -> [CGWindowID] { [] }
        static func frontToBack() -> [CGWindowID] { [] }
        func promote(app pid: pid_t) {}
        func reconcile(existingWindows: Set<CGWindowID>, frontToBack: [CGWindowID],
                       running: Set<pid_t>, revision: Int) {
            seeded = (running, revision)
        }
        func startWatcher() {
            let done = DispatchSemaphore(value: 0)
            Thread.detachNewThread {
                self.seedFromWindowServer()
                done.signal()
            }
            done.wait()
        }
        @objc func appActivated(_ note: Notification) {}
        @objc func appTerminated(_ note: Notification) {}
    }

    static func run(_ suite: TestSuite) {
        suite.run("SwitcherLaunchSeed") {
            Workspace.shared.runningApplications = [App(11), App(12), App(13)]
            App.reads = []
            let tracker = Tracker()
            tracker.start()
            suite.expect(tracker.seeded?.running == [11, 12, 13], "the first history knows every running app")
            suite.expect(App.reads == [false, false, false],
                         "starting the history never asks for the running apps' process numbers on the main thread")
            suite.expect(tracker.readsBeforeRevision == 3,
                         "a focus change during those requests cannot make the first history look stale")
            Workspace.shared.notificationCenter.removeObserver(tracker)
        }
    }
}
