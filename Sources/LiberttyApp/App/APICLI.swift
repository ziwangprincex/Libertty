import Foundation

/// Discovery works offline. A call takes the same arguments and returns
/// the same object as the Lua function libertty.call.
enum APICLI {
    private static let usage = "usage: libertty +api list | describe METHOD | call METHOD [JSON|@FILE|-] [--json]"

    enum Action {
        case list
        case describe(AutomationAPI.Method)
        case call(AutomationAPI.Method, String?)
    }

    /// Both the remote-control check and the command parse these words.
    /// Neither method discovery nor a refused call reads a file or stdin.
    static func parse(_ args: [String]) throws -> Action {
        let words = args.filter { $0 != "--json" }
        guard words.count >= args.count - 1 else { throw AutomationAPI.Usage(usage) }
        switch (words.first, words.count) {
        case ("list", 1): return .list
        case ("describe", 2): return .describe(try AutomationAPI.method(words[1]))
        case ("call", 2...3): return .call(try AutomationAPI.method(words[1]), words.count == 3 ? words[2] : nil)
        default: throw AutomationAPI.Usage(usage)
        }
    }

    static func drives(_ args: [String]) -> Bool {
        guard case .call(let method, _) = try? parse(args) else { return false }
        return method.access == .drive
    }

    static func run(_ args: [String]) -> Int32 {
        let json = args.contains("--json")
        do {
            let value: [String: Any]
            switch try parse(args) {
            case .list where !json:
                for method in AutomationAPI.methods {
                    var description = method.summary
                    if case .app(let operation) = method.target {
                        description += operation.editsSavedLayout ? " (saved locally or in a running window)" : " (running app)"
                    }
                    print(method.name.padding(toLength: 14, withPad: " ", startingAt: 0)
                          + (method.access == .read ? "read   " : "write  ") + description)
                }
                return CLI.ExitCode.ok
            case .list:
                value = ["methods": AutomationAPI.methods.map(\.description)]
            case .describe(let method):
                value = method.description
            case .call(let method, let input):
                let args = try input.map(arguments) ?? [:]
                value = try method.call(args, address: CLI.daemon, client: "cli +api")
            }
            var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
            if json { options.insert(.prettyPrinted) }
            let data = try JSONSerialization.data(withJSONObject: value, options: options)
            print(String(decoding: data, as: UTF8.self))
            return CLI.ExitCode.ok
        } catch let error as AutomationAPI.Failure {
            CLI.fail(error.message)
            return error.code
        } catch let error as AutomationAPI.Usage {
            CLI.fail(error.description)
            return CLI.ExitCode.usage
        } catch {
            CLI.fail(error.localizedDescription)
            return CLI.ExitCode.failure
        }
    }

    /// JSON|@FILE|- for both +api and +do --args. Read one byte beyond the
    /// limit so an oversized object can never be run as a valid prefix.
    static func arguments(_ source: String) throws -> [String: Any] {
        let limit = AutomationAPI.maxBytes
        let problem = AutomationAPI.Usage("expected a JSON object of at most \(limit >> 20) MB (JSON, @FILE or -)")
        var data = Data()
        if source == "-" || source.hasPrefix("@") {
            let file: FileHandle
            if source == "-" {
                file = .standardInput
            } else {
                let path = String(source.dropFirst())
                guard !path.isEmpty, let opened = FileHandle(forReadingAtPath: path) else {
                    throw AutomationAPI.Usage("can't read \(source)")
                }
                file = opened
            }
            defer { if source != "-" { try? file.close() } }
            while let bytes = try file.read(upToCount: min(65536, limit + 1 - data.count)), !bytes.isEmpty {
                data.append(bytes)
                guard data.count <= limit else { throw problem }
            }
        } else {
            guard source.utf8.count <= limit else { throw problem }
            data = Data(source.utf8)
        }
        guard let args = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw problem }
        return args
    }
}
