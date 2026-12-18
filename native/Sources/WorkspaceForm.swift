import SwiftUI

private struct WorkspaceSubmitKey: EnvironmentKey {
  static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
  var workspaceSubmit: (() -> Void)? {
    get { self[WorkspaceSubmitKey.self] }
    set { self[WorkspaceSubmitKey.self] = newValue }
  }
}

struct WorkspaceDialog<Content: View>: View {
  @Environment(\.sheetPresentation) private var presentation
  @Environment(\.colorScheme) private var scheme
  @Environment(\.locale) private var locale
  @EnvironmentObject private var store: Store
  let title: LocalizedStringKey
  var subtitle: String? = nil
  let symbol: String
  var actionTitle: LocalizedStringKey = "Save"
  var valid = true
  let viewportHeight: CGFloat
  var preferredBodyHeight: CGFloat? = nil
  let save: () -> Void
  @ViewBuilder let content: () -> Content

  private var scrollLimit: CGFloat { min(550, max(240, viewportHeight - 116)) }
  private var bodyLimit: CGFloat { min(preferredBodyHeight ?? scrollLimit, scrollLimit) }

  var body: some View {
    if #available(macOS 15, *) {
      dialog.presentationSizing(.fitted)
    } else {
      dialog
    }
  }

  private var dialog: some View {
    let _ = locale
    return VStack(spacing: 0) {
      WorkspaceDialogHeader(
        title: title, subtitle: subtitle, symbol: symbol,
        actionTitle: actionTitle, confirmDisabled: !valid || store.busy, confirm: save
      )
      .padding(.horizontal, 22).padding(.vertical, 16)

      RowDivider()
      WorkspaceDialogBody(maxHeight: bodyLimit, content: content)
        .environment(\.workspaceSubmit, submit)
        .onSubmit(submit)
    }
    .frame(width: 550)
    .fixedSize(horizontal: false, vertical: true)
    .background(AppChrome.canvas(scheme: scheme))
    .tint(Color(nsColor: AppStyle.accentColor(scheme: scheme)))
    .onExitCommand {
      if presentation == store.sheetGeneration { store.sheet = nil }
    }
    .onReceive(NotificationCenter.default.publisher(for: .ascendSave)) { _ in
      submit()
    }
  }

  private func submit() {
    if presentation == store.sheetGeneration && store.sheet != nil && valid && !store.busy { save() }
  }
}

/// One inset and sizing rule for short and long modal forms. Measure the
/// document, not the viewport, so content changes cannot feed back into it.
struct WorkspaceDialogBody<Content: View>: View {
  let maxHeight: CGFloat
  @ViewBuilder let content: () -> Content
  @State private var measuredHeight: CGFloat? = nil

  var body: some View {
    WorkspaceScrollView(.vertical, showsIndicators: true) {
      VStack(alignment: .leading, spacing: 12, content: content)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 22).padding(.vertical, 16)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self, of: { ceil($0.size.height) }) { height in
          if height > 0 && measuredHeight != height { measuredHeight = height }
        }
    }
    .scrollDisabled(false)
    .frame(height: WorkspaceDialogSizing.height(measured: measuredHeight, limit: maxHeight))
  }
}

struct WorkspaceDialogHeader: View {
  let title: LocalizedStringKey
  var subtitle: String? = nil
  var symbol: String? = nil
  var titleSize: CGFloat = 24
  let actionTitle: LocalizedStringKey
  var confirmDisabled = false
  let confirm: () -> Void

  var body: some View {
    HStack(spacing: 12) {
      if let symbol {
        Image(systemName: symbol)
          .font(.system(size: 17, weight: .medium))
          .foregroundStyle(.secondary)
          .frame(width: 40, height: 40)
          .modifier(WorkspaceInputChrome())
          .accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: 4) {
        Text(title)
          .font(.system(size: titleSize, weight: .semibold))
          .lineLimit(1).truncationMode(.tail)
          .accessibilityAddTraits(.isHeader)
        if let subtitle {
          Text(verbatim: subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
            .lineLimit(2).truncationMode(.tail)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      WorkspaceGlassAction(symbol: "checkmark", title: actionTitle, shortcut: .defaultAction, action: confirm)
        .disabled(confirmDisabled)
    }
  }
}

struct WorkspaceGlassAction: View {
  @Environment(\.colorScheme) private var scheme
  let symbol: String
  let title: LocalizedStringKey
  var shortcut: KeyboardShortcut? = nil
  let action: () -> Void

  var body: some View {
    if #available(macOS 26, *) {
      GlassIconButton(symbol: symbol, title: title, shortcut: shortcut, action: action)
    } else {
      Button(action: action) {
        Image(systemName: symbol)
          .font(.system(size: 15, weight: .medium))
          .foregroundStyle(AppChrome.controlInk(scheme: scheme))
          .frame(width: WorkspaceHeaderLayout.controlSize, height: WorkspaceHeaderLayout.controlSize)
          .background(AppChrome.inputSurface(scheme: scheme), in: Circle())
          .overlay { Circle().strokeBorder(AppChrome.controlStroke(scheme: scheme)).allowsHitTesting(false) }
          .contentShape(Circle())
      }
      .buttonStyle(.borderless)
      .keyboardShortcut(shortcut)
      .help(title)
      .accessibilityLabel(title).pointingHandCursor()
    }
  }
}

struct WorkspaceDialogFooter: View {
  let actionTitle: LocalizedStringKey
  var cancelDisabled = false
  var confirmDisabled = false
  let cancel: () -> Void
  let confirm: () -> Void

  var body: some View {
    HStack {
      WorkspaceGlassAction(symbol: "xmark", title: "Cancel", shortcut: .cancelAction, action: cancel)
        .disabled(cancelDisabled)
      Spacer(minLength: 12)
      WorkspaceGlassAction(symbol: "checkmark", title: actionTitle, shortcut: .defaultAction, action: confirm)
        .disabled(confirmDisabled)
    }
  }
}

struct WorkspaceFormSection<Content: View>: View {
  var title: LocalizedStringKey? = nil
  var hint: String? = nil
  @ViewBuilder let content: () -> Content

  var body: some View {
    DashboardCard(inset: 16) {
      if let title {
        HStack(spacing: 6) {
          Text(title).font(.system(size: 16, weight: .medium))
            .accessibilityAddTraits(.isHeader)
          if let hint { HintButton(text: hint) }
        }
        .padding(.bottom, 12)
      }
      VStack(alignment: .leading, spacing: 10, content: content)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .fixedSize(horizontal: false, vertical: true)
  }
}

struct WorkspaceFormLabel: View {
  let title: LocalizedStringKey
  let symbol: String

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: symbol).font(.system(size: 13, weight: .medium))
        .foregroundStyle(.secondary).frame(width: 18)
        .accessibilityHidden(true)
      Text(title).font(.system(size: 13, weight: .medium))
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

struct WorkspaceRow<Content: View>: View {
  let title: LocalizedStringKey
  var symbol: String? = nil
  @ViewBuilder let content: () -> Content

  var body: some View {
    HStack(spacing: 12) {
      if let symbol { WorkspaceFormLabel(title: title, symbol: symbol) }
      else { Text(title).font(.system(size: 13, weight: .medium)) }
      Spacer(minLength: 0)
      content()
    }
    .frame(minHeight: 32)
  }
}

struct WorkspaceInputChrome: ViewModifier {
  @Environment(\.colorScheme) private var scheme
  var active = false
  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: 8)
    content
      .background(AppChrome.inputSurface(scheme: scheme), in: shape)
      .overlay {
        shape.strokeBorder(active ? AppStyle.accent.opacity(0.88) : AppChrome.controlStroke(scheme: scheme))
          .allowsHitTesting(false)
      }
  }
}

struct WorkspaceTextField: View {
  let title: LocalizedStringKey
  @Binding var text: String
  var limit: Int? = nil
  var showsLabel = true
  var initiallyFocused = false
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if showsLabel {
        Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
          .accessibilityHidden(true)
      }
      TextField(title, text: $text, prompt: Text(showsLabel ? "" : title))
        .textFieldStyle(.plain)
        .font(.system(size: 13))
        .accessibilityLabel(Text(title))
        .padding(.horizontal, 10)
        .frame(height: 34)
        .frame(maxWidth: .infinity)
        .modifier(WorkspaceInputChrome(active: focused))
        .focused($focused)
    }
    .onAppear { if initiallyFocused { focused = true } }
    .onChange(of: text) { value in
      if let limit, value.count > limit { text = String(value.prefix(limit)) }
    }
  }
}

extension View {
  func workspacePopover<Panel: View>(
    isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Panel
  ) -> some View {
    modifier(WorkspacePopover(presented: isPresented, panel: content))
  }
}

private struct WorkspacePopover<Panel: View>: ViewModifier {
  @Environment(\.locale) private var locale
  @Environment(\.colorScheme) private var scheme
  @Binding var presented: Bool
  let panel: () -> Panel

  func body(content: Content) -> some View {
    content.popover(isPresented: $presented) {
      panel()
        .environment(\.locale, locale)
        .environment(\.colorScheme, scheme)
        .onExitCommand { presented = false }
    }
  }
}

struct WorkspaceMenuLabel: View {
  let value: Text
  var leadingSymbol: String? = nil

  var body: some View {
    HStack(spacing: 8) {
      if let leadingSymbol {
        Image(systemName: leadingSymbol).font(.system(size: 12, weight: .medium))
          .foregroundStyle(.secondary).accessibilityHidden(true)
      }
      value.lineLimit(1).truncationMode(.tail)
      Image(systemName: "chevron.down")
        .font(.system(size: 9, weight: .semibold))
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }
    .font(.system(size: 13))
    .padding(.horizontal, 10)
    .frame(minHeight: 32)
  }
}

struct WorkspaceChoice<Value: Hashable>: Identifiable {
  let id: Value
  let title: Text

  init(_ value: Value, _ title: Text) {
    id = value
    self.title = title
  }
}

struct WorkspacePicker<Value: Hashable>: View {
  let title: LocalizedStringKey
  @Binding var selection: Value
  let choices: [WorkspaceChoice<Value>]
  var fallback = Text("None")
  @Environment(\.colorScheme) private var scheme
  @State private var presented = false
  @FocusState private var focused: Value?

  private var selectedChoice: WorkspaceChoice<Value>? {
    choices.first { $0.id == selection }
  }

  var body: some View {
    let value = selectedChoice?.title ?? fallback
    Button { presented = true } label: { WorkspaceMenuLabel(value: value) }
      .buttonStyle(DashboardOutlineButton()).pointingHandCursor()
      .disabled(choices.isEmpty)
      .accessibilityLabel(Text(title))
      .accessibilityValue(value)
      .help(value)
      .workspacePopover(isPresented: $presented) {
        ScrollViewReader { scroll in
          WorkspaceScrollView {
            VStack(alignment: .leading, spacing: 2) {
              ForEach(choices) { choice in
                choiceRow(choice, scroll: scroll).id(choice.id)
              }
            }
            .padding(6)
          }
          .frame(width: 248, height: min(250, CGFloat(choices.count * 32 + 10)))

          .defaultFocus($focused, selectedChoice?.id ?? choices.first?.id)
          .task {
            focused = selectedChoice?.id ?? choices.first?.id
            if let focused { scroll.scrollTo(focused, anchor: .center) }
          }
          .onMoveCommand { direction in
            switch direction {
            case .up: moveFocus(by: -1, scroll: scroll)
            case .down: moveFocus(by: 1, scroll: scroll)
            default: break
            }
          }
          .background(AppChrome.sessionSurface(scheme: scheme))
          .accessibilityLabel(Text(title))
        }
      }
  }

  @ViewBuilder private func choiceRow(_ choice: WorkspaceChoice<Value>, scroll: ScrollViewProxy) -> some View {
    let row = WorkspaceChoiceRow(
      title: choice.title, selected: choice.id == selection,
      keyboardFocused: focused == choice.id && choice.id != selection
    ) {
      choose(choice.id)
    }
    .focusable()
    .focused($focused, equals: choice.id)

    if #available(macOS 14, *) {
      row
        .focusEffectDisabled()
        .onKeyPress(.upArrow) {
          moveFocus(by: -1, scroll: scroll)
          return .handled
        }
        .onKeyPress(.downArrow) {
          moveFocus(by: 1, scroll: scroll)
          return .handled
        }
        .onKeyPress(keys: [.space, .return]) { _ in
          choose(choice.id)
          return .handled
        }
    } else {
      row
    }
  }

  private func choose(_ value: Value) {
    selection = value
    presented = false
  }

  private func moveFocus(by offset: Int, scroll: ScrollViewProxy) {
    guard let current = focused ?? selectedChoice?.id,
          let index = choices.firstIndex(where: { $0.id == current }),
          choices.indices.contains(index + offset) else { return }
    let next = choices[index + offset].id
    focused = next
    scroll.scrollTo(next)
  }
}

private struct WorkspaceChoiceRow: View {
  let title: Text
  let selected: Bool
  let keyboardFocused: Bool
  let action: () -> Void
  @State private var hover = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        title.lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 0)
        if selected {
          Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
            .foregroundStyle(AppStyle.accent).accessibilityHidden(true)
        }
      }
      .font(.system(size: 13, weight: selected ? .medium : .regular))
      .padding(.horizontal, 8)
      .frame(height: 30)
      .background(Color.primary.opacity(hover || keyboardFocused ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 6))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
    .help(title)
    .accessibilityAddTraits(selected ? .isSelected : []).pointingHandCursor()
  }
}

struct WorkspaceActionLabel: ViewModifier {
  func body(content: Content) -> some View {
    content.font(.system(size: 13, weight: .medium))
      .padding(.horizontal, 12)
      .frame(minHeight: 32)
  }
}

struct WorkspaceRemoveButton: View {
  let title: Text
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: "minus").font(.system(size: 11, weight: .semibold))
        .frame(width: 32, height: 32)
    }
    .buttonStyle(DashboardOutlineButton())
    .accessibilityLabel(title)
    .help(title).pointingHandCursor()
  }
}

struct WorkspaceSelectionPanel<Rows: View>: View {
  @Environment(\.colorScheme) private var scheme
  let title: LocalizedStringKey
  var subtitle: String? = nil
  let emptyMessage: LocalizedStringKey
  let rowCount: Int
  var groupCount = 0
  var selectionIsEmpty: Bool
  var busy = false
  var actionTitle: LocalizedStringKey = "Done"
  let clear: () -> Void
  let finish: () -> Void
  @ViewBuilder let rows: () -> Rows

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      WorkspaceDialogHeader(
        title: title, subtitle: subtitle, titleSize: 16, actionTitle: actionTitle,
        confirmDisabled: busy, confirm: finish
      )
      if rowCount == 0 {
        Text(emptyMessage).font(.system(size: 13)).foregroundStyle(.secondary)
      } else {
        RowDivider()
        WorkspaceScrollView {
          VStack(alignment: .leading, spacing: 5, content: rows)
            .frame(maxWidth: .infinity, alignment: .leading).padding(2)
        }
        .frame(height: min(250, CGFloat(rowCount * 32 + groupCount * 24 + 4)))

        .disabled(busy)
      }
      if rowCount > 0 || !selectionIsEmpty {
        RowDivider()
        Button(action: clear) { Text("None").modifier(WorkspaceActionLabel()) }
          .buttonStyle(DashboardOutlineButton()).pointingHandCursor().disabled(selectionIsEmpty || busy)
      }
    }
    .padding(16).frame(width: 360)
    .background(AppChrome.sessionSurface(scheme: scheme))
  }
}

struct WorkspaceSelectionRow: View {
  let title: String
  @Binding var selected: Bool
  var body: some View {
    Toggle(isOn: $selected) {
      Text(verbatim: title).font(.system(size: 13)).lineLimit(2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .toggleStyle(.checkbox)
    .frame(minHeight: 27)
    .help(Text(verbatim: title))
  }
}
