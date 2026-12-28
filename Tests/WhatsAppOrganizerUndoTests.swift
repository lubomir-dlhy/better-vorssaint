// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Saved undo runs keep only the records the run changed. Whether a run can be
/// undone, and what undoing it restores, must match the full record lists.
enum WhatsAppOrganizerUndoTests {
    static func run(_ suite: TestSuite) {
        let defaults = UserDefaults.standard
        let domain = "vorss.tests.whatsapp-undo"
        defaults.removePersistentDomain(forName: domain)
        defer { defaults.removePersistentDomain(forName: domain) }

        func record(_ path: Int, version: Int = 0) -> Record {
            Record(digest: "digest-\(path)-\(version)", destinationPath: "/Café/🙂 \(path).jpg",
                   originalName: "\(path).jpg", size: Int64(path),
                   organizedAt: Date(timeIntervalSinceReferenceDate: 0.1 * Double(path + version * 7)))
        }
        // Record order is unspecified between equal dates, so compare by path.
        func sorted(_ records: [Record]) -> [Record] { records.sorted { $0.destinationPath < $1.destinationPath } }

        var generator = SystemRandomNumberGenerator()
        var sameDecision = true, sameResult = true, sameActions = true
        var allowed = 0, refused = 0
        for _ in 0..<400 {
            func pick(_ chance: Int) -> Bool { Int.random(in: 0..<100, using: &generator) < chance }
            func changed(_ records: [Record], _ chance: Int) -> [Record] {
                var next = records.filter { _ in !pick(chance) }
                    .map { pick(chance) ? record(Int($0.size), version: 1) : $0 }
                if pick(60) { next.append(record(Int.random(in: 0..<40, using: &generator), version: 2)) }
                return next
            }
            let before = (0..<Int.random(in: 0..<30, using: &generator)).map { record($0) }
            let after = changed(before, 8)
            let current = pick(50) ? after + [record(90)] : changed(after, 40)
            let full = UndoTransaction(
                id: UUID(), actions: [.init(kind: .move, currentPath: "/a", restorePath: "/b"),
                                      .init(kind: .trash, currentPath: "/c", restorePath: nil)],
                recordsBefore: before, recordsAfter: after, createdAt: Date(timeIntervalSinceReferenceDate: 1.5))
            saveUndoTransactions([full])
            guard let saved = loadUndoTransactions().first else {
                suite.expect(false, "a saved undo run loads again")
                return
            }
            let expected = recordsAllowUndo(full, current: current)
            if expected { allowed += 1 } else { refused += 1 }
            sameDecision = sameDecision && recordsAllowUndo(saved, current: current) == expected
            sameResult = sameResult && sorted(recordsAfterUndo(saved, current: current))
                == sorted(recordsAfterUndo(full, current: current))
            sameActions = sameActions && saved.id == full.id && saved.createdAt == full.createdAt
                && saved.actions.map(\.currentPath) == ["/a", "/c"]
                && saved.actions.map(\.restorePath) == ["/b", nil]
        }
        suite.expect(allowed > 20 && refused > 20 && sameDecision,
                     "a saved run is undoable exactly when its full record lists say so")
        suite.expect(sameResult, "undoing a saved run restores the same records as its full lists")
        suite.expect(sameActions, "a saved run keeps its identity, date and file moves")

        let history = (0..<2_000).map { record($0) }
        saveUndoTransactions((0..<20).map { run in
            UndoTransaction(id: UUID(), actions: [], recordsBefore: history,
                            recordsAfter: history + [record(3_000 + run)], createdAt: Date())
        })
        let stored = loadUndoTransactions()
        suite.expect(stored.count == 20 && stored.allSatisfy { $0.recordsBefore.isEmpty && $0.recordsAfter.count == 1 },
                     "a run that organized one file does not store the whole history twice")
    }
}
