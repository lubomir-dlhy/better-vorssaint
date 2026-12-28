// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreAudio
import Foundation

/// The mixer's own volume listener code after a wake, against an audio system
/// that has not answered yet.
enum MixerWakeListenerTests {
    struct Listener: Hashable {
        let device: AudioObjectID
        let selector: AudioObjectPropertySelector
    }
    enum HAL {
        static var installed: Set<Listener> = []
        static var removals = 0
        static func HasProperty(_ device: AudioObjectID, _ address: UnsafePointer<AudioObjectPropertyAddress>) -> Bool { true }
        static func AddPropertyListener(_ device: AudioObjectID, _ address: UnsafePointer<AudioObjectPropertyAddress>,
                                        _ callback: AudioObjectPropertyListenerProc,
                                        _ client: UnsafeMutableRawPointer?) -> OSStatus {
            installed.insert(Listener(device: device, selector: address.pointee.mSelector))
            return noErr
        }
        @discardableResult
        static func RemovePropertyListener(_ device: AudioObjectID, _ address: UnsafePointer<AudioObjectPropertyAddress>,
                                           _ callback: AudioObjectPropertyListenerProc,
                                           _ client: UnsafeMutableRawPointer?) -> OSStatus {
            removals += 1
            installed.remove(Listener(device: device, selector: address.pointee.mSelector))
            return noErr
        }
    }
    final class Queue {
        var jobs: [() -> Void] = []
        func async(execute work: @escaping () -> Void) { jobs.append(work) }
        func runOne() { if !jobs.isEmpty { jobs.removeFirst()() } }
    }
    enum Result { case superseded }
    struct Adjustment { let completion: (Result) -> Void }

    class Fixture {
        typealias HAL = MixerWakeListenerTests.HAL
        static let outputControlListenerCallback: AudioObjectPropertyListenerProc = { _, _, _, _ in noErr }
        var listenerClient: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }
        let halQueue = Queue(), main = Queue()
        var refresh = MixerRefreshCoordinator()
        var outputControlDeviceID: AudioObjectID?
        var outputControlListenerAddresses: [AudioObjectPropertyAddress] = []
        var outputControlRefreshGeneration = 0
        let outputControlLock = NSLock()
        var outputControlLifetime = UUID()
        var volumeStepsNeedNativeKeys = false
        var outputStepReadInFlight = false
        var pendingOutputAdjustment: Adjustment?
        func settleQueuedOutputSteps(result: Result) {}
        func applyOutputControls(volume: Double?, muted: Bool?) {}
        func cancelUnobservedNativeKeyRead() {}
        let coreAudioOutputVolume: Double? = nil, coreAudioOutputMuted: Bool? = nil
    }

    static func run(_ suite: TestSuite) {
        func expected(_ device: AudioObjectID) -> Set<Listener> {
            Set((Mixer.outputVolumeSelectors + [kAudioDevicePropertyMute]).map { Listener(device: device, selector: $0) })
        }
        var system: AudioObjectID = 7
        /// A refresh reads on the audio queue and publishes on the main thread.
        func refresh(_ mixer: Mixer) {
            guard let pass = mixer.refresh.begin() else { return }
            mixer.halQueue.async {
                let device = system
                mixer.main.async {
                    guard mixer.refresh.finish(pass) else { return }
                    let again = mixer.refresh.takeRepeatRequest()
                    mixer.applyOutputControlSnapshot(device: device, nativeVolumeSteps: false, volume: nil, muted: nil)
                    if again { refresh(mixer) }
                }
            }
        }
        func drain(_ mixer: Mixer) {
            while !mixer.halQueue.jobs.isEmpty || !mixer.main.jobs.isEmpty { mixer.halQueue.runOne(); mixer.main.runOne() }
        }
        func wake(_ mixer: Mixer) { mixer.removeOutputControlListeners(); refresh(mixer) }

        let mixer = Mixer()
        refresh(mixer)
        drain(mixer)
        suite.expect(HAL.installed == expected(7), "the output's volume and mute are listened to")

        // The output came back from the sleep without its registrations.
        HAL.installed = []
        wake(mixer)
        suite.expect(HAL.removals == 0, "a wake does not wait for the audio system on the main thread")
        suite.expect(mixer.outputControlListenerDevice == nil, "a wake forgets the old registrations at once")
        drain(mixer)
        suite.expect(HAL.installed == expected(7) && mixer.outputControlListenerDevice == 7,
                     "the refresh after a wake listens again, removal first")

        // Wakes, refreshes and output changes land in any order while the queues are at any point.
        var random = SystemRandomNumberGenerator()
        var wrong = 0
        for _ in 0..<2_000 {
            HAL.installed = []
            let mixer = Mixer()
            for _ in 0..<Int.random(in: 1...20, using: &random) {
                switch Int.random(in: 0..<6, using: &random) {
                case 0: wake(mixer)
                case 1: refresh(mixer)
                case 2: system = AudioObjectID.random(in: 7...9, using: &random); refresh(mixer)
                case 3: mixer.main.runOne()
                default: mixer.halQueue.runOne()
                }
            }
            refresh(mixer)
            drain(mixer)
            if HAL.installed != expected(system) || mixer.outputControlListenerDevice != system { wrong += 1 }
        }
        suite.expect(wrong == 0, "only the current output is listened to after any order of events, \(wrong) of 2000 were not")
    }
}
