import AppKit
import SwiftUI

/// Tracks the macOS appearance so "System" can apply a concrete light or dark scheme.
/// Passing nil to preferredColorScheme leaves part of the window on the previous theme
/// until the window resigns key or the tab changes.
@MainActor final class SystemAppearance: ObservableObject {
  @Published private(set) var scheme: ColorScheme = SystemAppearance.current
  private var token: NSObjectProtocol?
  init() {
    token = DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.scheme = SystemAppearance.current }
    }
  }
  static var current: ColorScheme {
    UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" ? .dark : .light
  }
  func resolved(_ stored: String) -> ColorScheme {
    switch stored {
    case "dark": .dark
    case "light": .light
    default: scheme
    }
  }
  isolated deinit {
    if let token { DistributedNotificationCenter.default().removeObserver(token) }
  }
}

// Only the currently hovered enabled control owns the hand cursor. Avoid a
// global NSCursor push/pop stack: views can disappear or become disabled in
// a different order when forms, popovers and navigation change.
@MainActor private enum ButtonCursorOwner {
  private static var current: UUID?

  static func enter(_ id: UUID) {
    current = id
    NSCursor.pointingHand.set()
  }

  static func leave(_ id: UUID) {
    guard current == id else { return }
    current = nil
    // Do not overwrite a text, resize or drag cursor already chosen elsewhere.
    if NSCursor.current == NSCursor.pointingHand { NSCursor.arrow.set() }
  }
}

private struct PointingHandCursor: ViewModifier {
  @Environment(\.isEnabled) private var enabled
  @State private var id = UUID()
  @State private var hovered = false

  func body(content: Content) -> some View {
    content
      .onContinuousHover { phase in
        switch phase {
        case .active:
          hovered = true
          if enabled { ButtonCursorOwner.enter(id) }
        case .ended:
          hovered = false
          ButtonCursorOwner.leave(id)
        }
      }
      .onChange(of: enabled) { value in
        if value && hovered { ButtonCursorOwner.enter(id) }
        else { ButtonCursorOwner.leave(id) }
      }
      .onDisappear {
        hovered = false
        ButtonCursorOwner.leave(id)
      }
  }
}

extension View {
  /// Preserve the existing Button style, action, focus and hit testing.
  func pointingHandCursor() -> some View { modifier(PointingHandCursor()) }
}

enum AppStyle {
  private static let lightAccent = NSColor(white: 0.23, alpha: 1)
  static let accent = adaptive(dark: .white, light: lightAccent)
  static let mint = adaptive(dark: NSColor(srgbRed: 0.21, green: 0.66, blue: 0.52, alpha: 1),
                             light: NSColor(srgbRed: 0.08, green: 0.41, blue: 0.33, alpha: 1))
  static let amber = adaptive(dark: NSColor(srgbRed: 0.81, green: 0.53, blue: 0.21, alpha: 1),
                              light: NSColor(srgbRed: 0.53, green: 0.31, blue: 0.07, alpha: 1))
  static let missed = adaptive(dark: NSColor(srgbRed: 0.86, green: 0.35, blue: 0.32, alpha: 1),
                               light: NSColor(srgbRed: 0.66, green: 0.21, blue: 0.20, alpha: 1))

  static func progressInk(scheme: ColorScheme) -> Color {
    scheme == .dark ? .white : .black
  }

  static func accentColor(scheme: ColorScheme) -> NSColor {
    scheme == .dark ? .white : lightAccent
  }

  private static func adaptive(dark: NSColor, light: NSColor) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
      appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
    })
  }
}

struct WorkspaceAppearance: ViewModifier {
  let scheme: ColorScheme

  func body(content: Content) -> some View {
    content
      .preferredColorScheme(scheme)
      .tint(Color(nsColor: AppStyle.accentColor(scheme: scheme)))
      .onAppear { refreshCaretColor(scheme) }
      .onChange(of: scheme, perform: refreshCaretColor)
  }

  @MainActor private func refreshCaretColor(_ scheme: ColorScheme) {
    let color = AppStyle.accentColor(scheme: scheme)
    for window in NSApp.windows {
      guard let editor = window.firstResponder as? NSTextView, editor.isEditable else { continue }
      // AppKit's shared field editor keeps its insertion-point color until the focus moves.
      editor.insertionPointColor = color
    }
  }
}

/// Keep the native switch at the trailing edge, independently of label length.
struct TrailingSwitchStyle: ToggleStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 16) {
      configuration.label.frame(maxWidth: .infinity, alignment: .leading)
      Toggle(isOn: configuration.$isOn) { configuration.label }
        .labelsHidden().toggleStyle(.switch).fixedSize()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Neutral selection colors, independent of the system accent.
enum SelectionPalette {
  static func background(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? .white : Color(white: 0.89)
  }

  static func foreground(_ scheme: ColorScheme) -> Color {
    Color.black
  }
}

enum AppChrome {
  static func canvas(scheme: ColorScheme) -> Color {
    Color(nsColor: windowBackground(scheme: scheme))
  }

  static func windowBackground(scheme: ColorScheme) -> NSColor {
    NSColor(white: scheme == .dark ? 0.058 : 0.955, alpha: 1)
  }

  static func sessionSurface(scheme: ColorScheme) -> Color {
    scheme == .dark ? Color(white: 0.09) : .white
  }

  static func island(scheme: ColorScheme) -> Color {
    scheme == .dark ? Color(white: 0.164) : .white
  }

  static func sidebar(scheme: ColorScheme) -> Color {
    scheme == .dark ? sessionSurface(scheme: scheme) : .white
  }

  static func cardStroke(scheme: ColorScheme) -> Color {
    scheme == .dark ? Color.primary.opacity(0.085) : Color(white: 0.86)
  }

  static func inputSurface(scheme: ColorScheme) -> Color {
    scheme == .dark ? Color.primary.opacity(0.035) : Color(white: 0.935)
  }

  static func controlStroke(scheme: ColorScheme) -> Color {
    scheme == .dark ? Color.primary.opacity(0.13) : Color(white: 0.77)
  }

  static func controlInk(scheme: ColorScheme) -> Color {
    scheme == .dark ? .white : Color(white: 0.16)
  }

  static let lightTrack = Color(white: 0.78)
}

struct HintButton: View {
  @Environment(\.locale) private var locale
  let text: String
  @State private var shown = false
  var body: some View {
    let _ = locale
    Button {
      shown.toggle()
    } label: {
      Image(systemName: "exclamationmark.circle")
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.secondary)
        .frame(width: 16, height: 16)
    }
    .buttonStyle(.borderless)
    .accessibilityLabel("Details").pointingHandCursor()
    .popover(isPresented: $shown) {
      Text(L(text))
        .font(.system(size: 13))
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 260, alignment: .leading)
        .padding(14)
    }
  }
}

struct PencilButton: View {
  var label: LocalizedStringKey
  var action: () -> Void
  var body: some View {
    Button(action: action) {
      Image(systemName: "pencil")
        .font(.system(size: 12, weight: .semibold))
        .frame(width: 26, height: 26)
    }
    .buttonStyle(.borderless)
    .help(label)
    .accessibilityLabel(Text(label)).pointingHandCursor()
  }
}

struct CanvasSection<Content: View>: View {
  @Environment(\.locale) private var locale
  let title: String
  var detail: String? = nil
  @ViewBuilder let content: () -> Content
  var body: some View {
    let _ = locale
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        Text(L(title)).font(.system(size: 15, weight: .semibold)).lineLimit(2)
          .accessibilityAddTraits(.isHeader)
        Spacer(minLength: 12)
        if let detail { Text(L(detail)).font(.system(size: 12)).foregroundStyle(.secondary) }
      }
      content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct ScreenLayout<Content: View>: View {
  var topPadding: CGFloat = 20
  var trailingPadding: CGFloat = 0
  var bottomPadding: CGFloat = 36
  @ViewBuilder let content: () -> Content
  var body: some View {
    WorkspaceScrollView {
      VStack(alignment: .leading, spacing: 28, content: content)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, topPadding)
        .padding(.trailing, trailingPadding)
        .padding(.bottom, bottomPadding)
        .frame(maxWidth: .infinity, alignment: .top)
    }


  }
}

/// Full-height pages use the same scrolling root as Analytics and Balance,
/// so the window toolbar keeps one scroll-edge treatment instead of a solid bar.
struct PageFrame<Content: View>: View {
  var showsIndicators = true
  @ViewBuilder let content: () -> Content
  @ViewBuilder var body: some View {
    if #available(macOS 14, *) {
      WorkspaceScrollView(.vertical, showsIndicators: showsIndicators) { content().containerRelativeFrame(.vertical, alignment: .top) }
    } else {
      WorkspaceScrollView(.vertical, showsIndicators: showsIndicators) { content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top) }
    }
  }
}

struct ThemeChooser: View {
  @Environment(\.locale) private var locale
  @AppStorage("appearance") private var appearance = "system"
  var body: some View {
    let _ = locale
    VStack(spacing: 16) {
      HStack(spacing: 8) {
        themeTab("System", "circle.lefthalf.filled", "system")
        themeTab("Dark", "moon.stars", "dark")
        themeTab("Light", "sun.max", "light")
      }
    }
  }
  private func themeTab(_ title: String, _ symbol: String, _ value: String) -> some View {
    let selected = appearance == value
    return Button {
      appearance = value
    } label: {
      HStack(spacing: 6) {
        Image(systemName: symbol).font(.system(size: 14, weight: .medium))
        Text(L(title)).font(.system(size: 14, weight: .medium))
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 9)
      .foregroundStyle(selected ? Color.primary : Color.secondary)
      .background(selected ? AppStyle.accent.opacity(0.13) : .clear, in: Capsule())
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : []).pointingHandCursor()
  }

}

struct StatusPill: View {
  @Environment(\.locale) private var locale
  let title: String
  var color: Color = AppStyle.accent
  var symbol: String? = nil
  var body: some View {
    let _ = locale
    HStack(spacing: 5) {
      if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .semibold)) }
      Text(L(title)).font(.system(size: 11, weight: .medium))
    }
    .foregroundStyle(color).padding(.horizontal, 9).padding(.vertical, 5)
    .background(color.opacity(0.11), in: Capsule()).fixedSize()
  }
}

enum QuestStatusIcon: String {
  case completed = "rosette"
  case missed = "clock.badge.exclamationmark"
  case cancelled = "minus.circle"
  case paused = "pause.circle"
  case active = "timer"

  var color: Color {
    switch self {
    case .completed: AppStyle.mint
    case .missed: AppStyle.missed
    case .cancelled, .paused: .secondary
    case .active: AppStyle.accent
    }
  }
}

struct ProgressTrack: View {
  @AppStorage("motionEffects") private var motion = MotionPreference.system
  @Environment(\.colorScheme) private var scheme
  @Environment(\.locale) private var locale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let value: Double
  var total: Double = 100
  var color: Color = .white
  var height: CGFloat = 6
  var animate = true
  private var fraction: Double {
    guard value.isFinite, total.isFinite, total > 0 else { return 0 }
    return min(max(value / total, 0), 1)
  }
  var body: some View {
    let _ = locale
    let monochrome = color == .white
    let fill = monochrome ? AppStyle.progressInk(scheme: scheme) : color
    GeometryReader { proxy in
      ZStack(alignment: .leading) {
        Capsule().fill(monochrome && scheme == .light ? AppChrome.lightTrack : Color.primary.opacity(0.065))
        Capsule().fill(
          LinearGradient(
            colors: [monochrome ? fill : fill.opacity(0.7), fill], startPoint: .leading, endPoint: .trailing)
        ).frame(width: max(0, proxy.size.width * fraction))
      }
    }.frame(height: height).animation(!motion.allowsAnimation(systemReduced: reduceMotion) || !animate ? nil : .easeOut(duration: 0.2), value: fraction)
      .accessibilityElement().accessibilityLabel("Progress").accessibilityValue(
        L("%d percent", Int(fraction * 100)))
  }
}

struct EmptyState: View {
  @Environment(\.locale) private var locale
  let symbol: String
  let title: String
  var message: String? = nil
  var buttonTitle: String? = nil
  var compact = false
  var action: (() -> Void)? = nil
  var body: some View {
    let _ = locale
    VStack(alignment: compact ? .leading : .center, spacing: compact ? 8 : 12) {
      if !compact {
        Image(systemName: symbol)
          .font(.system(size: 28, weight: .light))
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
          .padding(.bottom, 4)
      }
      Text(L(title)).font(.system(size: compact ? 13 : 19, weight: compact ? .medium : .semibold))
        .foregroundStyle(compact ? Color.secondary : Color.primary)
      if let message {
        Text(L(message)).font(.system(size: 13)).foregroundStyle(.secondary)
          .lineSpacing(3)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: 340, alignment: compact ? .leading : .center)
      }
      if let buttonTitle, let action {
        Button(L(buttonTitle), action: action)
          .buttonStyle(.bordered)
          .controlSize(.regular).pointingHandCursor()
      }
    }
    .multilineTextAlignment(compact ? .leading : .center)
    .padding(.vertical, compact ? 8 : 58)
    .frame(maxWidth: .infinity, maxHeight: compact ? nil : .infinity,
      alignment: compact ? .leading : .center)
  }
}

enum WorkspaceHeaderLayout {
  static let sidebarInset = WorkspaceWindowSizing.sidebarInset
  static let controlSize: CGFloat = 40
  static let sideInset = WorkspaceWindowSizing.sideInset
  static let topInset: CGFloat = 8
  static let bottomInset: CGFloat = 10
}

struct CanvasTabs<Value: Hashable>: View {
  let options: [(title: LocalizedStringKey, value: Value)]
  @Binding var selection: Value
  let label: LocalizedStringKey
  var attentionValue: Value? = nil
  @FocusState private var focused: Value?

  var body: some View {
    HStack(spacing: 0) {
      ForEach(options, id: \.value) { option in
        let selected = selection == option.value
        Button {
          selection = option.value
        } label: {
          Text(option.title)
            .font(.system(size: 12, weight: selected ? .semibold : .medium))
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .contentShape(Rectangle())
            .overlay(alignment: .topTrailing) {
              if option.value == attentionValue {
                Circle().fill(AppStyle.amber).frame(width: 4, height: 4)
                  .padding(.trailing, 4).accessibilityHidden(true)
              }
            }
            .overlay(alignment: .bottom) {
              if selected {
                Capsule().fill(AppStyle.accent).frame(width: 18, height: 2)
              }
            }
        }
        .buttonStyle(.plain)
        .focused($focused, equals: option.value)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(option.value == attentionValue ? Text("Needs attention") : Text("")).pointingHandCursor()
      }
    }
    .onMoveCommand { direction in
      guard let current = options.firstIndex(where: { $0.value == selection }) else { return }
      let next: Int
      switch direction {
      case .left: next = current - 1
      case .right: next = current + 1
      default: return
      }
      guard options.indices.contains(next) else { return }
      selection = options[next].value
      focused = selection
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(label))
  }
}

struct RowDivider: View {
  @Environment(\.displayScale) private var displayScale
  var body: some View {
    Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1 / displayScale)
      .accessibilityHidden(true)
  }
}
