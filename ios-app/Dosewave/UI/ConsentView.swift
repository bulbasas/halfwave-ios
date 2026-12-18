#if ACCOUNT_SYNC
import SwiftUI

/// The consent screen after a sign-in: nothing of the journal goes to the server before the person agrees that it is
/// kept there (health data, GDPR Art. 9(2)(a); docs/web-sync-api.md "Consent to keeping the journal"). "Stay without an
/// account" signs out; the journal on this iPhone is not touched either way. Compiled only with ACCOUNT_SYNC.
struct ConsentView: View {
    @Environment(AccountService.self) private var service
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // A heading in the text, not a navigation title: the question is too long for a bar.
                    Text("Keep your journal on the server?").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text("Your journal holds information about your health: what you take, how much and when.")
                    Text("To sync it between your devices and let assistants you connect use it, Halfwave keeps it on its server. Nothing from this journal is sent there until you agree.")
                    Text("You can withdraw this consent at any time by deleting your account in Settings.")
                    Link("Privacy policy", destination: AppLanguage.current.url(for: .privacy))
                    if let message = service.message {
                        Text(message).font(.subheadline).foregroundStyle(Theme.warning)
                    }
                    VStack(spacing: 12) {
                        Button {
                            Task {
                                await service.agree()
                                if service.account?.consented == true { dismiss() }
                            }
                        } label: {
                            Text("I agree").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("consent-agree")
                        Button {
                            Task {
                                await service.signOut()
                                dismiss()
                            }
                        } label: {
                            Text("Stay without an account").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("consent-decline")
                    }
                    .padding(.top, 8)
                    .disabled(service.busy)
                }
                .padding()
        }
        .padding(.top, 8)
    }
}
#endif
