import ActivityKit
import SwiftUI
import WidgetKit

private let sessionURL = URL(string: "ascend-session://open")!

@main
struct SessionLiveActivityWidget: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: SessionActivityAttributes.self) { context in
      HStack(spacing: 12) {
        Image(systemName: context.state.symbol).font(.title2)
        VStack(alignment: .leading, spacing: 3) {
          Text(verbatim: context.state.title).font(.headline).lineLimit(2).privacySensitive()
          Text(verbatim: context.state.phase).font(.caption).foregroundStyle(.secondary)
        }
        Spacer(minLength: 8)
        SessionActivityClock(state: context.state).font(.title2)
      }
      .padding(12)
      .widgetURL(sessionURL)
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          Image(systemName: context.state.symbol).font(.title2)
        }
        DynamicIslandExpandedRegion(.trailing) {
          SessionActivityClock(state: context.state).font(.title2)
        }
        DynamicIslandExpandedRegion(.bottom) {
          VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: context.state.title).font(.headline).lineLimit(2).privacySensitive()
            Text(verbatim: context.state.phase).font(.caption).foregroundStyle(.secondary)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      } compactLeading: {
        Image(systemName: context.state.symbol)
      } compactTrailing: {
        SessionActivityClock(state: context.state)
      } minimal: {
        Image(systemName: context.state.symbol)
      }
      .widgetURL(sessionURL)
    }
  }
}

private struct SessionActivityClock: View {
  let state: SessionActivityContent

  var body: some View {
    Group {
      if let start = state.runningSince {
        Text(start, style: .timer)
      } else {
        Text(verbatim: state.frozenClock)
      }
    }
    .monospacedDigit()
    .lineLimit(1)
    .minimumScaleFactor(0.7)
  }
}
