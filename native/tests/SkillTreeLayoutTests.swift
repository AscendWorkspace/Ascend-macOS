#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

@main struct SkillTreeLayoutTests {
  static func skill(_ id: String, _ parents: [String] = []) -> Skill {
    Skill(
      id: id, title: id, domain: "Mind", xp_milli: 0, mastery: 0, evidence: [],
      prerequisites: parents)
  }
  static func main() {
    precondition(SkillTreeLayout(skills: []).frames.isEmpty)
    let skills = [
      skill("A"), skill("B", ["A"]), skill("C", ["A"]), skill("D", ["B", "C"]), skill("E"),
    ]
    let graph = SkillTreeLayout(skills: skills)
    precondition(graph.columns.count == 3)
    precondition(Set(graph.columns[0]) == ["A", "E"])
    precondition(Set(graph.columns[1]) == ["B", "C"])
    precondition(graph.columns[2] == ["D"])
    precondition(graph.edges.count == 4)
    precondition(graph.ancestors(of: "D", skills: skills) == ["A", "B", "C", "D"])
    for edge in graph.edges {
      precondition(graph.frames[edge.source]!.maxX < graph.frames[edge.target]!.minX)
    }
    let frames = Array(graph.frames.values)
    for i in frames.indices {
      precondition(graph.size.width >= frames[i].maxX && graph.size.height >= frames[i].maxY)
      for j in frames.indices where j > i { precondition(!frames[i].intersects(frames[j])) }
    }
    let cache = SkillTreeLayoutCache()
    precondition(
      cache.layout(skills: skills, key: SkillTreeLayout.signature(skills)).columns.count == 3)
    var updated = skills
    updated[0].xp_milli = 20_000
    updated[0].mastery = 1
    precondition(SkillTreeLayout.signature(updated) == SkillTreeLayout.signature(skills))
    updated[3].prerequisites = ["A"]
    precondition(SkillTreeLayout.signature(updated) != SkillTreeLayout.signature(skills))
    precondition(SkillTreeLayout(skills: updated).columns.count == 2)
    precondition(
      cache.layout(skills: updated, key: SkillTreeLayout.signature(updated)).columns.count == 2)
    let orphan = SkillTreeLayout(skills: [skill("A", ["missing"])])
    precondition(orphan.unresolved == ["A"] && orphan.frames.count == 1)
    let cycle = [skill("A", ["B"]), skill("B", ["A"]), skill("C", ["B"])]
    let cyclic = SkillTreeLayout(skills: cycle)
    precondition(cyclic.frames.count == 3 && cyclic.unresolved.count == 3)
    precondition(cyclic.ancestors(of: "C", skills: cycle) == ["A", "B", "C"])
    precondition(SkillTreeLayout(skills: [skill("A"), skill("A")]).frames.count == 1)
    precondition(SkillTreeLayout(skills: [skill("A"), skill("B", ["A", "A"])]).edges.count == 1)
    let chain = (0..<1000).map { skill("n\($0)", $0 == 0 ? [] : ["n\($0 - 1)"]) }
    let large = SkillTreeLayout(skills: chain)
    precondition(large.frames.count == 1000 && large.edges.count == 999)
    precondition(large.ancestors(of: "n999", skills: chain).count == 1000)
    let forest = SkillTreeLayout(skills: (0..<1000).map { skill("r\($0)") })
    precondition(forest.frames.count == 1000 && forest.columns.count == 1)
    // A compact layout must not collapse either deep chains or broad forests to one line.
    func validateCompact(_ layout: SkillTreeLayout) {
      let frames = Array(layout.frames.values)
      precondition(Set(frames.map(\.minX)).count > 1 && Set(frames.map(\.minY)).count > 1)
      precondition(layout.size.width / layout.size.height < 3)
      precondition(layout.size.height / layout.size.width < 3)
      for (index, frame) in frames.enumerated() {
        precondition(CGRect(origin: .zero, size: layout.size).contains(frame))
        for other in frames.dropFirst(index + 1) { precondition(!frame.intersects(other)) }
      }
      for label in layout.stageLabels {
        precondition(CGRect(origin: .zero, size: layout.size).contains(label.frame))
        precondition(!frames.contains { $0.intersects(label.frame) })
      }
      for edge in layout.edges {
        let geometry = layout.geometry(for: edge)!
        precondition(geometry.start != geometry.end)
        precondition(geometry.control2 != geometry.end)
      }
    }
    for count in [7, 64, 1000] {
      let layout = SkillTreeLayout(skills: Array(chain.prefix(count)))
      validateCompact(layout)
      precondition(layout.edges.count == count - 1)
      precondition(layout.columns.count == count)
      let curves = layout.edges.compactMap { layout.geometry(for: $0) }
      precondition(curves.contains { $0.end.x < $0.start.x })
      precondition(curves.contains { $0.end.y > $0.start.y && $0.end.x == $0.start.x })
      print("Chain \(count): \(Int(layout.size.width)) x \(Int(layout.size.height))")
    }
    validateCompact(forest)
    validateCompact(SkillTreeLayout(skills: (0..<5).map { skill("r\($0)") }))
    let wide = [skill("root")] + (0..<120).map { skill("branch\($0)", ["root"]) }
      + [skill("merge", (0..<120).map { "branch\($0)" })]
    let wideGraph = SkillTreeLayout(skills: wide)
    validateCompact(wideGraph)
    precondition(wideGraph.columns.count == 3 && wideGraph.edges.count == 240)

    var camera = GraphViewport()
    let viewport = CGSize(width: 800, height: 600)
    camera.pan(by: CGSize(width: 90, height: -30))
    let world = CGPoint(x: 140, y: 210)
    let cursor = camera.screenPoint(world)
    for zoom in [0.4, 1.4, 10.0, 0.0001] as [CGFloat] {
      camera.zoom(to: zoom, around: cursor)
      let point = camera.screenPoint(world)
      precondition(abs(point.x - cursor.x) < 0.0001 && abs(point.y - cursor.y) < 0.0001)
    }
    precondition(camera.zoom == GraphViewport.minZoom)
    camera.fit(large.size, in: viewport)
    let fitted = camera.visibleRect(in: viewport)
    precondition(fitted.contains(CGRect(origin: .zero, size: large.size)))
    camera.center(on: world, in: viewport)
    let centered = camera.screenPoint(world)
    precondition(abs(centered.x - viewport.width / 2) < 0.0001)
    precondition(abs(centered.y - viewport.height / 2) < 0.0001)
    print("Compact layout, arrow directions, camera anchoring, pan and fit OK")
    print(
      "Skill tree OK: roots, branches, merged prerequisites, ordering, non-overlap, updates, missing references, cycles, duplicate IDs, 1000-node chain and forest"
    )
  }
}
