#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// A bounded, iterative DAG layout. It never follows dependencies recursively.
struct SkillTreeLayout {
  struct Edge: Identifiable {
    let source: String
    let target: String
    var id: String { source + ":" + target }
  }
  static let card = CGSize(width: 216, height: 116)
  static let columnSpacing: CGFloat = 304
  static let rowSpacing: CGFloat = 148
  struct StageLabel: Identifiable {
    let id: Int
    let rank: Int
    let frame: CGRect
  }
  struct EdgeGeometry {
    let start: CGPoint
    let end: CGPoint
    let control1: CGPoint
    let control2: CGPoint
    var bounds: CGRect {
      let points = [start, end, control1, control2]
      let xs = points.map(\.x), ys = points.map(\.y)
      return CGRect(x: xs.min()!, y: ys.min()!, width: max(1, xs.max()! - xs.min()!),
                    height: max(1, ys.max()! - ys.min()!))
    }
  }
  var frames: [String: CGRect] = [:]
  var stageLabels: [StageLabel] = []
  private var bandsByID: [String: Int] = [:]
  var edges: [Edge] = []
  var columns: [[String]] = []
  var size = CGSize(width: 360, height: 300)
  var unresolved = Set<String>()

  static func signature(_ skills: [Skill]) -> String {
    skills.map { $0.id + ":" + $0.domain + ":" + $0.prerequisites.joined(separator: ",") }
      .joined(separator: "|")
  }

  struct Node {
    let id: String
    let domain: String
    let prerequisites: [String]
  }
  init(skills: [Skill]) {
    self.init(
      nodes: skills.map { Node(id: $0.id, domain: $0.domain, prerequisites: $0.prerequisites) })
  }
  init(quests: [Quest]) {
    self.init(
      nodes: quests.map { Node(id: $0.id, domain: $0.skill_id, prerequisites: $0.dependencies) })
  }
  static func signature(_ quests: [Quest]) -> String {
    quests.map { $0.id + ":" + $0.skill_id + ":" + $0.dependencies.joined(separator: ",") }.joined(
      separator: "|")
  }
  private init(nodes skills: [Node]) {
    let byID = Dictionary(skills.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var seen = Set<String>()
    let ids = skills.compactMap { seen.insert($0.id).inserted ? $0.id : nil }
    guard !ids.isEmpty else { return }
    let order = Dictionary(
      ids.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
    var children: [String: [String]] = [:]
    var remaining: [String: Int] = [:]
    var ranks: [String: Int] = [:]
    for id in ids {
      let parents = Set(byID[id]?.prerequisites ?? [])
      remaining[id] = parents.filter { byID[$0] != nil }.count
      ranks[id] = 0
      for parent in parents.sorted() {
        guard byID[parent] != nil else {
          unresolved.insert(id)
          continue
        }
        children[parent, default: []].append(id)
        edges.append(Edge(source: parent, target: id))
      }
    }
    var queue = ids.filter { remaining[$0] == 0 }
    var index = 0
    while index < queue.count {
      let id = queue[index]
      index += 1
      for child in children[id] ?? [] {
        ranks[child] = max(ranks[child, default: 0], ranks[id, default: 0] + 1)
        remaining[child, default: 0] -= 1
        if remaining[child] == 0 { queue.append(child) }
      }
    }
    let cyclic = ids.filter { remaining[$0, default: 0] > 0 }
    let lastRank = (queue.compactMap { ranks[$0] }.max() ?? -1) + 1
    for id in cyclic {
      unresolved.insert(id)
      ranks[id] = lastRank
    }
    columns = Array(repeating: [], count: (ranks.values.max() ?? 0) + 1)
    for id in ids { columns[ranks[id, default: 0]].append(id) }
    var rowIndex: [String: Double] = [:]
    let domainOrder = ["Mind", "Body", "Organization", "Social", "Recovery"]
    for column in columns.indices {
      columns[column].sort { a, b in
        func weight(_ id: String) -> Double {
          let parents = (byID[id]?.prerequisites ?? []).compactMap { rowIndex[$0] }
          if !parents.isEmpty { return parents.reduce(0, +) / Double(parents.count) }
          return Double(domainOrder.firstIndex(of: byID[id]?.domain ?? "") ?? 5) * 1000
            + Double(order[id, default: 0])
        }
        let lhs = weight(a)
        let rhs = weight(b)
        return lhs == rhs ? order[a, default: 0] < order[b, default: 0] : lhs < rhs
      }
      for (row, id) in columns[column].enumerated() { rowIndex[id] = Double(row) }
    }
    placeCompactly(nodeCount: ids.count)
  }

  /// Keep topological ranks in `columns`, but pack their visual slices into alternating
  /// horizontal bands. Tall ranks are split without changing any dependency or rank.
  private mutating func placeCompactly(nodeCount: Int) {
    let aspect = Self.rowSpacing / Self.columnSpacing
    let bandCapacity = max(3, Int(ceil(sqrt(CGFloat(nodeCount) * aspect))))
    let rowCapacity = columns.count == 1
      ? max(1, Int(ceil(Double(nodeCount) / Double(bandCapacity))))
      : max(2, Int(ceil(sqrt(CGFloat(nodeCount) / aspect))))
    var slices: [(rank: Int, ids: [String])] = []
    for (rank, ids) in columns.enumerated() {
      for offset in stride(from: 0, to: ids.count, by: rowCapacity) {
        slices.append((rank, Array(ids[offset..<min(offset + rowCapacity, ids.count)])))
      }
    }
    let physicalColumns = min(bandCapacity, slices.count)
    let padding: CGFloat = 44
    let bandGap: CGFloat = 72
    var top: CGFloat = 72
    for start in stride(from: 0, to: slices.count, by: bandCapacity) {
      let bandIndex = start / bandCapacity
      let band = slices[start..<min(start + bandCapacity, slices.count)]
      let rows = band.map { $0.ids.count }.max() ?? 1
      let bandHeight = Self.card.height + CGFloat(rows - 1) * Self.rowSpacing
      for (offset, slice) in band.enumerated() {
        // A partial reverse band starts at the right edge, adjacent to the previous band.
        let column = bandIndex.isMultiple(of: 2) ? offset : physicalColumns - 1 - offset
        let x = padding + CGFloat(column) * Self.columnSpacing
        let inset = CGFloat(rows - slice.ids.count) * Self.rowSpacing / 2
        let y = top + inset
        stageLabels.append(StageLabel(id: start + offset, rank: slice.rank,
          frame: CGRect(x: x, y: y - 28, width: Self.card.width, height: 24)))
        for (row, id) in slice.ids.enumerated() {
          frames[id] = CGRect(x: x, y: y + CGFloat(row) * Self.rowSpacing,
                              width: Self.card.width, height: Self.card.height)
          bandsByID[id] = bandIndex
        }
      }
      top += bandHeight + bandGap
    }
    size = CGSize(width: padding * 2 + CGFloat(physicalColumns - 1) * Self.columnSpacing + Self.card.width,
                  height: top - bandGap + padding)
  }

  /// Select ports and arrow direction using the actual card geometry, not rank order.
  func geometry(for edge: Edge) -> EdgeGeometry? {
    guard let source = frames[edge.source], let target = frames[edge.target] else { return nil }
    if edge.source == edge.target {
      let start = CGPoint(x: source.midX, y: source.minY)
      let end = CGPoint(x: source.maxX, y: source.midY)
      return EdgeGeometry(start: start, end: end,
        control1: CGPoint(x: source.midX, y: source.minY - 42),
        control2: CGPoint(x: source.maxX + 42, y: source.midY))
    }
    if bandsByID[edge.source] != bandsByID[edge.target] || source.midX == target.midX {
      let direction: CGFloat = target.midY >= source.midY ? 1 : -1
      let start = CGPoint(x: source.midX, y: direction > 0 ? source.maxY : source.minY)
      let end = CGPoint(x: target.midX, y: direction > 0 ? target.minY : target.maxY)
      let bend = max(10, abs(end.y - start.y) * 0.5)
      return EdgeGeometry(start: start, end: end,
        control1: CGPoint(x: start.x, y: start.y + direction * bend),
        control2: CGPoint(x: end.x, y: end.y - direction * bend))
    }
    let direction: CGFloat = target.midX > source.midX ? 1 : -1
    let start = CGPoint(x: direction > 0 ? source.maxX : source.minX, y: source.midY)
    let end = CGPoint(x: direction > 0 ? target.minX : target.maxX, y: target.midY)
    let bend = max(12, abs(end.x - start.x) * 0.5)
    return EdgeGeometry(start: start, end: end,
      control1: CGPoint(x: start.x + direction * bend, y: start.y),
      control2: CGPoint(x: end.x - direction * bend, y: end.y))
  }

  func ancestors(of id: String, skills: [Skill]) -> Set<String> {
    let parents = Dictionary(
      skills.map { ($0.id, $0.prerequisites) }, uniquingKeysWith: { a, _ in a })
    return ancestors(of: id, parents: parents)
  }
  func ancestors(of id: String, quests: [Quest]) -> Set<String> {
    ancestors(
      of: id,
      parents: Dictionary(quests.map { ($0.id, $0.dependencies) }, uniquingKeysWith: { a, _ in a }))
  }
  private func ancestors(of id: String, parents: [String: [String]]) -> Set<String> {
    var visited = Set<String>()
    var pending = [id]
    while let next = pending.popLast() {
      guard visited.insert(next).inserted else { continue }
      pending.append(contentsOf: (parents[next] ?? []).filter { !visited.contains($0) })
    }
    return visited
  }
}

/// Main-view cache: geometry changes with dependencies, never with timer ticks or XP.
final class SkillTreeLayoutCache {
  private var key: String?
  private var value = SkillTreeLayout(skills: [])
  func layout(quests: [Quest], key: String) -> SkillTreeLayout {
    if self.key != key {
      value = SkillTreeLayout(quests: quests)
      self.key = key
    }
    return value
  }
  func layout(skills: [Skill], key: String) -> SkillTreeLayout {
    if self.key != key {
      value = SkillTreeLayout(skills: skills)
      self.key = key
    }
    return value
  }
}

/// Camera in viewport points. A world point under the cursor remains fixed during zoom.
struct GraphViewport {
  static let minZoom: CGFloat = 0.025
  static let maxZoom: CGFloat = 1.6
  private(set) var zoom: CGFloat = 0.85
  private(set) var origin = CGPoint.zero

  mutating func pan(by translation: CGSize) {
    origin.x += translation.width
    origin.y += translation.height
  }
  mutating func zoom(to requested: CGFloat, around anchor: CGPoint) {
    guard requested.isFinite, anchor.x.isFinite, anchor.y.isFinite else { return }
    let next = min(Self.maxZoom, max(Self.minZoom, requested))
    let ratio = next / zoom
    origin = CGPoint(x: anchor.x - (anchor.x - origin.x) * ratio,
                     y: anchor.y - (anchor.y - origin.y) * ratio)
    zoom = next
  }
  func screenPoint(_ point: CGPoint) -> CGPoint {
    CGPoint(x: origin.x + point.x * zoom, y: origin.y + point.y * zoom)
  }
  func visibleRect(in viewport: CGSize) -> CGRect {
    CGRect(x: -origin.x / zoom, y: -origin.y / zoom,
           width: viewport.width / zoom, height: viewport.height / zoom)
  }
  mutating func center(on point: CGPoint, in viewport: CGSize) {
    origin = CGPoint(x: viewport.width / 2 - point.x * zoom,
                     y: viewport.height / 2 - point.y * zoom)
  }
  mutating func fit(_ content: CGSize, in viewport: CGSize, maximum: CGFloat = 1.25) {
    guard content.width > 0, content.height > 0, viewport.width > 0, viewport.height > 0 else { return }
    zoom = min(Self.maxZoom, max(Self.minZoom, min(maximum,
      min(max(1, viewport.width - 24) / content.width, max(1, viewport.height - 24) / content.height))))
    center(on: CGPoint(x: content.width / 2, y: content.height / 2), in: viewport)
  }
}
