import AppKit
import SwiftUI

struct SidebarIsland: View {
  @EnvironmentObject private var store: Store
  @Environment(\.colorScheme) private var scheme
  @SceneStorage("mainSidebarWidth") private var savedWidth = 204.0
  @State private var dragStartWidth: CGFloat?
  @State private var resizingWidth: CGFloat?
  @State private var versionGesture = ProfileVersionGesture()
  @State private var versionVisible = false
  @State private var versionDismiss: Task<Void, Never>?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let profile: Profile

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
        Color.clear.frame(height: 32)
          .background { WindowDragRegion() }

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
      .frame(width: resizingWidth ?? boundedWidth(savedWidth))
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
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private var account: some View {
    let selected = store.page == .character
    return Button {
      store.navigate(.character)
      if versionGesture.press(at: ProcessInfo.processInfo.systemUptime) { revealVersion() }
    } label: {
      HStack(spacing: 8) {
        ProfileAvatar(encodedImage: profile.avatar, size: 32, circular: true)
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
        Text(verbatim: "ASCEND \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")")
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 10).padding(.vertical, 6)
          .background(.regularMaterial, in: Capsule())
          .offset(y: -24)
          .transition(.opacity)
          .allowsHitTesting(false)
      }
    }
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
            if dragStartWidth == nil { dragStartWidth = boundedWidth(savedWidth) }
            resizingWidth = boundedWidth((dragStartWidth ?? savedWidth) + value.translation.width)
          }
          .onEnded { value in
            savedWidth = boundedWidth((dragStartWidth ?? savedWidth) + value.translation.width)
            resizingWidth = nil
            dragStartWidth = nil
          }
      )
      .accessibilityLabel("Adjust divider")
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment: savedWidth = boundedWidth(savedWidth + 16)
        case .decrement: savedWidth = boundedWidth(savedWidth - 16)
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

  private func boundedWidth(_ width: CGFloat) -> CGFloat { min(max(width, 180), 250) }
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

struct WorkspaceWindowChrome: ViewModifier {
  @ViewBuilder func body(content: Content) -> some View {
    if #available(macOS 26, *) {
      content
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .background { UnifiedWindowToolbar().allowsHitTesting(false) }
    } else {
      content
    }
  }
}

@available(macOS 26, *)
private struct UnifiedWindowToolbar: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView { ChromeView() }
  func updateNSView(_ nsView: NSView, context: Context) {}

  private final class ChromeView: NSView {
    private let toolbarIdentifier = NSToolbar.Identifier("ASCEND.WindowChrome")

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if let window {
        NotificationCenter.default.removeObserver(self, name: nil, object: window)
      }
      super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window else { return }
      let notifications = NotificationCenter.default
      for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
        notifications.addObserver(
          self, selector: #selector(fullScreenDidChange), name: name, object: window)
      }

      // An empty unified toolbar lets AppKit inset the real window buttons.
      DispatchQueue.main.async { [weak self, weak window] in
        guard let self, let window, self.window === window else { return }
        if window.toolbar == nil {
          let toolbar = NSToolbar(identifier: self.toolbarIdentifier)
          toolbar.allowsUserCustomization = false
          window.toolbarStyle = .unified
          window.toolbar = toolbar
          window.titlebarAppearsTransparent = true
          window.titlebarSeparatorStyle = .none
        }
        self.updateChrome(for: window)
      }
    }

    @objc private func fullScreenDidChange(_ notification: Notification) {
      if let window { updateChrome(for: window) }
    }

    private func updateChrome(for window: NSWindow) {
      let fullScreen = window.styleMask.contains(.fullScreen)
      // In full screen AppKit can draw the empty toolbar over the workspace header.
      if let toolbar = window.toolbar, toolbar.identifier == toolbarIdentifier {
        toolbar.isVisible = !fullScreen
      }

      // macOS 27 exposes the window-frame radius through this AppKit selector.
      // Keep the native shape when the selector is unavailable.
      guard #available(macOS 27, *) else { return }
      let selector = NSSelectorFromString("_setCornerRadius:")
      guard window.responds(to: selector), let implementation = window.method(for: selector)
      else { return }
      typealias SetRadius = @convention(c) (AnyObject, Selector, Double) -> Void
      unsafeBitCast(implementation, to: SetRadius.self)(window, selector, fullScreen ? 0 : 28)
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
