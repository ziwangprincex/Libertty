import Foundation

/// `libertty +proxy-connect --proxy ADDRESS HOST PORT`: what ssh runs as
/// ProxyCommand for ssh-proxy. Connects to HOST:PORT through the proxy and
/// copies bytes both ways until both ends are done. Says why on stderr and
/// exits 1 when the proxy can't be used.
enum ProxyCLI {
    static func run(_ args: [String]) -> Int32 {
        var rest = args, proxyText: String?
        if let at = rest.firstIndex(of: "--proxy") {
            guard at + 1 < rest.count else { return fail("--proxy needs an address") }
            proxyText = rest[at + 1]
            rest.removeSubrange(at...(at + 1))
        }
        guard let text = proxyText ?? (rest.count == 3 ? rest.removeFirst() : nil) else {
            return fail("usage: libertty +proxy-connect --proxy ADDRESS HOST PORT")
        }
        guard rest.count == 2, let port = Int(rest[1]), (1...65535).contains(port) else {
            return fail("usage: libertty +proxy-connect --proxy ADDRESS HOST PORT")
        }
        guard let proxy = SSHProxy.parse(text) else {
            return fail(SSHProxy.Failure.notAnAddress(SSHProxy.redact(text)).errorDescription ?? "not a proxy address")
        }
        do {
            let fd = try proxy.open(to: rest[0], port: port)
            defer { close(fd) }
            return SSHProxy.bridge(fd: fd)
        } catch {
            return fail(error.localizedDescription)
        }
    }

    private static func fail(_ why: String) -> Int32 {
        FileHandle.standardError.write(Data("libertty +proxy-connect: \(why)\n".utf8))
        return 1
    }
}
