import Foundation
import Testing
@testable import LiberttyApp
@testable import LiberttyCore

/// `libertty +do`: Lua 5.4 in the app binary (LuaRuntime, LuaCLI), with what
/// a script gets of the standard library, how its values cross as JSON, how
/// it hears of events and waits for them, and the programs it runs.
///
/// Nothing here asks a liberttyd: events come from a script's own
/// `LuaEventSource`, and a call to one that isn't there answers at once.
struct LuaTests {
    /// An address nothing answers on (the tests' own environment may hold a real socket).
    private static let nowhere = DaemonAddress(host: "") { nil }

    /// Events a script is given, as they come: what is already there, then what is sent later.
    final class Events: LuaEventSource, @unchecked Sendable {
        private let lock = NSLock()
        private var queue: [[String: Any]] = []
        private var opened = 0

        init(_ ready: [[String: Any]] = []) { queue = ready }

        var openCount: Int { lock.withLock { opened } }
        var isGone: Bool { false }

        func open() -> String? { lock.withLock { opened += 1 }; return nil }

        func next(within seconds: Double) -> [String: Any]? {
            lock.withLock {
                guard !queue.isEmpty else { return nil }
                return queue.removeFirst()
            }
        }

        func send(_ event: [String: Any]) { lock.withLock { queue.append(event) } }
    }

    private func runtime(_ events: LuaEventSource? = nil, arguments: [String: Any] = [:],
                         session: String? = nil, pretty: Bool = false, memoryLimit: Int = LuaRuntime.maxMemory) -> LuaRuntime {
        LuaRuntime(address: Self.nowhere, arguments: arguments, session: session, pretty: pretty, events: events,
                   memoryLimit: memoryLimit)
    }

    /// Run `code`, which is expected to end by returning.
    private func finished(_ code: String, _ runtime: LuaRuntime) throws -> String? {
        switch runtime.run(code: code, name: "=(test)") {
        case .finished(let json): return json
        case .stopped(let code, _): throw Failure("the script stopped (status \(code))")
        case .failed(let message): throw Failure("the script failed: \(message)")
        case .gone: throw Failure("liberttyd went away")
        }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private func object(_ json: String?) throws -> [String: Any] {
        let text = try #require(json)
        let data = Data(text.utf8)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func event(_ kind: String, id: String = "s1", _ fields: [String: Any] = [:]) -> [String: Any] {
        var event = fields
        event["event"] = kind
        event["id"] = id
        event["time"] = 1.0
        return event
    }

    // MARK: What a script returns

    @Test func whatItReturnsComesOutAsJSON() throws {
        let json = try finished("""
            return { n = 6 * 7, s = "two\\nlines", t = true, f = false, list = { 1, 2, 3 }, empty = {}, nested = { a = { 1.5 } } }
            """, runtime())
        #expect(json == "{\"empty\":{},\"f\":false,\"list\":[1,2,3],\"n\":42,\"nested\":{\"a\":[1.5]},\"s\":\"two\\nlines\",\"t\":true}")
    }

    @Test func nothingAndNullAreTheSameInAnObject() throws {
        #expect(try finished("return nil", runtime()) == nil)
        #expect(try finished("return {}", runtime()) == "{}")
        // `json.null` is null wherever it is; a key set to nil isn't there.
        #expect(try finished("return { a = libertty.json.null, b = 1 }", runtime()) == "{\"a\":null,\"b\":1}")
        #expect(try finished("return { a = nil, b = 1 }", runtime()) == "{\"b\":1}")
        #expect(try finished("return { libertty.json.null, 1 }", runtime()) == "[null,1]")
        #expect(try finished("return { 1, 2, 4 }", runtime()) == "[1,2,4]")
    }

    @Test func whatHasNoJSONFormIsTheScriptsFailure() {
        for code in ["return print", "return function() end", "return { [true] = 1 }", "return 0/0", "return 1/0"] {
            switch runtime().run(code: code, name: "=(test)") {
            case .failed: break
            default: Issue.record("\(code) should fail, not return")
            }
        }
    }

    @Test func jsonRoundTrips() throws {
        #expect(try finished("""
            local text = libertty.json.encode({ b = 2, a = { 1, "x" } })
            local back = libertty.json.decode(text)
            return back.b + back.a[1] .. back.a[2]
            """, runtime()) == "\"3x\"")
        // Decoding is JSON: a scalar too, and null is json.null.
        #expect(try finished("return libertty.json.decode('null') == libertty.json.null", runtime()) == "true")
        #expect(try finished("return libertty.json.decode('5') + 1", runtime()) == "6")
        switch runtime().run(code: "return libertty.json.decode('{')", name: "=(test)") {
        case .failed(let message): #expect(message.contains("not JSON"))
        default: Issue.record("decode of a broken text should fail")
        }
    }

    @Test func anIndentedAnswerIsTheSameAnswer() throws {
        #expect(try finished("return { a = 1, b = { 2 } }", runtime(pretty: true)) == "{\n  \"a\": 1,\n  \"b\": [\n    2\n  ]\n}")
    }

    // MARK: The standard library it gets

    @Test func itCantEndTheProcessOrGoThroughAFile() throws {
        let code = """
            return {
              debug = type(debug), popen = type(io.popen), execute = type(os.execute), exit = type(os.exit),
              loadlib = type(package.loadlib), load = type(load), loadfile = type(loadfile), dofile = type(dofile),
              require = type(require), print = type(print), os = type(os), io = type(io)
            }
            """
        let answer = try object(try finished(code, runtime()))
        #expect(answer["debug"] as? String == "nil")
        #expect(answer["popen"] as? String == "nil")
        #expect(answer["execute"] as? String == "nil")
        #expect(answer["exit"] as? String == "nil")
        #expect(answer["loadlib"] as? String == "nil")
        #expect(answer["require"] as? String == "function")
        // What is left is what a script needs: the rest of os and io, print, and text-only load.
        #expect(answer["load"] as? String == "function")
        #expect(answer["loadfile"] as? String == "function")
        #expect(answer["dofile"] as? String == "function")
        #expect(answer["print"] as? String == "function")
        #expect(answer["os"] as? String == "table")
        #expect(answer["io"] as? String == "table")
    }

    @Test func requireLoadsOnlyWhatTheScriptNamed() throws {
        // package.preload still works: a script loading what it wrote.
        #expect(try finished("""
            package.preload["m"] = function() return { value = 5 } end
            return require("m").value
            """, runtime()) == "5")
        // Anything else would open a file or a C library.
        for name in ["no.such.module", "socket", "./x"] {
            switch runtime().run(code: "return require(\"\(name)\")", name: "=(test)") {
            case .failed(let message): #expect(message.contains("package.preload"))
            default: Issue.record("require(\"\(name)\") should fail")
            }
        }
    }

    @Test func loadTakesTextOnly() throws {
        #expect(try finished("return load('return 1 + 1')()", runtime()) == "2")
        // With an environment of its own, and from a reader function.
        #expect(try finished("local f = load('return x', 'chunk', 't', { x = 9 }); return f()", runtime()) == "9")
        #expect(try finished("""
            local parts, i = { "return ", "40 + 2" }, 1
            return load(function() local p = parts[i]; i = i + 1; return p end)()
            """, runtime()) == "42")
        // Bytecode is refused (a crafted one can crash the interpreter itself).
        let bytes = "return 'x'"
        let signature = "\\u{1b}Lua"  // what a compiled chunk starts with
        for code in ["return assert(load(\"\(signature)\(bytes)\"))"] {
            switch runtime().run(code: code, name: "=(test)") {
            case .failed: break
            default: Issue.record("\(code) should refuse bytecode")
            }
        }
    }

    @Test func errorsAreTheScriptsFailure() {
        for (code, what) in [("return (", "near <eof>"), ("error('boom')", "boom"), ("local t = nil; return t.x", "nil value"),
                             ("libertty.nope()", "nil value"), ("libertty.on('nope', function() end)", "unknown event"),
                             ("libertty.on('bell')", "takes a function"), ("libertty.call('nope')", "unknown method"),
                             ("libertty.exec('ls')", "list of arguments"), ("libertty.wait('bell', 1)", "table of fields"),
                             ("libertty.stop(256)", "0 to 255")] {
            switch runtime().run(code: code, name: "=(test)") {
            case .failed(let message): #expect(message.contains(what), "\(code): \(message)")
            default: Issue.record("\(code) should fail")
            }
        }
    }

    @Test func theMemoryItMayUseIsCapped() {
        let runtime = runtime(memoryLimit: 8 << 20)
        switch runtime.run(code: "local t = {}; for i = 1, 1e7 do t[i] = string.rep('x', 100) end", name: "=(test)") {
        case .failed(let message): #expect(message.contains("not enough memory"))
        default: Issue.record("a script over its memory limit should fail, not grow")
        }
        // And it is usable afterwards.
        #expect(try! finished("return 1 + 1", runtime) == "2")
    }

    // MARK: Timers

    @Test func timersRunInTheOrderTheyAreDue() throws {
        // The script stops from a timer: what it returned still comes out.
        let events = Events()
        switch runtime(events).run(code: """
            libertty.after(0.05, function() libertty.stop(4) end)
            return "stopped by a timer"
            """, name: "=(test)") {
        case .stopped(let code, let json):
            #expect(code == 4)
            #expect(json == "\"stopped by a timer\"")
        default: Issue.record("the timer should have stopped the script")
        }
    }

    @Test func aRepeatingTimerTicksUntilItIsCancelled() throws {
        // Counted by the timer itself, not against the clock: a busy runner
        // puts time between ticks but never takes a tick away.
        let events = Events()
        switch runtime(events).run(code: """
            local ticks = 0
            local id
            id = libertty.every(0.01, function()
              ticks = ticks + 1
              if ticks < 3 then return end
              -- The timer takes itself away; cancelling it again finds nothing.
              if not libertty.cancel(id) then libertty.stop(1) return end
              if libertty.cancel(id) then libertty.stop(2) return end
              libertty.stop(0)
            end)
            -- Only reached when the ticks stop coming.
            libertty.after(5, function() libertty.stop(100) end)
            """, name: "=(test)") {
        case .stopped(let code, _): #expect(code == 0, "status \(code): ticks or cancel wrong")
        default: Issue.record("the timers should have ended the script")
        }
    }

    // MARK: Events

    @Test func aHandlerIsCalledWithTheEvent() {
        // A handler has no answer to give; it ends the script with a status that says what it was handed.
        let script = """
            libertty.on("bell", function(ev) if ev.id ~= "s1" then error("wrong id") end; libertty.stop(1) end)
            libertty.on("title", function(ev) if ev.title ~= "one" then error("wrong title") end; libertty.stop(2) end)
            """
        for (events, status) in [(Events([event("bell")]), Int32(1)), (Events([event("title", ["title": "one"])]), Int32(2))] {
            switch runtime(events).run(code: script, name: "=(test)") {
            case .stopped(let code, _): #expect(code == status)
            case .failed(let message): Issue.record("the handler failed: \(message)")
            default: Issue.record("the handler should have stopped the script with \(status)")
            }
        }
    }

    @Test func aHandlerSeesTheEventWaitWasFor() throws {
        // `wait` used to take the event for itself: a handler registered for the same kind never heard it.
        let events = Events([event("bell")])
        switch runtime(events).run(code: """
            local heard = 0
            libertty.on("bell", function(ev) heard = heard + 1 end)
            local ev, why = libertty.wait("bell", nil, 1)
            libertty.stop(0)
            return { heard = heard, event = ev and ev.event, why = why }
            """, name: "=(test)") {
        case .stopped(0, let json):
            let answer = try object(json)
            #expect(answer["heard"] as? Int == 1)
            #expect(answer["event"] as? String == "bell")
            #expect(answer["why"] == nil)
        default: Issue.record("wait should have returned the event")
        }
    }

    @Test func everyEventThatArrivesTogetherIsDelivered() throws {
        // A read can bring several frames; each has to reach whoever is waiting for it.
        let events = Events([event("bell"), event("title", ["title": "a"]), event("title", ["title": "b"]), event("bell")])
        switch runtime(events).run(code: """
            local bells, titles = 0, 0
            libertty.on("bell", function() bells = bells + 1 end)
            libertty.on("title", function() titles = titles + 1 end)
            local first = libertty.wait("title", { title = "b" }, 1)
            local second = libertty.wait("bell", nil, 1)
            libertty.stop(0)
            return { bells = bells, titles = titles, first = first and first.title, second = second and second.event }
            """, name: "=(test)") {
        case .stopped(0, let json):
            let answer = try object(json)
            #expect(answer["bells"] as? Int == 2)
            #expect(answer["titles"] as? Int == 2)
            #expect(answer["first"] as? String == "b")
            #expect(answer["second"] as? String == "bell")
        default: Issue.record("both waits should have returned")
        }
    }

    @Test func waitFiltersOnTheEventsFields() throws {
        let events = Events([event("title", ["title": "one"]), event("title", ["title": "two"])])
        switch runtime(events).run(code: """
            local ev = libertty.wait("title", { title = "two" }, 1)
            return ev and ev.title
            """, name: "=(test)") {
        case .finished(let json): #expect(json == "\"two\"")
        default: Issue.record("wait should have returned the second title")
        }
    }

    @Test func waitThatRunsOutOfTimeSaysSo() throws {
        let events = Events([event("title", ["title": "one"])])
        switch runtime(events).run(code: """
            local bell, bellWhy = libertty.wait("bell", nil, 0.05)
            local other, otherWhy = libertty.wait("title", { title = "nope" }, 0.05)
            return { bell = bell, bellWhy = bellWhy, other = other, otherWhy = otherWhy }
            """, name: "=(test)") {
        case .finished(let json):
            let answer = try object(json)
            #expect(answer["bell"] == nil)
            #expect(answer["bellWhy"] as? String == "timed out")
            #expect(answer["other"] == nil)
            #expect(answer["otherWhy"] as? String == "timed out")
        default: Issue.record("both waits should have timed out")
        }
    }

    @Test func aHandlerThatFailsDoesNotStopTheScript() throws {
        let events = Events([event("bell")])
        switch runtime(events).run(code: """
            libertty.on("bell", function() error("boom") end)
            local ev = libertty.wait("title", nil, 0.05)
            return { got = ev == nil, stopped = libertty.stop(5) }
            """, name: "=(test)") {
        case .stopped(5, _): break
        default: Issue.record("the script should have gone on and stopped itself")
        }
    }

    @Test func aHandlerThatStopsEndsTheWaitWithItsStatus() {
        let events = Events([event("bell")])
        switch runtime(events).run(code: """
            libertty.on("bell", function() libertty.stop(3) end)
            libertty.wait("title", nil, 5)
            return "not reached"
            """, name: "=(test)") {
        case .stopped(3, _): break
        case .failed(let message): Issue.record("stopping from a handler isn't a failure: \(message)")
        default: Issue.record("the handler should have stopped the script")
        }
    }

    @Test func aStreamThatEndsIsGone() {
        final class Gone: LuaEventSource {
            func open() -> String? { nil }
            func next(within seconds: Double) -> [String: Any]? { nil }
            var isGone: Bool { true }
        }
        switch runtime(Gone()).run(code: """
            libertty.on("bell", function() end)
            return "not reached"
            """, name: "=(test)") {
        case .gone: break
        default: Issue.record("a script listening to a stream that ended should end as gone")
        }
    }

    @Test func withoutADaemonACallSaysSo() throws {
        let code = """
            local a, aWhy = libertty.call("list")
            local b, bWhy = libertty.call("sendKey", { id = "s1", keys = { "enter" } })
            return { a = a, aWhy = aWhy, b = b, bWhy = bWhy }
            """
        let answer = try object(try finished(code, runtime(Events())))
        #expect(answer["a"] == nil)
        #expect(answer["aWhy"] as? String == "liberttyd isn't running or didn't answer")
        #expect(answer["b"] == nil)
        #expect(answer["bWhy"] as? String == "liberttyd isn't running or didn't answer")
    }

    // MARK: Arguments

    @Test func argumentsAreTypedAsWritten() throws {
        let json = try finished("""
            return { n = libertty.args.n, on = libertty.args.on, off = libertty.args.off, name = libertty.args.name,
                     list = libertty.args.list, obj = libertty.args.obj }
            """, runtime(arguments: ["n": 2, "on": true, "off": false, "name": "x", "list": [1, "a"], "obj": ["k": 1.5]]))
        #expect(json == "{\"list\":[1,\"a\"],\"n\":2,\"name\":\"x\",\"obj\":{\"k\":1.5},\"off\":false,\"on\":true}")
        #expect(LuaCLI.typed("2") as? Int == 2)
        #expect(LuaCLI.typed("1.5") as? Double == 1.5)
        #expect(LuaCLI.typed("0x10") as? Int == 16)
        #expect(LuaCLI.typed("1e3") as? Double == 1000)
        #expect(LuaCLI.typed("true") as? Bool == true)
        for text in ["2x", "x", "", "1e", "inf", "nan"] {
            #expect(LuaCLI.typed(text) as? String == text, "\(text) is a string")
        }
    }

    @Test func thePanesSessionIsNamed() throws {
        let json = try finished("return { session = libertty.session_id, block = libertty.block_id }",
                               runtime(session: "abc123"))
        #expect(json == "{\"block\":\"abc123\",\"session\":\"abc123\"}")
        #expect(try finished("return libertty.session_id == nil", runtime()) == "true")
    }

    // MARK: The command line

    @Test func theCommandLineIsParsed() throws {
        func run(_ args: [String]) throws -> LuaCLI.Invocation {
            switch LuaCLI.parse(args) {
            case .run(let invocation): return invocation
            case .usage(let why): throw Failure("usage: \(why)")
            }
        }
        let script = try run(["script.lua", "n=2", "name=x"])
        #expect(script.name == "@script.lua")
        #expect(script.arguments["n"] as? Int == 2)
        #expect(script.arguments["name"] as? String == "x")
        #expect(script.pretty == false && script.deadline == nil)

        let inline = try run(["-e", "return 1", "--json", "--for", "10m"])
        #expect(inline.name == "=(command line)" && inline.code == "return 1")
        #expect(inline.pretty && inline.deadline != nil)

        // A path or a `.lua` name is a file; anything else is code; `--` ends the options.
        #expect(try run(["return 6 * 7"]).name == "=(command line)")
        #expect(try run(["dir/script"]).name == "@dir/script")
        #expect(try run(["--", "return 1"]).code == "return 1")
        #expect(try run(["-e", "return 1", "--args", "{\"a\":1}"]).arguments["a"] as? Int == 1)
        // KEY=VALUE is typed as written, and goes over the JSON.
        let both = try run(["-e", "return 1", "--args", "{\"n\":1}", "n=2"])
        #expect(both.arguments["n"] as? Int == 2)

        for args in [[], ["--nope"], ["-e"], ["-e", "a", "-e", "b"], ["-e", "a", "noequals"],
                     ["-e", "a", "--for"], ["-e", "a", "--for", "soon"], ["-e", "a", "--args", "["], ["-e", "a", "--args", "@"]] {
            switch LuaCLI.parse(args) {
            case .usage: break
            case .run: Issue.record("\(args) should be a usage error")
            }
        }
        #expect(LuaCLI.seconds("30") == 30)
        #expect(LuaCLI.seconds("1.5h") == 5400)
        #expect(LuaCLI.seconds("1d") == 86400)
        for text in ["", "0", "-1", "soon", "1x", "inf"] { #expect(LuaCLI.seconds(text) == nil, "\(text)") }
    }

    // MARK: Programs it runs

    @Test func execRunsAProgramAndCollectsWhatItWrote() throws {
        let json = try finished("""
            local r = libertty.exec({ "/bin/sh", "-c", "echo out; echo err 1>&2; exit 7" })
            return { ok = r.ok, code = r.code, out = r.stdout, err = r.stderr }
            """, runtime())
        #expect(json == "{\"code\":7,\"err\":\"err\\n\",\"ok\":false,\"out\":\"out\\n\"}")
    }

    @Test func execTakesAFolderAndEnvironment() throws {
        // /tmp is a link to /private/tmp: the folder is found by its path, and `pwd` prints what it is.
        let json = try finished("""
            local a = libertty.exec({ "/bin/pwd" }, { cwd = "/tmp" })
            local b = libertty.exec({ "/bin/sh", "-c", "echo $K" }, { env = { K = "v" } })
            local c = libertty.exec({ "/bin/sh", "-c", "echo $HOME" }, { env = { HOME = "/somewhere" } })
            return { a = a.stdout, b = b.stdout, c = c.stdout }
            """, runtime())
        let answer = try object(json)
        #expect((answer["a"] as? String)?.hasSuffix("/tmp\n") == true)
        #expect(answer["b"] as? String == "v\n")
        #expect(answer["c"] as? String == "/somewhere\n", "an env name replaces this command's own")
    }

    @Test func execThatCantRunSaysWhy() throws {
        let json = try finished("""
            local a = libertty.exec({ "/no/such/program" })
            local b = libertty.exec({})
            local c = libertty.exec({ "/bin/pwd" }, { cwd = "/no/such/folder" })
            return { a = a.ok, aCode = a.code, aError = a.error, b = b.error, c = c.error }
            """, runtime())
        let answer = try object(json)
        #expect(answer["a"] as? Bool == false)
        #expect(answer["aCode"] == nil, "there is no exit status for a program that never ran")
        #expect((answer["aError"] as? String)?.contains("No such file or directory") == true)
        #expect(answer["b"] as? String == "exec: no program to run")
        #expect((answer["c"] as? String)?.contains("isn't a folder") == true)
    }

    @Test func execThatRunsOutOfTimeIsCutShort() throws {
        let json = try finished("""
            local r = libertty.exec({ "/bin/sleep", "30" }, { timeout = 0.3 })
            return { ok = r.ok, timedOut = r.timed_out, error = r.error }
            """, runtime())
        #expect(json == "{\"error\":\"exec: timed out\",\"ok\":false,\"timedOut\":true}")
    }
}
