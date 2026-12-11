import SwiftUI

/// A dot in the ingredient's colour.
struct IngredientDot: View {
    var color: Color
    var size: CGFloat = 8
    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
    }
}

struct PillButton: View {
    var title: LocalizedStringKey
    var systemImage: String? = nil
    var tint: Color = Theme.text
    var filled = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title)
            }
            .font(.body.weight(.semibold))
            .padding(.horizontal, 16).padding(.vertical, 10)
            .foregroundStyle(filled ? Theme.onPulse : tint)
            .background(filled ? AnyShapeStyle(tint) : AnyShapeStyle(tint.opacity(0.1)), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Round icon in a soft tint, for card headers and list rows.
struct IconBadge: View {
    var systemImage: String
    var color: Color
    var size: CGFloat = 36
    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.12), in: Circle())
    }
}
