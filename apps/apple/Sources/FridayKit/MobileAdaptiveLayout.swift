import Foundation
import CoreGraphics

enum FridayVerticalBarEdge: Equatable, Sendable {
    case leading
    case trailing
}

/// Geometry- and chrome-driven layout classification for iPhone, iPhone Duo, and iPad.
/// Pure value type so layout rules can be verified independently of UIKit/SwiftUI.
struct FridayMobileLayoutMetrics: Equatable, Sendable {
    static let wideSplitMinimumWidth: CGFloat = 760
    static let minimumSidebarWidth: CGFloat = 260
    static let maximumSidebarWidth: CGFloat = 304
    static let sidebarWidthRatio: CGFloat = 0.31

    var containerSize: CGSize = .zero
    var verticalBarEdge: FridayVerticalBarEdge? = nil

    /// True when the system hosts the status bar, toolbar actions, and tab bar in a vertical edge rail
    /// (e.g. iPhone Duo folded and unfolded landscape).
    var hasVerticalBar: Bool { verticalBarEdge != nil }

    /// Persistent contextual two-column layout is shown when the viewport is wide and landscape
    /// (e.g. iPhone Duo unfolded landscape ~951x669 pt, iPad landscape), while folded (~466x678 pt),
    /// unfolded portrait (~669x951 pt), and regular iPhones stay single-column.
    var isWideSplitLayout: Bool {
        containerSize.width >= Self.wideSplitMinimumWidth && containerSize.width > containerSize.height
    }

    /// Sidebar column width in wide split mode, proportional to viewport width within readable bounds.
    var sidebarWidth: CGFloat {
        guard containerSize.width > 0 else { return 280 }
        let usableWidth = hasVerticalBar ? max(0, containerSize.width - 72) : containerSize.width
        return min(Self.maximumSidebarWidth, max(Self.minimumSidebarWidth, (usableWidth * Self.sidebarWidthRatio).rounded()))
    }

    /// Top status-bar veil is only needed when the system renders a horizontal top status bar.
    var usesTopSafeAreaFade: Bool { !hasVerticalBar }

    /// Maximum comfortable width for floating bottom composers in single-column and split modes.
    var composerMaxWidth: CGFloat {
        isWideSplitLayout ? 680 : 600
    }
}

#if os(iOS)
import SwiftUI

private struct FridayMobileLayoutKey: EnvironmentKey {
    static let defaultValue = FridayMobileLayoutMetrics()
}

extension EnvironmentValues {
    var fridayMobileLayout: FridayMobileLayoutMetrics {
        get { self[FridayMobileLayoutKey.self] }
        set { self[FridayMobileLayoutKey.self] = newValue }
    }
}

/// Measures the root viewport and bridges iOS 27.1+ vertical bar chrome state into the environment.
struct FridayMobileAdaptiveHost: ViewModifier {
    @State private var containerSize: CGSize = .zero

    func body(content: Content) -> some View {
        verticalBarAware(content: content)
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { newSize in
                guard abs(newSize.width - containerSize.width) > 0.5 || abs(newSize.height - containerSize.height) > 0.5 else { return }
                containerSize = newSize
            }
    }

    @ViewBuilder
    private func verticalBarAware(content: Content) -> some View {
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            FridayVerticalBarEdgeBridge(containerSize: containerSize) { content }
        } else {
            content.environment(\.fridayMobileLayout, FridayMobileLayoutMetrics(containerSize: containerSize, verticalBarEdge: nil))
        }
        #else
        content.environment(\.fridayMobileLayout, FridayMobileLayoutMetrics(containerSize: containerSize, verticalBarEdge: nil))
        #endif
    }
}

#if compiler(>=6.4)
@available(iOS 27.1, *)
private struct FridayVerticalBarEdgeBridge<Content: View>: View {
    let containerSize: CGSize
    @ViewBuilder let content: () -> Content
    @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge

    private var mappedEdge: FridayVerticalBarEdge? {
        switch toolbarVerticalEdge {
        case .leading: .leading
        case .trailing: .trailing
        case nil: nil
        }
    }

    var body: some View {
        content()
            .environment(\.fridayMobileLayout, FridayMobileLayoutMetrics(containerSize: containerSize, verticalBarEdge: mappedEdge))
    }
}
#endif

/// Two-column split shell used in unfolded landscape (wide split mode),
/// keeping the sidebar collapsible without disturbing the detail NavigationStack or system vertical rail.
struct FridayMobileSplitShell<Sidebar: View, Detail: View>: View {
    @Environment(\.fridayMobileLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let sidebarVisible: Bool
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        HStack(spacing: 0) {
            if layout.isWideSplitLayout, sidebarVisible {
                sidebar()
                    .frame(width: layout.sidebarWidth)
                    .frame(maxHeight: .infinity)
                    .background { FridayChatBackgroundView(fallback: Color(uiColor: .secondarySystemGroupedBackground)).ignoresSafeArea() }
                    .transition(.move(edge: .leading).combined(with: .opacity))
                Divider()
            }
            detail()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: sidebarVisible)
    }
}

/// Static sidebar toggle icon button that migrates cleanly into the iPhone Duo vertical rail
/// or horizontal navigation bar depending on orientation.
struct FridayMobileSidebarToggleButton: View {
    let isOpen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            FridaySymbolImage(systemName: "sidebar.left")
        }
        .accessibilityLabel(Text(fridayString: isOpen ? "收起侧栏" : "展开侧栏"))
    }
}

extension View {
    /// Ensure horizontal titles don't collide with trailing vertical rails on iOS 27.2+.
    @ViewBuilder
    func fridayMobileAdaptiveNavigationTitle() -> some View {
        #if compiler(>=6.4)
        if #available(iOS 27.2, *) {
            toolbarTitleAlignment(.center)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
#endif
