import AppKit
import QuartzCore
import SwiftUI

/// A single style for every SwiftUI scroll viewport. The probe lives inside the
/// document so enclosingScrollView resolves the exact scroll view (even nested
/// code blocks). No per-scroll SwiftUI state or whole-window view traversal.
struct WorkspaceScrollView<Content: View>: View {
  let axes: Axis.Set
  let showsIndicators: Bool
  @ViewBuilder let content: () -> Content

  init(_ axes: Axis.Set = .vertical, showsIndicators: Bool = true,
       @ViewBuilder content: @escaping () -> Content) {
    self.axes = axes; self.showsIndicators = showsIndicators; self.content = content
  }

  var body: some View {
    let view = ScrollView(axes, showsIndicators: showsIndicators) {
      content().background {
        WorkspaceScrollProbe(horizontal: axes == .horizontal).allowsHitTesting(false)
      }
    }
    if #available(macOS 26, *) {
      view.scrollBounceBehavior(.basedOnSize).scrollEdgeEffectHidden(true, for: .all)
    } else if #available(macOS 14, *) {
      view.scrollBounceBehavior(.basedOnSize)
    } else { view }
  }
}

/// Keep native dragging, momentum, accessibility and overlay autohiding.
/// Fade the clip's contents, not a painted overlay or the scrollbar itself.
@MainActor final class WorkspaceScrollDecoration: NSObject {
  private weak var scroll: NSScrollView?
  private weak var document: NSView?
  private let gradient = CAGradientLayer()
  private let horizontal: Bool
  private var pending = false
  private var previousBounds: CGRect?
  private var previousFade: ScrollEdgeFade?
  private var previousFlipped: Bool?

  init(horizontal: Bool = false) { self.horizontal = horizontal; super.init() }

  func attach(to view: NSScrollView) {
    // SwiftUI may restyle or replace scrollers without replacing the viewport.
    // Apply the style even when this probe is already attached.
    applyScrollerStyle(to: view)
    guard scroll !== view || document !== view.documentView else { return }
    detach()
    scroll = view; document = view.documentView
    let clip = view.contentView
    clip.wantsLayer = true
    clip.postsBoundsChangedNotifications = true
    clip.postsFrameChangedNotifications = true
    let center = NotificationCenter.default
    // Modal transitions and system scroller preference changes need not resize
    // the document. Reassert only when a property actually changes.
    center.addObserver(self, selector: #selector(windowUpdated), name: NSWindow.didUpdateNotification, object: nil)
    center.addObserver(self, selector: #selector(scrollerPreferenceChanged), name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
    center.addObserver(self, selector: #selector(changed), name: NSView.boundsDidChangeNotification, object: clip)
    center.addObserver(self, selector: #selector(changed), name: NSView.frameDidChangeNotification, object: clip)
    if let document {
      document.postsFrameChangedNotifications = true
      center.addObserver(self, selector: #selector(changed), name: NSView.frameDidChangeNotification, object: document)
    }
    refresh()
    scheduleRefresh()
  }

  private var applyingScrollerStyle = false

  private func applyScrollerStyle(to view: NSScrollView) {
    guard !applyingScrollerStyle else { return }
    applyingScrollerStyle = true
    defer { applyingScrollerStyle = false }
    if view.scrollerStyle != .overlay { view.scrollerStyle = .overlay }
    if !view.autohidesScrollers { view.autohidesScrollers = true }
    if view.verticalScroller?.controlSize != .mini { view.verticalScroller?.controlSize = .mini }
    if view.horizontalScroller?.controlSize != .mini { view.horizontalScroller?.controlSize = .mini }
  }

  @objc private func windowUpdated(_ note: Notification) {
    guard let scroll, let window = scroll.window, note.object as? NSWindow === window else { return }
    applyScrollerStyle(to: scroll)
  }

  @objc private func scrollerPreferenceChanged(_ note: Notification) {
    scheduleRefresh()
  }

  @objc private func changed(_ note: Notification) {
    refresh()
    scheduleRefresh()
  }

  func scheduleRefresh() {
    guard !pending else { return }
    pending = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.pending = false
      self.refresh()
    }
  }

  func refresh() {
    guard let scroll else { return }
    applyScrollerStyle(to: scroll)
    guard let document = scroll.documentView, let layer = scroll.contentView.layer else { return }
    // Never replace a mask owned by AppKit or another view.
    guard layer.mask == nil || layer.mask === gradient else { return }
    let visible = scroll.documentVisibleRect
    let extent = document.bounds
    let length = horizontal ? visible.width : visible.height
    guard length > 0 else { return }
    let before = horizontal ? visible.minX - extent.minX : visible.minY - extent.minY
    let after = horizontal ? extent.maxX - visible.maxX : extent.maxY - visible.maxY
    // Both distances are in document coordinates. Convert to the clip layer's
    // orientation when the document and clip use different flipped coordinates.
    let flipped = !horizontal && (document.isFlipped != scroll.contentView.isFlipped)
    let fade = ScrollEdgeFade(length: length, hiddenBefore: flipped ? after : before,
                              hiddenAfter: flipped ? before : after)
    if previousBounds == layer.bounds && previousFade == fade && previousFlipped == flipped &&
      (layer.mask === gradient || (fade.leading == 0 && fade.trailing == 0)) { return }
    previousBounds = layer.bounds; previousFade = fade; previousFlipped = flipped
    CATransaction.begin(); CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    guard fade.leading > 0 || fade.trailing > 0 else {
      if layer.mask === gradient { layer.mask = nil }
      return
    }
    let clear = CGColor(gray: 0, alpha: 0), solid = CGColor(gray: 0, alpha: 1)
    gradient.frame = layer.bounds
    gradient.startPoint = horizontal ? CGPoint(x: 0, y: 0.5) : CGPoint(x: 0.5, y: 0)
    gradient.endPoint = horizontal ? CGPoint(x: 1, y: 0.5) : CGPoint(x: 0.5, y: 1)
    gradient.colors = [fade.leading > 0 ? clear : solid, solid, solid, fade.trailing > 0 ? clear : solid]
    gradient.locations = [0, NSNumber(value: Double(fade.leading / length)),
                          NSNumber(value: Double(1 - fade.trailing / length)), 1]
    if layer.mask !== gradient { layer.mask = gradient }
  }

  func detach() {
    NotificationCenter.default.removeObserver(self)
    if let layer = scroll?.contentView.layer, layer.mask === gradient { layer.mask = nil }
    scroll = nil; document = nil; previousBounds = nil; previousFade = nil; previousFlipped = nil
  }
}

private struct WorkspaceScrollProbe: NSViewRepresentable {
  let horizontal: Bool
  func makeNSView(context: Context) -> Probe { Probe(horizontal: horizontal) }
  func updateNSView(_ view: Probe, context: Context) { view.bindLater() }
  static func dismantleNSView(_ view: Probe, coordinator: ()) { view.decoration.detach() }

  final class Probe: NSView {
    let decoration: WorkspaceScrollDecoration
    private var queued = false
    init(horizontal: Bool) { decoration = WorkspaceScrollDecoration(horizontal: horizontal); super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window == nil { decoration.detach() } else { bindLater() }
    }
    override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); bindLater() }
    override func viewWillDraw() {
      bindNow()
      super.viewWillDraw()
    }
    private func bindNow() {
      guard window != nil, let scroll = enclosingScrollView else { return }
      decoration.attach(to: scroll)
    }
    func bindLater() {
      // Configure on attachment, before the first draw, and again after SwiftUI
      // has finished updating its native view hierarchy.
      bindNow()
      guard !queued else { return }
      queued = true
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.queued = false
        self.bindNow()
        self.decoration.scheduleRefresh()
      }
    }
  }
}

/// The one multiline form field uses a native editor so its actual inner clip
/// receives the same decoration, without intercepting text input or scrolling.
struct WorkspaceMultilineEditor: NSViewRepresentable {
  @Environment(\.workspaceSubmit) private var formSubmit
  @Binding var text: String
  let label: String
  var initiallyFocused = false
  var onSubmit: (() -> Void)? = nil
  func makeCoordinator() -> Coordinator { Coordinator(text: $text) }
  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.borderType = .noBorder
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    let editor = WorkspaceSubmitTextView(frame: NSRect(x: 0, y: 0, width: 180, height: 36))
    editor.isVerticallyResizable = true
    editor.isHorizontallyResizable = false
    editor.autoresizingMask = [.width]
    editor.minSize = NSSize(width: 0, height: 0)
    editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    editor.textContainer?.containerSize = NSSize(width: 180, height: CGFloat.greatestFiniteMagnitude)
    editor.textContainer?.widthTracksTextView = true
    editor.textContainer?.heightTracksTextView = false
    editor.onSubmit = onSubmit ?? formSubmit
    scroll.documentView = editor
    editor.font = .systemFont(ofSize: NSFont.systemFontSize)
    editor.isRichText = false
    editor.importsGraphics = false
    editor.allowsUndo = true
    editor.string = text
    editor.delegate = context.coordinator
    editor.setAccessibilityLabel(label)
    context.coordinator.decoration.attach(to: scroll)
    if initiallyFocused {
      editor.textContainerInset = NSSize(width: 12, height: 12)
      context.coordinator.requestFocus(editor)
    }
    return scroll
  }
  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.text = $text
    guard let editor = scroll.documentView as? WorkspaceSubmitTextView else { return }
    editor.onSubmit = onSubmit ?? formSubmit
    editor.setAccessibilityLabel(label)
    if initiallyFocused { context.coordinator.requestFocus(editor) }
    if editor.string != text && !editor.hasMarkedText() {
      let selection = editor.selectedRange()
      editor.string = text
      let length = (text as NSString).length
      let start = min(selection.location, length)
      editor.setSelectedRange(NSRange(location: start, length: min(selection.length, length - start)))
    }
    context.coordinator.decoration.scheduleRefresh()
  }
  static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
    if let editor = scroll.documentView as? WorkspaceSubmitTextView {
      editor.delegate = nil
      editor.onSubmit = nil
    }
    coordinator.decoration.detach()
  }
  @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
    var text: Binding<String>
    let decoration = WorkspaceScrollDecoration()
    private var didFocus = false
    private var focusPending = false
    func requestFocus(_ editor: NSTextView) {
      guard !didFocus, !focusPending else { return }
      focusPending = true
      // Wait until AppKit has left context-menu tracking before claiming focus.
      RunLoop.main.perform(inModes: [.default]) { [weak self, weak editor] in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.focusPending = false
          guard let editor, let window = editor.window else { return }
          self.didFocus = window.makeFirstResponder(editor)
        }
      }
    }
    init(text: Binding<String>) { self.text = text }
    func textDidChange(_ notification: Notification) {
      if let editor = notification.object as? NSTextView, text.wrappedValue != editor.string {
        text.wrappedValue = editor.string
      }
    }
  }
}

// Like the AI composer, preserve input-method composition and modified Return
// commands. A form with an invalid/busy submit action consumes Return without saving.
private final class WorkspaceSubmitTextView: NSTextView {
  var onSubmit: (() -> Void)?

  override func keyDown(with event: NSEvent) {
    let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    if isEditable, !hasMarkedText(), let onSubmit,
       (event.keyCode == 36 || event.keyCode == 76),
       modifiers.intersection([.command, .control, .option]).isEmpty {
      if modifiers.contains(.shift) { insertText("\n", replacementRange: selectedRange()) }
      else if !event.isARepeat { onSubmit() }
      return
    }
    super.keyDown(with: event)
  }
}
