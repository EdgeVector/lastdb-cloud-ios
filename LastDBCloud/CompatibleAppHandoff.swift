import Foundation

struct CompatibleAppActions {
    /// Continue through the existing Devices/LastDBDevices owner. This callback is only a
    /// presentation boundary: it creates no identity, key, grant, code, or orchestration.
    var continueManagedSetup: ((String) -> Void)?
    /// Override the system handoff for a native-app address from the verified signed catalog.
    var openSignedNativeApp: ((URL) -> Void)?
    var retry: (() -> Void)?

    static let unavailable = CompatibleAppActions()
}

enum CompatibleAppHandoff {
    static func managedSetupAction(
        for app: CompatibleApp,
        support: CompatibleAppSupport,
        continueSetup: ((String) -> Void)?
    ) -> (() -> Void)? {
        guard support == .managedViaDevices, let continueSetup else { return nil }
        return { continueSetup(app.id) }
    }

    static func nativeAppAction(
        for link: SignedNativeAppLink,
        open: @escaping (URL) -> Void
    ) -> () -> Void {
        { open(link.url) }
    }
}
