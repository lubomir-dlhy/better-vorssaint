// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// Runs the wheel's and the snippet library's own action methods against a
/// clock that stands still.
enum PanelActionDelayTests {
    static var ran: [(name: String, at: TimeInterval)] = []
    static func record(_ name: String) { ran.append((name, Clock.time)) }

    enum Clock {
        static var time: TimeInterval = 0
        static var jobs: [(at: TimeInterval, body: () -> Void)] = []
        static func finish(until end: TimeInterval = .infinity) {
            while let job = jobs.first, job.at <= end {
                jobs.removeFirst()
                time = job.at
                job.body()
            }
        }
    }
    struct Instant {
        let value: TimeInterval
        static func now() -> Instant { Instant(value: Clock.time) }
        static func +(lhs: Instant, rhs: TimeInterval) -> Instant { Instant(value: lhs.value + rhs) }
    }
    enum DispatchQueue {
        static let main = Scheduler()
        struct Scheduler {
            func asyncAfter(deadline: Instant, execute body: @escaping () -> Void) {
                Clock.jobs.append((deadline.value, body))
            }
        }
    }
    enum ScreenshotService {
        static let shared = Actions()
        struct Actions {
            func capture() { record("ScreenshotService.capture") }
        }
    }
    enum ScreenRecorderService {
        static let shared = Actions()
        struct Actions {
            func toggle() { record("ScreenRecorderService.toggle") }
        }
    }
    enum ColorSamplerService {
        static let shared = Actions()
        struct Actions {
            func pick() { record("ColorSamplerService.pick") }
        }
    }
    enum ScreenTextService {
        static let shared = Actions()
        struct Actions {
            func capture() { record("ScreenTextService.capture") }
        }
    }
    enum MicMuteService {
        static let shared = Actions()
        struct Actions {
            func toggle() { record("MicMuteService.toggle") }
        }
    }
    enum ClipboardHistoryService {
        static let shared = Actions()
        struct Actions {
            func showHistoryWindow() { record("ClipboardHistoryService.showHistoryWindow") }
        }
    }
    enum QuickLauncherService {
        static let shared = Actions()
        struct Actions {
            func show() { record("QuickLauncherService.show") }
        }
    }
    enum CameraPreviewService {
        static let shared = Actions()
        struct Actions {
            func show() { record("CameraPreviewService.show") }
        }
    }
    enum ScratchpadService {
        static let shared = Actions()
        struct Actions {
            func show() { record("ScratchpadService.show") }
        }
    }
    enum ShelfService {
        static let shared = Actions()
        struct Actions {
            func summon() { record("ShelfService.summon") }
        }
    }
    enum AppUpdatesService {
        static let shared = Actions()
        struct Actions {
            func check() { record("AppUpdatesService.check") }
        }
    }
    enum CleaningModeManager {
        static let shared = Actions()
        struct Actions {
            func activate() { record("CleaningModeManager.activate") }
        }
    }
    enum KeepAwakeManager {
        static let shared = Actions()
        struct Actions {
            func toggle() { record("KeepAwakeManager.toggle") }
        }
    }
    enum QuickTogglesService {
        static let shared = Actions()
        struct Actions {
            func toggleDarkMode() { record("QuickTogglesService.toggleDarkMode") }
            func emptyTrash() { record("QuickTogglesService.emptyTrash") }
            func showQuitApps() { record("QuickTogglesService.showQuitApps") }
            func ejectAllDisks() { record("QuickTogglesService.ejectAllDisks") }
            func toggleHiddenFiles() { record("QuickTogglesService.toggleHiddenFiles") }
            func toggleDesktopIcons() { record("QuickTogglesService.toggleDesktopIcons") }
            func lockScreen() { record("QuickTogglesService.lockScreen") }
            func turnDisplayOff() { record("QuickTogglesService.turnDisplayOff") }
            func startScreenSaver() { record("QuickTogglesService.startScreenSaver") }
        }
    }
    static func AXIsProcessTrusted() -> Bool { true }
    static func IsSecureEventInputEnabled() -> Bool { false }
    enum Permissions {
        static let shared = State()
        struct State { func requestAccessibility() {} }
    }
    enum NSWorkspace {
        static let shared = State()
        struct State { let frontmostApplication: App? = App() }
        struct App { let processIdentifier: pid_t = -1 }
    }
    enum CGEventSource {
        static var held: CGEventFlags = []
        static func flagsState(_ state: CGEventSourceStateID) -> CGEventFlags { held }
    }
    enum TextSnippetService {
        static func postExpansion(deleteCount: Int, typedTrigger: String, text: String,
                                  trailingKeyCode: CGKeyCode?, trailingFlags: CGEventFlags) {
            record("typed:\(text)")
        }
    }

    private static func checkSnippets(_ suite: TestSuite) {
        let library = SnippetLibrary()
        let snippet = TextSnippet(trigger: "hi", replacement: "Hello")
        CGEventSource.held = []
        let plain = time { library.insert(snippet) }
        suite.expect(plain?.names == ["hidden", "typed:Hello"] && ran.last.map { abs($0.at - 0.06) < 0.001 } == true,
                     "a picked snippet is typed after the settle beat alone: \(ran)")
        CGEventSource.held = .maskCommand
        ran = []
        Clock.jobs = []
        Clock.time = 0
        library.insert(snippet)
        Clock.finish(until: 0.3)
        suite.expect(ran.map(\.name) == ["hidden"], "a snippet waits while a modifier is still down")
        CGEventSource.held = []
        Clock.finish()
        suite.expect(ran.last?.name == "typed:Hello" && (0.35...0.4).contains(ran.last?.at ?? 0),
                     "a snippet is typed once the keyboard is clean")
    }

    private static func time(_ start: () -> Void) -> (names: [String], delay: TimeInterval)? {
        ran = []
        Clock.jobs = []
        Clock.time = 0
        start()
        Clock.finish()
        return ran.first.map { (ran.map(\.name), $0.at) }
    }

    static func run(_ suite: TestSuite) {
        checkSnippets(suite)
        let service = Service()
        var names: [String] = []
        for tool in RadialMenuTool.allCases {
            let result = time { service.run(tool) }
            names += result?.names ?? []
            let atOnce = tool == .micMute || tool == .keepAwake
            suite.expect(result?.delay == (atOnce ? 0 : 0.15),
                         "\(tool.rawValue) waits for the wheel only if it needs it gone")
        }
        for action in RadialMenuQuickToggle.allCases {
            let result = time { service.run(action) }
            names += result?.names ?? []
            let atOnce = [.darkMode, .ejectDisks, .hiddenFiles, .desktopIcons].contains(action)
            suite.expect(result?.delay == (atOnce ? 0 : 0.15),
                         "\(action.rawValue) waits for the wheel only if it needs it gone")
        }
        suite.expect(names.contains("MicMuteService.toggle") && names.contains("QuickTogglesService.toggleDarkMode")
                     && Set(names).count == names.count, "every wheel action runs its own service once")
    }
}
