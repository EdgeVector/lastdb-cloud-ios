import Foundation
import SwiftUI

enum ProofStage: String {
    case accountNotConnected = "account_not_connected"
    case storeKitUnconfigured = "storekit_unconfigured"
    case catalogNotConfigured = "catalog_not_configured"
    case directSyncUnconfigured = "direct_sync_unconfigured"
}

enum ProofStageReporter {
    private static let launchArgument = "--proof-stage-reporting"
    private static let appsTabArgument = "--proof-selected-tab=apps"
    private static let syncTabArgument = "--proof-selected-tab=sync"
    static let preferenceKey = "proofStages"

    static var appsTabRequested: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains(launchArgument) && arguments.contains(appsTabArgument)
        #else
        return false
        #endif
    }

    static var syncTabRequested: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains(launchArgument) && arguments.contains(syncTabArgument)
        #else
        return false
        #endif
    }

    static func reportAppearanceIfRequested(_ stage: ProofStage) {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains(launchArgument) else { return }
        var stages = Set(UserDefaults.standard.stringArray(forKey: preferenceKey) ?? [])
        stages.insert(stage.rawValue)
        UserDefaults.standard.set(stages.sorted(), forKey: preferenceKey)
        #endif
    }
}

private struct ProofStageAppearanceModifier: ViewModifier {
    let stage: ProofStage

    func body(content: Content) -> some View {
        content.onAppear {
            ProofStageReporter.reportAppearanceIfRequested(stage)
        }
    }
}

extension View {
    func reportProofStageOnAppearance(_ stage: ProofStage) -> some View {
        modifier(ProofStageAppearanceModifier(stage: stage))
    }
}
