// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Combine
import Foundation

enum WhatsAppSelectionTests {
    // All combinations of eligibility, exclusion and prior selection.
    static func candidates(_ count: Int) -> [WhatsAppDownloadManager.Candidate] {
        let root = URL(fileURLWithPath: "/synthetic", isDirectory: true)
        return (0..<count).map { i in
            let date = Date(timeIntervalSince1970: Double(i))
            return .init(id: String(i), url: root.appendingPathComponent("item-\(i)"),
                         size: Int64(i), downloadedAt: date, modifiedAt: date,
                         category: .image, managedRoot: root, allowsDescendants: false,
                         organized: i & 2 == 0, eligibleForRules: i & 1 != 0,
                         eligibleForAutomaticCleanup: i & 2 != 0,
                         excluded: i & 4 != 0, include: i & 8 != 0)
        }
    }

    static func run(_ suite: TestSuite) {
        for automatic in [false, true] {
            let manager = WhatsAppDownloadManager()
            let select = automatic ? manager.selectAutomaticRules : manager.selectRules
            var changes = 0
            var snapshots: [[WhatsAppDownloadManager.Candidate]] = []
            let change = manager.objectWillChange.sink { changes += 1 }
            let values = manager.$candidates.dropFirst().sink { snapshots.append($0) }
            withExtendedLifetime((change, values)) {
                select()
                suite.expect(changes == 0 && snapshots.isEmpty, "empty selection is silent")

                manager.candidates = candidates(16)
                changes = 0
                snapshots.removeAll()
                var expected = manager.candidates
                for i in expected.indices {
                    expected[i].include = (automatic ? [2, 3, 10, 11] : [1, 3, 9, 11]).contains(i)
                }
                select()
                suite.expect(manager.candidates == expected, "only include changes (automatic=\(automatic))")
                suite.expect(changes == 1 && snapshots == [expected],
                             "publish one complete selection (automatic=\(automatic))")
            }
        }
    }
}
