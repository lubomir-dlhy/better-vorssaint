// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// The results list reads flat rows, and one query is matched once however
/// often the window redraws.
enum SettingsSearchRowTests {
    static func run(_ suite: TestSuite) {
        let pages: [SettingsPage] = [.general, .about, .advanced, .support]
        let words = ["Écran", "ecran", "Window", "window snap", "Glide", "", "e", "日本 e", "E"]
        let items = pages.enumerated().map { offset, page in
            SettingsSearchItem(id: .page(page), destination: FeatureSettingsDestination(page),
                               title: ["Écran", "Clipboard", "Extra", "Glide"][offset], icon: "gear",
                               keywords: (0..<9).map { words[($0 * (offset + 1)) % words.count] + "\($0 % 4)" }, feature: .cleaner)
        }
        func groups(_ query: String) -> [SettingsSearchGroup] {
            SettingsSearchSupport.groupedMatchingItems(query: query, items: items, isAvailable: { _ in true })
        }

        for query in ["e", "é", "window", "clip", "glide", "3", "zzz", " ", "日本"] {
            let found = groups(query)
            let rows = SettingsSearchSupport.rows(of: found)
            // The order the arrow keys walk: a page only when its own title matches.
            let selectable = found.flatMap { ($0.parentMatches ? [$0.parentSuggestion] : []) + $0.suggestions }.map(\.id)
            suite.expect(rows.map(\.id) == found.flatMap { [$0.parentSuggestion.id] + $0.suggestions.map(\.id) },
                         "every page and setting found for \"\(query)\" has one row, in order")
            suite.expect(Set(rows.map(\.id)).count == rows.count, "rows for \"\(query)\" have their own identity")
            suite.expect(rows.allSatisfy { row in row.index == selectable.firstIndex(of: row.id) },
                         "rows for \"\(query)\" keep the place the arrow keys give them")
        }
        suite.expect(groups("e").contains { !$0.parentMatches } && groups("e").contains(where: \.parentMatches),
                     "the sample has pages that match and pages that only hold matches")

        let memo = SettingsSearchMemo()
        var questions = 0
        func search(_ query: String) -> [SettingsSearchSuggestion.ID] {
            SettingsSearchSupport.rows(of: memo.groups(query: query, items: items, isAvailable: { _ in
                questions += 1
                return true
            })).map(\.id)
        }
        let first = search("e")
        let asked = questions
        suite.expect(asked > 0 && first == SettingsSearchSupport.rows(of: groups("e")).map(\.id),
                     "a new query is matched")
        for _ in 0..<5 { suite.expect(search("e") == first, "a redraw shows the same results") }
        suite.expect(questions == asked, "a redraw does not match the query again")
        suite.expect(search("glide") == SettingsSearchSupport.rows(of: groups("glide")).map(\.id) && questions > asked,
                     "another query is matched afresh")
        let before = questions
        memo.reset()
        _ = search("glide")
        suite.expect(questions > before, "changed items are matched again")

        let path = "Sources/Vorssaint/UI/Settings/SettingsView.swift"
        let source = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        let rowsView = source.components(separatedBy: "private func searchResultRows(").last?
            .components(separatedBy: "private func handleSearchKey(").first ?? ""
        suite.expect(rowsView.contains("ForEach(SettingsSearchSupport.rows(") && !rowsView.contains(".id("),
                     "result rows carry no .id, which would make the list build all of them")
    }
}
