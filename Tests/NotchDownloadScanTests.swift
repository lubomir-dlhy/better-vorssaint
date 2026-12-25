// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// The production scan and completion methods run with the real filesystem
/// and progress observer. Only UI refreshes and file watchers are replaced.
enum NotchDownloadScanTests {
    class Fixture {
        let queue = DispatchQueue(label: "com.vorssaint.tests.download-scan")
        var folder: URL?
        var generation = UUID()
        var progressObserver: NotchDownloadProgressObserver?
        var partials: [URL: NotchPartialDownload] = [:]
        var folderItems: [NotchDownloadItem] = []
        var fileSources: [URL: DispatchSourceFileSystemObject] = [:]
        var finished: [NotchDownloadItem] = []
        var expiry: DispatchWorkItem?
        var scanning = false
        var rescan = false
        var needsListing = true
        var listingWork: DispatchWorkItem?
        var listingPause: TimeInterval = 0
        var folderUnavailable = false
        var onArrival: ((NotchDownloadItem) -> Void)?
        var failures = 0
        lazy var onFailure: (() -> Void)? = { [weak self] in self?.failures += 1 }
        var refreshes = 0
        func watch(_ url: URL, directory: Bool) -> DispatchSourceFileSystemObject? { nil }
        func scheduleScan(growth: Bool = false) {}
        func refreshItems() { refreshes += 1 }
        func stop() {
            generation = UUID()
            expiry?.cancel()
            progressObserver?.stop()
            progressObserver = nil
            folder = nil
        }
    }

    /// The production watchers and scheduling too, with every folder listing counted.
    class LiveFixture: Fixture {
        static let lock = NSLock()
        static var listings = 0
        static var pause: TimeInterval = 600
        static func listingPause(after duration: TimeInterval) -> TimeInterval { pause }
        static func scanFolder(_ folder: URL) -> NotchDownloadSupport.FolderSnapshot? {
            lock.withLock { listings += 1 }
            return NotchDownloadSupport.scanFolder(folder)
        }
        var scanWork: DispatchWorkItem?
        var directorySource: DispatchSourceFileSystemObject?
        func scan() {}
        override func stop() {
            super.stop()
            scanWork?.cancel()
            listingWork?.cancel()
            directorySource?.cancel(); directorySource = nil
            fileSources.values.forEach { $0.cancel() }
            fileSources.removeAll()
        }
    }

    static func run(_ suite: TestSuite, folder: URL) throws {
        try rereads(suite, folder: folder)
        try liveProgress(suite, folder: folder)
        try movedParent(suite, folder: folder)
        try missedEvents(suite, folder: folder)
        // Each scan has its own directory, queue and observer. Their real
        // two-second completion windows can overlap without sharing evidence.
        let cases = ["before", "after", "cancelled", "unknown", "stopped"].map { ($0, Service()) }
        defer {
            for (_, service) in cases { service.stop(); service.queue.sync {} }
        }
        for (completion, service) in cases {
            try archive(suite, folder: folder, completion: completion, service: service)
        }
        let deadline = Date().addingTimeInterval(2.2)
        try concurrentDownloads(suite, folder: folder)
        RunLoop.main.run(until: deadline)
        for (completion, service) in cases {
            let expected = completion == "cancelled" || completion == "unknown" ? 1 : 0
            suite.expect(service.failures == expected,
                         "\(completion): only this transfer's proven success or an invalidated generation suppresses failure")
        }
    }

    private static func wait(timeout: TimeInterval = 3, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        return condition()
    }

    /// Whatever happened to the partials, a reread is either the folder scan's answer or no answer.
    private static func rereads(_ suite: TestSuite, folder: URL) throws {
        let files = FileManager.default
        let root = folder.appendingPathComponent("rereads")
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        let plain = root.appendingPathComponent("movie.mkv.crdownload")
        let package = root.appendingPathComponent("archive.zip.download", isDirectory: true)
        let payload = package.appendingPathComponent("archive.zip")
        let spare = folder.appendingPathComponent("spare")
        func append(_ url: URL, _ count: Int) throws {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(count: count))
        }
        func hide(_ url: URL) throws {
            var url = url, values = URLResourceValues()
            values.isHidden = true
            try url.setResourceValues(values)
        }
        let changes: [(String, Bool, () throws -> Void)] = [
            ("nothing", true, {}),
            ("growth", true, { try append(plain, 700); try append(payload, 900) }),
            ("truncation", true, { try FileHandle(forWritingTo: plain).truncate(atOffset: 3) }),
            ("an older date", true, {
                try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000.25)],
                                        ofItemAtPath: plain.path) }),
            ("an unreadable partial", true, { try files.setAttributes([.posixPermissions: 0], ofItemAtPath: plain.path) }),
            ("deletion", false, { try files.removeItem(at: plain) }),
            ("a rename", false, { try files.moveItem(at: plain, to: plain.deletingPathExtension()) }),
            ("hiding the partial", false, { try hide(plain) }),
            ("hiding the package", false, { try hide(package) }),
            ("another file in its place", false, {
                try Data(count: 5).write(to: spare)
                _ = try files.replaceItemAt(plain, withItemAt: spare) }),
            ("a link in its place", false, {
                try files.removeItem(at: plain)
                try files.createSymbolicLink(at: plain, withDestinationURL: payload) }),
            ("a folder in its place", false, {
                try files.removeItem(at: plain)
                try files.createDirectory(at: plain, withIntermediateDirectories: false) }),
            ("the payload leaving", false, { try files.moveItem(at: payload, to: root.appendingPathComponent("archive.zip")) }),
            ("the package leaving", false, { try files.removeItem(at: package) }),
        ]
        for (name, stays, change) in changes {
            for entry in try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                try files.removeItem(at: entry)
            }
            try Data(count: 10).write(to: plain)
            try files.createDirectory(at: package, withIntermediateDirectories: false)
            try Data(count: 20).write(to: payload)
            let empty = root.appendingPathComponent("empty.zip.download", isDirectory: true)
            try files.createDirectory(at: empty, withIntermediateDirectories: false)
            let known = NotchDownloadSupport.scanFolder(root)?.partials ?? [:]
            suite.expect(known.count == 3, "\(name): the scan knows every partial")
            try change()
            let reread = NotchDownloadSupport.reread(known)
            let scanned = NotchDownloadSupport.scanFolder(root)?.partials ?? [:]
            suite.expect((reread != nil) == stays,
                         "\(name): the partials are reread only while they are the same visible files")
            if stays { suite.expect(reread == scanned, "\(name): rereading gives exactly the folder scan's partials") }
        }
    }

    private static func liveProgress(_ suite: TestSuite, folder: URL) throws {
        let files = FileManager.default
        let root = folder.appendingPathComponent("live")
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        for index in 0..<50 { try Data([1]).write(to: root.appendingPathComponent("other \(index).pdf")) }
        let plain = (0..<4).map { root.appendingPathComponent("file \($0).zip.\($0 % 2 == 0 ? "part" : "crdownload")") }
        for url in plain { try Data([1]).write(to: url) }
        let package = root.appendingPathComponent("late.zip.download", isDirectory: true)
        let payload = package.appendingPathComponent("late.zip")
        try files.createDirectory(at: package, withIntermediateDirectories: false)
        let service = LiveService()
        service.folder = root.standardizedFileURL
        service.directorySource = service.watch(root, directory: true)
        var arrivals: [String] = []
        service.onArrival = { arrivals.append($0.name) }
        defer { service.stop(); service.queue.sync {} }
        func listings() -> Int { LiveFixture.lock.withLock { LiveFixture.listings } }
        func bytes(_ url: URL) -> Int64? { service.partials[url.standardizedFileURL]?.bytes }
        func settle() { _ = wait(timeout: 0.7) { false } }
        service.scheduleScan()
        suite.expect(wait { service.partials.count == 5 }, "the first scan finds every download")

        try Data(count: 5).write(to: payload)
        suite.expect(wait { bytes(package) == 5 }, "a payload appearing inside a Safari package is found")
        settle()

        let targets = plain + [payload]
        let handles = try targets.map { try FileHandle(forWritingTo: $0) }
        defer { handles.forEach { try? $0.close() } }
        for handle in handles { try handle.seekToEnd() }
        let before = listings(), refreshes = service.refreshes, started = ProcessInfo.processInfo.systemUptime
        for _ in 0..<60 {
            for handle in handles { try handle.write(contentsOf: Data(count: 100)) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        suite.expect(wait { plain.allSatisfy { bytes($0) == 6001 } && bytes(package) == 6005 },
                     "five downloads growing at once all show their final size")
        suite.expect(listings() == before, "growth lists the folder \(listings() - before) times instead of never")
        let most = Int((ProcessInfo.processInfo.systemUptime - started) / 0.3) + 1
        suite.expect((2...most).contains(service.refreshes - refreshes),
                     "progress refreshed \(service.refreshes - refreshes) times, over the \(most) its throttle allows")

        let failures = service.failures
        try files.moveItem(at: plain[0], to: plain[0].deletingPathExtension())
        try handles[0].write(contentsOf: Data(count: 100))
        try handles[1].write(contentsOf: Data(count: 100))
        try files.removeItem(at: plain[1])
        suite.expect(wait { arrivals == ["file 0.zip"] && service.partials.count == 3 },
                     "a rename amid writes still completes its download")
        suite.expect(wait { service.failures == failures + 1 }, "a deletion amid writes still reports its cancellation")

        try handles[2].write(contentsOf: Data(count: 100))
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: root.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        suite.expect(wait { service.folderUnavailable }, "a folder turning unreadable amid writes is still noticed")
    }

    /// Renaming a parent posts no event for the folder or its files, so only the next reread can tell.
    private static func movedParent(_ suite: TestSuite, folder: URL) throws {
        let parent = folder.appendingPathComponent("parent")
        let root = parent.appendingPathComponent("downloads")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let partial = root.appendingPathComponent("file.zip.part")
        try Data([1]).write(to: partial)
        let service = LiveService()
        service.folder = root.standardizedFileURL
        defer { service.stop(); service.queue.sync {} }
        service.scheduleScan()
        suite.expect(wait { service.partials.count == 1 }, "the first scan finds the download")
        let handle = try FileHandle(forWritingTo: partial)
        defer { try? handle.close() }
        try FileManager.default.moveItem(at: parent, to: folder.appendingPathComponent("renamed parent"))
        try handle.write(contentsOf: Data(count: 100))
        suite.expect(wait { service.folderUnavailable }, "growth in a folder whose parent moved falls back to the folder scan")
    }

    /// With every event lost except one partial's growth, the folder is still listed soon after.
    private static func missedEvents(_ suite: TestSuite, folder: URL) throws {
        suite.expect(NotchDownloadSupport.listingPause(after: 0.01) == 5 && NotchDownloadSupport.listingPause(after: 1) == 20,
                     "listings during growth are rare, and rarer in a slow folder")
        LiveFixture.pause = 2
        defer { LiveFixture.pause = 600 }
        let root = folder.appendingPathComponent("missed")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let partial = root.appendingPathComponent("file.zip.part")
        let ordinary = root.appendingPathComponent("ordinary.iso")
        try Data([1]).write(to: partial)
        try Data([1]).write(to: ordinary)
        let service = LiveService()
        service.folder = root.standardizedFileURL
        defer { service.stop(); service.queue.sync {} }
        service.scheduleScan()
        suite.expect(wait { service.partials.count == 1 }, "the first scan finds the download")
        func grow(_ url: URL) throws {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(count: 100))
        }
        try grow(partial)
        suite.expect(wait { service.partials.values.first?.bytes == 101 }, "the growth itself is shown")
        try grow(ordinary)
        try Data([1]).write(to: root.appendingPathComponent("second.zip.part"))
        suite.expect(wait(timeout: 10) { service.partials.count == 2 && service.folderItems.first?.receivedBytes == 101 },
                     "an ordinary file's size and an unannounced download show up without an event")
        suite.expect(service.listingWork == nil, "listing stops once nothing grows")
    }

    private static func concurrentDownloads(_ suite: TestSuite, folder: URL) throws {
        let root = folder.appendingPathComponent("concurrent-downloads")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let success = root.appendingPathComponent("success.part")
        let cancelled = root.appendingPathComponent("cancelled.part")
        try Data([1]).write(to: success)
        try Data([2]).write(to: cancelled)
        let service = Service()
        service.folder = root
        service.partials = NotchDownloadSupport.scanFolder(root)?.partials ?? [:]
        var arrivals = 0
        service.onArrival = { _ in arrivals += 1 }
        defer { service.stop(); service.queue.sync {} }
        try FileManager.default.moveItem(at: success, to: success.deletingPathExtension())
        try FileManager.default.removeItem(at: cancelled)
        service.scan()
        suite.expect(wait { arrivals == 1 && service.failures == 1 },
                     "one completed download cannot suppress another download's cancellation in the same scan")
        suite.expect(service.partials.isEmpty && service.finished.count == 1,
                     "the scan retires both partials while retaining only the successful arrival")
    }

    private static func archive(_ suite: TestSuite, folder: URL, completion: String, service: Service) throws {
        let root = folder.appendingPathComponent("archive-\(completion)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let package = root.appendingPathComponent("archive.zip.download", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
        try Data([1]).write(to: package.appendingPathComponent("archive.zip"))
        service.folder = root
        service.partials = NotchDownloadSupport.scanFolder(root)?.partials ?? [:]
        let observer = NotchDownloadProgressObserver(folder: root, queue: service.queue) { _, _ in }
        service.progressObserver = observer
        let progress = Progress(totalUnitCount: 10)
        progress.kind = .file
        progress.fileOperationKind = .downloading
        progress.fileURL = package
        let id = UUID()
        if completion != "unknown" {
            observer.add(progress, id: id)
            service.queue.sync {}
        }
        let extracted = root.appendingPathComponent("unrelated extracted name", isDirectory: true)
        try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: false)
        try FileManager.default.removeItem(at: package)
        func finish() {
            progress.fileURL = extracted
            progress.completedUnitCount = 10
            observer.remove(id)
            service.queue.sync {}
        }
        if completion == "before" { finish() }
        if completion == "cancelled" { progress.cancel(); observer.remove(id); service.queue.sync {} }
        service.scan()
        suite.expect(wait { service.refreshes > 0 && !service.scanning },
                     "\(completion): the folder scan sees the missing package")
        if completion == "after" { finish() }
        if completion == "stopped" { service.stop() }
    }
}
