import AppKit
import SwiftUI

struct DependencyGraphItem: Identifiable {
  let id: String
  let title: String
  let symbol: String
  let color: Color
}
struct DependencyGraphLegend: Identifiable {
  let title: String
  let color: Color
  var id: String { title }
}

private struct GraphInputBlockedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
  var graphInputBlocked: Bool {
    get { self[GraphInputBlockedKey.self] }
    set { self[GraphInputBlockedKey.self] = newValue }
  }
}

/// Shared viewport-sized renderer for skill and quest dependency graphs.
struct DependencyGraph<Node: View>: View {
  @Environment(\.locale) private var locale
  @Environment(\.graphInputBlocked) private var inputBlocked
  let layout: SkillTreeLayout
  let items: [DependencyGraphItem]
  @Binding var selected: String?
  let focusRequest: UUID
  let route: Set<String>
  let fulfilled: Set<String>
  @Binding var search: String
  let searchSubmission: UUID
  let countText: String
  let legend: [DependencyGraphLegend]
  let onPick: (String) -> Void
  @ViewBuilder let node: (String, Bool) -> Node
  @State private var camera = GraphViewport()
  @State private var viewportSize = CGSize.zero
  @GestureState private var dragTranslation = CGSize.zero
  private var displayCamera: GraphViewport {
    var result = camera
    result.pan(by: dragTranslation)
    return result
  }
  private var matches: [DependencyGraphItem] {
    guard !search.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
    return items.filter { $0.title.localizedCaseInsensitiveContains(search) }
  }
  var body: some View {
    let _ = locale
    let matchingIDs = Set(matches.map(\.id))
    VStack(spacing: 0) {
      GeometryReader { viewport in
        let size = viewport.size
        let current = displayCamera
        let visible = current.visibleRect(in: size).insetBy(dx: -120, dy: -120)
        ZStack(alignment: .topLeading) {
          Color.clear.contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .local)
              .updating($dragTranslation) { value, translation, _ in translation = value.translation }
              .onEnded { value in camera.pan(by: value.translation) })
          connections(viewport: size, camera: current)
            .allowsHitTesting(false).accessibilityHidden(true)
          ForEach(layout.stageLabels.filter { $0.frame.intersects(visible) }) { label in
            let point = current.screenPoint(CGPoint(x: label.frame.midX, y: label.frame.midY))
            Text(label.rank == 0 ? L("Foundation") : L("Stage %d", label.rank))
              .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
              .frame(width: label.frame.width, height: label.frame.height, alignment: .leading)
              .scaleEffect(current.zoom).position(point)
              .allowsHitTesting(false).accessibilityHidden(true)
          }
          ForEach(layout.columns.flatMap { $0 }.filter { id in
            layout.frames[id]?.intersects(visible) == true
          }, id: \.self) { id in
            if let frame = layout.frames[id] {
              let point = current.screenPoint(CGPoint(x: frame.midX, y: frame.midY))
              node(id, !search.isEmpty && !matchingIDs.contains(id))
                .frame(width: frame.width, height: frame.height)
                .scaleEffect(current.zoom).position(point)
            }
          }
          if !search.isEmpty { searchResults(in: size) }
        }
        .frame(width: size.width, height: size.height).clipped()
        .background {
          GraphInputMonitor(enabled: !inputBlocked, onPan: { camera.pan(by: $0) }, onZoom: { factor, point in
            camera.zoom(to: camera.zoom * factor, around: point)
          }).frame(width: size.width, height: size.height).allowsHitTesting(false)
        }
        .onAppear {
          viewportSize = size
          if items.count <= 12 {
            camera.fit(layout.size, in: size, maximum: 0.85)
          } else if let id = selected ?? layout.columns.first?.first {
            focus(id, in: size)
          }
        }
        .onChange(of: size) { next in
          camera.pan(by: CGSize(width: (next.width - viewportSize.width) / 2,
                                height: (next.height - viewportSize.height) / 2))
          viewportSize = next
        }
        .onChange(of: focusRequest) { _ in
          if let selected { focus(selected, in: size) }
        }
        .onChange(of: searchSubmission) { _ in
          if let first = matches.first {
            select(first.id, in: size)
            search = ""
          }
        }
      }
      RowDivider()
      HStack(spacing: 10) {
        ForEach(legend) { item in
          HStack(spacing: 4) {
            Circle().fill(item.color).frame(width: 5, height: 5)
            Text(LocalizedStringKey(item.title)).font(.system(size: 10))
          }.foregroundStyle(.secondary)
        }
        Spacer(minLength: 4)
        Text(countText).font(.system(size: 11)).foregroundStyle(.secondary)
        Button { buttonZoom(camera.zoom / 1.2) } label: { Image(systemName: "minus") }
          .help("Zoom out").pointingHandCursor().disabled(camera.zoom <= GraphViewport.minZoom)
        Button { camera.fit(layout.size, in: viewportSize) } label: {
          Image(systemName: "arrow.up.left.and.arrow.down.right")
        }.help("Fit tree").pointingHandCursor()
        Button { buttonZoom(camera.zoom * 1.2) } label: { Image(systemName: "plus") }
          .help("Zoom in").pointingHandCursor().disabled(camera.zoom >= GraphViewport.maxZoom)
      }
      .buttonStyle(.borderless).controlSize(.small).padding(.horizontal, 16).padding(.vertical, 14)
    }
  }
  private func buttonZoom(_ value: CGFloat) {
    camera.zoom(to: value, around: CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2))
  }
  private func focus(_ id: String, in viewport: CGSize) {
    guard let frame = layout.frames[id] else { return }
    camera.center(on: CGPoint(x: frame.midX, y: frame.midY), in: viewport)
  }
  private func select(_ id: String, in viewport: CGSize) {
    selected = id
    focus(id, in: viewport)
    onPick(id)
  }
  private func connections(viewport: CGSize, camera: GraphViewport) -> some View {
    Canvas { context, size in
      let visible = camera.visibleRect(in: size)
      context.translateBy(x: camera.origin.x, y: camera.origin.y)
      context.scaleBy(x: camera.zoom, y: camera.zoom)
      // Keep the grid density bounded even when fitting a thousand-node graph.
      let step: CGFloat = max(28, ceil(14 / camera.zoom / 28) * 28)
      for x in stride(from: floor(visible.minX / step) * step, through: visible.maxX, by: step) {
        for y in stride(from: floor(visible.minY / step) * step, through: visible.maxY, by: step) {
          let dot = max(1.2, 0.6 / camera.zoom)
          context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: dot, height: dot)),
            with: .color(.secondary.opacity(0.12)))
        }
      }
      for edge in layout.edges {
        guard let curve = layout.geometry(for: edge),
          curve.bounds.insetBy(dx: -12, dy: -12).intersects(visible) else { continue }
        let highlight = route.contains(edge.source) && route.contains(edge.target)
        let satisfied = fulfilled.contains(edge.source)
        let color: Color = highlight ? AppStyle.accent
          : (satisfied ? AppStyle.mint.opacity(0.5) : Color.secondary.opacity(0.24))
        var path = Path()
        path.move(to: curve.start)
        path.addCurve(to: curve.end, control1: curve.control1, control2: curve.control2)
        context.stroke(path, with: .color(color), style: StrokeStyle(
          lineWidth: highlight ? 2 : 1.25, dash: satisfied || highlight ? [] : [4, 5]))
        context.fill(Path(ellipseIn: CGRect(x: curve.start.x - 3, y: curve.start.y - 3,
          width: 6, height: 6)), with: .color(color))
        // The last Bézier tangent determines the arrow orientation, including reverse rows.
        let dx = curve.end.x - curve.control2.x, dy = curve.end.y - curve.control2.y
        let length = max(1, hypot(dx, dy))
        let ux = dx / length, uy = dy / length
        var arrow = Path()
        arrow.move(to: CGPoint(x: curve.end.x - 6 * ux - 3 * uy,
                               y: curve.end.y - 6 * uy + 3 * ux))
        arrow.addLine(to: curve.end)
        arrow.addLine(to: CGPoint(x: curve.end.x - 6 * ux + 3 * uy,
                                  y: curve.end.y - 6 * uy - 3 * ux))
        context.stroke(arrow, with: .color(color), lineWidth: 1.5)
      }
    }.frame(width: viewport.width, height: viewport.height)
  }
  private func searchResults(in viewport: CGSize) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if matches.isEmpty {
        Text("No matching items").font(.system(size: 12)).foregroundStyle(.secondary).padding(14)
      } else {
        ForEach(matches.prefix(8)) { item in
          Button {
            select(item.id, in: viewport)
            search = ""
          } label: {
            HStack {
              Image(systemName: item.symbol).foregroundStyle(item.color)
              Text(item.title).lineLimit(1)
              Spacer()
              Image(systemName: "arrow.turn.down.left").foregroundStyle(.secondary)
            }.font(.system(size: 12)).padding(12).contentShape(Rectangle())
          }.buttonStyle(.plain).pointingHandCursor()
        }
      }
    }
    .frame(maxWidth: 300, alignment: .leading).background(
      .regularMaterial, in: RoundedRectangle(cornerRadius: 12)
    )
    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08)) }
    .shadow(color: .black.opacity(0.15), radius: 12, y: 5).padding(12)
  }

}

/// A non-hit-testing AppKit view scopes scroll and pinch events to the graph.
/// Discrete mouse wheels zoom around the pointer; precise trackpad scroll pans.
private struct GraphInputMonitor: NSViewRepresentable {
  var enabled: Bool
  var onPan: (CGSize) -> Void
  var onZoom: (CGFloat, CGPoint) -> Void
  func makeNSView(context: Context) -> GraphInputTarget {
    let view = GraphInputTarget()
    view.interactionEnabled = enabled
    view.onPan = onPan
    view.onZoom = onZoom
    return view
  }
  func updateNSView(_ view: GraphInputTarget, context: Context) {
    view.interactionEnabled = enabled
    view.onPan = onPan
    view.onZoom = onZoom
  }
  static func dismantleNSView(_ view: GraphInputTarget, coordinator: ()) { view.stop() }
}

/// Marks the right-hand inspector as a separate scroll region, even when an
/// AppKit hosting view reports a larger visible rectangle than the graph itself.
struct GraphInspectorBoundary: NSViewRepresentable {
  func makeNSView(context: Context) -> GraphInputTarget {
    let view = GraphInputTarget()
    view.isInspector = true
    return view
  }
  func updateNSView(_ view: GraphInputTarget, context: Context) {}
  static func dismantleNSView(_ view: GraphInputTarget, coordinator: ()) { view.stop() }
}

/// Also consulted by the workspace back-swipe monitor so it cannot steal graph pans.
final class GraphInputTarget: NSView {
  private static let targets = NSHashTable<GraphInputTarget>.weakObjects()
  var interactionEnabled = true
  var isInspector = false
  var onPan: (CGSize) -> Void = { _ in }
  var onZoom: (CGFloat, CGPoint) -> Void = { _, _ in }
  private var monitor: Any?
  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    stop()
    guard window != nil else { return }
    Self.targets.add(self)
    guard !isInspector else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] event in
      let handled = MainActor.assumeIsolated { self?.handle(event) == true }
      return handled ? nil : event
    }
  }
  private func point(for event: NSEvent) -> CGPoint? {
    guard interactionEnabled, let window, event.window === window, window.attachedSheet == nil,
      !isHiddenOrHasHiddenAncestor else { return nil }
    let point = convert(event.locationInWindow, from: nil)
    return bounds.contains(point) && visibleRect.contains(point) ? point : nil
  }
  private static func inspectorContains(_ event: NSEvent) -> Bool {
    targets.allObjects.contains { $0.isInspector && $0.point(for: event) != nil }
  }
  static func contains(_ event: NSEvent) -> Bool {
    // The back-swipe monitor must also leave inspector scrolling alone.
    targets.allObjects.contains { $0.point(for: event) != nil }
  }
  private func handle(_ event: NSEvent) -> Bool {
    guard !isInspector, !Self.inspectorContains(event),
      let point = point(for: event) else { return false }
    if event.type == .magnify {
      onZoom(max(0.1, 1 + event.magnification), point)
    } else if event.hasPreciseScrollingDeltas
      && event.modifierFlags.intersection([.option, .control]).isEmpty {
      onPan(CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY))
    } else {
      let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.012 : 0.12
      let exponent = min(0.5, max(-0.5, event.scrollingDeltaY * sensitivity))
      if exponent != 0 { onZoom(exp(exponent), point) }
    }
    return true
  }
  func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    Self.targets.remove(self)
  }
  isolated deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
}
