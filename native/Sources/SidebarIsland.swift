import AppKit
import ObjectiveC
import SwiftUI

struct SidebarIsland: View {
  @EnvironmentObject private var store: Store
  @Environment(\.colorScheme) private var scheme
  @State private var dragStartWidth: CGFloat?
  @State private var resizingWidth: CGFloat?
  @State private var versionGesture = ProfileVersionGesture()
  @State private var versionVisible = false
  @State private var versionDismiss: Task<Void, Never>?
  @Environment(\.accessibilityReduceMotion) private var systemReducedMotion
  @AppStorage("motionEffects") private var motionPreference = MotionPreference.system
  private var reduceMotion: Bool { !motionPreference.allowsAnimation(systemReduced: systemReducedMotion) }
  let profile: Profile
  @Binding var savedWidth: Double
  let windowWidth: CGFloat
  let isFullScreen: Bool

  private let inset = WorkspaceHeaderLayout.sidebarInset
  private var shape: RoundedRectangle {
    if #available(macOS 26, *) {
      RoundedRectangle(cornerRadius: 18, style: .continuous)
    } else {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
    }
  }

  @FocusState private var focusedPage: Page?

  private var selectedPage: Page { store.page ?? .dashboard }

  var body: some View {
    HStack(spacing: 0) {
      VStack(spacing: 0) {
        if !isFullScreen {
          Color.clear.frame(height: 32)
            .background { WindowDragRegion() }
        }

        WorkspaceScrollView {
          VStack(spacing: 3) {
            ForEach(Page.menu) { page in
              pageRow(page)
            }
          }
          .padding(.horizontal, 8)
          .padding(.vertical, 4)
        }
        .frame(maxHeight: .infinity)
        .accessibilityLabel("Sidebar")
        .onMoveCommand { direction in
          guard let focusedPage, let index = Page.menu.firstIndex(of: focusedPage) else { return }
          let next: Int
          switch direction {
          case .up: next = index - 1
          case .down: next = index + 1
          default: return
          }
          guard Page.menu.indices.contains(next) else { return }
          let page = Page.menu[next]
          self.focusedPage = page
          store.navigate(page)
        }

        account
      }
      .frame(width: resizingWidth ?? WorkspaceWindowSizing.boundedSidebarWidth(CGFloat(savedWidth)))
      .clipShape(shape)
      .background(AppChrome.sidebar(scheme: scheme), in: shape)
      .overlay { shape.strokeBorder(AppChrome.cardStroke(scheme: scheme)).allowsHitTesting(false) }

      resizeHandle
    }
    .padding(.leading, inset)
    .padding(.vertical, inset)
    .onDisappear { versionDismiss?.cancel(); versionDismiss = nil; versionVisible = false; versionGesture = ProfileVersionGesture() }
  }

  private func pageRow(_ page: Page) -> some View {
    let selected = selectedPage == page
    return Button {
      store.navigate(page)
    } label: {
      HStack(spacing: 10) {
        Image(systemName: page.symbol)
          .font(.system(size: 16, weight: .regular))
          .frame(width: 20)
          .foregroundStyle(selected ? SelectionPalette.foreground(scheme) : Color.secondary)
        Text(LocalizedStringKey(page.rawValue))
          .font(.system(size: 13, weight: selected ? .semibold : .medium))
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      .foregroundStyle(selected ? SelectionPalette.foreground(scheme) : Color.primary)
      .padding(.horizontal, 9)
      .frame(height: 37)
      .background(selected ? SelectionPalette.background(scheme) : Color.clear,
                  in: RoundedRectangle(cornerRadius: 9))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .focused($focusedPage, equals: page)
    .accessibilityAddTraits(selected ? .isSelected : []).pointingHandCursor()
  }

  private var account: some View {
    let selected = store.page == .character
    return Button {
      store.navigate(.character)
      if versionGesture.press(at: ProcessInfo.processInfo.systemUptime) { revealVersion() }
    } label: {
      HStack(spacing: 8) {
        ProfileAvatar(encodedImage: profile.avatar, name: profile.name, size: 32, circular: true)
          .accessibilityHidden(true)
        Group {
          if profile.name.isEmpty { Text("Character") } else { Text(verbatim: profile.name) }
        }
          .font(.system(size: 13, weight: .medium))
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      .foregroundStyle(selected ? SelectionPalette.foreground(scheme) : Color.primary)
      .padding(8)
      .background {
        RoundedRectangle(cornerRadius: 9)
          .fill(selected ? SelectionPalette.background(scheme) : Color.clear)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .padding(8)
    .overlay(alignment: .top) {
      if versionVisible {
        Text(verbatim: "ASCEND \(Bundle.main.object(forInfoDictionaryKey: "ASCENDProductVersion") as? String ?? "—")")
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 10).padding(.vertical, 6)
          .background(.regularMaterial, in: Capsule())
          .offset(y: -24)
          .transition(.opacity)
          .allowsHitTesting(false)
      }
    }.pointingHandCursor()
  }

  private func revealVersion() {
    versionDismiss?.cancel()
    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { versionVisible = true }
    versionDismiss = Task { @MainActor in
      do { try await Task.sleep(nanoseconds: 2_500_000_000) } catch { return }
      guard !Task.isCancelled else { return }
      withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { versionVisible = false }
      versionDismiss = nil
    }
  }

  private var resizeHandle: some View {
    let handle = Color.clear
      .frame(width: inset)
      .frame(maxHeight: .infinity)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
          .onChanged { value in
            if dragStartWidth == nil { dragStartWidth = WorkspaceWindowSizing.boundedSidebarWidth(CGFloat(savedWidth)) }
            resizingWidth = boundedWidth((dragStartWidth ?? CGFloat(savedWidth)) + value.translation.width)
          }
          .onEnded { value in
            savedWidth = Double(boundedWidth((dragStartWidth ?? CGFloat(savedWidth)) + value.translation.width))
            resizingWidth = nil
            dragStartWidth = nil
          }
      )
      .accessibilityLabel("Adjust divider")
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment: savedWidth = Double(boundedWidth(CGFloat(savedWidth) + 16))
        case .decrement: savedWidth = Double(boundedWidth(CGFloat(savedWidth) - 16))
        @unknown default: break
        }
      }
    return Group {
      if #available(macOS 15, *) {
        handle.pointerStyle(.columnResize)
      } else {
        handle
      }
    }
  }

  private func boundedWidth(_ width: CGFloat) -> CGFloat {
    min(WorkspaceWindowSizing.boundedSidebarWidth(width),
        WorkspaceWindowSizing.maximumSidebarWidth(in: windowWidth))
  }
}

struct WorkspaceHeader<Content: View>: View {
  @ViewBuilder let content: () -> Content

  var body: some View {
    HStack(spacing: 10, content: content)
      .frame(height: WorkspaceHeaderLayout.controlSize)
      .padding(.leading, WorkspaceHeaderLayout.sideInset)
      .padding(.trailing, WorkspaceHeaderLayout.sideInset)
      .padding(.top, WorkspaceHeaderLayout.topInset)
      .padding(.bottom, WorkspaceHeaderLayout.bottomInset)
      .background { WindowDragRegion() }
  }
}

/// Use AppKit's own window outline, shadow and corner radius, rather than a
/// rounded mask on the SwiftUI content (which would leave a rectangular window).
struct MainWindowConfiguration: NSViewRepresentable {
  let minimumWidth: CGFloat
  let scheme: ColorScheme
  @Binding var isFullScreen: Bool

  func makeNSView(context: Context) -> ConfigurationView {
    let view = ConfigurationView()
    view.configure(minimumWidth: minimumWidth, background: AppChrome.windowBackground(scheme: scheme),
                   isFullScreen: $isFullScreen)
    return view
  }

  func updateNSView(_ view: ConfigurationView, context: Context) {
    view.configure(minimumWidth: minimumWidth, background: AppChrome.windowBackground(scheme: scheme),
                   isFullScreen: $isFullScreen)
  }

  final class ConfigurationView: NSView, NSToolbarDelegate {
    private let toolbarIdentifier = NSToolbar.Identifier("ASCEND.WindowChrome")
    private var chromeToolbar: NSToolbar?
    private var updateScheduled = false
    private weak var cornerOverrideWindow: NSWindow?
    private var cornerOverrideActive = false
    private var cornerOverrideAttempted = false
    private let windowCornerRadius: Double = 26
    private let cornerRadiusSetter = NSSelectorFromString("_setCornerRadius:")
    private var minimumWidth = WorkspaceWindowSizing.minimumWidth(sidebarWidth: WorkspaceWindowSizing.defaultSidebarWidth)
    private var background = NSColor.windowBackgroundColor
    private var fullScreenBinding: Binding<Bool>?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if let window {
        if window !== newWindow {
          clearCornerOverride(for: window)
          cornerOverrideAttempted = false
        }
        NotificationCenter.default.removeObserver(self, name: nil, object: window)
      }
      super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window else { return }
      let center = NotificationCenter.default
      for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
        center.addObserver(self, selector: #selector(windowChromeDidChange), name: name, object: window)
      }
      if #available(macOS 26, *) {
        center.addObserver(self, selector: #selector(windowChromeDidChange),
                           name: NSWindow.didUpdateNotification, object: window)
      }
      publishFullScreen()
      applyConfiguration()
      // SwiftUI can finish configuring the scene after the view is attached.
      scheduleConfiguration()
    }

    private func scheduleConfiguration() {
      guard !updateScheduled else { return }
      updateScheduled = true
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.updateScheduled = false
        self.applyConfiguration()
      }
    }

    private func publishFullScreen() {
      // Do not write SwiftUI state during NSViewRepresentable attachment.
      DispatchQueue.main.async { [weak self] in
        guard let self, let window = self.window, let binding = self.fullScreenBinding else { return }
        let value = window.styleMask.contains(.fullScreen)
        if binding.wrappedValue != value { binding.wrappedValue = value }
      }
    }

    @objc private func windowChromeDidChange(_ notification: Notification) {
      if notification.name == NSWindow.didEnterFullScreenNotification ||
         notification.name == NSWindow.didExitFullScreenNotification {
        publishFullScreen()
      }
      guard #available(macOS 26, *), let window else { return }
      if notification.name == NSWindow.didExitFullScreenNotification {
        cornerOverrideAttempted = false
        scheduleConfiguration()
        return
      }
      let fullScreen = window.styleMask.contains(.fullScreen)
      if fullScreen {
        if cornerOverrideActive || (window.toolbar === chromeToolbar && window.toolbar?.isVisible == true) {
          scheduleConfiguration()
        }
      } else if !cornerOverrideAttempted || chromeToolbar == nil || window.toolbar !== chromeToolbar ||
                  window.toolbarStyle != .unified || window.toolbar?.isVisible != true ||
                  !window.titlebarAppearsTransparent || window.titleVisibility != .hidden ||
                  window.titlebarSeparatorStyle != .none {
        scheduleConfiguration()
      }
    }

    // AppKit has no public per-window radius setter. On macOS 26, use the
    // optional native corner-mask override on this window alone, rather than
    // clipping SwiftUI content or changing system-wide preferences. The
    // selector can disappear in a future release; retain native chrome then.
    @available(macOS 26, *)
    @discardableResult
    private func setNativeCornerRadius(_ radius: Double, for window: NSWindow) -> Bool {
      guard window.responds(to: cornerRadiusSetter),
            let method = class_getInstanceMethod(type(of: window), cornerRadiusSetter),
            method_getNumberOfArguments(method) == 3 else { return false }
      // Verify the private method's ABI before calling. On arm64, CGFloat is
      // encoded as a double. Fall back to the system radius if it changes.
      var resultType = [CChar](repeating: 0, count: 16)
      var argumentType = [CChar](repeating: 0, count: 16)
      resultType.withUnsafeMutableBufferPointer {
        method_getReturnType(method, $0.baseAddress!, $0.count)
      }
      argumentType.withUnsafeMutableBufferPointer {
        method_getArgumentType(method, 2, $0.baseAddress!, $0.count)
      }
      guard resultType[0] == 118, resultType[1] == 0, // v (void)
            argumentType[0] == 100, argumentType[1] == 0 else { return false } // d (double)
      typealias Setter = @convention(c) (AnyObject, Selector, Double) -> Void
      let implementation = method_getImplementation(method)
      unsafeBitCast(implementation, to: Setter.self)(window, cornerRadiusSetter, radius)
      window.invalidateShadow()
      return true
    }

    private func clearCornerOverride(for window: NSWindow) {
      guard #available(macOS 26, *), cornerOverrideActive, cornerOverrideWindow === window else { return }
      cornerOverrideActive = false
      cornerOverrideWindow = nil
      // Zero removes the override; AppKit handles fullscreen geometry itself.
      setNativeCornerRadius(0, for: window)
    }

    @available(macOS 26, *)
    private func configureCornerRadius(for window: NSWindow) {
      if window.styleMask.contains(.fullScreen) {
        clearCornerOverride(for: window)
        return
      }
      // Apply explicitly even if the cached system radius already reports 26.
      // Attempt only once per window/chrome transition to avoid update loops
      // on systems which accept the selector but do not honor the override.
      guard !cornerOverrideAttempted else { return }
      cornerOverrideAttempted = true
      if setNativeCornerRadius(windowCornerRadius, for: window) {
        cornerOverrideWindow = window
        cornerOverrideActive = true
      }
    }

    // A real, visible unified toolbar selects AppKit's large window-corner
    // geometry on macOS 26. A flexible space keeps the toolbar visually empty.
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
      [.flexibleSpace]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
      [.flexibleSpace]
    }

    @available(macOS 26, *)
    private func configureToolbar(for window: NSWindow) {
      if window.styleMask.contains(.fullScreen) {
        if let toolbar = chromeToolbar, window.toolbar === toolbar, toolbar.isVisible {
          toolbar.isVisible = false
        }
        return
      }
      let toolbar: NSToolbar
      if let existing = chromeToolbar {
        toolbar = existing
      } else {
        toolbar = NSToolbar(identifier: toolbarIdentifier)
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        chromeToolbar = toolbar
      }
      // Do not skip an existing SwiftUI toolbar: it may be hidden or compact.
      if window.toolbar !== toolbar {
        window.toolbar = toolbar
        cornerOverrideAttempted = false
      }
      if window.toolbarStyle != .unified {
        window.toolbarStyle = .unified
        cornerOverrideAttempted = false
      }
      if !toolbar.isVisible {
        toolbar.isVisible = true
        cornerOverrideAttempted = false
      }
    }

    func configure(minimumWidth: CGFloat, background: NSColor, isFullScreen: Binding<Bool>) {
      self.minimumWidth = minimumWidth
      self.background = background
      self.fullScreenBinding = isFullScreen
      scheduleConfiguration()
    }

    private func applyConfiguration() {
      guard let window else { return }
      if !window.styleMask.contains(.fullScreen) {
        let style = window.styleMask.union([.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
        if window.styleMask != style {
          window.styleMask = style
          cornerOverrideAttempted = false
        }
      }
      if #available(macOS 26, *) { configureToolbar(for: window) }
      if !window.styleMask.contains(.fullScreen) {
        if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
        if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
        if window.titlebarSeparatorStyle != .none { window.titlebarSeparatorStyle = .none }
      }
      if !window.isOpaque { window.isOpaque = true }
      if !window.hasShadow { window.hasShadow = true }
      if window.backgroundColor != background { window.backgroundColor = background }
      if #available(macOS 26, *) { configureCornerRadius(for: window) }
      let minimum = NSSize(width: minimumWidth, height: WorkspaceWindowSizing.minimumHeight)
      if window.contentMinSize != minimum { window.contentMinSize = minimum }
    }
  }
}

struct WindowDragRegion: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView { DragView() }
  func updateNSView(_ nsView: NSView, context: Context) {}

  private final class DragView: NSView {
    override func mouseDown(with event: NSEvent) {
      guard let window else { return }
      if event.clickCount == 2 {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": window.miniaturize(nil)
        case "None": break
        default: window.performZoom(nil)
        }
      } else {
        window.performDrag(with: event)
      }
    }
  }
}
