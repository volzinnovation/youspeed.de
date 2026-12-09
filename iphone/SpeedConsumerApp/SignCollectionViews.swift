import SwiftUI
import UIKit

enum SignCollectionText {
    static func text(_ en: String, _ de: String) -> String { Locale.current.language.languageCode?.identifier == "de" ? de : en }
    static var title: String { NSLocalizedString("sign_collection.title", comment: "") }
}
struct SignCollectionConsentModifier: ViewModifier {
    @ObservedObject var collection: SignCollectionCoordinator
    @State private var remember = false
    private func decide(_ granted: Bool) {
        collection.decide(granted: granted, dontAskAgain: remember)
    }
    private func dismiss() { collection.dismissConsent() }
    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { collection.consentPresented }, set: { if !$0 { dismiss() } })) {
            NavigationStack {
                Form {
                    Text("sign_collection.consent")
                    Toggle(NSLocalizedString("sign_collection.dont_ask_again", comment: ""), isOn: $remember)
                    Button(NSLocalizedString("sign_collection.allow", comment: "")) { decide(true) }
                    Button(NSLocalizedString("sign_collection.decline", comment: "")) { decide(false) }
                }.navigationTitle(SignCollectionText.title)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(NSLocalizedString("common.close", comment: "")) { dismiss() } } }
            }.onAppear { remember = false }
        }
    }
}
struct SignCollectionSettingsSection: View {
    @ObservedObject var collection: SignCollectionCoordinator
    @State private var confirmDeletion = false
    @State private var showSharingHelp = false
    var body: some View {
        Section {
            Toggle(SignCollectionText.title, isOn: Binding(get: { collection.enabled }, set: collection.setEnabled))
            if ["local_operation_failed", "storage_unavailable"].contains(collection.status) {
                Text(NSLocalizedString("sign_collection.operation_failed", comment: "")).foregroundStyle(.red)
            }
            Text(collection.authorized ? NSLocalizedString("sign_collection.authorized", comment: "") : NSLocalizedString("sign_collection.authorization_needed", comment: ""))
                .font(.footnote).foregroundStyle(.secondary)
            Text(NSLocalizedString("sign_collection.offline_queue", comment: ""))
                .font(.footnote).foregroundStyle(.secondary)
            Button(NSLocalizedString("sign_collection.delete", comment: ""), role: .destructive) { confirmDeletion = true }
            ForEach(Array(collection.deletions.enumerated()), id: \.offset) { index, phases in
                Text(index == collection.deletions.count - 1 ? NSLocalizedString("sign_collection.latest_deletion", comment: "") : NSLocalizedString("sign_collection.earlier_deletion", comment: "")).fontWeight(.semibold)
                Label(NSLocalizedString("sign_collection.active_data_removed", comment: ""), systemImage: phases["active_data_removed"] == true ? "checkmark.circle" : "clock")
                Label(NSLocalizedString("sign_collection.archives_purged", comment: ""), systemImage: phases["archives_purged"] == true ? "checkmark.circle" : "clock")
                Label(NSLocalizedString("sign_collection.backup_expired", comment: ""), systemImage: phases["backup_expiry_complete"] == true ? "checkmark.circle" : "clock")
            }.font(.footnote)
        } header: {
            HStack(spacing: 4) {
                Text(SignCollectionText.title)
                    .accessibilityAddTraits(.isHeader)
                Button {
                    showSharingHelp = true
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.body)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel(Text("sign_collection.help"))
                .accessibilityIdentifier("settings.signCollection.help")
            }
        }
        .alert(SignCollectionText.title, isPresented: $showSharingHelp) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("sign_collection.crop_disclosure")
        }
        .confirmationDialog(NSLocalizedString("sign_collection.delete_title", comment: ""), isPresented: $confirmDeletion, titleVisibility: .visible) {
            Button(NSLocalizedString("sign_collection.delete", comment: ""), role: .destructive) { collection.deleteObservations() }
        } message: { Text(NSLocalizedString("sign_collection.delete_body", comment: "")) }
    }
}
