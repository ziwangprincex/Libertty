import Foundation
import Testing
@testable import LiberttyApp

/// Kitty's desktop notifications (OSC 99) as Libertty reads them out of a
/// pane's output: chunks joined by their id, base64 payloads, the `p=?`
/// query's answer, and the limits that keep a program from growing them.
struct KittyNotificationTests {
    private func read(_ text: String, _ reader: KittyNotificationReader = KittyNotificationReader(),
                      now: TimeInterval = 0) -> (posts: [(String, String)], replies: [Data]) {
        var posts: [(String, String)] = []
        var replies: [Data] = []
        var bytes = Array(text.utf8)
        bytes.withUnsafeBufferPointer { buffer in
            reader.consume(buffer, now: now, post: { posts.append(($0, $1)) }, reply: { replies.append($0) })
        }
        return (posts, replies)
    }

    private func replyString(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    @Test func titleAndBodyStandAlone() {
        #expect(read("\u{1b}]99;;Hello\u{1b}\\").posts.map { "\($0.0)|\($0.1)" } == ["Hello|"])
        #expect(read("\u{1b}]99;p=body;Something happened\u{1b}\\").posts.map { "\($0.0)|\($0.1)" }
                == ["|Something happened"])
        // BEL ends one as well as ST does.
        #expect(read("\u{1b}]99;;Hi\u{07}").posts.map(\.0) == ["Hi"])
    }

    @Test func chunksJoinUntilDone() {
        let reader = KittyNotificationReader()
        #expect(read("\u{1b}]99;i=1:d=0;Hel\u{1b}\\", reader).posts.isEmpty)
        #expect(read("\u{1b}]99;i=1:d=0;lo\u{1b}\\", reader).posts.isEmpty)
        #expect(read("\u{1b}]99;i=1:p=body:d=0;World, \u{1b}\\", reader).posts.isEmpty)
        // Body chunks join in the order they came, title and body apart.
        #expect(read("\u{1b}]99;i=1:p=body:d=0;again\u{1b}\\", reader).posts.isEmpty)
        let done = read("\u{1b}]99;i=1;\u{1b}\\", reader)
        #expect(done.posts.map { "\($0.0)|\($0.1)" } == ["Hello|World, again"])
        #expect(done.replies.isEmpty)
    }

    @Test func base64Payload() {
        // "held" in base64, as tab-mute's OSC 7501 message carries it.
        let posts = read("\u{1b}]99;e=1:p=title;aGVsZA==\u{1b}\\").posts
        #expect(posts.map(\.0) == ["held"])
        // Not base64: nothing to say, and nothing breaks.
        #expect(read("\u{1b}]99;e=1;;not base64!\u{1b}\\").posts.isEmpty)
    }

    @Test func queryAnsweredWithWhatLiberttyDoes() {
        let answer = read("\u{1b}]99;i=7:p=?;\u{1b}\\")
        #expect(answer.posts.isEmpty)
        #expect(answer.replies.count == 1)
        #expect(replyString(answer.replies[0])
                == "\u{1b}]99;i=7 : p=? ; a=focus : c=0 : o=always,unfocused,invisible : p=title : p=body : u=2 : w=0\u{1b}\\")
        // The answer ends as the question did.
        let bel = read("\u{1b}]99;i=7:p=?;\u{07}")
        #expect(replyString(bel.replies[0]).hasSuffix("\u{07}"))
        // An id that isn't echoed back (characters the protocol forbids) isn't.
        let odd = read("\u{1b}]99;i=a b:p=?;\u{1b}\\")
        #expect(replyString(odd.replies[0]) == "\u{1b}]99;p=? ; a=focus : c=0 : o=always,unfocused,invisible : p=title : p=body : u=2 : w=0\u{1b}\\")
    }

    @Test func sequenceSplitAcrossReads() {
        let reader = KittyNotificationReader()
        let parts = ["\u{1b}]9", "9;i=2:d=0;Ti", "tle\u{1b}", "\\", "\u{1b}]99;i=2:p=body;Body\u{1b}\\"]
        var posts: [(String, String)] = []
        for part in parts {
            var bytes = Array(part.utf8)
            bytes.withUnsafeBufferPointer { buffer in
                reader.consume(buffer, now: 0, post: { posts.append(($0, $1)) }, reply: { _ in })
            }
        }
        // Nothing until the body's sequence, which came without `d`: done.
        #expect(posts.map { "\($0.0)|\($0.1)" } == ["Title|Body"])
    }

    @Test func chunksOfBothPartsThenEnd() {
        let reader = KittyNotificationReader()
        var posts: [(String, String)] = []
        func feed(_ text: String) {
            var bytes = Array(text.utf8)
            bytes.withUnsafeBufferPointer { buffer in
                reader.consume(buffer, now: 0, post: { posts.append(($0, $1)) }, reply: { _ in })
            }
        }
        feed("\u{1b}]99;i=3:d=0;Ti")
        feed("tle\u{1b}\\")
        feed("\u{1b}]99;i=3:p=body:d=0;Say\u{1b}\\")
        feed("\u{1b}]99;i=3:d=0; and done\u{1b}\\")
        feed("\u{1b}]99;i=3;\u{1b}\\")
        #expect(posts.map { "\($0.0)|\($0.1)" } == ["Title and done|Say"])
    }

    @Test func onlyOsc99IsRead() {
        // OSC 9 and 7502 belong to other paths: this reader leaves them.
        #expect(read("\u{1b}]9;hello\u{1b}\\").posts.isEmpty)
        #expect(read("\u{1b}]7502;q\u{07}").posts.isEmpty)
        #expect(read("\u{1b}]990;nope\u{1b}\\").posts.isEmpty)
    }

    @Test func aSequenceTooLongIsDroppedAndReadingGoesOn() {
        let reader = KittyNotificationReader()
        var posts: [(String, String)] = []
        func feed(_ text: String) {
            var bytes = Array(text.utf8)
            bytes.withUnsafeBufferPointer { buffer in
                reader.consume(buffer, now: 0, post: { posts.append(($0, $1)) }, reply: { _ in })
            }
        }
        feed("\u{1b}]99;;\(String(repeating: "x", count: 9000))\u{1b}\\")
        #expect(posts.isEmpty)
        feed("\u{1b}]99;;after\u{07}")
        #expect(posts.map(\.0) == ["after"])
    }

    @Test func aNotificationTooBigIsDropped() {
        let reader = KittyNotificationReader()
        var posts: [(String, String)] = []
        func feed(_ text: String) {
            var bytes = Array(text.utf8)
            bytes.withUnsafeBufferPointer { buffer in
                reader.consume(buffer, now: 0, post: { posts.append(($0, $1)) }, reply: { _ in })
            }
        }
        // Chunks of 4000 bytes, each a sequence of its own: the notification
        // growing past 64 KB is dropped, and its rest with it.
        let piece = String(repeating: "y", count: 4000)
        let chunk = "\u{1b}]99;i=4:d=0;\(piece)\u{1b}\\"
        for _ in 0..<20 {
            var bytes = Array(chunk.utf8)
            bytes.withUnsafeBufferPointer { buffer in
                reader.consume(buffer, now: 0, post: { posts.append(($0, $1)) }, reply: { _ in })
            }
        }
        feed("\u{1b}]99;i=4;\u{1b}\\")
        #expect(posts.isEmpty)
    }

    @Test func abandonedIDTimesOut() {
        let reader = KittyNotificationReader()
        var posts: [(String, String)] = []
        func feed(_ text: String, at now: TimeInterval) {
            var bytes = Array(text.utf8)
            bytes.withUnsafeBufferPointer { buffer in
                reader.consume(buffer, now: now, post: { posts.append(($0, $1)) }, reply: { _ in })
            }
        }
        feed("\u{1b}]99;i=5:d=0;Hel\u{1b}\\", at: 0)
        // 31 seconds later the first piece is forgotten: only what came now says anything.
        feed("\u{1b}]99;i=5;lo\u{1b}\\", at: 31)
        #expect(posts.map(\.0) == ["lo"])
    }

    @Test func metadataRead() {
        let command = KittyNotification.command("i=abc:d=0:e=1:o=invisible:p=body:u=2;aGk=")
        #expect(command?.id == "abc")
        #expect(command?.done == false)
        #expect(command?.base64 == true)
        #expect(command?.occasion == .invisible)
        #expect(command?.payload == .body)
        #expect(command?.urgency == 2)
        #expect(command?.text == "aGk=")
        // Defaults, and an unknown payload type is one Libertty doesn't read.
        let plain = KittyNotification.command(";hi")
        #expect(plain?.id == nil && plain?.done == true && plain?.payload == .title && plain?.occasion == .always)
        #expect(KittyNotification.command("i=0:p=close;")?.payload == .other)
        #expect(KittyNotification.command("i=0;")?.id == nil)
        // No `;` before the payload: not one.
        #expect(KittyNotification.command("i=1") == nil)
    }
}
