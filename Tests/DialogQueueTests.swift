// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// Dialogs asked for from a main-queue block, with the modal loop played by a
/// stand-in. One opened inside that block would hold the queue until it closed.
enum DialogQueueTests {
    /// Called where the modal loop would run.
    static func mainQueueIsServed() -> Bool {
        var served = false
        DispatchQueue.main.async { served = true }
        let limit = Date(timeIntervalSinceNow: 0.3)
        while !served, Date() < limit { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }
        return served
    }

    final class NSAlert {
        static var served: [Bool] = []
        static var texts: [String] = []
        var alertStyle = AppKit.NSAlert.Style.warning
        var messageText = "", informativeText = ""
        let window = NSWindow()
        @discardableResult func addButton(withTitle title: String) -> NSButton { NSButton() }
        func beginSheetModal(for window: NSWindow) { Self.served.append(false) }
        @discardableResult func runModal() -> NSApplication.ModalResponse {
            Self.texts.append(informativeText)
            Self.served.append(DialogQueueTests.mainQueueIsServed())
            return .alertFirstButtonReturn
        }
    }
    enum NSApp { static func activate(ignoringOtherApps: Bool) {} }
    enum L10n {
        static let shared = (s: Strings.enUS, language: AppLanguage.enUS)
    }
    enum NotchService { static let shared = (presentationWindow: NSWindow?.none, none: 0) }
    enum SettingsRouter {
        static let shared = Router()
        struct Router { func request(_ destination: Int) {} }
    }
    enum AppFeature { static let brightness = (settingsDestination: 0, none: 0) }
    enum UserDefaults {
        static let domain = "com.vorssaint.tests.dialog-queue"
        static let standard = Foundation.UserDefaults(suiteName: domain)!
    }
    class State {
        let strings = RecorderFeatureStrings.enUS
        let panel: NSWindow? = nil, dockedPanel: NSWindow? = nil
        var isTerminating = false
        var settingsOpened = 0
        func brightnessSetupNeeded() -> Bool { true }
        func openSettingsWindow() { settingsOpened += 1 }
    }

    static func run(_ suite: TestSuite) {
        defer { UserDefaults.standard.removePersistentDomain(forName: UserDefaults.domain) }
        let host = Host()
        let state = DefaultsKey.brightnessUpdatePromptState
        UserDefaults.standard.set(BrightnessUpdatePromptInfo.pending, forKey: state)
        let dialogs: [(String, () -> Void)] = [
            ("a menu bar icon that stays hidden", { host.reportIconStillHidden("hint") }),
            ("the brightness invitation", { host.showBrightnessUpdatePromptIfNeeded() }),
            ("a full disk", { host.reportNoSpace() }),
            ("a failed Shelf delivery", { host.reportPromiseDeliveryProblem(title: "title", body: "body") }),
        ]
        for (name, ask) in dialogs {
            NSAlert.served = []
            DispatchQueue.main.async(execute: ask)
            let limit = Date(timeIntervalSinceNow: 5)
            while NSAlert.served.isEmpty, Date() < limit { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }
            suite.expect(NSAlert.served == [true], "\(name) is reported once and leaves the main queue running")
        }
        suite.expect(NSAlert.texts.first == "hint" && NSAlert.texts.last == "body", "the dialogs keep their text")
        suite.expect(host.settingsOpened == 1
                     && UserDefaults.standard.string(forKey: state) == BrightnessUpdatePromptInfo.handled,
                     "accepting the brightness invitation still opens Settings and settles it")
    }
}
