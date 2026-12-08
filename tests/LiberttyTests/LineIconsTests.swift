import AppKit
import Testing
@testable import LiberttyApp

/// The interface's icons (`LineIcons`): the mapping is complete, every icon it names is in
/// the data, and a still picture comes out at the size asked for.
@Suite @MainActor struct LineIconsTests {
    /// The app's sources, as the test for a file's contents reads them.
    private static var sources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/LiberttyApp")
    }

    private static func swiftSources() throws -> [(name: String, text: String)] {
        let root = sources
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        var files: [(String, String)] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            files.append((url.path.replacingOccurrences(of: root.path + "/", with: ""), try String(contentsOf: url, encoding: .utf8)))
        }
        return files
    }

    /// Every icon name the sources write out: every name with a dot in it (an SF Symbol's
    /// spelling), and every plain name where an icon is asked for (`LineIcons.image("plus")`,
    /// `symbol: "plus"`), so that a bare word that happens to be a symbol's name ("clear",
    /// "forward") isn't taken for one.
    private static func namedIcons(in text: String) -> [String] {
        let patterns = [
            // A name with a dot is an icon's, wherever it is written: a literal, a constant,
            // either side of a choice.
            #""([A-Za-z0-9]+(?:\.[A-Za-z0-9]+)+)""#,
            // A name without one, where an icon is asked for by name.
            #"systemSymbolName:\s*"([^"]+)""#,
            #"systemName:\s*"([^"]+)""#,
            #"systemImage:\s*"([^"]+)""#,
            #"symbol:\s*"([^"]+)""#,
            #"LineIcons\.(?:image|view)\(\s*"([^"]+)""#,
            #"\.symbol\(\s*"([^"]+)""#,
            #"\b(?:button|iconButton|link|add)\(\s*"([^"]+)""#,
        ]
        var found: Set<String> = []
        for pattern in patterns {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                for i in 1..<m.numberOfRanges {
                    guard let r = Range(m.range(at: i), in: text) else { continue }
                    let name = String(text[r])
                    // An SF Symbol is what it is; this mapping is what the app chose to call it.
                    if NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil { found.insert(name) }
                }
            }
        }
        return Array(found)
    }

    /// A button in a window of its own (never shown), with its motion stage.
    private func stagedButton(_ picture: NSImage?) throws -> (window: NSWindow, button: NSButton, stage: LineIcons.Stage) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 60), styleMask: [.titled], backing: .buffered, defer: true)
        let button = NSButton(frame: NSRect(x: 10, y: 10, width: 40, height: 40))
        button.isBordered = false
        button.image = picture
        window.contentView?.addSubview(button)
        LineIcons.animate(button)
        let stage = try #require(button.subviews.compactMap { $0 as? LineIcons.Stage }.first)
        return (window, button, stage)
    }

    private func enter(_ type: NSEvent.EventType, _ stage: LineIcons.Stage) {
        let event = NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: 0, context: nil, eventNumber: 0,
                                           trackingNumber: 0, userData: nil)!
        if type == .mouseEntered { stage.mouseEntered(with: event) } else { stage.mouseExited(with: event) }
    }

    @Test func everyIconTheAppNamesIsMapped() throws {
        var unmapped: [String: String] = [:]
        for (file, text) in try Self.swiftSources() {
            // The mapping itself, and the probe that reads SF Symbols' own descriptions.
            if file.hasPrefix("Design/LineIcons.swift") || file.hasPrefix("Probes/") { continue }
            for name in Self.namedIcons(in: text) where LineIcons.icon(name) == nil {
                unmapped[name, default: file] = file
            }
        }
        #expect(unmapped.isEmpty, "icons with no Kubai icon: \(unmapped.sorted { $0.key < $1.key })")
    }

    @Test func everyMappedIconIsInTheData() throws {
        // The data file is found and indexed (it is in the repository, and in the app bundle):
        // an icon that isn't in it would draw nothing.
        var empty: [String] = []
        for (symbol, icon) in LineIcons.names {
            let picture = try #require(LineIcons.image(symbol, pointSize: 12))
            let rep = try #require(picture.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) })
            var ink = false
            for y in 0..<rep.pixelsHigh where !ink {
                for x in 0..<rep.pixelsWide where rep.colorAt(x: x, y: y)!.alphaComponent > 0.3 { ink = true; break }
            }
            if !ink { empty.append("\(symbol) → \(icon.rawValue)") }
        }
        #expect(empty.isEmpty, "icons that drew nothing: \(empty)")
    }

    @Test func aStillPictureIsDrawnAtTheSizeAsked() throws {
        let picture = try #require(LineIcons.image("xmark", pointSize: 12))
        #expect(picture.isTemplate)
        #expect(picture.size == NSSize(width: 16, height: 16))
        #expect(LineIcons.picture(of: picture)?.name.rawValue == "x")
        // The same icon at another size is another picture, sized for it.
        let large = try #require(LineIcons.image("xmark", pointSize: 24))
        #expect(large.size == NSSize(width: 32, height: 32))
        // A weight is a thicker stroke, and its own picture.
        #expect(LineIcons.image("xmark", pointSize: 12, weight: .semibold) !== picture)
    }

    @Test func anUnmappedNameKeepsItsSystemSymbol() {
        #expect(LineIcons.icon("nosuch.symbol.name") == nil)
        #expect(LineIcons.image("nosuch.symbol.name") == nil)
        #expect(LineIcons.picture(of: NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)) == nil)
    }

    @Test func aMotionFollowsItsButtonWhenTheButtonIsLaidOutAgain() throws {
        // A button whose size arrives after its pointer does (a titlebar's,
        // a pane header's) used to keep the motion where the picture had
        // been, or off the stage altogether.
        let (window, button, stage) = try stagedButton(LineIcons.image("eye", pointSize: 13))
        enter(.mouseEntered, stage)
        let host = try #require(stage.subviews.first)
        button.frame = NSRect(x: 10, y: 10, width: 64, height: 44)
        window.contentView?.layoutSubtreeIfNeeded()
        let rect = try #require((button.cell as? NSButtonCell)?.imageRect(forBounds: button.bounds))
        #expect(abs(host.frame.midX - rect.midX) < 1 && abs(host.frame.midY - rect.midY) < 1,
                "motion at \(host.frame.midX),\(host.frame.midY), picture at \(rect.midX),\(rect.midY)")
    }

    @Test func aMotionIsNotPushedDownByTheTitlebar() throws {
        // A window's titlebar is a safe area in a full-size-content window.
        // The motion is a hosted SwiftUI view, and took it as an inset: an
        // icon in the top row was drawn a titlebar's height lower, over the
        // row beneath it. Drawn is what matters: the ink, not the insets.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        window.titlebarAppearsTransparent = true
        let button = NSButton(frame: NSRect(x: 10, y: 84, width: 29, height: 25))
        button.isBordered = false
        button.image = LineIcons.image("eye", pointSize: 14)
        window.contentView?.addSubview(button)
        LineIcons.animate(button)
        let stage = try #require(button.subviews.compactMap { $0 as? LineIcons.Stage }.first)
        enter(.mouseEntered, stage)
        let host = try #require(stage.subviews.first)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        var minY = rep.pixelsHigh, maxY = -1
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.2 else { continue }
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        let scale = Double(rep.pixelsHigh) / host.bounds.height
        #expect(maxY >= 0, "nothing drawn")
        #expect(abs(Double(minY + maxY) / 2 / scale - host.bounds.midY) < 2,
                "the ink is centred at \((Double(minY + maxY) / 2 / scale)) of \(host.bounds.height)")
    }

    @Test func aButtonPlaysItsIconWhileThePointerIsOnIt() throws {
        let (_, button, stage) = try stagedButton(LineIcons.image("arrow.clockwise", pointSize: 12))
        let still = try #require(button.image)
        #expect(!stage.isPlaying)

        enter(.mouseEntered, stage)
        #expect(stage.isPlaying)
        #expect(stage.playing?.rawValue == "rotate-cw")
        // The still picture is put away while its motion plays, so the two don't overlap.
        #expect(button.image !== still)
        #expect(button.image?.size == still.size)

        // A button that changes its icon under the pointer plays the new one.
        let changed = try #require(LineIcons.image("xmark", pointSize: 12))
        button.image = changed
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        #expect(stage.isPlaying)
        #expect(stage.playing?.rawValue == "x")

        // Leaving lets the motion run out; taking the button away ends it at once, and the
        // button has the still picture of the icon it shows now.
        enter(.mouseExited, stage)
        stage.dismiss(force: true)
        #expect(!stage.isPlaying)
        #expect(button.image === changed)
    }

    @Test func aButtonTakenOutOfItsWindowGetsItsPictureBack() throws {
        let (window, button, stage) = try stagedButton(LineIcons.image("plus", pointSize: 12))
        let still = try #require(button.image)
        enter(.mouseEntered, stage)
        #expect(stage.isPlaying)
        button.removeFromSuperview()
        #expect(!stage.isPlaying)
        #expect(button.image === still)
    }

    @Test func anIconWithNoMotionKeepsItsPicture() throws {
        // A symbol the mapping has no icon for: the button keeps it, and nothing plays.
        let symbol = try #require(["ant", "car", "leaf"].first {
            LineIcons.icon($0) == nil && NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil
        })
        let picture = try #require(LineIcons.image(symbol, pointSize: 12))
        let (_, button, stage) = try stagedButton(picture)
        enter(.mouseEntered, stage)
        #expect(!stage.isPlaying)
        #expect(button.image === picture)

        // And a button with no picture at all stays as it is.
        let (_, empty, emptyStage) = try stagedButton(nil)
        enter(.mouseEntered, emptyStage)
        #expect(!emptyStage.isPlaying)
        #expect(empty.image == nil)
    }
}
