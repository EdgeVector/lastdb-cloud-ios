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

struct LiveAccountRootView: View {
    @StateObject private var account = CloudAccountModel(
        commerce: .unconfigured()
    )
    @StateObject private var catalog: CompatibleAppCatalogModel

    init(catalogSource: CompatibleAppCatalogSource? = nil) {
        _catalog = StateObject(wrappedValue: CompatibleAppCatalogModel(source: catalogSource))
    }

    var body: some View {
        AccountTabs(
            state: account.state,
            actions: account.actions,
            databaseSync: .unconfigured,
            catalogState: catalog.state,
            catalogActions: catalog.actions
        )
        .task { await catalog.load() }
    }
}

private struct AccountTabs: View {
    private enum Tab: Hashable {
        case cloud
        case sync
        case apps
    }

    let state: CloudCommerceState
    let actions: CloudCommerceActions
    let databaseSync: DatabaseSyncState
    let catalogState: CompatibleAppCatalogState
    let catalogActions: CompatibleAppActions
    @State private var selectedTab: Tab

    init(
        state: CloudCommerceState,
        actions: CloudCommerceActions,
        databaseSync: DatabaseSyncState,
        catalogState: CompatibleAppCatalogState,
        catalogActions: CompatibleAppActions
    ) {
        self.state = state
        self.actions = actions
        self.databaseSync = databaseSync
        self.catalogState = catalogState
        self.catalogActions = catalogActions
        _selectedTab = State(
            initialValue: ProofStageReporter.syncTabRequested
                ? .sync
                : (ProofStageReporter.appsTabRequested ? .apps : .cloud)
        )
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            CloudAccountView(state: state, actions: actions)
                .tabItem { Label("Cloud", systemImage: "cloud") }
                .tag(Tab.cloud)
            DatabaseSyncView(state: databaseSync)
                .tabItem { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }
                .tag(Tab.sync)
            CompatibleAppsView(state: catalogState, actions: catalogActions)
                .tabItem { Label("Apps", systemImage: "square.grid.2x2") }
                .tag(Tab.apps)
        }
    }
}
