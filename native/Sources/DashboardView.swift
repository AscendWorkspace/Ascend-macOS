import SwiftUI

struct DashboardView: View {
  let state: GameState
  let summary: Summary
  var body: some View {
    let practice = DashboardPractice(state: state, summary: summary)
    GeometryReader { viewport in
      let contentWidth = max(0, viewport.size.width - WorkspaceHeaderLayout.sideInset)
      let wideTop = DashboardTopSizing.isWide(contentWidth)
      let sideBySide = DashboardTopSizing.lowerIsWide(contentWidth)
      ScreenLayout(topPadding: WorkspaceHeaderLayout.topInset,
                   trailingPadding: WorkspaceHeaderLayout.sideInset,
                   bottomPadding: WorkspaceHeaderLayout.sidebarInset) {
        DashboardPairLayout(wide: wideTop, summaryBesideTimer: wideTop, reverseWhenWide: true, verticalSpacing: 28) {
          DashboardMetrics(
            practice: clock(practice.secondsToday),
            discipline: summary.discipline.map {
              (summary.preliminary ? "≈" : "") + String(Int($0.rounded()))
            } ?? "—",
            sessions: String(format: "%02d", practice.sessionsToday),
            vertical: wideTop)
          SessionHeroView(state: state, quest: practice.timerQuest,
                          compact: DashboardTopSizing.usesCompactTimer(contentWidth),
                          matchHeight: wideTop)
        }
        DashboardPairLayout(wide: sideBySide, summaryBesideTimer: wideTop) {
          PracticeListView(practice: practice)
          DailyRoutineView(summary: summary)
        }
      }
    }
    .transformAnchorPreference(key: DashboardOrbAnchors.self, value: .bounds) { value, anchor in
      value.viewport = anchor
    }
  }
}

// Both rows share the same column split and gutter in wide mode. Keep subview identity
// during resizing; the summary moves above the timer on narrower windows.
private struct DashboardPairLayout: Layout {
  let wide: Bool
  let summaryBesideTimer: Bool
  var reverseWhenWide = false
  var verticalSpacing: CGFloat = DashboardTopSizing.spacing

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard subviews.count == 2 else { return .zero }
    let width = proposal.width ?? (wide ? DashboardTopSizing.wideThreshold : 700)
    let columns = DashboardTopSizing.columns(width, summaryBesideTimer: summaryBesideTimer)
    let firstWidth = wide ? (reverseWhenWide ? columns.right : columns.left) : width
    let secondWidth = wide ? (reverseWhenWide ? columns.left : columns.right) : width
    let first = subviews[0].sizeThatFits(ProposedViewSize(width: firstWidth, height: nil))
    let second = subviews[1].sizeThatFits(ProposedViewSize(width: secondWidth, height: nil))
    return CGSize(width: width, height: wide ? max(first.height, second.height) : first.height + verticalSpacing + second.height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard subviews.count == 2 else { return }
    if wide {
      let columns = DashboardTopSizing.columns(bounds.width, summaryBesideTimer: summaryBesideTimer)
      let left = reverseWhenWide ? 1 : 0
      let right = 1 - left
      subviews[left].place(at: bounds.origin, anchor: .topLeading,
                           proposal: ProposedViewSize(width: columns.left, height: bounds.height))
      subviews[right].place(at: CGPoint(x: bounds.minX + columns.left + DashboardTopSizing.spacing, y: bounds.minY),
                            anchor: .topLeading, proposal: ProposedViewSize(width: columns.right, height: bounds.height))
    } else {
      let columnProposal = ProposedViewSize(width: bounds.width, height: nil)
      let firstHeight = subviews[0].sizeThatFits(columnProposal).height
      subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: columnProposal)
      subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + firstHeight + verticalSpacing),
                        anchor: .topLeading, proposal: columnProposal)
    }
  }
}

struct PracticeListView: View {
  @EnvironmentObject private var store: Store
  let practice: DashboardPractice
  private var state: GameState { practice.state }

  var body: some View {
    DashboardCard {
      DashboardSectionHeader(title: "Practice", subtitle: L("%d available quests", practice.ordered.count)) {
        Button { store.sheet = .quest } label: {
          Image(systemName: "plus").font(.system(size: 12, weight: .medium))
            .frame(width: 28, height: 28)
        }.buttonStyle(DashboardOutlineButton()).accessibilityLabel("Create a quest").help("Create a quest").pointingHandCursor()
      }
      RowDivider()
      practiceContent
    }
  }
  private var practiceContent: some View {
    VStack(alignment: .leading, spacing: 0) {
      let practices = practice.ordered
      if practices.isEmpty {
        EmptyState(
          symbol: "viewfinder", title: "Nothing to practice yet", compact: true
        )
      } else {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(practices.enumerated()), id: \.element.id) { index, quest in
            if quest.id != practices.first?.id { RowDivider() }
            practiceRow(quest, index: index)
          }
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
  private func practiceRow(_ quest: Quest, index: Int) -> some View {
    let done = practice.doneToday(quest)
    let saved = practice.savedSessions(quest)
    let details = [
      state.skill(quest.skill_id),
      practicePlannedDuration(quest.estimate_minutes),
      quest.kind != "Habit" && quest.sessionTarget > 1 ? L("%d of %d", saved, quest.sessionTarget) : "",
    ].filter { !$0.isEmpty }.joined(separator: " · ")
    return HStack(alignment: .center, spacing: 10) {
      Text(String(format: "%02d", index + 1)).font(.system(size: 10)).monospacedDigit()
        .foregroundStyle(.secondary).frame(width: 20, alignment: .leading).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(quest.title)
          .font(.system(size: 14, weight: .medium))
          .foregroundStyle(done ? Color.secondary : Color.primary)
          .fixedSize(horizontal: false, vertical: true)
        Text(verbatim: details)
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 8)
      if quest.id == state.active?.quest_id {
        Image(systemName: "timer").foregroundStyle(.secondary).accessibilityLabel("Current session")
      } else if done {
        Image(systemName: QuestStatusIcon.completed.rawValue)
          .font(.system(size: 16))
          .foregroundStyle(AppStyle.mint)
          .accessibilityLabel("Done today")
      } else {
        Button {
          store.startSession(quest.id)
        } label: {
          Image(systemName: "play.fill")
            .font(.system(size: 11, weight: .semibold))
            .frame(width: 34, height: 30)
        }
        .buttonStyle(DashboardOutlineButton()).pointingHandCursor()
        .disabled(!store.canStart || store.busy)
        .accessibilityLabel("Start")
        .help("Start")
      }
    }
    .padding(.vertical, 13)
  }
}

// Shared card chrome for Today and the skill/quest library pages.
struct DashboardCard<Content: View>: View {
  @Environment(\.colorScheme) private var scheme
  var inset: CGFloat = 20
  @ViewBuilder let content: () -> Content
  var body: some View {
    VStack(alignment: .leading, spacing: 0, content: content)
      .padding(inset)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(AppChrome.sessionSurface(scheme: scheme), in: RoundedRectangle(cornerRadius: 16))
      .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(AppChrome.cardStroke(scheme: scheme)).allowsHitTesting(false) }
  }
}

struct DashboardSectionHeader<Accessory: View>: View {
  let title: String
  let subtitle: String
  @ViewBuilder let accessory: () -> Accessory
  var body: some View {
    HStack(spacing: 8) {
      VStack(alignment: .leading, spacing: 5) {
        Text(L(title)).font(.system(size: 16, weight: .medium)).accessibilityAddTraits(.isHeader)
        Text(verbatim: subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
      }
      Spacer(minLength: 4)
      accessory()
    }.padding(.bottom, 15)
  }
}

struct DashboardOutlineButton: ButtonStyle {
  @Environment(\.isEnabled) private var enabled
  @Environment(\.colorScheme) private var scheme
  func makeBody(configuration: Configuration) -> some View {
    let resting = scheme == .light ? AppChrome.inputSurface(scheme: scheme) : Color.primary.opacity(0.015)
    configuration.label
      .foregroundStyle(Color.primary.opacity(enabled ? 0.8 : 0.3))
      .background(configuration.isPressed ? Color.primary.opacity(0.10) : resting,
                  in: RoundedRectangle(cornerRadius: 8))
      .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(AppChrome.controlStroke(scheme: scheme)).allowsHitTesting(false) }
      .contentShape(RoundedRectangle(cornerRadius: 8))
  }
}

private struct DashboardMetrics: View {
  let practice: String
  let discipline: String
  let sessions: String
  var vertical = false
  var body: some View {
    DashboardCard(inset: 0) {
      if vertical {
        VStack(spacing: 0) {
          metricRow("Practice today", symbol: "clock", value: practice, detail: "Focus time")
          RowDivider()
          metricRow("Discipline", symbol: "scope", value: discipline, detail: "Discipline index")
          RowDivider()
          metricRow("Sessions", symbol: "checklist", value: sessions, detail: "Completed today")
        // Let the timer's intrinsic height determine the row when it is taller.
        // A fixed 300 pt minimum here used to inflate both cards in the wide layout.
        }.frame(maxHeight: .infinity)
      } else {
        GeometryReader { geometry in
          let width = max(0, geometry.size.width - 2)
          HStack(spacing: 0) {
            metric("Practice today", symbol: "clock", value: practice, detail: "Focus time")
              .frame(width: width * 1.35 / 3.35)
            separator
            metric("Discipline", symbol: "scope", value: discipline, detail: "Discipline index")
              .frame(width: width / 3.35)
            separator
            metric("Sessions", symbol: "checklist", value: sessions, detail: "Completed today")
              .frame(width: width / 3.35)
          }.frame(maxHeight: .infinity)
        }.frame(height: 110)
      }
    }
  }
  private func metricRow(_ title: String, symbol: String, value: String, detail: String) -> some View {
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 4) {
        Label(L(title), systemImage: symbol).font(.system(size: 12)).foregroundStyle(.secondary)
        Text(L(detail)).font(.system(size: 11)).foregroundStyle(.secondary)
      }
      Spacer(minLength: 6)
      Text(verbatim: value).font(.system(size: 34, weight: .regular)).monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.55).modifier(SessionNumberTransition(value: value))
    }.padding(.horizontal, 16).padding(.vertical, 6)
      .frame(minHeight: 64, maxHeight: .infinity)
      .accessibilityElement(children: .ignore).accessibilityLabel(Text(L(title)))
      .accessibilityValue(Text(verbatim: value))
  }
  private var separator: some View {
    Rectangle().fill(Color.primary.opacity(0.085)).frame(width: 1).padding(.vertical, 17)
      .accessibilityHidden(true)
  }
  private func metric(_ title: String, symbol: String, value: String, detail: String) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      Label(L(title), systemImage: symbol).font(.system(size: 12)).foregroundStyle(.secondary)
        .lineLimit(1).minimumScaleFactor(0.75)
      Text(verbatim: value).font(.system(size: 34, weight: .regular)).monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.55).modifier(SessionNumberTransition(value: value))
      Text(L(detail)).font(.system(size: 11)).foregroundStyle(.secondary)
        .lineLimit(1).minimumScaleFactor(0.75)
    }.padding(.horizontal, 16).frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .ignore).accessibilityLabel(Text(L(title)))
      .accessibilityValue(Text(verbatim: value))
  }
}
