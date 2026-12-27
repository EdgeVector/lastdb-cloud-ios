import SwiftUI

@main
struct LastDBCloudApp: App {
    var body: some Scene {
        WindowGroup {
            ProofStageReportingView(.accountShellNotConfigured) {
                CloudAccountView()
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
