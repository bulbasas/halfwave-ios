import SwiftUI

// Shared views of the design (docs/design-18). Colours, radii and text styles come from Theme.

/// A scrolling screen of cards on the warm background.
struct CardScreen<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.gap) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Space.inset)
                .padding(.top, 4)
                .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.bg)
    }
}

/// Rounded ground with a soft shadow; an outline instead of a guess when the person asked for more contrast.
private struct CardGround: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    var radius: CGFloat
    var color: Color
    var shadow: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background { shape.fill(color).shadow(color: shadow ? Theme.shadow : .clear, radius: 12, y: 6) }
            .overlay { if contrast == .increased { shape.strokeBorder(Theme.line) } }
    }
}

extension View {
    func cardGround(_ color: Color = Theme.card, radius: CGFloat = Theme.Radius.card, shadow: Bool = true) -> some View {
        modifier(CardGround(radius: radius, color: color, shadow: shadow))
    }

    func card() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding(Theme.Space.inset).cardGround()
    }

    /// Lists and forms on the same ground as the card screens.
    func warmList() -> some View {
        scrollContentBackground(.hidden).background(Theme.bg).listSectionSpacing(Theme.Space.gap)
    }

    /// A number or text field on a card.
    func inputField() -> some View {
        padding(.horizontal, 14).frame(minHeight: 48)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
    }
}

struct SectionHeader<Accessory: View>: View {
    var title: LocalizedStringKey
    @ViewBuilder var accessory: Accessory

    init(_ title: LocalizedStringKey, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.accessory = accessory()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(Theme.Style.section).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            accessory
        }
        .padding(.horizontal, 4).padding(.top, 6)
    }
}

extension SectionHeader where Accessory == EmptyView {
    init(_ title: LocalizedStringKey) { self.init(title) { EmptyView() } }
}

/// A short status in a colour pair. Wraps at large text sizes, so it is a rounded rectangle and not a capsule.
struct Pill: View {
    var text: String
    var tint = SubstanceTint.neutral
    var identifier = ""

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "circle.fill").font(.system(size: 7)).accessibilityHidden(true)
            Text(text).font(Theme.Style.label).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(identifier)
        }
        .foregroundStyle(tint.ink)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(tint.soft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// One choice among several, such as a portion, a time or a library filter.
struct Chip: View {
    var text: String
    var systemImage: String? = nil
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage { Image(systemName: systemImage).font(.footnote.weight(.semibold)).accessibilityHidden(true) }
                Text(text).font(Theme.Style.label)
            }
            .foregroundStyle(selected ? Theme.onAccent : Theme.text)
            .padding(.horizontal, 14).frame(minHeight: 44)
            .background(selected ? Theme.accent : Theme.fill, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Places chips in a row and continues on the next one, whatever the text size.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, arrange(subviews, width: bounds.width).frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let ideal = view.sizeThatFits(.unspecified)
            let size = ideal.width > width ? view.sizeThatFits(ProposedViewSize(width: width, height: nil)) : ideal
            if x > 0, x + size.width > width { (x, y, row) = (0, y + row + spacing, 0) }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + row), frames)
    }
}

/// Pressed controls give way a little, unless motion is reduced.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Pressed(configuration: configuration) }

    private struct Pressed: View {
        @Environment(\.accessibilityReduceMotion) private var still
        var configuration: ButtonStyleConfiguration

        var body: some View {
            configuration.label
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.7 : 1)
                .scaleEffect(configuration.isPressed && !still ? 0.97 : 1)
                .animation(still ? nil : .snappy(duration: 0.18), value: configuration.isPressed)
        }
    }
}

/// The one main action of a screen.
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Filled(configuration: configuration) }

    private struct Filled: View {
        @Environment(\.isEnabled) private var enabled
        var configuration: ButtonStyleConfiguration

        var body: some View {
            configuration.label
                .font(.headline)
                .multilineTextAlignment(.center)
                .foregroundStyle(enabled ? Theme.onAccent : Theme.muted)
                .padding(.horizontal, 16).padding(.vertical, 14)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(enabled ? Theme.accent : Theme.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.8 : 1)
        }
    }
}

/// A large number the person can type into, with round minus and plus buttons.
struct NumberStepper: View {
    var label: LocalizedStringKey
    @Binding var value: String
    var step: (Int) -> Void
    @State private var taps = 0

    init(label: LocalizedStringKey, value: Binding<String>, step: @escaping (Int) -> Void) {
        self.label = label
        _value = value
        self.step = step
    }

    var body: some View {
        HStack(spacing: 12) {
            button("Decrease", symbol: "minus", direction: -1)
            TextField(label, text: $value)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.center)
                .font(.title.weight(.heavy).monospacedDigit())
                .frame(minHeight: 48)
            button("Increase", symbol: "plus", direction: 1)
        }
        .sensoryFeedback(.selection, trigger: taps)
    }

    private func button(_ title: LocalizedStringKey, symbol: String, direction: Int) -> some View {
        Button {
            step(direction)
            taps += 1
        } label: {
            Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundStyle(Theme.text)
                .frame(width: 48, height: 48).background(Theme.fill, in: Circle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(Text(title))
    }
}

/// A recorded amount in the colours of its substance.
struct AmountTile: View {
    var amount: String
    var name: String
    var tint: SubstanceTint

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(amount).font(Theme.Style.value)
            Text(name).font(.footnote.weight(.medium))
        }
        .foregroundStyle(tint.ink)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .cardGround(tint.soft, radius: Theme.Radius.control, shadow: false)
        .accessibilityElement(children: .combine)
    }
}

/// Picture, two lines and a trailing value. At accessibility sizes the value moves under the text.
struct PictureRow<Trailing: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var art: ArtView
    var title: String
    var detail: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            art
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(Theme.text)
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(Theme.muted) }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
            trailing
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

extension PictureRow where Trailing == EmptyView {
    init(art: ArtView, title: String, detail: String = "") { self.init(art: art, title: title, detail: detail) { EmptyView() } }
}

/// A line that opens another screen, for cards (lists draw their own arrow).
struct LinkRow: View {
    var title: LocalizedStringKey

    var body: some View {
        HStack {
            Text(title).foregroundStyle(Theme.accent).multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            Chevron()
        }
        .font(.body.weight(.medium))
        .frame(minHeight: 44).contentShape(Rectangle())
    }
}

struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted).accessibilityHidden(true)
    }
}

/// A warning that has to stay visible, never colour alone.
struct Notice: View {
    var text: String

    var body: some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
            .font(Theme.Style.label).foregroundStyle(Theme.danger)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 12)
            .cardGround(Theme.dangerSoft, radius: Theme.Radius.control, shadow: false)
    }
}

/// What an empty place says, with its scene when the picture exists.
struct EmptyState: View {
    var scene: String
    var text: LocalizedStringKey

    var body: some View {
        VStack(spacing: 8) {
            SceneImage(name: scene, size: 132)
            Text(text).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}

/// Round icon in a soft tint, for places without a picture.
struct IconBadge: View {
    var systemImage: String
    var tint = SubstanceTint.neutral
    var size: CGFloat = 36

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(tint.ink)
            .frame(width: size, height: size)
            .background(tint.soft, in: RoundedRectangle(cornerRadius: size * 0.34, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A dot in the colour of a substance.
struct IngredientDot: View {
    var color: Color
    var size: CGFloat = 8
    var body: some View {
        Circle().fill(color).frame(width: size, height: size).accessibilityHidden(true)
    }
}
