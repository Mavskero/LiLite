import SwiftUI

/// Only mount cards around the viewport: a long timeline can contain expensive text and galleries.
/// Measured heights are keyed by item and width; rows keep their identity when their lane changes.
struct FeedWaterfall<Item: Identifiable, Row: View>: View {
  let items: [Item], available: CGFloat, viewport: CGFloat, columns: Int
  @ViewBuilder let row: (Item) -> Row
  @State private var measured: [Item.ID: CGSize] = [:]
  @State private var pending = PendingSizes<Item.ID>()
  /// Bumped with every `measured` write, so the body can tell a re-plan from new content.
  @State private var measuredVersion = 0
  @State private var content = ContentGeneration()
  var body: some View {
    // A body run that did not come from a new measurement came from the list (new items, a new
    // `row`, a new width): only then may the cards' content differ. Re-plans and scrolling keep
    // the generation, and the mounted cards skip their bodies, moving only their offsets.
    let generation = content.next(measuredVersion: measuredVersion)
    let laneWidth = max(1, (available - CGFloat(columns - 1) * 4) / CGFloat(columns))
    let heights = items.map { item -> CGFloat in
      if let size = measured[item.id], abs(size.width - laneWidth) < 0.5 {
        return size.height
      }
      return 240
    }
    let plan = FeedColumnPlan(width: available, columns: columns, heights: heights)
    FeedWaterfallWindow(
      items: items, available: available, viewport: viewport, plan: plan, generation: generation, row: row
    ) { id, size in
      guard size.width > 0, size.height.isFinite else { return }
      let new = CGSize(width: size.width, height: ceil(size.height))
      guard (pending.sizes[id] ?? measured[id]) != new else { return }
      // Cards that scroll in together report their heights one by one in the same pass. Each
      // used to re-plan every lane and move every mounted card on its own; apply them at once.
      pending.sizes[id] = new
      guard !pending.scheduled else { return }
      pending.scheduled = true
      DispatchQueue.main.async {
        pending.scheduled = false
        let batch = pending.sizes
        pending.sizes = [:]
        var next = measured
        for (key, value) in batch { next[key] = value }
        if next != measured {
          measured = next
          measuredVersion &+= 1
        }
      }
    }
    .onChange(of: items.count) { old, new in
      if new < old {
        let keep = Set(items.map(\.id))
        measured = measured.filter { keep.contains($0.key) }
      }
    }
  }
}

/// Observe scroll position below the layout planner, so a scroll never rebuilds every frame.
private struct FeedWaterfallWindow<Item: Identifiable, Row: View>: View {
  let items: [Item]
  let available: CGFloat
  let viewport: CGFloat
  let plan: FeedColumnPlan
  let generation: Int
  @ViewBuilder let row: (Item) -> Row
  let measure: (Item.ID, CGSize) -> Void
  @Environment(\.layoutDirection) private var direction
  @State private var region = 0
  private let step: CGFloat = 128
  var body: some View {
    let margin = max(350, viewport)
    let lo = CGFloat(region) * step - margin
    let hi = CGFloat(region + 1) * step + viewport + margin
    let visible = plan.visibleIndices(from: lo, through: hi)
    Color.clear.frame(width: max(1, available), height: max(1, plan.height))
      .overlay(alignment: .topLeading) {
        ZStack(alignment: .topLeading) {
          ForEach(visible.map { FeedVisibleItem(index: $0, item: items[$0]) }) { cell in
            let rect = plan.frames[cell.index]
            // In a stack, so a row that draws nothing (a moment folded under the one before it)
            // still measures, at no height: unmeasured, it kept the 240 pt guess and left that
            // much blank at the top of the next lanes.
            FeedWaterfallCell(key: .init(id: cell.id, generation: generation, width: plan.width)) {
              VStack(spacing: 0) { row(cell.item) }
            }.equatable()
              .padding(.horizontal, 6)
              .frame(width: plan.width, alignment: .leading)
              .fixedSize(horizontal: false, vertical: true)
              .onGeometryChange(for: CGSize.self) {
                $0.size
              } action: { size in
                measure(cell.id, size)
              }
              .id(cell.id)
              .accessibilitySortPriority(-Double(cell.index))
              .offset(x: direction == .rightToLeft ? -rect.minX : rect.minX, y: rect.minY)
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
      .onGeometryChange(for: Int.self) { proxy in
        let y = -proxy.frame(in: .scrollView(axis: .vertical)).minY
        return y.isFinite ? Int(floor(max(0, y) / step)) : 0
      } action: {
        region = $0
      }
  }
}

/// One mounted card: its body runs again only for new list content or a new lane width.
private struct FeedWaterfallCell<ID: Hashable, Content: View>: View, Equatable {
  struct Key: Equatable { let id: ID, generation: Int, width: CGFloat }
  let key: Key
  @ViewBuilder let content: () -> Content
  nonisolated static func == (a: Self, b: Self) -> Bool { a.key == b.key }
  var body: some View { content() }
}

/// See `FeedWaterfall.body`. A class, so counting in the body writes no state.
@MainActor private final class ContentGeneration {
  private var seenVersion: Int?
  private(set) var value = 0
  func next(measuredVersion: Int) -> Int {
    if seenVersion == measuredVersion { value &+= 1 } else { seenVersion = measuredVersion }
    return value
  }
}

/// Heights reported since the last layout, not observed: writing them renders nothing.
@MainActor private final class PendingSizes<ID: Hashable> {
  var sizes: [ID: CGSize] = [:]
  var scheduled = false
}

private struct FeedVisibleItem<Item: Identifiable>: Identifiable {
  let index: Int, item: Item
  var id: Item.ID { item.id }
}
