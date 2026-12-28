// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Combine
import Foundation

/// The production catalog rebuild, grouping and VoiceOver label, with only
/// the microphone row and a controllable publisher behind the open bar.
enum CommandBarMicMuteTests {
    enum AppFeature {
        case micMute
        var isAvailable: Bool { true }
    }

    final class MicMuteService {
        struct Warning { let message: String }
        static let shared = MicMuteService()
        @Published var isMuted = false
        @Published var warning: Warning?
        var controlSymbol: String { warning != nil ? "exclamationmark.triangle" : "mic" }
        func toggle() {}
    }

    enum CommandBarCatalog {
        typealias AppFeature = CommandBarMicMuteTests.AppFeature
        typealias MicMuteService = CommandBarMicMuteTests.MicMuteService
        static func area(_ feature: AppFeature) -> String { "Microphone tools" }
        static func roleShortcut(_ role: AppFeature) -> GlobalShortcut? { nil }
        static func emojiEntries(bar: CommandBarFeatureStrings) -> [CommandBarEntry] { [] }
    }

    final class Bar {
        typealias CommandBarCatalog = CommandBarMicMuteTests.CommandBarCatalog
        typealias AppFeature = CommandBarMicMuteTests.AppFeature
        typealias MicMuteService = CommandBarMicMuteTests.MicMuteService
        struct L10n {
            static let shared = Self()
            let language = AppLanguage.enUS
        }
        struct Permissions {
            static let shared = Self()
            let accessibility = true
        }
        struct EmojiInputs: Equatable {
            let language: AppLanguage
            let skinTone: String
            let accessibility: Bool
        }
        let finderAutomationDenied = false
        var catalog: [CommandBarEntry] = []
        var builtEmojiInputs: EmojiInputs?
        var builtLanguage: AppLanguage?
        var emojiEntries: [CommandBarEntry] = []
        var micMuteChanges: AnyCancellable?
        var presentationLifecycle = CommandBarPresentationLifecycle()
        let presentationID = UUID()
        var pendingAnswerRefresh: UUID?
        var isVisible = true
        let text = FeatureStrings.commandBar(.enUS)
        var service: Bar { self }
        var refreshes = 0
        func refreshResults() { refreshes += 1 }
        func indexEntries() {}
        func rowShortcut(for entry: CommandBarEntry) -> GlobalShortcut? { nil }
        func isPinned(_ entry: CommandBarEntry) -> Bool { false }
    }

    static func run(_ suite: TestSuite) {
        let mic = MicMuteService.shared
        mic.isMuted = false
        mic.warning = nil
        let bar = Bar()
        bar.presentationLifecycle.beginHome(bar.presentationID)
        bar.presentationLifecycle.completeHomeHydration(bar.presentationID, isVisible: true)
        bar.rebuildCatalog()
        func waitForRefresh(after previous: Int) {
            let deadline = Date().addingTimeInterval(1)
            while bar.refreshes == previous && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
        }
        mic.isMuted = true
        waitForRefresh(after: 0)
        suite.expect(bar.catalog.first?.title == Strings.enUS.micUnmuteName,
                     "an open command bar reflects a microphone toggle elsewhere")
        let active = bar.refreshes
        mic.warning = .init(message: Strings.enUS.micMutePartialHUD)
        waitForRefresh(after: active)
        suite.expect(bar.refreshes > active && bar.catalog.first.map(bar.accessibilityLabel)?.contains(Strings.enUS.micMutePartialHUD) == true,
                     "losing coverage without toggling refreshes the visible microphone row")
        bar.rebuildCatalog()
        guard let row = bar.catalog.first else { return suite.expect(false, "missing microphone action") }
        suite.expect(bar.browseGroup(for: row, bar: bar.text) == "Microphone tools" && !row.needsPrompt,
                     "a partial mute stays runnable under the microphone group")
        let browseLabel = bar.accessibilityLabel(row.withSubtitle(""))
        suite.expect(browseLabel.contains(Strings.enUS.micMutePartialHUD) && browseLabel.contains(bar.text.stateOn),
                     "the browsed action announces both the active feature and the unconfirmed microphone")
        let partial = bar.refreshes
        mic.warning = nil
        waitForRefresh(after: partial)
        suite.expect(bar.refreshes > partial && bar.catalog.first.map(bar.accessibilityLabel)?.contains(Strings.enUS.micMutePartialHUD) == false,
                     "the open bar clears a stale warning when all inputs are confirmed")
        let confirmed = bar.refreshes
        mic.isMuted = false
        mic.warning = .init(message: Strings.enUS.micManualRestore)
        waitForRefresh(after: confirmed)
        suite.expect(bar.catalog.first?.isActive == false
                     && bar.catalog.first.map(bar.accessibilityLabel)?.contains(Strings.enUS.micManualRestore) == true,
                     "the open bar announces manual recovery while the Mic Mute action is off")
        bar.isVisible = false
        let count = bar.refreshes
        mic.warning = nil
        RunLoop.current.run(until: Date().addingTimeInterval(0.07))
        suite.expect(bar.refreshes == count, "a closed bar does not refresh its rows for a microphone change")
        CommandBarSoundMuteTests.run(suite)
    }
}

/// The sound row while the audio system is busy, as when a headset connects.
/// Whatever the main thread asks of it then, the open bar freezes for.
enum CommandBarSoundMuteTests {
    enum AppFeature {
        case mixer, commandBar
        static var mixerAvailable = true
        var isAvailable: Bool { self == .commandBar || Self.mixerAvailable }
    }
    enum AppVolumeMixer {
        private static let lock = NSLock()
        private static var state: (muted: Bool?, main: Int, all: Int) = (false, 0, 0)
        static var muted: Bool? {
            get { lock.withLock { state.muted } }
            set { lock.withLock { state.muted = newValue } }
        }
        static var mainReads: Int { lock.withLock { state.main } }
        static var reads: Int { lock.withLock { state.all } }
        /// Held while the audio system is busy.
        static let busy = NSLock()
        static func systemOutputIsMuted() -> Bool? {
            lock.withLock { state.all += 1; if Thread.isMainThread { state.main += 1 } }
            if !Thread.isMainThread { busy.lock(); busy.unlock() }
            return muted
        }
        static func setSystemOutputMuted(_ next: Bool) -> Bool { muted = next; return true }
    }
    enum CommandBarCatalog {
        typealias AppFeature = CommandBarSoundMuteTests.AppFeature
        typealias AppVolumeMixer = CommandBarSoundMuteTests.AppVolumeMixer
        static var cachedSoundMuted: Bool?
    }
    final class Bar {
        typealias AppFeature = CommandBarSoundMuteTests.AppFeature
        typealias CommandBarCatalog = CommandBarSoundMuteTests.CommandBarCatalog
        struct Stub { func cancel() {}; func reset() {}; func clear() {} }
        enum NSEvent { static let mouseLocation = CGPoint.zero }
        enum Mode { case search }
        enum Farewell { case wink }
        let deferredRowShortcut = Stub(), scriptRunner = Stub(), fileSearch = Stub()
        let soundMuteQueue = DispatchQueue(label: "tests.commandbar.sound")
        var presentationID = UUID()
        var presentationLifecycle = CommandBarPresentationLifecycle()
        var pendingAnswerRefresh: UUID?
        var rows: [CommandBarEntry] = [], sectionTitles: [String: String] = [:], mode = Mode.search
        var savedQuery = "", queryWhenRun = "", selectionWhenRun = ""
        var queryBeforeCompletion: String?, completedQuery: String?, lastRankedQuery: String?
        var selectedID: String?, activeCategory: String?
        var lastPointerLocation = CGPoint.zero, isPeekingHome = false, farewell = Farewell.wink
        var pendingKeys: [String] = []
        var isVisible = false
        var catalog: [CommandBarEntry] = []
        var entriesByStableKey: [String: CommandBarEntry] = [:]
        var indexableEntries: [CommandBarEntry] { catalog }
        var refreshes = 0
        let objectWillChange = Changes()
        struct Changes { func send() {} }
        func clearIndex() { entriesByStableKey = [:] }
        func refreshResults() { refreshes += 1 }
        func rebuildRunningEntries(index: Bool = true, apps: Bool = true) {}
        func rebuildCatalog(index: Bool = true) {
            catalog = CommandBarCatalog.build()
            if index { entriesByStableKey = Dictionary(uniqueKeysWithValues: catalog.map { ($0.stableKey, $0) }) }
        }
        /// The steps of an opening that touch the catalog, in their real order.
        func open(beforeFilling: () -> Void = {}) {
            let id = beginPresentation()
            isVisible = true
            beforeFilling()
            presentationLifecycle.completeHomeHydration(id, isVisible: true)
            rebuildCatalog(index: false)
        }
        var sound: CommandBarEntry? { catalog.first { $0.id == "action.soundMute" } }
    }

    static func run(_ suite: TestSuite) {
        let text = FeatureStrings.commandBar(.enUS)
        /// Behind the reading, then behind its delivery, then until no refresh is owed.
        func settle(_ bar: Bar) {
            var delivered = false
            bar.soundMuteQueue.sync { DispatchQueue.main.async { delivered = true } }
            let deadline = Date().addingTimeInterval(60)
            while !delivered || bar.pendingAnswerRefresh != nil, Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            suite.expect(delivered && bar.pendingAnswerRefresh == nil, "the audio system's answer reaches the bar")
        }
        CommandBarCatalog.cachedSoundMuted = nil
        AppVolumeMixer.muted = false
        let bar = Bar()

        AppVolumeMixer.busy.lock()
        bar.open()
        suite.expect(AppVolumeMixer.mainReads == 0 && bar.sound == nil,
                     "opening the bar never waits for the audio system on the main thread")
        AppVolumeMixer.busy.unlock()
        settle(bar)
        suite.expect(bar.sound?.title == text.soundMute && bar.refreshes == 1,
                     "the open bar gains the sound row once the audio system answers")

        bar.isVisible = false
        AppVolumeMixer.muted = true
        AppVolumeMixer.busy.lock()
        bar.open()
        bar.open()
        AppVolumeMixer.busy.unlock()
        settle(bar)
        suite.expect(bar.sound?.title == text.soundUnmute && bar.sound?.isActive == true && bar.refreshes == 2,
                     "a mute made elsewhere corrects the row once, refreshed \(bar.refreshes) times")
        bar.open()
        settle(bar)
        suite.expect(bar.refreshes == 2, "an unchanged answer does not rebuild the bar")

        AppVolumeMixer.muted = false
        AppVolumeMixer.busy.lock()
        bar.open()
        bar.isVisible = false
        bar.presentationLifecycle.hide()
        AppVolumeMixer.busy.unlock()
        settle(bar)
        suite.expect(bar.refreshes == 2, "an answer after the bar closed does not rebuild it")
        AppVolumeMixer.busy.lock()
        bar.open()
        suite.expect(bar.sound?.title == text.soundMute, "the next opening starts from the answer that came too late")
        AppVolumeMixer.busy.unlock()
        settle(bar)
        AppVolumeMixer.muted = true
        bar.open(beforeFilling: { settle(bar) })
        suite.expect(bar.sound?.title == text.soundUnmute && bar.refreshes == 2,
                     "an answer that lands before the rows are filled is in them")
        suite.expect(AppVolumeMixer.mainReads == 0, "no opening read the audio system on the main thread")

        bar.isVisible = false
        AppVolumeMixer.muted = false
        let before = AppVolumeMixer.reads
        _ = bar.freshFullEntry(forStableKey: "action.volume")
        suite.expect(AppVolumeMixer.reads == before, "another row's own shortcut leaves the audio system alone")
        for expected in [true, false] {
            bar.freshFullEntry(forStableKey: "action.soundMute")?.run(nil)
            suite.expect(AppVolumeMixer.muted == expected, "the sound row's own shortcut toggles the state of now")
        }
        AppVolumeMixer.muted = nil
        bar.open()
        settle(bar)
        suite.expect(bar.sound == nil, "an output without a mute switch offers no row")

        AppVolumeMixer.muted = true
        CommandBarCatalog.cachedSoundMuted = nil
        bar.clearIndex()
        bar.ensureCatalogIndexed()
        suite.expect(bar.entriesByStableKey["action.soundMute"] != nil, "Settings can name the row before the bar ever opened")
        AppFeature.mixerAvailable = false
        bar.noteHubChange()
        suite.expect(bar.sound == nil, "without the mixer there is no sound row")
        AppVolumeMixer.muted = false
        AppFeature.mixerAvailable = true
        bar.noteHubChange()
        suite.expect(bar.sound?.title == text.soundMute, "installing the mixer brings the row back with the state of now")
    }
}
