import Foundation

/// +cp uses OpenSSH's SFTP client. No remote shell or liberttyd is needed.
enum CopyCLI {
    struct Transfer {
        let host: String
        let recursive: Bool
        let paths: [String]
    }

    private struct Usage: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    static func run(_ args: [String]) -> Int32 {
        do {
            return try copy(parse(args, host: CLI.host?.destination))
        } catch let error as Usage {
            CLI.fail(error.message)
            return CLI.ExitCode.usage
        } catch {
            CLI.fail(error.localizedDescription)
            return CLI.ExitCode.failure
        }
    }

    /// Only an ssh name, optionally with a user. In particular, no option,
    /// ssh URI or shell syntax in a name ssh can substitute into ProxyCommand.
    private static func validate(_ host: String) throws {
        guard host.wholeMatch(of: #/(?:[a-zA-Z0-9_][a-zA-Z0-9_.+-]*@)?(?:[a-zA-Z0-9_][a-zA-Z0-9_.-]*|\[[a-fA-F0-9:.]+\])/#) != nil else {
            throw Usage("Expected an SSH host or user@host")
        }
    }

    static func parse(_ args: [String], host: String?) throws -> Transfer {
        let usage = Usage("usage: libertty +cp [-r] [--host HOST] [--] SOURCE… DESTINATION (one side is HOST:PATH or :PATH with --host)")
        var recursive = false, options = true
        var paths: [String] = [], remote: [Bool] = []
        var destination = host
        // scp sees a colon even when the next scalar is a combining mark.
        let prefix = #/((?:[^:/\[]*@)?\[[a-fA-F0-9:.]+\]|[^:/]*):/#.matchingSemantics(.unicodeScalar)
        for word in args {
            if options {
                if word == "--" { options = false; continue }
                if word == "-r" { recursive = true; continue }
                if word.hasPrefix("-") { throw usage }
            }
            guard !word.isEmpty else { throw usage }
            // A slash before the first colon means local, e.g. ./notes:today.
            // Brackets protect the colons in a literal IPv6 address.
            if let match = word.prefixMatch(of: prefix) {
                let name = String(match.1)
                guard let selected = name.isEmpty ? host : name else { throw Usage(":PATH needs --host HOST") }
                try validate(selected)
                guard destination == nil || destination == selected else { throw Usage("Use just one SSH host") }
                destination = selected
                let path = word[match.range.upperBound...]
                guard selected.lowercased() != "scp" || !path.utf8.starts(with: "//".utf8) else { throw usage }
                paths.append(selected + ":" + path)
                remote.append(true)
            } else {
                paths.append(word)
                remote.append(false)
            }
        }
        guard let destination, paths.count >= 2, let target = remote.last,
              remote.dropLast().allSatisfy({ $0 != target }) else { throw usage }
        return Transfer(host: destination, recursive: recursive, paths: paths)
    }

    private static func copy(_ transfer: Transfer) throws -> Int32 {
        let env = ProcessInfo.processInfo.environment
        // Force SFTP. In legacy scp mode the server would run a command
        // containing the file name. Pass even names starting with '-' after --.
        var args = ["-s"]
        if transfer.recursive { args.append("-r") }
        if let ssh = env["LIBERTTY_SSH"], !ssh.isEmpty { args += ["-S", ssh] }
        if let config = env["LIBERTTY_SSH_CONFIG"], !config.isEmpty { args += ["-F", config] }
        args += SSHAgent.options(for: transfer.host, setting: .current)
        if let proxy = SSHProxy.current, let exe = Bundle.main.executablePath {
            args += ["-o", "ProxyCommand=\(proxy.proxyCommand(executable: exe))"]
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/scp")
        process.arguments = args + ["--"] + transfer.paths
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? CLI.ExitCode.ok : CLI.ExitCode.failure
    }

    // MARK: +open --host

    private static let previews = Blocks.dataDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("Remote Previews", isDirectory: true)

    static func isPreview(_ url: URL) -> Bool {
        url.isFileURL && url.path.hasPrefix(previews.path + "/")
    }

    static func open(_ args: [String]) -> Int32 {
        guard let host = CLI.host?.destination else { return CLI.ExitCode.usage }
        do {
            let split = args.contains("--split")
            let paths = args.filter { $0 != "--split" }
            let files = try previewFiles(paths, host: host, root: previews, transfer: copy)
            guard !files.isEmpty else { return CLI.ExitCode.failure }
            return CLI.openFiles((split ? ["--split"] : []) + files.map(\.path))
        } catch let error as Usage {
            CLI.fail(error.message)
            return CLI.ExitCode.usage
        } catch {
            CLI.fail(error.localizedDescription)
            return CLI.ExitCode.failure
        }
    }

    /// Only named files can become previews, never a URL, pattern or editable
    /// block. Use one private folder per request so two opens can't overwrite
    /// each other. The app reads the files asynchronously after this CLI exits.
    static func previewFiles(_ paths: [String], host: String, root: URL,
                             transfer: (Transfer) throws -> Int32) throws -> [URL] {
        try validate(host)
        let usage = Usage("usage: libertty +open --host HOST [--split] FILE… (read-only files with distinct names)")
        guard !paths.isEmpty else { throw usage }
        var names = Set<String>()
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let files = try paths.map { path -> URL in
            let name = (path as NSString).lastPathComponent
            guard !path.hasPrefix("-"), !path.hasSuffix("/"), !name.isEmpty, name != ".", name != "..",
                  !path.contains("://"), URLComponents(string: path)?.scheme == nil,
                  path.rangeOfCharacter(from: CharacterSet(charactersIn: "*?[\\").union(.controlCharacters)) == nil,
                  names.insert(name.lowercased()).inserted else { throw usage }
            return folder.appendingPathComponent(name)
        }
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try fm.attributesOfItem(atPath: root.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        prunePreviews(in: root)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var ready = false
        defer { if !ready { try? fm.removeItem(at: folder) } }
        let request = try parse(paths.map { ":" + $0 } + [folder.path], host: host)
        guard try transfer(request) == CLI.ExitCode.ok else { return [] }
        for file in files {
            guard try fm.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType == .typeRegular,
                  Blocks.address(forFile: file) == nil, DocumentView.canShow(file) else {
                CLI.fail("Libertty can't preview \(file.lastPathComponent)")
                return []
            }
            try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file.path)
        }
        ready = true
        return files
    }

    private static func prunePreviews(in root: URL) {
        let fm = FileManager.default
        let cutoff = Date(timeIntervalSinceNow: -7 * 86_400)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys)) else { return }
        for entry in entries where UUID(uuidString: entry.lastPathComponent) != nil {
            guard let info = try? entry.resourceValues(forKeys: keys), info.isDirectory == true,
                  info.isSymbolicLink == false, let date = info.contentModificationDate, date < cutoff else { continue }
            try? fm.removeItem(at: entry)
        }
    }
}
