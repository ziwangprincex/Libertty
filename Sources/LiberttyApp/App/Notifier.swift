import AppKit
import UserNotifications

/// Banners for what happens in panes you're not looking at: notifications
/// programs ask for (OSC 9/777), long commands finishing, agents (OSC 7501)
/// that need you. Clicking one brings its pane forward.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    /// Bring the pane with this id forward (set by the app delegate).
    var onActivate: ((String) -> Void)?
    /// `notification-style`: banners, cards in the window in front, or both
    /// — the config's, unless set here (a unit test's notifier).
    var styleOverride: Config.NotificationStyle?
    var style: Config.NotificationStyle { styleOverride ?? ConfigStore.shared.config.notificationStyle }
    /// Show a card for this notification in the window in front; false when
    /// there's no window to show it in (set by the app delegate, or a probe).
    var onCard: ((Entry) -> Bool)?
    /// The cards about a pane go once it's been looked at, as its banners do.
    var onClear: ((String) -> Void)?

    /// UserNotifications needs a real app bundle; `swift run` builds have none.
    private let available = Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    private var authorization: Bool?
    private var pending: [UNNotificationRequest] = []
    /// The same text from the same pane within a moment is one notification
    /// (a session shown in two windows reports it twice).
    private var recent: [String: Date] = [:]
    /// Those of `recent` posted quietly (Mute Tab): the same news from a
    /// window that isn't muted (a session shown in two) still gets its banner.
    private var recentQuiet: Set<String> = []

    // (Not private: a unit test makes one of its own.)
    override init() {
        super.init()
        if available { UNUserNotificationCenter.current().delegate = self }
    }

    /// What was notified, newest first (the toolbar's inbox).
    struct Entry: Equatable {
        var title: String
        var body: String
        var pane: String
        var date: Date
    }
    private(set) var inbox: [Entry] = []
    /// Entries the inbox hasn't shown yet.
    private(set) var unread = 0
    /// Banners sent to Notification Center so far (or that would have been,
    /// run without an app bundle): what the UI probe counts.
    private(set) var posted = 0
    /// Cards shown in a window so far (`notification-style = window | both`).
    private(set) var cards = 0
    /// Times the Dock icon was asked to bounce (`bounceDock`).
    private(set) var bounces = 0
    static let inboxChanged = Notification.Name("LiberttyInboxChanged")

    func markInboxRead() {
        guard unread > 0 else { return }
        unread = 0
        NotificationCenter.default.post(name: Self.inboxChanged, object: nil)
    }

    func clearInbox() {
        inbox = []
        unread = 0
        NotificationCenter.default.post(name: Self.inboxChanged, object: nil)
    }

    /// `sound`: false when the caller plays a sound of its own for it.
    /// `quietly`: its pane's tab is muted (Mute Tab): the inbox keeps it,
    /// as read already, and no banner goes out.
    func post(title: String, body: String, pane: String, sound: Bool = true, quietly: Bool = false) {
        let key = pane + "\u{1}" + title + "\u{1}" + body
        let now = Date()
        recent = recent.filter { now.timeIntervalSince($0.value) < 2 }
        recentQuiet.formIntersection(recent.keys)
        // Said already: once, unless only quietly and now out loud (its banner, not a second entry).
        let upgrade = recent[key] != nil && recentQuiet.contains(key) && !quietly
        guard recent[key] == nil || upgrade else { return }
        recent[key] = now
        if quietly { recentQuiet.insert(key) } else { recentQuiet.remove(key) }
        let entry = Entry(title: title.isEmpty ? "Libertty" : title, body: body, pane: pane, date: now)
        if !upgrade {
            inbox.insert(entry, at: 0)
            if inbox.count > 100 { inbox.removeLast(inbox.count - 100) }
        }
        if !quietly { unread += 1 }
        NotificationCenter.default.post(name: Self.inboxChanged, object: nil)
        guard !quietly else { return }
        // A card in the window in front; with no window to show it in, a
        // banner after all. (A card makes no sound: program-status-sound does.)
        var banner = style.banners
        if style.cards {
            if onCard?(entry) == true { cards += 1 } else { banner = true }
        }
        guard banner else { return }
        posted += 1
        guard available else { return }

        let content = UNMutableNotificationContent()
        content.title = title.isEmpty ? "Libertty" : title
        content.body = body
        content.sound = sound ? .default : nil
        content.userInfo = ["pane": pane]
        content.threadIdentifier = pane
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        switch authorization {
        case true?: UNUserNotificationCenter.current().add(request)
        case false?: break
        case nil:
            // Ask once, the first time something wants to notify.
            pending.append(request)
            guard pending.count == 1 else { return }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                DispatchQueue.main.async {
                    self.authorization = granted
                    if granted { self.pending.forEach { UNUserNotificationCenter.current().add($0) } }
                    self.pending = []
                }
            }
        }
    }

    /// The Dock icon bounces once (`bell-features = attention`). A probe's
    /// app has no Dock icon: there it's only counted.
    func bounceDock() {
        bounces += 1
        if !Probe.running { NSApp.requestUserAttention(.informationalRequest) }
    }

    /// Notifications about a pane go once it's been looked at.
    func clear(pane: String) {
        onClear?(pane)
        // (Not only once this run has asked to notify: a banner from before
        // a relaunch names the same pane, and taking one away needs no permission.)
        guard available, authorization != false else { return }
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { delivered in
            let ids = delivered.filter { $0.request.content.userInfo["pane"] as? String == pane }.map(\.request.identifier)
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Libertty in front but the pane elsewhere (another tab or window): still show it.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if let pane = response.notification.request.content.userInfo["pane"] as? String {
            DispatchQueue.main.async { self.onActivate?(pane) }
        }
        completionHandler()
    }

    /// "2m 13s", "45s", "1h 2m".
    static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \((s % 3600) / 60)m"
    }
}

/// A program state's sound (`program-status-sound`): one of macOS's, by
/// name, or "" for the alert sound. Under a probe it's only noted: tests
/// make no noise.
enum StatusSound {
    private(set) static var played: [String] = []
    /// A session shown in two windows reports to each: one sound.
    private static var recent: [String: Date] = [:]

    /// The volume the last sound played at (`program-status-sound-volume`).
    private(set) static var lastVolume: Double?

    static func play(_ name: String, for pane: String, volume: Double = 1) {
        let now = Date()
        recent = recent.filter { now.timeIntervalSince($0.value) < 2 }
        let key = pane + "\u{1}" + name
        guard recent[key] == nil else { return }
        recent[key] = now
        lastVolume = volume
        if Probe.running { return played.append(name.isEmpty ? "alert" : name) }
        guard volume > 0 else { return }
        // The alert sound at full volume is macOS's own beep (at the alert
        // volume System Settings sets); quieter, it's that sound's file.
        if name.isEmpty, volume >= 1 { return NSSound.beep() }
        guard let sound = name.isEmpty ? alertSound() : NSSound(named: NSSound.Name(name))?.copy() as? NSSound else {
            return NSSound.beep()
        }
        sound.volume = Float(min(1, volume))
        sound.play()
    }

    /// The alert sound macOS is set to (System Settings ▸ Sound), as a sound
    /// that can be played at a volume of its own.
    private static func alertSound() -> NSSound? {
        let path = UserDefaults.standard.string(forKey: "com.apple.sound.beep.sound") ?? "/System/Library/Sounds/Tink.aiff"
        return NSSound(contentsOf: URL(fileURLWithPath: path), byReference: true)
    }

    /// The bell's alert sound (`bell-features = system`), each time it
    /// rings; under a probe only noted, as "bell".
    static func bell() {
        if Probe.running { return played.append("bell") }
        NSSound.beep()
    }
}
