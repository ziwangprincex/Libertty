import Testing
@testable import LiberttyApp

struct TabCLITests {
    private func parse(_ kind: String, _ args: [String], session: String? = "mine", host: String? = nil) -> [String: String]? {
        TabCLI.request(kind, args, session: session, host: host)
    }

    @Test func IDsBelongToOneHost() {
        #expect(parse("tab", ["select"]) == ["kind": "tab", "id": "mine", "host": "", "op": "select"])
        #expect(parse("zoom", [], session: nil) == nil)
        #expect(parse("tab", ["new"], session: "") == nil)
        #expect(parse("tab", ["rename", "my task"], host: "dev") == nil)
        #expect(parse("zoom", ["other"], host: "") == nil)
        #expect(parse("zoom", ["other"], host: "dev") == ["kind": "zoom", "id": "other", "host": "dev"])
    }

    @Test func explicitModesAndTitles() {
        #expect(parse("zoom", ["--on", "other"]) == ["kind": "zoom", "id": "other", "host": "", "mode": "on"])
        #expect(parse("zoom", ["--off"])?["mode"] == "off")
        #expect(parse("zoom", [])?["mode"] == nil)
        #expect(parse("tab", ["rename", ""]) == ["kind": "tab", "op": "rename", "id": "mine", "host": "", "title": ""])
        #expect(parse("tab", ["rename", "other", "a b"])?["title"] == "a b")
        #expect(parse("tab", ["new", "--title", "开发 环境", "other", "--no-focus"], host: "dev") ==
                ["kind": "tab", "op": "new", "id": "other", "host": "dev", "title": "开发 环境", "focus": "0"])
    }

    @Test func tabOperationsUseStableIDsAndWorkspacePositions() {
        #expect(parse("tab", ["inspect", "other", "--json"], host: "dev") ==
                ["kind": "inspect-tab", "op": "inspect", "host": "dev", "id": "other", "json": "1"])
        #expect(parse("tab", ["inspect"])?["id"] == "mine")
        #expect(parse("tab", ["focus", "other"]) == parse("tab", ["select", "other"]))
        #expect(parse("tab", ["close"]) == ["kind": "tab", "op": "close", "host": "", "id": "mine"])
        #expect(parse("tab", ["move", "other", "--to", "1"]) ==
                ["kind": "tab", "op": "move", "id": "other", "host": "", "to": "1"])
        #expect(parse("tab", ["move", "--to", "3"])?["id"] == "mine")
        #expect(parse("tab", ["close"], host: "dev") == nil)
        #expect(parse("tab", ["close"], session: nil) == nil)
    }

    @Test func commandConsumesRemainingArguments() {
        let command = ["new", "--title", "Worker", "--no-focus", "-e", "echo", "--host", "demo", "--to", "1"]
        #expect(parse("tab", command) == [
            "kind": "tab", "op": "new", "host": "", "id": "mine", "focus": "0",
            "title": "Worker", "command": "echo --host demo --to 1",
        ])
        #expect(CLI.hostOption(command, of: "+tab") == .none)
    }

    @Test func remoteControlOffRefusesBothSides() {
        var config = Config()
        _ = config.set("remote-control", "false")
        for kind in ["tab", "zoom"] {
            #expect(RemoteControlPolicy.refusal("+" + kind, [], config: config) != nil)
            #expect(RemoteControlPolicy.refuses(["kind": kind], config: config))
            #expect(CLI.hostOption(["--host", "dev", "abcd"], of: "+" + kind) == .given("dev", rest: ["abcd"]))
        }
        for command in ["+tab", "+window"] {
            for op in ["list", "ls", "inspect"] {
                #expect(RemoteControlPolicy.refusal(command, [op, "--json"], config: config) == nil)
            }
            for op in ["new", "rename", "move", "select", "focus", "close"] {
                #expect(RemoteControlPolicy.refusal(command, [op, "inspect"], config: config) != nil)
            }
        }
        #expect(!RemoteControlPolicy.refuses(["kind": "inspect-tab"], config: config))
        #expect(RemoteControlPolicy.refuses(["kind": "tab", "op": "inspect"], config: config))
    }

    @Test func invalidArgumentsAreNeverSent() {
        for args in [[], ["close", "--force"], ["select", "a", "b"], ["select", "--no-focus"], ["rename"], ["rename", "one", "two", "three"],
                     ["new", "--title"], ["new", "--title", "--no-focus"], ["new", "--on"], ["new", "--title", "a", "--title", "b"],
                     ["new", "-e"], ["new", "-e", ""], ["new", "--title", "-e", "echo"], ["close", "-e", "echo"],
                     ["move"], ["move", "1"], ["move", "--to"], ["move", "--to", "0"], ["move", "--to", "-2"],
                     ["move", "--to", "foo"], ["move", "--to", "1", "--to", "2"], ["inspect", "--json", "--json"],
                     ["inspect", "--no-focus"], ["rename", "--json", "title"], ["new", "--json"], ["focus", "--to", "1"]] {
            #expect(parse("tab", args) == nil)
        }
        for args in [["--on", "--off"], ["--on", "--on"], ["--no-focus"], ["--title", "a"], ["a", "b"], [""]] {
            #expect(parse("zoom", args) == nil)
        }
    }
}
