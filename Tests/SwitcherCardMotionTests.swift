// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// Moves the selection onto and off the real cards and records which of their
/// texts take part in the animation.
enum SwitcherCardMotionTests {
    static var animated: [String: Bool] = [:]
    static var pass = 0

    /// Stands in for SwiftUI's own inside the cards, which are nested here.
    struct Text: View {
        let string: String
        /// Changes each time, so a text whose own style stays the same reports too.
        let pass = SwitcherCardMotionTests.pass
        init(_ string: String) { self.string = string }
        var body: some View {
            SwiftUI.Text(string).opacity(pass % 2 == 0 ? 1 : 0.5).transaction { transaction in
                let moves = transaction.animation != nil
                SwitcherCardMotionTests.animated[string] = SwitcherCardMotionTests.animated[string] == true || moves
            }
        }
    }

    static func run(_ suite: TestSuite) {
        let window = SwitcherItem.window(id: 4_000_000_001, title: "Notes", appName: "Editor", pid: -7,
                                         isOnScreen: true, frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let appEntry = SwitcherItem.appOnly(appName: "Finder", pid: -8)
        let noWindow = L10n.shared.s.switcherNoOpenWindow
        func card(_ item: SwitcherItem, _ selected: Bool) -> AnyView {
            AnyView(WindowCard(window: item, preview: nil, isSelected: selected, animatesSelection: true,
                               onCommit: {}, onClose: {}))
        }
        func tile(_ selected: Bool) -> AnyView {
            AnyView(SwitcherIconTile(window: window, windowCount: 3, showsWindowTitle: false, isSelected: selected,
                                     animatesSelection: true, onCommit: {}))
        }
        let cases: [(name: String, title: String, moving: String?, view: (Bool) -> AnyView)] = [
            ("window card", "Notes", nil, { card(window, $0) }),
            ("app card", "Finder", noWindow, { card(appEntry, $0) }),
            ("icon tile", "Editor", "3", tile),
        ]
        for entry in cases {
            let host = NSHostingView(rootView: entry.view(false))
            host.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
            host.layoutSubtreeIfNeeded()
            for selected in [true, false] {
                animated = [:]
                pass += 1
                host.rootView = entry.view(selected)
                host.layoutSubtreeIfNeeded()
                suite.expect(animated[entry.title] == false,
                             "\(entry.name): the title changes weight at once (selected \(selected))")
                if let moving = entry.moving {
                    suite.expect(animated[moving] == true,
                                 "\(entry.name): the rest still springs (selected \(selected))")
                }
            }
        }
    }
}
