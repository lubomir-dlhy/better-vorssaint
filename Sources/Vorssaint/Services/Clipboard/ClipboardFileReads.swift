// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Combine

/// What the clipboard views ask the disk about copied files while they draw.
/// A disk that answers is read on every draw. A sleeping disk or a network
/// volume that stopped answering holds the main thread only for `patience`:
/// the view shows the last known answer and draws again when a new one lands.
/// Main thread only.
final class ClipboardFileReads: ObservableObject {
    static let shared = ClipboardFileReads()

    private final class Read {
        let lock = NSLock()
        let done = DispatchSemaphore(value: 0)
        var isDone = false
        var isLate = false
        var value: Any?
        var took: TimeInterval = 0
    }

    /// Each volume has its own queue, so one that hangs delays no other.
    private final class Volume {
        let queue = DispatchQueue(label: "com.vorssaint.clipboard-file-reads", qos: .userInteractive)
        /// Set by a late answer until a quick one: nobody waits meanwhile.
        var isSlow = false
    }

    private struct Icon: Equatable {
        let image: NSImage
        // Every lookup makes a new image, and that alone is no reason to draw again.
        static func == (_: Icon, _: Icon) -> Bool { true }
    }

    private let patience: TimeInterval
    /// What this turn of the main loop may still spend waiting.
    private var patienceLeft: TimeInterval
    private var volumes: [String: Volume] = [:]
    private var known: [String: Any] = [:]
    /// Being read, or read late a moment ago: the known answer stands, or one
    /// late file would have every other one on screen read again.
    private var awaited: Set<String> = []

    init(patience: TimeInterval = 0.1) {
        self.patience = patience
        patienceLeft = patience
    }

    /// The icon of a file, nil while it is not known.
    func icon(atPath path: String) -> NSImage? {
        answer("icon", about: [path]) { Icon(image: NSWorkspace.shared.icon(forFile: path)) }?.image
    }

    /// The one icon that stands for all the files.
    func icon(forFiles paths: [String]) -> NSImage? {
        answer("shared icon", about: paths) { NSWorkspace.shared.icon(forFiles: paths).map(Icon.init) }?.image
    }

    /// `question` tells apart what is read about the same files.
    func answer<Value: Equatable>(_ question: String, about paths: [String],
                                  _ work: @escaping () -> Value?) -> Value? {
        let key = ([question] + paths).joined(separator: "\n")
        guard !awaited.contains(key) else { return known[key] as? Value }
        let name = Self.volumeName(of: paths.first ?? "")
        let volume = volumes[name] ?? Volume()
        volumes[name] = volume
        let read = Read()
        volume.queue.async { [self] in
            let started = ProcessInfo.processInfo.systemUptime
            let value = work()
            let isLate = read.lock.withLock {
                read.isDone = true
                read.value = value
                read.took = ProcessInfo.processInfo.systemUptime - started
                return read.isLate
            }
            read.done.signal()
            guard isLate else { return }
            DispatchQueue.main.async { [self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in awaited.remove(key) }
                volume.isSlow = read.took > patience / 5
                guard known[key] as? Value != value else { return }
                remember(value, for: key)
                objectWillChange.send()
            }
        }
        if !volume.isSlow, patienceLeft > 0 { wait(for: read) }
        let isDone = read.lock.withLock {
            read.isLate = !read.isDone
            return read.isDone
        }
        guard isDone else {
            volume.isSlow = true
            awaited.insert(key)
            return known[key] as? Value
        }
        remember(read.value, for: key)
        return read.value as? Value
    }

    private func wait(for read: Read) {
        if patienceLeft == patience {
            DispatchQueue.main.async { [self] in patienceLeft = patience }
        }
        let started = ProcessInfo.processInfo.systemUptime
        _ = read.done.wait(timeout: .now() + patienceLeft)
        patienceLeft -= ProcessInfo.processInfo.systemUptime - started
    }

    private func remember(_ value: Any?, for key: String) {
        if known.count >= 512 { known.removeAll() }
        known[key] = value
    }

    static func volumeName(of path: String) -> String {
        let parts = path.split(separator: "/", maxSplits: 2)
        return parts.count > 1 && parts[0] == "Volumes" ? String(parts[1]) : ""
    }
}
