// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// Runs the service's real publishing against the workspace's real status card,
/// hosted without a window, and counts how often the workspace is drawn again.
enum MediaProgressTests {
    class ServiceState {
        let lock = NSLock()
        var operationID: UUID?
        var token: NSObject?
        var activeProcess: Process?
        var activeVisionRequest: NSObject?
    }

    struct Strings {
        struct Table {
            let mediaRunning = "Working"
            let mediaCancelled = "Cancelled"
        }
        let s = Table()
    }

    private static func image(_ view: NSView) -> Data? {
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.tiffRepresentation
    }

    private static func settle(_ done: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while !done() {
            guard Date() < deadline else { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        return true
    }

    /// The card as it looks when a run is first drawn at this progress.
    private static func fresh(_ progress: Double) -> Data? {
        let (service, workspace, id) = started()
        service.publish(.running(progress: progress, message: ""), operationID: id)
        let host = card(workspace) {}
        return image(host)
    }

    private static func started() -> (Service, MediaWorkspaceSelection, UUID) {
        let service = Service(), workspace = MediaWorkspaceSelection(), id = UUID()
        service.workspace = workspace
        service.operationID = id
        return (service, workspace, id)
    }

    private static func card(_ workspace: MediaWorkspaceSelection, redraw: @escaping () -> Void) -> NSView {
        let host = NSHostingView(rootView: Status(workspace: workspace, redraw: redraw).background(Color.black))
        host.sizingOptions = []
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = CGRect(x: 0, y: 0, width: 320, height: 90)
        return host
    }

    static func run(_ suite: TestSuite) {
        let (service, workspace, id) = started()
        var redraws = 0, stateChanges = 0
        let host = card(workspace) { redraws += 1 }
        let states = workspace.$state.map { _ in }.merge(with: service.activity.$isRunning.map { _ in })
            .dropFirst(2).sink { stateChanges += 1 }
        defer { states.cancel() }
        let idle = image(host)

        service.publish(.running(progress: 0, message: "video"), operationID: id)
        let empty = fresh(0), half = fresh(0.5)
        suite.expect(empty != nil && empty != idle && empty != half, "the running card shows how far the export is")
        suite.expect(settle { image(host) == empty }, "a started export shows its card at zero")

        let before = redraws
        for step in 1...20 {
            service.publish(.running(progress: Double(step) / 40, message: "video"), operationID: id)
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        suite.expect(settle { image(host) == half }, "each step moves the bar and the percentage")
        suite.expect(redraws == before, "a progress step leaves the rest of the workspace as it is")
        suite.expect(stateChanges == 2 && service.activity.isRunning,
                     "a running export announces itself once to its workspace and once to the others")
        suite.expect(service.state == .running(progress: 0.5, message: "video"), "the service still reports each step")

        workspace.rejectUnsupportedInput()
        service.publish(.running(progress: 0.5, message: "video"), operationID: id)
        suite.expect(settle { image(host) == half }, "the next step brings the running card back over a rejected file")

        service.publish(.cancelled, operationID: id)
        suite.expect(service.state == .cancelled && workspace.state == .cancelled && service.operationID == nil
                     && !service.activity.isRunning,
                     "an export that ends reports it")
        service.publish(.running(progress: 0.9, message: "video"), operationID: id)
        suite.expect(service.state == .cancelled && workspace.progress.fraction == 0.5,
                     "a late step cannot revive a finished export")

        suite.expect(settle { image(host) != half }, "the finished export's card goes away")

        let next = UUID()
        service.workspace = workspace
        service.operationID = next
        service.publish(.running(progress: 0, message: "gif"), operationID: next)
        suite.expect(settle { image(host) == empty }, "the next export starts from zero")
    }
}

protocol MediaProgressStatusFixtures {}
extension MediaProgressTests {
    typealias StatusFixtures = MediaProgressStatusFixtures
}
extension MediaProgressStatusFixtures {
    func messageCard(_ message: String, systemImage: String, color: Color) -> some View { Text(message) }
    func message(for failure: MediaProgressTests.MediaFailure) -> String { "failed" }
    func resultCard(_ result: MediaProgressTests.MediaResult) -> some View { Text("done") }
}
