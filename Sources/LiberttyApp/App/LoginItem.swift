import Foundation
import ServiceManagement

/// Rex's Open at Login: Libertty opens when you log in to this Mac, through
/// macOS's Login Items (SMAppService). A development build is not an app
/// bundle macOS can register, so it has nothing to offer there.
enum LoginItem {
    /// Whether macOS can register this build at all.
    static var available: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    static var status: SMAppService.Status {
        available ? SMAppService.mainApp.status : .notRegistered
    }

    static var isEnabled: Bool { status == .enabled }

    /// Registers or unregisters Libertty as a login item. Returns nil on
    /// success, or why macOS said no.
    @discardableResult
    static func set(_ on: Bool) -> String? {
        guard available else { return L10n.t("Not available in development builds.") }
        let service = SMAppService.mainApp
        do {
            if on {
                // `.requiresApproval`: the user switched it off in Login
                // Items; registering again would only fail, and the row
                // sends them there instead.
                if service.status == .notRegistered || service.status == .notFound {
                    try service.register()
                }
            } else {
                if service.status != .notRegistered && service.status != .notFound {
                    try service.unregister()
                }
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Follows the config (called when it changes): registers, unregisters,
    /// or leaves it alone — a login item the user turned off in Login Items
    /// stays off. Failures are silent here; the Settings row reports them.
    static func apply(_ on: Bool) {
        guard available else { return }
        let service = SMAppService.mainApp
        if on, service.status == .notRegistered || service.status == .notFound {
            try? service.register()
        } else if !on, service.status == .enabled || service.status == .requiresApproval {
            try? service.unregister()
        }
    }

    /// Opens System Settings ▸ General ▸ Login Items & Extensions.
    static func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
