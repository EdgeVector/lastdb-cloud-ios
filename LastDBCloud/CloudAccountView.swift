import SwiftUI

struct CloudAccountView: View {
    var body: some View {
        NavigationStack {
            List {
                Section {
                    StatusRow(
                        title: "Account",
                        detail: "Not configured",
                        systemImage: "person.crop.circle"
                    )
                    StatusRow(
                        title: "Subscription",
                        detail: "Not configured",
                        systemImage: "creditcard"
                    )
                } header: {
                    Text("Cloud status")
                } footer: {
                    Text("Cloud account and subscription support are not available in this version.")
                }

                Section("About") {
                    LabeledContent("App", value: "LastDB Cloud")
                    LabeledContent("Access", value: "No cloud access")
                }
            }
            .navigationTitle("LastDB Cloud")
        }
    }
}

private struct StatusRow: View {
    let title: String
    let detail: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(detail)")
    }
}

#Preview {
    CloudAccountView()
}
