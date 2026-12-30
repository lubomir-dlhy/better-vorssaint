// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import CoreAudio
import Foundation

/// The mixer's own listener code against an audio system that has not answered
/// yet: whatever the main thread asks of it there, the whole app waits for.
enum MixerListenerTests {
    struct Listener: Hashable {
        let object: AudioObjectID
        let selector: AudioObjectPropertySelector
    }
    enum HAL {
        static var installed: Set<Listener> = []
        static var calls = 0
        static var refused: AudioObjectID?
        static func AddPropertyListener(_ object: AudioObjectID, _ address: UnsafePointer<AudioObjectPropertyAddress>,
                                        _ callback: AudioObjectPropertyListenerProc,
                                        _ client: UnsafeMutableRawPointer?) -> OSStatus {
            calls += 1
            guard object != refused else { return -1 }
            installed.insert(Listener(object: object, selector: address.pointee.mSelector))
            return noErr
        }
        @discardableResult
        static func RemovePropertyListener(_ object: AudioObjectID, _ address: UnsafePointer<AudioObjectPropertyAddress>,
                                           _ callback: AudioObjectPropertyListenerProc,
                                           _ client: UnsafeMutableRawPointer?) -> OSStatus {
            calls += 1
            installed.remove(Listener(object: object, selector: address.pointee.mSelector))
            return noErr
        }
    }
    final class Queue {
        var jobs: [() -> Void] = []
        func async(execute work: @escaping () -> Void) { jobs.append(work) }
        func run() { while !jobs.isEmpty { jobs.removeFirst()() } }
    }
    enum AppFeature {
        case mixer
        static var available = true
        var isAvailable: Bool { Self.available }
    }
    final class AirPlayRouteManager {
        static let shared = AirPlayRouteManager()
        func activate(_ changed: @escaping () -> Void) {}
    }
    struct Engine { let gainBox = MixerGainBox(1) }
    struct Builds { var pending: [String: Engine] = [:] }
    struct Recovery { func clearAll() {} }

    final class Mixer {
        typealias HAL = MixerListenerTests.HAL
        typealias AppFeature = MixerListenerTests.AppFeature
        typealias AirPlayRouteManager = MixerListenerTests.AirPlayRouteManager
        static let isSupported = true
        static let listenerCallback: AudioObjectPropertyListenerProc = { _, _, _, _ in noErr }
        var listenerClient: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }
        let halQueue = Queue()
        var globalListeners: [AudioObjectPropertySelector] = []
        var runningListeners: [AudioObjectID: Set<AudioObjectPropertySelector>] = [:]
        var listenerInstalled = false
        var processMonitoringEnabled = false
        var stopped = false
        var airPlayActive = false
        // Already observed, so the test never joins the real wake notifications.
        var wakeObserver: NSObjectProtocol? = NSObject()
        var engineRenderProgress: [String: Int] = [:]
        var engines: [String: Engine] = [:]
        var builds = Builds()
        var engineRecovery = Recovery()
        let apps: [Int] = []
        /// What was being listened to when each refresh got to read.
        var readsWith: [Set<Listener>] = []
        func publishHiddenApps() {}
        func removeOutputControlListeners() {}
        func reconcileEngines(with apps: [Int]) {}
        func scheduleEngineReconcile(after delay: Double) {}
        func refreshApps() { halQueue.async { self.readsWith.append(HAL.installed) } }
        func stopListening() {
            followProcesses([])
            removeGlobalListeners()
        }
    }

    static func run(_ suite: TestSuite) {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let devices = Set([kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice,
                           kAudioHardwarePropertyDefaultSystemOutputDevice]
            .map { Listener(object: system, selector: $0) })
        let processes = Listener(object: system, selector: kAudioHardwarePropertyProcessObjectList)
        func expected(_ objects: [AudioObjectID]) -> Set<Listener> {
            Set(objects.flatMap { object in
                [kAudioProcessPropertyIsRunningOutput, kAudioProcessPropertyIsRunning, kAudioProcessPropertyDevices]
                    .map { Listener(object: object, selector: $0) }
            })
        }
        func fresh(mixer available: Bool = true) -> Mixer {
            HAL.installed = []
            HAL.calls = 0
            HAL.refused = nil
            AppFeature.available = available
            return Mixer()
        }

        var mixer = fresh()
        mixer.start()
        suite.expect(HAL.calls == 0, "launching asks nothing of the audio system on the main thread, asked \(HAL.calls) times")
        mixer.halQueue.run()
        suite.expect(HAL.installed == devices.union([processes]), "the mixer listens to devices, defaults and processes")
        suite.expect(mixer.readsWith == [devices.union([processes])],
                     "the first refresh reads after its listeners are in place, so no change falls between")

        HAL.calls = 0
        mixer.followProcesses([10, 11, 12])
        suite.expect(HAL.calls == 0, "new audio processes ask nothing of the audio system on the main thread")
        mixer.halQueue.run()
        suite.expect(HAL.installed.subtracting(devices).subtracting([processes]) == expected([10, 11, 12]),
                     "every process is listened to")
        HAL.calls = 0
        mixer.followProcesses([10, 11, 12])
        mixer.halQueue.run()
        suite.expect(HAL.calls == 0, "an unchanged process list costs no call")
        HAL.refused = 13
        mixer.followProcesses([11, 13])
        mixer.halQueue.run()
        HAL.refused = nil
        mixer.followProcesses([11, 13])
        mixer.halQueue.run()
        suite.expect(HAL.installed.subtracting(devices).subtracting([processes]) == expected([11, 13]),
                     "a process that left is dropped and a refused listener is tried again")

        HAL.calls = 0
        mixer.stopListening()
        suite.expect(HAL.calls == 0, "switching the mixer off does not wait for the audio system")
        mixer.halQueue.run()
        suite.expect(HAL.installed.isEmpty && mixer.globalListeners.isEmpty && mixer.runningListeners.isEmpty,
                     "switching the mixer off leaves no listener behind")

        mixer = fresh(mixer: false)
        mixer.start()
        mixer.halQueue.run()
        suite.expect(HAL.installed == devices, "without the mixer no process is watched")

        // Starts, stops and process changes arrive in any order while the
        // audio system is stuck; the listeners must match the last request.
        var random = SystemRandomNumberGenerator()
        var wrong = 0
        for _ in 0..<2_000 {
            mixer = fresh()
            var wanted: Set<Listener> = []
            var on = false
            for _ in 0..<Int.random(in: 1...12, using: &random) {
                switch Int.random(in: 0..<4, using: &random) {
                case 0:
                    AppFeature.available = Bool.random(using: &random)
                    if !on { wanted = AppFeature.available ? devices.union([processes]) : devices }
                    mixer.start()
                    on = true
                case 1:
                    mixer.stopListening()
                    on = false
                    wanted = []
                case 2 where on:
                    let objects = (20..<26).map { AudioObjectID($0) }.filter { _ in Bool.random(using: &random) }
                    mixer.followProcesses(objects)
                    wanted = wanted.filter { $0.object == system }.union(expected(objects))
                default:
                    mixer.halQueue.run()
                }
            }
            mixer.halQueue.run()
            if HAL.installed != wanted { wrong += 1 }
        }
        suite.expect(wrong == 0, "listeners match the last request after any order of changes, \(wrong) of 2000 did not")
    }
}
