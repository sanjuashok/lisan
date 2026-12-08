import SwiftUI

struct MaterialPalette: DynamicProperty {
    @Environment(\.colorScheme) private var colorScheme

    var surface: Color { tone(0xF7FAF4, 0x141A15) }
    var navigation: Color { tone(0xEAF0E7, 0x1B241D) }
    var card: Color { tone(0xE7EFE4, 0x242F27) }
    var container: Color { tone(0xD5E6D3, 0x314938) }
    var onContainer: Color { tone(0x223C2B, 0xD5E9D7) }
    var primary: Color { tone(0x3C644B, 0xA5D2B0) }
    var onPrimary: Color { tone(0xFFFFFF, 0x163923) }
    var text: Color { tone(0x191F1A, 0xE3EBE2) }
    var secondary: Color { tone(0x44534A, 0xBBC9BE) }
    var outline: Color { tone(0x718176, 0x899B8F) }
    var divider: Color { tone(0xCFD9CE, 0x3D4B41) }
    var error: Color { tone(0xA3382C, 0xFFB4A9) }

    private func tone(_ light: UInt32, _ dark: UInt32) -> Color {
        let rgb = colorScheme == .dark ? dark : light
        return Color(red: Double((rgb >> 16) & 255) / 255,
                     green: Double((rgb >> 8) & 255) / 255,
                     blue: Double(rgb & 255) / 255)
    }
}

struct MaterialButtonStyle: ButtonStyle {
    var filled: Bool
    @Environment(\.isEnabled) private var isEnabled
    private var colors = MaterialPalette()

    init(filled: Bool = false) {
        self.filled = filled
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(filled ? colors.onPrimary : colors.primary)
            .padding(.horizontal, 14)
            .frame(minHeight: 32)
            .background(filled ? colors.primary : colors.surface, in: Capsule())
            .overlay { Capsule().strokeBorder(filled ? .clear : colors.outline) }
            .overlay { Capsule().fill(colors.text.opacity(configuration.isPressed ? 0.10 : 0)) }
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.45)
    }
}

struct MaterialIconButtonStyle: ButtonStyle {
    private var colors = MaterialPalette()
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .frame(width: 32, height: 32)
            .background(colors.primary.opacity(configuration.isPressed ? 0.16 : hovering ? 0.08 : 0), in: Circle())
            .contentShape(Circle())
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hovering = $0 }
    }
}

struct MaterialSwitchStyle: ToggleStyle {
    private var colors = MaterialPalette()
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 12) {
                configuration.label
                    .foregroundStyle(colors.text)
                Spacer(minLength: 8)
                Capsule()
                    .fill(configuration.isOn ? colors.primary : colors.navigation)
                    .overlay { Capsule().strokeBorder(configuration.isOn ? .clear : colors.outline, lineWidth: 2) }
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle()
                            .fill(configuration.isOn ? colors.onPrimary : colors.outline)
                            .frame(width: configuration.isOn ? 18 : 12)
                            .padding(.horizontal, configuration.isOn ? 4 : 6)
                    }
                    .frame(width: 42, height: 26)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 32)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
        }
    }
}

struct MaterialBrandMark: View {
    var size: CGFloat
    private var colors = MaterialPalette()

    init(size: CGFloat) {
        self.size = size
    }

    var body: some View {
        Image(nsImage: BrandIcon.menuBarImage())
            .resizable()
            .scaledToFit()
            .frame(width: size * 0.63, height: size * 0.63)
            .foregroundStyle(colors.onPrimary)
            .frame(width: size, height: size)
            .background(colors.primary, in: RoundedRectangle(cornerRadius: size * 0.27))
            .accessibilityHidden(true)
    }
}

struct MaterialField: ViewModifier {
    var focused: Bool
    private var colors = MaterialPalette()

    init(focused: Bool) {
        self.focused = focused
    }

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(colors.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(focused ? colors.primary : colors.outline, lineWidth: focused ? 2 : 1)
                    .allowsHitTesting(false)
            }
    }
}

struct MaterialSettingsCard<Content: View>: View {
    var title: String?
    var content: Content
    private var colors = MaterialPalette()

    init(title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title).font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(colors.onContainer)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 12) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(18)
        .background(colors.card, in: RoundedRectangle(cornerRadius: 16))
    }
}
