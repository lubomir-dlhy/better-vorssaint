// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import EventKit
import Foundation

typealias CalendarPermissionReader = PermissionReader<EKAuthorizationStatus>

/// A status check can wait for calaccessd or tccd. Keep that wait off the main
/// thread and collapse refreshes during a stalled read into one fresh check.
final class PermissionReader<Status> {
    private let queue: DispatchQueue
    private let readStatus: () -> Status
    private var reading = false
    private var pending: ((Status) -> Void)?

    init(qos: DispatchQoS = .utility, readStatus: @escaping () -> Status) {
        queue = DispatchQueue(label: "com.vorssaint.permission-status", qos: qos)
        self.readStatus = readStatus
    }

    /// Called on the main thread. Only the latest requested result is published.
    func refresh(_ publish: @escaping (Status) -> Void) {
        guard !reading else { pending = publish; return }
        reading = true
        queue.async {
            let status = self.readStatus()
            DispatchQueue.main.async {
                self.reading = false
                if let pending = self.pending {
                    self.pending = nil
                    self.refresh(pending)
                } else {
                    publish(status)
                }
            }
        }
    }
}

extension PermissionReader where Status == EKAuthorizationStatus {
    convenience init() {
        self.init { EKEventStore.authorizationStatus(for: .event) }
    }
}
