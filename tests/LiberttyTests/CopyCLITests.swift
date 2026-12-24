import Foundation
import Testing
@testable import LiberttyApp

struct CopyCLITests {
    @Test func upload() throws {
        let transfer = try CopyCLI.parse(["-r", "--", "-O", "./colon:here", "照片 1", ":a b/"], host: "alice@dev")
        #expect(transfer.recursive)
        #expect(transfer.host == "alice@dev")
        #expect(transfer.paths == ["-O", "./colon:here", "照片 1", "alice@dev:a b/"])
        #expect(try CopyCLI.parse(["local", "dev:"], host: nil).paths == ["local", "dev:"])
    }

    @Test func download() throws {
        let transfer = try CopyCLI.parse(["dev:logs/*.log", ":$(echo):' ';file", "/tmp/new:files"], host: "dev")
        #expect(!transfer.recursive)
        #expect(transfer.host == "dev")
        #expect(transfer.paths == ["dev:logs/*.log", "dev:$(echo):' ';file", "/tmp/new:files"])
        #expect(try CopyCLI.parse(["user@[::1]:path", "."], host: nil).host == "user@[::1]")
        #expect(try CopyCLI.parse(["dev:\u{301}a", "."], host: nil).host == "dev")
    }

    @Test func onlyOneSideOnOneHost() {
        for args in [[], ["a"], ["a", "b"], ["a", ":b"], ["a:b", "b:c"],
                     ["a:b", "a:c"], ["a:b", "local", "."], ["a:b", "c:d", "."],
                     ["-O", "a", "b:c"], ["a", "scp://user@host/dir"], ["a", "bad host:path"],
                     ["a", "$(whoami):path"], ["--", "a", "user@-option:path"], ["a", ""]] {
            #expect(throws: (any Error).self) { try CopyCLI.parse(args, host: nil) }
        }
        #expect(throws: (any Error).self) { try CopyCLI.parse(["a:b", "."], host: "b") }
        for host in ["", "-oProxyCommand=x", "box;cmd", "a/b", "user@box\ncmd"] {
            #expect(throws: (any Error).self) { try CopyCLI.parse([":b", "."], host: host) }
        }
    }

    @Test func previewsAreReadOnlyAndOldCopiesExpire() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let stale = root.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: stale, withIntermediateDirectories: true)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -8 * 86_400)], ofItemAtPath: stale.path)
        let files = try CopyCLI.previewFiles(["~/build/文 件.txt", "/log.md"], host: "dev", root: root) { request in
            #expect(request.paths.dropLast() == ["dev:~/build/文 件.txt", "dev:/log.md"])
            let target = URL(fileURLWithPath: try #require(request.paths.last))
            for name in ["文 件.txt", "log.md"] {
                try Data("text".utf8).write(to: target.appendingPathComponent(name))
            }
            return 0
        }
        #expect(files.map(\.lastPathComponent) == ["文 件.txt", "log.md"])
        #expect(!fm.fileExists(atPath: stale.path))
        for file in files {
            let mode = try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
            #expect(mode == 0o400)
        }
        let folder = try #require(files.first?.deletingLastPathComponent())
        #expect(try fm.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int == 0o700)
        let example = Blocks.dataDirectory.resolvingSymlinksInPath().appendingPathComponent("Remote Previews/id/code.swift")
        #expect(CopyCLI.isPreview(example))
        #expect(!CopyCLI.isPreview(files[0]))
    }

    @Test func previewRejectsNonFilesAndCleansUpFailures() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        for args in [[], ["--edit", "a.txt"], ["--wait", "a.txt"], ["https://example.test"],
                     ["file:///tmp/a.md"], ["../.."], ["*.md"], ["a/file.md", "b/FILE.md"]] {
            #expect(throws: (any Error).self) {
                try CopyCLI.previewFiles(args, host: "dev", root: root) { _ in
                    Issue.record("unexpected SFTP request")
                    return 1
                }
            }
        }
        #expect(!fm.fileExists(atPath: root.path))
        let failed = try CopyCLI.previewFiles(["a.md"], host: "dev", root: root) { _ in 1 }
        #expect(failed.isEmpty)
        let blocked = try CopyCLI.previewFiles(["a.ipynb"], host: "dev", root: root) { request in
            let target = URL(fileURLWithPath: try #require(request.paths.last))
            try Data("{}".utf8).write(to: target.appendingPathComponent("a.ipynb"))
            return 0
        }
        #expect(blocked.isEmpty)
        #expect(try fm.contentsOfDirectory(atPath: root.path).isEmpty)
    }
}
