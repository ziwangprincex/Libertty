import AppKit
import LiberttyCore

/// What the tab and pane commands ask of the running Libertty, by
/// the session ID of the pane to act on: whichever window shows it does it.
/// Shared by the app and `--ui-probe` (which has no app delegate).
enum PaneRequests {
    /// Handled (it was one of these); false leaves `info` to the caller.
    static func handle(_ info: [String: String], in controllers: [TerminalWindowController]) -> Bool {
        if let reply = layoutReply(info, in: controllers) {
            RemoteControl.answer(info, reply)
            return true
        }
        switch info["kind"] {
        case "resume":
            resume(info, in: controllers)
            return true
        case "queue":
            QueueCLI.handle(info, in: controllers)
            return true
        case "prompt":
            ScriptPromptSession.handle(info, in: controllers)
            return true
        default:
            return false
        }
    }

    private struct LookupFailure: Error {
        let reply: [String: String]
    }

    static func layoutReply(_ info: [String: String], in controllers: [TerminalWindowController]) -> [String: String]? {
        do {
            switch info["kind"] {
            case "tab", "inspect-tab", "zoom", "focus": return tabRequest(info, in: controllers)
            case "split": return try split(info, in: controllers)
            case "move-pane": return try move(info, in: controllers)
            case "swap-pane", "resize-pane": return try arrange(info, in: controllers)
            case "list-panes": return list(info, in: controllers)
            default: return nil
            }
        } catch let failure as LookupFailure {
            return failure.reply
        } catch {
            return ["result": "error", "message": error.localizedDescription]
        }
    }

    /// An ID is local to its host, and a session may be mirrored. Never
    /// rename, select or zoom the wrong tab just because it was listed first.
    private static func tabRequest(_ info: [String: String], in controllers: [TerminalWindowController]) -> [String: String] {
        let missing = ["result": "no-pane"]
        guard let id = info["id"], !id.isEmpty else { return missing }
        let matches = panes(showing: id, in: controllers, host: info["host"] ?? "", sessionOnly: info["kind"] != "focus")
        guard matches.count <= 1 else { return ["result": "ambiguous", "message": "more than one pane shows session \(id)"] }
        guard let (controller, pane) = matches.first, let tab = controller.owningTab(of: pane) else { return missing }

        // This request kind is allowed with remote-control off. Never
        // dispatch its "op" as a tab action, even for a hand-made request.
        if info["kind"] == "inspect-tab" {
            guard let window = controllers.firstIndex(where: { $0 === controller }),
                  let text = inspect(tab, in: controller, window: window + 1, json: info["json"] == "1") else { return missing }
            return ["result": "ok", "text": text]
        }

        func reveal(_ tab: TerminalTab, pane: TerminalView? = nil) -> Bool {
            if controller.isQuick { QuickTerminal.shared.show() }
            guard controller.reveal(pane, in: tab) else { return false }
            Probe.activateApp()
            return true
        }

        let ok = ["result": "ok"]
        if info["kind"] == "focus" {
            guard reveal(tab, pane: pane), tab.focusedLeaf === pane else { return missing }
            return ["result": "focused"]
        }
        if info["kind"] == "zoom" {
            guard let split = tab.container, split.contains(pane) else {
                return ["result": "refused", "message": "the pane is parked or floating"]
            }
            let zoom: Bool
            switch info["mode"] {
            case "on": zoom = true
            case "off": zoom = false
            case nil: zoom = split.zoomed !== pane
            default: return ["result": "refused", "message": "zoom takes --on or --off"]
            }
            // Repeating an explicit request is a no-op, even if a different
            // pane now has the keyboard or has since been zoomed.
            if (split.zoomed === pane) == zoom { return ok }
            guard split.views.count > 1 else { return ["result": "refused", "message": "it's the only pane in its tab"] }
            guard reveal(tab, pane: pane), split.contains(pane), controller.focusedLeaf === pane else { return missing }
            if (split.zoomed === pane) != zoom { controller.toggleZoom() }
            return ok
        }

        switch info["op"] {
        case "new":
            guard !controller.isQuick else { return ["result": "refused", "message": "the Quick Terminal has no tab bar"] }
            do {
                guard let new = try controller.insertTab(after: tab, inheriting: pane, title: info["title"] ?? "",
                                                         command: info["command"]) else { return missing }
                if info["focus"] != "0" { _ = reveal(new) }
                return ["result": "made", "session": new.focusedPane?.session.persistentID ?? ""]
            } catch {
                return ["result": "error", "message": error.localizedDescription]
            }
        case "rename":
            guard let title = info["title"] else { return ["result": "refused", "message": "missing tab title"] }
            controller.rename(tab, to: title)
            return ok
        case "select":
            // Select the tab as the user left it. Only +focus changes the
            // focused pane or brings a parked pane back into the split.
            return reveal(tab) ? ok : missing
        case "move":
            guard let position = info["to"].flatMap(Int.init), controller.moveTab(tab, toPosition: position) else {
                return ["result": "refused", "message": "give a tab position from 1 to the number of tabs in its workspace"]
            }
            return ok
        case "close":
            guard !controller.isQuick else { return ["result": "refused", "message": "the Quick Terminal has no tab bar"] }
            guard let index = controller.tabs.firstIndex(where: { $0 === tab }) else {
                return ["result": "refused", "message": "select the tab's workspace before closing it"]
            }
            guard let window = controller.window else { return missing }
            guard window.attachedSheet == nil else {
                return ["result": "busy", "message": "the window is waiting for a response"]
            }
            // The same request as Close Tab in the app. It can still be
            // cancelled in a sheet, and Undo works as for a manual close.
            controller.closeTab(at: index)
            if window.attachedSheet != nil { return ["result": "ok", "text": "waiting for confirmation in Libertty"] }
            return ok
        default:
            return ["result": "refused", "message": "unknown tab action"]
        }
    }

    /// One live row in the same format as +tabs, including a session in a
    /// parked pane. Inspecting a hidden tab mustn't switch workspaces.
    private static func inspect(_ tab: TerminalTab, in controller: TerminalWindowController,
                                window: Int, json: Bool) -> String? {
        let groups = controller.workspaceTabs
        for (workspace, group) in groups.enumerated() {
            guard let index = group.firstIndex(where: { $0 === tab }) else { continue }
            let number = groups.prefix(workspace).reduce(0) { $0 + $1.count } + index + 1
            let row = LayoutCLI.TabRow(
                window: window, tab: number, workspace: controller.workspaceNames[workspace], title: controller.title(of: tab),
                selected: tab === controller.selectedTab,
                front: workspace != controller.activeWorkspace && tab === controller.workspaceFrontTabs[workspace],
                panes: tab.container?.views.count ?? 0, sessions: tab.everyPane.compactMap(\.session.persistentID),
                focused: (tab.focusedLeaf as? TerminalView)?.session.persistentID,
                zoomed: tab.container?.zoomed != nil, parked: tab.parked.count, muted: tab.muted, unread: tab.unread,
                branch: tab.worktree?.branch, host: controller.host?.destination, position: index + 1)
            if !json {
                let sessions = row.sessions.map { $0 == row.focused ? $0 + "*" : $0 }
                return [LayoutCLI.table([row]), "Position \(index + 1) of \(group.count) in \(row.workspace)",
                        "Sessions  " + sessions.joined(separator: "  ")].joined(separator: "\n")
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return (try? encoder.encode(row)).map { String(decoding: $0, as: UTF8.self) }
        }
        return nil
    }

    /// `{agent, id}` (`+resume`): the pane running the conversation, or a new
    /// tab resuming it in the window in front. Answers `made` with the pane's session.
    private static func resume(_ info: [String: String], in controllers: [TerminalWindowController]) {
        guard let c = Conversations.load().first(where: { $0.agent == info["agent"] && $0.id == info["id"] }) else {
            return RemoteControl.answer(info, ["result": "error", "message": "no such conversation"])
        }
        let local = controllers.filter { $0.host == nil }
        let controller = local.first { $0.pane(running: c) != nil }
            ?? local.first { $0.window?.isKeyWindow == true } ?? local.first { !$0.isQuick }
        guard let controller, let pane = controller.resume(c) else {
            return RemoteControl.answer(info, ["result": "error", "message": "no window to resume it in"])
        }
        NSApp.activate(ignoringOtherApps: true)
        RemoteControl.answer(info, ["result": "made", "session": pane.session.persistentID ?? ""])
    }

    /// Every terminal pane of every window, one line each: where it is, its
    /// session, and how it's drawn — text size and font, cell, scale, grid.
    private static func list(_ info: [String: String], in controllers: [TerminalWindowController]) -> [String: String] {
        var lines: [String] = []
        for (w, controller) in controllers.enumerated() {
            let groups = controller.workspaceTabs
            for (s, group) in groups.enumerated() {
                let workspace = groups.count > 1 ? "workspace \(s + 1) " : ""
                for (t, tab) in group.enumerated() {
                    for (p, pane) in tab.everyPane.enumerated() {
                        let id = pane.session.persistentID ?? "-"
                        let focused = tab === controller.selectedTab && pane === controller.focusedTerminal ? " *" : ""
                        lines.append("window \(w + 1) \(workspace)tab \(t + 1) pane \(p + 1)  \(id)  \(pane.metricsSummary)\(focused)")
                    }
                }
            }
        }
        return ["result": "ok", "text": lines.joined(separator: "\n")]
    }

    /// `{beside, direction?, share?, cwd?, command?, focus?, keepOpen?}`: a new pane
    /// beside the one showing session `beside`. Answers `made` with the new
    /// pane's session ID ("" for one outside liberttyd), `no-pane`, `refused`
    /// (it's parked) or `error`, with why.
    private static func split(_ info: [String: String], in controllers: [TerminalWindowController]) throws -> [String: String] {
        let (controller, pane) = try find(info["beside"], in: controllers, host: info["host"])
        if controller.isOutOfSplit(pane) {
            return ["result": "refused", "message": "it's parked (unpark it first)"]
        }
        let direction = SplitContainerView.Direction(cliName: info["direction"] ?? "right") ?? .right
        let share = info["share"].flatMap(Double.init).map { CGFloat(min(0.9, max(0.1, $0))) } ?? 0.5
        let focus = info["focus"] != "0"
        // The pane's own, JSON: `+split --env A=1 --env B=2`.
        let environment: [String: String] = if let json = info["env"], !json.isEmpty,
                                               let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) {
            object as? [String: String] ?? [:]
        } else {
            [:]
        }
        let made: TerminalView?
        do {
            made = try controller.makeSplit(beside: pane, toward: direction, share: share,
                                            command: info["command"].flatMap { $0.isEmpty ? nil : $0 },
                                            workingDirectory: info["cwd"].flatMap { $0.isEmpty ? nil : $0 }, focus: focus,
                                            keepOpen: info["keepOpen"] == "1", environment: environment)
        } catch {
            return ["result": "error", "message": error.localizedDescription]
        }
        guard let new = made else { return ["result": "no-pane"] }
        // Named after it started: liberttyd keeps the name, and the pane hears it there —
        // the host's liberttyd when the pane is on a host.
        if let label = info["label"], !label.isEmpty, let id = new.session.persistentID {
            _ = DaemonClient.request(.rename, json: ["id": id, "label": label], needing: "label",
                                     address: new.session.host?.address ?? .local)
        }
        if focus {
            // The Quick Terminal comes down its own way (off screen, it would take keys unseen).
            if controller.isQuick { QuickTerminal.shared.show() } else { controller.window?.makeKeyAndOrderFront(nil) }
            Probe.activateApp()
        }
        return ["result": "made", "session": new.session.persistentID ?? ""]
    }

    /// `{id, to: new-tab | new-window | tab:N}`: the pane showing `id` moves.
    /// Answers `moved`, `no-pane`, or `refused` with why — then nothing moves
    /// and nothing comes forward.
    private static func move(_ info: [String: String], in controllers: [TerminalWindowController]) throws -> [String: String] {
        if let to = info["to"], to.hasPrefix("beside:") { return try arrange(info, in: controllers) }
        let target: TerminalWindowController.MoveTarget, action: Action
        switch info["to"] ?? "" {
        case "new-tab": (target, action) = (.newTab, .moveSurfaceToNewTab)
        case "new-window": (target, action) = (.newWindow, .moveSurfaceToNewWindow)
        case let to where to.hasPrefix("tab:") && (Int(to.dropFirst(4)) ?? 0) > 0:
            let n = Int(to.dropFirst(4))!
            (target, action) = (.tab(n), .moveSurfaceToTab(n))
        default:
            return ["result": "refused", "message": "where to: new-tab, new-window or tab:N"]
        }
        let (controller, pane) = try find(info["id"], in: controllers, host: info["host"])
        if let why = controller.whyNotMove(pane, to: target) {
            return ["result": "refused", "message": why]
        }
        // Brought forward and focused first: the moves act on the focused pane.
        // Asked again then: bringing it forward may have changed its split.
        guard controller.reveal(paneID: pane.paneID), controller.focusedTerminal === pane, controller.canMoveFocusedPane(to: target) else {
            return ["result": "refused", "message": "its split changed meanwhile"]
        }
        ActionDispatcher.perform(action, in: pane, controller: controller)
        Probe.activateApp()
        return ["result": "moved"]
    }

    /// Within a split: `swap-pane {id, with}`, `resize-pane {id, direction,
    /// points}` (direction `equalize` evens it out), `move-pane {id, to:
    /// beside:OTHER, side}`. Answers swapped, resized or moved; `no-pane`
    /// (with which: `missing`); `refused` with why.
    private static func arrange(_ info: [String: String], in controllers: [TerminalWindowController]) throws -> [String: String] {
        let (controller, pane) = try find(info["id"], in: controllers, host: info["host"])
        let other: TerminalView?
        if info["kind"] == "swap-pane" || info["to"]?.hasPrefix("beside:") == true {
            let otherID = info["with"] ?? String((info["to"] ?? "").dropFirst("beside:".count))
            let (_, found) = try find(otherID, in: [controller], host: info["host"])
            other = found
        } else {
            other = nil
        }
        let result: String
        switch info["kind"] {
        case "swap-pane":
            result = controller.arrange(pane, .swap(other!)) ?? "swapped"
        case "resize-pane":
            let direction = info["direction"] ?? ""
            if direction == "equalize" {
                result = controller.arrange(pane, .equalize) ?? "resized"
            } else if let d = SplitContainerView.Direction(cliName: direction) {
                result = controller.arrange(pane, .resize(d, CGFloat(Int(info["points"] ?? "") ?? 0))) ?? "resized"
            } else {
                result = "where to: right, left, down or up"
            }
        default:
            let side = SplitContainerView.Direction(cliName: info["side"] ?? "right") ?? .right
            result = controller.arrange(pane, .beside(other!, side)) ?? "moved"
        }
        if ["swapped", "resized", "moved"].contains(result) {
            return ["result": result]
        } else {
            return ["result": "refused", "message": result]
        }
    }

    /// An explicit empty host is this Mac. Only older split and arrange
    /// clients omitted the host and took the first match across all windows.
    private static func panes(showing id: String, in controllers: [TerminalWindowController], host: String?,
                              sessionOnly: Bool = false) -> [(TerminalWindowController, TerminalView)] {
        guard !id.isEmpty else { return [] }
        var matches: [(TerminalWindowController, TerminalView)] = []
        for controller in controllers {
            if let host, (controller.host?.destination ?? "") != host { continue }
            for pane in controller.allPanes where pane.session.persistentID == id || (!sessionOnly && pane.paneID == id) {
                matches.append((controller, pane))
                if host == nil || matches.count == 2 { return matches }
            }
        }
        return matches
    }

    private static func find(_ id: String?, in controllers: [TerminalWindowController],
                             host: String?) throws -> (TerminalWindowController, TerminalView) {
        let matches = panes(showing: id ?? "", in: controllers, host: host)
        guard let match = matches.first else {
            throw LookupFailure(reply: ["result": "no-pane", "missing": id ?? ""])
        }
        guard matches.count == 1 else {
            throw LookupFailure(reply: ["result": "refused", "message": "more than one pane shows session \(id ?? "")"])
        }
        return match
    }
}

extension SplitContainerView.Direction {
    /// `right`, `left`, `down` or `up` (`libertty +split --down`).
    init?(cliName: String) {
        switch cliName {
        case "right": self = .right
        case "left": self = .left
        case "down": self = .down
        case "up": self = .up
        default: return nil
        }
    }
}
