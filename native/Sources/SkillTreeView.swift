import AppKit
import SwiftUI

struct SkillTreeView: View {
  @EnvironmentObject private var store: Store
  @Environment(\.locale) private var locale
  let state: GameState
  let summary: Summary
  @Binding var search: String
  let searchSubmission: UUID
  @State private var layoutCache = SkillTreeLayoutCache()
  private let layoutKey: String
  private var layout: SkillTreeLayout { layoutCache.layout(skills: state.skills, key: layoutKey) }
  @State private var selected: String?
  @State private var route = Set<String>()
  private let unlocked: Set<String>
  private let skillIndex: [String: Skill]
  private let questsBySkill: [String: [Quest]]
  private let fulfilled: Set<String>
  @State private var focusRequest = UUID()
  init(state: GameState, summary: Summary, search: Binding<String>, searchSubmission: UUID) {
    self.state = state
    self.summary = summary
    _search = search
    self.searchSubmission = searchSubmission
    layoutKey = SkillTreeLayout.signature(state.skills)
    unlocked = Set(summary.unlocked_skills)
    questsBySkill = Dictionary(grouping: state.quests, by: \.skill_id)
    fulfilled = Set(state.quests.filter { $0.displayStatus == "Completed" }.map(\.id))
    skillIndex = Dictionary(
      state.skills.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
  }
  private var skill: Skill? { state.skills.first { $0.id == selected } ?? state.skills.first }
  var body: some View {
    let _ = locale
    Group {
      if let id = store.questTreeSkill, let focused = state.skills.first(where: { $0.id == id }) {
        QuestTreeView(
          skill: focused, state: state, summary: summary,
          search: $search, searchSubmission: searchSubmission
        ).id(id)
      } else {
        overallTree
      }
    }
    .onAppear(perform: rebuild)
    .onChange(of: SkillTreeLayout.signature(state.skills)) { _ in
      rebuild()
      if let id = store.questTreeSkill, !state.skills.contains(where: { $0.id == id }) {
        store.questTreeSkill = nil
      }
    }
    .onChange(of: selected) { _ in updateRoute() }
    .onChange(of: store.questTreeSkill) { id in
      if let id { selected = id }
    }
  }
  private var overallTree: some View {
    PageFrame(showsIndicators: false) {
      Group {
        if state.skills.isEmpty {
          EmptyState(
            symbol: "point.3.connected.trianglepath.dotted", title: "Your skill tree starts here",
            message: "Add a skill, then connect new skills through prerequisites.",
            buttonTitle: "Add a skill"
          ) { store.sheet = .skill }
        } else {
          HStack(alignment: .top, spacing: 0) {
            graph.frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 1)
            inspector.frame(width: 280)
              .frame(maxHeight: .infinity)
              .background { GraphInspectorBoundary().allowsHitTesting(false) }
          }
        }
      }
      .padding(.bottom, 16)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
  private func rebuild() {
    if !state.skills.contains(where: { $0.id == selected }) { selected = state.skills.first?.id }
    updateRoute()
  }
  private func updateRoute() {
    route = selected.map { layout.ancestors(of: $0, skills: state.skills) } ?? []
  }
  private func status(_ skill: Skill) -> TreeStatus {
    if skill.isArchived { return .closed }
    if !unlocked.contains(skill.id) { return .locked }
    return skill.mastery > 0 ? .verified : .available
  }

  private var graph: some View {
    DependencyGraph(
      layout: layout,
      items: state.skills.map {
        DependencyGraphItem(
          id: $0.id, title: $0.displayTitle, symbol: status($0).symbol, color: status($0).color)
      },
      selected: $selected, focusRequest: focusRequest, route: route,
      fulfilled: Set(state.skills.filter { $0.mastery > 0 }.map(\.id)),
      search: $search, searchSubmission: searchSubmission,
      countText: L("%d skills", state.skills.count),
      legend: TreeStatus.allCases.map { DependencyGraphLegend(title: $0.title, color: $0.color) },
      onPick: { selected = $0 }
    ) { id, dimmed in
      if let item = skillIndex[id] {
        let quests = questsBySkill[id, default: []]
        TreeNode(
          skill: item, status: status(item), selected: selected == id,
          onRoute: route.contains(id), dimmed: dimmed, requirements: item.prerequisites.count,
          met: item.prerequisites.filter { (skillIndex[$0]?.mastery ?? 0) > 0 }.count,
          questCount: quests.isEmpty
            ? nil
            : L("%d / %d quests", quests.filter { fulfilled.contains($0.id) }.count, quests.count),
          onOpen: {
            selected = id
            store.openQuestTree(id)
          }
        ) {
          selected = id
        }.contextMenu {
          if !item.isArchived {
            Button("Edit") { store.sheet = .editSkill(id) }
            Button("Delete", role: .destructive) {
              store.navigate(.skills)
              store.skillSelection = [id]
              store.confirmSkillDelete = true
            }
          }
        }
      }
    }
  }
  private func reveal(_ id: String) {
    selected = id
    focusRequest = UUID()
  }

  private var inspector: some View {
    WorkspaceScrollView {
      if let skill {
        let current = status(skill)
        VStack(alignment: .leading, spacing: 22) {
          VStack(alignment: .leading, spacing: 12) {
            HStack {
              Image(systemName: treeDomain(skill.domain).symbol)
                .font(.system(size: 22, weight: .light)).foregroundStyle(current.color)
                .frame(width: 48, height: 48).background(
                  current.color.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
              Spacer()
              if current != .locked { Label(LocalizedStringKey(current.title), systemImage: current.symbol).font(
                .system(size: 10, weight: .medium)
              )
              .foregroundStyle(current.color) }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
              Text(skill.displayTitle).font(.system(size: 21, weight: .semibold)).fixedSize(
                horizontal: false, vertical: true)
              if current == .locked { Image(systemName: "lock.fill").help("Locked").accessibilityLabel("Locked") }
              PencilButton(label: "Edit skill") { store.sheet = .editSkill(skill.id) }
                .disabled(store.busy || skill.isArchived)
            }
            Text(LocalizedStringKey(treeDomain(skill.domain).title)).font(.system(size: 12))
              .foregroundStyle(
                .secondary)
            if skill.restrictsFocus { Text(FocusList.summary(skill))
            .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(
              horizontal: false, vertical: true) }
          }
          HStack(spacing: 0) {
            treeMetric("Experience", value: "\(number(Double(skill.xp_milli) / 1000)) XP")
            treeMetric("Verified milestones", value: "\(skill.mastery)")
          }
          RowDivider()
          requirements(skill)
          if layout.unresolved.contains(skill.id) {
            Label(
              "Some prerequisites could not be resolved.", systemImage: "exclamationmark.triangle"
            )
            .font(.system(size: 11)).foregroundStyle(AppStyle.amber)
          }
          let quests = questsBySkill[skill.id, default: []]
          if !quests.isEmpty {
            Text(
              L(
                "%d / %d quests completed", quests.filter { fulfilled.contains($0.id) }.count,
                quests.count)
            )
            .font(.system(size: 12)).foregroundStyle(.secondary)
          }
          if current != .locked {
            Button {
              store.sheet = .mastery(skill.id)
            } label: {
              Label("Verify mastery…", systemImage: "checkmark.seal")
                .frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).controlSize(.large).pointingHandCursor()
              .disabled(!state.canVerifySkill(skill.id, summary: summary))
            if !state.skillQuestsCompleted(skill.id) {
              HintButton(text: "Complete all quests to verify this skill.")
            }
          }
          RowDivider()
          VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
              Text("Unlocks").font(.system(size: 13, weight: .semibold))
              HintButton(text: "New branches appear when you add dependent skills.")
            }
            let children = state.skills.filter { $0.prerequisites.contains(skill.id) }
            if !children.isEmpty {
              ForEach(children) { child in
                Button {
                  reveal(child.id)
                } label: {
                  HStack(spacing: 10) {
                    Image(systemName: status(child).symbol).foregroundStyle(status(child).color)
                    Text(child.displayTitle).font(.system(size: 12)).lineLimit(2)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(
                      .secondary)
                  }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).pointingHandCursor()
              }
            }
          }
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
  private func treeMetric(_ title: String, value: String) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(value).font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
      Text(L(title)).font(.system(size: 10)).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
  @ViewBuilder private func requirements(_ skill: Skill) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 6) {
        Text("To unlock").font(.system(size: 13, weight: .semibold))
        if !skill.prerequisites.isEmpty {
          HintButton(
            text: "Verify one milestone in each prerequisite skill. XP alone does not unlock the next skill."
          )
        }
      }
      if skill.prerequisites.isEmpty {
        HStack(spacing: 6) {
          Label("No prerequisites", systemImage: "checkmark.circle.fill")
            .font(.system(size: 12)).foregroundStyle(AppStyle.mint)
          HintButton(text: "You can start practicing this skill.")
        }
      } else {
        let parents = skill.prerequisites
        let count = parents.filter { (skillIndex[$0]?.mastery ?? 0) > 0 }.count
        Text(L("%d of %d requirements met", count, parents.count)).font(.system(size: 11))
          .foregroundStyle(.secondary)
        ProgressTrack(value: Double(count) / Double(parents.count) * 100)
        ForEach(parents, id: \.self) { id in
          let parent = skillIndex[id]
          let met = (parent?.mastery ?? 0) > 0
          Button {
            if parent != nil { reveal(id) }
          } label: {
            HStack(alignment: .top, spacing: 10) {
              Image(systemName: met ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(met ? AppStyle.mint : AppStyle.amber).padding(.top, 2)
              VStack(alignment: .leading, spacing: 4) {
                Text(parent?.displayTitle ?? L("Missing prerequisite")).font(
                  .system(size: 12, weight: .medium))
                Text(LocalizedStringKey(met ? "Milestone verified" : "Verify 1 milestone"))
                  .font(.system(size: 11)).foregroundStyle(.secondary)
              }
              Spacer(minLength: 0)
              Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(.secondary)
                .padding(.top, 4)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
          }.buttonStyle(.plain).pointingHandCursor().disabled(parent == nil)
        }
      }
    }
  }
}

private enum TreeStatus: CaseIterable {
  case available, verified, locked, closed
  var title: String {
    switch self {
    case .available: "Available"
    case .verified: "Verified"
    case .locked: "Locked"
    case .closed: "Closed"
    }
  }
  var symbol: String {
    switch self {
    case .available: "lock.open"
    case .verified: "checkmark.seal.fill"
    case .locked: "lock.fill"
    case .closed: "archivebox"
    }
  }
  var color: Color {
    switch self {
    case .available: AppStyle.accent
    case .verified: AppStyle.mint
    case .locked, .closed: .secondary
    }
  }
}

private struct TreeNode: View {
  @Environment(\.locale) private var locale
  @Environment(\.colorScheme) private var scheme
  let skill: Skill
  let status: TreeStatus
  let selected: Bool
  let onRoute: Bool
  let dimmed: Bool
  let requirements: Int
  let met: Int
  var questCount: String? = nil
  let onOpen: () -> Void
  let action: () -> Void
  @State private var hovered = false
  var body: some View {
    let _ = locale
    Button(action: action) {
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 8) {
          Image(systemName: treeDomain(skill.domain).symbol)
            .font(.system(size: 13)).foregroundStyle(status.color)
            .frame(width: 20, height: 24)
          Text(skill.displayTitle).font(.system(size: 13, weight: .semibold)).lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
          Image(systemName: status.symbol).font(.system(size: 10)).foregroundStyle(status.color)
        }
        Spacer(minLength: 0)
        HStack {
          Text(LocalizedStringKey(status.title)).font(.system(size: 10, weight: .medium))
            .foregroundStyle(
              status.color)
          Spacer()
          Text(
            questCount
              ?? (requirements > 0 && status == .locked
                ? "\(met)/\(requirements)" : "\(number(Double(skill.xp_milli) / 1000)) XP")
          )
          .font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
        }
        ProgressTrack(value: requirements == 0 ? 1 : Double(met) / Double(requirements), total: 1,
                      color: status == .available ? .white : status.color.opacity(status == .locked ? 0.5 : 0.85),
                      height: 3, animate: false).accessibilityHidden(true)
      }
      .padding(14).frame(width: SkillTreeLayout.card.width, height: SkillTreeLayout.card.height)
      .background {
        RoundedRectangle(cornerRadius: 14)
          .fill(AppChrome.island(scheme: scheme))
          .overlay {
            RoundedRectangle(cornerRadius: 14).fill(status.color.opacity(selected ? 0.08 : 0))
          }
          .overlay {
            RoundedRectangle(cornerRadius: 14).strokeBorder(
              selected
                ? AppStyle.accent
                : (hovered || onRoute ? status.color.opacity(0.5) : AppChrome.cardStroke(scheme: scheme)),
              lineWidth: selected ? 2 : 1)
          }
          .shadow(
            color: .black.opacity(scheme == .dark ? 0.12 : 0.04), radius: 4, y: 2)
      }
      .opacity(dimmed ? 0.3 : 1).contentShape(RoundedRectangle(cornerRadius: 14))
    }
    .buttonStyle(.plain).onHover { hovered = $0 }
    .highPriorityGesture(
      TapGesture(count: 2).exclusively(before: TapGesture(count: 1))
        .onEnded { result in
          switch result {
          case .first: onOpen()
          case .second: action()
          }
        }
    )
    .accessibilityAction(named: Text("Quest tree"), onOpen)
    .accessibilityLabel("\(skill.displayTitle), \(L(status.title))")
    .accessibilityValue("\(number(Double(skill.xp_milli) / 1000)) XP")
    .accessibilityAddTraits(selected ? [.isSelected] : []).pointingHandCursor()
  }
}

private func treeDomain(_ domain: String) -> (title: String, symbol: String) {
  switch domain {
  case "Mind": ("Learning", "brain.head.profile")
  case "Body": ("Physical fitness", "figure.run")
  case "Organization": ("Organization", "square.stack.3d.up")
  case "Social": ("Social", "person.2")
  case "Recovery": ("Recovery", "leaf")
  default: (domain, "circle.hexagongrid")
  }
}
