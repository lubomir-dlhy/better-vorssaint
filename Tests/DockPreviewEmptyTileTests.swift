// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices

/// Runs the production Dock hit test over tiles made for the test, counting
/// how often every running app is asked. Nothing is asked of the real Dock.
enum DockPreviewEmptyTileTests {
    final class App: Equatable {
        static func == (lhs: App, rhs: App) -> Bool { lhs === rhs }
    }
    struct Preferences {}
    struct Hit {
        let app: App
        let iconFrame: CGRect
        let preferences: Preferences
        var displayName: String? = nil
        var icon: NSImage? = nil
    }
    enum World {
        static var appsChanged: (() -> Void)?
        static var tileApp: App?
        static var label: App?
        static var url: URL?
        static var unpaired = false
        static var time: TimeInterval = 0
        static var searches = 0
    }

    class Service {
        typealias NSRunningApplication = App
        typealias DockHit = Hit
        final class NSWorkspace {
            static let shared = NSWorkspace()
            var runningApplications: [App] { [] }
            func observe(_ path: KeyPath<NSWorkspace, [App]>,
                         changeHandler: @escaping (NSWorkspace, Int) -> Void) -> Any {
                World.appsChanged = { changeHandler(self, 0) }
                return self
            }
        }
        struct DispatchQueue {
            static let main = DispatchQueue()
            func async(execute work: () -> Void) { work() }
        }
        final class ProcessInfo {
            static let processInfo = ProcessInfo()
            var systemUptime: TimeInterval { World.time }
        }
        enum WindowServerSupport { static func onScreenWindows() -> [Int] { [] } }
        enum DockClickSupport {
            static func dockOwnsPoint(_ point: CGPoint, windows: [Int], dockProcessID: pid_t, dockLayer: Int,
                                      ownProcessID: pid_t, accessibilityHitProcessID: () -> pid_t?) -> Bool { true }
        }
        enum DockTileResolver {
            enum TileResolution { case unknown, unpaired, instance(App) }
            static func resolution(forTile tile: AXUIElement) -> TileResolution {
                World.searches += 1
                if World.unpaired { return .unpaired }
                return World.tileApp.map { .instance($0) } ?? .unknown
            }
        }

        var emptyTile: DockPreviewEmptyTile?
        var cachedPreferences: Preferences? = Preferences()
        var tile = AXUIElementCreateApplication(1)
        func readDockPreferences() -> Preferences? { nil }
        func dockProcessID() -> pid_t? { 1 }
        func dockElement(at axPoint: CGPoint, dockPID: pid_t) -> AXUIElement? { tile }
        func elementAndParents(from element: AXUIElement) -> [AXUIElement] { [element] }
        func pid(of element: AXUIElement) -> pid_t? { 1 }
        func parallShortcutResolution(forDockElement element: AXUIElement) -> Hit? { nil }
        func appKitFrame(of element: AXUIElement) -> CGRect? { CGRect(x: 0, y: 0, width: 50, height: 50) }
        func applicationByLabel(forDockElement element: AXUIElement) -> App? { World.label }
        func urlAttribute(_ element: AXUIElement) -> URL? { World.url }
    }

    static func run(_ suite: TestSuite) {
        let service = Service(), editor = App(), browser = App()
        func hits(_ moves: Int = 1) -> App? {
            World.searches = 0
            var found: App?
            for _ in 0..<moves { found = service.dockHit(at: .zero)?.app }
            return found
        }
        World.url = URL(fileURLWithPath: "/Applications/Editor.app")
        suite.expect(hits(30) == nil && World.searches == 1,
                     "moving over the tile of a closed app asks the running apps once: \(World.searches)")
        World.tileApp = editor
        World.appsChanged?()
        suite.expect(hits() === editor, "an app that just opened is found on the next move")
        suite.expect(hits(5) === editor && World.searches == 5, "the tile of a running app is resolved on every move")

        World.tileApp = nil
        _ = hits()
        service.tile = AXUIElementCreateApplication(2)
        World.tileApp = browser
        suite.expect(hits() === browser, "the next tile is resolved on its own")

        World.tileApp = nil
        _ = hits()
        World.label = browser
        suite.expect(hits() == nil && World.searches == 0, "the answer stands while nothing changed")
        World.time += 1
        suite.expect(hits() === browser, "an app that only now shows in the Dock is found within a second")

        World.label = nil
        World.url = nil
        World.time += 1
        suite.expect(hits(3) == nil && World.searches == 3, "a Dock that did not answer is asked again on the next move")
        World.url = URL(fileURLWithPath: "/Applications/Editor.app")
        World.unpaired = true
        suite.expect(hits(3) == nil && World.searches == 3, "a tile waiting for its instance is asked again on the next move")
        World.unpaired = false
    }
}
