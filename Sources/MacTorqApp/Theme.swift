import AppKit
import SwiftUI

/// Shared colours and card styling for the MacTorq UI.
///
/// Everything is built from SwiftUI's semantic colours plus opacity layering, so the
/// palette reads correctly in both light and dark appearance without a second set of
/// values. The accent hues double as status signals: a glance at the dashboard should
/// say whether telemetry is live, whether the bridge is connected, and which haptic
/// layers are currently doing work.
enum Theme {
    // MARK: - Brand palette

    /// Builds a colour that resolves per appearance, so the light-blue light theme and the
    /// navy dark theme (lifted from the app icon) come from one definition.
    static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    private static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    // MARK: - Driving Coach charts
    //
    // Series identity uses the first two categorical slots (blue, orange), a pair that holds
    // up under colour-vision deficiency. Gained/lost time is a blue-red diverging scale with
    // a gray "no change" midpoint, never green-red.

    static let thisLap = adaptive(light: rgb(0x2A78D6), dark: rgb(0x3987E5))
    static let referenceLap = adaptive(light: rgb(0xEB6834), dark: rgb(0xD95926))
    static let timeGained = adaptive(light: rgb(0x2A78D6), dark: rgb(0x3987E5))
    static let timeLost = adaptive(light: rgb(0xE34948), dark: rgb(0xE66767))
    static let good = Color(nsColor: rgb(0x0CA30C))
    static let critical = Color(nsColor: rgb(0xD03B3B))

    /// Sky blue in light appearance, the icon's cyan glow in dark.
    static let accent = adaptive(light: rgb(0x1E8FE1), dark: rgb(0x4CC6F2))
    static let accentSoft = adaptive(light: rgb(0x7CC4F5), dark: rgb(0x2A7FB8))

    /// Window canvas behind every tab: a pale sky wash in light, deep navy in dark.
    static let canvasTop = adaptive(light: rgb(0xEEF7FF), dark: rgb(0x0E1A2B))
    static let canvasBottom = adaptive(light: rgb(0xDCEDFC), dark: rgb(0x08111E))

    static var canvas: LinearGradient {
        LinearGradient(colors: [canvasTop, canvasBottom], startPoint: .top, endPoint: .bottom)
    }

    /// Sidebar fill, a step deeper than the canvas so the two regions separate.
    static let sidebar = adaptive(light: rgb(0xD6EAFB), dark: rgb(0x0A1524))

    /// Raised surface for cards and panels.
    static let surface = adaptive(light: rgb(0xFFFFFF, 0.92), dark: rgb(0x13243A, 0.92))
    /// Recessed well inside a card (log boxes, insight rows, meter tracks).
    static let well = adaptive(light: rgb(0xE6F2FD), dark: rgb(0x0B1729))
    static let hairline = adaptive(light: rgb(0x1E8FE1, 0.16), dark: rgb(0x4CC6F2, 0.16))
    static let shadow = adaptive(light: rgb(0x0F4C81, 0.10), dark: rgb(0x000000, 0.35))

    // MARK: - Status palette

    static let live = Color.green
    static let waiting = Color.orange
    static let offline = Color.secondary
    static let danger = Color.red
    static let bridge = Color.purple

    /// Accent for a running/idle state, used by status pills and header chrome.
    static func status(_ active: Bool) -> Color { active ? live : waiting }

    // MARK: - Signal palette

    static let steering = Color.cyan
    static let throttle = Color.green
    static let brake = Color.red
    static let clutch = Color.yellow

    /// Per-layer colour for the 9-layer haptics breakdown, so each bar is
    /// identifiable without reading its label.
    static func hapticLayer(_ index: Int) -> Color {
        let palette: [Color] = [
            .purple,   // DirectInput bridge
            .cyan,     // Telemetry SAT
            .teal,     // Conditioning
            .orange,   // Kerbs
            .brown,    // Road texture
            .green,    // Off-track
            .red,      // ABS pulse
            .yellow,   // Traction slip
            .pink,     // Wheel lock
            .indigo,   // Gear shift
            .mint,     // Impacts
            .blue,     // Engine RPM
        ]
        return palette[index % palette.count]
    }

    /// Green below 70%, amber to 90%, red above — the usual headroom convention.
    static func load(_ fraction: Double) -> Color {
        switch fraction {
        case ..<0.7: live
        case ..<0.9: waiting
        default: danger
        }
    }

    // MARK: - Surfaces

    /// Card fill: the raised surface with a faint wash of the card's accent in the
    /// trailing corner, so cards separate from the canvas without hard borders.
    static func cardFill(_ accent: Color) -> LinearGradient {
        LinearGradient(
            colors: [surface, surface, accent.opacity(0.09)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static func cardStroke(_ accent: Color) -> Color { accent.opacity(0.22) }
}

/// Rounded card with a tinted gradient fill, a matching hairline border and a soft
/// drop shadow that lifts it off the canvas.
struct CardBackground: ViewModifier {
    var accent: Color
    var cornerRadius: CGFloat = 14
    var padding: CGFloat = 14

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Theme.cardFill(accent))
                    .shadow(color: Theme.shadow, radius: 10, x: 0, y: 4)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Theme.cardStroke(accent), lineWidth: 1)
            )
    }
}

extension View {
    /// Applies the standard MacTorq card treatment with `accent` as its tint.
    func card(accent: Color) -> some View {
        modifier(CardBackground(accent: accent))
    }

    /// A neutral card for panels whose content brings its own padding.
    func surfaceCard() -> some View {
        modifier(CardBackground(accent: Theme.accent, padding: 0))
    }

    /// Recessed well used inside cards for logs and list rows.
    func well(cornerRadius: CGFloat = 10) -> some View {
        background(Theme.well, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Large page title with a subtitle, shared by every tab so the app reads as one product.
struct PageHeader<Trailing: View>: View {
    var title: String
    var subtitle: String
    var symbol: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(LinearGradient(
                            colors: [Theme.accentSoft, Theme.accent],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                        .shadow(color: Theme.accent.opacity(0.35), radius: 6, y: 3)
                )
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            trailing()
        }
    }
}

extension PageHeader where Trailing == EmptyView {
    init(title: String, subtitle: String, symbol: String) {
        self.init(title: title, subtitle: subtitle, symbol: symbol) { EmptyView() }
    }
}

/// Status chip with a filled indicator dot, used for the telemetry and bridge readouts.
struct StatusPill: View {
    var title: String
    var active: Bool
    var activeText: String
    var idleText: String
    /// Hue used when `active`; the inactive state always falls back to amber.
    var accent: Color = Theme.live

    var body: some View {
        let tint = active ? accent : Theme.waiting
        return HStack(spacing: 6) {
            Circle()
                .fill(tint)
                .frame(width: 8, height: 8)
                .overlay(
                    Circle()
                        .stroke(tint.opacity(0.35), lineWidth: 4)
                        .scaleEffect(active ? 1.6 : 1.0)
                )
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(active ? activeText : idleText)
                .font(.caption.bold())
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule().fill(tint.opacity(0.14))
        )
        .overlay(
            Capsule().stroke(tint.opacity(0.4), lineWidth: 1)
        )
        .animation(.easeInOut(duration: 0.25), value: active)
    }
}
