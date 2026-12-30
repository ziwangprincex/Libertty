#if os(Linux)
import FoundationEssentials
#else
import Foundation
#endif

/// Edits that can be restored without running a command, opening a window,
/// or closing a live session. Only change the affected keys in the original
/// JSON: a newer client's extra fields must survive an older daemon's edit.
enum SavedLayoutEdit {
    struct Failure: Error {
        var result: String
        var message: String
        init(_ message: String, result: String = "refused") {
            self.result = result
            self.message = message
        }
    }

    static func apply(_ action: [String: String], to data: Data, localFile: Data?) throws -> Data {
        var source = data
        var state = try JSONDecoder().decode(SavedState.self, from: source)
        // Match the App's restore decision if its final local file was
        // newer than the last asynchronous store (e.g. a crash on quit).
        if let localFile {
            let file = try JSONDecoder().decode(SavedState.self, from: localFile)
            if (file.savedAt ?? 0) > (state.savedAt ?? 0) {
                state = file
                source = localFile
            }
        }
        guard state.version == 1, let id = action["id"], !id.isEmpty,
              var document = try JSONSerialization.jsonObject(with: source) as? [String: Any],
              var windows = document["windows"] as? [[String: Any]] else { throw Failure("unsupported layout") }
        var location: LayoutPlace?
        for (w, window) in state.windows.enumerated() {
            for (t, tab) in window.tabs.enumerated() {
                let leaves = tab.leaves
                let matches = leaves.filter { $0.session == id }.count + (tab.parked ?? []).reduce(0) {
                    $0 + $1.pane.leaves.filter { $0.session == id }.count
                }
                guard matches > 0 else { continue }
                guard matches == 1, location == nil else { throw Failure("more than one pane shows session \(id)", result: "ambiguous") }
                location = LayoutPlace(window: w, tab: t, leaf: tab.leaf(session: id))
            }
        }
        guard let place = location else { throw Failure("no saved pane shows session \(id)", result: "no-pane") }
        let w = place.window, t = place.tab
        var window = state.windows[w]
        let original = window
        guard var tabs = windows[w]["tabs"] as? [[String: Any]], window.tabs.indices.contains(window.selected) else {
            throw Failure("invalid saved window")
        }
        switch (action["kind"], action["op"]) {
        case ("tab", "rename"):
            guard let title = action["title"] else { throw Failure("missing tab title") }
            let name = SavedTab.displayTitle(title)
            guard name != (window.tabs[t].title ?? "") else { return source }
            tabs[t]["title"] = name.isEmpty ? nil : name
        case ("tab", "move"):
            let members = window.tabs(in: window.workspace(of: t))
            guard let position = action["to"].flatMap(Int.init), position > 0, position <= members.count,
                  let from = members.firstIndex(of: t) else { throw Failure("invalid tab position in this workspace") }
            guard window.moveTab(t, by: position - 1 - from) else { return source }
            let moving = tabs.remove(at: t)
            tabs.insert(moving, at: members[position - 1])
        case ("tab", "select"):
            window.select(t)
        case ("zoom", nil):
            guard let leaf = place.leaf else { throw Failure("the pane is parked or floating") }
            let isZoomed = window.tabs[t].zoomed == leaf
            let zoom: Bool
            switch action["mode"] {
            case "on": zoom = true
            case "off": zoom = false
            case nil: zoom = !isZoomed
            default: throw Failure("invalid zoom mode")
            }
            guard zoom != isZoomed else { return source }
            guard window.tabs[t].leaves.count > 1 else { throw Failure("it's the only pane in its tab") }
            window.select(t)
            window.tabs[t].zoom(zoom ? leaf : nil)
            tabs[t]["zoomed"] = window.tabs[t].zoomed
            tabs[t]["focused"] = leaf
        default: throw Failure("this action needs a running Libertty window")
        }
        if action["op"] == "select" || action["kind"] == "zoom" {
            for i in window.tabs.indices where window.tabs[i].front != original.tabs[i].front {
                tabs[i]["front"] = window.tabs[i].front
            }
            if action["op"] == "select", window == original { return source }
        }
        windows[w]["selected"] = window.selected
        windows[w]["tabs"] = tabs
        document["windows"] = windows
        // Restoration selects the newer of the local file and the daemon's copy.
        document["savedAt"] = max(Date().timeIntervalSince1970, (state.savedAt ?? 0).nextUp)
        return try JSONSerialization.data(withJSONObject: document)
    }
}

extension SavedTab {
    public static func displayTitle(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: false
            default: true
            }
        }))
    }
}
