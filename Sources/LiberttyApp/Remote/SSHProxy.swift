import Darwin
import Foundation

/// A proxy for Libertty's ssh connections to remote hosts (Rex's SSH proxy):
/// `socks5://host:port`, or `http://host:port` — with `user:pass@` before
/// the host for Basic authentication (SOCKS5 takes it as user name and
/// password too). ssh carries each connection through it with ProxyCommand,
/// running `libertty +proxy-connect` here; the user's own ssh is untouched.
struct SSHProxy: Equatable, Sendable {
    enum Kind: String, Sendable { case socks5, http }

    var kind: Kind
    var host: String
    var port: Int
    var user: String?
    var password: String?

    /// What went wrong, as the user reads it (Rex's words).
    enum Failure: LocalizedError, Equatable {
        case notAnAddress(String)
        case needsCredentials(String)
        case refusedCredentials(String)
        case notSOCKS5(String)
        case notHTTP(String)
        case unreachable(String)

        var errorDescription: String? {
            switch self {
            case .notAnAddress(let a): "\(a) isn't a proxy address. Write it as socks5://host:port or http://host:port."
            case .needsCredentials(let a): "\(a) needs a user name and password."
            case .refusedCredentials(let a): "\(a) didn't accept the user name and password."
            case .notSOCKS5(let a): "\(a) didn't answer as a SOCKS5 proxy."
            case .notHTTP(let a): "\(a) didn't answer as an HTTP proxy."
            case .unreachable(let why): why
            }
        }
    }

    /// `socks5://host:port`, `http://user:pass@host:port` (percent-encoded
    /// user and password). nil for anything else.
    static func parse(_ text: String) -> SSHProxy? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, let parts = URLComponents(string: t),
              let scheme = parts.scheme?.lowercased(), let kind = Kind(rawValue: scheme),
              let rawHost = parts.host, let port = parts.port, (1...65535).contains(port)
        else { return nil }
        // IPv6 literals come as "[::1]"; the address itself is "::1".
        let host = rawHost.hasPrefix("[") && rawHost.hasSuffix("]") ? String(rawHost.dropFirst().dropLast()) : rawHost
        guard !host.isEmpty else { return nil }
        func decoded(_ s: String?) -> String? {
            guard let s, !s.isEmpty else { return nil }
            return s.removingPercentEncoding ?? s
        }
        return SSHProxy(kind: kind, host: host, port: port, user: decoded(parts.user), password: decoded(parts.password))
    }

    /// An address with any password hidden, for messages.
    static func redact(_ text: String) -> String { parse(text)?.redacted ?? text }

    /// The address without the password, for messages.
    var redacted: String {
        var s = "\(kind.rawValue)://"
        if let user { s += user + "@" }
        s += host.contains(":") ? "[\(host)]" : host
        return s + ":\(port)"
    }

    private static let settingLock = NSLock()
    nonisolated(unsafe) private static var kept = ""
    /// The config changed (ConfigStore, as it changes it).
    static func keep(_ config: Config) { settingLock.withLock { kept = config.sshProxy } }
    /// The proxy the settings name, from any thread.
    static var current: SSHProxy? { parse(settingLock.withLock { kept }) }

    /// The Proxy-Authorization header's value, when the address has both a
    /// user name and a password.
    var authorization: String? {
        guard let user, let password else { return nil }
        return "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()
    }

    // MARK: Connecting

    /// Connect to `targetHost`:`targetPort` through the proxy and return the
    /// open socket (blocking; the caller closes it). The address must name
    /// both a user and a password or neither, and must be the proxy's kind:
    /// anything else fails with the reason.
    func open(to targetHost: String, port targetPort: Int, timeout: TimeInterval = 20) throws -> Int32 {
        if user != nil, password == nil { throw Failure.needsCredentials(redacted) }
        let fd: Int32
        do { fd = try Self.connectSocket(host: host, port: port, timeout: timeout) }
        catch { throw Failure.unreachable("\(redacted): \(error.localizedDescription)") }
        do {
            switch kind {
            case .socks5: try socks5(fd, host: targetHost, port: targetPort, timeout: timeout)
            case .http: try httpConnect(fd, host: targetHost, port: targetPort, timeout: timeout)
            }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    /// RFC 1928 CONNECT, with RFC 1929 user name and password when given.
    private func socks5(_ fd: Int32, host target: String, port targetPort: Int, timeout: TimeInterval) throws {
        let hasCredentials = user != nil && password != nil
        var greeting: [UInt8] = [0x05, hasCredentials ? 2 : 1, 0x00]
        if hasCredentials { greeting.append(0x02) }
        try Self.writeAll(fd, greeting, timeout: timeout)
        let choice = try Self.readExactly(fd, 2, timeout: timeout, or: .notSOCKS5(redacted))
        guard choice[0] == 0x05 else { throw Failure.notSOCKS5(redacted) }
        switch choice[1] {
        case 0x00: break
        case 0x02:
            guard let user, let password else { throw Failure.refusedCredentials(redacted) }
            let u = Array(user.utf8), p = Array(password.utf8)
            guard u.count <= 255, p.count <= 255 else { throw Failure.refusedCredentials(redacted) }
            try Self.writeAll(fd, [0x01, UInt8(u.count)] + u + [UInt8(p.count)] + p, timeout: timeout)
            let reply = try Self.readExactly(fd, 2, timeout: timeout, or: .notSOCKS5(redacted))
            guard reply[0] == 0x01, reply[1] == 0x00 else { throw Failure.refusedCredentials(redacted) }
        default:
            // 0xFF: none of the methods offered; 0x02: a password, not given.
            throw choice[1] == 0xFF ? Failure.refusedCredentials(redacted) : Failure.notSOCKS5(redacted)
        }
        var request: [UInt8] = [0x05, 0x01, 0x00]
        if let v4 = Self.ipv4(target) {
            request += [0x01] + v4
        } else if let v6 = Self.ipv6(target) {
            request += [0x04] + v6
        } else {
            let bytes = Array(target.utf8)
            guard !bytes.isEmpty, bytes.count <= 255 else { throw Failure.notSOCKS5(redacted) }
            request += [0x03, UInt8(bytes.count)] + bytes
        }
        request += [UInt8(targetPort >> 8), UInt8(targetPort & 0xff)]
        try Self.writeAll(fd, request, timeout: timeout)
        let head = try Self.readExactly(fd, 4, timeout: timeout, or: .notSOCKS5(redacted))
        guard head[0] == 0x05, head[1] == 0x00 else { throw Failure.notSOCKS5(redacted) }
        let rest: Int
        switch head[3] {
        case 0x01: rest = 4 + 2
        case 0x04: rest = 16 + 2
        case 0x03: rest = Int(try Self.readExactly(fd, 1, timeout: timeout, or: .notSOCKS5(redacted))[0]) + 2
        default: throw Failure.notSOCKS5(redacted)
        }
        _ = try Self.readExactly(fd, rest, timeout: timeout, or: .notSOCKS5(redacted))
    }

    /// HTTP CONNECT (HTTP/1.1), with Proxy-Authorization: Basic when given.
    private func httpConnect(_ fd: Int32, host target: String, port targetPort: Int, timeout: TimeInterval) throws {
        let authority = (target.contains(":") ? "[\(target)]" : target) + ":\(targetPort)"
        var request = "CONNECT \(authority) HTTP/1.1\r\nHost: \(authority)\r\n"
        if let authorization { request += "Proxy-Authorization: \(authorization)\r\n" }
        request += "\r\n"
        try Self.writeAll(fd, Array(request.utf8), timeout: timeout)
        var response: [UInt8] = []
        while response.count < 16384 {
            response.append(try Self.readExactly(fd, 1, timeout: timeout, or: .notHTTP(redacted))[0])
            if response.count >= 4, response.suffix(4) == [13, 10, 13, 10] { break }
        }
        guard response.count >= 4, response.suffix(4) == [13, 10, 13, 10] else { throw Failure.notHTTP(redacted) }
        let text = String(decoding: response, as: UTF8.self)
        guard let line = text.components(separatedBy: "\r\n").first else { throw Failure.notHTTP(redacted) }
        let parts = line.split(separator: " ")
        guard parts.count >= 2, parts[0].hasPrefix("HTTP/"), let code = Int(parts[1]) else { throw Failure.notHTTP(redacted) }
        if code == 407 { throw Failure.refusedCredentials(redacted) }
        guard (200...299).contains(code) else { throw Failure.notHTTP(redacted) }
    }

    // MARK: Sockets

    private static func ipv4(_ host: String) -> [UInt8]? {
        var addr = in_addr()
        guard inet_pton(AF_INET, host, &addr) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    private static func ipv6(_ host: String) -> [UInt8]? {
        var addr = in6_addr()
        guard inet_pton(AF_INET6, host, &addr) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    private struct Reach: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// A connected socket to the proxy, with a timeout on the connect.
    private static func connectSocket(host: String, port: Int, timeout: TimeInterval) throws -> Int32 {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &list) == 0, let first = list else {
            throw Reach(message: "can't reach \(host):\(port)")
        }
        defer { freeaddrinfo(first) }
        var last = "can't reach \(host):\(port)"
        var node: UnsafeMutablePointer<addrinfo>? = first
        while let ai = node {
            node = ai.pointee.ai_next
            let fd = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
            if fd < 0 { continue }
            _ = fcntl(fd, F_SETNOSIGPIPE, 1)
            let flags = fcntl(fd, F_GETFL, 0)
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            if connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen) == 0 { return fd }
            guard errno == EINPROGRESS else {
                last = String(cString: strerror(errno))
                close(fd)
                continue
            }
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&pfd, 1, Int32(timeout * 1000)) > 0 else {
                last = "\(host):\(port) didn't answer"
                close(fd)
                continue
            }
            var err: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
            if err != 0 {
                last = String(cString: strerror(err))
                close(fd)
                continue
            }
            return fd
        }
        throw Reach(message: last)
    }

    /// Read exactly `count` bytes, or fail with `failure`.
    private static func readExactly(_ fd: Int32, _ count: Int, timeout: TimeInterval, or failure: Failure) throws -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(count)
        var buffer = [UInt8](repeating: 0, count: max(count, 1))
        while out.count < count {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&pfd, 1, Int32(timeout * 1000)) > 0 else { throw failure }
            let got = recv(fd, &buffer, min(count - out.count, buffer.count), 0)
            if got > 0 { out += buffer[0..<got]; continue }
            if got < 0, errno == EINTR { continue }
            throw failure
        }
        return out
    }

    private static func writeAll(_ fd: Int32, _ bytes: [UInt8], timeout: TimeInterval) throws {
        var sent = 0
        while sent < bytes.count {
            let n = bytes[sent...].withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
            if n > 0 { sent += n; continue }
            if n < 0, errno == EINTR { continue }
            if n < 0, errno == EAGAIN || errno == EWOULDBLOCK {
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                guard poll(&pfd, 1, Int32(timeout * 1000)) > 0 else { throw Failure.unreachable("the proxy didn't take the request") }
                continue
            }
            throw Failure.unreachable(String(cString: strerror(errno)))
        }
    }

    /// `+proxy-connect`: ssh's ProxyCommand. Connects to `target` through the
    /// proxy and copies bytes both ways until both ends are done.
    static func bridge(fd: Int32, input: Int32 = 0, output: Int32 = 1) -> Int32 {
        var stdinOpen = true
        var buffer = [UInt8](repeating: 0, count: 65536)
        func pump(_ dest: Int32, _ bytes: ArraySlice<UInt8>) -> Bool {
            var off = 0
            while off < bytes.count {
                let n = bytes[off...].withUnsafeBytes { Darwin.write(dest, $0.baseAddress, $0.count) }
                if n > 0 { off += n; continue }
                if n < 0, errno == EINTR { continue }
                return false
            }
            return true
        }
        while true {
            var fds = [pollfd(fd: input, events: Int16(POLLIN), revents: 0)]
            if stdinOpen { fds.append(pollfd(fd: fd, events: Int16(POLLIN), revents: 0)) }
            let ready = poll(&fds, nfds_t(fds.count), -1)
            if ready < 0 { if errno == EINTR { continue }; break }
            if stdinOpen, fds[0].revents & Int16(POLLIN | POLLHUP | POLLERR | POLLNVAL) != 0 {
                let got = Darwin.read(input, &buffer, buffer.count)
                if got > 0 {
                    if !pump(fd, buffer[0..<got]) { break }
                } else if got == 0 || errno != EINTR {
                    stdinOpen = false
                    shutdown(fd, SHUT_WR)
                }
            }
            let at = stdinOpen ? 1 : 0
            if fds[at].revents & Int16(POLLIN | POLLHUP | POLLERR | POLLNVAL) != 0 {
                let got = recv(fd, &buffer, buffer.count, 0)
                if got > 0 {
                    if !pump(output, buffer[0..<got]) { break }
                } else if got == 0 || errno != EINTR {
                    break
                }
            }
        }
        return 0
    }

    /// The ProxyCommand ssh runs for this address: `libertty +proxy-connect`
    /// with the address, `%h` and `%p` left for ssh to fill in.
    func proxyCommand(executable: String) -> String {
        func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        return [quoted(executable), "+proxy-connect", "--proxy", quoted(redactedWithCredentials), "%h", "%p"].joined(separator: " ")
    }

    /// The address as written in the config (with the password, for the
    /// helper's own command line — ssh runs it as the user).
    var redactedWithCredentials: String {
        var s = "\(kind.rawValue)://"
        if let user {
            s += user.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? user
            if let password { s += ":" + (password.addingPercentEncoding(withAllowedCharacters: .urlPasswordAllowed) ?? password) }
            s += "@"
        }
        s += host.contains(":") ? "[\(host)]" : host
        return s + ":\(port)"
    }
}
