import SwiftUI
import AppKit

// Block-level Markdown rendering with Foundation's inline Markdown parser.
// The model's output is treated as text, never executable HTML.
private struct AIMarkdownBlock {
  enum Kind { case paragraph, heading(Int), bullet(String), quote, code(String), rule, table }
  let kind: Kind
  let text: String
}

private func aiMarkdownBlocks(_ source: String) -> [AIMarkdownBlock] {
  let lines = source.components(separatedBy: .newlines)
  var result: [AIMarkdownBlock] = []
  var paragraph: [String] = []
  var index = 0
  func flush() {
    if !paragraph.isEmpty {
      result.append(.init(kind: .paragraph, text: paragraph.joined(separator: "\n")))
      paragraph.removeAll(keepingCapacity: true)
    }
  }
  while index < lines.count {
    let line = lines[index]
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
      flush()
      let fence = String(trimmed.prefix(while: { $0 == trimmed.first }))
      let language = String(trimmed.dropFirst(fence.count)).trimmingCharacters(in: .whitespaces)
      index += 1
      var code: [String] = []
      while index < lines.count {
        let end = lines[index].trimmingCharacters(in: .whitespaces)
        if end.hasPrefix(fence), end.allSatisfy({ $0 == fence.first }) { index += 1; break }
        code.append(lines[index]); index += 1
      }
      result.append(.init(kind: .code(language), text: code.joined(separator: "\n")))
      continue
    }
    if trimmed.isEmpty { flush(); index += 1; continue }
    let hashes = trimmed.prefix(while: { $0 == "#" }).count
    if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " {
      flush(); result.append(.init(kind: .heading(hashes), text: String(trimmed.dropFirst(hashes + 1))))
    } else if ["---", "***", "___"].contains(trimmed) {
      flush(); result.append(.init(kind: .rule, text: ""))
    } else if trimmed.hasPrefix(">") {
      flush(); result.append(.init(kind: .quote, text: String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)))
    } else if let range = trimmed.range(of: #"^(?:[-+*•]|[0-9]+[.)])\s+"#, options: .regularExpression) {
      flush()
      let marker = String(trimmed[range]).trimmingCharacters(in: .whitespaces)
      let body = String(trimmed[range.upperBound...])
      result.append(.init(kind: .bullet(marker.first?.isNumber == true ? marker : "•"), text: body))
    } else if trimmed.contains("|"), index + 1 < lines.count,
              lines[index + 1].range(of: #"^\s*\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)+\|?\s*$"#, options: .regularExpression) != nil {
      flush()
      var rows = [trimmed]
      index += 2
      while index < lines.count && lines[index].contains("|") && !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
        rows.append(lines[index]); index += 1
      }
      result.append(.init(kind: .table, text: rows.joined(separator: "\n")))
      continue
    } else { paragraph.append(line) }
    index += 1
  }
  flush()
  return result
}

// Cache bounded parsed blocks and inline attributed strings across lazy-row
// recycling. Scrolling back to an old message must not reparse its Markdown.
private final class AIMarkdownDocument: NSObject {
  let blocks: [AIMarkdownBlock]
  init(_ source: String) { blocks = aiMarkdownBlocks(source) }
}
private final class AIMarkdownInline: NSObject {
  let value: AttributedString?
  init(_ text: String) {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    guard var parsed = try? AttributedString(markdown: text, options: options) else { value = nil; return }
    let unsafe = parsed.runs.compactMap { run -> Range<AttributedString.Index>? in
      guard let url = run[AttributeScopes.FoundationAttributes.LinkAttribute.self], !["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
      return run.range
    }
    for range in unsafe { parsed[range][AttributeScopes.FoundationAttributes.LinkAttribute.self] = nil }
    value = parsed
  }
}
@MainActor private enum AIMarkdownCache {
  static let documents: NSCache<NSString, AIMarkdownDocument> = {
    let cache = NSCache<NSString, AIMarkdownDocument>()
    cache.countLimit = 96; cache.totalCostLimit = 12 * 1024 * 1024
    return cache
  }()
  static let inlines: NSCache<NSString, AIMarkdownInline> = {
    let cache = NSCache<NSString, AIMarkdownInline>()
    cache.countLimit = 1200; cache.totalCostLimit = 12 * 1024 * 1024
    return cache
  }()
  static func document(_ source: String) -> AIMarkdownDocument {
    let key = source as NSString
    if let cached = documents.object(forKey: key) { return cached }
    let parsed = AIMarkdownDocument(source)
    documents.setObject(parsed, forKey: key, cost: max(1, key.length * 8))
    return parsed
  }
  static func inline(_ source: String) -> AIMarkdownInline {
    let key = source as NSString
    if let cached = inlines.object(forKey: key) { return cached }
    let parsed = AIMarkdownInline(source)
    inlines.setObject(parsed, forKey: key, cost: max(1, key.length * 8))
    return parsed
  }
}

struct AIMarkdownView: View {
  let source: String
  private func inline(_ text: String) -> Text {
    guard let value = AIMarkdownCache.inline(text).value else { return Text(verbatim: text) }
    return Text(value)
  }
  var body: some View {
    LazyVStack(alignment: .leading, spacing: 9) {
      ForEach(Array(AIMarkdownCache.document(source).blocks.enumerated()), id: \.offset) { _, block in
        blockView(block)
      }
    }.font(.system(size: 14)).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
  }
  @ViewBuilder private func blockView(_ block: AIMarkdownBlock) -> some View {
    switch block.kind {
    case .paragraph: inline(block.text).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    case .heading(let level):
      inline(block.text).font(.system(size: level == 1 ? 21 : level == 2 ? 18 : 15, weight: .semibold))
        .padding(.top, 4).fixedSize(horizontal: false, vertical: true)
    case .bullet(let marker):
      HStack(alignment: .top, spacing: 8) {
        Text(verbatim: marker).foregroundStyle(.secondary).frame(minWidth: 17, alignment: .trailing)
        inline(block.text).fixedSize(horizontal: false, vertical: true)
      }
    case .quote:
      HStack(alignment: .top, spacing: 10) {
        RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.5)).frame(width: 3)
        inline(block.text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }.fixedSize(horizontal: false, vertical: true)
    case .code(let language):
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Text(verbatim: language.isEmpty ? L("Code") : language).font(.caption).foregroundStyle(.secondary)
          Spacer()
          Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(block.text, forType: .string)
          } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.plain).help("Copy code").accessibilityLabel("Copy code").pointingHandCursor()
        }
        WorkspaceScrollView(.horizontal, showsIndicators: true) {
          Text(verbatim: block.text).font(.system(size: 12, design: .monospaced)).fixedSize(horizontal: true, vertical: true)
            .padding(.bottom, 4)
        }
      }.padding(12).background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
    case .rule: Divider()
    case .table:
      let rows = block.text.components(separatedBy: .newlines).map { row in
        row.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "|")))
          .components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
      }
      if rows.count > 50 || rows.contains(where: { $0.count > 12 }) {
        Text(verbatim: block.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      } else {
        WorkspaceScrollView(.horizontal, showsIndicators: true) {
          Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
              GridRow {
                ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                  inline(cell).fontWeight(rowIndex == 0 ? .semibold : .regular).padding(.vertical, 7)
                }
              }
              Divider().gridCellUnsizedAxes(.horizontal)
            }
          }.padding(.horizontal, 10).fixedSize(horizontal: true, vertical: false)
        }.background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
      }
    }
  }
}
