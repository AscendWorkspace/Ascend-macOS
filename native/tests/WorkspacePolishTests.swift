import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main struct WorkspacePolishTests {
  static func main() {
    precondition(ScrollEdgeFade(length: 200, hiddenBefore: 0, hiddenAfter: 0) == ScrollEdgeFade(length: 200, hiddenBefore: -8, hiddenAfter: -2))
    let top = ScrollEdgeFade(length: 200, hiddenBefore: 0, hiddenAfter: 80)
    precondition(top.leading == 0 && top.trailing == 18)
    let middle = ScrollEdgeFade(length: 200, hiddenBefore: 60, hiddenAfter: 50)
    precondition(middle.leading == 18 && middle.trailing == 18)
    let end = ScrollEdgeFade(length: 200, hiddenBefore: 90, hiddenAfter: 0)
    precondition(end.leading == 18 && end.trailing == 0)
    let approaching = ScrollEdgeFade(length: 200, hiddenBefore: 3, hiddenAfter: 4)
    precondition(approaching.leading == 3 && approaching.trailing == 4)
    let small = ScrollEdgeFade(length: 20, hiddenBefore: 30, hiddenAfter: 30)
    precondition(small.leading == 5 && small.trailing == 5)
    var gesture = ProfileVersionGesture()
    for i in 0..<4 { precondition(!gesture.press(at: Double(i) * 0.25)) }
    precondition(gesture.press(at: 1))
    precondition(!gesture.press(at: 1.25))
    for i in 0..<4 { precondition(!gesture.press(at: 4 + Double(i) * 0.25)) }
    precondition(gesture.press(at: 5))
    for i in 0..<4 { precondition(!gesture.press(at: 8 + Double(i) * 0.25)) }
    precondition(!gesture.press(at: 13))
    precondition(PromptOverflow(documentHeight: 36, viewportHeight: 36) == PromptOverflow(documentHeight: 36.5, viewportHeight: 36))
    precondition(!PromptOverflow(documentHeight: 18, viewportHeight: 36).scrolls)
    let longPrompt = PromptOverflow(documentHeight: 120, viewportHeight: 86)
    precondition(longPrompt.scrolls && longPrompt.height == 120)
    precondition(!PromptOverflow(documentHeight: 86, viewportHeight: 86).scrolls)
    let historical = AnalyticsHistoryPage(dayCount: 365, period: 28, requested: 10)
    precondition(historical.index == 10 && historical.indices == (57..<85))
    precondition(historical.canGoOlder && historical.canGoNewer)
    // Importing a shorter profile must update the buttons as well as the slice.
    let imported = AnalyticsHistoryPage(dayCount: 7, period: 28, requested: historical.index)
    precondition(imported.index == 0 && imported.indices == (0..<7))
    precondition(!imported.canGoOlder && !imported.canGoNewer)
    let oldest = AnalyticsHistoryPage(dayCount: 90, period: 28, requested: 100)
    precondition(oldest.index == 3 && oldest.indices == (0..<6))
    precondition(!oldest.canGoOlder && oldest.canGoNewer)
    let newer = AnalyticsHistoryPage(dayCount: 90, period: 28, requested: oldest.index - 1)
    precondition(newer.index == 2 && newer.indices == (6..<34))
    let negative = AnalyticsHistoryPage(dayCount: 90, period: 28, requested: -1)
    precondition(negative.index == 0 && negative.indices == (62..<90))
    let empty = AnalyticsHistoryPage(dayCount: 0, period: 0, requested: Int.max)
    precondition(empty.indices.isEmpty && !empty.canGoOlder && !empty.canGoNewer)
    let viewport = CGRect(x: 0, y: 0, width: 1120, height: 760)
    let anchor = CGRect(x: 240, y: 60, width: 270, height: 270)
    let corner = WorkspaceOrbPlacement.corner(in: viewport.size)
    precondition(corner == CGRect(x: 1036, y: 676, width: 68, height: 68))
    precondition(WorkspaceOrbPlacement.visible(dashboard: true, floatingEnabled: false, anchor: anchor, viewport: viewport))
    precondition(!WorkspaceOrbPlacement.visible(dashboard: true, floatingEnabled: true, anchor: nil, viewport: viewport))
    precondition(!WorkspaceOrbPlacement.visible(dashboard: true, floatingEnabled: true, anchor: anchor.offsetBy(dx: 0, dy: -500), viewport: viewport))
    precondition(WorkspaceOrbPlacement.visible(dashboard: false, floatingEnabled: true, anchor: nil, viewport: viewport))
    precondition(!WorkspaceOrbPlacement.visible(dashboard: false, floatingEnabled: false, anchor: nil, viewport: viewport))
    print("Workspace polish: edge fades, profile gesture, prompt overflow, history navigation and orb placement passed")
  }
}
