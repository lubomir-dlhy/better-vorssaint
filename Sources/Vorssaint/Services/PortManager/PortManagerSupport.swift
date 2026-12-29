// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Darwin
import Foundation

struct PortManagerEntry: Identifiable, Equatable {
    let port: Int
    let protocolName: String
    let address: String
    let pid: Int32
    let processName: String
    let startedAt: UInt64?
    var id: String { "\(protocolName)-\(port)-\(pid)-\(address)" }
}

enum PortManagerSupport {
    static func browserURL(for entry: PortManagerEntry) -> URL? {
        guard entry.protocolName == "TCP", (1...65535).contains(entry.port),
              let separator = entry.address.lastIndex(of: ":") else { return nil }
        let host = String(entry.address[..<separator])
        guard !host.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "http"
        // Wildcard binds are not destinations. Preserve the address family
        // when it is known, and a specific bind when localhost cannot reach it.
        switch host {
        case "*": components.host = "localhost"
        case "0.0.0.0": components.host = "127.0.0.1"
        case "[::]", "::": components.host = "[::1]"
        default: components.host = host
        }
        components.port = entry.port
        return components.url
    }
    /// Keep TCP limited to listeners while including bound UDP sockets, which
    /// have no LISTEN state on macOS.
    static let lsofArguments = ["-nP", "+c0", "-iTCP", "-sTCP:LISTEN", "-iUDP", "-F", "pcnPT"]

    /// Whether an lsof endpoint such as `*:3000` or `127.0.0.1:3000` is bound
    /// to every interface rather than one specific address. A wildcard bind
    /// accepts connections from other machines on the network unless a
    /// firewall stops them, so it is worth pointing out.
    static func listensOnAllInterfaces(_ endpoint: String) -> Bool {
        guard let separator = endpoint.lastIndex(of: ":") else { return false }
        var host = endpoint[..<separator]
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = host.dropFirst().dropLast()
        }
        return host == "*" || host == "0.0.0.0" || host == "::"
    }

    static func parseLsof(_ text: String) -> [PortManagerEntry] {
        var name = "", pid: Int32 = 0, address = "", port = 0, proto = "TCP"
        var rows: [PortManagerEntry] = []
        var seen = Set<String>()
        for line in text.split(separator: "\n").map(String.init) {
            guard let type = line.first else { continue }
            let value = String(line.dropFirst())
            switch type {
            case "p":
                pid = Int32(value) ?? 0; port = 0; address = ""
            case "c": name = value
            case "P": proto = value
            case "n":
                address = value
                // A connected socket names its peer after "->"; its last port is
                // the remote one, and the socket is not waiting for anyone.
                // UDP has no LISTEN state to filter these out, so skip them here.
                guard !value.contains("->"), let last = value.split(separator: ":").last, let parsed = Int(last) else {
                    port = 0
                    continue
                }
                port = parsed
                if pid > 0 && port > 0 {
                    let key = "\(proto)|\(port)|\(address)|\(pid)"
                    if seen.insert(key).inserted {
                        rows.append(.init(port: port, protocolName: proto, address: address,
                                          pid: pid, processName: name, startedAt: nil))
                    }
                }
            case "T": continue
            default: continue
            }
        }
        return sorted(rows)
    }

    private static func sorted(_ rows: [PortManagerEntry]) -> [PortManagerEntry] {
        rows.sorted { $0.port == $1.port ? $0.processName < $1.processName : $0.port < $1.port }
    }

    /// The rows lsof gives, from the sockets alone. lsof also looks up every
    /// open file, which waits for the server when one is on a network drive.
    /// Nil when no process could be read.
    static func openPorts(of pids: [pid_t]) -> [PortManagerEntry]? {
        var rows: [PortManagerEntry] = []
        var seen = Set<String>()
        var readAny = false
        for pid in pids.sorted() {
            guard let sockets = sockets(of: pid) else { continue }
            readAny = true
            var name: String?
            for socket in sockets {
                guard let port = openPort(of: socket) else { continue }
                let processName = name ?? self.processName(of: pid)
                name = processName
                let entry = PortManagerEntry(port: port.port, protocolName: port.protocolName, address: port.address,
                                             pid: pid, processName: processName, startedAt: nil)
                if seen.insert(entry.id).inserted { rows.append(entry) }
            }
        }
        return readAny ? sorted(rows) : nil
    }

    private static func openPort(of socket: socket_info) -> (port: Int, protocolName: String, address: String)? {
        guard socket.soi_family == AF_INET || socket.soi_family == AF_INET6 else { return nil }
        let info: in_sockinfo
        let protocolName: String
        switch (Int(socket.soi_kind), socket.soi_protocol) {
        case (SOCKINFO_TCP, _):
            guard socket.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN else { return nil }
            info = socket.soi_proto.pri_tcp.tcpsi_ini
            protocolName = "TCP"
        case (SOCKINFO_IN, IPPROTO_UDP):
            info = socket.soi_proto.pri_in
            protocolName = "UDP"
        default:
            return nil
        }
        let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: info.insi_lport)))
        guard port > 0, info.insi_fport == 0 else { return nil }
        // An IPv6 socket bound to an IPv4 address keeps it in the last four bytes.
        let isIPv4 = socket.soi_family == AF_INET || info.insi_vflag == UInt8(INI_IPV4)
        let local = withUnsafeBytes(of: info.insi_laddr.ina_6) { Array($0.suffix(isIPv4 ? 4 : 16)) }
        var host = "*"
        if local.contains(where: { $0 != 0 }) {
            var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            inet_ntop(isIPv4 ? AF_INET : AF_INET6, local, &text, socklen_t(text.count))
            host = isIPv4 ? String(cString: text) : "[\(String(cString: text))]"
        }
        return (port, protocolName, "\(host):\(port)")
    }

    private static func sockets(of pid: pid_t) -> [socket_info]? {
        let stride = MemoryLayout<proc_fdinfo>.stride
        var descriptors: [proc_fdinfo] = []
        var used = 0
        var capacity = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)) / stride + 32
        while true {
            descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
            used = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, Int32(capacity * stride))) / stride
            // A full buffer may have cut the list short.
            guard used == capacity else { break }
            capacity *= 2
        }
        guard used > 0 else { return nil }
        let size = Int32(MemoryLayout<socket_fdinfo>.size)
        return descriptors.prefix(used).compactMap { descriptor in
            guard descriptor.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { return nil }
            var info = socket_fdinfo()
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size else { return nil }
            return info.psi
        }
    }

    private static func processName(of pid: pid_t) -> String {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return "" }
        func text<T>(_ value: T) -> String {
            withUnsafeBytes(of: value) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        let name = text(info.pbi_name)
        return name.isEmpty ? text(info.pbi_comm) : name
    }
}
