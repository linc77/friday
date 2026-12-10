import SwiftUI

enum FridayChatBackground: String, CaseIterable, Identifiable, Sendable {
    case morningMist
    case clearSky
    case warmSun
    case mintBreeze
    case lavender
    case none

    var id: String { rawValue }

    var title: String {
        switch self {
        case .morningMist: "晨雾"
        case .clearSky: "晴空"
        case .warmSun: "暖阳"
        case .mintBreeze: "薄荷"
        case .lavender: "暮紫"
        case .none: "纯色"
        }
    }

    var hasWallpaper: Bool { self != .none }
}

/// Soft ambient gradient wallpaper shared across app modules, automatically adapting to light, dark, and Midnight.
struct FridayChatBackgroundView: View {
    var override: FridayChatBackground? = nil
    var fallback: Color? = nil
    @FridayPreference(FridayPreferenceKeys.chatBackground) private var stored: FridayChatBackground = .morningMist
    @Environment(\.colorScheme) private var colorScheme

    private var selection: FridayChatBackground { override ?? stored }

    private var isDark: Bool {
        switch FridayPalette.shared.appearance {
        case .light: false
        case .dark, .midnight: true
        case .system: colorScheme == .dark
        }
    }

    var body: some View {
        switch selection {
        case .none:
            fallback ?? FridayTheme.conversationCanvas
        case .morningMist:
            ambientGradient(
                top: isDark ? FridayTheme.color(0x141F30) : FridayTheme.color(0xCFE1F7),
                middle: isDark ? FridayTheme.color(0x181F2A) : FridayTheme.color(0xEDF2F7),
                bottom: isDark ? FridayTheme.color(0x27201A) : FridayTheme.color(0xFAECD8),
                topGlow: isDark ? FridayTheme.color(0x233A5A).opacity(0.45) : FridayTheme.color(0xB8D4F6).opacity(0.55),
                bottomGlow: isDark ? FridayTheme.color(0x473321).opacity(0.35) : FridayTheme.color(0xFBE1BE).opacity(0.65)
            )
        case .clearSky:
            ambientGradient(
                top: isDark ? FridayTheme.color(0x101E2E) : FridayTheme.color(0xCBE7FA),
                middle: isDark ? FridayTheme.color(0x152230) : FridayTheme.color(0xEEF6FC),
                bottom: isDark ? FridayTheme.color(0x12262E) : FridayTheme.color(0xD8EFF5),
                topGlow: isDark ? FridayTheme.color(0x1E3F63).opacity(0.42) : FridayTheme.color(0xA9D6F7).opacity(0.5),
                bottomGlow: isDark ? FridayTheme.color(0x1A424E).opacity(0.35) : FridayTheme.color(0xC2E9F2).opacity(0.55)
            )
        case .warmSun:
            ambientGradient(
                top: isDark ? FridayTheme.color(0x261B1A) : FridayTheme.color(0xFBE4D8),
                middle: isDark ? FridayTheme.color(0x211D1C) : FridayTheme.color(0xFAF5EE),
                bottom: isDark ? FridayTheme.color(0x2A2319) : FridayTheme.color(0xF8EBD0),
                topGlow: isDark ? FridayTheme.color(0x4A2B24).opacity(0.4) : FridayTheme.color(0xF8D1BE).opacity(0.55),
                bottomGlow: isDark ? FridayTheme.color(0x4B3B21).opacity(0.35) : FridayTheme.color(0xF6DDA8).opacity(0.55)
            )
        case .mintBreeze:
            ambientGradient(
                top: isDark ? FridayTheme.color(0x12231F) : FridayTheme.color(0xD2EEE3),
                middle: isDark ? FridayTheme.color(0x162121) : FridayTheme.color(0xF0F7F4),
                bottom: isDark ? FridayTheme.color(0x15242B) : FridayTheme.color(0xDBEEF3),
                topGlow: isDark ? FridayTheme.color(0x1E463B).opacity(0.4) : FridayTheme.color(0xB4E4D1).opacity(0.52),
                bottomGlow: isDark ? FridayTheme.color(0x1C3D4A).opacity(0.35) : FridayTheme.color(0xC6E4EE).opacity(0.55)
            )
        case .lavender:
            ambientGradient(
                top: isDark ? FridayTheme.color(0x1E192D) : FridayTheme.color(0xE3DCF8),
                middle: isDark ? FridayTheme.color(0x1E1D28) : FridayTheme.color(0xF4F1FA),
                bottom: isDark ? FridayTheme.color(0x192131) : FridayTheme.color(0xDCEAF8),
                topGlow: isDark ? FridayTheme.color(0x372B59).opacity(0.42) : FridayTheme.color(0xCFC2F4).opacity(0.52),
                bottomGlow: isDark ? FridayTheme.color(0x213654).opacity(0.35) : FridayTheme.color(0xC4DCF6).opacity(0.55)
            )
        }
    }

    private func ambientGradient(
        top: Color,
        middle: Color,
        bottom: Color,
        topGlow: Color,
        bottomGlow: Color
    ) -> some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: top, location: 0),
                    .init(color: middle, location: 0.52),
                    .init(color: bottom, location: 1)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [topGlow, .clear],
                center: .init(x: 0.82, y: 0.08),
                startRadius: 10,
                endRadius: 340
            )
            RadialGradient(
                colors: [bottomGlow, .clear],
                center: .init(x: 0.78, y: 0.94),
                startRadius: 10,
                endRadius: 340
            )
        }
    }
}

/// Chat bubble silhouette with a subtle rounded bottom tail (leading for assistant, trailing for user).
struct ChatBubbleShape: Shape {
    let isUser: Bool
    var cornerRadius: CGFloat = 18
    var tailWidth: CGFloat = 6

    func path(in rect: CGRect) -> Path {
        let tail = min(tailWidth, rect.width * 0.15)
        let bodyRect = CGRect(
            x: isUser ? rect.minX : rect.minX + tail,
            y: rect.minY,
            width: max(0, rect.width - tail),
            height: rect.height
        )
        let r = min(cornerRadius, min(bodyRect.width, bodyRect.height) / 2)

        var path = Path()
        if isUser {
            // Rounded rectangle with a soft trailing-bottom tail.
            path.move(to: CGPoint(x: bodyRect.minX + r, y: bodyRect.minY))
            path.addLine(to: CGPoint(x: bodyRect.maxX - r, y: bodyRect.minY))
            path.addArc(
                center: CGPoint(x: bodyRect.maxX - r, y: bodyRect.minY + r),
                radius: r,
                startAngle: .degrees(-90),
                endAngle: .degrees(0),
                clockwise: false
            )
            path.addLine(to: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY - min(r, 12)))
            path.addQuadCurve(
                to: CGPoint(x: rect.maxX, y: bodyRect.maxY - 1),
                control: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY - 2)
            )
            path.addQuadCurve(
                to: CGPoint(x: bodyRect.maxX - min(r, 11), y: bodyRect.maxY),
                control: CGPoint(x: bodyRect.maxX - 1, y: bodyRect.maxY + 0.5)
            )
            path.addLine(to: CGPoint(x: bodyRect.minX + r, y: bodyRect.maxY))
            path.addArc(
                center: CGPoint(x: bodyRect.minX + r, y: bodyRect.maxY - r),
                radius: r,
                startAngle: .degrees(90),
                endAngle: .degrees(180),
                clockwise: false
            )
            path.addLine(to: CGPoint(x: bodyRect.minX, y: bodyRect.minY + r))
            path.addArc(
                center: CGPoint(x: bodyRect.minX + r, y: bodyRect.minY + r),
                radius: r,
                startAngle: .degrees(180),
                endAngle: .degrees(270),
                clockwise: false
            )
        } else {
            // Rounded rectangle with a soft leading-bottom tail.
            path.move(to: CGPoint(x: bodyRect.minX + r, y: bodyRect.minY))
            path.addLine(to: CGPoint(x: bodyRect.maxX - r, y: bodyRect.minY))
            path.addArc(
                center: CGPoint(x: bodyRect.maxX - r, y: bodyRect.minY + r),
                radius: r,
                startAngle: .degrees(-90),
                endAngle: .degrees(0),
                clockwise: false
            )
            path.addLine(to: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY - r))
            path.addArc(
                center: CGPoint(x: bodyRect.maxX - r, y: bodyRect.maxY - r),
                radius: r,
                startAngle: .degrees(0),
                endAngle: .degrees(90),
                clockwise: false
            )
            path.addLine(to: CGPoint(x: bodyRect.minX + min(r, 11), y: bodyRect.maxY))
            path.addQuadCurve(
                to: CGPoint(x: rect.minX, y: bodyRect.maxY - 1),
                control: CGPoint(x: bodyRect.minX + 1, y: bodyRect.maxY + 0.5)
            )
            path.addQuadCurve(
                to: CGPoint(x: bodyRect.minX, y: bodyRect.maxY - min(r, 12)),
                control: CGPoint(x: bodyRect.minX, y: bodyRect.maxY - 2)
            )
            path.addLine(to: CGPoint(x: bodyRect.minX, y: bodyRect.minY + r))
            path.addArc(
                center: CGPoint(x: bodyRect.minX + r, y: bodyRect.minY + r),
                radius: r,
                startAngle: .degrees(180),
                endAngle: .degrees(270),
                clockwise: false
            )
        }
        path.closeSubpath()
        return path
    }
}
