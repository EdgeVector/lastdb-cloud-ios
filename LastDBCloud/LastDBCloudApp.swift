import SwiftUI

@main
struct LastDBCloudApp: App {
    init() {
        ProofStageReporter.reportIfRequested(.accountShellNotConfigured)
    }

    var body: some Scene {
        WindowGroup {
            CloudAccountView()
        }
    }
}
