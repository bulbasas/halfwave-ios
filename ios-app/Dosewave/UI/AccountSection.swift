#if ACCOUNT_SYNC
import SwiftUI

/// Settings → Account: optional sign-in with Apple or Google, sign-out and deletion of the account (compiled only with ACCOUNT_SYNC).
struct AccountSection: View {
    @State private var service = AccountService()
    @State private var confirmingDelete = false

    var body: some View {
        Section {
            if service.signedIn {
                Text(service.account?.email ?? String(localized: "Signed in"))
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
            if let message = service.message { Text(message).font(.subheadline).foregroundStyle(Theme.amber) }
        } header: { Text("Account") } footer: {
            Text(service.signedIn ? "Deleting the account removes what is stored on the server. The journal on this iPhone stays."
                                  : "Optional. Your journal stays on this iPhone either way.")
        }
        .disabled(service.busy)
        .task { await service.refresh() }
    }
}
#endif
