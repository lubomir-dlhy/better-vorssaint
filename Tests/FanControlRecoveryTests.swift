// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Runs the helper's production watchdog and recovery methods against doubles.
/// It exercises session transitions without opening SMC or starting a timer.
enum FanControlRecoveryContract {
    enum ProcessInfo {
        static let processInfo = Clock()
        struct Clock {
            let systemUptime: TimeInterval = 100
            let thermalState: Foundation.ProcessInfo.ThermalState = .nominal
        }
    }

    typealias FanControlHardwareError = FanControlHardwareContract.FanControlHardwareError

    final class FanControlHardware {
        enum Failure: Error { case write }
        var failUpdate = false
        var restoreResults = [true]
        var updates: [Int] = []
        var restores = 0
        var checks = 0
        var isManual = true
        var controlIntact = true
        var request: FanControlCoolingRequest? = .init(level: 50, targets: [3_500, 3_500])
        var activeCoolingTargets: [Double] = []
        var failNextRPMRead = false
        var snapshotError: FanControlHardwareError?
        var writeError: FanControlHardwareError?
        var temperatures = [FanControlTemperatureReading(source: .cpuProximity, celsius: 60)]

        func validateAutomaticControl() throws {
            if isManual { throw FanControlHardwareError.alreadyControlled }
        }

        func coolingRequest(for configuration: FanControlConfiguration) throws -> FanControlCoolingRequest? {
            guard let request else { return nil }
            switch configuration.mode {
            case .system: return nil
            case .manual: return .init(level: configuration.manualLevel, targets: request.targets)
            case .curve: return temperatures.isEmpty ? nil : request
            }
        }

        func startCooling(_ request: FanControlCoolingRequest) throws -> [FanControlFanReading] {
            updates.append(request.level)
            if writeError == nil { isManual = true }
            if let writeError { throw writeError }
            if failUpdate { throw Failure.write }
            activeCoolingTargets = request.targets
            return []
        }

        func updateCooling(_ request: FanControlCoolingRequest) throws -> [FanControlFanReading] {
            updates.append(request.level)
            if let writeError { throw writeError }
            if failUpdate { throw Failure.write }
            activeCoolingTargets = request.targets
            isManual = true
            return []
        }

        func restoreAutomatic() -> Bool {
            restores += 1
            let succeeded = restoreResults.count > 1 ? restoreResults.removeFirst() : restoreResults[0]
            if succeeded {
                isManual = false
                activeCoolingTargets = []
            }
            return succeeded
        }

        func coolingIsIntact() -> Bool {
            checks += 1
            return controlIntact
        }

        func snapshot(isCooling: Bool, endsAt: Date?, stopReason: FanControlStopReason?,
                      coolingLevel: Int?, configuration: FanControlConfiguration?) throws -> FanControlSnapshot {
            if let snapshotError { throw snapshotError }
            if failNextRPMRead {
                failNextRPMRead = false
                throw FanControlHardwareError.operationFailed
            }
            let fan = FanControlFanReading(index: 0, actualRPM: 1_800, minimumRPM: 1_200,
                                           maximumRPM: 5_800, targetRPM: 1_800, isManuallyControlled: isManual)
            return FanControlSnapshot(fans: [fan], isCooling: isCooling, endsAt: endsAt, stopReason: stopReason,
                                      coolingLevel: coolingLevel, configuration: configuration,
                                      temperatures: temperatures)
        }
    }

    final class Ownership {
        var isHeld = true
        var marker = true
        var canRemoveMarker = true
        var canAcquire = true
        func acquire() -> Bool {
            guard canAcquire else { return false }
            isHeld = true
            return true
        }
        func markerExists() -> Bool { marker }
        func createMarker() -> Bool { marker = true; return true }
        func removeMarker() -> Bool {
            if canRemoveMarker { marker = false }
            return canRemoveMarker
        }
        func release() { isHeld = false }
    }

    final class Timer {
        var cancelled = false
        func cancel() { cancelled = true }
    }

    struct ImmediateQueue {
        func async(_ work: () -> Void) { work() }
    }

    /// Accepts the helper's `Logger` interpolations, privacy included, and
    /// keeps the rendered text so a test can read why a session ended.
    struct LogMessage: ExpressibleByStringInterpolation {
        enum Privacy { case `public`, `private` }
        struct StringInterpolation: StringInterpolationProtocol {
            var text = ""
            init(literalCapacity: Int, interpolationCount: Int) {}
            mutating func appendLiteral(_ literal: String) { text += literal }
            mutating func appendInterpolation<Value>(_ value: Value, privacy: Privacy = .private) {
                text += "\(value)"
            }
        }
        let text: String
        init(stringLiteral value: String) { text = value }
        init(stringInterpolation: StringInterpolation) { text = stringInterpolation.text }
    }

    final class Log {
        var notices: [String] = []
        var errors: [String] = []
        func info(_ message: LogMessage) {}
        func notice(_ message: LogMessage) { notices.append(message.text) }
        func error(_ message: LogMessage) { errors.append(message.text) }
    }

    class Fixture {
        let log = Log()
        let queue = ImmediateQueue()
        var connectionCount = 1
        let ownership = Ownership()
        var hardware: FanControlHardware? = FanControlHardware()
        var owner: UUID? = UUID()
        var unregisterSession: UUID?
        var isCooling = true
        var isRecovering = false
        var endsAt: Date?
        var endsAtUptime: TimeInterval?
        var lastHeartbeatUptime: TimeInterval = 100
        var verificationFailures = 0
        var temperatureFailures = 0
        var lastStopReason: FanControlStopReason?
        var coolingLevel: Int? = 0
        var activeConfiguration: FanControlConfiguration? = .curve([FanControlConfiguration.defaultCurve])
        var timer: Timer? = Timer()
        var exitChecks = 0
        func startWatchdog() {
            if timer == nil { timer = Timer() }
        }
        func scheduleExitIfIdle() { exitChecks += 1 }
    }

    private static func checkRestoreCapability(_ suite: TestSuite) {
        struct LegacyResponse: Decodable {
            let succeeded: Bool
            let snapshot: FanControlSnapshot
            let error: FanControlErrorCode?
        }

        let legacyData = Data(#"{"succeeded":true,"snapshot":{"fans":[],"isCooling":true}}"#.utf8)
        let fromLegacyHelper = FanControlIPC.decode(legacyData)
        suite.expect(fromLegacyHelper?.snapshot.isCooling == true && fromLegacyHelper?.supportsOwnedRestore == nil
                        && fromLegacyHelper?.localStopReason == nil,
                     "an active reply from an older helper grants no owner-checked restore")

        let controller = Controller()
        let owner = UUID()
        controller.owner = owner
        let accepted = controller.applyConfiguration(session: owner, configuration: .manual(level: 65), duration: nil)
        let data = FanControlIPC.encode(accepted)
        let legacyClient = try? JSONDecoder().decode(LegacyResponse.self, from: data)
        suite.expect(FanControlIPC.decode(data)?.supportsOwnedRestore == true && legacyClient?.succeeded == true
                        && legacyClient?.snapshot == accepted.snapshot && legacyClient?.error == nil,
                     "an accepted Apply advertises the owner check while older clients still decode the same result")
    }

    private static func checkApplyStopReason(_ suite: TestSuite) {
        let controller = Controller()
        let owner = UUID()
        controller.owner = owner
        controller.hardware?.failUpdate = true
        let manual = FanControlConfiguration.manual(level: 65)
        let update = controller.applyConfiguration(session: owner, configuration: manual, duration: nil)
        suite.expect(update.error == .controlFailed && update.localStopReason == .hardwareChanged
                        && update.snapshot.stopReason == .hardwareChanged && !controller.isCooling,
                     "a failed update reports the stop it caused in its own session")

        controller.hardware?.restoreResults = [false]
        let start = controller.applyConfiguration(session: owner, configuration: manual, duration: nil)
        let other = controller.applyConfiguration(session: UUID(), configuration: manual, duration: nil)
        suite.expect(start.error == .controlFailed && start.snapshot.stopReason == .recovery
                        && start.localStopReason == .recovery && controller.isRecovering,
                     "a partial first write whose rollback fails reports its own recovery")
        suite.expect(other.error == .controlFailed && other.snapshot.stopReason == .recovery
                        && other.localStopReason == nil && controller.statusResponse().localStopReason == nil,
                     "an Apply during another client's recovery and a status read carry only the global reason")
    }

    static func run(_ suite: TestSuite) {
        checkRestoreCapability(suite)
        checkApplyStopReason(suite)
        for pendingMarker in [false, true] {
            let idle = Controller()
            idle.isCooling = false
            idle.owner = nil
            idle.ownership.isHeld = false
            idle.ownership.canAcquire = pendingMarker
            idle.ownership.marker = pendingMarker
            var error: FanControlErrorCode?
            idle.prepareForUnregister(session: UUID()) { error = FanControlIPC.decode($0)?.error }
            suite.expect(error == (pendingMarker ? .controlFailed : .alreadyControlled) && idle.unregisterSession == nil
                            && !idle.ownership.isHeld && idle.hardware?.restores == 0,
                         "a shared lock held elsewhere or an abandoned marker prevents a removal reservation without writes")
        }
        let healthy = Controller()
        let healthyOwner = healthy.owner
        healthy.watchdogTick()
        suite.expect(healthy.hardware?.updates == [50] && healthy.coolingLevel == 50
                        && healthy.isCooling && !healthy.isRecovering
                        && healthy.owner == healthyOwner && healthy.ownership.marker
                        && healthy.hardware?.restores == 0 && healthy.timer != nil,
                     "a successful sensor write keeps the active session and ownership")
        healthy.watchdogTick()
        suite.expect(healthy.hardware?.updates == [50] && healthy.hardware?.checks == 1,
                     "unchanged sensor targets verify control without rewriting the fans")
        healthy.hardware?.request = .init(level: 50, targets: [3_600, 3_600])
        healthy.watchdogTick()
        suite.expect(healthy.hardware?.updates == [50, 50]
                        && healthy.hardware?.activeCoolingTargets == [3_600, 3_600],
                     "a ramped target at the same cooling level is still written")

        let failed = Controller()
        failed.hardware?.failUpdate = true
        let failedTimer = failed.timer
        failed.watchdogTick()
        suite.expect(failed.isCooling && failed.verificationFailures == 1
                        && failed.hardware?.restores == 0,
                     "a failed sensor write counts as a verification failure and retries")
        failed.watchdogTick()
        failed.watchdogTick()
        suite.expect(failed.hardware?.updates == [50, 50, 50] && failed.hardware?.restores == 1
                        && failed.hardware?.isManual == false && !failed.isCooling
                        && !failed.isRecovering && failed.owner == nil
                        && failed.activeConfiguration == nil && failed.coolingLevel == nil
                        && !failed.ownership.marker && !failed.ownership.isHeld
                        && failed.lastStopReason == .hardwareChanged
                        && failedTimer?.cancelled == true && failed.timer == nil,
                     "repeated failed sensor writes restore firmware control at the verification limit")
        suite.expect(failed.log.notices.last?.hasSuffix("hardwareChanged") == true,
                     "the reason the session ended reaches the log")
        failed.hardware?.failUpdate = false
        failed.watchdogTick()
        suite.expect(failed.hardware?.updates == [50, 50, 50] && failed.hardware?.restores == 1,
                     "a later tick cannot restart manual control after the watchdog restored firmware")

        let transientWrite = Controller()
        transientWrite.hardware?.failUpdate = true
        transientWrite.watchdogTick()
        transientWrite.hardware?.failUpdate = false
        transientWrite.watchdogTick()
        suite.expect(transientWrite.isCooling && transientWrite.verificationFailures == 0
                        && transientWrite.hardware?.restores == 0
                        && transientWrite.hardware?.activeCoolingTargets == [3_500, 3_500],
                     "one transient write failure recovers on the next tick without dropping control")

        let missingSensor = Controller()
        missingSensor.hardware?.request = nil
        missingSensor.watchdogTick()
        missingSensor.watchdogTick()
        suite.expect(missingSensor.isCooling && missingSensor.temperatureFailures == 2,
                     "a briefly missing sensor keeps control within the temperature tolerance")
        missingSensor.watchdogTick()
        suite.expect(!missingSensor.isCooling && missingSensor.hardware?.restores == 1
                        && missingSensor.lastStopReason == .temperatureUnavailable,
                     "a sensor that stays unavailable returns the fans to firmware control")

        let manualFloor = Controller()
        manualFloor.activeConfiguration = .manual(level: 50)
        manualFloor.coolingLevel = 25
        manualFloor.watchdogTick()
        suite.expect(manualFloor.hardware?.updates == [50] && manualFloor.coolingLevel == 50,
                     "the watchdog re-evaluates a fixed speed, so the chip floor can move it")
        manualFloor.hardware?.request = nil
        for _ in 0..<FanControlPolicy.temperatureFailureLimit { manualFloor.watchdogTick() }
        suite.expect(!manualFloor.isCooling && manualFloor.lastStopReason == .temperatureUnavailable,
                     "a fixed speed returns to firmware control when chip readings stay unavailable")

        let recovering = Controller()
        recovering.hardware?.failUpdate = true
        recovering.hardware?.restoreResults = [false, false, true]
        recovering.watchdogTick()
        recovering.watchdogTick()
        recovering.watchdogTick()
        suite.expect(recovering.isRecovering && !recovering.isCooling
                        && recovering.owner == nil && recovering.activeConfiguration == nil
                        && recovering.coolingLevel == nil && recovering.ownership.isHeld
                        && recovering.ownership.marker && recovering.timer != nil
                        && recovering.lastStopReason == .hardwareChanged
                        && recovering.log.errors.last?.hasSuffix("hardwareChanged") == true,
                     "failed restoration retains the marker and watchdog but ends manual control ownership")
        recovering.hardware?.failUpdate = false
        recovering.watchdogTick()
        suite.expect(recovering.hardware?.updates == [50, 50, 50] && recovering.hardware?.restores == 2
                        && recovering.isRecovering && recovering.ownership.marker,
                     "recovery retries automatic mode without reapplying the curve")
        recovering.watchdogTick()
        suite.expect(recovering.hardware?.updates == [50, 50, 50] && recovering.hardware?.restores == 3
                        && recovering.hardware?.isManual == false && !recovering.isRecovering
                        && !recovering.ownership.marker && !recovering.ownership.isHeld
                        && recovering.timer == nil && recovering.exitChecks == 1
                        && recovering.lastStopReason == .hardwareChanged
                        && recovering.log.notices.last?.hasSuffix("hardwareChanged") == true,
                     "successful automatic recovery releases ownership and stops retrying")

        let requested = Controller()
        requested.hardware?.restoreResults = [false, true]
        _ = requested.performRestore(reason: nil)
        requested.watchdogTick()
        suite.expect(!requested.isRecovering && requested.lastStopReason == nil
                        && requested.log.notices.last?.hasSuffix("requested") == true,
                     "an explicit restore retains its requested reason across recovery")

        let markerFailure = Controller()
        markerFailure.hardware?.controlIntact = false
        markerFailure.activeConfiguration = .manual(level: 50)
        markerFailure.coolingLevel = 50
        markerFailure.hardware?.activeCoolingTargets = [3_500, 3_500]
        markerFailure.ownership.canRemoveMarker = false
        markerFailure.watchdogTick()
        markerFailure.watchdogTick()
        markerFailure.watchdogTick()
        suite.expect(markerFailure.hardware?.isManual == false && markerFailure.isRecovering
                        && !markerFailure.isCooling && markerFailure.ownership.marker,
                     "a failed marker removal stays in recovery even after the fans return to automatic")
        markerFailure.ownership.canRemoveMarker = true
        markerFailure.watchdogTick()
        suite.expect(markerFailure.hardware?.updates.isEmpty == true && !markerFailure.isRecovering
                        && !markerFailure.ownership.marker,
                     "marker cleanup retries never restart manual control")

        let transientRead = Controller()
        transientRead.activeConfiguration = .manual(level: 50)
        transientRead.coolingLevel = 50
        transientRead.hardware?.activeCoolingTargets = [3_500, 3_500]
        transientRead.hardware?.controlIntact = false
        transientRead.watchdogTick()
        suite.expect(transientRead.isCooling && transientRead.verificationFailures == 1
                        && transientRead.hardware?.restores == 0,
                     "a read-only verification failure retains the existing watchdog tolerance")
        transientRead.hardware?.controlIntact = true
        transientRead.watchdogTick()
        suite.expect(transientRead.isCooling && transientRead.verificationFailures == 0
                        && transientRead.hardware?.restores == 0,
                     "healthy verification clears a transient read failure without stopping cooling")
    }
}
