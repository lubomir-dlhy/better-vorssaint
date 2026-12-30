// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// The name of the folder captures are saved to. A folder on another drive is
/// looked up in the background, so a sleeping or slow drive cannot hold the page.
struct SaveFolderNameText: View {
    let folder: String
    @State private var found: (folder: String, name: String)?

    private var name: String {
        guard ScreenshotSupport.isOnOtherVolume(folder) else {
            return ScreenshotSupport.saveFolderName(folder)
        }
        if let found, found.folder == folder { return found.name }
        return (folder as NSString).lastPathComponent
    }

    var body: some View {
        Text(name)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .task(id: folder) {
                guard ScreenshotSupport.isOnOtherVolume(folder) else { return }
                let folder = folder
                let name = await Task.detached(priority: .userInitiated) {
                    ScreenshotSupport.saveFolderName(folder)
                }.value
                if !Task.isCancelled { found = (folder, name) }
            }
    }
}
