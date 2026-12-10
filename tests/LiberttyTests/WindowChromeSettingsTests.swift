import AppKit
import Testing
@testable import LiberttyApp

/// The window's chrome as settings shape it: the sidebar's text size, the
/// top row's three modes, notifications as cards in the window, and how
/// loud program states' sounds play.
struct WindowChromeSettingsTests {
    // MARK: sidebar-font-size

    @Test func sidebarTextSizeReads() {
        var c = Config()
        #expect(c.sidebarFontSize == 13.5)
        #expect(c.values(of: "sidebar-font-size") == ["13.5"])
        #expect(c.set("sidebar-font-size", "16") == nil && c.sidebarFontSize == 16)
        #expect(c.values(of: "sidebar-font-size") == ["16"])
        // Half points: 14.2 is 14, 14.3 is 14.5.
        #expect(c.set("sidebar-font-size", "14.2") == nil && c.sidebarFontSize == 14)
        #expect(c.set("sidebar-font-size", "14.3") == nil && c.sidebarFontSize == 14.5)
        // Kept to 10…20, as font-size keeps to its range.
        #expect(c.set("sidebar-font-size", "40") == nil && c.sidebarFontSize == 20)
        #expect(c.set("sidebar-font-size", "2") == nil && c.sidebarFontSize == 10)
        // Refused, saying what it takes; the setting stays.
        #expect(c.set("sidebar-font-size", "big")?.contains("10 to 20") == true && c.sidebarFontSize == 10)
        #expect(c.set("sidebar-font-size", "") == nil && c.sidebarFontSize == 13.5)
        #expect(Config.parse("sidebar-font-size = 15\n").0.sidebarFontSize == 15)
    }

    /// The rows' heights and gaps are whole points (a row between pixels
    /// blurs); fonts go by halves.
    @Test @MainActor func sidebarTextScales() {
        let before = SidebarText.size
        defer { SidebarText.size = before }
        SidebarText.size = SidebarText.defaultSize
        #expect(SidebarText.scale == 1)
        #expect(SidebarText.scaled(44) == 44 && SidebarText.scaled(32) == 32)
        #expect(SidebarText.row.pointSize == 13.5)
        SidebarText.size = 17
        #expect(SidebarText.scaled(44) == 55 && SidebarText.scaled(32) == 40)
        #expect(SidebarText.scaled(12.5, whole: false) == 15.5)
        #expect(SidebarText.row.pointSize == 17)
        #expect(SidebarText.secondary.pointSize == 15.5)
        SidebarText.size = 11
        #expect(SidebarText.scaled(44) == 36 && SidebarText.scaled(32) == 26)
        #expect(SidebarText.secondary.pointSize == 10)
    }

    // MARK: toolbar

    @Test func toolbarModes() {
        var c = Config()
        #expect(c.toolbar == .always)
        #expect(c.set("toolbar", "hover") == nil && c.toolbar == .hover)
        #expect(c.values(of: "toolbar") == ["hover"])
        #expect(c.set("toolbar", "Hidden") == nil && c.toolbar == .hidden)
        #expect(c.set("toolbar", "auto")?.contains("always, hover or hidden") == true && c.toolbar == .hidden)
        #expect(c.set("toolbar", "") == nil && c.toolbar == .always)
        #expect(Action("reveal_toolbar") == .revealToolbar)
        #expect(Action.revealToolbar.configString == "reveal_toolbar")
        #expect(Action.catalog.contains { $0.0 == "reveal_toolbar" })
    }

    /// A new window's size for its panes: hidden or on hover, the top row
    /// takes no room (and nothing sits over the panes' headers).
    @Test @MainActor func aWindowWithoutItsTopRowIsShorter() {
        var c = Config()
        c.tabBar = .top
        let banded = TerminalWindowController.stageExtra(c, sidebar: true, inspector: false)
        c.toolbar = .hidden
        let hidden = TerminalWindowController.stageExtra(c, sidebar: true, inspector: false)
        // The band's 46 points, for the 8 around the panes everywhere else.
        #expect(banded.height - hidden.height == WindowChrome.bandHeight - 8)
        #expect(banded.width == hidden.width)
        c.toolbar = .hover
        #expect(TerminalWindowController.stageExtra(c, sidebar: true, inspector: false) == hidden)
    }

    // MARK: notification-style, notification-position

    @Test func notificationStyleAndPosition() {
        var c = Config()
        #expect(c.notificationStyle == .system && c.notificationPosition == .topRight)
        #expect(c.values(of: "notification-style") == ["system"])
        #expect(c.values(of: "notification-position") == ["top-right"])
        #expect(c.set("notification-style", "window") == nil && c.notificationStyle == .window)
        #expect(c.set("notification-style", "both") == nil && c.notificationStyle == .both)
        #expect(c.set("notification-style", "toast")?.contains("system, window or both") == true)
        #expect(c.set("notification-position", "bottom-center") == nil && c.notificationPosition == .bottomCenter)
        #expect(c.set("notification-position", "middle") != nil && c.notificationPosition == .bottomCenter)
        #expect(c.set("notification-position", "") == nil && c.notificationPosition == .topRight)
        #expect(Config.NotificationStyle.system.banners && !Config.NotificationStyle.system.cards)
        #expect(!Config.NotificationStyle.window.banners && Config.NotificationStyle.window.cards)
        #expect(Config.NotificationStyle.both.banners && Config.NotificationStyle.both.cards)
    }

    /// System (the default): banners, no cards, as before.
    @Test func bannersByDefault() {
        let notifier = Notifier()
        notifier.styleOverride = .system
        var asked = 0
        notifier.onCard = { _ in asked += 1; return true }
        notifier.post(title: "Done: build", body: "", pane: "p")
        #expect(asked == 0 && notifier.cards == 0 && notifier.posted == 1 && notifier.inbox.count == 1)
    }

    /// Window: a card in place of the banner, kept in the inbox all the same.
    @Test func aCardInPlaceOfTheBanner() {
        let notifier = Notifier()
        notifier.styleOverride = .window
        var shown: [Notifier.Entry] = []
        notifier.onCard = { shown.append($0); return true }
        notifier.post(title: "", body: "Build finished", pane: "p")
        #expect(shown.map(\.body) == ["Build finished"])
        #expect(shown.first?.title == "Libertty" && shown.first?.pane == "p")
        #expect(notifier.cards == 1 && notifier.posted == 0)
        #expect(notifier.inbox.count == 1 && notifier.unread == 1)
    }

    /// No window to show a card in: a banner after all, not nothing.
    @Test func noWindowABanner() {
        let notifier = Notifier()
        notifier.styleOverride = .window
        notifier.onCard = { _ in false }
        notifier.post(title: "Done: build", body: "", pane: "p")
        #expect(notifier.cards == 0 && notifier.posted == 1)
        // Nobody to ask at all: the same.
        let alone = Notifier()
        alone.styleOverride = .window
        alone.post(title: "Done: build", body: "", pane: "p")
        #expect(alone.posted == 1)
    }

    @Test func bothABannerAndACard() {
        let notifier = Notifier()
        notifier.styleOverride = .both
        notifier.onCard = { _ in true }
        notifier.post(title: "Done: build", body: "", pane: "p")
        #expect(notifier.cards == 1 && notifier.posted == 1)
    }

    /// A muted tab's notification makes no card, as it makes no banner; a
    /// pane looked at takes its cards with it, as it does its banners.
    @Test func quietlyNoCardAndClearedWithThePane() {
        let notifier = Notifier()
        notifier.styleOverride = .window
        var asked = 0
        notifier.onCard = { _ in asked += 1; return true }
        notifier.post(title: "Waiting", body: "", pane: "muted", quietly: true)
        #expect(asked == 0 && notifier.cards == 0 && notifier.inbox.count == 1)
        var cleared: [String] = []
        notifier.onClear = { cleared.append($0) }
        notifier.clear(pane: "muted")
        #expect(cleared == ["muted"])
    }

    /// A card goes a lifetime after it's been in sight; not before it has.
    @Test func aCardGoesOnceSeenLongEnough() {
        let now = Date()
        #expect(!NotificationCardStack.due(seenSince: nil, now: now))
        #expect(!NotificationCardStack.due(seenSince: now.addingTimeInterval(-5.9), now: now, lifetime: 6))
        #expect(NotificationCardStack.due(seenSince: now.addingTimeInterval(-6), now: now, lifetime: 6))
    }

    @Test @MainActor func cardsStackFromTheirCorner() {
        let stack = NotificationCardStack(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        stack.region = { NSRect(x: 100, y: 40, width: 700, height: 460) }
        stack.corner = .bottomLeft
        stack.show(title: "First", body: "", pane: "a")
        stack.show(title: "Second", body: "two lines\nof body", pane: "b")
        stack.layoutSubtreeIfNeeded()
        #expect(stack.titles == ["Second", "First"])
        let newest = stack.cards[0].frame, older = stack.cards[1].frame
        // From the bottom left, the newest nearest the corner (the stack is flipped).
        #expect(newest.minX == 100 + NotificationCardStack.margin)
        #expect(newest.maxY == 500 - NotificationCardStack.margin)
        #expect(older.maxY == newest.minY - NotificationCardStack.gap)
        // Three at most: the oldest goes.
        stack.show(title: "Third", body: "", pane: "c")
        stack.show(title: "Fourth", body: "", pane: "d")
        #expect(stack.titles == ["Fourth", "Third", "Second"])
        // Its pane looked at, a card goes.
        stack.clear(pane: "c")
        #expect(stack.titles == ["Fourth", "Second"])
        // Centered along the top.
        stack.corner = .topCenter
        stack.layoutSubtreeIfNeeded()
        #expect(abs(stack.cards[0].frame.midX - 450) < 1)
        #expect(stack.cards[0].frame.minY == 40 + NotificationCardStack.margin)
    }

    // MARK: program-status-sound-volume

    @Test func soundVolumeReads() {
        var c = Config()
        #expect(c.programStatusSoundVolume == 1)
        #expect(c.values(of: "program-status-sound-volume") == ["1"])
        #expect(c.set("program-status-sound-volume", "0.25") == nil && c.programStatusSoundVolume == 0.25)
        #expect(c.values(of: "program-status-sound-volume") == ["0.25"])
        #expect(c.set("program-status-sound-volume", "40%") == nil && c.programStatusSoundVolume == 0.4)
        #expect(c.set("program-status-sound-volume", "0") == nil && c.programStatusSoundVolume == 0)
        // Out of range, or not a number: refused, the setting stays.
        #expect(c.set("program-status-sound-volume", "1.5") != nil && c.programStatusSoundVolume == 0)
        #expect(c.set("program-status-sound-volume", "150%") != nil)
        #expect(c.set("program-status-sound-volume", "loud")?.contains("40%") == true)
        #expect(c.set("program-status-sound-volume", "") == nil && c.programStatusSoundVolume == 1)
    }

    // MARK: Settings

    @Test func settingsListThem() {
        for key in ["sidebar-font-size", "toolbar", "notification-style", "notification-position", "program-status-sound-volume"] {
            #expect(SettingsRegistry.items.contains { $0.keys.contains(key) }, "\(key) isn't in Settings")
        }
        for key in ["toolbar", "sidebar-font-size", "notification-style", "notification-position"] {
            #expect(SettingPicker.named(key) != nil, "\(key) has no picker")
        }
    }
}
