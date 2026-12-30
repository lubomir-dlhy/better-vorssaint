// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices
import UniformTypeIdentifiers

/// Pastes the clipboard as plain text on a global shortcut: strips fonts,
/// colors and links, pastes, and quietly puts the original rich content back
/// so later normal pastes keep their formatting. Requires Accessibility for
/// the synthesized ⌘V.
final class PastePlainService: ObservableObject {
    static let shared = PastePlainService()

    @Published private(set) var shortcutRegistrationFailed = false

    private let hotkey = QuickToolHotkey(id: 10)

    /// The permission prompt fires at most once per launch, so a shortcut
    /// mashed without Accessibility nags once instead of five times.
    private var promptedForAccessibility = false

    private init() {
        hotkey.onPress = { [weak self] in self?.performPastePlain() }
    }

    func syncWithPreferences() {
        let enabled = AppFeature.pastePlain.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.pastePlainEnabled)
        let shortcut = GlobalShortcut.saved(for: DefaultsKey.pastePlainShortcut,
                                            fallback: .pastePlainDefault)
        shortcutRegistrationFailed = !hotkey.sync(enabled: enabled, shortcut: shortcut,
                                                  storageKey: DefaultsKey.pastePlainShortcut)
    }

    func suspend() {
        hotkey.unregister()
    }

    func performPastePlain() {
        // Without Accessibility the synthesized ⌘V can never be posted: say so
        // (system prompt once, a beep after) instead of silently swallowing the
        // shortcut, which reads as "the feature does nothing" (issue #186).
        guard AXIsProcessTrusted() else {
            if promptedForAccessibility {
                NSSound.beep()
            } else {
                promptedForAccessibility = true
                Permissions.shared.requestAccessibility()
            }
            return
        }
        // Promised content renders when read, so a busy source app would hold
        // the main thread here; the lane answers back on main when it can.
        GeneralPasteboardAccess.shared.async(qos: .userInitiated, { Self.plainText(from: .general) }) { [weak self] plain in
            self?.pastePlain(plain?.isEmpty == false ? plain : nil)
        }
    }

    private func pastePlain(_ plain: String?) {
        // An app that ships its own matching-style paste does this better
        // than any synthesized ⌘V: the destination decides the typing
        // attributes (a stripped string pasted normally can leave the
        // insertion point stuck with the styling of what it landed in,
        // issue #349), the pasteboard keeps the original formatting for
        // later pastes, and held modifier keys don't matter to a menu
        // press. The strip-and-restore dance below stays as the fallback
        // for every app without that command.
        if plain != nil, pressNativeMatchStyleItem() { return }

        var releasedHotkey = false
        let willPostShortcut = { [weak self] in
            releasedHotkey = self?.releaseForStandardPaste() ?? false
        }
        let didPostShortcut = { [weak self] in
            if releasedHotkey { self?.syncWithPreferences() }
        }
        if let plain {
            _ = TransientPaste.shared.paste(plain, willPostShortcut: willPostShortcut,
                                           didPostShortcut: didPostShortcut)
        } else {
            // A global ⌘V registration already consumed the original press.
            // Forward the paste without reading or replacing media payloads.
            _ = TransientPaste.shared.pasteCurrentContents(willPostShortcut: willPostShortcut,
                                                          didPostShortcut: didPostShortcut)
        }
    }

    /// Lets a synthesized standard paste reach the app in front. When this
    /// shortcut is that same command, its registration takes the paste for a
    /// press of the shortcut. True when the hotkey was released, and the
    /// caller then calls `syncWithPreferences` once the paste has gone out.
    func releaseForStandardPaste() -> Bool {
        let shortcut = GlobalShortcut.saved(for: DefaultsKey.pastePlainShortcut,
                                            fallback: .pastePlainDefault)
        guard shortcut.isStandardPasteCommand else { return false }
        hotkey.unregister()
        return true
    }

    /// Presses the frontmost app's own matching-style paste when its menus
    /// carry the universal ⌥⇧⌘V equivalent. Found by key equivalent, never by
    /// localized title, same as the mouse navigation menu press. Returns
    /// false when the app has no such command (or refuses the press) so the
    /// caller falls back to the synthesized paste.
    /// Bundles known to carry no ⌥⇧⌘V menu item, so their menu bar is not
    /// re-walked on every single press. An app gets another chance after a
    /// relaunch (the pid changes) — menus rarely grow the item mid-run, and
    /// the synthesized fallback covers it if they do.
    private var noMatchStyleItem: [pid_t: Bool] = [:]

    /// The menu the item was last found in, searched first the next time. By
    /// position, since an app can swap its menus.
    private var matchStyleMenu: (pid: pid_t, index: Int)?

    private func pressNativeMatchStyleItem() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        let pid = app.processIdentifier
        if noMatchStyleItem[pid] == true { return false }
        let application = AXUIElementCreateApplication(pid)
        // A busy target must not hold the main thread for AX's default
        // multi-second timeout; every traversed element gets the same bound.
        AXUIElementSetMessagingTimeout(application, 0.35)
        guard let menuBar: AXUIElement = Self.attribute(kAXMenuBarAttribute, from: application) else {
            return false
        }
        AXUIElementSetMessagingTimeout(menuBar, 0.35)
        let menus: [AXUIElement] = Self.attribute(kAXChildrenAttribute, from: menuBar) ?? []
        let last = matchStyleMenu?.pid == pid ? matchStyleMenu?.index : nil
        var visited = 1
        for index in menus.indices.filter({ $0 == last }) + menus.indices.filter({ $0 != last }) {
            guard let item = Self.findMatchStyleItem(in: menus[index], depth: 1, visited: &visited) else { continue }
            matchStyleMenu = (pid, index)
            return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
        }
        noMatchStyleItem[pid] = true
        if noMatchStyleItem.count > 64 { noMatchStyleItem.removeAll() }
        return false
    }

    /// Depth 3 is a direct item of a top level menu (bar, bar item, menu,
    /// item), where every app keeps its paste commands; anything deeper is
    /// out of reach on purpose, and the visited cap keeps a pathological
    /// menu bar from stalling the press.
    private static func findMatchStyleItem(in element: AXUIElement,
                                           depth: Int,
                                           visited: inout Int) -> AXUIElement? {
        guard depth <= 3, visited < 600 else { return nil }
        visited += 1
        AXUIElementSetMessagingTimeout(element, 0.35)

        let names = [kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute, kAXEnabledAttribute]
            + (depth < 3 ? [kAXChildrenAttribute] : [])
        let values = attributes(names, from: element)
        let command = values[0] as? String
        let modifiers = values[1] as? NSNumber
        let enabled = values[2] as? NSNumber
        if QuickToolsSupport.isMatchStyleEquivalent(commandCharacter: command,
                                                    modifierMask: modifiers?.uint32Value,
                                                    isEnabled: enabled?.boolValue != false) {
            return element
        }

        guard depth < 3 else { return nil }
        for child in values[3] as? [AXUIElement] ?? [] {
            if let match = findMatchStyleItem(in: child, depth: depth + 1, visited: &visited) {
                return match
            }
        }
        return nil
    }

    /// One request for all of them, since the app answers each on its main
    /// thread. A missing value comes back as an error object no caller's cast
    /// accepts.
    private static func attributes(_ names: [String], from element: AXUIElement) -> [CFTypeRef?] {
        var answers: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &answers)
        if error == .success, let values = answers as? [CFTypeRef], values.count == names.count { return values }
        guard error != .cannotComplete else { return names.map { _ in nil } }
        return names.map { attribute($0, from: element) }
    }

    private static func attribute<T>(_ name: String, from element: AXUIElement) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
            return nil
        }
        return value as? T
    }

    /// The clipboard's text without any formatting: the plain string when
    /// present, else the text of its RTF or HTML content.
    static func plainText(from pasteboard: NSPasteboard) -> String? {
        // File copies advertise their name or path as text, and reading
        // anything from a promise can make the source render its files.
        let fileTypes: Set<String> = [
            "NSFilenamesPboardType", "NSFileContentsPboardType",
            "com.apple.NSFilePromiseItemMetaData", "Apple files promise pasteboard type",
            "com.apple.pasteboard.promised-file-url",
        ]
        let types = pasteboard.types ?? []
        guard !types.contains(where: { raw in
            fileTypes.contains(raw.rawValue) || UTType(raw.rawValue)?.conforms(to: .fileURL) == true
        }) else { return nil }
        let carriesMedia = types.contains { raw in
            guard let type = UTType(raw.rawValue) else { return false }
            return type.conforms(to: .image) || type.conforms(to: .movie) || type.conforms(to: .video)
                || type.conforms(to: .audio) || type.conforms(to: .pdf)
        }
        if carriesMedia {
            // A picture or clip copied on its own may name its link or file
            // as text, which is not text the user asked us to strip. Cells,
            // slides and documents also carry a picture or PDF of what was
            // copied, often with their rich text, and their text still
            // pastes plain.
            guard let plain = pasteboard.string(forType: .string),
                  !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let carriesRichText = types.contains { raw in
                guard let type = UTType(raw.rawValue) else { return false }
                return type.conforms(to: .rtf) || type.conforms(to: .rtfd) || type.conforms(to: .flatRTFD)
            }
            return carriesRichText || !QuickToolsSupport.isMediaTextFallback(plain) ? plain : nil
        }
        if let plain = pasteboard.string(forType: .string) {
            return plain
        }
        if let rtf = pasteboard.data(forType: .rtf),
           let attributed = NSAttributedString(rtf: rtf, documentAttributes: nil) {
            return attributed.string
        }
        if let html = pasteboard.data(forType: .html),
           let attributed = NSAttributedString(html: html, documentAttributes: nil) {
            return attributed.string
        }
        return nil
    }
}
