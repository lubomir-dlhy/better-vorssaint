// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation

/// The production cache pruning runs against made-up window lists, counting
/// how often it asks for full window descriptions.
enum WindowPreviewPruneTests {
    static var listed: [UInt]? = []
    static var described: [CGWindowID]? = []
    static var descriptionReads = 0

    enum Bridge {
        static func windowIDList() -> CFArray? {
            guard let listed else { return nil }
            var values = listed.map { UnsafeRawPointer(bitPattern: $0) }
            return CFArrayCreate(nil, &values, values.count, nil)
        }
    }

    final class Provider {
        typealias SpaceWindowBridge = Bridge
        static let cacheLimit = 1000
        static let cacheByteBudget = 64 * 1024 * 1024
        let cache = ThumbnailCache<CGWindowID, NSNumber>(byteBudget: cacheByteBudget, eviction: .callerDriven)
        var lastTouched: [CGWindowID: TimeInterval] = [:]

        init(_ ids: Set<CGWindowID>) {
            for id in ids {
                cache.insert(0, cost: 1, for: id)
                lastTouched[id] = 1
            }
        }

        static func CGWindowListCopyWindowInfo(_ option: CGWindowListOption, _ window: CGWindowID) -> CFArray? {
            descriptionReads += 1
            return described.map { ids in ids.map { [kCGWindowNumber as String: NSNumber(value: $0)] } as CFArray }
        }
    }

    private static func survivors(of cached: Set<CGWindowID>, active: Set<CGWindowID> = []) -> Set<CGWindowID> {
        let provider = Provider(cached)
        provider.pruneCache(keeping: active)
        return Set(provider.cache.keys)
    }

    /// What reading every description kept.
    private static func expected(of cached: Set<CGWindowID>) -> Set<CGWindowID> {
        described.map { cached.intersection($0) } ?? cached
    }

    static func run(_ suite: TestSuite) {
        var equal = true
        descriptionReads = 0
        for _ in 0..<300 {
            let windows = (0..<Int.random(in: 1...120)).map { _ in CGWindowID.random(in: 1...400) }
            let desktop = (0..<Int.random(in: 0...6)).map { _ in CGWindowID.random(in: 1000...1100) }
            let cached = Set((0..<Int.random(in: 0...80)).map { _ in CGWindowID.random(in: 1...400) })
            described = windows
            listed = (windows + desktop).shuffled().map(UInt.init)
            equal = equal && survivors(of: cached) == expected(of: cached)
        }
        suite.expect(equal, "pruning by window id keeps the same previews as reading every description")
        suite.expect(descriptionReads == 0, "pruning reads no window descriptions while the id list works")

        let cached: Set<CGWindowID> = [1, 2, .max]
        described = [2, .max]
        for (list, name): ([UInt]?, String) in [(nil, "missing"), ([], "empty"), ([1, 0], "null id"),
                                                ([1, UInt(UInt32.max) + 1], "oversized id")] {
            listed = list
            descriptionReads = 0
            suite.expect(survivors(of: cached) == [2, .max] && descriptionReads == 1,
                         "an unusable id list (\(name)) falls back to the window descriptions")
        }
        listed = nil
        described = nil
        suite.expect(survivors(of: cached) == cached, "previews stay when no window list can be read")
        described = []
        suite.expect(survivors(of: cached).isEmpty, "an empty description list still clears the previews")
    }
}
