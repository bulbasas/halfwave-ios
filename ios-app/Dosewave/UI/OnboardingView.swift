import SwiftUI

struct OnboardingView: View {
    var body: some View {
        NavigationStack { ProductChooser(date: Date(), onboarding: true).navigationBarTitleDisplayMode(.inline) }
    }
}
