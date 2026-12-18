import SwiftUI

/* Soft, borderless surface shared by every block in the popover. */
struct PopoverSurface: ViewModifier {
    func body(content: Content) -> some View {
        content.background(
            Color.primary.opacity(PopoverMetrics.surfaceOpacity),
            in: RoundedRectangle(cornerRadius: PopoverMetrics.cornerRadius, style: .continuous)
        )
    }
}

extension View {
    func popoverSurface() -> some View {
        modifier(PopoverSurface())
    }
}

/* What a setting row shows: a symbol, the current value and a trailing hint.
   `level` (0...1) tints the row from the leading edge, which is how the
   microphone row shows that audio is coming in. */
struct SettingRowLabel<Trailing: View>: View {
    let systemImage: String
    let value: String
    var isPlaceholder = false
    var level: Double = 0
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: PopoverMetrics.symbolWidth)

            Text(value)
                .fontWeight(.medium)
                .foregroundStyle(isPlaceholder ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 8)

            trailing
        }
        .padding(.horizontal, PopoverMetrics.rowHorizontalPadding)
        .frame(maxWidth: .infinity, minHeight: PopoverMetrics.rowHeight)
        .background {
            GeometryReader { proxy in
                Rectangle()
                    .fill(Color.green.opacity(0.28))
                    .frame(width: proxy.size.width * clampedLevel)
                    .animation(.linear(duration: 0.1), value: clampedLevel)
            }
        }
        .background(Color.primary.opacity(PopoverMetrics.surfaceOpacity))
        .clipShape(RoundedRectangle(cornerRadius: PopoverMetrics.cornerRadius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: PopoverMetrics.cornerRadius, style: .continuous))
    }

    private var clampedLevel: Double {
        min(max(level, 0), 1)
    }
}

/* A setting row that opens a menu of choices when clicked anywhere on it. */
struct SettingMenuRow<MenuContent: View>: View {
    let title: String
    let systemImage: String
    let value: String
    var isPlaceholder = false
    var level: Double = 0
    @ViewBuilder var menu: MenuContent

    var body: some View {
        Menu {
            menu
        } label: {
            SettingRowLabel(systemImage: systemImage, value: value, isPlaceholder: isPlaceholder, level: level) {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }
}

/* Full-width action button. The prominent variant is the popover's primary action. */
struct PopoverButtonStyle: ButtonStyle {
    enum Kind {
        case prominent
        case secondary
    }

    var kind: Kind = .secondary
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.semibold)
            .foregroundStyle(kind == .prominent ? Color.white : Color.primary)
            .frame(maxWidth: .infinity, minHeight: PopoverMetrics.buttonHeight)
            .background(background, in: RoundedRectangle(cornerRadius: PopoverMetrics.cornerRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: PopoverMetrics.cornerRadius, style: .continuous))
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
    }

    private var background: Color {
        switch kind {
        case .prominent: return .red
        case .secondary: return Color.primary.opacity(PopoverMetrics.surfaceOpacity * 1.6)
        }
    }
}

/* Icon plus message, used for transient states such as saved, uploaded or failed. */
struct PopoverStatusNote: View {
    let systemImage: String
    let tint: Color
    let message: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .accessibilityHidden(true)

            Text(message)
                .font(.callout)
                .lineLimit(6)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            Spacer(minLength: 0)
        }
    }
}

/* Horizontal audio level bar. `level` is expected in 0...1. */
struct AudioLevelMeter: View {
    let level: Double
    let tint: Color
    let accessibilityLabel: String

    var body: some View {
        GeometryReader { proxy in
            Capsule()
                .fill(Color.primary.opacity(0.1))
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(tint)
                        .frame(width: proxy.size.width * clampedLevel)
                        .animation(.linear(duration: 0.1), value: clampedLevel)
                }
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue("\(Int(clampedLevel * 100)) percent")
    }

    private var clampedLevel: Double {
        min(max(level, 0), 1)
    }
}

enum PopoverMetrics {
    static let width: CGFloat = 320
    static let padding: CGFloat = 14
    static let sectionSpacing: CGFloat = 12
    static let rowSpacing: CGFloat = 6
    static let rowHeight: CGFloat = 40
    static let buttonHeight: CGFloat = 42
    static let rowHorizontalPadding: CGFloat = 12
    static let symbolWidth: CGFloat = 20
    static let cornerRadius: CGFloat = 12
    static let surfaceOpacity: Double = 0.06
}
