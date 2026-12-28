// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Combine
import Darwin
import Foundation
import SystemConfiguration

/// View-owned. Every reading comes from the local interface list, so no
/// request leaves the machine and there is no provider to name.
final class NetworkAddressService: ObservableObject {
    @Published private(set) var localAddresses: [String] = []

    struct InterfaceAddress: Hashable {
        let interface: String
        let ip: String
    }

    private let readAddresses: () -> Set<InterfaceAddress>
    private let readNames: () -> [String: String]
    private var known: Set<InterfaceAddress>?

    init(readAddresses: @escaping () -> Set<InterfaceAddress> = NetworkAddressService.interfaceAddresses,
         readNames: @escaping () -> [String: String] = NetworkAddressService.connectionNames) {
        self.readAddresses = readAddresses
        self.readNames = readNames
    }

    func refreshLocalAddresses() {
        let found = readAddresses()
        guard found != known else { return }
        let names = readNames()
        // A new interface can have its address before the system has its name.
        known = found.allSatisfy { names[$0.interface] != nil } ? found : nil
        // The system knows en0 as "Wi-Fi"; the BSD name means nothing on screen.
        let addresses = Set(found.map { address in
            names[address.interface].map { "\(address.ip) (\($0))" } ?? address.ip
        }).sorted()
        guard addresses != localAddresses else { return }
        localAddresses = addresses
    }

    func cancel() {
        known = nil
        localAddresses = []
    }

    static func includesLocalAddress(name: String, flags: UInt32, family: Int32) -> Bool {
        family == AF_INET && flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING)
            && MetricFormat.includeNetworkInterface(name)
    }

    static func interfaceAddresses() -> Set<InterfaceAddress> {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var addresses = Set<InterfaceAddress>()
        var current = first
        while let entry = current?.pointee {
            defer { current = entry.ifa_next }
            guard let address = entry.ifa_addr else { continue }
            let name = String(cString: entry.ifa_name)
            guard includesLocalAddress(name: name, flags: entry.ifa_flags,
                                       family: Int32(address.pointee.sa_family)) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            addresses.insert(InterfaceAddress(interface: name, ip: String(cString: host)))
        }
        return addresses
    }

    /// The system's own name per interface ("Wi-Fi", "Ethernet"), keyed by BSD
    /// name. An interface the system has no name for keeps no tag.
    static func connectionNames() -> [String: String] {
        var names: [String: String] = [:]
        for interface in SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? [] {
            guard let bsd = SCNetworkInterfaceGetBSDName(interface) as String?,
                  let display = SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?
            else { continue }
            names[bsd] = display
        }
        return names
    }
}
