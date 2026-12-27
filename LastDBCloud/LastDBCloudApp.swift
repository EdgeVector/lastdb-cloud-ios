import Foundation
import SwiftUI

@main
struct LastDBCloudApp: App {
    var body: some Scene {
        WindowGroup {
            LastDBCloudRootView()
        }
    }
}

private struct LastDBCloudRootView: View {
    var body: some View {
        if Self.proofStageReportingRequested {
            ProofStageReportingView(.accountShellNotConfigured) {
                AccountTabs(state: .notConfigured, actions: .unavailable)
            }
        } else {
            LiveAccountRootView()
        }
    }

    private static var proofStageReportingRequested: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--proof-stage-reporting")
        #else
        false
        #endif
    }
}

private struct LiveAccountRootView: View {
    @StateObject private var account = CloudAccountModel(
        commerce: .unconfigured()
    )

    var body: some View {
        AccountTabs(state: account.state, actions: account.actions)
    }
}

private struct AccountTabs: View {
    let state: CloudCommerceState
    let actions: CloudCommerceActions

    var body: some View {
        TabView {
            CloudAccountView(state: state, actions: actions)
                .tabItem { Label("Cloud", systemImage: "cloud") }
            CompatibleAppsView()
                .tabItem { Label("Apps", systemImage: "square.grid.2x2") }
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
