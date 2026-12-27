import SwiftUI

@main
struct LastDBCloudApp: App {
    @StateObject private var account = CloudAccountModel()

    var body: some Scene {
        WindowGroup {
            ProofStageReportingView(.accountShellNotConfigured) {
                TabView {
                    CloudAccountView(state: account.state, actions: account.actions)
                        .tabItem { Label("Cloud", systemImage: "cloud") }
                    CompatibleAppsView()
                        .tabItem { Label("Apps", systemImage: "square.grid.2x2") }
                }
            }
        }
    }
}

private struct ProofStageReportingView<Content: View>: View {
    private let stage: ProofStage
    private let content: Content

    init(_ stage: ProofStage, @ViewBuilder content: () -> Content) {
        self.stage = stage
        self.content = content()
    }

    var body: some View {
        content
            .onAppear {
                ProofStageReporter.reportAppearanceIfRequested(stage)
            }
    }
}
