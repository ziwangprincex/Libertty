import Foundation
import Testing
@testable import LiberttyApp
@testable import LiberttyCore

struct ResourceCLITests {
    private func session(_ id: String, _ label: String) -> SessionInfo {
        SessionInfo(id: id, pid: 1, title: "", workingDirectory: "", cols: 80, rows: 24,
                    clients: 0, created: 0, command: "-zsh", label: label)
    }

    @Test func selectorsMustBeUnique() throws {
        let rows = [session("1234abcd", "build"), session("beef1234", "build"),
                    session("aa5b44cc", "abcd"), session("cd112233", "deadbeef")]
        #expect(try SessionTarget.find("1234abcd", in: rows).id == "1234abcd")
        #expect(try SessionTarget.find("#2", in: rows).id == "beef1234")
        #expect(try SessionTarget.find("eef1234", in: rows).id == "beef1234")
        #expect(try SessionTarget.find("@abcd", in: rows).id == "aa5b44cc")
        #expect(try SessionTarget.find("@deadbeef", in: rows).id == "cd112233")
        for invalid in ["", "@", "#0", "#-1", "#5", "abc", "1234", "abcd", "build", "@build", "deadbeef"] {
            #expect(throws: AutomationAPI.Failure.self) { try SessionTarget.find(invalid, in: rows) }
        }
    }

    @Test func literalValuesAndOneSnapshotForBothPanes() throws {
        let rows = [session("1234abcd", "build"), session("ffddeeff", "test")]
        var reads = 0
        func arguments(_ command: String, _ words: String...) throws -> [String] {
            try ResourceCLI.resolved(ResourceCLI.route(command, args: words), address: .local) { _ in
                reads += 1
                return rows
            }
        }
        #expect(try arguments("+window", "rename", "test") == ["rename", "test"])
        #expect(try arguments("+split", "--label", "test", "-e", "echo", "build") == ["--label", "test", "-e", "echo", "build"])
        #expect(try arguments("+session", "rename", "1234abcd", "test") == ["1234abcd", "test"])
        #expect(try arguments("+send", "ffddeeff", "build") == ["ffddeeff", "build"])
        let pane = UUID().uuidString
        #expect(try arguments("+focus", pane) == [pane])
        #expect(reads == 0)
        #expect(try arguments("+move", "@build", "--beside", "#2") == ["1234abcd", "--beside", "ffddeeff"])
        #expect(reads == 1)
        #expect(try arguments("+swap", "build", "test") == ["1234abcd", "ffddeeff"])
        #expect(reads == 2)
        #expect(try arguments("+window", "new", "--title", "test", "@build") == ["new", "--title", "test", "1234abcd"])
        #expect(try arguments("+wait", "--timeout", "2", "test") == ["--timeout", "2", "ffddeeff"])
        #expect(try arguments("+block", "send", "--enter", "@test", "#1") == ["--enter", "ffddeeff", "#1"])
    }

    @Test func aliasesShareThePolicy() throws {
        var config = Config()
        _ = config.set("remote-control", "false")
        for (command, args) in [("+window", ["close"]), ("+block", ["send"]), ("+session", ["kill"]),
                                ("+server", ["stop"]), ("+config", ["reload"]), ("+kill", []), ("+cp", [])] {
            let route = try ResourceCLI.route(command, args: args)
            #expect(RemoteControlPolicy.refusal(route.command, route.args, config: config) != nil)
        }
        for verbs in ResourceCLI.groups.values {
            for command in verbs.values { #expect(CLISpec.command(named: command) != nil) }
        }
        #expect(throws: AutomationAPI.Usage.self) { try ResourceCLI.route("+config", args: ["reload", "quit"]) }
    }

    @Test func runPlacementUsesCallerOrExplicitAnchor() throws {
        let args = ["--split=below", "--ratio", "30", "--focus=false", "--json", "--keep-open", "--", "pwd"]
        let below = try RunRequest(args, current: "mine")
        #expect(below.json && !below.focus && below.split == "mine")
        #expect(below.options == ["--down", "--ratio", "30", "--keep-open"])
        #expect(throws: AutomationAPI.Usage.self) { try RunRequest(args, current: nil) }
        let above = try RunRequest(["-b", "@task", "--split", "above", "--", "ls"], current: nil)
        #expect(above.split == "@task")
        #expect(above.options == ["--up"])
        for flags in [["--block", "@task"], ["--ratio", "50"], ["--keep-open"], ["--split=invalid"],
                      ["--split", "left", "--ratio", "99"], ["-b", "@a", "--split", "@b"]] {
            #expect(throws: AutomationAPI.Usage.self) { try RunRequest(flags + ["--", "true"], current: "mine") }
        }
    }

    @Test func aRunHasAnExplicitArgumentBoundary() throws {
        let args = ["--no-focus", "--wait", "--env", "VAR=two words", "--split", "@dev", "--", "echo", "--host", "name"]
        let request = try RunRequest(args)
        #expect(request.wait && !request.focus)
        #expect(request.split == "@dev")
        #expect(request.options == ["--env", "VAR=two words"])
        #expect(request.command == "exec 'echo' '--host' 'name'")
        #expect(CLI.hostOption(args, of: "+run") == .none)
        #expect(CLI.hostOption(["--host", ""], of: "+run") == .missing)
        #expect(CLI.hostOption(["--host", "one", "--host", "two"], of: "+run") == .missing)
        for invalid in [[], ["--"], ["--split"], ["--", ""], ["--", "-c"], ["--wait", "echo"]] {
            #expect(throws: AutomationAPI.Usage.self) { try RunRequest(invalid) }
        }
    }
}
