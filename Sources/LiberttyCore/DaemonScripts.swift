import CLua
#if canImport(Darwin)
import Darwin
import Foundation
#else
#if canImport(Musl)
import Musl
#else
import Glibc
#endif
import Dispatch
import FoundationEssentials
#endif

/// One serial Lua state per daemon. Session I/O never waits for a handler.
final class DaemonScripts {
    static let shared = DaemonScripts()
    private let queue = DispatchQueue(label: "liberttyd.init.lua", qos: .utility)
    private let slots = DispatchSemaphore(value: 256)
    private let lock = NSLock()
    private var events = Set<String>()
    private var vm: OpaquePointer?
    private var commands = ""
    private var loadError: String?

    private struct Failure: Error { let message: String }

    private static let prelude = """
        local init = ...
        local commands, handlers = {}, {}
        local names, events = {}, {}
        local sort, concat, tostring, fail = table.sort, table.concat, tostring, error
        local loading = true
        local function register(group, list, name, fn)
          assert(loading, 'register handlers only during initialization')
          assert(type(name) == 'string' and #name <= 80 and name:match('^[%w_][%w_.-]*$'), 'invalid name')
          assert(type(fn) == 'function', 'expected a function')
          assert(not group[name], 'duplicate registration: ' .. name)
          group[name] = fn
          list[#list + 1] = name
        end
        libertty = {
          on = function(name, fn) register(handlers, events, name, fn) end,
          command = function(name, fn) register(commands, names, name, fn) end
        }
        init()
        loading = false
        sort(names)
        return function(op, name, text, id, time)
          if op == 'list' then return concat(names, '\\n') end
          if op == 'events' then return concat(events, '\\n') end
          if op == 'event' then
            if handlers[name] then handlers[name]({event=name, id=id, time=time, json=text}) end
            return ''
          end
          if not commands[name] then fail('unknown script command: ' .. name, 0) end
          local result = commands[name](text)
          if result == nil then return '' end
          return tostring(result)
        end
        """

    private func call(_ state: OpaquePointer, _ op: String, name: String = "", input: Data = Data(),
                      session: String = "", time: Double = 0) throws -> String {
        var success: Int32 = 0
        var count = 0
        let bytes = input.withUnsafeBytes { raw in
            libertty_script_call(state, op, name, raw.bindMemory(to: CChar.self).baseAddress,
                                 raw.count, session, time, &success, &count)
        }
        guard let bytes else { throw Failure(message: "init.lua failed") }
        let result = String(decoding: UnsafeRawBufferPointer(start: bytes, count: min(count, 65536)), as: UTF8.self)
        guard success != 0 else { throw Failure(message: String(result.prefix(1024))) }
        return result
    }

    /// Read only this host's configuration. A bad reload leaves the previous
    /// handlers, command names and their captured Lua state together.
    private func reload() throws {
        let path = userConfigDirectory().appendingPath("init.lua")
        var info = stat()
        var candidate: OpaquePointer?
        defer { if let candidate { libertty_script_free(candidate) } }
        var names = ""
        var kinds = Set<String>()
        if lstat(path, &info) == 0 || errno != ENOENT {
            guard let source = readPrivateFile(path, maxBytes: 256 << 10), let state = libertty_script_new() else {
                throw Failure(message: "cannot load \(path) (expected a nonempty user-owned file up to 256 KiB, writable only by its owner)")
            }
            candidate = state
            _ = try call(state, "init", name: Self.prelude, input: source)
            names = try call(state, "list")
            kinds = Set(try call(state, "events").split(separator: "\n").map(String.init))
        }
        swap(&vm, &candidate)
        commands = names
        loadError = nil
        lock.withLock { events = kinds }
    }

    func start() {
        if let message = request(["op": "reload"])["error"] as? String { DaemonServer.log(message) }
    }

    func wants(_ kind: String) -> Bool { lock.withLock { events.contains(kind) } }

    func publish(_ kind: String, session: String, time: Double, frame: Data) {
        guard frame.count <= 65536, slots.wait(timeout: .now()) == .success else { return }
        queue.async { [self] in
            defer { slots.signal() }
            guard let vm else { return }
            do {
                _ = try call(vm, "event", name: kind, input: frame, session: session, time: time)
            } catch let problem as Failure {
                DaemonServer.log("init.lua \(kind): \(problem.message)")
            } catch { DaemonServer.log("init.lua event failed") }
        }
    }

    func request(_ request: [String: String]) -> [String: Any] {
        queue.sync {
            do {
                switch request["op"] {
                case "reload": try reload()
                case "list": break
                case "run":
                    guard let vm, let name = request["name"], !name.utf8.contains(0) else {
                        throw Failure(message: loadError ?? "no script command registered")
                    }
                    let input = Data((request["text"] ?? "").utf8)
                    return ["ok": true, "text": try call(vm, "run", name: name, input: input)]
                default: throw Failure(message: "invalid script operation")
                }
                if let loadError { throw Failure(message: loadError) }
                return ["ok": true, "text": commands]
            } catch let problem as Failure {
                if vm == nil && request["op"] == "reload" { loadError = problem.message }
                return ["ok": false, "error": problem.message]
            } catch { return ["ok": false, "error": "init.lua failed"] }
        }
    }
}
