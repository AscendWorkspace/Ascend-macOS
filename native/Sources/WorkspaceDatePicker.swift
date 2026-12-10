import SwiftUI

struct WorkspaceDatePicker: View {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.locale) private var locale
  @Environment(\.timeZone) private var timeZone
  let title: LocalizedStringKey
  @Binding var selection: Date
  @State private var shown = false
  @State private var month = Date()

  private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = locale
    calendar.timeZone = timeZone
    return calendar
  }

  private var displayFormat: Date.FormatStyle {
    Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, calendar: calendar, timeZone: timeZone)
  }

  var body: some View {
    let value = selection.formatted(displayFormat)
    Button {
      month = startOfMonth(selection)
      shown = true
    } label: {
      WorkspaceMenuLabel(value: Text(verbatim: value), leadingSymbol: "calendar")
    }
    .buttonStyle(DashboardOutlineButton())
    .accessibilityLabel(Text(title))
    .accessibilityValue(Text(verbatim: value)).pointingHandCursor()
    .workspacePopover(isPresented: $shown) { calendarPanel }
  }

  private var calendarPanel: some View {
    VStack(spacing: 8) {
      HStack(spacing: 8) {
        Text(month.formatted(
          Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone).month(.wide).year()
        ))
        .font(.system(size: 14, weight: .semibold))
        .accessibilityAddTraits(.isHeader)
        Spacer(minLength: 4)
        monthButton("Previous month", symbol: "chevron.left", offset: -1)
        monthButton("Next month", symbol: "chevron.right", offset: 1)
      }
      let weekdays = calendar.shortStandaloneWeekdaySymbols
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
        ForEach(0..<7, id: \.self) { index in
          let label = weekdays[(calendar.firstWeekday - 1 + index) % 7]
          Text(verbatim: label).font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary).frame(height: 20)
            .accessibilityHidden(true)
        }
        ForEach(visibleDays, id: \.self) { date in
          dayButton(date)
        }
      }
      RowDivider().padding(.top, 2)
      HStack {
        Button {
          choose(Date())
        } label: {
          Text("Today").modifier(WorkspaceActionLabel())
        }
        .buttonStyle(DashboardOutlineButton()).pointingHandCursor()
        Spacer(minLength: 0)
      }
    }
    .padding(14).frame(width: 282)
    .background(AppChrome.sessionSurface(scheme: scheme))
  }

  private var visibleDays: [Date] {
    let first = startOfMonth(month)
    let offset = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
    return (0..<42).compactMap { calendar.date(byAdding: .day, value: $0 - offset, to: first) }
  }

  private func monthButton(_ label: LocalizedStringKey, symbol: String, offset: Int) -> some View {
    Button {
      if let next = calendar.date(byAdding: .month, value: offset, to: month) { month = next }
    } label: {
      Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
        .frame(width: 26, height: 26)
    }
    .buttonStyle(DashboardOutlineButton())
    .accessibilityLabel(Text(label))
    .help(label).pointingHandCursor()
  }

  private func dayButton(_ date: Date) -> some View {
    let selected = calendar.isDate(date, inSameDayAs: selection)
    let inMonth = calendar.isDate(date, equalTo: month, toGranularity: .month)
    let today = calendar.isDateInToday(date)
    return Button {
      choose(date)
    } label: {
      Text(calendar.component(.day, from: date), format: .number.grouping(.never))
        .font(.system(size: 12, weight: selected || today ? .semibold : .regular).monospacedDigit())
        .foregroundStyle(selected ? SelectionPalette.foreground(scheme) : (inMonth ? Color.primary : Color.secondary))
        .frame(maxWidth: .infinity)
        .frame(height: 29)
        .overlay(alignment: .bottom) {
          if today && !selected {
            Circle().fill(AppStyle.accent).frame(width: 3, height: 3).padding(.bottom, 2)
              .accessibilityHidden(true)
          }
        }
        .contentShape(RoundedRectangle(cornerRadius: 7))
    }
    .buttonStyle(CalendarDayStyle(selected: selected))
    .accessibilityLabel(Text(verbatim: date.formatted(Date.FormatStyle(
      date: .complete, time: .omitted, locale: locale, calendar: calendar, timeZone: timeZone))))
    .accessibilityAddTraits(selected ? .isSelected : []).pointingHandCursor()
  }

  private func startOfMonth(_ date: Date) -> Date {
    calendar.dateInterval(of: .month, for: date)?.start ?? date
  }

  private func choose(_ date: Date) {
    selection = calendar.startOfDay(for: date)
    shown = false
  }
}

private struct CalendarDayStyle: ButtonStyle {
  @Environment(\.colorScheme) private var scheme
  let selected: Bool
  @State private var hovering = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background(
        selected ? SelectionPalette.background(scheme)
          : Color.primary.opacity(configuration.isPressed ? 0.12 : (hovering ? 0.07 : 0)),
        in: RoundedRectangle(cornerRadius: 7)
      )
      .onHover { hovering = $0 }
  }
}
