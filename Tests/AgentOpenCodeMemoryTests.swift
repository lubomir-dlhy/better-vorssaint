// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Darwin
import Foundation
import SQLite3

/// A first read hands over months of messages in one go; each must be freed
/// before the next.
enum AgentOpenCodeMemoryTests {
    static func run(_ suite: TestSuite) {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("opencode-memory-\(UUID().uuidString).db").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let count = 20_000
        var db: OpaquePointer?
        guard sqlite3_open(path, &db) == SQLITE_OK, sqlite3_exec(db, """
            PRAGMA journal_mode = OFF;
            CREATE TABLE session (id TEXT PRIMARY KEY, directory TEXT, parent_id TEXT);
            CREATE TABLE message (id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER,
                                  time_updated INTEGER, data TEXT);
            INSERT INTO session VALUES ('s', '/Users/dev/app', NULL);
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < \(count))
            INSERT INTO message SELECT 'm' || i, 's', 1000 + i, 1000 + i, json_object(
                'role', 'assistant', 'modelID', 'model', 'finish', 'stop', 'cost', 0.5,
                'time', json_object('created', 1000 + i, 'completed', 1001 + i),
                'path', json_object('cwd', '/Users/dev/app'),
                'tokens', json_object('input', i, 'output', 5, 'cache', json_object('read', 1, 'write', 2)))
            FROM n;
            """, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db)
            suite.expect(false, "the OpenCode memory fixture could not be written")
            return
        }
        sqlite3_close(db)

        autoreleasepool {
            let cursor = AgentLogCursor(path: path, provider: .opencode)
            var seen = 0, inOrder = true
            let before = footprint()
            AgentOpenCodeReader.readAppended(cursor) { line in
                seen += 1
                if seen % 1_000 == 0 {
                    let id = (try? JSONSerialization.jsonObject(with: line) as? [String: Any])?["id"] as? String
                    inOrder = inOrder && id == "m\(seen)"
                }
            }
            let growth = (footprint() - before) >> 20
            suite.expect(seen == count && inOrder && cursor.offset == UInt64(count),
                         "a long first read hands over every OpenCode message in order")
            suite.expect(growth < 32, "a first read of \(count) OpenCode messages frees each one, grew \(growth) MB")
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
