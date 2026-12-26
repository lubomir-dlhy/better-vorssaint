// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// A tab leaves the panel and the Dynamic Island once none of its gate
/// features is installed, so a row whose feature the gate leaves out is
/// unreachable when that feature is the only one installed. The sections and
/// rows are the production enums, generated from source.
enum MenuPanelSectionGateContract {
    struct FanSymbol {
        struct Fans { struct Snapshot { let isCooling: Bool }; let snapshot: Snapshot }
        struct Focus { let popoverIsVisible: Bool }
        let isFanControl: Bool
        let inIsland: Bool
        let fanControl: Fans
        let panelFocus: Focus
    }

    static func run(_ suite: TestSuite) {
        suite.expect(ControlPanelItem.allCases.contains { $0.feature == .smoothScroll },
                     "installed smooth scrolling has a menu bar control")
        suite.expect(PanelSectionID.controls.featureGate.contains(.smoothScroll),
                     "smooth scrolling alone keeps the Controls tab available")
        suite.expect(ControlCategory.category(for: .smoothScroll) == .inputDevices,
                     "smooth scrolling appears in Mouse & keyboard")
        let savedOrder = ControlPanelItem.allCases.filter { $0 != .smoothScroll }.map(\.rawValue)
        let restoredOrder = Defaults.sanitizedPanelItemOrder(savedOrder.joined(separator: ","),
                                                           defaultOrder: ControlPanelItem.allCases.map(\.rawValue))
        suite.expect(restoredOrder == savedOrder + [ControlPanelItem.smoothScroll.rawValue],
                     "existing custom control orders gain smooth scrolling without losing their order")
        func expectGate(_ section: PanelSectionID, keeps features: [AppFeature], _ rows: String) {
            let missing = features.filter { !section.featureGate.contains($0) }.map(\.rawValue)
            suite.expect(missing.isEmpty,
                         "every \(rows) row keeps the \(section.rawValue) tab available, missing \(missing)")
        }
        expectGate(.controls, keeps: ControlPanelItem.allCases.map(\.feature), "control")
        expectGate(.utilities, keeps: UtilityPanelItem.allCases.map(\.feature), "utility")
        expectGate(.toggles, keeps: QuickToggleAction.allCases.map(\.feature), "quick toggle")
        expectGate(.system, keeps: [.connectedDevices], "connected devices")
        func animates(cooling: Bool, island: Bool, popover: Bool, tab: PanelSectionID = .fanControl) -> Bool {
            FanSymbol(isFanControl: tab == .fanControl, inIsland: island,
                      fanControl: .init(snapshot: .init(isCooling: cooling)),
                      panelFocus: .init(popoverIsVisible: popover)).animates
        }
        suite.expect(animates(cooling: true, island: false, popover: true)
                        && animates(cooling: true, island: true, popover: false),
                     "the Fan Control tab animates while the fans cool in an open panel or island")
        suite.expect(!animates(cooling: true, island: false, popover: false),
                     "the Fan Control tab stops animating once the panel closes")
        suite.expect(!animates(cooling: false, island: false, popover: true)
                        && !animates(cooling: false, island: true, popover: true),
                     "the Fan Control tab stays still while the fans are not cooling")
        suite.expect(!animates(cooling: true, island: false, popover: true, tab: .system),
                     "no other tab animates while the fans cool")
        let panel = (try? String(contentsOfFile: "Sources/Vorssaint/UI/MenuPanel/MenuPanelView.swift", encoding: .utf8))?
            .components(separatedBy: "\nstruct MenuPanelView: View {").dropFirst().first?
            .components(separatedBy: "\n}\n").first ?? ""
        suite.expect(panel.contains("FanCoolingSymbol(") && !panel.contains("FanControlService"),
                     "the whole panel does not follow the fans' heartbeat")
    }
}
