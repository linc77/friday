import Foundation
import CoreGraphics

@main
enum MobileAdaptiveLayoutTests {
    static func main() {
        // 1. iPhone Duo folded (466x678 pt, trailing vertical rail)
        let duoFolded = FridayMobileLayoutMetrics(
            containerSize: CGSize(width: 466, height: 678),
            verticalBarEdge: .trailing
        )
        precondition(duoFolded.hasVerticalBar)
        precondition(!duoFolded.isWideSplitLayout)
        precondition(!duoFolded.usesTopSafeAreaFade)
        precondition(duoFolded.composerMaxWidth == 600)

        // 2. iPhone Duo unfolded landscape (951x669 pt, trailing vertical rail)
        let duoUnfoldedLandscape = FridayMobileLayoutMetrics(
            containerSize: CGSize(width: 951, height: 669),
            verticalBarEdge: .trailing
        )
        precondition(duoUnfoldedLandscape.hasVerticalBar)
        precondition(duoUnfoldedLandscape.isWideSplitLayout)
        precondition(!duoUnfoldedLandscape.usesTopSafeAreaFade)
        precondition(duoUnfoldedLandscape.sidebarWidth >= FridayMobileLayoutMetrics.minimumSidebarWidth)
        precondition(duoUnfoldedLandscape.sidebarWidth <= FridayMobileLayoutMetrics.maximumSidebarWidth)
        precondition(duoUnfoldedLandscape.composerMaxWidth == 680)

        // 3. iPhone Duo unfolded portrait (669x951 pt, horizontal top & bottom bars)
        let duoUnfoldedPortrait = FridayMobileLayoutMetrics(
            containerSize: CGSize(width: 669, height: 951),
            verticalBarEdge: nil
        )
        precondition(!duoUnfoldedPortrait.hasVerticalBar)
        precondition(!duoUnfoldedPortrait.isWideSplitLayout)
        precondition(duoUnfoldedPortrait.usesTopSafeAreaFade)
        precondition(duoUnfoldedPortrait.composerMaxWidth == 600)

        // 4. Regular iPhone portrait (402x874 pt, horizontal top & bottom bars)
        let regularPhone = FridayMobileLayoutMetrics(
            containerSize: CGSize(width: 402, height: 874),
            verticalBarEdge: nil
        )
        precondition(!regularPhone.hasVerticalBar)
        precondition(!regularPhone.isWideSplitLayout)
        precondition(regularPhone.usesTopSafeAreaFade)

        // 5. Leading vertical rail (e.g. RTL or flipped orientation)
        let leadingRail = FridayMobileLayoutMetrics(
            containerSize: CGSize(width: 951, height: 669),
            verticalBarEdge: .leading
        )
        precondition(leadingRail.hasVerticalBar)
        precondition(leadingRail.isWideSplitLayout)
        precondition(!leadingRail.usesTopSafeAreaFade)

        // 6. Zero size fallback before first geometry report
        let initial = FridayMobileLayoutMetrics()
        precondition(!initial.hasVerticalBar)
        precondition(!initial.isWideSplitLayout)
        precondition(initial.sidebarWidth == 280)

        print("Mobile adaptive layout checks passed")
    }
}
