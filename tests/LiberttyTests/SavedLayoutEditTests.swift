import Foundation
import Testing
@testable import LiberttyCore

struct SavedLayoutEditTests {
    private let data = Data(#"{"version":1,"savedAt":10,"unknown":"keep","windows":[{"frame":"here","selected":0,"sidebar":true,"inspector":false,"fontSize":15,"tabs":[{"title":"Docs","document":"/notes","extra":7},{"panes":{"session":"b"},"extra":8},{"workspace":"Two","panes":{"axis":"h","children":[{"session":"a","future":true},{"session":"c"}]},"parked":[{"pane":{"session":"p"}}]}]}]}"#.utf8)

    @Test func editsPreserveWindowPreferencesUnknownFieldsAndTabIdentity() throws {
        let moved = try SavedLayoutEdit.apply(["kind": "tab", "op": "move", "id": "b", "to": "1"], to: data, localFile: nil)
        let zoomed = try SavedLayoutEdit.apply(["kind": "zoom", "mode": "on", "id": "c"], to: moved, localFile: nil)
        let state = try JSONDecoder().decode(SavedState.self, from: zoomed)
        let window = try #require(state.windows.first)
        #expect(window.frame == "here" && window.fontSize == 15 && window.selected == 2)
        #expect(window.tabs[0].panes?.session == "b" && window.tabs[1].title == "Docs")
        #expect(window.tabs[2].zoomed == 1 && window.tabs[2].focused == 1 && window.tabs[2].front == true)
        let root = try #require(JSONSerialization.jsonObject(with: zoomed) as? [String: Any])
        let windows = try #require(root["windows"] as? [[String: Any]])
        let tabs = try #require(windows[0]["tabs"] as? [[String: Any]])
        #expect(root["unknown"] as? String == "keep" && tabs[0]["extra"] as? Int == 8 && tabs[1]["extra"] as? Int == 7)
        let panes = try #require(tabs[2]["panes"] as? [String: Any])
        let children = try #require(panes["children"] as? [[String: Any]])
        #expect(children[0]["future"] as? Bool == true)
        let selected = try SavedLayoutEdit.apply(["kind": "tab", "op": "select", "id": "b"], to: zoomed, localFile: nil)
        #expect(try JSONDecoder().decode(SavedState.self, from: selected).windows[0].selected == 0)
    }

    @Test func laterLocalFileWinsAndUnsafeActionsLeaveTheOriginalAlone() throws {
        let text = String(decoding: data, as: UTF8.self)
        let file = Data(text.replacingOccurrences(of: "\"savedAt\":10", with: "\"savedAt\":20")
            .replacingOccurrences(of: "Docs", with: "Newer").utf8)
        let changed = try SavedLayoutEdit.apply(["kind": "tab", "op": "rename", "id": "p", "title": "R\u{202E}un"], to: data, localFile: file)
        let state = try JSONDecoder().decode(SavedState.self, from: changed)
        #expect(state.windows[0].tabs[0].title == "Newer" && state.windows[0].tabs[2].title == "Run")
        for action in [["kind":"zoom", "id":"p"], ["kind":"tab", "op":"move", "id":"b", "to":"9"],
                       ["kind":"tab", "op":"close", "id":"b"], ["kind":"tab", "op":"new", "id":"b"]] {
            #expect(throws: SavedLayoutEdit.Failure.self) { try SavedLayoutEdit.apply(action, to: data, localFile: nil) }
        }
        let duplicated = Data(text.replacingOccurrences(of: "\"session\":\"b\"", with: "\"session\":\"p\"").utf8)
        let rename = ["kind":"tab", "op":"rename", "id":"p", "title":"X"]
        #expect(throws: SavedLayoutEdit.Failure.self) { try SavedLayoutEdit.apply(rename, to: duplicated, localFile: nil) }
        let future = Data(text.replacingOccurrences(of: "\"version\":1", with: "\"version\":2").utf8)
        #expect(throws: SavedLayoutEdit.Failure.self) { try SavedLayoutEdit.apply(rename, to: future, localFile: nil) }
    }
}
