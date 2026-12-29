// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Darwin
import Foundation

enum PortManagerSocketTests {
    static func run(_ suite: TestSuite) {
        var descriptors: [Int32] = []
        defer { descriptors.forEach { close($0) } }

        func bound(_ family: Int32, _ type: Int32, _ host: String, port: UInt16 = 0,
                  listening: Bool = false, v6Only: Bool = false) -> UInt16 {
            let descriptor = socket(family, type, 0)
            descriptors.append(descriptor)
            var on: Int32 = 1
            setsockopt(descriptor, SOL_SOCKET, SO_REUSEPORT, &on, socklen_t(MemoryLayout<Int32>.size))
            if family == AF_INET6 {
                var only: Int32 = v6Only ? 1 : 0
                setsockopt(descriptor, IPPROTO_IPV6, IPV6_V6ONLY, &only, socklen_t(MemoryLayout<Int32>.size))
            }
            var storage = address(family, host, port)
            let size = socklen_t(storage.ss_len)
            let result = withUnsafePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, size) }
            }
            suite.expect(result == 0, "test socket binds to \(host)")
            if listening { listen(descriptor, 1) }
            return boundPort(descriptor)
        }

        _ = bound(AF_INET, SOCK_STREAM, "0.0.0.0", listening: true)
        let loopback = bound(AF_INET, SOCK_STREAM, "127.0.0.1", listening: true)
        let loopbackListener = descriptors[descriptors.count - 1]
        _ = bound(AF_INET6, SOCK_STREAM, "::", listening: true)
        _ = bound(AF_INET6, SOCK_STREAM, "::", listening: true, v6Only: true)
        _ = bound(AF_INET6, SOCK_STREAM, "::1", listening: true)
        _ = bound(AF_INET6, SOCK_STREAM, "fe80::1", listening: true)
        _ = bound(AF_INET6, SOCK_STREAM, "::ffff:127.0.0.1", listening: true)
        _ = bound(AF_INET6, SOCK_STREAM, "::ffff:0.0.0.0", listening: true)
        let idle = bound(AF_INET, SOCK_STREAM, "127.0.0.1")
        let datagram = bound(AF_INET, SOCK_DGRAM, "127.0.0.1")
        _ = bound(AF_INET, SOCK_DGRAM, "127.0.0.1", port: datagram)
        _ = bound(AF_INET6, SOCK_DGRAM, "::")
        _ = bound(AF_INET6, SOCK_DGRAM, "::1")
        let connected = bound(AF_INET, SOCK_DGRAM, "127.0.0.1")
        connect(descriptors[descriptors.count - 1], to: address(AF_INET, "127.0.0.1", datagram))
        let mapped = bound(AF_INET6, SOCK_DGRAM, "::ffff:127.0.0.1")
        connect(descriptors[descriptors.count - 1], to: address(AF_INET6, "::ffff:127.0.0.1", datagram))
        descriptors.append(socket(AF_INET, SOCK_DGRAM, 0))
        descriptors.append(dup(loopbackListener))
        let client = socket(AF_INET, SOCK_STREAM, 0)
        descriptors.append(client)
        connect(client, to: address(AF_INET, "127.0.0.1", loopback))
        let clientPort = boundPort(client)

        let ports = PortManagerSupport.openPorts(of: [getpid()]) ?? []
        // Limited to this process, so files other programs have open cannot slow it.
        let listing = BoundedProcessRunner.run("/usr/sbin/lsof",
                                               ["-a", "-p", "\(getpid())"] + PortManagerSupport.lsofArguments,
                                               timeout: 30, maxOutputBytes: 1024 * 1024)
        let expected = PortManagerSupport.parseLsof(String(decoding: listing.output, as: UTF8.self))
        suite.expect(ports.count >= 10 && ports == expected,
                     "sockets give the rows lsof gives: \(ports.map(\.id)) and \(expected.map(\.id))")
        suite.expect(ports.filter { $0.port == Int(loopback) }.count == 1,
                     "a socket opened twice in one process is one row")
        suite.expect(!ports.contains { [idle, connected, mapped, clientPort].map(Int.init).contains($0.port) },
                     "sockets that wait for nobody are not listed")

        for _ in 0..<200 { descriptors.append(open("/dev/null", O_RDONLY)) }
        let late = bound(AF_INET, SOCK_STREAM, "127.0.0.1", listening: true)
        suite.expect(PortManagerSupport.openPorts(of: [getpid()])?.contains { $0.port == Int(late) } == true,
                     "a port behind many open files is still found")
        suite.expect(PortManagerSupport.openPorts(of: []) == nil && PortManagerSupport.openPorts(of: [1]) == nil,
                     "a process that cannot be read is not reported as having no ports")
    }

    private static func address(_ family: Int32, _ host: String, _ port: UInt16) -> sockaddr_storage {
        var storage = sockaddr_storage()
        withUnsafeMutablePointer(to: &storage) { pointer in
            if family == AF_INET {
                pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    $0.pointee.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                    $0.pointee.sin_family = sa_family_t(AF_INET)
                    $0.pointee.sin_port = port.bigEndian
                    inet_pton(AF_INET, host, &$0.pointee.sin_addr)
                }
            } else {
                pointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    $0.pointee.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
                    $0.pointee.sin6_family = sa_family_t(AF_INET6)
                    $0.pointee.sin6_port = port.bigEndian
                    inet_pton(AF_INET6, host, &$0.pointee.sin6_addr)
                    if host.hasPrefix("fe80") { $0.pointee.sin6_scope_id = if_nametoindex("lo0") }
                }
            }
        }
        return storage
    }

    private static func connect(_ descriptor: Int32, to address: sockaddr_storage) {
        var storage = address
        let size = socklen_t(storage.ss_len)
        _ = withUnsafePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(descriptor, $0, size) }
        }
    }

    private static func boundPort(_ descriptor: Int32) -> UInt16 {
        var storage = sockaddr_storage()
        var size = socklen_t(MemoryLayout<sockaddr_storage>.size)
        _ = withUnsafeMutablePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &size) }
        }
        return withUnsafePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin_port) }
        }
    }
}
