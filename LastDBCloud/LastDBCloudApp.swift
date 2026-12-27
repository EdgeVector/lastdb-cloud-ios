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
        LiveAccountRootView()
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
    private enum Tab: Hashable {
        case cloud
        case apps
    }

    let state: CloudCommerceState
    let actions: CloudCommerceActions
    @State private var selectedTab: Tab

    init(state: CloudCommerceState, actions: CloudCommerceActions) {
        self.state = state
        self.actions = actions
        _selectedTab = State(
            initialValue: ProofStageReporter.appsTabRequested ? .apps : .cloud
        )
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            CloudAccountView(state: state, actions: actions)
                .tabItem { Label("Cloud", systemImage: "cloud") }
                .tag(Tab.cloud)
            CompatibleAppsView()
                .tabItem { Label("Apps", systemImage: "square.grid.2x2") }
                .tag(Tab.apps)
        }
    }
}
