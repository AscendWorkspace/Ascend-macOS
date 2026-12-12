import AppKit
import Charts
import SwiftUI

struct Metric: View {
  @Environment(\.locale) private var locale
  let title: String
  let value: String
  var body: some View {
    let _ = locale
    VStack(alignment: .leading, spacing: 5) {
      Text(verbatim: value).modifier(SessionNumberTransition(value: value)).font(.system(size: 33, weight: .medium))
        .monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.7)
      Text(L(title)).font(.system(size: 12)).foregroundStyle(.secondary)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(L(title)))
    .accessibilityValue(Text(verbatim: value))
  }
}

// Shared library presentation: a flat list, aligned detail header and one metrics surface.
private enum LibraryLayout {
  static let headerSpacing: CGFloat = 20
}
private struct CanvasSelection: ViewModifier {
  let selected: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduced
  @AppStorage("motionEffects") private var motion = MotionPreference.system
  @State private var hovered = false

  func body(content: Content) -> some View {
    content
      .foregroundStyle(selected ? SelectionPalette.foreground(scheme) : Color.primary)
      .padding(.horizontal, 11)
      .padding(.vertical, 13)
      .frame(minHeight: 58)
      .background {
        RoundedRectangle(cornerRadius: 9)
          .fill(selected ? SelectionPalette.background(scheme) : Color.primary.opacity(hovered ? 0.045 : 0))
      }
      .onHover { hovered = $0 }
      .animation(motion.allowsAnimation(systemReduced: reduced) ? .easeOut(duration: 0.15) : nil, value: hovered)
      .animation(motion.allowsAnimation(systemReduced: reduced) ? .easeOut(duration: 0.15) : nil, value: selected)
  }
}

private struct LibrarySplit<ListContent: View, Detail: View>: View {
  @Environment(\.accessibilityReduceMotion) private var reduced
  @AppStorage("motionEffects") private var motion = MotionPreference.system
  @Binding var preferredWidth: Double
  @ViewBuilder let list: () -> ListContent
  @ViewBuilder let detail: () -> Detail
  @State private var resizeCursor = false
  @State private var dragging = false
  @State private var hovered = false
  private let gap: CGFloat = 20
  private let minListWidth: CGFloat = 165
  private let maxListWidth: CGFloat = 340
  private let minDetailWidth: CGFloat = 440

  var body: some View {
    GeometryReader { geometry in
      let total = geometry.size.width
      HStack(alignment: .top, spacing: 0) {
        list().frame(width: listWidth(total: total))
        divider(total: total)
        detail().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .coordinateSpace(name: "library-split")
    }
    .tint(.primary)
  }

  private func upperWidth(total: CGFloat) -> CGFloat {
    max(minListWidth, min(maxListWidth, total - gap - minDetailWidth))
  }

  private func listWidth(total: CGFloat) -> CGFloat {
    let automatic = min(205, max(minListWidth, total * 0.16))
    let desired = preferredWidth > 0 ? CGFloat(preferredWidth) : automatic
    return min(max(desired, minListWidth), upperWidth(total: total))
  }

  private func setWidth(_ width: CGFloat, total: CGFloat) {
    preferredWidth = Double(min(max(width, minListWidth), upperWidth(total: total)))
  }

  private func divider(total: CGFloat) -> some View {
    Color.clear
      .frame(width: gap)
      .frame(maxHeight: .infinity)
      .overlay {
        Capsule().fill(Color.primary.opacity(hovered || dragging ? 0.32 : 0))
          .frame(width: 2, height: 28)
          .animation(motion.allowsAnimation(systemReduced: reduced) ? .easeOut(duration: 0.15) : nil, value: hovered || dragging)
      }
      .contentShape(Rectangle())
      .onHover { inside in
        hovered = inside
        guard inside != resizeCursor else { return }
        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        resizeCursor = inside
      }
      .onDisappear {
        if resizeCursor { NSCursor.pop(); resizeCursor = false }
        hovered = false
        dragging = false
      }
      .highPriorityGesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .named("library-split"))
          .onChanged { value in
            dragging = true
            setWidth(value.location.x - gap / 2, total: total)
          }
          .onEnded { _ in dragging = false }
      )
      .onTapGesture(count: 2) { preferredWidth = 0 }
      .accessibilityLabel("Adjust divider")
      .accessibilityValue(Text(verbatim: "\(Int(listWidth(total: total))) pt"))
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment: setWidth(listWidth(total: total) + 24, total: total)
        case .decrement: setWidth(listWidth(total: total) - 24, total: total)
        @unknown default: break
        }
      }
      .help("Adjust divider")
  }
}

// The drag visits rows between the previous and current pointer positions, so
// quick mouse movement cannot skip a row. Existing selections are preserved.
private struct SelectionRowFrames: PreferenceKey {
  static let defaultValue: [String: CGRect] = [:]
  static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
    value.merge(nextValue(), uniquingKeysWith: { _, new in new })
  }
}
private extension View {
  func selectionRow(_ id: String, enabled: Bool) -> some View {
    background {
      if enabled {
        GeometryReader { geometry in
          Color.clear.preference(key: SelectionRowFrames.self, value: [id: geometry.frame(in: .global)])
        }.allowsHitTesting(false)
      }
    }
  }
}
/// A probe inside the selected list resolves its own (not the whole page's) viewport.
@MainActor private final class SelectionScrollAnchor: ObservableObject {
  weak var view: NSView?

  func clamped(_ point: CGPoint) -> CGPoint {
    guard let clip = view?.enclosingScrollView?.contentView, let window = clip.window else { return point }
    let bounds = clip.bounds
    let pointer = clip.convert(window.mouseLocationOutsideOfEventStream, from: nil)
    let y = clip.isFlipped ? pointer.y - bounds.minY : bounds.maxY - pointer.y
    return CGPoint(x: point.x, y: point.y + SelectionEdgeScroll.clampedY(y, height: bounds.height) - y)
  }

  func scrollAtPointer() -> Bool {
    guard let scroll = view?.enclosingScrollView, let window = scroll.window,
          let document = scroll.documentView else { return false }
    let clip = scroll.contentView
    let bounds = clip.bounds
    let pointer = clip.convert(window.mouseLocationOutsideOfEventStream, from: nil)
    let y = clip.isFlipped ? pointer.y - bounds.minY : bounds.maxY - pointer.y
    let delta = SelectionEdgeScroll.delta(pointerY: y, height: bounds.height) * (clip.isFlipped ? 1 : -1)
    guard delta != 0 else { return false }
    let documentBounds = clip.convert(document.bounds, from: document)
    let maximum = max(documentBounds.minY, documentBounds.maxY - bounds.height)
    let next = min(maximum, max(documentBounds.minY, bounds.minY + delta))
    guard abs(next - bounds.minY) > 0.1 else { return false }
    clip.scroll(to: NSPoint(x: bounds.minX, y: next))
    scroll.reflectScrolledClipView(clip)
    return true
  }
}
private struct SelectionScrollProbe: NSViewRepresentable {
  let anchor: SelectionScrollAnchor
  func makeNSView(context: Context) -> NSView {
    let view = Probe(); anchor.view = view; return view
  }
  func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
  private final class Probe: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
}
@MainActor private struct DragRowSelection: ViewModifier {
  let enabled: Bool
  @Binding var selection: Set<String>
  @StateObject private var scrollAnchor = SelectionScrollAnchor()
  @State private var frames: [String: CGRect] = [:]
  @State private var previous: CGPoint?
  @State private var lastClamped: CGPoint?
  @State private var adding = true
  @State private var visited: Set<String> = []
  @State private var timer: Timer?

  func body(content: Content) -> some View {
    content
      .background { SelectionScrollProbe(anchor: scrollAnchor).allowsHitTesting(false) }
      .onPreferenceChange(SelectionRowFrames.self) { newFrames in
        let oldFrames = frames
        frames = newFrames
        // The pointer can be stationary while rows move under it. Account for
        // the swept area of each row, including lazily materialized rows.
        if let rawPoint = previous {
          let point = scrollAnchor.clamped(rawPoint)
          let crossed = Set(newFrames.compactMap { id, frame -> String? in
            let swept = oldFrames[id].map { $0.union(frame) } ?? frame
            return swept.minY <= point.y && swept.maxY >= point.y ? id : nil
          })
          apply(crossed)
        }
      }
      .highPriorityGesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
        .onChanged { value in
          if previous == nil {
            guard let first = frames.first(where: { $0.value.contains(value.startLocation) })?.key else { return }
            adding = !selection.contains(first)
            previous = value.startLocation
            lastClamped = value.startLocation
            visited = []
            startScrolling()
          }
          guard let last = lastClamped else { return }
          let current = scrollAnchor.clamped(value.location)
          let top = min(last.y, current.y)
          let bottom = max(last.y, current.y)
          apply(Set(frames.filter { _, frame in frame.minY <= bottom && frame.maxY >= top }.map(\.key)))
          previous = value.location
          lastClamped = current
        }
        .onEnded { _ in reset() }, including: enabled ? .all : .subviews)
      .onChange(of: enabled) { _ in reset() }
      .onDisappear { reset() }
  }

  private func apply(_ crossed: Set<String>) {
    let new = crossed.subtracting(visited)
    guard !new.isEmpty else { return }
    if adding { selection.formUnion(new) } else { selection.subtract(new) }
    visited.formUnion(new)
  }
  private func startScrolling() {
    guard timer == nil else { return }
    let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak scrollAnchor] timer in
      // A lost mouse-up or a disappearing page must not leave a timer alive.
      MainActor.assumeIsolated {
        guard NSEvent.pressedMouseButtons & 1 != 0, let scrollAnchor else { timer.invalidate(); return }
        _ = scrollAnchor.scrollAtPointer()
      }
    }
    self.timer = timer
    RunLoop.main.add(timer, forMode: .common)
  }
  private func reset() { timer?.invalidate(); timer = nil; previous = nil; lastClamped = nil; visited = [] }
}

private struct LibraryList<Rows: View>: View {
  let filterLabel: String
  @Binding var filter: Int
  let editing: Bool
  @Binding var selection: Set<String>
  @ViewBuilder let rows: () -> Rows

  var body: some View {
    VStack(alignment: .leading, spacing: LibraryLayout.headerSpacing) {
      WorkspaceTabs(options: [("Active", 0), ("Closed", 1), ("All", 2)],
                    selection: $filter, label: filterLabel)
        .frame(height: WorkspaceHeaderLayout.controlSize)
      WorkspaceScrollView(.vertical, showsIndicators: false) {
        LazyVStack(alignment: .leading, spacing: 4, content: rows)
          .frame(maxWidth: .infinity, alignment: .leading)
          .modifier(DragRowSelection(enabled: editing, selection: $selection))
      }

      .frame(maxHeight: .infinity)
    }
  }
}

private struct LibraryHeader: View {
  @EnvironmentObject private var store: Store
  let title: String
  let toolbar: AnyView
  var editLabel: LocalizedStringKey? = nil
  var edit: (() -> Void)? = nil
  var locked = false
  var trailingInset: CGFloat = WorkspaceHeaderLayout.sideInset
  var body: some View {
    HStack(spacing: 10) {
      if !store.libraryHistory.isEmpty { WorkspaceControls(goBack: { store.libraryBack() }) }
      Text(verbatim: title)
        .font(.system(size: 27, weight: .semibold))
        .lineLimit(1).minimumScaleFactor(0.65)
        .accessibilityAddTraits(.isHeader)
      if locked { Image(systemName: "lock.fill").font(.system(size: 15)).foregroundStyle(.secondary).help("Locked").accessibilityLabel("Locked") }
      if let editLabel, let edit {
        Button(action: edit) {
          Image(systemName: "pencil").font(.system(size: 15, weight: .medium))
            .frame(width: 30, height: 30)
        }
        .buttonStyle(.borderless).pointingHandCursor().disabled(store.busy)
        .help(editLabel).accessibilityLabel(editLabel)
      }
      Spacer(minLength: 4)
      toolbar
    }
    .frame(height: WorkspaceHeaderLayout.controlSize)
    .padding(.trailing, trailingInset)
    .background { WindowDragRegion() }
  }
}

private struct LibrarySection<Content: View, Accessory: View>: View {
  let title: LocalizedStringKey
  @ViewBuilder let accessory: () -> Accessory
  @ViewBuilder let content: () -> Content
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 8) {
        Text(title).font(.system(size: 17, weight: .semibold))
          .accessibilityAddTraits(.isHeader)
        Spacer(minLength: 4)
        accessory()
      }
      content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct LibraryMetric: View {
  let title: LocalizedStringKey
  let value: String
  let symbol: String
  var detail: LocalizedStringKey? = nil
  var unit: String? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label(title, systemImage: symbol).font(.system(size: 13)).foregroundStyle(.secondary)
        .lineLimit(2)
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        Text(verbatim: value)
          .font(.system(size: 30, weight: .medium))
          .monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
          .modifier(SessionNumberTransition(value: value))
        if let unit {
          Text(verbatim: unit).font(.system(size: 18, weight: .medium))
            .fixedSize()
        }
      }
      if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(.secondary) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }
}

private struct LibraryMetricDivider: View {
  var body: some View {
    Rectangle().fill(Color.primary.opacity(0.09))
      .frame(width: 1).accessibilityHidden(true)
  }
}

struct LibraryApplication: View {
  let bundle: String
  var body: some View {
    HStack(spacing: 6) {
      if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
          .resizable().aspectRatio(contentMode: .fit).frame(width: 18, height: 18)
          .accessibilityHidden(true)
      } else {
        Text(String(FocusList.applicationName(bundle).prefix(1)).uppercased())
          .font(.system(size: 10, weight: .semibold))
          .frame(width: 18, height: 18)
          .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
          .accessibilityHidden(true)
      }
      Text(verbatim: FocusList.applicationName(bundle)).font(.system(size: 12))
        .lineLimit(1)
    }
    .help(FocusList.applicationName(bundle))
  }
}

struct CharacterView: View {
  @Environment(\.locale) private var locale
  @AppStorage("characterSplit") private var split = 0.42
  @State private var resizeCursor = false
  let state: GameState
  let summary: Summary
  private var discipline: Attribute? { summary.attributes.first { $0.name == "Дисциплина" } }
  var body: some View {
    let _ = locale
    GeometryReader { geometry in
      let width = max(0, geometry.size.width - WorkspaceHeaderLayout.sideInset)
      ScreenLayout(topPadding: WorkspaceHeaderLayout.topInset,
                   trailingPadding: WorkspaceHeaderLayout.sideInset,
                   bottomPadding: WorkspaceHeaderLayout.sidebarInset) {
        LibraryHeader(title: L("Profile"), toolbar: AnyView(WindowToolbar()), trailingInset: 0)
        if width >= ProfileColumn.minPane + ProfileColumn.gap + ProfileColumn.minChart {
          let left = leftWidth(total: width, gap: ProfileColumn.gap)
          HStack(alignment: .top, spacing: 0) {
            profile.frame(width: left)
            divider(total: width, gap: ProfileColumn.gap).frame(height: 382)
            attributes.frame(maxWidth: .infinity)
          }
          .coordinateSpace(name: "character-split")
        } else {
          VStack(spacing: 16) {
            profile
            attributes
          }
        }
      }
    }
  }

  private var profile: some View {
    DashboardCard {
      HStack(spacing: 14) {
        ProfileAvatar(encodedImage: state.settings.avatar, name: state.settings.name, size: 64, circular: true)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 6) {
          Text(verbatim: state.settings.name)
            .font(.system(size: 24, weight: .semibold))
            .lineLimit(2).minimumScaleFactor(0.82)
            .accessibilityAddTraits(.isHeader)
          StatusPill(title: L("Level %d", summary.level), color: AppStyle.accent)
        }
      }
      if let bio = state.settings.bio, !bio.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        Text(bio).font(.system(size: 13)).foregroundStyle(.secondary)
          .lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          .padding(.top, 14)
      }
      RowDivider().padding(.vertical, 16)
      LibraryMetric(
        title: "Total experience", value: number(Double(state.character_xp_milli) / 1000),
        symbol: "bolt", unit: "XP")
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 12) {
          Text("Progress").font(.system(size: 12, weight: .medium))
          Spacer(minLength: 4)
          Text("\(number(summary.level_xp)) / \(number(summary.next_xp)) XP")
            .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.8)
        }
        ProgressTrack(value: summary.level_xp, total: summary.next_xp, height: 5)
      }.padding(.top, 16)
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  private var attributes: some View {
    DashboardCard {
      LibrarySection(title: "Attributes") {
        if let discipline {
          Label {
            Text(verbatim: "\(englishName(discipline.name)) \(Int(discipline.value.rounded()))")
              .monospacedDigit()
          } icon: {
            Image(systemName: "scope")
          }
          .font(.system(size: 12)).foregroundStyle(.secondary)
        }
      } content: {
        RowDivider()
        AttributeHexagon(attributes: summary.attributes)
          .frame(maxWidth: 570)
          .frame(height: 294)
          .frame(maxWidth: .infinity)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
  }
  private func divider(total: CGFloat, gap: CGFloat) -> some View {
    Color.clear
      .frame(width: gap)
      .frame(maxHeight: .infinity)
      .overlay { Capsule().fill(Color.primary.opacity(0.17)).frame(width: 2, height: 28) }
      .contentShape(Rectangle())
      .onHover { inside in
        guard inside != resizeCursor else { return }
        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        resizeCursor = inside
      }
      .onDisappear {
        if resizeCursor {
          NSCursor.pop()
          resizeCursor = false
        }
      }
      .highPriorityGesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .named("character-split"))
          .onChanged { value in
            let available = max(1, total - gap)
            guard available > ProfileColumn.minPane + ProfileColumn.minChart else { return }
            let next = min(
              max(value.location.x - gap / 2, ProfileColumn.minPane),
              available - ProfileColumn.minChart)
            split = Double(next / available)
          }
      )
      .accessibilityLabel("Adjust divider")
      .accessibilityAdjustableAction { direction in
        let available = max(1, total - gap)
        guard available > ProfileColumn.minPane + ProfileColumn.minChart else { return }
        let delta: CGFloat = direction == .increment ? 24 : -24
        let next = min(
          max(leftWidth(total: total, gap: gap) + delta, ProfileColumn.minPane),
          available - ProfileColumn.minChart)
        split = Double(next / available)
      }
      .help("Adjust divider")
  }
  private func leftWidth(total: CGFloat, gap: CGFloat) -> CGFloat {
    let available = max(0, total - gap)
    guard available > ProfileColumn.minPane + ProfileColumn.minChart else {
      return min(ProfileColumn.minPane, available)
    }
    return min(
      max(available * CGFloat(split), ProfileColumn.minPane),
      available - ProfileColumn.minChart)
  }
}

private enum ProfileColumn {
  static let gap: CGFloat = 22
  static let minPane: CGFloat = 292
  static let minChart: CGFloat = 374
}

private struct AttributeHexagon: View {
  @Environment(\.locale) private var locale
  let attributes: [Attribute]
  private let names = [
    "Интеллект", "Концентрация", "Социальные навыки",
    "Восстановление", "Физическая форма", "Самоорганизация",
  ]
  private var spokes: [(name: String, value: Double)] {
    names.map { name in
      let value = attributes.first { $0.name == name }?.value ?? 0
      return (name, value.isFinite ? min(max(value, 0), 100) : 0)
    }
  }
  var body: some View {
    let _ = locale
    GeometryReader { geo in
      let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
      let labelWidth = min(112, geo.size.width / 3)
      let radius = max(12, min((geo.size.width - labelWidth) * 0.53, geo.size.height * 0.37) - 24)
      ZStack {
        Canvas { context, _ in
          for step in 1...4 {
            context.stroke(
              polygon(center: center, radius: radius * CGFloat(step) / 4, scale: 1),
              with: .color(.primary.opacity(step == 4 ? 0.22 : 0.10)),
              lineWidth: 1)
          }
          for index in 0..<6 {
            var axis = Path()
            axis.move(to: center)
            axis.addLine(to: vertex(center: center, radius: radius, index: index, scale: 1))
            context.stroke(axis, with: .color(.primary.opacity(0.12)), lineWidth: 1)
          }
          let shape = polygon(center: center, radius: radius, scale: nil)
          context.fill(shape, with: .color(AppStyle.accent.opacity(0.28)))
          context.stroke(shape, with: .color(AppStyle.accent), lineWidth: 2)
          for index in 0..<6 where spokes[index].value > 0 {
            let point = vertex(
              center: center, radius: radius, index: index, scale: spokes[index].value / 100)
            let dot = Path(
              ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6))
            context.fill(dot, with: .color(AppStyle.accent))
          }
        }
        ForEach(0..<6, id: \.self) { index in
          let point = vertex(center: center, radius: radius + 38, index: index, scale: 1)
          let labelOffset: CGFloat = switch index {
          case 1, 5: -10
          case 2, 4: 10
          default: 0
          }
          VStack(spacing: 2) {
            Text(englishName(spokes[index].name))
              .font(.system(size: 11, weight: .medium))
              .multilineTextAlignment(.center)
              .lineLimit(2)
            Text("\(Int(spokes[index].value.rounded()))")
              .font(.system(size: 12, weight: .semibold, design: .rounded))
              .foregroundStyle(.secondary)
          }
          .frame(width: labelWidth)
          .position(
            x: min(max(point.x, labelWidth / 2), geo.size.width - labelWidth / 2),
            y: point.y + labelOffset)
        }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Attributes")
    .accessibilityValue(
      Text(
        verbatim: spokes.map { "\(englishName($0.name)) \(Int($0.value.rounded()))" }.joined(
          separator: ", ")))
  }
  private func polygon(center: CGPoint, radius: CGFloat, scale: Double?) -> Path {
    var path = Path()
    for index in 0..<6 {
      let amount = scale ?? spokes[index].value / 100
      let point = vertex(center: center, radius: radius, index: index, scale: amount)
      if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
    }
    path.closeSubpath()
    return path
  }
  private func vertex(center: CGPoint, radius: CGFloat, index: Int, scale: Double) -> CGPoint {
    let angle = -Double.pi / 2 + Double(index) * Double.pi / 3
    let reach = radius * CGFloat(scale)
    return CGPoint(
      x: center.x + CGFloat(cos(angle)) * reach,
      y: center.y + CGFloat(sin(angle)) * reach)
  }
}

struct MilestonesSheet: View {
  @Environment(\.locale) private var locale
  @EnvironmentObject private var store: Store
  let state: GameState
  var body: some View {
    let _ = locale
    VStack(alignment: .leading, spacing: 18) {
      Text("Milestones").font(.system(size: 21, weight: .semibold))
      LazyVGrid(
        columns: [
          GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading),
        ], spacing: 18
      ) {
        achievement("First step", detail: "Complete a session", earned: !state.sessions.isEmpty)
        achievement(
          "Finding your rhythm", detail: "Complete 10 sessions",
          earned: state.sessions.count >= 10)
        achievement(
          "Proof of progress", detail: "Verify a skill milestone",
          earned: state.skills.contains { $0.mastery > 0 })
        achievement(
          "A thousand earned", detail: "Reach 1,000 XP",
          earned: state.character_xp_milli >= 1_000_000)
      }
      HStack {
        Spacer()
        Button("Done") { store.sheet = nil }
          .buttonStyle(.borderedProminent)
          .controlSize(.large)
          .keyboardShortcut(.defaultAction)
          .keyboardShortcut(.cancelAction).pointingHandCursor()
      }
    }
    .padding(26)
    .frame(width: 520)
  }
  private func achievement(_ name: String, detail: String, earned: Bool) -> some View {
    HStack(spacing: 12) {
      Image(systemName: earned ? "checkmark.seal.fill" : "seal").font(
        .system(size: 21, weight: .light)
      ).foregroundStyle(earned ? AppStyle.mint : Color.secondary.opacity(0.45)).frame(
        width: 42, height: 42
      ).background(
        (earned ? AppStyle.mint : Color.secondary).opacity(0.07),
        in: RoundedRectangle(cornerRadius: 12))
      VStack(alignment: .leading, spacing: 4) {
        Text(L(name)).font(.system(size: 13, weight: .medium))
        Text(L(detail)).font(.system(size: 11)).foregroundStyle(Color.secondary).fixedSize(
          horizontal: false, vertical: true)
      }
    }.padding(.vertical, 5)
  }
}

struct SkillsView: View {
  @Environment(\.colorScheme) private var selectionScheme
  @Environment(\.locale) private var locale
  @EnvironmentObject var store: Store
  let state: GameState
  let summary: Summary
  @Binding var filter: Int
  let toolbar: AnyView
  @AppStorage("skillsListWidth") private var listWidth: Double = 0
  @State private var selected: String?
  @State private var expanded: Set<String> = []
  @State private var expandedPractice: Set<String> = []
  var body: some View {
    let _ = locale
    let closed = filter == 2 ? [] : state.closedSkillIDs
    let visibleSkills = filter == 2 ? state.skills : state.skills.filter { closed.contains($0.id) == (filter == 1) }
    let questsBySkill = Dictionary(grouping: state.quests, by: \.skill_id)
    skillsSplit(visibleSkills, questsBySkill: questsBySkill)
    .onAppear { revealSkill(fallback: visibleSkills.first?.id) }
    .onChange(of: store.libraryNavigationID) { _ in revealSkill(fallback: visibleSkills.first?.id) }
    .onChange(of: selected) { store.librarySkillID = $0 }
    .onChange(of: visibleSkills.map(\.id)) { ids in
      if selected == nil || !ids.contains(selected ?? "") { selected = ids.first }
    }
    .confirmationDialog(
      store.skillSelection.count > 1 ? L("Delete these skills?") : L("Delete this skill?"),
      isPresented: $store.confirmSkillDelete,
      titleVisibility: .visible
    ) {
      Button(L("Delete"), role: .destructive) { store.deleteSelectedSkills() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(L("Skills with history or dependencies will be closed. Sessions, goals and earned XP are preserved."))
    }
  }
  private func revealSkill(fallback: String?) {
    if let id = store.librarySkillID, state.skills.contains(where: { $0.id == id }) {
      if filter != 2 && state.closedSkillIDs.contains(id) != (filter == 1) { filter = 2 }; selected = id
    }
    else { selected = fallback }
  }
  private func skillsSplit(_ visibleSkills: [Skill], questsBySkill: [String: [Quest]]) -> some View {
    LibrarySplit(preferredWidth: $listWidth) {
      LibraryList(filterLabel: "Skill status", filter: $filter, editing: store.skillEditing, selection: $store.skillSelection) {
        ForEach(visibleSkills) { skill in
          skillRow(skill, quests: questsBySkill[skill.id] ?? [])
        }
      }
    } detail: {
      if let skill = visibleSkills.first(where: { $0.id == selected }) ?? visibleSkills.first {
        skillDetail(skill)
      } else {
        VStack(alignment: .leading, spacing: LibraryLayout.headerSpacing) {
          LibraryHeader(title: L("Skills"), toolbar: toolbar)
          if state.skills.isEmpty {
            EmptyState(symbol: "point.3.connected.trianglepath.dotted", title: "No skills yet",
                       message: "Add a skill to track practice and milestones.",
                       buttonTitle: "Add a skill") { store.sheet = .skill }
          } else {
            EmptyState(symbol: "point.3.connected.trianglepath.dotted",
                       title: filter == 1 ? "No closed skills yet" : "No active skills",
                       buttonTitle: "Show all skills") { filter = 2 }
          }
        }
      }
    }
  }

  private func skillDetail(_ skill: Skill) -> some View {
    let quests = state.quests.filter { $0.skill_id == skill.id && $0.status != "Cancelled" && $0.status != "Missed" }
    let completed = quests.filter { $0.displayStatus == "Completed" }.count
    let sessions = Array(state.sessions.filter { $0.skill_id == skill.id }.reversed())
    let showAllPractice = expandedPractice.contains(skill.id)
    let visibleSessions = showAllPractice ? sessions : Array(sessions.prefix(3))
    return VStack(alignment: .leading, spacing: LibraryLayout.headerSpacing) {
      LibraryHeader(title: skill.displayTitle, toolbar: toolbar,
                    editLabel: skill.isArchived ? nil : "Edit skill", edit: skill.isArchived ? nil : { store.sheet = .editSkill(skill.id) }, locked: !skill.isArchived && !summary.unlocked_skills.contains(skill.id))
      WorkspaceScrollView {
        VStack(alignment: .leading, spacing: 24) {
          DashboardCard(inset: 20) {
            HStack(alignment: .top, spacing: 20) {
              LibraryMetric(title: "Experience", value: number(Double(skill.xp_milli) / 1000),
                            symbol: "bolt", detail: "Total experience", unit: "XP")
              LibraryMetricDivider()
              LibraryMetric(title: "Milestones", value: "\(skill.mastery)",
                            symbol: "scope", detail: "Verified outcomes")
            }
            .fixedSize(horizontal: false, vertical: true)
          }
          if state.skillClosed(skill) {
            StatusPill(title: "Closed", color: AppStyle.mint)
          }
          if !skill.prerequisites.isEmpty {
            ObjectReferences(ids: skill.prerequisites) { id in
              state.skills.first { $0.id == id }?.displayTitle
            } open: { id in
              store.openSkill(id)
            }
          }
          skillApplications(skill)
          if !quests.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
              Text(L("%d / %d quests completed", completed, quests.count))
                .font(.system(size: 12)).foregroundStyle(.secondary)
              ProgressTrack(value: Double(completed), total: Double(quests.count), height: 5)
            }
          }
          RowDivider()
          LibrarySection(title: "Verified outcomes") {
            HStack(spacing: 8) {
              if !state.skillQuestsCompleted(skill.id) {
                HintButton(text: "Complete all quests to verify this skill.")
              }
              Button { store.sheet = .mastery(skill.id) } label: {
                Text("Verify mastery…").font(.system(size: 12, weight: .medium))
                  .padding(.horizontal, 10).padding(.vertical, 6)
              }
              .buttonStyle(DashboardOutlineButton()).pointingHandCursor()
              .disabled(!state.canVerifySkill(skill.id, summary: summary))
            }
          } content: {
            if skill.evidence.isEmpty {
              VStack(alignment: .leading, spacing: 12) {
                Image(systemName: "scope").font(.system(size: 23, weight: .light))
                  .foregroundStyle(Color.secondary.opacity(0.65)).accessibilityHidden(true)
                Text("No verified outcomes yet").font(.system(size: 13)).foregroundStyle(.secondary)
              }.padding(.vertical, 8)
            } else {
              ForEach(Array(skill.evidence.enumerated()), id: \.offset) { index, text in
                if index > 0 { RowDivider() }
                Label {
                  Text(text).font(.system(size: 13)).textSelection(.enabled)
                } icon: {
                  Image(systemName: "checkmark.circle.fill").foregroundStyle(AppStyle.mint)
                }.padding(.vertical, 4)
              }
            }
          }
          RowDivider()
          LibrarySection(title: "Recent practice") {
            Image(systemName: "clock").foregroundStyle(.secondary).accessibilityHidden(true)
          } content: {
            if sessions.isEmpty {
              Text("No sessions yet").font(.system(size: 13)).foregroundStyle(.secondary)
                .padding(.vertical, 8)
            } else {
              ForEach(visibleSessions) { session in
                if session.id != visibleSessions.first?.id { RowDivider() }
                HStack(spacing: 10) {
                  Image(systemName: "clock").foregroundStyle(.secondary).font(.system(size: 12))
                  Text(dateText(session.day)).font(.system(size: 13))
                  Spacer(minLength: 4)
                  Text(clock(session.seconds)).font(.system(size: 12)).monospacedDigit()
                    .foregroundStyle(.secondary)
                  Text("+\(number(Double(session.reward_milli) / 1000)) XP")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(AppStyle.mint)
                    .lineLimit(1).minimumScaleFactor(0.7)
                }.padding(.vertical, 4)
              }
              if sessions.count > 3 {
                Button {
                  if showAllPractice { expandedPractice.remove(skill.id) }
                  else { expandedPractice.insert(skill.id) }
                } label: {
                  HStack(spacing: 6) {
                    Text(L(showAllPractice ? "Show less" : "Show all sessions"))
                    Image(systemName: showAllPractice ? "chevron.up" : "chevron.down")
                      .font(.system(size: 10, weight: .semibold))
                  }
                  .font(.system(size: 12, weight: .medium))
                  .padding(.horizontal, 10).padding(.vertical, 6)
                }
                .buttonStyle(DashboardOutlineButton()).pointingHandCursor()
              }
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, WorkspaceHeaderLayout.sideInset)
        .padding(.bottom, WorkspaceHeaderLayout.sidebarInset)
      }
    }
  }

  private func skillApplications(_ skill: Skill) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      if !skill.focusApps.isEmpty {
        Text(skill.focusListMode == .exceptListed ? L("Excluded applications") : L("Practice applications"))
          .font(.system(size: 12)).foregroundStyle(.secondary)
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 14) {
            ForEach(skill.focusApps, id: \.self) { LibraryApplication(bundle: $0) }
          }.fixedSize(horizontal: true, vertical: false)
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 12, alignment: .leading)],
                    alignment: .leading, spacing: 10) {
            ForEach(skill.focusApps, id: \.self) { LibraryApplication(bundle: $0) }
          }
        }
      }
      if !skill.focusSites.isEmpty {
        Text(skill.focusListMode == .exceptListed ? L("Excluded websites") : L("Practice websites"))
          .font(.system(size: 12)).foregroundStyle(.secondary)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 12, alignment: .leading)],
                  alignment: .leading, spacing: 10) {
          ForEach(skill.focusSites, id: \.self) { site in
            Label(site, systemImage: "globe").font(.system(size: 12)).lineLimit(1).help(site)
          }
        }
      }
    }
  }
  private func skillRow(_ skill: Skill, quests: [Quest]) -> some View {
    let open = selected == skill.id
    let rowForeground = SelectionPalette.foreground(selectionScheme)
    let rowSecondary = open ? rowForeground.opacity(0.78) : Color.secondary
    let shown = expanded.contains(skill.id)
    return VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 8) {
        Button {
          if store.skillEditing {
            guard !skill.isArchived else { return }
            if store.skillSelection.contains(skill.id) {
              store.skillSelection.remove(skill.id)
            } else {
              store.skillSelection.insert(skill.id)
            }
          } else {
            selected = skill.id
          }
        } label: {
          HStack(spacing: 8) {
            if store.skillEditing && !skill.isArchived {
              Image(
                systemName: store.skillSelection.contains(skill.id)
                  ? "checkmark.circle.fill" : "circle"
              )
              .foregroundStyle(open ? rowForeground : AppStyle.accent)
            }
            Image(
              systemName: skill.isArchived ? "archivebox" : (summary.unlocked_skills.contains(skill.id) ? "circle.hexagongrid" : "lock")
            )
            .font(.system(size: 14, weight: .light))
            .frame(width: 18)
            .foregroundStyle(open ? rowForeground : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
              Text(skill.displayTitle).font(.system(size: 14, weight: .semibold)).lineLimit(1)
              Text("\(number(Double(skill.xp_milli) / 1000)) XP")
                .font(.system(size: 12)).foregroundStyle(rowSecondary)
            }
            Spacer(minLength: 0)
            if skill.mastery > 0 {
              Image(systemName: "checkmark.seal.fill").font(.system(size: 12))
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(open ? .isSelected : []).pointingHandCursor()
        if !quests.isEmpty && !store.skillEditing {
          Button {
            if expanded.contains(skill.id) {
              expanded.remove(skill.id)
            } else {
              expanded.insert(skill.id)
            }
          } label: {
            Image(systemName: "chevron.right")
              .font(.system(size: 11, weight: .semibold))
              .rotationEffect(.degrees(shown ? 90 : 0))
              .frame(width: 16, height: 16)
          }
          .buttonStyle(.plain)
          .foregroundStyle(rowSecondary)
          .accessibilityLabel("Quests").pointingHandCursor()
        }
      }
      .modifier(CanvasSelection(selected: open))
      .selectionRow(skill.id, enabled: store.skillEditing && !skill.isArchived)
      .contextMenu {
        if !skill.isArchived {
          Button("Edit") { store.sheet = .editSkill(skill.id) }
          Button("Delete", role: .destructive) {
            if !store.skillEditing { store.skillSelection = [skill.id] }
            else { store.skillSelection.insert(skill.id) }
            store.confirmSkillDelete = true
          }
        }
      }.disabled(store.busy)
      if shown && !store.skillEditing {
        if quests.isEmpty {
          Text("No quests yet")
            .font(.system(size: 12))
            .foregroundStyle(Color.secondary)
            .padding(.leading, 36)
            .padding(.vertical, 4)
        } else {
          ForEach(quests) { quest in
            let icon = QuestStatusIcon(quest, today: summary.today)
            Button { store.openQuest(quest.id) } label: {
              HStack(spacing: 8) {
              Image(systemName: icon?.rawValue ?? "circle")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(icon?.color ?? Color.secondary)
                .frame(width: 14)
                .accessibilityHidden(true)
              Text(quest.title).font(.system(size: 12)).lineLimit(2)
                .accessibilityValue(Text(verbatim: icon == .missed ? L("Missed") : quest.statusName))
              }.padding(.leading, 32).padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(ReferenceButtonStyle()).pointingHandCursor()
          }
        }
      }
    }
  }
}

struct QuestsView: View {
  @Environment(\.colorScheme) private var selectionScheme
  @Environment(\.locale) private var locale
  @EnvironmentObject var store: Store
  let state: GameState
  let summary: Summary
  @Binding var search: String
  @Binding var filter: Int
  let toolbar: AnyView
  @AppStorage("questsListWidth") private var listWidth: Double = 0
  @State private var selected: String?
  private var quests: [Quest] {
    state.quests.reversed().filter {
      (filter == 2 || $0.libraryClosed == (filter == 1))
        && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search))
    }
  }
  var body: some View {
    let _ = locale
    let visibleQuests = quests
    questSplit(visibleQuests)
    .onAppear { revealQuest(fallback: visibleQuests.first?.id) }
    .onChange(of: store.libraryNavigationID) { _ in revealQuest(fallback: visibleQuests.first?.id) }
    .onChange(of: selected) { store.libraryQuestID = $0 }
    .onChange(of: visibleQuests.map(\.id)) { ids in
      if selected == nil || !ids.contains(selected ?? "") { selected = ids.first }
    }
    .confirmationDialog("Delete selected quests?", isPresented: $store.confirmQuestDelete, titleVisibility: .visible) {
      Button("Delete", role: .destructive) { store.deleteSelectedQuests() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(L("Selected: %d", store.questSelection.count) + "\n" + L("Quests without history will be deleted. Quests with saved progress will be moved to closed quests; sessions and earned XP are preserved."))
    }
  }
  private func revealQuest(fallback: String?) {
    if let id = store.libraryQuestID, state.quest(id) != nil {
      if !quests.contains(where: { $0.id == id }) { search = ""; filter = 2 }; selected = id
    }
    else { selected = fallback }
  }
  private func questSplit(_ quests: [Quest]) -> some View {
    let practice = QuestPractice.totals(state.sessions)
    return LibrarySplit(preferredWidth: $listWidth) {
      LibraryList(filterLabel: "Quest status", filter: $filter, editing: store.questEditing, selection: $store.questSelection) {
        ForEach(quests) { quest in
          questRow(quest)
        }
      }
    } detail: {
      if let quest = quests.first(where: { $0.id == selected }) ?? quests.first {
        questDetail(quest, practice: practice)
      } else {
        VStack(alignment: .leading, spacing: LibraryLayout.headerSpacing) {
          LibraryHeader(title: L("Quests"), toolbar: toolbar)
          if state.quests.isEmpty {
            EmptyState(symbol: "checklist", title: "No quests yet",
                       message: "Create a quest to plan what to practice.",
                       buttonTitle: "Create a quest") { store.sheet = .quest }
          } else {
            EmptyState(
              symbol: search.isEmpty ? "checklist" : "magnifyingglass",
              title: search.isEmpty
                ? (filter == 1 ? "Nothing closed out yet" : "No active quests")
                : "No matching quests",
              buttonTitle: search.isEmpty ? (filter == 1 ? nil : "Create a quest") : "Clear search"
            ) {
              if search.isEmpty { store.sheet = .quest }
              else { search = ""; filter = 2 }
            }
          }
        }
      }
    }
  }

  private func questDetail(_ quest: Quest, practice: [String: QuestPractice]) -> some View {
    let saved = practice[quest.id] ?? QuestPractice()
    let unlocked = summary.unlocked_quests.contains(quest.id)
    let archivedSkill = state.skills.contains { $0.id == quest.skill_id && $0.isArchived }
    return VStack(alignment: .leading, spacing: LibraryLayout.headerSpacing) {
      LibraryHeader(title: quest.title, toolbar: toolbar,
                    editLabel: archivedSkill ? nil : "Edit quest", edit: archivedSkill ? nil : { store.sheet = .editQuest(quest.id) }, locked: !unlocked)
      WorkspaceScrollView {
        VStack(alignment: .leading, spacing: 24) {
          DashboardCard(inset: 20) {
            HStack(alignment: .top, spacing: 20) {
              LibraryMetric(title: "Time", value: duration(minutes: Double(quest.estimate_minutes)),
                            symbol: "clock", detail: "Estimated time")
              LibraryMetricDivider()
              if quest.kind == "Habit" {
                LibraryMetric(title: "Duration in days", value: quest.durationLabel,
                              symbol: "calendar", detail: "Every day")
              } else {
                LibraryMetric(title: "Sessions", value: "\(saved.sessions) / \(quest.sessionTarget)",
                              symbol: "checklist", detail: "Progress")
              }
            }.fixedSize(horizontal: false, vertical: true)
            if quest.kind != "Habit" {
              VStack(alignment: .leading, spacing: 8) {
                Text(L("%@ total", clock(saved.seconds))).font(.system(size: 12)).foregroundStyle(.secondary)
                ProgressTrack(value: Double(saved.sessions), total: Double(max(1, quest.sessionTarget)), height: 5)
              }.padding(.top, 16)
            }
          }
          VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
              HStack(spacing: 16) { questMetadata(quest, unlocked: unlocked) }
              VStack(alignment: .leading, spacing: 8) { questMetadata(quest, unlocked: unlocked) }
            }
            if !quest.outcome.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
              Text(quest.outcome).font(.system(size: 13)).foregroundStyle(.secondary)
                .lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            AIDetailQuestButton(quest: quest)
            ViewThatFits(in: .horizontal) {
              HStack(spacing: 10) { questActions(quest) }
              VStack(alignment: .leading, spacing: 10) { questActions(quest) }
            }
          }
          RowDivider()
          CollapsibleQuestSteps(quest: quest).id(quest.id)
          RowDivider()
          LibrarySection(title: "Depends on") {
            QuestDependenciesButton(quest: quest, dashboardStyle: true).font(.system(size: 12))
          } content: {
            if quest.dependencies.isEmpty {
              Text("No quest prerequisites").font(.system(size: 13)).foregroundStyle(.secondary)
                .padding(.vertical, 8)
            } else {
              ObjectReferences(ids: quest.dependencies) { id in
                state.quest(id)?.title
              } open: { id in
                store.openQuest(id)
              }
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, WorkspaceHeaderLayout.sideInset)
        .padding(.bottom, WorkspaceHeaderLayout.sidebarInset)
      }
    }
  }

  @ViewBuilder private func questMetadata(_ quest: Quest, unlocked: Bool) -> some View {
    StatusPill(title: quest.statusName, color: questStatusColor(quest))
    Label(state.skill(quest.skill_id), systemImage: "circle.hexagongrid")
      .font(.system(size: 12)).foregroundStyle(.secondary)
    Label(quest.kindName, systemImage: "repeat")
      .font(.system(size: 12)).foregroundStyle(.secondary)
    if let deadline = quest.deadline {
      Label(dateText(deadline), systemImage: "calendar").font(.system(size: 12))
        .foregroundStyle(.secondary)
    }
  }

  @ViewBuilder private func questActions(_ quest: Quest) -> some View {
    if store.available(quest) {
      Button { store.startSession(quest.id) } label: {
        Label("Start session", systemImage: "play.fill").font(.system(size: 12, weight: .medium))
          .padding(.horizontal, 12).padding(.vertical, 8)
      }.buttonStyle(DashboardOutlineButton()).pointingHandCursor().disabled(!store.canStart)
      if !store.strictLogging {
        Button { store.finish(quest) } label: {
          Text("Log time…").font(.system(size: 12)).padding(.horizontal, 10).padding(.vertical, 8)
        }.buttonStyle(DashboardOutlineButton()).pointingHandCursor().disabled(!store.canStart)
      }
    }
  }

  @ViewBuilder private func questContextActions(_ quest: Quest) -> some View {
    if !quest.closed {
      Button(L(quest.status == "Paused" ? "Return to plan" : "Pause quest")) {
        store.send("status", ["id": quest.id, "status": quest.status == "Paused" ? "Planned" : "Paused"])
      }.disabled(store.busy)
      Button("Cancel quest", role: .destructive) {
        store.send("status", ["id": quest.id, "status": "Cancelled"])
      }.disabled(store.busy)
    }
  }

  private func questStatusColor(_ quest: Quest) -> Color {
    switch quest.displayStatus {
    case "Completed": return AppStyle.mint
    case "Active": return AppStyle.accent
    case "Paused": return AppStyle.amber
    case "Missed": return QuestStatusIcon.missed.color
    default: return .secondary
    }
  }
  private func questRow(_ quest: Quest) -> some View {
    let chosen = selected == quest.id
    let rowForeground = SelectionPalette.foreground(selectionScheme)
    let rowSecondary = chosen ? rowForeground.opacity(0.78) : Color.secondary
    let icon = QuestStatusIcon(quest, today: summary.today)
    let iconColor = icon?.color ?? Color.secondary
    return Button {
      if store.questEditing {
        if store.questSelection.contains(quest.id) { store.questSelection.remove(quest.id) }
        else { store.questSelection.insert(quest.id) }
      } else { selected = quest.id }
    } label: {
      HStack(spacing: 8) {
        if store.questEditing {
          Image(systemName: store.questSelection.contains(quest.id) ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(chosen ? rowForeground : AppStyle.accent)
        }
        Image(systemName: icon?.rawValue ?? "checklist")
          .font(.system(size: 15, weight: .medium))
          .frame(width: 18)
          .foregroundStyle(chosen && (iconColor == .secondary || icon == .active) ? rowSecondary : iconColor)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text(quest.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
          Text(state.skill(quest.skill_id)).font(.system(size: 12)).lineLimit(1)
            .foregroundStyle(rowSecondary)
        }
        Spacer(minLength: 0)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .modifier(CanvasSelection(selected: chosen))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).pointingHandCursor()
    .selectionRow(quest.id, enabled: store.questEditing)
    .contextMenu { questContextActions(quest) }
    .disabled(store.busy && store.questEditing)
    .accessibilityValue(Text(verbatim: icon == .missed ? L("Missed") : quest.statusName))
    .accessibilityAddTraits(chosen ? .isSelected : [])
  }
}

private extension QuestStatusIcon {
  init?(_ quest: Quest, today: String) {
    switch quest.displayStatus {
    case "Completed": self = .completed
    case "Cancelled": self = .cancelled
    case "Missed": self = .missed
    case _ where quest.deadline.map({ $0 < today }) == true: self = .missed
    case "Paused": self = .paused
    case "Active": self = .active
    default: return nil
    }
  }
}

struct BalanceView: View {
  @Environment(\.locale) private var locale
  @EnvironmentObject var store: Store
  let state: GameState
  let summary: Summary
  private var targets: [WeeklyTarget] { state.targets.filter { $0.week == summary.week } }
  var body: some View {
    let _ = locale
    ScreenLayout(topPadding: WorkspaceHeaderLayout.topInset,
                 trailingPadding: WorkspaceHeaderLayout.sideInset,
                 bottomPadding: WorkspaceHeaderLayout.sidebarInset) {
      DashboardCard(inset: 20) {
        HStack(alignment: .top, spacing: 20) {
          LibraryMetric(title: "Suggested workload", value: duration(minutes: Double(summary.suggested_minutes)),
                        symbol: "clock")
          LibraryMetricDivider()
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              Label("This week", systemImage: "scope").font(.system(size: 13)).foregroundStyle(.secondary)
              Spacer()
              HintButton(text: englishText(summary.recommendation_detail))
            }
            Text(summary.balance.map { "\(Int($0.rounded()))%" } ?? "—")
              .font(.system(size: 30, weight: .medium)).monospacedDigit()
            Text(englishText(summary.recommendation)).font(.system(size: 13)).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.fixedSize(horizontal: false, vertical: true)
      }
      RowDivider()
      LibrarySection(title: "This week") {
        HStack(spacing: 12) {
          if let balance = summary.balance {
            Text(L("%d%% complete", Int(balance.rounded()))).font(.system(size: 12)).foregroundStyle(.secondary)
          }
          Button { store.sheet = .target } label: {
            Label("Add weekly goal", systemImage: "plus")
              .font(.system(size: 12, weight: .medium))
              .padding(.horizontal, 10).padding(.vertical, 6)
          }.buttonStyle(DashboardOutlineButton()).pointingHandCursor()
        }
      } content: {
        if targets.isEmpty {
          EmptyState(symbol: "scope", title: "No weekly goals yet", compact: true)
        } else {
          VStack(spacing: 22) { ForEach(targets) { target in targetRow(target) } }
        }
      }
      RowDivider()
      LibrarySection(title: "Today's check-in") {
        if state.checkins.contains(where: { $0.day == summary.today }) {
          PencilButton(label: "Update…") { store.sheet = .checkin }
        } else {
          Button { store.sheet = .checkin } label: {
            Text("Check in").font(.system(size: 12, weight: .medium))
              .padding(.horizontal, 10).padding(.vertical, 6)
          }.buttonStyle(DashboardOutlineButton()).pointingHandCursor()
        }
      } content: {
        if let check = state.checkins.first(where: { $0.day == summary.today }) {
          HStack(spacing: 24) {
            ForEach(CheckInMetric.allCases) { metric in
              condition(metric, value: metric.value(in: check))
            }
          }
        } else {
          EmptyState(
            symbol: "sun.horizon", title: "A quick check-in helps shape a realistic plan for today.",
            compact: true
          )
        }
      }
      if state.targets.contains(where: { $0.week > summary.week }) {
        RowDivider()
        LibrarySection(title: "Next week") { EmptyView() } content: {
          VStack(spacing: 22) {
            ForEach(state.targets.filter { $0.week > summary.week }) { target in targetRow(target) }
          }
        }
      }
    }.tint(.primary)
  }
  private func condition(_ metric: CheckInMetric, value: Int) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(metric.title).font(.system(size: 13))
        Spacer()
        Text("\(value)").font(.system(size: 13, weight: .medium, design: .rounded)).foregroundStyle(
          .secondary)
      }
      ProgressTrack(value: Double(value), color: metric.color)
    }.frame(maxWidth: .infinity)
  }
  private func targetRow(_ target: WeeklyTarget) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(state.skill(target.skill_id)).font(.system(size: 14, weight: .medium))
        Spacer()
        Text(target.unit == "Minutes"
          ? "\(duration(minutes: summary.actual(target.id))) / \(duration(minutes: target.target))"
          : "\(number(summary.actual(target.id))) / \(number(target.target)) \(target.unitName)")
          .font(.system(size: 12)).foregroundStyle(Color.secondary)
      }
      ProgressTrack(value: summary.actual(target.id), total: target.target)
    }
  }
}

struct PracticeChart: View {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.locale) private var locale
  private struct Point: Identifiable {
    let day: HistoryDay
    let center: Date
    var id: String { day.day }
  }

  private let points: [Point]
  private let dateDomain: ClosedRange<Date>
  private let daySpan: Int
  @State private var hoveredDay: String?
  @State private var plotWidth: CGFloat = 0

  init(days: [HistoryDay]) {
    let calendar = Calendar.current
    let dates = days.map { chartDate($0.day) }
    let start = dates.min() ?? calendar.startOfDay(for: Date())
    let last = dates.max() ?? start
    let end = calendar.date(byAdding: .day, value: 1, to: last)
      ?? last.addingTimeInterval(86400)
    dateDomain = start...end
    daySpan = max(1, calendar.dateComponents([.day], from: start, to: end).day ?? days.count)
    points = zip(days, dates).map { day, date in
      let next = calendar.date(byAdding: .day, value: 1, to: date)
        ?? date.addingTimeInterval(86400)
      return Point(day: day, center: date.addingTimeInterval(next.timeIntervalSince(date) / 2))
    }
  }

  private var barWidth: CGFloat {
    guard plotWidth > 0 else { return points.count <= 7 ? 18 : 4 }
    let available = plotWidth / CGFloat(daySpan)
    return points.count <= 7 ? min(18, available * 0.8) : available * 0.56
  }

  var body: some View {
    let _ = locale
    let width = barWidth
    Chart(points) { point in
      BarMark(
        x: .value("Day", point.center), y: .value("Minutes", point.day.minutes),
        width: .fixed(width)
      )
      .foregroundStyle(AppStyle.progressInk(scheme: scheme).opacity(scheme == .light || hoveredDay == point.id ? 1 : 0.9))
      .cornerRadius(3)
    }
    .chartXScale(domain: dateDomain, range: .plotDimension(padding: 0))
    .chartXAxis {
      AxisMarks(values: .automatic(desiredCount: min(points.count, 7))) { _ in
        AxisValueLabel(
          format: points.count <= 7
            ? .dateTime.weekday(.abbreviated) : .dateTime.month(.abbreviated).day()
        ).font(.system(size: 10)).foregroundStyle(Color.secondary)
      }
    }
    .chartYAxis {
      AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
          .foregroundStyle(scheme == .light ? Color.black.opacity(0.14) : Color.white.opacity(0.14))
        AxisValueLabel {
          if let minutes = value.as(Double.self) { Text(duration(minutes: minutes)) }
        }.font(.system(size: 10)).foregroundStyle(Color.secondary)
      }
    }
    .chartPlotStyle { plot in
      plot.background(scheme == .light ? AppChrome.inputSurface(scheme: scheme) : .clear,
                      in: RoundedRectangle(cornerRadius: 6))
    }
    .chartOverlay { proxy in
      GeometryReader { geometry in
        if let frame = plotFrame(proxy, in: geometry), frame.width > 0, frame.height > 0 {
          Rectangle()
            .fill(Color.clear)
            .contentShape(Rectangle())
            .frame(width: frame.width, height: frame.height)
            .onAppear { if plotWidth != frame.width { plotWidth = frame.width } }
            .onChange(of: frame.width) { width in
              plotWidth = width
              hoveredDay = nil
            }
            .onContinuousHover { phase in
              switch phase {
              case .active(let location):
                let hit = points.first { point in
                  guard let x = proxy.position(forX: point.center),
                    abs(x - location.x) <= width / 2
                  else { return false }
                  return barRect(point, proxy: proxy, width: width)?.contains(location) == true
                }?.id
                if hoveredDay != hit { hoveredDay = hit }
              case .ended:
                hoveredDay = nil
              }
            }
            .position(x: frame.midX, y: frame.midY)
          if let point = points.first(where: { $0.id == hoveredDay }),
            let bar = barRect(point, proxy: proxy, width: width)
          {
            Text(duration(minutes: point.day.minutes))
              .font(.system(size: 12, weight: .semibold))
              .monospacedDigit()
              .padding(.horizontal, 8)
              .padding(.vertical, 4)
              .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
              .fixedSize()
              .position(x: frame.minX + bar.midX, y: frame.minY + bar.minY - 16)
              .allowsHitTesting(false)
          }
        }
      }
    }
    // Reserve room for the tooltip above the tallest bar without changing the scale on hover.
    .padding(.top, 30)
    .onChange(of: points.map(\.id)) { _ in hoveredDay = nil }
  }

  private func barRect(_ point: Point, proxy: ChartProxy, width: CGFloat) -> CGRect? {
    guard point.day.minutes > 0, let center = proxy.position(forX: point.center),
          let top = proxy.position(forY: point.day.minutes), let baseline = proxy.position(forY: 0.0), baseline > top
    else { return nil }
    return CGRect(x: center - width / 2, y: top, width: width, height: baseline - top)
  }

  private func plotFrame(_ proxy: ChartProxy, in geometry: GeometryProxy) -> CGRect? {
    if #available(macOS 14, *) {
      return proxy.plotFrame.map { geometry[$0] }
    } else {
      return geometry[proxy.plotAreaFrame]
    }
  }
}

private struct HourlyPracticeChart: View {
  @Environment(\.colorScheme) private var scheme
  let practice: HourlyPractice
  @State private var hoveredHour: Int?
  @State private var plotWidth: CGFloat = 0
  private var barWidth: CGFloat { plotWidth > 0 ? plotWidth / 24 * 0.72 : 12 }

  var body: some View {
    Chart(0..<24, id: \.self) { hour in
      BarMark(x: .value("Hour", Double(hour) + 0.5),
              y: .value("Minutes", practice.seconds[hour] / 60), width: .fixed(barWidth))
        .foregroundStyle(AppStyle.progressInk(scheme: scheme).opacity(scheme == .light || hoveredHour == hour ? 1 : 0.85))
        .cornerRadius(3)
    }
    .chartXScale(domain: 0.0...24.0, range: .plotDimension(padding: 0))
    .chartYScale(domain: 0...max(60, (practice.seconds.max() ?? 0) / 60))
    .chartXAxis {
      AxisMarks(values: [0.0, 4, 8, 12, 16, 20, 24]) { value in
        AxisValueLabel {
          if let hour = value.as(Double.self) {
            Text(verbatim: String(format: "%02d:00", Int(hour)))
          }
        }.font(.system(size: 10)).foregroundStyle(Color.secondary)
      }
    }
    .chartYAxis {
      AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) { value in
        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
          .foregroundStyle(scheme == .light ? Color.black.opacity(0.14) : Color.white.opacity(0.14))
        AxisValueLabel {
          if let minutes = value.as(Double.self) { Text(verbatim: duration(minutes: minutes)) }
        }.font(.system(size: 10)).foregroundStyle(Color.secondary)
      }
    }
    .chartPlotStyle { plot in
      plot.background(scheme == .light ? AppChrome.inputSurface(scheme: scheme) : .clear,
                      in: RoundedRectangle(cornerRadius: 6))
    }
    .chartOverlay { proxy in
      GeometryReader { geo in
        if let frame = plotFrame(proxy, in: geo) {
          Rectangle().fill(Color.clear).contentShape(Rectangle())
            .frame(width: frame.width, height: frame.height)
            .onAppear { plotWidth = frame.width }
            .onChange(of: frame.width) { plotWidth = $0; hoveredHour = nil }
            .onContinuousHover { phase in
              switch phase {
              case .active(let point):
                if let x = proxy.value(atX: point.x, as: Double.self), x >= 0, x < 24 {
                  hoveredHour = Int(x)
                } else { hoveredHour = nil }
              case .ended: hoveredHour = nil
              }
            }.position(x: frame.midX, y: frame.midY)
          if let hour = hoveredHour, let x = proxy.position(forX: Double(hour) + 0.5) {
            let time = Int(practice.seconds[hour].rounded())
            Text(verbatim: String(format: "%02d:00 – %02d:00  ·  %02d:%02d", hour, hour + 1, time / 60, time % 60))
              .font(.system(size: 11, weight: .medium)).monospacedDigit()
              .padding(6).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
              .fixedSize().position(x: min(max(frame.minX + x, 94), geo.size.width - 94), y: frame.minY - 15)
              .allowsHitTesting(false)
          }
        }
      }
    }
    .padding(.top, 30)
  }
  private func plotFrame(_ proxy: ChartProxy, in geometry: GeometryProxy) -> CGRect? {
    if #available(macOS 14, *) { return proxy.plotFrame.map { geometry[$0] } }
    return geometry[proxy.plotAreaFrame]
  }
}

struct AnalyticsView: View {
  @Environment(\.locale) private var locale
  let state: GameState
  let summary: Summary
  @Binding var range: Int
  @SceneStorage("analyticsPeriodPage") private var page = 0
  private struct DisciplinePoint: Identifiable {
    let id: String
    let date: Date
    let index: Double
  }
  private var historyPage: AnalyticsHistoryPage {
    AnalyticsHistoryPage(dayCount: summary.history.count, period: range, requested: page)
  }
  private var days: [HistoryDay] {
    Array(summary.history[historyPage.indices])
  }
  private func periodTitle(for days: [HistoryDay]) -> String {
    guard let first = days.first?.day, let last = days.last?.day else { return "" }
    if first == last { return dateText(first) }
    return "\(dateText(first)) – \(dateText(last))"
  }
  private func minutesBySkill(for days: [HistoryDay]) -> [String: Double] {
    guard let first = days.first?.day, let last = days.last?.day else { return [:] }
    var totals: [String: Double] = [:]
    for session in state.sessions where session.day >= first && session.day <= last {
      totals[session.skill_id, default: 0] += Double(session.seconds) / 60
    }
    return totals
  }
  var body: some View {
    let _ = locale
    let days = self.days
    let hourly = range == 1 ? days.first.map { HourlyPractice.totals(day: $0.day, sessions: state.sessions) } : nil
    let minutes = hourly?.minutes ?? days.reduce(0) { $0 + $1.minutes }
    let disciplineDays = days.compactMap { day -> DisciplinePoint? in
      guard let index = day.discipline else { return nil }
      return DisciplinePoint(id: day.day, date: chartDate(day.day), index: index)
    }
    let totals = hourly?.bySkill ?? minutesBySkill(for: days)
    ScreenLayout(topPadding: WorkspaceHeaderLayout.topInset,
                 trailingPadding: WorkspaceHeaderLayout.sideInset,
                 bottomPadding: WorkspaceHeaderLayout.sidebarInset) {
      HStack(spacing: 16) {
        WorkspaceTabs(
          options: [("Day", 1), ("28 days", 28), ("90 days", 90)],
          selection: $range, label: "Date range")
          .frame(width: 240, height: WorkspaceHeaderLayout.controlSize)
        HStack(spacing: 10) {
          Button {
            page = historyPage.index + 1
          } label: {
            Image(systemName: "chevron.left")
          }
          .buttonStyle(.borderless).pointingHandCursor()
          .disabled(!historyPage.canGoOlder)
          .help("Previous period")
          .accessibilityLabel(Text("Previous period"))
          Text(periodTitle(for: days)).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
          Button {
            page = max(0, historyPage.index - 1)
          } label: {
            Image(systemName: "chevron.right")
          }
          .buttonStyle(.borderless).pointingHandCursor()
          .disabled(!historyPage.canGoNewer)
          .help("Next period")
          .accessibilityLabel(Text("Next period"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        WindowToolbar()
      }
      .onChange(of: range) { _ in if page != 0 { page = 0 } }
      HStack(spacing: 38) {
        Metric(
          title: "Practice", value: duration(minutes: minutes))
        Metric(
          title: "Experience", value: "\(number(days.reduce(0) { $0 + $1.xp })) XP")
        Metric(
          title: "Active days", value: "\(range == 1 ? (minutes > 0 ? 1 : 0) : days.filter { $0.minutes > 0 }.count)")
      }
      RowDivider()
      CanvasSection(title: "Practice", detail: range == 1 ? "Time per hour (estimated)" : "Time per day") {
        if let hourly {
          HourlyPracticeChart(practice: hourly).id(days.first?.day).frame(height: 214)
        } else if minutes > 0 {
          PracticeChart(days: days).frame(height: 214)
        } else {
          EmptyState(
            symbol: "chart.bar.xaxis", title: "No sessions in this period", compact: true)
        }
      }
      RowDivider()
      CanvasSection(title: "Discipline", detail: "28-day rolling index") {
        if !disciplineDays.isEmpty {
          Chart(disciplineDays) { point in
            if disciplineDays.count == 1 {
              PointMark(x: .value("Day", point.date), y: .value("Index", point.index))
                .foregroundStyle(AppStyle.mint).symbolSize(55)
            } else {
              LineMark(x: .value("Day", point.date), y: .value("Index", point.index))
                .interpolationMethod(.monotone).foregroundStyle(AppStyle.mint).lineStyle(
                  StrokeStyle(lineWidth: 2.5, lineCap: .round))
            }
          }
          .chartYScale(domain: 0...100).chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 7)) { _ in
              AxisValueLabel(format: .dateTime.month(.abbreviated).day()).font(.system(size: 10))
            }
          }.chartYAxis {
            AxisMarks(position: .leading, values: [0, 50, 100]) { _ in
              AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(
                Color.primary.opacity(0.07))
              AxisValueLabel().font(.system(size: 10))
            }
          }.frame(height: 145)
        } else {
          EmptyState(
            symbol: "checkmark.seal",
            title: "Complete Every day quests to start building your discipline history.",
            compact: true
          )
        }
      }
      if totals.values.contains(where: { $0 > 0 }) {
        RowDivider()
        CanvasSection(title: "Time by skill") {
          VStack(spacing: 16) {
            ForEach(state.skills.filter { totals[$0.id, default: 0] > 0 }) { skill in
              let skillMinutes = totals[skill.id, default: 0]
              VStack(alignment: .leading, spacing: 8) {
                HStack {
                  Text(skill.displayTitle).font(.system(size: 13, weight: .medium))
                  Spacer()
                  Text(duration(minutes: skillMinutes))
                    .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                }
                ProgressTrack(value: skillMinutes, total: minutes, height: 4)
              }
            }
          }
        }
      }
    }
  }
}

struct JournalView: View {
  @State private var confirmClearActivity = false
  @Environment(\.locale) private var locale
  @EnvironmentObject private var store: Store
  let state: GameState
  @Binding var search: String
  @Binding var tab: Int
  let toolbar: AnyView
  private var entries: [JournalEntry] {
    state.journal.reversed().filter {
      search.isEmpty || $0.text.localizedCaseInsensitiveContains(search)
    }
  }
  private var events: [GameEvent] {
    if search.isEmpty { return Array(state.events.reversed()) }
    return state.events.reversed().filter {
      L(eventTitle($0.kind)).localizedCaseInsensitiveContains(search)
        || englishText($0.description).localizedCaseInsensitiveContains(search)
    }
  }
  private func entriesByDay(_ entries: [JournalEntry]) -> [(day: String, entries: [JournalEntry])] {
    Dictionary(grouping: entries, by: \.day)
      .map { (day: $0.key, entries: $0.value) }
      .sorted { $0.day > $1.day }
  }
  var body: some View {
    let _ = locale
    ScreenLayout(topPadding: WorkspaceHeaderLayout.topInset,
                 trailingPadding: WorkspaceHeaderLayout.sideInset,
                 bottomPadding: WorkspaceHeaderLayout.sidebarInset) {
      HStack(spacing: 10) {
        WorkspaceTabs(options: [("Entries", 0), ("Activity", 1)], selection: $tab,
                      label: "Journal filter").frame(width: 166, height: WorkspaceHeaderLayout.controlSize)
        Spacer(minLength: 4)
        toolbar
      }.frame(height: WorkspaceHeaderLayout.controlSize)
        .background { WindowDragRegion() }
      DashboardCard(inset: 20) {
        HStack(alignment: .top, spacing: 20) {
          LibraryMetric(title: "Saved entries", value: "\(state.journal.count)", symbol: "square.and.pencil")
          LibraryMetricDivider()
          LibraryMetric(title: "Recorded events", value: "\(state.events.count)", symbol: "clock.arrow.circlepath")
        }.fixedSize(horizontal: false, vertical: true)
      }
      RowDivider()
      LibrarySection(title: tab == 0 ? "Entries" : "Activity") {
        if tab == 0 {
          Button { store.sheet = .journal } label: {
            Label("New entry", systemImage: "plus").font(.system(size: 12, weight: .medium))
              .padding(.horizontal, 10).padding(.vertical, 6)
          }.buttonStyle(DashboardOutlineButton()).pointingHandCursor()
        } else {
          Button(role: .destructive) { confirmClearActivity = true } label: {
            Label("Clear activity", systemImage: "trash").font(.system(size: 12, weight: .medium))
              .padding(.horizontal, 10).padding(.vertical, 6)
          }.buttonStyle(DashboardOutlineButton()).foregroundStyle(.red).pointingHandCursor()
            .disabled(state.events.isEmpty || store.busy)
        }
      } content: {
        if tab == 0 { journalEntries } else { activity(events) }
      }
    }.tint(.primary)
      .onAppear { store.journalTab = tab }
      .onChange(of: tab) { value in
        store.journalTab = value
        if value != 0 { store.endEntryEditing() }
      }
      .confirmationDialog("Delete selected entries?", isPresented: $store.confirmEntryDelete, titleVisibility: .visible) {
        Button("Cancel", role: .cancel) {}
        Button("Delete", role: .destructive) { store.deleteSelectedEntries() }
      } message: {
        Text(L("Selected: %d", store.entrySelection.count) + "\n" + L("The selected journal entries will be permanently removed."))
      }
      .alert("Clear all activity?", isPresented: $confirmClearActivity) {
        Button("Cancel", role: .cancel) {}
        Button("Clear activity", role: .destructive) { store.send("clear_activity") }
      } message: {
        Text("All activity records will be removed. Journal entries, sessions and progress are preserved.")
      }
  }
  @ViewBuilder private var journalEntries: some View {
    if entries.isEmpty {
      EmptyState(symbol: search.isEmpty ? "square.and.pencil" : "magnifyingglass",
                 title: search.isEmpty ? "No journal entries yet" : "No matching entries",
                 buttonTitle: search.isEmpty ? nil : "Clear search", compact: true) {
        search = ""
      }
    } else {
      let groups = entriesByDay(entries)
      LazyVStack(alignment: .leading, spacing: 18) {
        ForEach(groups, id: \.day) { group in
          if group.day != groups.first?.day { RowDivider() }
          Text(dateText(group.day)).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
          ForEach(group.entries) { entry in
            if store.entryEditing {
              Button {
                if store.entrySelection.contains(entry.id) { store.entrySelection.remove(entry.id) }
                else { store.entrySelection.insert(entry.id) }
              } label: {
                HStack(alignment: .top, spacing: 10) {
                  Image(systemName: store.entrySelection.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(AppStyle.accent)
                  Text(verbatim: entry.text).font(.system(size: 14)).lineSpacing(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
              }.buttonStyle(.plain).pointingHandCursor()
                .selectionRow(entry.id, enabled: true).disabled(store.busy)
            } else {
              JournalEntryText(text: entry.text,
                edit: { if !store.busy { store.sheet = .editJournal(entry.id) } },
                delete: { if !store.busy {
                  store.entrySelection = [entry.id]
                  store.confirmEntryDelete = true
                } })
                .frame(maxWidth: .infinity, alignment: .leading)
            }
          }
        }
      }
      .modifier(DragRowSelection(enabled: store.entryEditing, selection: $store.entrySelection))
    }
  }
  @ViewBuilder private func activity(_ events: [GameEvent]) -> some View {
    if events.isEmpty {
      EmptyState(symbol: search.isEmpty ? "clock.arrow.circlepath" : "magnifyingglass",
                 title: search.isEmpty ? "No activity yet" : "No matching entries",
                 buttonTitle: search.isEmpty ? nil : "Clear search", compact: true) { search = "" }
    } else {
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(events) { event in
          DisclosureGroup {
            Text(englishText(event.description)).font(.system(size: 12)).foregroundStyle(.secondary)
              .lineSpacing(4).textSelection(.enabled).padding(.top, 8)
          } label: {
            HStack {
              Text(L(eventTitle(event.kind))).font(.system(size: 13, weight: .medium))
              Spacer()
              Text(dateText(event.at)).foregroundStyle(.secondary).font(.system(size: 11))
            }
          }.padding(.vertical, 12)
          RowDivider()
        }
      }
    }
  }
  private static let eventTitles = [
    "session_completed": "Session completed", "quest_created": "Quest created",
    "plan_committed": "Plan accepted", "plan_changed": "Plan updated",
    "mastery_verified": "Mastery verified", "checkin": "Check-in updated",
    "target_set": "Weekly goal set", "quest_status": "Quest status changed",
    "profile_created": "Profile created", "import": "Data restored",
    "quest_deleted": "Quest deleted",
  ]

  private func eventTitle(_ kind: String) -> String {
    Self.eventTitles[kind] ?? "Activity"
  }
}

private let chartDayFormatter: DateFormatter = {
  let formatter = DateFormatter()
  formatter.locale = Locale(identifier: "en_US_POSIX")
  formatter.calendar = Calendar(identifier: .gregorian)
  formatter.dateFormat = "yyyy-MM-dd"
  return formatter
}()
func chartDate(_ value: String) -> Date {
  chartDayFormatter.date(from: String(value.prefix(10))) ?? .distantPast
}

struct ReferenceButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.modifier(ReferenceFeedback(pressed: configuration.isPressed))
  }
}
private struct ReferenceFeedback: ViewModifier {
  let pressed: Bool
  @State private var hovered = false
  func body(content: Content) -> some View {
    content.foregroundStyle(hovered || pressed ? Color.primary : Color.secondary)
      .background(Color.primary.opacity(pressed ? 0.09 : hovered ? 0.04 : 0), in: RoundedRectangle(cornerRadius: 5))
      .onHover { hovered = $0 }
  }
}
// One arrow for the entire list. Keep every reference a real Button, and
// keep its trailing comma with it when the available width forces a wrap.
private struct ObjectReferences: View {
  let ids: [String]
  let title: (String) -> String?
  let open: (String) -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 6) {
      Image(systemName: "arrow.turn.down.right")
        .font(.system(size: 13)).foregroundStyle(.secondary)
        .padding(.top, 2).accessibilityHidden(true)
      ReferenceFlowLayout {
        ForEach(Array(ids.enumerated()), id: \.element) { offset, id in
          let name = title(id)
          HStack(alignment: .firstTextBaseline, spacing: 0) {
            ObjectReference(title: name ?? L("Missing prerequisite"), enabled: name != nil) {
              open(id)
            }
            if offset < ids.count - 1 {
              Text(verbatim: ",").font(.system(size: 13)).foregroundStyle(.secondary)
                .fixedSize().accessibilityHidden(true)
            }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct ReferenceFlowLayout: Layout {
  private let horizontalSpacing: CGFloat = 4
  private let verticalSpacing: CGFloat = 5

  private func arrangement(width: CGFloat, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
    var frames: [CGRect] = []
    var x: CGFloat = 0
    var y: CGFloat = 0
    var lineHeight: CGFloat = 0
    var usedWidth: CGFloat = 0
    for subview in subviews {
      let ideal = subview.sizeThatFits(.unspecified)
      let itemWidth = min(ideal.width, width)
      let size = subview.sizeThatFits(ProposedViewSize(width: itemWidth, height: nil))
      if x > 0 && x + size.width > width {
        x = 0
        y += lineHeight + verticalSpacing
        lineHeight = 0
      }
      frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
      usedWidth = max(usedWidth, x + size.width)
      x += size.width + horizontalSpacing
      lineHeight = max(lineHeight, size.height)
    }
    return (CGSize(width: usedWidth, height: y + lineHeight), frames)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = max(1, proposal.width ?? .greatestFiniteMagnitude)
    return arrangement(width: width, subviews: subviews).size
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let frames = arrangement(width: max(1, bounds.width), subviews: subviews).frames
    for (subview, frame) in zip(subviews, frames) {
      subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                    anchor: .topLeading, proposal: ProposedViewSize(width: frame.width, height: frame.height))
    }
  }
}

private struct ObjectReference: View {
  let title: String
  var enabled = true
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      Text(verbatim: title).fixedSize(horizontal: false, vertical: true)
        .font(.system(size: 13)).contentShape(Rectangle())
    }.buttonStyle(ReferenceButtonStyle()).pointingHandCursor().disabled(!enabled)
  }
}
struct CollapsibleQuestSteps: View {
  let quest: Quest
  @State private var expanded = true
  @Environment(\.accessibilityReduceMotion) private var reduced
  @AppStorage("motionEffects") private var motion = MotionPreference.system
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Button {
        withAnimation(motion.allowsAnimation(systemReduced: reduced) ? .easeInOut(duration: 0.18) : nil) { expanded.toggle() }
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "chevron.right").rotationEffect(.degrees(expanded ? 90 : 0))
          Text("Steps").font(.system(size: 17, weight: .semibold))
          Spacer()
          Text("\(quest.questSteps.filter { $0.done }.count) / \(quest.questSteps.count)").monospacedDigit().foregroundStyle(.secondary)
        }.contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityValue(expanded ? "Expanded" : "Collapsed").pointingHandCursor()
      // Retain the editor while collapsed, including a step being typed.
      QuestStepsEditor(quest: quest, showsHeading: false)
        .frame(height: expanded ? nil : 0, alignment: .top).clipped()
        .opacity(expanded ? 1 : 0).allowsHitTesting(expanded).accessibilityHidden(!expanded)
    }
  }
}

private struct JournalEntryText: NSViewRepresentable {
  let text: String
  let edit: () -> Void
  let delete: () -> Void
  func makeNSView(context: Context) -> JournalTextView {
    let view = JournalTextView()
    view.isEditable = false
    view.isSelectable = true
    view.isRichText = false
    view.drawsBackground = false
    view.textContainerInset = .zero
    view.textContainer?.lineFragmentPadding = 0
    view.isHorizontallyResizable = false
    view.isVerticallyResizable = true
    view.textContainer?.widthTracksTextView = true
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = 5
    view.defaultParagraphStyle = paragraph
    view.font = .systemFont(ofSize: 14)
    view.textColor = .labelColor
    return view
  }
  func updateNSView(_ view: JournalTextView, context: Context) {
    if view.string != text { view.string = text }
    view.editEntry = edit
    view.deleteEntry = delete
  }
  func sizeThatFits(_ proposal: ProposedViewSize, nsView view: JournalTextView, context: Context) -> CGSize? {
    guard let width = proposal.width, width > 0, let container = view.textContainer, let manager = view.layoutManager else { return nil }
    container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
    manager.ensureLayout(for: container)
    return CGSize(width: width, height: max(22, ceil(manager.usedRect(for: container).height)))
  }
}
private final class JournalTextView: NSTextView {
  var editEntry: () -> Void = {}
  var deleteEntry: () -> Void = {}
  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = super.menu(for: event) ?? NSMenu()
    menu.addItem(.separator())
    for (title, action) in [(L("Edit"), #selector(editJournalEntry)), (L("Delete"), #selector(deleteJournalEntry))] {
      let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
      item.target = self
      menu.addItem(item)
    }
    return menu
  }
  @objc private func editJournalEntry() { editEntry() }
  @objc private func deleteJournalEntry() { deleteEntry() }
}
