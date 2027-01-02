import AppKit
import LiberttyCore

struct BlockPackage: Decodable {
    let id: String
    let title: String
    let permissions: [String]?
    static var folder: URL { ConfigStore.directory.appendingPathComponent("blocks") }
    var directory: URL { Self.folder.appendingPathComponent(id) }
    var page: URL { directory.appendingPathComponent("index.html") }
    static let reserved = Set(Blocks.kinds.keys).union(["terminal", "browser", "document", "editor"])

    static func valid(_ id: String) -> Bool {
        id.range(of: #"^[a-z][a-z0-9-]{0,62}$"#, options: .regularExpression) != nil && !reserved.contains(id)
    }

    static func read(_ directory: URL) throws -> Self {
        let manifest = directory.appendingPathComponent("manifest.json")
        for file in [directory, manifest, directory.appendingPathComponent("index.html")] {
            let info = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey])
            let expected = file == directory ? info.isDirectory : info.isRegularFile
            guard info.isSymbolicLink != true, expected == true else { throw AutomationAPI.Usage("invalid block file: \(file.path)") }
        }
        let block = try JSONDecoder().decode(Self.self, from: Data(contentsOf: manifest))
        guard valid(block.id), !block.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              block.title.count <= 100 else { throw AutomationAPI.Usage("invalid or reserved block ID or title") }
        for name in block.permissions ?? [] { _ = try AutomationAPI.method(name) }
        return block
    }

    static func named(_ name: String) -> Self? {
        guard valid(name), let block = try? read(folder.appendingPathComponent(name)), block.id == name else { return nil }
        return block
    }

    static var installed: [Self] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted().compactMap(named)
    }

    static func install(_ source: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let scratch = folder.appendingPathComponent(".install-" + UUID().uuidString)
        defer { try? fm.removeItem(at: scratch) }
        if source.hasPrefix("github:") {
            let repo = String(source.dropFirst(7))
            guard repo.range(of: #"^[a-zA-Z0-9_-]+/[a-zA-Z0-9_-][a-zA-Z0-9_.-]*$"#, options: .regularExpression) != nil
            else { throw AutomationAPI.Usage("expected github:OWNER/REPO") }
            let git = Process()
            git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            git.arguments = ["clone", "--depth", "1", "--", "https://github.com/\(repo).git", scratch.path]
            try git.run()
            git.waitUntilExit()
            guard git.terminationStatus == 0 else { throw AutomationAPI.Failure("could not download \(repo)") }
        } else {
            let local = URL(fileURLWithPath: source).resolvingSymlinksInPath()
            _ = try read(local)
            guard !scratch.resolvingSymlinksInPath().path.hasPrefix(local.path + "/") else {
                throw AutomationAPI.Usage("choose a block directory outside the installation folder")
            }
            try fm.copyItem(at: local, to: scratch)
        }
        let git = scratch.appendingPathComponent(".git")
        if fm.fileExists(atPath: git.path) { try fm.removeItem(at: git) }
        let package = try read(scratch)
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey]
        if let files = fm.enumerator(at: scratch, includingPropertiesForKeys: Array(keys)) {
            for case let file as URL in files {
                let values = try file.resourceValues(forKeys: keys)
                guard values.isSymbolicLink != true, values.isRegularFile == true || values.isDirectory == true
                else { throw AutomationAPI.Usage("unsupported file: \(file.lastPathComponent)") }
            }
        }
        try fm.moveItem(at: scratch, to: package.directory)
        print("Installed \(package.id) · API: \((package.permissions ?? []).joined(separator: ", "))")
    }
}

/// Each package can call only the individual API methods in its manifest.
final class InstalledBlock: BlockService {
    static let symbol = "square.grid.2x2"
    let package: BlockPackage
    weak var host: BlockHost?
    var title: String { package.title }
    private var closed = false
    private static let instances = NSHashTable<InstalledBlock>.weakObjects()
    private var stateURL: URL { Blocks.dataDirectory.appendingPathComponent("block-state/\(package.id).json") }

    init(_ package: BlockPackage) {
        self.package = package
        Self.instances.add(self)
    }

    func close() {
        closed = true
        Self.instances.remove(self)
    }
    func suspend() { host?.send("suspend", [:]) }
    func promptArrived() { host?.send("commandFinished", [:]) }

    func handle(_ method: String, _ params: [String: Any], reply: @escaping (Result<Any, BlockError>) -> Void) {
        do {
            guard !closed else { throw BlockError("block closed") }
            switch method {
            case "state.load":
                guard FileManager.default.fileExists(atPath: stateURL.path) else { return reply(.success([:])) }
                reply(.success(try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL))))
            case "state.save", "publish":
                let data = try JSONSerialization.data(withJSONObject: params)
                guard data.count <= 1_048_576 else { throw BlockError("payload exceeds 1 MB") }
                if method == "state.save" {
                    try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: stateURL, options: .atomic)
                } else {
                    for block in Self.instances.allObjects where block !== self {
                        block.host?.send("message", ["from": package.id, "data": params])
                    }
                }
                reply(.success(true))
            default:
                guard package.permissions?.contains(method) == true else { throw BlockError("not declared in manifest: \(method)") }
                let api = try AutomationAPI.method(method)
                guard api.access == .read || ConfigStore.shared.config.remoteControl else { throw BlockError(RemoteControlPolicy.message) }
                if case .app(let operation) = api.target {
                    try api.validate(params)
                    let request = try operation.request(params, host: "")
                    let windows = PromptQueues.controllers
                    let answer = PaneRequests.layoutReply(request, in: windows)
                    reply(.success(try operation.result(answer, info: request)))
                } else {
                    blockWork(reply) {
                        try api.call(params, address: .local, client: "block", deadline: Date().addingTimeInterval(3))
                    }
                }
            }
        } catch let error as BlockError { reply(.failure(error)) }
        catch { reply(.failure(BlockError(error.localizedDescription))) }
    }
}
