import AppKit

/// Only the built-in inbox may answer a live, identified agent. Retain the
/// exact prompt displayed to the user, independent of background refreshes.
final class AgentInboxBlock: BlockService {
    static let symbol = "tray.and.arrow.down"
    let title = "Agent Inbox"
    weak var host: BlockHost?
    private let startInTeams: Bool
    init(url: URL) { startInTeams = Blocks.parameter("view", of: url) == "teams" }

    private struct Prompt: Equatable {
        var id: String
        var stamp: UInt64
        var foreground: pid_t?
        var screen: String
    }
    private var displayed: Prompt?
    private var answered: [String: UInt64] = [:]

    /// Use the displayed choices verbatim. Never infer which key means yes.
    static func choices(_ screen: String) -> [[String: String]] {
        let lines = screen.split(separator: "\n").suffix(12)
        // A previous prompt (or the echoed shell command) may also have
        // numbered lines. Only the last continuous menu is actionable.
        var choices: [[String: String]] = []
        for line in lines.reversed() {
            let text = String(line).trimmingCharacters(in: CharacterSet(charactersIn: " ›❯>\t"))
            guard text.range(of: #"^[1-9][.)] +\S"#, options: .regularExpression) != nil else {
                if !choices.isEmpty { break }
                continue
            }
            choices.append(["key": String(text.prefix(1)), "label": text])
            if text.hasPrefix("1") { break }
        }
        choices.reverse()
        guard choices.count >= 2, choices.enumerated().allSatisfy({ $0.element["key"] == String($0.offset + 1) }) else { return [] }
        return choices
    }

    private func items() -> [[String: Any]] {
        var rows: [[String: Any]] = []
        for controller in PromptQueues.controllers {
            for pane in controller.allPanes {
                let session = pane.session
                guard let record = session.programStatus.headline, !session.hasExited, record.state != .idle else { continue }
                let running = controller.running(in: pane)
                guard running.agent else { continue }
                let id = pane.inboxID
                let folder = session.workingDirectory ?? ""
                let summary = [record.message, record.title, folder].first { !$0.isEmpty } ?? ""
                rows.append(["id": id, "title": running.program, "detail": summary, "state": record.state.name,
                             "host": controller.host?.destination ?? "This Mac", "cwd": folder,
                             "revision": String(record.stamp), "answered": answered[id] == record.stamp])
            }
        }
        let order = ActivityItem.groups.map { $0.state.name }
        func rank(_ item: [String: Any]) -> Int { order.firstIndex(of: item["state"] as? String ?? "") ?? order.count }
        return rows.sorted { rank($0) < rank($1) }
    }

    func handle(_ method: String, _ params: [String: Any], reply: @escaping (Result<Any, BlockError>) -> Void) {
        if method == "startInTeams" { return reply(.success(startInTeams)) }
        if method == "teams" {
            return blockWork(reply) {
                let files = try? FileManager.default.contentsOfDirectory(at: TeamPlan.reports,
                    includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles)
                let recent = (files ?? []).compactMap { url -> (URL, Date)? in
                    guard UUID(uuidString: url.lastPathComponent) != nil,
                          let date = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate else { return nil }
                    return (url, date)
                }.sorted { $0.1 > $1.1 }
                return recent.prefix(20).map { ["id": $0.0.lastPathComponent, "date": $0.1.timeIntervalSince1970] as [String: Any] }
            }
        }
        if method == "report", let id = params["id"] as? String, let uuid = UUID(uuidString: id) {
            return blockWork(reply) {
                let file = TeamPlan.reports.appendingPathComponent(uuid.uuidString).appendingPathComponent("results.json")
                return try JSONSerialization.jsonObject(with: Data(contentsOf: file))
            }
        }
        if method == "list" { return reply(.success(items())) }
        guard let id = params["id"] as? String,
              let pane = PromptQueues.controllers.flatMap(\.allPanes).first(where: { $0.inboxID == id }),
              let (controller, _) = PromptQueues.pane(of: pane.session), controller.running(in: pane).agent,
              let record = pane.session.programStatus.headline, !pane.session.hasExited else {
            return reply(.failure(BlockError("The agent is no longer available.")))
        }
        if method == "reveal" {
            if let app = NSApp.delegate as? AppDelegate { return reply(.success(app.reveal(paneID: pane.paneID))) }
            return reply(.success(controller.reveal(paneID: pane.paneID)))
        }
        let session = pane.session
        let secret = session.programStatus.readingSecret || record.kind == .auth
        let screen = secret ? "Open the terminal to authenticate." : session.screenRows()
        let prompt = Prompt(id: id, stamp: record.stamp, foreground: session.foregroundGroup, screen: screen)
        let canAnswer = record.state == .blocked && !secret && !pane.isReadOnly && !session.hasUnsentTyping
            && answered[id] != record.stamp && session.promptLine() == nil
        let choices = canAnswer && record.kind != .question ? Self.choices(screen) : []
        if method == "detail" {
            displayed = prompt
            return reply(.success(["screen": screen, "choices": choices, "reply": canAnswer && choices.isEmpty && record.kind != .permission] as [String: Any]))
        }
        guard canAnswer, displayed == prompt else {
            return reply(.failure(BlockError("The prompt changed. Check it again before replying.")))
        }
        switch method {
        case "choose":
            guard let key = params["key"] as? String, choices.contains(where: { $0["key"] == key }) else {
                return reply(.failure(BlockError("Choice is no longer available.")))
            }
            session.sendWebKey(code: "Digit" + key, key: key, ctrl: false, alt: false, shift: false, meta: false)
        case "reply":
            guard choices.isEmpty, record.kind != .permission, let text = params["text"] as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  PromptSender.send(text, to: session) else { return reply(.failure(BlockError("Open the pane to answer this prompt."))) }
        default: return reply(.failure(BlockError("Unknown inbox action")))
        }
        displayed = nil
        answered[id] = record.stamp
        reply(.success(true))
    }
}
