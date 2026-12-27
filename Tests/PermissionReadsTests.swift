// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AVFoundation
import Foundation

/// The real permission refresh bodies against a system that answers late.
enum PermissionReadsTests {
    enum CameraPermissionState { case granted, denied, undetermined, unknown }
    typealias MicrophonePermissionState = CameraPermissionState

    enum AccessibilityScope {
        case missing, partial, granted
        static func current() -> Self { .granted }
    }

    /// Stands in for tccd. A held system keeps every question waiting.
    enum System {
        static let condition = NSCondition()
        static var held = false
        static var screen = false
        static var media: [AVMediaType: AVAuthorizationStatus] = [:]
        static var reads: [String: Int] = [:]
        static var mainReads = 0
        static var answerRequest: ((Bool) -> Void)?

        static func ask<T>(_ name: String, _ answer: () -> T) -> T {
            condition.lock()
            defer { condition.unlock() }
            reads[name, default: 0] += 1
            if Thread.isMainThread { mainReads += 1 }
            let result = answer()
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

        static var readCount: Int {
            condition.lock()
            defer { condition.unlock() }
            return reads.values.reduce(0, +)
        }

        static func waitForReads(_ count: Int) -> Bool {
            condition.lock()
            defer { condition.unlock() }
            let deadline = Date(timeIntervalSinceNow: 5)
            while reads.values.reduce(0, +) < count { if !condition.wait(until: deadline) { return false } }
            return true
        }
    }

    enum AVCaptureDevice {
        static func authorizationStatus(for type: AVMediaType) -> AVAuthorizationStatus {
            System.ask(type.rawValue) { System.media[type] ?? .notDetermined }
        }

        static func requestAccess(for type: AVMediaType, completionHandler: @escaping (Bool) -> Void) {
            System.answerRequest = completionHandler
        }
    }

    static func CGPreflightScreenCaptureAccess() -> Bool { System.ask("screen") { System.screen } }

    class Fixture {
        var accessibilityScope: AccessibilityScope = .missing
        var screenRecording = false { didSet { published += 1 } }
        var camera: CameraPermissionState = .unknown { didSet { published += 1 } }
        var microphone: MicrophonePermissionState = .unknown { didSet { published += 1 } }
        var published = 0
        var polls = 0
        func scheduleActivePermissionPolling() { polls += 1 }
    }

    private static func settle(_ done: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }
        return done()
    }

    static func run(_ suite: TestSuite) {
        let service = Service()
        func refresh() {
            service.refreshActivePermissions()
            service.refreshCameraPermission()
            service.refreshMicrophonePermission()
        }

        System.change { System.held = true; System.media = [.video: .denied, .audio: .notDetermined] }
        refresh()
        suite.expect(System.waitForReads(3), "a refresh asks about the screen, the camera and the microphone")
        suite.expect(System.mainReads == 0, "no permission check waits for the system on the main thread")
        suite.expect(settle { service.accessibilityScope == .granted } && service.published == 0,
                     "Accessibility is published while the other checks are still waiting")

        // Five more refreshes, and the grants land while the first is stuck.
        for _ in 0..<5 { refresh() }
        System.change {
            System.screen = true
            System.media = [.video: .authorized, .audio: .authorized]
            System.held = false
        }
        suite.expect(settle { service.screenRecording && service.camera == .granted && service.microphone == .granted },
                     "the latest answers are published once the system replies")
        suite.expect(service.published == 3 && System.reads.values.allSatisfy { $0 == 2 },
                     "refreshes during a stalled check collapse into one, and the old answers are dropped")
        suite.expect(service.polls == 7, "every published screen answer re-evaluates the polling interval, got \(service.polls)")

        for (status, state) in [(AVAuthorizationStatus.denied, CameraPermissionState.denied), (.restricted, .denied),
                                (.notDetermined, .undetermined), (.authorized, .granted)] {
            System.change { System.media = [.video: status, .audio: status] }
            refresh()
            _ = settle { service.camera == state && service.microphone == state }
            suite.expect(service.camera == state && service.microphone == state, "\(status.rawValue) maps to \(state)")
        }

        // The person allows the microphone while a check from before is stuck.
        System.change { System.held = true; System.reads = [:]; System.media[.audio] = .notDetermined }
        service.refreshMicrophonePermission()
        _ = System.waitForReads(1)
        var allowed = false
        service.microphone = .undetermined
        service.published = 0
        service.requestMicrophone { allowed = $0 }
        System.change { System.media[.audio] = .authorized }
        System.answerRequest?(true)
        suite.expect(settle { allowed } && service.microphone == .granted, "the request's own answer is published at once")
        System.change { System.held = false }
        suite.expect(settle { System.readCount == 2 }, "the request replaces the check that began before it")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        suite.expect(service.microphone == .granted && service.published == 1,
                     "a check from before the answer never overwrites it")
        suite.expect(System.mainReads == 0, "no later check ran on the main thread either")
    }
}
