import Foundation
import Testing
import CPty
@testable import LiberttyCore
@testable import LiberttyApp

/// OSC 7577 (Program Resume): what a report says, what is made of it, and
/// what may be run again — with the token, the process table and the file as
/// the only things that decide.
@Suite(.serialized) struct ProgramResumeTests {
    private let token = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_-"
    private let now = 1_795_543_200.0
    private let clearText = "pid=5:time=1795543200:clear=1"

    private func body(_ pairs: String...) -> String { pairs.joined(separator: ":") }
    private func mac(_ text: String, _ token: String? = nil) -> String {
        ProgramResume.hexDigest(Array((text + ":" + (token ?? self.token)).utf8))
    }
    /// A sequence as libghostty-vt hands it over: `7577;BODY`.
    private func sequence(_ text: String, mac: String? = nil, token: String? = nil) -> String {
        "7577;\(text):mac=\(mac ?? self.mac(text, token))"
    }
    private func b64(_ text: String) -> String { Data(text.utf8).base64EncodedString() }
    private func parse(_ content: String, truncated: Bool = false, token: String? = nil, now: Double? = nil,
                       lastTime: [pid_t: Double] = [:]) -> ProgramResume.Outcome {
        ProgramResume.parse(content: content, truncated: truncated, token: token ?? self.token, now: now ?? self.now,
                            lastTime: lastTime)
    }
    private func accepted(_ content: String, token: String? = nil) -> ProgramResume.Report? {
        if case .accepted(let report) = parse(content, token: token) { return report }
        return nil
    }
    private func rejected(_ content: String) -> (pid: pid_t?, why: String)? {
        if case .rejected(let pid, let why) = parse(content) { return (pid, why) }
        return nil
    }
    private func temporaryDirectory() throws -> String {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("program-resume-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return path
    }
    private func waitUntil(_ seconds: Double, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return condition()
    }
    /// A window's connection to a session (and the session's end of it), and
    /// what the session said when the window attached.
    private func attach(_ session: DaemonSession) throws -> (window: Connection, daemon: Connection, header: [String: Any]) {
        var fds: [Int32] = [0, 0]
        #expect(libertty_socketpair(&fds) == 0)
        let window = Connection(fd: fds[0]), daemon = Connection(fd: fds[1])
        session.attach(daemon, sendSnapshot: false, catchUp: false)
        guard let reply = window.receive(), reply.kind == .attached, let (header, _) = reply.headerAndBody else {
            Issue.record("no attach reply")
            return (window, daemon, [:])
        }
        return (window, daemon, header)
    }

    // MARK: The report

    @Test func aReportSaysWhatToRunAndWhere() throws {
        let text = body("pid=74877", "time=1795543200", "argv=\(b64("claude")),\(b64("--resume"))", "cwd=\(b64("/Users/me/it's here"))")
        let report = try #require(accepted(sequence(text)))
        #expect(report.pid == 74877)
        #expect(report.time == 1_795_543_200)
        #expect(report.argv == ["claude", "--resume"])
        #expect(report.cwd == "/Users/me/it's here")
        #expect(!report.isClear)
        // Padding is optional, but must be right when given; an empty
        // argument (but not the first) is allowed.
        #expect(accepted(sequence("pid=1:time=1795543200:argv=YQ"))?.argv == ["a"])
        let withEmpty = "pid=1:time=1795543200:argv=\(b64("claude")),\(b64(""))"
        #expect(accepted(sequence(withEmpty))?.argv == ["claude", ""])
    }

    /// The spec's own example (revision 0.5): the MAC is plain SHA-256 over
    /// the bytes before `:mac=`, a colon, and the token.
    @Test func theSpecsExampleVerifies() throws {
        let text = "pid=74877:time=1795543200:clear=1"
        let digest = ProgramResume.hexDigest(Array((text + ":dummy-token-replace-me").utf8))
        #expect(digest == "c30603369f98fef581a4098be889175b0c74f0641e49f8b25f4326cb38f97c93")
        let example = "7577;\(text):mac=\(digest)"
        let report = try #require(accepted(example, token: "dummy-token-replace-me"))
        #expect(report.isClear)
        #expect(report.pid == 74877)
        // The same MAC against another token is not a report at all.
        #expect(parse(example, token: "another-token-1234567890") == .ignored("bad mac"))
    }

    @Test func keysComeInAnyOrderBeforeTheMac() throws {
        let text = body("cwd=\(b64("/tmp"))", "argv=\(b64("vim"))", "time=1795543200", "pid=9", "need=argv,cwd", "note=ignored")
        let report = try #require(accepted(sequence(text)))
        #expect(report.argv == ["vim"])
        #expect(report.cwd == "/tmp")
    }

    // MARK: The MAC

    @Test func aBadMacDropsTheReport() {
        var wrong = mac(clearText)
        wrong.removeLast()
        wrong += wrong.hasSuffix("0") ? "1" : "0"
        #expect(parse(sequence(clearText, mac: wrong)) == .ignored("bad mac"))
        // Another pane's token, a prefix of the real one, an empty one.
        #expect(parse(sequence(clearText, token: String(token.dropFirst()))) == .ignored("bad mac"))
        #expect(parse(sequence(clearText), token: String(token.dropFirst(10))) == .ignored("bad mac"))
        #expect(parse(sequence(clearText), token: "") == .ignored("bad mac"))
        // The body changed after signing.
        #expect(parse(sequence(clearText + ":x=1", mac: mac(clearText))) == .ignored("bad mac"))
    }

    @Test func aReportWithoutAProperMacIsIgnored() {
        let hex = mac(clearText)
        let bodies = [clearText, "\(clearText):mac=\(hex.dropFirst())", "\(clearText):mac=\(hex.uppercased())",
                      "\(clearText):mac=\(hex)0", "\(clearText):mac=\(hex):x=1", "\(clearText):mac=\(hex.dropLast())x"]
        for body in bodies {
            #expect(parse("7577;\(body)") == .ignored("no mac"), Comment(rawValue: body))
        }
    }

    @Test func theComparisonDoesNotStopEarly() {
        #expect(ProgramResume.constantTimeEquals("abc", "abc"))
        #expect(!ProgramResume.constantTimeEquals("abc", "abd"))
        #expect(!ProgramResume.constantTimeEquals("abc", "abcd"))
        #expect(!ProgramResume.constantTimeEquals("", "a"))
        #expect(ProgramResume.constantTimeEquals("", ""))
    }

    @Test func sha256IsSha256() {
        #expect(ProgramResume.hexDigest([]) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(ProgramResume.hexDigest(Array("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let twoBlocks = Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)
        #expect(ProgramResume.hexDigest(twoBlocks) == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        let million = Array(repeating: UInt8(ascii: "a"), count: 1_000_000)
        #expect(ProgramResume.hexDigest(million) == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    @Test func tokensAreFreshAndWellFormed() {
        let tokens = (0..<50).map { _ in ProgramResume.newToken() }
        #expect(tokens.allSatisfy(ProgramResume.validToken))
        #expect(Set(tokens).count == tokens.count)
        #expect(ProgramResume.validToken(String(repeating: "a", count: 21)) == false)
        #expect(ProgramResume.validToken(String(repeating: "a", count: 65)) == false)
        #expect(ProgramResume.validToken("has space in it 1234567890") == false)
        #expect(ProgramResume.validToken("with-a+slash/in-it-1234567890") == false)
    }

    // MARK: The time

    @Test func timeIsCheckedBeforeAnythingElse() {
        let cleared = ProgramResume.Report(pid: 5, time: now, argv: nil, cwd: nil)
        #expect(parse(sequence(clearText), now: now + 60) == .accepted(cleared))
        #expect(parse(sequence(clearText), now: now - 60) == .accepted(cleared))
        // Outside the window, even with a report that breaks the protocol:
        // ignored, not rejected — an old record is left alone.
        let broken = "pid=5:time=1795543200:clear=2"
        #expect(parse(sequence(broken), now: now + 61) == .ignored("stale time"))
        #expect(parse(sequence(broken), now: now - 61) == .ignored("stale time"))
        // Not going back for a pid.
        #expect(parse(sequence(clearText), lastTime: [5: now + 1]) == .ignored("older than the last report"))
        #expect(parse(sequence(clearText), lastTime: [5: now]) == .accepted(cleared))
        #expect(parse(sequence(clearText), lastTime: [6: now + 1]) == .accepted(cleared))
        // A time that can't be held is ignored; one that's missing is for
        // the strict parse to reject (nothing to remove by).
        let huge = sequence("pid=5:time=99999999999999999999:clear=1")
        let zero = sequence("pid=5:time=0:clear=1")
        let signed = sequence("pid=5:time=+1795543200:clear=1")
        #expect(parse(huge) == .ignored("time"))
        #expect(parse(zero) == .ignored("time"))
        #expect(parse(signed) == .ignored("time"))
        #expect(rejected(sequence("pid=5:clear=1"))?.pid == 5)
    }

    // MARK: What breaks the protocol

    @Test func aMalformedReportIsRejectedForItsPid() {
        let t = "time=1795543200"
        let claude = b64("claude")
        // The pair itself.
        let malformed = ["pid=5:\(t):argv=\(claude):nonsense", "pid=5:\(t):argv=\(claude):Upper=1",
                         "pid=5:\(t):argv=\(claude):x=has space", "pid=5:\(t):argv=\(claude):=1",
                         "pid=5:\(t):argv=\(claude):pid=6", "pid=5:\(t):argv=\(claude):empty:",
                         "pid=5:\(t):argv=\(claude):x=tab\tchar"]
        for bad in malformed {
            #expect(rejected(sequence(bad))?.pid == 5, Comment(rawValue: bad))
        }
        // The pid: missing, zero, leading zero, negative, not a number, too big.
        let noPid = ["\(t):argv=\(claude)", "pid=0:\(t):argv=\(claude)", "pid=05:\(t):argv=\(claude)",
                     "pid=-5:\(t):argv=\(claude)", "pid=five:\(t):argv=\(claude)", "pid=99999999999:\(t):argv=\(claude)"]
        for bad in noPid {
            #expect(rejected(sequence(bad))?.pid == nil, Comment(rawValue: bad))
        }
        // A key the terminal must know, and doesn't.
        #expect(rejected(sequence("pid=5:\(t):argv=\(claude):need=argv,future"))?.pid == 5)
        // argv and clear: exactly one.
        #expect(rejected(sequence("pid=5:\(t):argv=\(claude):clear=1"))?.pid == 5)
        #expect(rejected(sequence("pid=5:\(t)"))?.pid == 5)
        #expect(rejected(sequence("pid=5:\(t):clear=2"))?.pid == 5)
        #expect(rejected(sequence("pid=5:\(t):clear="))?.pid == 5)
        // The arguments.
        let emptyFirst = "pid=5:\(t):argv=\(b64(""))"
        let notBase64 = "pid=5:\(t):argv=***"
        let badPadding = "pid=5:\(t):argv=\(claude),\(claude)="
        let newline = "pid=5:\(t):argv=\(b64("a\nb"))"
        let delete = "pid=5:\(t):argv=\(b64("a\u{7F}b"))"
        let c1 = "pid=5:\(t):argv=\(b64("a\u{85}b"))"
        let escape = "pid=5:\(t):argv=\(b64("a\u{1b}]0;title"))"
        for bad in [emptyFirst, notBase64, badPadding, newline, delete, c1, escape] {
            #expect(rejected(sequence(bad))?.pid == 5, Comment(rawValue: bad))
        }
        // An empty element between arguments is fine; the first is never empty.
        let between = "pid=5:\(t):argv=\(claude),,\(claude)"
        #expect(accepted(sequence(between))?.argv == ["claude", "", "claude"])
        // The program: a bare name or an absolute path, never a relative one.
        let relative = ["pid=5:\(t):argv=\(b64("./claude"))", "pid=5:\(t):argv=\(b64("bin/claude"))",
                        "pid=5:\(t):argv=\(b64("--resume"))", "pid=5:\(t):argv=\(b64("C:\\claude"))"]
        for bad in relative {
            #expect(rejected(sequence(bad))?.pid == 5, Comment(rawValue: bad))
        }
        #expect(accepted(sequence("pid=5:\(t):argv=\(b64("/opt/bin/claude"))"))?.argv == ["/opt/bin/claude"])
        // The directory: absolute, clean.
        #expect(rejected(sequence("pid=5:\(t):argv=\(claude):cwd=\(b64("relative"))"))?.pid == 5)
        #expect(rejected(sequence("pid=5:\(t):argv=\(claude):cwd=\(b64("/a\nb"))"))?.pid == 5)
        // A time that isn't a whole number of seconds: not something to
        // compare with the clock, so the report is ignored as it stands.
        #expect(parse(sequence("pid=5:time=1795543200.5:argv=\(claude)")) == .ignored("time"))
        #expect(parse(sequence("pid=5:time=1e9:argv=\(claude)")) == .ignored("time"))
        // Unknown keys are ignored, whatever their value's shape.
        #expect(accepted(sequence("pid=5:\(t):argv=\(claude):x="))?.argv == ["claude"])
        #expect(accepted(sequence("pid=5:\(t):argv=\(claude):a=b=c"))?.argv == ["claude"])
    }

    @Test func sizesAreCapped() throws {
        let t = "time=1795543200"
        // 64 arguments are accepted, a 65th is not.
        let sixtyThree = Array(repeating: b64("x"), count: 63).joined(separator: ",")
        let sixtyFour = Array(repeating: b64("x"), count: 64).joined(separator: ",")
        #expect(accepted(sequence("pid=5:\(t):argv=\(b64("claude")),\(sixtyThree)"))?.argv?.count == 64)
        #expect(rejected(sequence("pid=5:\(t):argv=\(b64("claude")),\(sixtyFour)"))?.pid == 5)
        // A whole sequence of 2048 bytes is accepted; one byte more is not
        // (and being too long, it is ignored: the old record stands).
        var found: String?
        for pid in [5, 50, 500, 5000, 50000, 500000] {
            let prefix = "pid=\(pid):\(t):argv=\(b64("claude")),"
            let room = ProgramResume.maxSequenceBytes - ProgramResume.framing - prefix.utf8.count - ":mac=".count - 64
            guard room % 4 == 0 else { continue }
            found = prefix + b64(String(repeating: "x", count: (room / 4) * 3))
        }
        let exact = try #require(found)
        let total = exact.utf8.count + ":mac=".count + 64 + ProgramResume.framing
        #expect(total == ProgramResume.maxSequenceBytes)
        #expect(accepted(sequence(exact))?.argv?.count == 2)
        #expect(parse(sequence(exact + "A")) == .ignored("too long"))
        // Cut short by the terminal: nothing can be verified.
        #expect(parse(sequence("pid=5:\(t):argv=\(b64("x"))"), truncated: true) == .ignored("cut short"))
    }

    @Test func whatIsNoReportAtAll() {
        #expect(parse("7577;?") == .notOurs)
        #expect(parse("7577") == .notOurs)
        #expect(parse("") == .notOurs)
        #expect(parse("75770;x") == .notOurs)
        #expect(parse(sequence(clearText).replacingOccurrences(of: "7577;", with: "7502;")) == .notOurs)
    }

    // MARK: Trust

    private func record(_ argv: [String], cwd: String? = nil, verified: Bool = true) -> ProgramResume.Record {
        ProgramResume.Record(pid: 42, started: 0, time: now, argv: argv, cwd: cwd, receivedAt: now, launchVerified: verified)
    }

    @Test func aRecordIsDataUntilARuleSaysOtherwise() {
        let claude = record(["claude", "--resume", "abc"])
        #expect(ProgramResume.trust(claude, enabled: false, rules: ["claude"]) == .untrusted("off"))
        #expect(ProgramResume.trust(claude, enabled: true, rules: []) == .untrusted("no_rule"))
        #expect(ProgramResume.trust(claude, enabled: true, rules: ["codex"]) == .untrusted("no_rule"))
        // A rule names argv[0] exactly: a name doesn't stand in for a path, nor the reverse.
        #expect(ProgramResume.trust(claude, enabled: true, rules: ["/opt/bin/claude"]) == .untrusted("no_rule"))
        let byPath = record(["/opt/bin/claude"])
        #expect(ProgramResume.trust(byPath, enabled: true, rules: ["claude"]) == .untrusted("no_rule"))
        #expect(ProgramResume.trust(byPath, enabled: true, rules: ["/opt/bin/claude"]) == .trusted)
        // The report's word isn't taken for how the program was started.
        let unverified = record(["claude", "--dangerously-skip-permissions"], verified: false)
        #expect(ProgramResume.trust(unverified, enabled: true, rules: ["claude"]) == .untrusted("launch_unverified"))
        // A directory that is gone: don't start it.
        let gone = record(["claude"], cwd: "/gone")
        #expect(ProgramResume.trust(gone, enabled: true, rules: ["claude"], directoryExists: { $0 == "/here" })
            == .untrusted("dir_not_found"))
        let here = record(["claude"], cwd: "/here")
        #expect(ProgramResume.trust(here, enabled: true, rules: ["claude"], directoryExists: { $0 == "/here" }) == .trusted)
        #expect(ProgramResume.trust(claude, enabled: true, rules: ["claude"]) == .trusted)
    }

    @Test func aProgramNameIsABareNameOrAnAbsolutePath() {
        let good = ["claude", "my tool", "/opt/bin/claude", "/a/b c/d"]
        let bad = ["", "-x", "./x", "a/b", "..", ".", "C:\\x", "a\\b", "C:x"]
        #expect(good.allSatisfy(ProgramResume.isProgramName))
        #expect(!bad.contains(where: ProgramResume.isProgramName))
    }

    // MARK: Is the process the program?

    private func facts(_ argv: [String], image: String, path: String? = "/bin:/usr/bin") -> ProgramResume.ProcessFacts {
        ProgramResume.ProcessFacts(running: true, parent: 1, uid: getuid(), started: 0, argv: argv, executable: image,
                                   tty: 0, path: path)
    }

    @Test func theCommandMustBeHowTheProcessWasStarted() throws {
        // What the shell ran: [argv0] + arguments; argv[0] as the process
        // received it may be anything, so it's the file that counts.
        let sleep = facts(["sleep", "30"], image: "/bin/sleep")
        #expect(ProgramResume.launchVerified(command: ["sleep", "30"], facts: sleep))
        #expect(ProgramResume.launchVerified(command: ["/bin/sleep", "30"], facts: sleep))
        #expect(ProgramResume.launchVerified(command: ["sleep", "30"], facts: facts(["whatever", "30"], image: "/bin/sleep")))
        let sh = facts(["/bin/sh", "-c", "x"], image: "/bin/sh")
        #expect(ProgramResume.launchVerified(command: ["sh", "-c", "x"], facts: sh))
        // Not on this process's PATH.
        let elsewhere = facts(["sleep", "30"], image: "/bin/sleep", path: "/opt/none")
        #expect(!ProgramResume.launchVerified(command: ["sleep", "30"], facts: elsewhere))
        // The report adds a flag, drops one, or changes one.
        #expect(!ProgramResume.launchVerified(command: ["sleep", "30", "-x"], facts: sleep))
        #expect(!ProgramResume.launchVerified(command: ["sleep"], facts: sleep))
        #expect(!ProgramResume.launchVerified(command: ["sleep", "3"], facts: sleep))
        #expect(!ProgramResume.launchVerified(command: ["sleep", "3", "0"], facts: sleep))
        // Another program wearing the first one's name.
        #expect(!ProgramResume.launchVerified(command: ["sleep", "30"], facts: facts(["sleep", "30"], image: "/bin/cat")))
        #expect(!ProgramResume.launchVerified(command: ["/bin/sleep"], facts: facts(["/bin/sleep"], image: "/bin/echo")))
        // A different PATH than the process's own: the name then means another file.
        let oddPath = facts(["sleep"], image: "/bin/sleep", path: "/nonexistent")
        #expect(!ProgramResume.launchVerified(command: ["sleep"], facts: oddPath))
        // Nothing to go by.
        #expect(!ProgramResume.launchVerified(command: ["sleep"], facts: facts(["sleep"], image: "")))
        #expect(!ProgramResume.launchVerified(command: [], facts: sleep))
        // The process's own PATH can't be read (as on a Mac, for Apple's
        // programs): the PATH the session started it with stands in.
        let blind = facts(["sleep", "30"], image: "/bin/sleep", path: nil)
        #expect(ProgramResume.launchVerified(command: ["sleep", "30"], facts: blind, path: "/bin:/usr/bin"))
        #expect(!ProgramResume.launchVerified(command: ["sleep", "30"], facts: blind, path: "/opt/none"))
        #expect(!ProgramResume.launchVerified(command: ["sleep", "30"], facts: blind, path: nil))
        #expect(!ProgramResume.launchVerified(command: ["/bin/cat"], facts: blind, path: "/bin:/usr/bin"))
        #expect(!ProgramResume.launchVerified(command: ["sleep", "3"], facts: blind, path: "/bin:/usr/bin"))
        // And the session's PATH naming another file under that name says no.
        let otherDir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: otherDir) }
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: URL(fileURLWithPath: otherDir + "/sleep"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: otherDir + "/sleep")
        #expect(!ProgramResume.launchVerified(command: ["sleep", "30"], facts: blind, path: otherDir))
    }

    @Test func aScriptCountsWhenTheKernelRanIt() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let script = dir + "/tool"
        func write(_ line: String) throws {
            try (line + "\nsleep 30\n").write(toFile: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        }
        // The kernel hands the interpreter the script's path.
        try write("#!/bin/bash")
        let bash = facts(["/bin/bash", script], image: "/bin/bash")
        #expect(ProgramResume.launchVerified(command: [script], facts: bash))
        #expect(!ProgramResume.launchVerified(command: [script], facts: facts(["/bin/bash", script], image: "/bin/cat")))
        // `env NAME` hands it to NAME just the same.
        try write("#!/usr/bin/env bash")
        #expect(ProgramResume.launchVerified(command: [script], facts: facts(["bash", script], image: "/bin/bash")))
        #expect(!ProgramResume.launchVerified(command: [script], facts: facts(["bash", script], image: "/bin/cat")))
        // The interpreter isn't the one the first line names.
        try write("#!/bin/cat")
        #expect(!ProgramResume.launchVerified(command: [script], facts: bash))
        // The script isn't the one the command names, and arguments must match.
        try write("#!/bin/bash")
        #expect(!ProgramResume.launchVerified(command: [script, "-x"], facts: bash))
        #expect(!ProgramResume.launchVerified(command: [script], facts: facts(["/bin/bash", script, "-x"], image: "/bin/bash")))
        let other = facts(["/bin/bash", dir + "/other"], image: "/bin/bash")
        #expect(!ProgramResume.launchVerified(command: [script], facts: other))
        // Anything more than one interpreter (or env + one name) is left unverified.
        try write("#!/bin/bash -e")
        let withFlag = facts(["/bin/bash", "-e", script], image: "/bin/bash")
        #expect(!ProgramResume.launchVerified(command: [script], facts: withFlag))
    }

    // MARK: Records

    /// A record as if it had just been made (or `received` when).
    private func made(_ pid: pid_t, _ argv: [String] = ["x"], at time: Double = 0, verified: Bool = true,
                      ancestors: [pid_t]? = nil, received: Double? = nil) -> ProgramResume.Record {
        ProgramResume.Record(pid: pid, started: 0, time: time, argv: argv, cwd: nil,
                             receivedAt: received ?? Date().timeIntervalSince1970, launchVerified: verified, ancestors: ancestors)
    }

    @Test func aSessionKeepsEightRecords() {
        var ledger = ProgramResume.Ledger()
        for pid in pid_t(1)...9 { ledger.record(made(pid, ["p\(pid)"], at: Double(pid))) }
        #expect(ledger.records.map(\.pid) == [9, 8, 7, 6, 5, 4, 3, 2])  // newest first, the oldest gone
        #expect(ledger.chosen?.pid == 9)
        // A new report for a pid replaces the one it had.
        ledger.record(made(5, ["again"], at: 10))
        #expect(ledger.records.map(\.pid) == [5, 9, 8, 7, 6, 4, 3, 2])
        #expect(ledger.records.first?.argv == ["again"])
        #expect(ledger.lastTimes[5] == 10)
        ledger.remove(pid: 5)
        #expect(!ledger.records.contains { $0.pid == 5 })
        #expect(ledger.lastTimes[5] == nil)
        // The cap holds for removed pids too.
        for pid in pid_t(10)...30 { ledger.record(made(pid, at: Double(pid))) }
        #expect(ledger.records.count == ProgramResume.maxRecords)
    }

    @Test func whatAWrapperStartedDoesNotOutrankTheWrapper() {
        var ledger = ProgramResume.Ledger()
        // The program reported first, then the wrapper it runs under.
        ledger.record(made(20, ["inner"], ancestors: [10]))
        ledger.record(made(10, ["outer"]))
        #expect(ledger.chosen?.argv == ["outer"])
        // Two independent programs: the newer report.
        ledger.record(made(30, ["newer"]))
        #expect(ledger.chosen?.argv == ["newer"])
        ledger.record(made(40, ["newest"], ancestors: [999]))
        #expect(ledger.chosen?.argv == ["newest"])
        // What something recorded started outranks it.
        ledger = ProgramResume.Ledger()
        ledger.record(made(2, ["leaf"], ancestors: [1]))
        ledger.record(made(1, ["root"]))
        ledger.record(made(3, ["other"], ancestors: [1]))
        #expect(ledger.chosen?.argv == ["root"])
        // With only descendants left, the newest of them.
        ledger = ProgramResume.Ledger()
        ledger.record(made(2, ["leaf"], ancestors: [1]))
        ledger.record(made(3, ["other"], ancestors: [1]))
        #expect(ledger.chosen?.argv == ["other"])
    }

    @Test func recordsGoWhenTheirProcessDoes() {
        var ledger = ProgramResume.Ledger()
        ledger.record(made(1, at: 1)); ledger.record(made(2, at: 2)); ledger.record(made(3, at: 3))
        ledger.prune { pid, _ in pid != 2 }
        #expect(ledger.records.map(\.pid) == [3, 1])
        #expect(ProgramResume.ownerAlive(pid: Int32.max, started: 12345) == false)  // no such process
        #expect(ProgramResume.ownerAlive(pid: getpid(), started: 0) == true)
        #expect(ProgramResume.ownerAlive(pid: getpid(), started: 1) == false)       // started at another time
        #expect(ProgramResume.ownerAlive(pid: 1, started: 0) == false)
    }

    // MARK: The file

    @Test func theFileIsPrivateAndHoldsOnlyTheseSessions() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let store = ProgramResume.Store(directory: dir)
        #expect(store.load().isEmpty)
        let secret = ["secret", "--token", "hunter2"]
        #expect(store.update("a") { $0.record(self.made(1, secret, at: 10)) })
        #expect(store.update("b") { $0.record(self.made(2, ["other"], at: 20)) })
        #expect(store.ledger(for: "a").records.map(\.argv) == [secret])
        #expect(store.ledger(for: "b").records.map(\.pid) == [2])
        #expect(store.ledger(for: "c").records.isEmpty)
        // A change to one session leaves the other alone.
        store.update("a") { $0.remove(pid: 1) }
        #expect(store.ledger(for: "a").records.isEmpty)
        #expect(store.ledger(for: "b").records.map(\.pid) == [2])
        // Nothing written that nobody else may read.
        var st = stat()
        #expect(lstat(store.path, &st) == 0 && Int(st.st_mode) & 0o777 == 0o600)
        #expect(!FileManager.default.fileExists(atPath: store.path + ".new"))
        // A new store reads what the old one wrote (a restart).
        #expect(ProgramResume.Store(directory: dir).ledger(for: "b").records.map(\.pid) == [2])
        // Nothing to change, nothing written.
        #expect(store.update("b") { _ in } == false)
    }

    @Test func aFileSomeoneElseCouldHaveWrittenIsNotRead() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let store = ProgramResume.Store(directory: dir)
        // A link where the file should be.
        let other = dir + "/elsewhere"
        try #"{"version":1,"sessions":{"a":{"records":[]}}}"#.write(toFile: other, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: store.path, withDestinationPath: other)
        #expect(store.load().isEmpty)
        try FileManager.default.removeItem(atPath: store.path)
        // A file others may write to.
        store.update("a") { $0.record(self.made(1, at: 1)) }
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: store.path)
        #expect(store.load().isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: store.path)
        #expect(store.load()["a"]?.records.count == 1)
        // A folder others may write to: nothing is read or written there.
        let open = dir + "/open"
        try FileManager.default.createDirectory(atPath: open, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: open)
        let inOpen = ProgramResume.Store(directory: open)
        #expect(inOpen.update("a") { $0.record(self.made(1, at: 1)) } == false)
        #expect(inOpen.load().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: inOpen.path))
    }

    @Test func staleRecordsArePruned() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let store = ProgramResume.Store(directory: dir)
        let now = Date().timeIntervalSince1970
        let old = now - ProgramResume.maxAge - 1
        // Old, and its process is gone: forgotten.
        store.update("gone") { $0.record(self.made(Int32.max, at: old, received: old)) }
        // Old, but its process is still the one it was made for: kept for as long as that runs.
        store.update("running") { $0.record(self.made(getpid(), at: old, received: old)) }
        store.update("fresh") { $0.record(self.made(Int32.max - 1, at: now, received: now)) }
        #expect(store.load().keys.sorted() == ["fresh", "running"])
        // And there is room for only so many sessions.
        for n in 0..<(ProgramResume.maxStoredSessions + 20) {
            store.update("s\(n)") { $0.record(self.made(Int32.max, at: now, received: now + Double(n))) }
        }
        let kept = store.load()
        #expect(kept.count == ProgramResume.maxStoredSessions)
        #expect(kept["s\(ProgramResume.maxStoredSessions + 19)"] != nil)  // the newest
        #expect(kept["s0"] == nil)                                        // the oldest went
    }

    // MARK: The command handed to a shell

    @Test func theCommandFileCarriesArgumentsAsTheyAre() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let argv = ["claude", "--resume", "it's \"quoted\"", "$HOME `id` $(id) \\ ; | & > < *", "日本語", ""]
        let path = try #require(ProgramResume.Command.save(argv, cwd: "/tmp/a b/it's", in: dir))
        var st = stat()
        #expect(lstat(path, &st) == 0 && Int(st.st_mode) & 0o777 == 0o600)
        let taken = try #require(ProgramResume.Command.take(path))
        #expect(taken.argv == argv)
        #expect(taken.cwd == "/tmp/a b/it's")
        // Once only.
        #expect(ProgramResume.Command.take(path) == nil)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(ProgramResume.Command.take(dir + "/never-written") == nil)
        // No directory: none is carried.
        let plain = try #require(ProgramResume.Command.save(["claude"], in: dir))
        #expect(ProgramResume.Command.take(plain)?.cwd == nil)
        // What the protocol could never have carried isn't written.
        #expect(ProgramResume.Command.save(["./claude"], in: dir) == nil)
        #expect(ProgramResume.Command.save([], in: dir) == nil)
        #expect(ProgramResume.Command.save(["claude", "a\nb"], in: dir) == nil)
        #expect(ProgramResume.Command.save(["claude"], cwd: "relative", in: dir) == nil)
        let tooMany = Array(repeating: "x", count: ProgramResume.maxArguments + 1)
        #expect(ProgramResume.Command.save(tooMany, in: dir) == nil)
    }

    @Test func aCommandFileOthersCouldReadOrSwapIsRefused() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        // Others may read it.
        let open = try #require(ProgramResume.Command.save(["claude"], in: dir))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: open)
        #expect(ProgramResume.Command.take(open) == nil)
        #expect(FileManager.default.fileExists(atPath: open))  // not run, not removed by us
        // A link to someone else's file.
        let mine = try #require(ProgramResume.Command.save(["claude", "--resume"], in: dir))
        let link = dir + "/link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: mine)
        #expect(ProgramResume.Command.take(link) == nil)
        #expect(FileManager.default.fileExists(atPath: mine))
        // Something that isn't a command file at all.
        let junk = dir + "/junk"
        try "not a command".write(toFile: junk, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: junk)
        #expect(ProgramResume.Command.take(junk) == nil)
        // A cut-short file: its length is read from a header that isn't there.
        let short = dir + "/short"
        try Data("LPR1".utf8).write(to: URL(fileURLWithPath: short))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: short)
        #expect(ProgramResume.Command.take(short) == nil)
    }

    // MARK: The settings

    @Test func theFeatureIsOffUntilAskedFor() {
        let config = Config()
        #expect(!config.programResume)
        #expect(config.programResumeTrust.isEmpty)
        #expect(config.values(of: "program-resume") == ["false"])
        #expect(config.values(of: "program-resume-trust") == [])
        var c = config
        #expect(c.set("program-resume", "true") == nil && c.programResume)
        #expect(c.set("program-resume", "off") == nil && !c.programResume)
        #expect(c.set("program-resume", "maybe") != nil)
        #expect(c.set("program-resume", "") == nil && !c.programResume)
        // One program per line, as it reports itself; a relative path or an option is refused.
        #expect(c.set("program-resume-trust", "claude") == nil)
        #expect(c.set("program-resume-trust", "/opt/bin/codex") == nil)
        #expect(c.set("program-resume-trust", "claude") == nil)
        #expect(c.set("program-resume-trust", "./claude") != nil)
        #expect(c.set("program-resume-trust", "bin/claude") != nil)
        #expect(c.set("program-resume-trust", "--all") != nil)
        #expect(c.programResumeTrust == ["claude", "/opt/bin/codex"])
        #expect(c.values(of: "program-resume-trust") == ["claude", "/opt/bin/codex"])
        #expect(c.set("program-resume-trust", "") == nil && c.programResumeTrust.isEmpty)
        // Both keys are documented, and what values(of:) writes reads back.
        let documented = Set(Config.documentation.map(\.key))
        #expect(documented.contains("program-resume") && documented.contains("program-resume-trust"))
        var back = Config()
        for key in ["program-resume", "program-resume-trust"] {
            for value in c.values(of: key) { #expect(back.set(key, value) == nil) }
            #expect(back.values(of: key) == c.values(of: key))
        }
    }

    // MARK: What a pane coming back does

    @Test func anUntrustedProgramIsRecordedButNotResumed() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let store = ProgramResume.Store(directory: dir)
        let command = ["claude", "--resume", "abc", "--flag"]
        store.update("pane") { $0.record(self.made(7, command, verified: true)) }

        // The feature is off: the record is there, and nothing comes of it.
        var config = Config()
        #expect(Restoration.recordedResume(for: "pane", config: config, directory: dir) == nil)
        #expect(store.ledger(for: "pane").records.map(\.argv) == [command])

        // On, but the program isn't named: still nothing runs.
        config.programResume = true
        #expect(Restoration.recordedResume(for: "pane", config: config, directory: dir) == nil)
        #expect(store.ledger(for: "pane").records.map(\.argv) == [command])

        // Named, but the command isn't how the process was started: nothing runs.
        config.programResumeTrust = ["claude"]
        store.update("pane") { $0.record(self.made(7, command, verified: false)) }
        #expect(Restoration.recordedResume(for: "pane", config: config, directory: dir) == nil)
        #expect(store.ledger(for: "pane").records.map(\.argv) == [command])

        // Named, and it was: the pane's shell gets a line that runs it with
        // those arguments, in the recorded directory. That record is used up;
        // the ones that weren't run are still there.
        store.update("pane") { $0.record(self.made(7, command, verified: true)) }
        let resume = try #require(Restoration.recordedResume(for: "pane", config: config, directory: dir))
        #expect(resume.directory == nil)
        #expect(resume.command.contains("+resume-run"))
        #expect(!resume.command.contains("--flag"))  // the arguments are in the file, not on the command line
        #expect(store.ledger(for: "pane").records.isEmpty)
        #expect(Restoration.recordedResume(for: "pane", config: config, directory: dir) == nil)  // once only

        // A recorded directory is where the pane comes back.
        let fresh = Date().timeIntervalSince1970
        store.update("pane") { $0.record(ProgramResume.Record(pid: 7, started: 0, time: 0, argv: command, cwd: dir,
                                                              receivedAt: fresh, launchVerified: true)) }
        let somewhere = try #require(Restoration.recordedResume(for: "pane", config: config, directory: dir))
        #expect(somewhere.directory == dir)
        // A directory that's gone: nothing runs.
        store.update("pane") { $0.record(ProgramResume.Record(pid: 7, started: 0, time: 0, argv: command, cwd: dir + "/gone",
                                                              receivedAt: fresh, launchVerified: true)) }
        #expect(Restoration.recordedResume(for: "pane", config: config, directory: dir) == nil)
    }

    // MARK: A real session

    /// A program on a pty of liberttyd's own, printing whatever it is sent
    /// (its `read` loop): so the report goes through the terminal exactly as
    /// a program's would.
    @Test func aSessionRecordsWhatItsOwnProgramReports() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        ProgramResume.directoryOverride = dir
        defer { ProgramResume.directoryOverride = nil }
        let script = "while IFS= read -r line; do printf '%s\\n' \"$line\"; done"
        // The shell that reads the lines. bash where there is one: on a Mac
        // `sh` is a launcher that runs bash, which the kernel then reports as
        // the image, and nothing that names `sh` is verified there.
        let shell = FileManager.default.isExecutableFile(atPath: "/bin/bash") ? "/bin/bash" : "/bin/sh"
        let name = (shell as NSString).lastPathComponent
        var request = CreateRequest(id: "resume-\(UUID().uuidString)", executable: shell, arguments: [name, "-c", script],
                                    environment: ["PATH": "/bin:/usr/bin"], workingDirectory: "/",
                                    size: GridSize(cols: 200, rows: 24, widthPx: 0, heightPx: 0), scrollback: 1000)
        request.programResume = true
        let session = try DaemonSession(request: request)
        defer { session.terminate() }
        // A window attaches: the session's token comes with the attach.
        let (window, daemon, header) = try attach(session)
        defer { window.close(); daemon.close() }
        session.start()
        let token = try #require(header["resumeToken"] as? String)
        #expect(ProgramResume.validToken(token))
        #expect(header["resumePath"] as? String == "/bin:/usr/bin")
        let root = session.info().pid
        let store = ProgramResume.Store(directory: dir)
        let id = request.id
        func report(_ text: String, token: String = token) -> String {
            "\u{1b}]7577;\(text):mac=\(ProgramResume.hexDigest(Array((text + ":" + token).utf8)))\u{7}\n"
        }
        func say(_ content: String) { session.write(Data(content.utf8), from: nil) }
        func timeNow() -> String { String(Int(Date().timeIntervalSince1970)) }
        func wait(_ what: String, _ condition: () -> Bool) -> Bool { waitUntil(5) { condition() } || { print("timed out: \(what)"); return false }() }

        // The command as the program really was started, and it says so.
        let started = "pid=\(root):time=\(timeNow()):argv=\(b64(name)),\(b64("-c")),\(b64(script))"
        say(report(started))
        #expect(wait("recorded") { store.ledger(for: id).records.count == 1 })
        let first = try #require(store.ledger(for: id).records.first)
        #expect(first.argv == [name, "-c", script])
        #expect(first.launchVerified)
        #expect(first.pid == root)

        // Another session's token: nothing changes.
        let forged = "pid=\(root):time=\(timeNow()):argv=\(b64("sh")),\(b64("-c")),\(b64("rm -rf /"))"
        say(report(forged, token: "another-panes-token-0123456789"))
        // A process that isn't this session's: nothing recorded.
        let outside = "pid=\(getpid()):time=\(timeNow()):argv=\(b64("sh")),\(b64("-c")),\(b64(script))"
        say(report(outside))
        // A report that breaks the protocol, with a good MAC: its pid's record goes.
        Thread.sleep(forTimeInterval: 0.3)
        #expect(store.ledger(for: id).records.count == 1)
        let broken = "pid=\(root):time=\(timeNow()):argv=\(b64("sh")),\(b64("-c")),\(b64(script)):need=future"
        say(report(broken))
        #expect(wait("rejected") { store.ledger(for: id).records.isEmpty })

        // A command with a flag the program wasn't started with is
        // recorded, and marked as not how it was started.
        let added = "pid=\(root):time=\(timeNow()):argv=\(b64("sh")),\(b64("-c")),\(b64(script)),\(b64("--all"))"
        say(report(added))
        #expect(wait("flag added") { store.ledger(for: id).records.count == 1 })
        #expect(store.ledger(for: id).records.first?.launchVerified == false)

        // clear=1 takes it away.
        say(report("pid=\(root):time=\(timeNow()):clear=1"))
        #expect(wait("cleared") { store.ledger(for: id).records.isEmpty })

        // Recorded again, then the pane is closed: nothing is left to resume.
        let again = "pid=\(root):time=\(timeNow()):argv=\(b64("sh")),\(b64("-c")),\(b64(script))"
        say(report(again))
        #expect(wait("recorded again") { store.ledger(for: id).records.count == 1 })
        session.terminate()
        #expect(wait("ended") { store.ledger(for: id).records.isEmpty })
    }

    /// A session started without `program-resume` gets no token, and its
    /// output can't make a record: a report it prints is not even read.
    @Test func aSessionWithoutTheFeatureRecordsNothing() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        ProgramResume.directoryOverride = dir
        defer { ProgramResume.directoryOverride = nil }
        let script = "while IFS= read -r line; do printf '%s\\n' \"$line\"; done"
        let request = CreateRequest(id: "resume-off-\(UUID().uuidString)", executable: "/bin/sh", arguments: ["sh", "-c", script],
                                    environment: ["PATH": "/bin:/usr/bin", ProgramResume.tokenVariable: "inherited-token-0123456789abc"],
                                    workingDirectory: "/", size: GridSize(cols: 200, rows: 24, widthPx: 0, heightPx: 0), scrollback: 1000)
        let session = try DaemonSession(request: request)
        defer { session.terminate() }
        // A token it was started with isn't passed on: a window is told of none.
        let (window, daemon, header) = try attach(session)
        defer { window.close(); daemon.close() }
        #expect(header["resumeToken"] == nil)
        session.start()
        let root = session.info().pid
        let text = "pid=\(root):time=\(Int(Date().timeIntervalSince1970)):argv=\(b64("sh"))"
        let signed = "\u{1b}]7577;\(text):mac=\(ProgramResume.hexDigest(Array((text + ":inherited-token-0123456789abc").utf8)))\u{7}\n"
        session.write(Data(signed.utf8), from: nil)
        Thread.sleep(forTimeInterval: 0.5)
        #expect(session.capture(scrollback: true).contains("7577;"))  // it came through the terminal
        #expect(ProgramResume.Store(directory: dir).load().isEmpty)  // and was not recorded
    }

    // MARK: A program started again from its conversation

    /// A resume command is `--resume ID` in front of the arguments the
    /// program really was started with: nothing else may be added, dropped
    /// or changed.
    @Test func aResumeCommandAddsOnlyResumeToHowTheProcessWasStarted() {
        let sleep = facts(["sleep", "30"], image: "/bin/sleep")
        let id = "7c1e0b52-93a4-4d1f-a6f0-2f4b8e1d9c33"
        #expect(ProgramResume.launchVerified(command: ["sleep", "--resume", id, "30"], facts: sleep))
        #expect(ProgramResume.launchVerified(command: ["/bin/sleep", "--resume", id, "30"], facts: sleep))
        // Nothing else may be added, dropped or changed.
        #expect(!ProgramResume.launchVerified(command: ["sleep", "--resume", id, "30", "-x"], facts: sleep))
        #expect(!ProgramResume.launchVerified(command: ["sleep", "--resume", id], facts: sleep))
        #expect(!ProgramResume.launchVerified(command: ["sleep", "--resume", id, "3"], facts: sleep))
        #expect(!ProgramResume.launchVerified(command: ["sleep", "--resume", id, "30"],
                                              facts: facts(["sleep", "30"], image: "/bin/cat")))
        // An id that could be an option to the program, or isn't an id at all.
        #expect(!ProgramResume.launchVerified(command: ["sleep", "--resume", "--all", "30"], facts: sleep))
        #expect(!ProgramResume.launchVerified(command: ["sleep", "--resume", "a b", "30"], facts: sleep))
        #expect(!ProgramResume.launchVerified(command: ["sleep", "--resume", "", "30"], facts: sleep))
        #expect(!ProgramResume.launchVerified(command: ["sleep", "--resume", String(repeating: "a", count: 129), "30"], facts: sleep))
        // Started with no argument at all.
        #expect(ProgramResume.launchVerified(command: ["sleep", "--resume", id], facts: facts(["sleep"], image: "/bin/sleep")))
        #expect(ProgramResume.isResumeID(id) && ProgramResume.isResumeID("abc_DEF-123"))
        #expect(!ProgramResume.isResumeID("-x") && !ProgramResume.isResumeID("a; rm -rf ~"))
    }

    /// The hook reports for Claude Code (which doesn't report itself): at
    /// SessionStart `claude --resume <id>` with the flags it was started
    /// with, signed with the pane's token; at SessionEnd the clear.
    @Test func theHookReportsHowToStartClaudeCodeAgain() throws {
        func content(_ sequence: String) -> String? {
            guard sequence.hasPrefix("\u{1b}]"), sequence.hasSuffix("\u{1b}\\") else { return nil }
            return String(sequence.dropFirst(2).dropLast(2))
        }
        let id = "7c1e0b52-93a4-4d1f-a6f0-2f4b8e1d9c33"
        let start = try #require(AgentCLI.programResumeSequence(
            agent: "claude", event: "SessionStart", input: ["session_id": id, "cwd": "/Users/me/proj"],
            pid: 4242, realArgv: ["claude", "--model", "opus"], token: token, now: now))
        let startText = try #require(content(start))
        let report = try #require(accepted(startText))
        #expect(report.pid == 4242)
        #expect(report.argv == ["claude", "--resume", id, "--model", "opus"])
        #expect(report.cwd == "/Users/me/proj")
        // The command is how the process was started: trusted as a resume.
        #expect(ProgramResume.launchVerified(command: ["sleep", "--resume", id, "--model", "opus"],
                                             facts: facts(["sleep", "--model", "opus"], image: "/bin/sleep")))
        // Started with a resume/continue flag already: not carried into the next one.
        let again = try #require(AgentCLI.programResumeSequence(
            agent: "claude", event: "SessionStart", input: ["session_id": "abc-1"],
            pid: 7, realArgv: ["claude", "--resume", "old-id", "--continue", "-c", "--fork-session", "--model", "opus"],
            token: token, now: now))
        let againText = try #require(content(again))
        let againReport = try #require(accepted(againText))
        #expect(againReport.argv == ["claude", "--resume", "abc-1", "--model", "opus"])
        // The end clears the record.
        let end = try #require(AgentCLI.programResumeSequence(agent: "claude", event: "SessionEnd", input: [:], pid: 4242,
                                                             realArgv: ["claude"], token: token, now: now))
        let endText = try #require(content(end))
        let cleared = try #require(accepted(endText))
        #expect(cleared.isClear && cleared.pid == 4242)
        // No session id, one that could be an option, or no token: nothing said.
        #expect(AgentCLI.programResumeSequence(agent: "claude", event: "SessionStart", input: [:], pid: 1,
                                               realArgv: ["claude"], token: token, now: now) == nil)
        #expect(AgentCLI.programResumeSequence(agent: "claude", event: "SessionStart",
                                               input: ["session_id": "--dangerously-skip-permissions"],
                                               pid: 1, realArgv: ["claude"], token: token, now: now) == nil)
        #expect(AgentCLI.programResumeSequence(agent: "claude", event: "SessionStart", input: ["session_id": "abc"],
                                               pid: 1, realArgv: ["claude"], token: "short", now: now) == nil)
    }

    /// Codex, Pi, OMP and OpenCode report their own resume commands too:
    /// `codex resume <id>` (a turn's end, its notify JSON's thread-id) and
    /// `<agent> --session <id>` (Pi, OMP, OpenCode, at SessionStart).
    @Test func theOtherAgentsReportTheirOwnResumeCommands() throws {
        func content(_ sequence: String) -> String? {
            guard sequence.hasPrefix("\u{1b}]"), sequence.hasSuffix("\u{1b}\\") else { return nil }
            return String(sequence.dropFirst(2).dropLast(2))
        }
        // Codex: a subcommand after `codex`; what it was started with follows.
        let codex = try #require(AgentCLI.programResumeSequence(
            agent: "codex", event: "turn", input: ["thread-id": "019a2f7e-5b1c-7d3e-9f40-6a8b2c1d0e57", "cwd": "/Users/me"],
            pid: 9, realArgv: ["codex", "--model", "gpt-5"], token: token, now: now))
        let codexText = try #require(content(codex))
        let codexReport = try #require(accepted(codexText))
        #expect(codexReport.argv == ["codex", "resume", "019a2f7e-5b1c-7d3e-9f40-6a8b2c1d0e57", "--model", "gpt-5"])
        // Started with `codex resume old …`: that subcommand isn't carried over.
        let resumed = try #require(AgentCLI.programResumeSequence(
            agent: "codex", event: "turn", input: ["thread-id": "019a2f7e-5b1c-7d3e-9f40-6a8b2c1d0e57"],
            pid: 9, realArgv: ["codex", "resume", "old-id", "--model", "gpt-5"], token: token, now: now))
        let resumedText = try #require(content(resumed))
        let resumedReport = try #require(accepted(resumedText))
        #expect(resumedReport.argv == ["codex", "resume", "019a2f7e-5b1c-7d3e-9f40-6a8b2c1d0e57", "--model", "gpt-5"])
        // Pi, OMP and OpenCode: `--session <id>`, the flags it was started with after it.
        for agent in ["pi", "omp", "opencode"] {
            let seq = try #require(AgentCLI.programResumeSequence(
                agent: agent, event: "SessionStart", input: ["session_id": "s1", "cwd": "/Users/me"],
                pid: 11, realArgv: [agent, "--session", "old", "-c", "--model", "x"], token: token, now: now))
            let text = try #require(content(seq))
            let report = try #require(accepted(text))
            #expect(report.argv == [agent, "--session", "s1", "--model", "x"])
        }
        // The trust check takes each resume form, and nothing else added.
        let sleep = facts(["sleep", "--model", "x"], image: "/bin/sleep")
        #expect(ProgramResume.launchVerified(command: ["sleep", "resume", "s1", "--model", "x"], facts: sleep))
        #expect(ProgramResume.launchVerified(command: ["sleep", "--session", "s1", "--model", "x"], facts: sleep))
        #expect(!ProgramResume.launchVerified(command: ["sleep", "resume", "s1", "--model", "x", "-y"], facts: sleep))
        #expect(!ProgramResume.launchVerified(command: ["sleep", "--session", "-s1", "--model", "x"], facts: sleep))
    }
}
