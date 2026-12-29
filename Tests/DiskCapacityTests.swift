// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Runs the production volume reader, sampler and alert selector with scripted
/// Foundation resource values. No disks are mounted and no notifications are sent.
enum DiskCapacityTests {
    struct ResourceValues {
        var volumeName: String? = "External"
        var volumeLocalizedName: String?
        var volumeTotalCapacity: Int? = 1_000_000_000_000
        var volumeAvailableCapacity: Int? = 900_000_000_000
        var volumeAvailableCapacityForImportantUsage: Int64?
        var volumeIsInternal: Bool? = false
        var volumeIsReadOnly: Bool? = false
        var volumeIsRemovable: Bool? = true
        var volumeIsEjectable: Bool? = true
        var volumeIsLocal: Bool? = true
        var volumeUUIDString: String? = "external-volume"
    }

    struct URL {
        var path = "/Volumes/External"
        var values = ResourceValues()
        var lastPathComponent: String { (path as NSString).lastPathComponent }

        func resourceValues(forKeys keys: Set<URLResourceKey>) throws -> ResourceValues {
            if keys.contains(.volumeAvailableCapacityForImportantUsageKey) {
                Fixture.importantReads.append(path)
            }
            return values
        }
    }

    enum LocalVolumes {
        static func urls(for keys: Set<URLResourceKey>) -> [URL]? { Fixture.volumes }
    }

    /// Runs lookups at once, or keeps them while a test plays a slow `diskutil`.
    final class LookupQueue {
        var waiting: [() -> Void]?
        func async(_ work: @escaping () -> Void) {
            if waiting == nil { work() } else { waiting?.append(work) }
        }
        func finish() {
            let ready = waiting ?? []
            waiting = []
            ready.forEach { $0() }
        }
    }

    class Fixture {
        static let metadataQueue = LookupQueue()
        static var bsdName = "disk4s1"
        let metadataLock = NSLock()
        var metadataLookups = Set<String>()
        var omittedVolumes = false
        var awaitsVolumes = false
        var unreadVolumes = Set<String>()
        var onVolumesReady: (() -> Void)?
        static var volumes: [URL] = []
        static var importantReads: [String] = []
        static var metadataReads = 0
        static let metadataRefreshInterval: TimeInterval = 30
        static let backgroundMetadataRefreshInterval: TimeInterval = 3600
        static let importantFreeReuseInterval: TimeInterval = 300
        static var ioCounterIDs: [String] = []
        static var blockCounters: [String: DiskIOCounters] = [:]
        static var mediaCounters: [String: DiskIOCounters] = [:]
        static var mediaReads = 0
        var importantFreeCache: [String: (bytes: UInt64?, readAt: TimeInterval)] = [:]
        var needsMediaCounters = true
        var metadataCache: [String: (metadata: Sampler.DiskMetadata, updatedAt: TimeInterval, isFull: Bool)] = [:]

        static func diskutilInfo(for path: String) -> Sampler.DiskMetadata {
            metadataReads += 1
            var metadata = Sampler.DiskMetadata()
            metadata.ioCounterIDs = ioCounterIDs
            return metadata
        }
        static func statfsIdentity(for path: String) -> (bsdName: String?, fileSystemType: String?) {
            (bsdName, path == "/" ? "apfs" : "exfat")
        }
        static func readBlockStorageCounters() -> [String: DiskIOCounters] { blockCounters }
        static func addMediaCounters(to counters: inout [String: DiskIOCounters]) {
            mediaReads += 1
            counters.merge(mediaCounters) { block, _ in block }
        }
        func ratesAndTotals(for diskID: String, counters: DiskIOCounters, now: TimeInterval)
            -> (readBytesPerSec: Double?, writeBytesPerSec: Double?, totalRead: UInt64?, totalWritten: UInt64?) {
            (nil, nil, counters.read, counters.written)
        }
    }

    final class Delivery {
        var diskAlertGate = DiskAlertGate()
        static var now = Date(timeIntervalSince1970: 0)
        enum Notifier {
            static var requests: [(body: String, completion: (Bool) -> Void)] = []
            static func post(title: String, body: String, completion: @escaping (Bool) -> Void) {
                requests.append((body, completion))
            }
        }
    }

    static func run(_ suite: TestSuite) {
        LocalVolumesTests.run(suite)
        defer {
            Fixture.volumes = []
            Fixture.importantReads = []
            Fixture.metadataReads = 0
            Fixture.ioCounterIDs = []
            Fixture.blockCounters = [:]
            Fixture.mediaCounters = [:]
        }
        let sampler = Sampler()
        var external = URL()
        var now: TimeInterval = 0

        func sample(_ volumes: [URL]) -> DiskReading {
            Fixture.volumes = volumes
            now += 1
            return sampler.sample(now: now, refreshMetadata: false)
        }
        func lowDisk(_ reading: DiskReading?) -> String? {
            var gate = DiskAlertGate()
            return gate.next(from: reading, threshold: 10, now: Date(timeIntervalSince1970: 0))?.name
        }

        // The purge estimate must not replace a larger, current free count.
        let importantValues: [Int64?] = [1_000_000_000, 0, nil]
        for important in importantValues {
            external.values.volumeAvailableCapacityForImportantUsage = important
            let reading = sample([external])
            suite.expect(reading.devices.first?.freeBytes == 900_000_000_000,
                         "an external volume keeps its 900 GB free when the important-use value is smaller or absent")
            suite.expect(reading.devices.first?.usedBytes == 100_000_000_000,
                         "the external volume reports physical used space consistently")
            suite.expect(lowDisk(reading) == nil,
                         "a nearly empty exFAT reading does not trigger the low-space alert")
        }
        suite.expect(Fixture.metadataReads == 1,
                     "repeated samples reuse identity metadata while reading capacity again")

        external.values.volumeAvailableCapacity = 0
        external.values.volumeAvailableCapacityForImportantUsage = 0
        let full = sample([external])
        suite.expect(full.devices.first?.freeBytes == 0 && lowDisk(full) == "External",
                     "a fresh zero remains full and alerts even with metadata cached from an earlier empty-disk sample")
        external.values.volumeAvailableCapacity = 1_000_000_000_000
        let empty = sample([external])
        suite.expect(empty.devices.first?.usedBytes == 0 && lowDisk(empty) == nil,
                     "a fresh zero used count stays empty instead of falling back to cached usage")

        external.values.volumeAvailableCapacity = 100_000_000_000
        external.values.volumeAvailableCapacityForImportantUsage = nil
        suite.expect(lowDisk(sample([external])) == nil, "exactly 10 percent free does not alert")
        external.values.volumeAvailableCapacity = 99_999_999_999
        suite.expect(lowDisk(sample([external])) == "External", "an external volume below 10 percent still alerts")

        var internalVolume = URL(path: "/")
        internalVolume.values.volumeName = "Internal"
        internalVolume.values.volumeUUIDString = "internal-volume"
        internalVolume.values.volumeIsInternal = true
        internalVolume.values.volumeIsRemovable = false
        internalVolume.values.volumeAvailableCapacity = 20_000_000_000
        internalVolume.values.volumeAvailableCapacityForImportantUsage = 200_000_000_000
        let purgeable = sample([internalVolume])
        suite.expect(purgeable.devices.first?.freeBytes == 200_000_000_000
                     && purgeable.devices.first?.usedBytes == 980_000_000_000
                     && purgeable.devices.first?.purgeableBytes == 180_000_000_000,
                     "APFS retains reclaimable space without subtracting it from physical usage")
        suite.expect(lowDisk(purgeable) == nil, "reclaimable space still prevents a premature APFS alert")

        let mixed = sample([external, internalVolume])
        suite.expect(mixed.devices.first?.name == "Internal" && lowDisk(mixed) == "External",
                     "the alert finds the low external volume even when the panel defaults to the healthy internal one")

        suite.expect(lowDisk(sample([internalVolume])) == nil,
                     "disconnecting the external volume removes it from the next sample despite cached metadata")
        suite.expect(sample([]).isEmpty, "no mounted volumes produces no cached devices")
        suite.expect(lowDisk(nil) == nil, "a missing disk snapshot does not alert")

        external.values.volumeAvailableCapacity = nil
        external.values.volumeAvailableCapacityForImportantUsage = nil
        let unknown = sample([external])
        suite.expect(unknown.isEmpty && lowDisk(unknown) == nil,
                     "unavailable free-space readings are skipped instead of becoming full or reusing stale capacity")
        external.values.volumeAvailableCapacity = -1
        external.values.volumeAvailableCapacityForImportantUsage = -1
        suite.expect(sample([external]).isEmpty, "invalid negative capacities remain unavailable")
        external.values.volumeAvailableCapacity = nil
        external.values.volumeAvailableCapacityForImportantUsage = 50_000_000_000
        suite.expect(lowDisk(sample([external])) == "External",
                     "an important-use reading can still detect low space when the raw reading is unavailable")

        external.values.volumeAvailableCapacity = 900_000_000_000
        external.values.volumeAvailableCapacityForImportantUsage = Int64.max
        let clamped = sample([external]).devices.first
        suite.expect(clamped?.freeBytes == 1_000_000_000_000 && clamped?.purgeableBytes == 100_000_000_000,
                     "free and reclaimable space stay within the volume capacity")
        external.values.volumeIsReadOnly = true
        Fixture.importantReads = []
        let readOnly = sample([external])
        suite.expect(Fixture.importantReads.isEmpty && readOnly.devices.first?.freeBytes == 900_000_000_000,
                     "read-only volumes retain raw capacity without querying the purge service")

        external.values.volumeIsReadOnly = false
        external.values.volumeAvailableCapacity = 0
        external.values.volumeAvailableCapacityForImportantUsage = nil
        external.values.volumeTotalCapacity = 9_999_999_999
        suite.expect(lowDisk(sample([external])) == nil, "the existing 10 GB minimum volume size is preserved")
        external.values.volumeTotalCapacity = 0
        suite.expect(sample([external]).isEmpty, "a zero total is not a measurable volume")

        freeSpaceReads(suite)
        counterReads(suite)
        alertTiming(suite, sample: sample)
        alertVolumes(suite, sample: sample)
        alertDelivery(suite, sample: sample)
        slowDetails(suite)
    }

    private static func freeSpaceReads(_ suite: TestSuite) {
        let sampler = Sampler()
        var disk = URL()
        disk.values.volumeAvailableCapacity = 100_000_000_000
        disk.values.volumeAvailableCapacityForImportantUsage = 300_000_000_000
        func sample(_ now: TimeInterval, refresh: Bool = false) -> DiskDeviceReading? {
            Fixture.volumes = [disk]
            Fixture.importantReads = []
            return sampler.sample(now: now, refreshMetadata: false, refreshFreeSpace: refresh).devices.first
        }
        suite.expect(sample(1)?.freeBytes == 300_000_000_000 && Fixture.importantReads.count == 1,
                     "the first sample reads the reclaimable space even when nothing shows it")
        disk.values.volumeAvailableCapacity = 90_000_000_000
        disk.values.volumeAvailableCapacityForImportantUsage = 200_000_000_000
        let reused = sample(11)
        suite.expect(Fixture.importantReads.isEmpty && reused?.freeBytes == 300_000_000_000
                     && reused?.usedBytes == 910_000_000_000,
                     "disk activity alone reuses the reclaimable space but never the used figure")
        suite.expect(sample(21, refresh: true)?.freeBytes == 200_000_000_000 && Fixture.importantReads.count == 1,
                     "a surface that shows or checks free space always gets a current reading")
        _ = sample(320)
        suite.expect(Fixture.importantReads.isEmpty, "the reclaimable space is reused for five minutes")
        _ = sample(321)
        suite.expect(Fixture.importantReads.count == 1, "the reclaimable space is read again after five minutes")
        disk.values.volumeUUIDString = "replacement-volume"
        _ = sample(322)
        suite.expect(Fixture.importantReads.count == 1, "another volume at the same path never inherits a reading")
        disk.values.volumeIsReadOnly = true
        suite.expect(sample(323)?.freeBytes == 90_000_000_000 && Fixture.importantReads.isEmpty,
                     "a volume remounted read-only drops the reused reading")
    }

    private static func counterReads(_ suite: TestSuite) {
        let sampler = Sampler()
        let internalDisk = URL(path: "/")
        let external = URL()
        var now: TimeInterval = 0
        func sample(_ volumes: [URL]) -> [String: UInt64?] {
            Fixture.volumes = volumes
            Fixture.mediaReads = 0
            now += 10
            return Dictionary(uniqueKeysWithValues: sampler.sample(now: now, refreshMetadata: false)
                .devices.map { ($0.mountPath, $0.totalReadBytes) })
        }
        Fixture.blockCounters = ["disk0": DiskIOCounters(read: 1, written: 1), "disk4": DiskIOCounters(read: 4, written: 4)]
        Fixture.mediaCounters = ["disk0": DiskIOCounters(read: 9, written: 9), "disk4s1": DiskIOCounters(read: 5, written: 5)]
        Fixture.ioCounterIDs = ["disk0", "disk3"]
        _ = sample([internalDisk])
        suite.expect(sample([internalDisk])["/"] == 1 && Fixture.mediaReads == 0,
                     "a volume counted by its storage driver does not read every partition")
        Fixture.ioCounterIDs = ["disk4s1", "disk4"]
        let plugged = sample([internalDisk, external])
        suite.expect(plugged[external.path] == 5 && plugged["/"] == 1 && Fixture.mediaReads == 1,
                     "a disk plugged in later still prefers its own partition's counters")
        let steady = sample([internalDisk, external])
        suite.expect(steady[external.path] == 5 && Fixture.mediaReads == 1,
                     "the partition counters are read once per sample while a volume needs them")
        _ = sample([internalDisk])
        _ = sample([internalDisk])
        suite.expect(Fixture.mediaReads == 0, "unplugging that disk stops the partition reads")
    }

    private static func alertTiming(_ suite: TestSuite, sample: ([URL]) -> DiskReading) {
        var disk = URL()
        let healthy = sample([disk])
        disk.values.volumeAvailableCapacity = 90_000_000_000
        let low = sample([disk])
        disk.values.volumeAvailableCapacity = 50_000_000_000
        let half = sample([disk])
        disk.values.volumeAvailableCapacity = 49_000_000_000
        let critical = sample([disk])
        var gate = DiskAlertGate()
        func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }
        func next(_ reading: DiskReading?, at seconds: TimeInterval) -> DiskAlertGate.Alert? {
            gate.next(from: reading, threshold: 10, now: date(seconds))
        }

        suite.expect(next(healthy, at: 0) == nil, "a healthy volume does not spend the first alert")
        let first = next(low, at: 1)
        suite.expect(first?.name == "External" && first?.isCritical == false, "the first low reading alerts immediately")
        if let first { gate.finish(first, accepted: true, now: date(2)) }
        let sixHours: TimeInterval = 6 * 60 * 60
        suite.expect(next(low, at: sixHours + 1) == nil, "an unchanged low disk stays quiet until six hours after acceptance")
        let reminder = next(low, at: sixHours + 2)
        suite.expect(reminder?.name == "External", "the unchanged disk gets its reminder at the six-hour boundary")
        if let reminder { gate.finish(reminder, accepted: true, now: date(sixHours + 2)) }
        suite.expect(next(half, at: sixHours + 3) == nil, "exactly half the threshold does not escalate")
        let escalation = next(critical, at: sixHours + 4)
        suite.expect(escalation?.isCritical == true, "crossing below half the threshold escalates early")
        if let escalation { gate.finish(escalation, accepted: true, now: date(sixHours + 4)) }
        suite.expect(next(nil, at: sixHours + 5) == nil && next(healthy, at: sixHours + 6) == nil
                     && next(critical, at: sixHours + 7) == nil, "temporary absence or recovery does not rearm escalation")

        var oddLimit = DiskAlertGate()
        disk.values.volumeAvailableCapacity = 25_000_000_000
        let atHalf = oddLimit.next(from: sample([disk]), threshold: 5, now: date(0))
        suite.expect(atHalf?.limitPercent == 5, "exactly 2.5 percent remains an ordinary alert with a 5 percent limit")
        if let atHalf { oddLimit.finish(atHalf, accepted: true, now: date(0)) }
        disk.values.volumeAvailableCapacity = 24_000_000_000
        let belowHalf = oddLimit.next(from: sample([disk]), threshold: 5, now: date(1))
        suite.expect(belowHalf?.isCritical == true && belowHalf?.limitPercent == 2.5,
                     "crossing half of an odd limit retains the fraction in the critical notification")
    }

    private static func alertVolumes(_ suite: TestSuite, sample: ([URL]) -> DiskReading) {
        var low = URL(path: "/")
        low.values.volumeUUIDString = "internal-volume"
        low.values.volumeName = "Internal"
        low.values.volumeIsInternal = true
        low.values.volumeAvailableCapacity = 90_000_000_000
        var first = URL()
        first.values.volumeAvailableCapacity = 40_000_000_000
        var second = first
        second.path = "/Volumes/Other"
        second.values.volumeName = "Other"
        second.values.volumeUUIDString = "other-volume"
        let all = sample([low, first, second])
        var gate = DiskAlertGate()
        let now = Date(timeIntervalSince1970: 0)
        func next(_ reading: DiskReading) -> DiskAlertGate.Alert? {
            gate.next(from: reading, threshold: 10, now: now)
        }

        let critical = next(all)
        suite.expect(critical?.isCritical == true, "an eligible critical disk has priority over an earlier low disk")
        let otherCritical = next(all)
        suite.expect(otherCritical?.isCritical == true && otherCritical?.name != critical?.name,
                     "another critical volume can alert while the first request is pending")
        if let critical { gate.finish(critical, accepted: true, now: now) }
        if let otherCritical { gate.finish(otherCritical, accepted: true, now: now) }
        suite.expect(next(all)?.name == "Internal", "cooling critical volumes do not hide another low disk")

        first.path = "/Volumes/Renamed"
        first.values.volumeName = "Renamed"
        suite.expect(next(sample([first])) == nil, "the same UUID retains its cooldown across a rename and remount")
        first.values.volumeUUIDString = "replacement-volume"
        suite.expect(next(sample([first]))?.name == "Renamed", "a new UUID at the same mount path gets its own alert")

        first.values.volumeUUIDString = ""
        first.path = "/Volumes/First"
        second.values.volumeUUIDString = ""
        second.values.volumeName = first.values.volumeName
        let withoutUUIDs = sample([first, second])
        let byPath = next(withoutUUIDs)
        if let byPath { gate.finish(byPath, accepted: true, now: now) }
        suite.expect(byPath != nil && next(withoutUUIDs) != nil && next(withoutUUIDs) == nil,
                     "volumes without UUIDs use distinct mount paths even when their names match")
        first.values.volumeUUIDString = nil
        suite.expect(next(sample([first])) == nil, "a missing UUID uses the same path fallback as an empty UUID")
    }

    private static func alertDelivery(_ suite: TestSuite, sample: ([URL]) -> DiskReading) {
        let domain = "com.vorssaint.tests.disk-capacity"
        let defaults = UserDefaults(suiteName: domain)!
        defaults.set(10, forKey: DefaultsKey.monitorAlertDiskFreePercent)
        let previousLocale = MetricFormat.locale
        MetricFormat.locale = Locale(identifier: "en_US")
        defer {
            defaults.removePersistentDomain(forName: domain)
            Delivery.Notifier.requests = []
            MetricFormat.locale = previousLocale
        }
        let service = Delivery()
        var disk = URL()
        disk.values.volumeAvailableCapacity = 90_000_000_000
        let low = sample([disk])
        var other = disk
        other.path = "/Volumes/Other"
        other.values.volumeUUIDString = "other-volume"
        other.values.volumeName = "Other"
        let both = sample([disk, other])
        disk.values.volumeAvailableCapacity = 40_000_000_000
        let critical = sample([disk])
        func evaluate(_ reading: DiskReading, at seconds: TimeInterval) {
            Delivery.now = Date(timeIntervalSince1970: seconds)
            service.evaluateDisk(reading, defaults: defaults, strings: .enUS)
        }

        evaluate(low, at: 0)
        evaluate(both, at: 1)
        evaluate(both, at: 2)
        let pending = Delivery.Notifier.requests
        suite.expect(pending.map { $0.body } == ["External has less than 10% free.", "Other has less than 10% free."],
                     "two volumes can post concurrently without duplicating either pending notification")
        pending.last?.completion(true)
        pending.first?.completion(false)
        evaluate(low, at: 61)
        suite.expect(Delivery.Notifier.requests.count == 2, "a refusal does not immediately post another notification")
        evaluate(low, at: 62)
        suite.expect(Delivery.Notifier.requests.count == 3, "the refused notification is retried a minute later")
        Delivery.Notifier.requests.last?.completion(true)
        evaluate(critical, at: 63)
        suite.expect(Delivery.Notifier.requests.count == 4
                     && Delivery.Notifier.requests.last?.body == "External has less than 5% free.",
                     "an escalation names the same volume and reports the lower threshold")
        Delivery.Notifier.requests.last?.completion(false)
        evaluate(low, at: 123)
        suite.expect(Delivery.Notifier.requests.count == 4, "a refused escalation preserves the accepted low alert")
        evaluate(critical, at: 123)
        suite.expect(Delivery.Notifier.requests.count == 5, "an escalation can retry after a refusal")
        Delivery.Notifier.requests.last?.completion(true)
        evaluate(critical, at: 123 + 6 * 3_600 - 1)
        suite.expect(Delivery.Notifier.requests.count == 5, "an accepted critical notification suppresses repeats")
        evaluate(critical, at: 123 + 6 * 3_600)
        suite.expect(Delivery.Notifier.requests.count == 6, "persistent critical space repeats after six hours")
    }

    private static func slowDetails(_ suite: TestSuite) {
        let queue = Fixture.metadataQueue
        queue.waiting = []
        defer {
            queue.waiting = nil
            Fixture.bsdName = "disk4s1"
        }
        let sampler = Sampler()
        var ready = 0
        sampler.onVolumesReady = { ready += 1 }
        let start = URL(path: "/")
        let external = URL()
        func paths(_ volumes: [URL], at now: TimeInterval) -> [String] {
            Fixture.volumes = volumes
            return sampler.sample(now: now).devices.map(\.mountPath)
        }
        Fixture.metadataReads = 0
        suite.expect(paths([start], at: 0).isEmpty && sampler.awaitsVolumes && Fixture.metadataReads == 0,
                     "the first sample returns without waiting for a volume's details")
        _ = paths([start], at: 2)
        suite.expect(queue.waiting?.count == 1, "a slow lookup is not started again")
        queue.finish()
        suite.expect(ready == 1 && paths([start], at: 3) == ["/"] && !sampler.awaitsVolumes,
                     "the volume shows as soon as its details are ready")
        suite.expect(paths([start], at: 40) == ["/"] && queue.waiting?.count == 1 && Fixture.metadataReads == 1,
                     "old details stay up while new ones are read")
        queue.finish()
        suite.expect(ready == 1 && Fixture.metadataReads == 2, "a plain refresh asks for no extra sample")
        suite.expect(paths([start, external], at: 41) == ["/"] && sampler.awaitsVolumes,
                     "a disk just plugged in does not hold back the others")
        queue.finish()
        suite.expect(ready == 2 && paths([start, external], at: 42) == ["/", external.path],
                     "a disk just plugged in joins once it is known")
        Fixture.bsdName = "disk5s1"
        suite.expect(paths([external], at: 43).isEmpty && sampler.awaitsVolumes,
                     "another disk at the same path never shows the old disk's details")
        queue.finish()
        suite.expect(ready == 3 && paths([external], at: 44) == [external.path], "the new disk's details replace them")
    }
}

enum LocalVolumesTests {
    static func run(_ suite: TestSuite) {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeIsLocalKey]
        let system = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys),
                                                            options: [.skipHiddenVolumes]) ?? [])
            .filter { (try? $0.resourceValues(forKeys: keys))?.volumeIsLocal != false }
        guard let mounts = LocalVolumes.mountTable() else {
            suite.expect(false, "the mount table is readable")
            return
        }
        let share = LocalVolumes.Mount(path: "/Volumes/Silent Share", isLocal: false, isBrowsable: true)
        let withShare = LocalVolumes.urls(for: keys, mounts: [share] + mounts)
        suite.expect(withShare?.map(\.absoluteString) == system.map(\.absoluteString),
                     "with a network share mounted the Mac's own volumes are the ones the system lists, in its order")
        suite.expect(withShare?.contains { $0.path == share.path } == false, "the share itself is never listed or asked")

        let hidden = FileManager.default.temporaryDirectory.appendingPathComponent(".hidden-\(UUID().uuidString)",
                                                                                   isDirectory: true)
        try? FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: hidden) }
        let paths = LocalVolumes.urls(for: keys, mounts: [
            share,
            .init(path: "/", isLocal: true, isBrowsable: true),
            .init(path: hidden.path, isLocal: true, isBrowsable: true),
            .init(path: "/System/Volumes/VM", isLocal: true, isBrowsable: false),
        ])?.map(\.path)
        suite.expect(paths == ["/"], "hidden and system volumes stay out of the list")
        suite.expect(LocalVolumes.urls(for: keys, mounts: nil)?.isEmpty == false,
                     "an unreadable mount table falls back to the system's own list")

        for file in ["Services/Metrics/DiskSampler", "Services/QuickTools/QuickTogglesService",
                     "UI/Settings/DiskExclusionsList"] {
            let source = (try? String(contentsOfFile: "Sources/Vorssaint/\(file).swift", encoding: .utf8)) ?? ""
            suite.expect(source.contains("LocalVolumes.urls(for: keys)") && !source.contains("[.skipHiddenVolumes]"),
                         "\(file) never asks a network share about itself")
        }
    }
}
