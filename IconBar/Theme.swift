import AppKit
import SwiftUI

enum IBTheme {
    // 近乎白的浅灰底，侧栏略深。主色只用于操作按钮与状态。
    static let page = Color(red: 0.973, green: 0.973, blue: 0.961)       // #f8f8f5
    static let pageMint = Color(red: 0.953, green: 0.973, blue: 0.965)
    static let sidebar = Color(red: 0.937, green: 0.937, blue: 0.929)     // #efefed
    static let card = Color.white
    static let border = Color(red: 0.886, green: 0.886, blue: 0.875)      // #e2e2df
    static let hairline = Color(red: 0.90, green: 0.90, blue: 0.89)
    static let ink = Color(red: 0.110, green: 0.110, blue: 0.102)         // #1c1c1a
    static let inkSecondary = Color(red: 0.420, green: 0.420, blue: 0.400)
    static let inkTertiary = Color(red: 0.56, green: 0.56, blue: 0.54)
    static let navSelected = Color(red: 0.863, green: 0.863, blue: 0.851)
    static let primary = Color(red: 0.000, green: 0.478, blue: 1.000)
    static let primaryPressed = Color(red: 0.000, green: 0.400, blue: 0.88)
    static let warning = Color(red: 0.85, green: 0.45, blue: 0.10)
    static let ok = Color(red: 0.20, green: 0.62, blue: 0.33)

    static let title = Font.system(size: 22, weight: .semibold)
    static let cardTitle = Font.system(size: 16, weight: .semibold)
    static let body = Font.system(size: 13.5, weight: .regular)
    static let section = Font.system(size: 11, weight: .medium)
    static let caption = Font.system(size: 12, weight: .regular)
    static let control = Font.system(size: 13, weight: .regular)

    static let sidebarWidth: CGFloat = 176
    static let cardRadius: CGFloat = 16
    static let innerRadius: CGFloat = 10
    static let panelRadius: CGFloat = 20

    static var windowBackgroundNSColor: NSColor {
        NSColor(calibratedRed: 0.973, green: 0.973, blue: 0.961, alpha: 1)
    }
}

struct SoftCard: ViewModifier {
    var padding: CGFloat = 18
    var radius: CGFloat = IBTheme.cardRadius

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(IBTheme.card)
                    .shadow(color: Color.black.opacity(0.05), radius: 10, y: 3)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(IBTheme.border, lineWidth: 1)
            )
    }
}

extension View {
    func softCard(padding: CGFloat = 18, radius: CGFloat = IBTheme.cardRadius) -> some View {
        modifier(SoftCard(padding: padding, radius: radius))
    }
}

struct PrimaryButton: View {
    let title: String
    var enabled: Bool = true
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(enabled ? IBTheme.primary : IBTheme.primary.opacity(0.38))
                )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

struct SecondaryButton: View {
    let title: String
    var systemImage: String? = nil
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                }
                Text(title)
            }
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(IBTheme.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(IBTheme.border, lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
    }
}

struct MonoToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: 12) {
            configuration.label
            Spacer(minLength: 8)
            Button {
                configuration.isOn.toggle()
            } label: {
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(configuration.isOn ? IBTheme.primary : Color(red: 0.82, green: 0.82, blue: 0.80))
                    Circle()
                        .fill(Color.white)
                        .shadow(color: Color.black.opacity(0.12), radius: 1, y: 1)
                        .padding(2)
                        .frame(width: 22, height: 22)
                }
                .frame(width: 42, height: 24)
            }
            .buttonStyle(.plain)
        }
    }
}

struct MonoProgressBar: View {
    var value: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.black.opacity(0.08))
                Capsule()
                    .fill(IBTheme.ink.opacity(0.85))
                    .frame(width: max(4, geo.size.width * min(max(value, 0), 1)))
            }
        }
        .frame(height: 4)
    }
}

struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text)
            .font(IBTheme.section)
            .tracking(1.0)
            .foregroundStyle(IBTheme.inkTertiary)
            .textCase(.uppercase)
    }
}

struct StatusDot: View {
    var color: Color
    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 7, height: 7)
    }
}

struct SettingsWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { configure(view) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { configure(view) }
    }

    private func configure(_ view: NSView) {
        guard let window = view.window else { return }
        window.title = "设置"
        window.titleVisibility = .visible
        window.titlebarAppearsTransparent = false
        window.isMovableByWindowBackground = true
        window.backgroundColor = IBTheme.windowBackgroundNSColor
        window.minSize = NSSize(width: 680, height: 560)
    }
}


struct ChipFlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal: proposal, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height),
            subviews: subviews
        )
        for index in subviews.indices {
            let size = result.sizes[index]
            let origin = result.origins[index]
            subviews[index].place(
                at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                proposal: ProposedViewSize(size)
            )
        }
    }

    private func arrange(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, origins: [CGPoint], sizes: [CGSize]) {
        let maxWidth = proposal.width ?? .infinity
        var origins: [CGPoint] = []
        var sizes: [CGSize] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if maxWidth.isFinite, x > 0, x + size.width > maxWidth {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            sizes.append(size)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            maxX = max(maxX, x - spacing)
        }
        let height = subviews.isEmpty ? 0 : y + lineHeight
        let width = maxWidth.isFinite ? maxWidth : maxX
        return (CGSize(width: width, height: height), origins, sizes)
    }
}
