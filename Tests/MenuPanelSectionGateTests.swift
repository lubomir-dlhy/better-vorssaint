// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation
import SwiftUI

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

/// The closed popover keeps the panel mounted while menu bar metrics go on
/// sampling. The shipped metric page and sections run here with stand-ins
/// that count how often a page that lists processes is put in the panel.
enum MenuPanelClosedListContract {
    static var built: [String] = []

    enum PanelSectionID {
        case keepAwake, brightness, mixer, system, network, disk, power, fanControl, utilities, controls, toggles, wallpaper
    }
    enum Metric { case cpu, connectedDevices }
    struct Page: View {
        init(_ name: String) { built.append(name) }
        var body: some View { Color.clear }
    }
    struct Other: View {
        var collapsible = true
        var body: some View { Color.clear }
    }
    typealias KeepAwakeCard = Other
    typealias BrightnessSection = Other
    typealias DiskSection = Other
    typealias PowerSection = Other
    typealias QuickControlsSection = Other
    typealias QuickTogglesSection = Other
    typealias WallpaperSection = Other
    struct OverlayScrollView<Content: View>: View {
        let content: Content
        init(measuredHeight: Binding<CGFloat>, @ViewBuilder content: () -> Content) { self.content = content() }
        var body: some View { content }
    }

    class Fixture {
        var panelFocus = (popoverIsVisible: false, request: 0)
        var notchSize: CGSize?
        var selectedMetric: Metric? = .cpu
        var focusedSection: PanelSectionID?
        @State var metricContentHeight: CGFloat = 0
        @State var updateBannerHeight: CGFloat = 0
        let showBrightness = true, showMixer = true, showSystem = true, showNetwork = true, showDisk = true,
            showPower = true, showFanControl = true, showWallpaper = true
        let mediaHost = 0, metricScrollHeight: CGFloat = 0, metricPanelHeight: CGFloat = 0
        let header = Color.clear, footer = Color.clear
        let startCleaning = {}
        func MetricDetailView(kind: Metric) -> Page { Page("metric") }
        func NetworkSection(collapsible: Bool) -> Page { Page("network") }
        func FanControlSection(collapsible: Bool) -> Page { Page("fans") }
        func SystemSection(collapsible: Bool, action: () -> Void) -> Page { Page("system") }
        func UtilitiesSection(mediaHost: Int, collapsible: Bool, startCleaning: () -> Void) -> Page { Page("utilities") }
        func UpdateBanner() -> Color { .clear }
        func mixerOrPrioritySection(collapsible: Bool) -> Other { Other() }
        func metricNavigationHeader(_ metric: Metric) -> Color { .clear }
    }

    static func run(_ suite: TestSuite) {
        func pages(open: Bool, island: Bool = false, _ show: (Panel) -> Void) -> [String] {
            built = []
            let panel = Panel()
            panel.panelFocus.popoverIsVisible = open
            panel.notchSize = island ? .zero : nil
            show(panel)
            return built
        }
        suite.expect(pages(open: true) { _ = $0.metricPanel } == ["metric"], "an open panel shows the metric page")
        suite.expect(pages(open: false) { _ = $0.metricPanel }.isEmpty,
                     "a closed panel lets go of the metric page, which would go on listing processes")
        suite.expect(pages(open: true) { _ = $0.section(for: .network) } == ["network"]
                        && pages(open: false, island: true) { _ = $0.section(for: .network) } == ["network"],
                     "the Network tab shows in an open panel and in the island")
        suite.expect(pages(open: false) { _ = $0.section(for: .network) }.isEmpty,
                     "a closed panel lets go of the Network tab, which would go on running nettop")
        suite.expect(pages(open: false) { _ = $0.section(for: .system) } == ["system"],
                     "a closed panel keeps the System tab, with the rows it had expanded")
    }
}

extension View {
    func reportHeight(_ height: Binding<CGFloat>) -> Self { self }
    func panelGlassSurface() -> Self { self }
}
