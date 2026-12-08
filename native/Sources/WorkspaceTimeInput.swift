import SwiftUI

struct WorkspaceTimeInput: View {
  private enum Segment: Hashable { case hours, minutes }

  let title: LocalizedStringKey
  @Binding var minutes: Int
  var hourLimit: Int? = nil
  @FocusState private var focused: Segment?

  private var hours: Binding<Int> {
    Binding(
      get: { minutes / 60 },
      set: { hours in
        let bounded = min(max(0, hours), hourLimit ?? (Int.max - 59) / 60)
        minutes = bounded * 60 + minutes % 60
      })
  }

  private var remainder: Binding<Int> {
    Binding(
      get: { minutes % 60 },
      set: { remainder in
        let fullHours = max(0, minutes / 60) * 60
        minutes = fullHours + min(max(0, remainder), 59, Int.max - fullHours)
      })
  }

  var body: some View {
    HStack(spacing: 2) {
      segment("Hours", value: hours, focus: .hours,
              width: CGFloat(max(2, String(hours.wrappedValue).count)) * 9 + 6)
      Text(":").foregroundStyle(.secondary).accessibilityHidden(true)
      segment("Minutes", value: remainder, focus: .minutes, width: 24)
    }
    .font(.system(size: 13, weight: .medium).monospacedDigit())
    .padding(.horizontal, 10)
    .frame(height: 32)
    .modifier(WorkspaceInputChrome(active: focused != nil))
    .fixedSize(horizontal: true, vertical: false)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(title))
    .help("Hours and minutes")
  }

  private func segment(
    _ label: LocalizedStringKey, value: Binding<Int>, focus: Segment, width: CGFloat
  ) -> some View {
    TextField(label, value: value, format: .number.grouping(.never).precision(.integerLength(2...)))
      .labelsHidden()
      .textFieldStyle(.plain)
      .multilineTextAlignment(.center)
      .frame(width: width)
      .focused($focused, equals: focus)
      .accessibilityLabel(Text(label))
  }
}
