// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

enum NetworkAddressTests {
    static func run(expect: (Bool, String) -> Void) {
        let running = UInt32(IFF_UP | IFF_RUNNING)
        expect(NetworkAddressService.includesLocalAddress(name: "en0", flags: running, family: AF_INET),
               "an up and running IPv4 interface is included")
        expect(!NetworkAddressService.includesLocalAddress(name: "lo0", flags: running, family: AF_INET),
               "the loopback interface is excluded")
        expect(!NetworkAddressService.includesLocalAddress(name: "utun3", flags: running, family: AF_INET),
               "a VPN tunnel is excluded, as on the rest of the network card")
        expect(!NetworkAddressService.includesLocalAddress(name: "bridge0", flags: running, family: AF_INET),
               "a bridge is excluded, as on the rest of the network card")
        expect(!NetworkAddressService.includesLocalAddress(name: "en0", flags: UInt32(IFF_UP), family: AF_INET),
               "an interface that is not running is excluded")
        expect(!NetworkAddressService.includesLocalAddress(name: "en0", flags: running, family: AF_INET6),
               "IPv6 interfaces are excluded from the local list")
        namesFollowTheAddresses(expect)
    }

    /// Asking the system for every interface's name takes milliseconds on the
    /// main thread, so an unchanged reading must not ask again.
    private static func namesFollowTheAddresses(_ expect: (Bool, String) -> Void) {
        typealias Address = NetworkAddressService.InterfaceAddress
        var addresses: Set<Address> = []
        var names: [String: String] = [:]
        var nameReads = 0
        let service = NetworkAddressService(readAddresses: { addresses },
                                            readNames: { nameReads += 1; return names })
        func reading(_ pairs: [(String, String)], named: [String: String]) -> [String] {
            addresses = Set(pairs.map { Address(interface: $0.0, ip: $0.1) })
            names = named
            service.refreshLocalAddresses()
            return service.localAddresses
        }
        let wifi = ["en0": "Wi-Fi"]
        expect(reading([("en0", "10.0.0.2")], named: wifi) == ["10.0.0.2 (Wi-Fi)"], "the first reading names its interface")
        for _ in 0..<20 { service.refreshLocalAddresses() }
        expect(nameReads == 1, "an unchanged reading does not ask for the names again: \(nameReads)")

        let both = [("en0", "10.0.0.2"), ("en7", "10.0.0.9")]
        expect(reading(both, named: wifi) == ["10.0.0.2 (Wi-Fi)", "10.0.0.9"], "an interface without a name yet shows its address alone")
        let ethernet = ["en0": "Wi-Fi", "en7": "Ethernet"]
        expect(reading(both, named: ethernet) == ["10.0.0.2 (Wi-Fi)", "10.0.0.9 (Ethernet)"], "a name that arrives after the address is picked up")
        expect(reading([("en0", "10.0.0.3")], named: wifi) == ["10.0.0.3 (Wi-Fi)"], "a new address replaces the old one")
        expect(reading([("en9", "10.0.0.4")], named: wifi) == ["10.0.0.4"], "an interface the system never names is listed")
        expect(reading([], named: wifi).isEmpty, "going offline clears the list, also after an unnamed interface")
        let before = nameReads
        _ = reading([("en0", "10.0.0.3")], named: wifi)
        service.cancel()
        expect(service.localAddresses.isEmpty && reading([("en0", "10.0.0.3")], named: wifi) == ["10.0.0.3 (Wi-Fi)"]
               && nameReads == before + 2, "showing the block again starts from a fresh reading")
    }
}
