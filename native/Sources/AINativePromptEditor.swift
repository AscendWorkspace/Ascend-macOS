import SwiftUI
import AppKit

// A real NSTextView: it owns its caret, marked text, selection and momentum.
// SwiftUI receives text changes, not clip offsets or per-frame layout updates.
struct AINativePromptEditor: NSViewRepresentable {
  @Binding var text: String
  @Binding var focused: Bool
  let enabled: Bool
  let placeholder: String
  let onSubmit: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = AIPromptScrollView()
    scroll.borderType = .noBorder
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.hasHorizontalScroller = false
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.verticalScrollElasticity = .none
    let editor = AIPromptTextView(frame: CGRect(x: 0, y: 0, width: 180, height: 36))
    editor.font = .systemFont(ofSize: 14)
    editor.textColor = .labelColor
    editor.insertionPointColor = .labelColor
    editor.drawsBackground = false
    editor.isRichText = false
    editor.importsGraphics = false
    editor.isAutomaticQuoteSubstitutionEnabled = false
    editor.isAutomaticDashSubstitutionEnabled = false
    editor.isAutomaticTextReplacementEnabled = false
    editor.isAutomaticSpellingCorrectionEnabled = false
    editor.isVerticallyResizable = true
    editor.isHorizontallyResizable = false
    editor.autoresizingMask = [.width]
    editor.minSize = NSSize(width: 0, height: 36)
    editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    editor.textContainer?.containerSize = NSSize(width: 180, height: CGFloat.greatestFiniteMagnitude)
    editor.textContainer?.widthTracksTextView = true
    editor.textContainer?.heightTracksTextView = false
    editor.textContainer?.lineFragmentPadding = 0
    editor.textContainerInset = NSSize(width: 12, height: context.coordinator.verticalInset)
    editor.string = text
    editor.placeholder = placeholder
    editor.delegate = context.coordinator
    editor.onSubmit = { [weak coordinator = context.coordinator] in coordinator?.parent.onSubmit() }
    editor.onFocus = { [weak coordinator = context.coordinator] value in coordinator?.focusChanged(value) }
    editor.onAttach = { [weak coordinator = context.coordinator, weak editor] in
      guard let editor else { return }; coordinator?.requestFocus(editor)
    }
    editor.setAccessibilityLabel(placeholder)
    scroll.documentView = editor
    context.coordinator.decoration.attach(to: scroll)
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    let coordinator = context.coordinator
    coordinator.parent = self
    guard let editor = scroll.documentView as? AIPromptTextView else { return }
    if editor.placeholder != placeholder {
      editor.placeholder = placeholder
      editor.setAccessibilityLabel(placeholder)
      editor.needsDisplay = true
    }
    editor.isEditable = enabled
    if editor.string != text && !editor.hasMarkedText() {
      let oldSelection = editor.selectedRange()
      let atEnd = NSMaxRange(oldSelection) == (editor.string as NSString).length
      coordinator.syncing = true
      editor.string = text
      let length = (text as NSString).length
      let start = atEnd ? length : min(oldSelection.location, length)
      editor.setSelectedRange(NSRange(location: start, length: atEnd ? 0 : min(oldSelection.length, length - start)))
      coordinator.syncing = false
      editor.needsDisplay = true
      if atEnd && focused { editor.scrollRangeToVisible(editor.selectedRange()) }
    }
    if focused != coordinator.lastRequestedFocus || (enabled && !coordinator.wasEnabled && focused) {
      coordinator.lastRequestedFocus = focused
      coordinator.requestFocus(editor)
    }
    coordinator.wasEnabled = enabled
    (scroll as? AIPromptScrollView)?.invalidateOverflow()
    coordinator.decoration.scheduleRefresh()
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite else { return nil }
    return CGSize(width: max(0, width), height: context.coordinator.height(text: text, width: width))
  }

  static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
    coordinator.detached = true
    coordinator.decoration.detach()
    if let editor = scroll.documentView as? AIPromptTextView {
      if let window = editor.window, window.firstResponder === editor { window.makeFirstResponder(nil) }
      editor.delegate = nil; editor.onSubmit = nil; editor.onFocus = nil; editor.onAttach = nil
    }
  }

  @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
    let decoration = WorkspaceScrollDecoration()
    var parent: AINativePromptEditor
    var syncing = false
    var detached = false
    var lastRequestedFocus = false
    var wasEnabled = false
    private var measuredText = ""
    private var measuredWidth: CGFloat = -1
    private var measuredHeight: CGFloat = 36
    private let font = NSFont.systemFont(ofSize: 14)
    private lazy var lineHeight = ceil(NSLayoutManager().defaultLineHeight(for: font))
    var verticalInset: CGFloat { max(0, (36 - lineHeight) / 2) }
    init(_ parent: AINativePromptEditor) { self.parent = parent }

    func height(text: String, width: CGFloat) -> CGFloat {
      let roundedWidth = floor(width)
      if measuredText == text && measuredWidth == roundedWidth { return measuredHeight }
      measuredText = text; measuredWidth = roundedWidth
      let maxHeight = 4 * lineHeight + 2 * verticalInset
      // Measure only once per changed width/text; cap the composer at four lines.
      let available = max(1, roundedWidth - 24)
      let sample = text.isEmpty ? " " : aiBoundedText(text, bytes: 4096) + "\u{200B}"
      let bounds = (sample as NSString).boundingRect(with: CGSize(width: available, height: CGFloat.greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
      measuredHeight = max(36, min(maxHeight, ceil(bounds.height) + 2 * verticalInset))
      return measuredHeight
    }
    func textDidChange(_ notification: Notification) {
      guard !syncing, let editor = notification.object as? NSTextView else { return }
      (editor.enclosingScrollView as? AIPromptScrollView)?.invalidateOverflow()
      if parent.text != editor.string { parent.text = editor.string }
    }
    func focusChanged(_ value: Bool) {
      DispatchQueue.main.async { [weak self] in
        guard let self, !self.detached, self.parent.enabled else { return }
        if self.parent.focused != value { self.parent.focused = value }
        self.lastRequestedFocus = value
      }
    }
    func requestFocus(_ editor: NSTextView) {
      DispatchQueue.main.async { [weak self, weak editor] in
        guard let self, !self.detached, let editor, let window = editor.window else { return }
        if self.parent.focused && self.parent.enabled {
          if window.firstResponder !== editor { window.makeFirstResponder(editor) }
        } else if window.firstResponder === editor { window.makeFirstResponder(nil) }
      }
    }
  }
}

// Keep the document width exactly equal to the clip width on resize, including
// initial attachment when the scroll view starts with a zero-sized frame.
private final class AIPromptScrollView: NSScrollView {
  private var lastViewport: CGSize = .zero
  private var dirty = true
  private var refreshing = false

  func invalidateOverflow() {
    dirty = true
    needsLayout = true
  }

  override func layout() {
    super.layout()
    guard !refreshing, let editor = documentView as? NSTextView,
          let container = editor.textContainer, let manager = editor.layoutManager,
          contentSize.width > 0, contentSize.height > 0 else { return }
    let viewport = contentSize
    guard dirty || viewport != lastViewport else { return }
    refreshing = true
    defer { refreshing = false }
    dirty = false
    lastViewport = viewport
    if abs(editor.frame.width - viewport.width) > 0.5 {
      editor.setFrameSize(NSSize(width: viewport.width, height: editor.frame.height))
    }
    // Use the actual laid-out glyphs (including a trailing empty line), not
    // the document's previous frame, which can retain an obsolete height.
    manager.ensureLayout(for: container)
    var textBottom = manager.usedRect(for: container).maxY
    if manager.extraLineFragmentTextContainer === container {
      textBottom = max(textBottom, manager.extraLineFragmentRect.maxY)
    }
    let required = ceil(textBottom + 2 * editor.textContainerInset.height)
    let geometry = PromptOverflow(documentHeight: required, viewportHeight: viewport.height)
    if abs(editor.frame.height - geometry.height) > 0.5 {
      editor.setFrameSize(NSSize(width: viewport.width, height: geometry.height))
    }
    if hasVerticalScroller != geometry.scrolls {
      hasVerticalScroller = geometry.scrolls
      verticalScroller?.controlSize = .mini
    }
    verticalScrollElasticity = geometry.scrolls ? .allowed : .none
    if !geometry.scrolls && contentView.bounds.origin != .zero {
      contentView.scroll(to: .zero)
      reflectScrolledClipView(contentView)
    }
  }
}

private final class AIPromptTextView: NSTextView {
  var placeholder = ""
  var onSubmit: (() -> Void)?
  var onFocus: ((Bool) -> Void)?
  var onAttach: (() -> Void)?
  override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window != nil { onAttach?() } }
  override func becomeFirstResponder() -> Bool {
    let accepted = super.becomeFirstResponder(); if accepted { onFocus?(true) }; return accepted
  }
  override func resignFirstResponder() -> Bool {
    let accepted = super.resignFirstResponder(); if accepted { onFocus?(false) }; return accepted
  }
  override func keyDown(with event: NSEvent) {
    let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    if isEditable, !hasMarkedText(), (event.keyCode == 36 || event.keyCode == 76),
       modifiers.intersection([.command, .control, .option]).isEmpty {
      if modifiers.contains(.shift) { insertText("\n", replacementRange: selectedRange()) }
      else { onSubmit?() }
      return
    }
    super.keyDown(with: event)
  }
  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    if string.isEmpty, !placeholder.isEmpty {
      (placeholder as NSString).draw(at: textContainerOrigin,
        withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.placeholderTextColor])
    }
  }
  override func didChangeText() { super.didChangeText(); needsDisplay = true }
}
