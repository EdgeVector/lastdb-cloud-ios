import Foundation

enum ProofStage: String {
    case accountShellNotConfigured = "account_shell_not_configured"
}

enum ProofStageReporter {
    private static let launchArgument = "--proof-stage-reporting"
    static let preferenceKey = "proofStage"

    static func reportAppearanceIfRequested(_ stage: ProofStage) {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains(launchArgument) else { return }
        UserDefaults.standard.set(stage.rawValue, forKey: preferenceKey)
        #endif
    }
}
