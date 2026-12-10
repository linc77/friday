#if os(iOS)
import SwiftUI

private struct FridayMobileHomeKey: EnvironmentKey { static let defaultValue = false }
private struct FridayMobileTabSelectionKey: EnvironmentKey { static let defaultValue: Binding<Int>? = nil }
private struct FridayMobileKeyboardKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var fridayMobileHome: Bool {
        get { self[FridayMobileHomeKey.self] }
        set { self[FridayMobileHomeKey.self] = newValue }
    }
    var fridayMobileTabSelection: Binding<Int>? {
        get { self[FridayMobileTabSelectionKey.self] }
        set { self[FridayMobileTabSelectionKey.self] = newValue }
    }
    var fridayMobileKeyboardVisible: Bool {
        get { self[FridayMobileKeyboardKey.self] }
        set { self[FridayMobileKeyboardKey.self] = newValue }
    }
}

extension View {
    /// Marks a root tab screen so floating composers respect native tab bar chrome
    /// (vertical edge rail on iPhone Duo folded/unfolded landscape, horizontal bar on portrait).
    func fridayMobileHomeNavigation(hasComposer: Bool = true) -> some View {
        modifier(FridayMobileHomeNavigation())
    }

    func fridayMobileBottomBar<Bar: View>(@ViewBuilder content: () -> Bar) -> some View {
        modifier(FridayMobileBottomBarModifier(bar: content()))
    }
}

private struct FridayMobileBottomBarModifier<Bar: View>: ViewModifier {
    @Environment(\.fridayMobileLayout) private var layout
    let bar: Bar

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) { bar }
            // When the system relocates the tab bar into a vertical rail, let the floating bar
            // align directly with the physical bottom margin while preserving keyboard avoidance.
            .ignoresSafeArea(.container, edges: layout.hasVerticalBar ? .bottom : [])
    }
}

private struct FridayMobileHomeNavigation: ViewModifier {
    func body(content: Content) -> some View {
        content
            .environment(\.fridayMobileHome, true)
    }
}
#endif
