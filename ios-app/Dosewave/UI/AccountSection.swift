#if ACCOUNT_SYNC
import SwiftUI

/// Settings → Account: optional sign-in with Apple or Google, journal sync status, sign-out and deletion of the account
/// (compiled only with ACCOUNT_SYNC).
struct AccountSection: View {
    @Environment(AccountService.self) private var service
    @State private var confirmingDelete = false
    /// The consent screen (ConsentView): opens by itself when sync waits for the consent; swiped away, it comes back
    /// from the "Review" button.
    @State private var askingConsent = false

    var body: some View {
        Section {
            if service.signedIn {
                Text(service.account?.email ?? String(localized: "Signed in"))
                syncStatus
                Button("Sign out") { Task { await service.signOut() } }
                Button("Delete account", role: .destructive) { confirmingDelete = true }
                    .confirmationDialog("Delete the account and every record on the server? This cannot be undone.", isPresented: $confirmingDelete, titleVisibility: .visible) {
                        Button("Delete account", role: .destructive) { Task { await service.deleteAccount() } }
                        Button("Cancel", role: .cancel) {}
                    }
            } else {
                Button("Sign in with Apple") { Task { await service.signInWithApple() } }
                Button("Continue with Google") { Task { await service.signInWithGoogle() } }
            }
            if let message = service.message { Text(message).font(.subheadline).foregroundStyle(Theme.warning) }
        } header: { Text("Account") } footer: {
            Text(service.signedIn ? "Deleting the account removes what is stored on the server. The journal on this iPhone stays."
                                  : "Optional. Your journal stays on this iPhone either way.")
        }
        .listRowBackground(Theme.card)
        .disabled(service.busy)
        .task { await service.refresh() }
        .onChange(of: service.sync, initial: true) { _, status in
            if status == .consent { askingConsent = true }
        }
        .sheet(isPresented: $askingConsent) { ConsentView() }
    }

    /// One line about journal sync, or the first-sign-in question.
    @ViewBuilder private var syncStatus: some View {
        switch service.sync {
        case .off:
            EmptyView()
        case .syncing:
            Text("Syncing…").foregroundStyle(.secondary)
        case .synced(let date):
            LabeledContent("Last synced", value: date.formatted(date: .abbreviated, time: .shortened))
        case .consent:
            Text("Not saved to the server until you agree").font(.subheadline).foregroundStyle(.secondary)
            Button("Review") { askingConsent = true }
        case .choice(let otherAccount):
            if otherAccount {
                Text("This iPhone's journal was last synced with another account. Combine it with this account, or replace it with this account's journal?")
                    .font(.subheadline)
            } else {
                Text("This iPhone and your account both have journal entries. Combine them? Entries that differ keep the account version.")
                    .font(.subheadline)
            }
            Button("Combine") { Task { await service.syncNow(choice: .combine) } }
            if otherAccount {
                Button("Replace the journal on this iPhone with the account's", role: .destructive) {
                    Task { await service.syncNow(choice: .replace) }
                }
            }
        case .failed(let reason):
            Text(reason).font(.subheadline).foregroundStyle(Theme.warning)
        }
        if let notice = service.syncNotice { Text(notice).font(.subheadline).foregroundStyle(.secondary) }
    }
}
#endif
