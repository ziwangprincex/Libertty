import Foundation
import Testing
@testable import LiberttyApp
@testable import LiberttyCore

/// A window closed with something in it that can start again: kept, so
/// reopening Libertty brings it back with the conversation resumed.
struct ClosedWindowsTests {
    private func file() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("closed-windows-\(UUID().uuidString).json")
    }

    private func window(session: String = "pane1", resume: [String]? = nil, command: String? = nil,
                        parked: Bool = false, split: Bool = false) -> SavedWindow {
        let leaf = functionPane(session: session, resume: resume, command: command)
        let panes: SavedPane = split
            ? SavedPane(axis: "h", ratio: 0.5, children: [SavedPane(session: "plain"), leaf])
            : leaf
        let tab = SavedTab(panes: panes, parked: parked ? [SavedParked(pane: leaf)] : nil)
        return SavedWindow(frame: "", sidebar: true, inspector: false, selected: 0, tabs: [tab])
    }

    private func functionPane(session: String, resume: [String]?, command: String?) -> SavedPane {
        SavedPane(session: session, directory: "/tmp", resume: resume, resumeCwd: resume == nil ? nil : "/tmp",
                  resumeCommand: command)
    }

    @Test func onlyWindowsWithSomethingToResumeAreKept() {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        // Nothing to start again: not kept.
        ClosedWindows.add(window(), at: url)
        #expect(ClosedWindows.load(from: url).isEmpty)
        #expect(ClosedWindows.take(at: url) == nil)
        // A program's record, or a conversation: kept.
        ClosedWindows.add(window(resume: ["claude", "--resume", "abc"]), now: 1, at: url)
        ClosedWindows.add(window(session: "b", command: "claude --resume def"), now: 2, at: url)
        #expect(ClosedWindows.load(from: url).map(\.saved.tabs[0].panes?.session) == ["b", "pane1"])
        #expect(ClosedWindows.take(at: url)?.tabs[0].panes?.resumeCommand == "claude --resume def")
        #expect(ClosedWindows.take(at: url)?.tabs[0].panes?.resume == ["claude", "--resume", "abc"])
        // Taken once.
        #expect(ClosedWindows.take(at: url) == nil)
        // In a split or parked, it counts too.
        let splitWindow = window(resume: ["claude", "--resume", "abc"], split: true)
        let parkedWindow = window(command: "claude --resume abc", parked: true)
        #expect(ClosedWindows.resumable(splitWindow) && ClosedWindows.resumable(parkedWindow))
        ClosedWindows.add(splitWindow, at: url)
        ClosedWindows.add(parkedWindow, at: url)
        #expect(ClosedWindows.load(from: url).count == 2)
        // Cleared when windows are open again.
        ClosedWindows.clear(at: url)
        #expect(ClosedWindows.load(from: url).isEmpty)
    }

    @Test func theOldestGoAndEndingSessionsKeepsNothing() {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        for i in 1...(ClosedWindows.limit + 2) {
            ClosedWindows.add(window(session: "s\(i)", command: "claude --resume \(i)"), now: Double(i), at: url)
        }
        #expect(ClosedWindows.load(from: url).count == ClosedWindows.limit)
        #expect(ClosedWindows.take(at: url)?.tabs[0].panes?.session == "s\(ClosedWindows.limit + 2)")
        // Quit and End Sessions: nothing is kept to come back to.
        ClosedWindows.isSuspended = true
        defer { ClosedWindows.isSuspended = false }
        ClosedWindows.add(window(session: "x", command: "claude --resume x"), now: 99, at: url)
        #expect(!ClosedWindows.load(from: url).contains { $0.saved.tabs[0].panes?.session == "x" })
    }

    /// The layout's model carries the resume fields through a save and load,
    /// and layouts saved before they existed still read.
    @Test func savedPanesKeepWhatToResume() throws {
        let saved = window(resume: ["claude", "--resume", "abc", "--model", "opus"], command: "claude --resume abc")
        let data = try JSONEncoder().encode(saved)
        let back = try JSONDecoder().decode(SavedWindow.self, from: data)
        #expect(back == saved)
        #expect(back.tabs[0].panes?.resume == ["claude", "--resume", "abc", "--model", "opus"])
        #expect(back.tabs[0].panes?.resumeCwd == "/tmp")
        let old = #"{"frame":"","sidebar":true,"inspector":false,"selected":0,"tabs":[{"panes":{"session":"pane1","directory":"/tmp"}}]}"#
        let plain = try JSONDecoder().decode(SavedWindow.self, from: Data(old.utf8))
        #expect(plain.tabs[0].panes?.resume == nil && plain.tabs[0].panes?.resumeCommand == nil)
    }
}
