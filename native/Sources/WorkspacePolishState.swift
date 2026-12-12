import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Distances are in viewport points. Fade only edges with more content beyond
/// them, and never let the two gradients overlap in a small viewport.
struct ScrollEdgeFade: Equatable {
  let leading: CGFloat
  let trailing: CGFloat
  init(length: CGFloat, hiddenBefore: CGFloat, hiddenAfter: CGFloat) {
    let limit = max(0, min(18, length / 4))
    leading = min(limit, max(0, hiddenBefore))
    trailing = min(limit, max(0, hiddenAfter))
  }
}

/// Short forms fit their content; long forms retain a bounded scroll viewport.
struct WorkspaceDialogSizing {
  static func height(measured: CGFloat?, limit: CGFloat) -> CGFloat {
    max(0, min(measured ?? limit, limit))
  }
}

/// Count five consecutive profile presses without changing ordinary navigation.
struct ProfileVersionGesture {
  private var count = 0
  private var last: TimeInterval?
  mutating func press(at time: TimeInterval) -> Bool {
    if let last, time < last || time - last > 2 { count = 0 }
    last = time
    count += 1
    if count == 5 { count = 0; last = nil; return true }
    return false
  }
}

/// Avoid false scrolling from fractional glyph heights or stale document frames.
struct PromptOverflow: Equatable {
  let height: CGFloat
  let scrolls: Bool
  init(documentHeight: CGFloat, viewportHeight: CGFloat) {
    scrolls = documentHeight > viewportHeight + 1
    height = scrolls ? documentHeight : viewportHeight
  }
}

/// Scene storage can outlive an imported profile. Use the same bounded page for
/// the visible slice and the navigation controls when the history becomes shorter.
struct AnalyticsHistoryPage {
  let index: Int
  let indices: Range<Int>
  var canGoOlder: Bool { indices.lowerBound > 0 }
  var canGoNewer: Bool { index > 0 }

  init(dayCount: Int, period: Int, requested: Int) {
    let count = max(0, dayCount)
    let span = max(1, period)
    index = count == 0 ? 0 : min(max(0, requested), (count - 1) / span)
    let end = count - index * span
    indices = max(0, end - span)..<end
  }
}

/// Shared, testable placement rules. The launcher occupies a fixed 68pt hit area
/// while the dashboard keeps its actual anchor and the original timer layout.
struct WorkspaceOrbPlacement {
  static let diameter: CGFloat = 68
  static let inset: CGFloat = 16
  static func corner(in size: CGSize) -> CGRect {
    let edge = min(diameter, max(0, min(size.width, size.height) - 2 * inset))
    return CGRect(x: max(0, size.width - inset - edge),
                  y: max(0, size.height - inset - edge), width: edge, height: edge)
  }
  static func visible(dashboard: Bool, floatingEnabled: Bool, anchor: CGRect?, viewport: CGRect) -> Bool {
    if !dashboard { return floatingEnabled }
    guard let anchor else { return false }
    let intersection = anchor.intersection(viewport)
    return !intersection.isNull && !intersection.isEmpty
  }
}

/// Velocity in viewport coordinates, independent of AppKit's flipped axes.
enum SelectionEdgeScroll {
  static func clampedY(_ y: CGFloat, height: CGFloat) -> CGFloat {
    min(max(0, height), max(0, y))
  }
  static func delta(pointerY y: CGFloat, height: CGFloat) -> CGFloat {
    let edge = min(40, height / 3)
    guard edge > 0 else { return 0 }
    if y < edge { return -(2 + 16 * min(1, (edge - y) / edge)) }
    if y > height - edge { return 2 + 16 * min(1, (y - height + edge) / edge) }
    return 0
  }
}
