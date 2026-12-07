import CLua
import Foundation
import LiberttyCore

/// `libertty +do SCRIPT.lua [KEY=VALUE...]` — a Lua 5.4 script (LuaRuntime):
///
///     libertty +do script.lua n=2 on=true name=x   a file (it ends in .lua or has a slash in it)
///     libertty +do -e 'return 1 + 1'               code on the command line
///     libertty +do - < script.lua                   code on stdin
///     libertty +do 'return 6 * 7'                   code in the argument itself
///
/// What the script returns is printed as JSON; `--json` indents it. `KEY=VALUE`
/// arguments and `--args JSON|@FILE|-` are `libertty.args`: a value is a number
/// or a boolean as it is written (`n=2`, `on=true`), else a string. `--for 10m`
/// gives up after that long (exit 124). Exits 2 on a usage error, 1 when the
/// script fails, and with the status `libertty.stop(code)` names.
enum LuaCLI {
    static let usage = "usage: libertty +do SCRIPT.lua | -e CODE | - | CODE [KEY=VALUE...] "
        + "[--args JSON|@FILE|-] [--json] [--for DURATION]"

    /// What the command line asked for.
    struct Invocation {
        var code: String
        /// What the script is called in its messages: "@file", "=stdin", "=(command line)".
        var name: String
        var arguments: [String: Any]
        var pretty: Bool
        var deadline: Date?
    }

    enum Parsed {
        case usage(String)
        case run(Invocation)
    }

    static func run(_ args: [String]) -> Int32 {
        let invocation: Invocation
        switch parse(args) {
        case .usage(let why):
            LuaOutput.error(why)
            return CLI.ExitCode.usage
        case .run(var asked):
            // A script that is a file is read here: a file named but not readable (or not
            // UTF-8 text, or over the cap) is the script's failure, not the command line's.
            if asked.name.hasPrefix("@") {
                let path = String(asked.name.dropFirst())
                guard let data = FileManager.default.contents(atPath: path), data.count <= LuaJSON.maxBytes,
                      let text = String(data: data, encoding: .utf8) else {
                    LuaOutput.error("can't read \(path) (UTF-8 text of at most \(LuaJSON.maxBytes >> 20) MB)")
                    return CLI.ExitCode.failure
                }
                asked.code = text
            }
            invocation = asked
        }
        let session = ProcessInfo.processInfo.environment["LIBERTTY_SESSION"].flatMap { $0.isEmpty ? nil : $0 }
        let runtime = LuaRuntime(address: CLI.daemon, arguments: invocation.arguments, session: session,
                                 pretty: invocation.pretty, deadline: invocation.deadline)
        switch runtime.run(code: invocation.code, name: invocation.name) {
        case .finished(let json):
            if let json { LuaOutput.write(json + "\n") }
            return CLI.ExitCode.ok
        case .stopped(let code, let json):
            if let json { LuaOutput.write(json + "\n") }
            return code
        case .failed(let message):
            LuaOutput.error(message)
            return CLI.ExitCode.failure
        case .gone:
            LuaOutput.error("liberttyd went away")
            return CLI.ExitCode.failure
        }
    }

    // MARK: The command line

    /// The arguments as they are given, without reading anything: `.usage(why)` or what to run.
    static func parse(_ args: [String]) -> Parsed {
        var script: (code: String, name: String)?
        var pairs: [(String, String)] = []
        var json: Any?
        var pretty = false, duration: Double?
        var i = 0
        func value(of flag: String) -> String? {
            // `--flag VALUE` or `--flag=VALUE`.
            if args[i] == flag { guard i + 1 < args.count else { return nil }; i += 1; return args[i] }
            return String(args[i].dropFirst(flag.count + 1))
        }
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--json":
                pretty = true
            case let flag where flag == "--args" || flag.hasPrefix("--args="):
                guard let given = value(of: "--args"), let source = argumentsSource(given) else {
                    return .usage("\(usage) (--args takes JSON, @FILE or -)")
                }
                let text: String?
                switch source {
                case .text(let inline): text = inline
                case .file(let path):
                    text = FileManager.default.contents(atPath: path).flatMap { $0.count <= LuaJSON.maxBytes ? String(decoding: $0, as: UTF8.self) : nil }
                case .stdin: text = standardInput()
                }
                guard let text, let object = jsonObject(text) else { return .usage("--args: not a JSON object (or over \(LuaJSON.maxBytes >> 20) MB)") }
                json = object
            case let flag where flag == "--for" || flag.hasPrefix("--for="):
                guard let text = value(of: "--for"), let seconds = seconds(text) else {
                    return .usage("\(usage) (--for takes a time: 30, 30s, 10m, 1h, 1d)")
                }
                duration = seconds
            case "-e":
                guard i + 1 < args.count else { return .usage(usage) }
                guard script == nil else { return .usage("\(usage) (one script only)") }
                script = (args[i + 1], "=(command line)")
                i += 1
            case "-":
                guard script == nil else { return .usage("\(usage) (one script only)") }
                script = (standardInput(), "=stdin")
            case "--":
                // What follows is the script and its arguments, whatever they look like.
                for rest in args[(i + 1)...] {
                    guard script == nil else { return .usage("\(usage) (one script only)") }
                    script = (rest, isFile(rest) ? "@" + rest : "=(command line)")
                }
                i = args.count
            default:
                if arg.hasPrefix("-"), arg.count > 1 { return .usage("\(usage) (unknown option \(arg))") }
                if script == nil {
                    script = (arg, isFile(arg) ? "@" + arg : "=(command line)")
                } else {
                    guard let equals = arg.firstIndex(of: "="), equals != arg.startIndex else {
                        return .usage("\(usage) (\(arg) isn't KEY=VALUE)")
                    }
                    pairs.append((String(arg[..<equals]), String(arg[arg.index(after: equals)...])))
                }
            }
            i += 1
        }
        guard let script else { return .usage(usage) }
        var arguments = (json as? [String: Any]) ?? [:]
        for (key, text) in pairs {
            guard !key.isEmpty else { return .usage("\(usage) (\(key)=\(text) has no key)") }
            arguments[key] = typed(text)
        }
        return .run(Invocation(code: script.code, name: script.name, arguments: arguments, pretty: pretty,
                               deadline: duration.map { Date().addingTimeInterval($0) }))
    }

    /// A script argument is a file when it ends in `.lua` or has a slash in it; anything else is code.
    static func isFile(_ argument: String) -> Bool {
        argument.hasSuffix(".lua") || argument.contains("/")
    }

    /// `KEY=VALUE`'s VALUE as written: a boolean, a number (Lua's own syntax: `2`, `1.5`, `1e3`, `0x10`) or a string.
    static func typed(_ text: String) -> Any {
        if text == "true" { return true }
        if text == "false" { return false }
        // A state of its own, only to read the number: nothing in it can be reached from a script.
        let L = luaL_newstate()
        guard let L else { return text }
        defer { lua_close(L) }
        // `lua_stringtonumber` takes the string itself and pushes the number when the
        // whole of it is one (the same syntax as Lua's own numerals): it answers the
        // bytes converted plus the terminating NUL (luaO_str2num: `(e - s) + 1`), so
        // `2x` (2 bytes) and `2` (2 with the NUL) are told apart. A NUL inside never converts.
        guard !text.utf8.contains(0), text.withCString({ Int(lua_stringtonumber(L, $0)) }) == text.utf8.count + 1 else { return text }
        if lua_isinteger(L, -1) != 0 { return Int(lua_tointegerx(L, -1, nil)) }
        return lua_tonumberx(L, -1, nil)
    }

    /// `30`, `30s`, `10m`, `1h`, `1d` (also `1.5h`): seconds, or nil when it isn't a time to wait.
    static func seconds(_ text: String) -> Double? {
        let units: [Character: Double] = ["s": 1, "m": 60, "h": 3600, "d": 86400]
        var number = text
        var scale = 1.0
        if let last = text.last, let unit = units[last] {
            number = String(text.dropLast())
            scale = unit
        }
        guard let value = Double(number), value > 0, value.isFinite, value * scale <= 1e9 else { return nil }
        return value * scale
    }

    private enum Source { case text(String), file(String), stdin }

    private static func argumentsSource(_ text: String) -> Source? {
        if text == "-" { return .stdin }
        if text.hasPrefix("@") { return text.count > 1 ? .file(String(text.dropFirst())) : nil }
        return text.isEmpty ? nil : .text(text)
    }

    private static func jsonObject(_ text: String) -> Any? {
        guard text.utf8.count <= LuaJSON.maxBytes, let data = text.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return value
    }

    /// Everything on stdin, up to the cap a script's answer has (a pipe that never ends is cut, not read forever).
    private static func standardInput() -> String {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        while data.count < LuaJSON.maxBytes {
            let n = buffer.withUnsafeMutableBytes { read(STDIN_FILENO, $0.baseAddress, $0.count) }
            if n > 0 { data.append(contentsOf: buffer[0..<n]) }
            else if n < 0 && errno == EINTR { continue }
            else { break }
        }
        return String(decoding: data, as: UTF8.self)
    }
}
