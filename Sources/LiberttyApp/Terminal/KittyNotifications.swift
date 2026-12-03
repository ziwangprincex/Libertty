import Foundation

/// Kitty's desktop notifications (OSC 99): `ESC ] 99 ; metadata ; payload ST`,
/// key=value pairs in the metadata separated by `:`.
/// https://sw.kovidgoyal.net/kitty/desktop-notifications/
///
/// libghostty-vt parses OSC 99 and then drops it: its stream has no callback
/// for it and the C API none either, so it never reaches
/// `GHOSTTY_TERMINAL_OPT_UNKNOWN_SEQUENCE` — the path OSC 7502's surfaces
/// take, for numbers libghostty doesn't know. Libertty reads it out of the
/// output beside the terminal instead, and posts it where OSC 9's go.
///
/// What this follows is the useful part: a title and a body, in one sequence
/// or in chunks joined by their `i`, base64 payloads, `o` (when to show it),
/// `u` (urgency, read and not acted on), and the `p=?` query, answered with
/// what Libertty does with one: a click shows its pane.
enum KittyNotification {
    /// The OSC number, as it comes after `ESC ]`.
    static let number = "99"

    /// A sequence whose metadata is read. `text` is its payload as it came:
    /// the text, or (with `base64`) the text encoded.
    struct Command: Equatable {
        /// `i`: the program's name for it. Chunks with the same one join;
        /// nil when it gave none (or not a usable one: only letters, digits
        /// `_ + - .` and at most 64, since it is echoed back in an answer),
        /// or `i=0`, kitty's "the terminal names it".
        var id: String?
        /// `d`: false while more chunks for the same id follow. Absent means
        /// done, the sequence being all there is.
        var done: Bool
        /// `p`: which part of the notification this sequence carries.
        var payload: Payload
        /// `e=1`: the payload (only it, not the metadata) is base64.
        var base64: Bool
        /// `o`: when to show it.
        var occasion: Occasion
        /// `u`: 0 low, 1 normal, 2 critical; nil when absent or not one of those.
        var urgency: Int?
        var text: String
        /// BEL or the backslash of ST, as the sequence ended: an answer ends
        /// the same way.
        var terminator: UInt8
    }

    enum Payload: Equatable {
        case title, body
        /// `p=?`: what the terminal can do with one.
        case query
        /// close, icon, alive, buttons: not read (a notification Libertty
        /// showed can't be changed or asked about later).
        case other
    }

    /// `o`: when the program would show it. Read, and kept: Libertty's own
    /// rule decides — a banner only when you're not looking at the pane —
    /// for every value, as it does for OSC 9's notifications.
    enum Occasion: String, Equatable {
        case always, unfocused, invisible
    }

    /// A single sequence's metadata and payload, after its `99;` — or nil
    /// when it isn't one Libertty can use (the first `;` between the two is
    /// required even when there is no metadata).
    static func command(_ content: String) -> Command? {
        guard let semicolon = content.firstIndex(of: ";") else { return nil }
        let metadata = content[..<semicolon]
        let payload = String(content[content.index(after: semicolon)...])
        var command = Command(id: nil, done: true, payload: .title, base64: false,
                              occasion: .always, urgency: nil, text: payload, terminator: 0x07)
        for pair in metadata.split(separator: ":", omittingEmptySubsequences: true) {
            guard let equals = pair.firstIndex(of: "=") else { continue }
            let value = pair[pair.index(after: equals)...]
            switch pair[..<equals] {
            case "i":
                command.id = isID(value) ? String(value) : nil
            case "d":
                if value == "0" { command.done = false } else if value == "1" { command.done = true }
            case "e":
                if value == "1" { command.base64 = true } else if value == "0" { command.base64 = false }
            case "o":
                command.occasion = Occasion(rawValue: String(value)) ?? .always
            case "p":
                command.payload = switch value {
                case "title": .title
                case "body": .body
                case "?": .query
                default: .other
                }
            case "u":
                command.urgency = switch value {
                case "0": 0
                case "1": 1
                case "2": 2
                default: nil
                }
            default:
                break  // unknown keys are to be ignored, so newer programs still work
            }
        }
        return command
    }

    /// `i` as it may travel back: letters, digits and `_ + - .`, at most 64.
    static func isID(_ id: Substring) -> Bool {
        (1...64).contains(id.count) && id.unicodeScalars.allSatisfy { scalar in
            switch scalar {
            case "a"..."z", "A"..."Z", "0"..."9", "_", "+", "-", ".": true
            default: false
            }
        } && id != "0"
    }

    /// The answer to `p=?`, in the shape the protocol gives it: the query
    /// said back, then what Libertty does with a notification — a click
    /// focuses its pane (`a=focus`), no close events (`c=0`), every `o`, a
    /// title and a body, any urgency (`u=2`), and no auto-close (`w=0`).
    static func reply(to command: Command) -> Data {
        var answer = "\u{1b}]\(number);"
        if let id = command.id { answer += "i=\(id) : " }
        answer += "p=? ; a=focus : c=0 : o=always,unfocused,invisible : p=title : p=body : u=2 : w=0"
        answer.append(command.terminator == 0x07 ? "\u{07}" : "\u{1b}\\")
        return Data(answer.utf8)
    }
}

/// One pane's OSC 99 as its output goes by: the sequences it reads (across
/// chunked writes), the pieces of notifications waiting for the rest of
/// them, and the answers. Used on the queue that parses output; the calls
/// it makes back post on the main thread themselves.
final class KittyNotificationReader {
    /// A notification being assembled from chunks with the same id.
    private struct Pending {
        var title = ""
        var body = ""
        var at: TimeInterval
    }

    private enum State {
        /// Between sequences.
        case text
        /// An ESC: `]` after it starts an OSC, anything else isn't one.
        case introducer
        /// Inside an OSC, reading its content.
        case osc
        /// An ESC inside it: the backslash of ST makes it end.
        case oscEscape
    }

    private var state = State.text
    private var content: [UInt8] = []
    /// Longer than a notification's sequence can be (one is at most 4096
    /// bytes base64-encoded plus its metadata): it is not one, and needn't
    /// be held until its end.
    private var overflow = false
    private var pending: [String: Pending] = [:]
    /// Notifications that went over `maxPendingBytes`: what comes after them
    /// is dropped until the chunk that ends one — or `timeout` passes, so
    /// one whose end never comes doesn't sit there for good.
    private var blocked: [String: TimeInterval] = [:]

    /// The longest sequence read as one: past it, the rest is skipped to the
    /// terminator. The protocol caps an encoded payload at 4096 bytes, so
    /// this leaves the metadata room.
    var maxSequenceBytes = 8192
    /// All a notification's chunks together: past it, they are dropped.
    var maxPendingBytes = 64 << 10
    /// Notifications being assembled at once: a program that opens one per
    /// id and never finishes them can't grow this without limit.
    var maxPendingIDs = 16
    /// An id with no chunk for this long is abandoned (`d=1` never came).
    var timeout: TimeInterval = 30

    /// The screen it was reading is gone (a snapshot took its place): what
    /// was half-read there can't be finished.
    func reset() {
        state = .text
        content.removeAll(keepingCapacity: true)
        overflow = false
        pending.removeAll()
        blocked.removeAll()
    }

    /// Read what `bytes` (a piece of the pane's output) asks for.
    /// `post`: a finished notification's title and body (either may be empty).
    /// `reply`: an answer to the program, as the terminal's own replies go.
    func consume(_ bytes: UnsafeBufferPointer<UInt8>, now: TimeInterval,
                 post: (String, String) -> Void, reply: (Data) -> Void) {
        var i = bytes.startIndex
        loop: while i < bytes.endIndex {
            let b = bytes[i]
            switch state {
            case .text:
                if b == 0x1b { state = .introducer }
            case .introducer:
                if b == 0x5d {
                    content.removeAll(keepingCapacity: true)
                    overflow = false
                    state = .osc
                } else if b != 0x1b {
                    state = .text
                }
            case .osc:
                switch b {
                case 0x07:
                    finish(terminator: 0x07, now: now, post: post, reply: reply)
                case 0x1b:
                    state = .oscEscape
                case 0x18, 0x1a:
                    // CAN or SUB: the program gave up on the sequence.
                    state = .text
                default:
                    append(b)
                }
            case .oscEscape:
                if b == 0x5c {
                    finish(terminator: 0x5c, now: now, post: post, reply: reply)
                } else {
                    // Not ST: whatever this is, it isn't a notification.
                    // Read the byte again from the ground (an ESC starts anew).
                    state = .text
                    continue loop
                }
            }
            i = bytes.index(after: i)
        }
    }

    private func append(_ b: UInt8) {
        guard !overflow else { return }
        content.append(b)
        guard content.count > maxSequenceBytes else { return }
        overflow = true
        content.removeAll(keepingCapacity: false)
    }

    private func finish(terminator: UInt8, now: TimeInterval,
                        post: (String, String) -> Void, reply: (Data) -> Void) {
        state = .text
        let bytes = content
        content.removeAll(keepingCapacity: true)
        guard !overflow else { return }
        // `99;metadata;payload`: only OSC 99 is Libertty's here. The number
        // and its `;` are at least three bytes.
        guard bytes.count >= 3, bytes[0] == 0x39, bytes[1] == 0x39, bytes[2] == 0x3b else { return }
        guard let text = String(bytes: bytes[3...], encoding: .utf8) else { return }
        guard var command = KittyNotification.command(text) else { return }
        command.terminator = terminator
        handle(command, now: now, post: post, reply: reply)
    }

    private func handle(_ command: KittyNotification.Command, now: TimeInterval,
                        post: (String, String) -> Void, reply: (Data) -> Void) {
        switch command.payload {
        case .query:
            reply(KittyNotification.reply(to: command))
        case .other:
            break
        case .title, .body:
            var text = command.text
            if command.base64 {
                // A payload that isn't base64 text, or isn't UTF-8: nothing to say.
                guard let data = Data(base64Encoded: text), let decoded = String(data: data, encoding: .utf8) else { return }
                text = decoded
            }
            let title = command.payload == .title ? text : ""
            let body = command.payload == .body ? text : ""
            // No id: there is nothing to join the pieces by, so this is all of it.
            guard let id = command.id else {
                if !title.isEmpty || !body.isEmpty { post(title, body) }
                return
            }
            // Over the cap already: the rest of it goes until the end comes.
            if blocked[id] != nil {
                if command.done { blocked.removeValue(forKey: id) }
                return
            }
            purgeAbandoned(now)
            var entry = pending[id] ?? Pending(at: now)
            entry.at = now
            entry.title += title
            entry.body += body
            guard entry.title.utf8.count + entry.body.utf8.count <= maxPendingBytes else {
                // More than a notification can say: the rest of it has nowhere to go.
                pending[id] = nil
                blocked[id] = now
                // A program that goes on opening ids and never ends them
                // can't grow this either: the one blocked longest goes (one
                // that comes back after it starts over, and may be posted
                // in pieces).
                if blocked.count > maxPendingIDs,
                   let oldest = blocked.min(by: { $0.value < $1.value })?.key { blocked.removeValue(forKey: oldest) }
                return
            }
            if command.done {
                pending[id] = nil
                if !entry.title.isEmpty || !entry.body.isEmpty { post(entry.title, entry.body) }
                return
            }
            if pending[id] == nil, pending.count >= maxPendingIDs {
                // The one waiting longest makes room.
                if let oldest = pending.min(by: { $0.value.at < $1.value.at })?.key { pending[oldest] = nil }
            }
            pending[id] = entry
        }
    }

    private func purgeAbandoned(_ now: TimeInterval) {
        if !pending.isEmpty { pending = pending.filter { now - $0.value.at < timeout } }
        if !blocked.isEmpty { blocked = blocked.filter { now - $0.value < timeout } }
    }
}
