import Foundation
import Testing
@testable import LiberttyApp
@testable import LiberttyCore

struct AutomationAPITests {
    @Test func discoveryAndPolicyUseTheSameRegistry() throws {
        let methods = AutomationAPI.methods
        #expect(Set(methods.map(\.name)).count == methods.count)
        let layouts: Set<String> = ["focus", "zoom", "tabNew", "tabRename", "tabSelect", "tabClose", "tabMove",
                                    "split", "movePane", "swapPane", "resizePane"]
        let writing = layouts.union(["send", "sendKey", "kill", "rename", "scriptReload", "scriptRun"])
        #expect(Set(methods.filter { $0.access == .drive }.map(\.name)) == writing)
        var config = Config()
        _ = config.set("remote-control", "false")
        for method in methods {
            let entry = method.description
            #expect(JSONSerialization.isValidJSONObject(entry))
            let schema = try #require(entry["input_schema"] as? [String: Any])
            #expect(schema["additionalProperties"] as? Bool == false)
            let required = try #require(schema["required"] as? [String])
            #expect(required == method.arguments.filter { $0.value.required }.keys.sorted())
            let drives = writing.contains(method.name)
            #expect(entry["read_only"] as? Bool == !drives)
            let offline = ["zoom", "tabRename", "tabSelect", "tabMove"].contains(method.name)
            #expect((entry["requires_app"] as? Bool ?? false) == (!offline && (layouts.contains(method.name) || method.name == "tabInspect")))
            #expect((entry["requires_app_on_host"] as? Bool ?? false) == offline)
            #expect(RemoteControlPolicy.refusal("+api", ["describe", method.name], config: config) == nil)
            for args in [["call", method.name], ["--json", "call", method.name, "-"], ["call", "--json", method.name, "@args"]] {
                #expect((RemoteControlPolicy.refusal("+api", args, config: config) != nil) == drives)
            }
        }
        #expect(throws: AutomationAPI.Usage.self) { try APICLI.parse(["call", "shutdown"]) }
        #expect(throws: AutomationAPI.Usage.self) { try APICLI.parse(["list", "call", "send"]) }
        #expect(throws: AutomationAPI.Usage.self) { try APICLI.parse(["call", "list", "--json", "--json"]) }
    }

    @Test func argumentsAreCheckedBeforeConnecting() throws {
        let badInputs = [
            ("capture", #"{"id":"a","scrollback":1}"#),
            ("capture", #"{"id":"a","format":"jpg"}"#),
            ("list", #"{"extra":1}"#),
            ("layouts", #"{"client":null}"#),
            ("targetResolve", #"{"target":""}"#),
            ("sendKey", #"{"id":"a","keys":["enter",1]}"#),
            ("sendKey", #"{"id":"a","keys":[]}"#),
            ("send", #"{"id":"a"}"#),
            ("rename", #"{"id":"","label":"x"}"#),
            ("wait", #"{"id":"a","idleMs":true}"#),
            ("wait", #"{"id":"a","idleMs":3.2}"#),
            ("wait", #"{"id":"a","idleMs":-1e300}"#),
            ("wait", #"{"id":"a","idleMs":86400001}"#),
        ]
        let nowhere = DaemonAddress(host: "") { nil }
        for (name, json) in badInputs {
            let method = try AutomationAPI.method(name)
            let args = try APICLI.arguments(json)
            #expect(throws: AutomationAPI.Usage.self) { try method.call(args, address: nowhere, client: "test") }
        }
        #expect(throws: AutomationAPI.Usage.self) { try APICLI.arguments("[]") }
        try AutomationAPI.method("rename").validate(["id": "1", "label": ""])
        try AutomationAPI.method("capture").validate(["id": "1", "scrollback": false, "unwrap": true])
        try AutomationAPI.method("wait").validate(["id": "1", "idleMs": 1, "until": "idle"])
        try AutomationAPI.method("listPorts").validate([:])
    }

    @Test func layoutRequestsAreScopedToTheIntendedWindow() throws {
        let host = "builder"
        let args: [String: Any] = ["id": "abcd"]
        let focus = try AutomationAPI.LayoutOperation.focus.request(args, host: host)
        #expect(focus == ["kind": "focus", "id": "abcd", "host": host])
        let tab = try AutomationAPI.LayoutOperation.tabNew.request(["id": "abcd", "title": "Shell", "focus": false], host: host)
        #expect(tab == ["kind": "tab", "op": "new", "host": host, "id": "abcd", "title": "Shell", "focus": "0"])
        let split = try AutomationAPI.LayoutOperation.split.request(["id": "abcd", "direction": "down", "ratio": 35], host: "")
        #expect(split == ["kind": "split", "host": "", "beside": "abcd", "direction": "down", "share": "0.35", "focus": "1", "label": ""])
        var config = Config()
        _ = config.set("remote-control", "false")
        for method in AutomationAPI.methods {
            guard case .app(let operation) = method.target else { continue }
            let input: [String: Any] = ["id": "abcd", "to": 2]
            let request = try operation.request(input, host: "")
            #expect(RemoteControlPolicy.refuses(request, config: config) == (operation != .tabInspect))
            #expect(request["host"] == "")
            #expect(method.description["supports_host"] as? Bool == true)
            let remote = try operation.request(input, host: host)
            #expect(remote["host"] == host)
        }
    }

    @Test func layoutInputsAreValidatedBeforeMessaging() throws {
        let invalid = [
            ("focus", #"{"id":"A","host":"other"}"#),
            ("zoom", #"{"id":"A","mode":"yes"}"#),
            ("tabRename", #"{"id":"A"}"#),
            ("tabNew", #"{"id":"A","op":"delete"}"#),
            ("tabSelect", #"{"id":"A","kind":"action"}"#),
            ("tabClose", #"{"id":"A","force":true}"#),
            ("tabMove", #"{"id":"A"}"#),
            ("tabMove", #"{"id":"A","to":0}"#),
            ("tabMove", #"{"id":"A","to":true}"#),
            ("split", #"{"id":"A","ratio":false}"#),
            ("split", #"{"id":"A","ratio":91}"#),
            ("split", #"{"id":"A","direction":"center"}"#),
            ("split", #"{"id":"A","command":"echo"}"#),
            ("movePane", #"{"id":"A","to":"tab:0"}"#),
            ("movePane", #"{"id":"A","to":"beside:"}"#),
            ("swapPane", #"{"id":"A","with":""}"#),
            ("resizePane", #"{"id":"A","points":1}"#),
            ("resizePane", #"{"id":"A","direction":"down","points":0}"#),
        ]
        for (name, json) in invalid {
            let method = try AutomationAPI.method(name)
            let args = try APICLI.arguments(json)
            #expect(throws: AutomationAPI.Usage.self) { try method.validate(args) }
        }
        let move = try AutomationAPI.method("movePane")
        for target in ["new-tab", "new-window", "tab:2", "beside:B"] {
            try move.validate(["id": "A", "to": target])
        }
        try AutomationAPI.method("resizePane").validate(["id": "A", "direction": "equalize"])
    }

    @Test func tabClosePreservesConfirmation() throws {
        let close = AutomationAPI.LayoutOperation.tabClose
        let request = try close.request(["id": "a"], host: "")
        #expect(request == ["kind": "tab", "host": "", "id": "a", "op": "close"])
        let waiting = try close.result(["result": "ok", "text": "waiting for confirmation in Libertty"], info: request)
        #expect(waiting["pendingConfirmation"] as? Bool == true)
        let done = try close.result(["result": "ok"], info: request)
        #expect(done["pendingConfirmation"] as? Bool == false)
        let failure = #expect(throws: AutomationAPI.Failure.self) {
            try close.result(["result": "busy"], info: request)
        }
        #expect(failure?.code == CLI.ExitCode.busy)
    }
}
