// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CryptoKit
import Darwin
import Foundation

/// Hashing a file must cost the memory of one block, however long it is.
enum WhatsAppOrganizerHashTests {
    static func run(_ suite: TestSuite) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("whatsapp-hash-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let block = 1_048_576
        for size in [0, 1, block - 1, block, block + 1, 3 * block, 3 * block + 7] {
            let url = folder.appendingPathComponent("file-\(size)")
            let data = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) })
            try? data.write(to: url)
            let expected = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            suite.expect((try? sha256(of: url)) == expected, "a file of \(size) bytes hashes to its SHA-256")
        }
        suite.expect((try? sha256(of: folder.appendingPathComponent("missing"))) == nil,
                     "a missing file has no hash")
        suite.expect((try? sha256(of: folder)) == nil, "a folder has no hash")

        // Holds no data on disk, but reads as 128 MB.
        let long = folder.appendingPathComponent("long")
        FileManager.default.createFile(atPath: long.path, contents: nil)
        truncate(long.path, off_t(128 * block))
        autoreleasepool {
            let before = footprint()
            let hash = try? sha256(of: long)
            let growth = (footprint() - before) / block
            suite.expect(hash != nil && growth < 32,
                         "hashing 128 MB frees each block before the next, grew \(growth) MB")
        }
    }

    private static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }
}
