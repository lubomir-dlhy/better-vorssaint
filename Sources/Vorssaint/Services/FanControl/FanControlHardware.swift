// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation
import os

private let fanControlHardwareLog = Logger(
    subsystem: FanControlIdentifiers.helperID,
    category: "FanControlHardware"
)

enum FanControlHardwareError: Error {
    case noFans
    case unsupported
    case alreadyControlled
    case operationFailed
}

/// The only SMC write policy used by Fan Control. It discovers the keys the
/// hardware actually exposes, accepts only sane reported bounds, and writes
/// only a validated cooling level or automatic mode. There is no arbitrary key
/// or RPM entry point.
final class FanControlHardware {
    private struct TelemetryFan {
        let index: Int
        let actual: SMCClient.Key
    }

    private struct Fan {
        let index: Int
        let actual: SMCClient.Key
        let minimum: SMCClient.Key
        let maximum: SMCClient.Key
        let target: SMCClient.Key
        let mode: SMCClient.Key
        let minimumRPM: Double
        let maximumRPM: Double
    }

    private struct TemperatureKeys {
        let cpu: [SMCClient.Key]
        let gpu: [SMCClient.Key]
        let hardware: [SMCClient.Key]
    }

    private var client: SMCClient
    private var controlledFans: [Fan]?
    private var telemetryFans: [TelemetryFan]?
    private var cachedForceTestKey: SMCClient.Key?
    private var didDiscoverForceTestKey = false
    private var activeTargets: [Double] = []
    var activeCoolingTargets: [Double] { activeTargets }
    private var safetyLevel = FanControlPolicy.minimumCoolingLevel
    private var temperatureKeys: TemperatureKeys?
    private let temperaturePlatform = TemperatureSensorSelector.currentPlatform()

    init?() {
        guard let client = SMCClient() else { return nil }
        self.client = client
    }

    /// AppleSMC can leave an existing user-client connection answering with
    /// stale, but otherwise valid-looking, sensor values after display sleep
    /// or a closed-lid session. Reopen the connection and discard every key
    /// handle derived from it before the controller samples or writes again.
    func reopenAfterWake() -> Bool {
        guard let refreshedClient = SMCClient() else { return false }
        client = refreshedClient
        controlledFans = nil
        telemetryFans = nil
        cachedForceTestKey = nil
        didDiscoverForceTestKey = false
        temperatureKeys = nil
        activeTargets.removeAll()
        safetyLevel = FanControlPolicy.minimumCoolingLevel
        return true
    }

    func readOnlySnapshot() throws -> FanControlSnapshot {
        let result = try snapshot(isCooling: false, endsAt: nil, stopReason: nil)
        if let forceTest = forceTestKey(), try byteValue(forceTest) != 0 {
            throw FanControlHardwareError.alreadyControlled
        }
        return result
    }

    func telemetrySnapshot() throws -> FanControlSnapshot {
        let fans = try discoverTelemetryFans()
        guard let speeds = FanControlPolicy.telemetryReadings(
            expectedCount: fans.count,
            readings: fans.map { client.readValue($0.actual) }
        ) else {
            throw FanControlHardwareError.operationFailed
        }
        let readings = zip(fans, speeds).map { fan, actual in
            FanControlFanReading(index: fan.index,
                                    actualRPM: actual,
                                    minimumRPM: 0,
                                    maximumRPM: 0,
                                    targetRPM: 0,
                                    isManuallyControlled: false)
        }
        let temperatures = readTemperatures()
        return FanControlSnapshot(fans: readings, isCooling: false,
                                  endsAt: nil, stopReason: nil,
                                  coolingLevel: nil,
                                  configuration: nil,
                                  temperatures: temperatures.readings,
                                  sensors: readHardwareTemperatures(),
                                  gpuPoweredDown: temperatures.gpuPoweredDown)
    }

    func coolingRequest(for configuration: FanControlConfiguration) throws
        -> FanControlCoolingRequest? {
        let fans = try discoverControlledFans()
        switch configuration.mode {
        case .system:
            return nil
        case .manual:
            let level = configuration.manualLevel
            let targets = fans.compactMap {
                FanControlPolicy.coolingTargetRPM(minimum: $0.minimumRPM,
                                                  maximum: $0.maximumRPM,
                                                  level: level)
            }
            guard targets.count == fans.count else { return nil }
            let request = FanControlCoolingRequest(level: level, targets: targets)
            // Nothing can raise full speed, so it needs no chip reading.
            guard level < FanControlPolicy.maximumCoolingLevel else { return request }
            return applyingSafetyFloor(to: request, fans: fans,
                                       temperatures: readTemperatures().readings)
        case .curve:
            guard FanControlPolicy.validCurves(configuration.curves),
                  let curve = configuration.curves.first,
                  let start = curve.points.first?.temperature,
                  let maximum = curve.points.last?.temperature else { return nil }
            let sample = readTemperatures()
            let gpuIdleReading = curve.sensor == .hottestGPU && sample.gpuPoweredDown
                ? FanControlTemperatureReading(source: .hottestGPU,
                                               celsius: TemperatureSensorSelector.minimumChipTemperature)
                : nil
            guard let reading = sample.readings.first(where: { $0.source == curve.sensor })
                    ?? gpuIdleReading,
                  let level = FanControlPolicy.curveCoolingLevel(
                    curves: configuration.curves,
                    temperatures: sample.readings,
                    gpuPoweredDown: sample.gpuPoweredDown
                  ) else { return nil }
            let previousTargets: [Double] = activeTargets.count == fans.count
                ? activeTargets
                : fans.map { client.readValue($0.actual) ?? $0.minimumRPM }
            let wholeTemperature = Int(reading.celsius.rounded(.towardZero))
            let targets = zip(fans, previousTargets).compactMap { pair -> Double? in
                let (fan, current) = pair
                guard let desired = FanControlPolicy.sensorBasedTargetRPM(
                    minimum: fan.minimumRPM,
                    maximum: fan.maximumRPM,
                    startTemperature: start,
                    maximumTemperature: maximum,
                    temperature: reading.celsius
                ) else { return nil }
                guard wholeTemperature > start, wholeTemperature < maximum,
                      let limit = FanControlPolicy.sensorBasedRampLimitRPM(
                        minimum: fan.minimumRPM,
                        maximum: fan.maximumRPM,
                        startTemperature: start,
                        maximumTemperature: maximum
                      ) else { return desired }
                return FanControlPolicy.rampedSensorBasedTargetRPM(
                    current: min(fan.maximumRPM, max(fan.minimumRPM, current)),
                    desired: desired,
                    limit: limit
                )
            }
            guard targets.count == fans.count else { return nil }
            return applyingSafetyFloor(
                to: FanControlCoolingRequest(level: level, targets: targets),
                fans: fans, temperatures: sample.readings
            )
        }
    }

    private func applyingSafetyFloor(
        to request: FanControlCoolingRequest, fans: [Fan],
        temperatures: [FanControlTemperatureReading]
    ) -> FanControlCoolingRequest? {
        guard let floor = FanControlPolicy.safetyFloorLevel(
            temperatures: temperatures, previousLevel: safetyLevel
        ) else { return nil }
        let targets = zip(fans, request.targets).compactMap { fan, target in
            FanControlPolicy.coolingTargetRPM(minimum: fan.minimumRPM,
                                              maximum: fan.maximumRPM,
                                              level: floor).map { max(target, $0) }
        }
        guard targets.count == fans.count else { return nil }
        safetyLevel = floor
        return FanControlCoolingRequest(level: max(request.level, floor), targets: targets)
    }

    func startCooling(_ request: FanControlCoolingRequest) throws -> [FanControlFanReading] {
        let fans = try discoverControlledFans()
        guard try fans.allSatisfy({ try FanControlPolicy.isAutomaticMode(modeValue($0.mode)) }) else {
            throw FanControlHardwareError.alreadyControlled
        }
        if let forceTest = forceTestKey(), try byteValue(forceTest) != 0 {
            throw FanControlHardwareError.alreadyControlled
        }

        guard FanControlPolicy.validCoolingLevel(request.level),
              request.targets.count == fans.count,
              zip(fans, request.targets).allSatisfy({ fan, target in
                  target.isFinite && target >= fan.minimumRPM && target <= fan.maximumRPM
              }) else { throw FanControlHardwareError.operationFailed }
        let targets = request.targets

        // Engage and verify manual mode before writing a target. In particular,
        // M5 firmware may accept F*md while rejecting an immediately adjacent
        // F*Tg write (or returning an error even though the target was applied).
        // A target failure must not turn a successful direct-mode transition
        // into an Ftst requirement because Ftst is absent on known M5 hardware.
        var manualModeReady = true
        for fan in fans {
            if !setMode(1, for: fan, attempts: 3) { manualModeReady = false }
        }

        if !manualModeReady {
            guard let forceTest = forceTestKey(), setByte(1, for: forceTest, attempts: 20) else {
                fanControlHardwareLog.error("Manual mode rejected and Ftst is unavailable")
                throw FanControlHardwareError.operationFailed
            }
            // M3/M4 thermal management can take several seconds to yield after
            // Ftst is set. Match the established Apple-silicon implementations:
            // wait, retry the mode transition, then write the target.
            Thread.sleep(forTimeInterval: 3)
            for fan in fans {
                let deadline = ProcessInfo.processInfo.systemUptime + 30
                guard setMode(1, for: fan, untilUptime: deadline) else {
                    fanControlHardwareLog.error(
                        "Manual mode verification failed for fan \(fan.index, privacy: .public) after Ftst"
                    )
                    throw FanControlHardwareError.operationFailed
                }
            }
        }

        for (fan, target) in zip(fans, targets) {
            guard setValue(target, for: fan.target, attempts: 10) else {
                fanControlHardwareLog.error(
                    "Target RPM verification failed for fan \(fan.index, privacy: .public)"
                )
                throw FanControlHardwareError.operationFailed
            }
        }
        guard verifyCooling(fans, targets: targets) else {
            fanControlHardwareLog.error("Final fan-control verification failed")
            throw FanControlHardwareError.operationFailed
        }
        activeTargets = targets
        return try readings(for: fans)
    }

    func updateCooling(_ request: FanControlCoolingRequest) throws -> [FanControlFanReading] {
        let fans = try discoverControlledFans()
        guard FanControlPolicy.validCoolingLevel(request.level),
              activeTargets.count == fans.count,
              request.targets.count == fans.count,
              fans.allSatisfy({ (try? modeValue($0.mode)) == 1 }) else {
            throw FanControlHardwareError.operationFailed
        }
        guard zip(fans, request.targets).allSatisfy({ fan, target in
            target.isFinite && target >= fan.minimumRPM && target <= fan.maximumRPM
        }) else { throw FanControlHardwareError.operationFailed }
        let targets = request.targets
        for (fan, target) in zip(fans, targets) {
            guard setValue(target, for: fan.target, attempts: 10) else {
                throw FanControlHardwareError.operationFailed
            }
        }
        guard verifyCooling(fans, targets: targets) else {
            throw FanControlHardwareError.operationFailed
        }
        activeTargets = targets
        return try readings(for: fans)
    }

    func validateAutomaticControl() throws {
        let fans = try discoverControlledFans()
        guard try fans.allSatisfy({ try FanControlPolicy.isAutomaticMode(modeValue($0.mode)) }) else {
            throw FanControlHardwareError.alreadyControlled
        }
        if let forceTest = forceTestKey() {
            guard try byteValue(forceTest) == 0 else {
                throw FanControlHardwareError.alreadyControlled
            }
        }
    }

    /// Best effort across every discovered fan. Returning false keeps the
    /// helper's recovery marker in place so its watchdog continues retrying.
    func restoreAutomatic() -> Bool {
        guard let fans = try? discoverControlledFans() else { return false }
        for fan in fans {
            // Preserve the last safe target if firmware rejects the mode change.
            _ = setMode(0, for: fan, attempts: 20)
        }
        if let forceTest = forceTestKey() {
            _ = setByte(0, for: forceTest, attempts: 20)
        }
        let automatic = fans.allSatisfy { fan in
            (try? modeValue(fan.mode)).map(FanControlPolicy.isAutomaticMode) == true
        }
        let forceTestOff = forceTestKey().map { (try? byteValue($0)) == 0 } ?? true
        if automatic && forceTestOff {
            activeTargets.removeAll()
            safetyLevel = FanControlPolicy.minimumCoolingLevel
        }
        return automatic && forceTestOff
    }

    func snapshot(isCooling: Bool, endsAt: Date?,
                  stopReason: FanControlStopReason?,
                  coolingLevel: Int? = nil,
                  configuration: FanControlConfiguration? = nil) throws -> FanControlSnapshot {
        let fans = try discoverControlledFans()
        let fanReadings = try readings(for: fans)
        let temperatures = readTemperatures()
        return FanControlSnapshot(fans: fanReadings,
                                  isCooling: isCooling,
                                  endsAt: endsAt,
                                  stopReason: stopReason,
                                  coolingLevel: coolingLevel,
                                  configuration: configuration,
                                  temperatures: temperatures.readings,
                                  sensors: readHardwareTemperatures(),
                                  gpuPoweredDown: temperatures.gpuPoweredDown)
    }

    func coolingIsIntact() -> Bool {
        guard let fans = try? discoverControlledFans() else { return false }
        return verifyCooling(fans, targets: activeTargets)
    }

    func readTemperatures() -> FanControlTemperatureSample {
        let keys = discoverTemperatureKeys()
        let cpuReadings = temperatureReadings(keys.cpu)
        let gpuReadings = keys.gpu.map { (key: $0.name, value: client.readValue($0)) }
        let hardwareReadings = rawHardwareTemperatures()
        var readings = FanControlPolicy.aggregatedTemperatures(
            cpuReadings: cpuReadings,
            gpuReadings: gpuReadings.compactMap(\.value),
            platform: temperaturePlatform
        )
        readings = FanControlPolicy.temperaturesIncludingDieSafety(
            readings,
            hardwareReadings: hardwareReadings
        )
        if let proximity = FanControlPolicy.cpuProximityReading(hardwareReadings) {
            readings.append(proximity)
        }
        readings.append(contentsOf:
            FanControlPolicy.rawControlTemperatureReadings(hardwareReadings))
        let gpuPoweredDown = FanControlPolicy.gpuIsPoweredDown(
            modelIdentifier: TemperatureSensorSelector.modelIdentifier, readings: gpuReadings
        )
        return FanControlTemperatureSample(readings: readings, gpuPoweredDown: gpuPoweredDown)
    }

    func readHardwareTemperatures() -> [FanControlSensorReading] {
        FanControlPolicy.hardwareSensorReadings(rawHardwareTemperatures())
    }

    private func rawHardwareTemperatures() -> [(key: String, value: Double)] {
        discoverTemperatureKeys().hardware.compactMap { key in
            guard let value = client.readValue(key) else { return nil }
            return (key.name, value)
        }
    }

    // MARK: - Discovery

    private func fanCount() throws -> Int {
        guard let key = client.key(named: "FNum"),
              let value = client.readValue(key) else {
            throw FanControlHardwareError.noFans
        }
        guard let count = FanControlPolicy.fanCount(from: value) else {
            throw value == 0 ? FanControlHardwareError.noFans
                             : FanControlHardwareError.unsupported
        }
        return count
    }

    private func discoverControlledFans() throws -> [Fan] {
        if let controlledFans { return controlledFans }
        let count = try fanCount()
        var fans: [Fan] = []
        for index in 0..<count {
            guard let actual = client.key(named: "F\(index)Ac"),
                  let minimum = client.key(named: "F\(index)Mn"),
                  let maximum = client.key(named: "F\(index)Mx"),
                  let target = client.key(named: "F\(index)Tg"),
                  let mode = modeKey(for: index),
                  mode.dataSize == 1,
                  let minimumRPM = client.readValue(minimum),
                  let maximumRPM = client.readValue(maximum),
                  FanControlPolicy.validBounds(minimum: minimumRPM, maximum: maximumRPM),
                  SMCValueCodec.encode(maximumRPM, type: target.dataType,
                                       size: Int(target.dataSize)) != nil else {
                throw FanControlHardwareError.unsupported
            }
            fans.append(Fan(index: index, actual: actual, minimum: minimum,
                            maximum: maximum, target: target, mode: mode,
                            minimumRPM: minimumRPM, maximumRPM: maximumRPM))
        }
        controlledFans = fans
        return fans
    }

    private func discoverTelemetryFans() throws -> [TelemetryFan] {
        if let telemetryFans { return telemetryFans }
        let count = try fanCount()
        let fans = try (0..<count).map { index -> TelemetryFan in
            guard let actual = client.key(named: "F\(index)Ac") else {
                throw FanControlHardwareError.unsupported
            }
            return TelemetryFan(index: index, actual: actual)
        }
        telemetryFans = fans
        return fans
    }

    private func modeKey(for index: Int) -> SMCClient.Key? {
        for name in ["F\(index)md", "F\(index)Md"] {
            if let key = client.key(named: name), client.readBytes(key) != nil { return key }
        }
        return nil
    }

    private func forceTestKey() -> SMCClient.Key? {
        if didDiscoverForceTestKey { return cachedForceTestKey }
        didDiscoverForceTestKey = true
        guard let key = client.key(named: "Ftst"), key.dataSize == 1 else { return nil }
        cachedForceTestKey = key
        return key
    }

    private func discoverTemperatureKeys() -> TemperatureKeys {
        if let temperatureKeys { return temperatureKeys }
        let keys = client.keys { name in
            TemperatureSensorSelector.isCPUTemperatureKey(name, platform: temperaturePlatform)
                || name.hasPrefix("Tg")
                || FanControlPolicy.hardwareSensorKeys.contains(name)
        }
        let result = TemperatureKeys(
            cpu: keys.filter {
                TemperatureSensorSelector.isCPUTemperatureKey($0.name,
                                                              platform: temperaturePlatform)
            },
            gpu: keys.filter { $0.name.hasPrefix("Tg") },
            hardware: keys.filter { FanControlPolicy.hardwareSensorKeys.contains($0.name) }
        )
        temperatureKeys = result
        return result
    }

    private func temperatureReadings(_ keys: [SMCClient.Key]) -> [(key: String, value: Double)] {
        keys.compactMap { key in
            guard let value = client.readValue(key),
                  value >= TemperatureSensorSelector.minimumChipTemperature,
                  FanControlPolicy.validTemperature(value) else { return nil }
            return (key.name, value)
        }
    }

    // MARK: - Reads and writes

    private func readings(for fans: [Fan]) throws -> [FanControlFanReading] {
        try fans.map { fan in
            guard let actual = client.readValue(fan.actual),
                  let minimum = client.readValue(fan.minimum),
                  let maximum = client.readValue(fan.maximum),
                  let target = client.readValue(fan.target),
                  FanControlPolicy.validReading(actual),
                  FanControlPolicy.validReading(target),
                  FanControlPolicy.validBounds(minimum: minimum, maximum: maximum) else {
                throw FanControlHardwareError.operationFailed
            }
            return FanControlFanReading(index: fan.index,
                                        actualRPM: max(0, actual),
                                        minimumRPM: minimum,
                                        maximumRPM: maximum,
                                        targetRPM: max(0, target),
                                        isManuallyControlled: try !FanControlPolicy.isAutomaticMode(
                                            modeValue(fan.mode)
                                        ))
        }
    }

    private func verifyCooling(_ fans: [Fan], targets: [Double]) -> Bool {
        guard fans.count == targets.count else { return false }
        return zip(fans, targets).allSatisfy { fan, expected in
            guard (try? modeValue(fan.mode)) == 1,
                  let target = client.readValue(fan.target) else { return false }
            return abs(target - expected) <= max(2, expected * 0.001)
        }
    }

    private func modeValue(_ key: SMCClient.Key) throws -> UInt8 {
        try byteValue(key)
    }

    private func byteValue(_ key: SMCClient.Key) throws -> UInt8 {
        guard let bytes = client.readBytes(key), bytes.count == 1 else {
            throw FanControlHardwareError.operationFailed
        }
        return bytes[0]
    }

    private func setMode(_ value: UInt8, for fan: Fan, attempts: Int) -> Bool {
        guard setByte(value, for: fan.mode, attempts: attempts) else { return false }
        return (try? modeValue(fan.mode)) == value
    }

    private func setMode(_ value: UInt8, for fan: Fan, untilUptime deadline: TimeInterval) -> Bool {
        repeat {
            if setMode(value, for: fan, attempts: 1) { return true }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 { return false }
            Thread.sleep(forTimeInterval: min(0.1, remaining))
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }

    private func setByte(_ value: UInt8, for key: SMCClient.Key, attempts: Int) -> Bool {
        for attempt in 0..<attempts {
            do { try client.writeBytes([value], to: key) } catch {}
            // Some Apple-silicon SMC writes report an error even when firmware
            // applied the value. Readback is authoritative.
            if (try? byteValue(key)) == value { return true }
            if attempt + 1 < attempts { Thread.sleep(forTimeInterval: 0.05) }
        }
        return false
    }

    private func setValue(_ value: Double, for key: SMCClient.Key, attempts: Int) -> Bool {
        guard value.isFinite else { return false }
        for attempt in 0..<attempts {
            do { try client.writeValue(value, to: key) } catch {}
            // F*Tg is known to occasionally return controller error 0x87 after
            // successfully applying the target. Accept only a matching readback.
            if let applied = client.readValue(key), targetMatches(applied, expected: value) {
                return true
            }
            if attempt + 1 < attempts { Thread.sleep(forTimeInterval: 0.05) }
        }
        return false
    }

    private func targetMatches(_ applied: Double, expected: Double) -> Bool {
        applied.isFinite && abs(applied - expected) <= max(2, abs(expected) * 0.001)
    }

    /// Whether this Mac exposes a fan the app can actually drive. It asks the
    /// same discovery the control path uses, so "controllable" means the very
    /// keys a cooling write needs, not merely a reported fan count. Hardware
    /// does not change under a running process, so the answer is computed once.
    static let hasControllableFan: Bool = {
        guard let hardware = FanControlHardware() else { return false }
        return (try? hardware.discoverControlledFans())?.isEmpty == false
    }()
}
