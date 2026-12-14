import SwiftUI
import Observation

@MainActor @Observable final class PagerIndicatorMotion {
  private(set) var progress: CGFloat = 0
  private(set) var nearestIndex = 0

  func update(_ value: CGFloat) {
    guard value.isFinite, value != progress else { return }
    progress = value
    let nearest = Int(value.rounded())
    if nearestIndex != nearest { nearestIndex = nearest }
  }
}

/// Only the capsule observes the fractional position on every scrolling frame.
struct PagerIndicator<Choice: Hashable>: View {
  let choices: [Choice]
  let motion: PagerIndicatorMotion
  let frames: [Choice: CGRect]

  var body: some View {
    let p = min(max(0, motion.progress), CGFloat(max(0, choices.count - 1)))
    let i = Int(p.rounded(.down))
    let f = p - CGFloat(i)
    if choices.indices.contains(i), let a = frames[choices[i]] {
      let b = choices.indices.contains(i + 1) ? frames[choices[i + 1]] ?? a : a
      Capsule().fill(Color(uiColor: .tertiarySystemFill))
        .frame(width: a.width + (b.width - a.width) * f, height: a.height)
        .offset(x: a.minX + (b.minX - a.minX) * f, y: a.minY)
        .allowsHitTesting(false)
    }
  }
}

private struct ActiveCatalogPageKey:EnvironmentKey {static let defaultValue=true}
private struct PreparedCatalogPageKey:EnvironmentKey {static let defaultValue=true}
extension EnvironmentValues {
  var activeCatalogPage:Bool {
    get{self[ActiveCatalogPageKey.self]} set{self[ActiveCatalogPageKey.self]=newValue}
  }
  /// True for the selected page and its mounted neighbours: they may fetch their first page so
  /// a swipe slides onto real content instead of a spinner. Only the active page auto-pages.
  var preparedCatalogPage:Bool {
    get{self[PreparedCatalogPageKey.self]} set{self[PreparedCatalogPageKey.self]=newValue}
  }
}
private struct CatalogNavigationTitle: ViewModifier {
  let title: String, embedded: Bool
  @ViewBuilder func body(content: Content) -> some View {
    if embedded { content }
    else { content.navigationTitle(title) }
  }
}
extension View {
  func piliCatalogTitle(_ title: String, embedded: Bool) -> some View {
    modifier(CatalogNavigationTitle(title: title, embedded: embedded))
  }
}

/// Keep each visited page's list, scroll position and controls until its owning identity changes.
struct RetainedDeck<Choice:Hashable,Content:View>:View {
  let choices:[Choice]
  @Binding var selection:Choice
  var swipe=true
  // A supplied viewport keeps the page and its enclosing scroller from sizing one another.
  let viewport: CGSize?
  /// Fractional page position while the pager moves (0 = first page), for tab indicators that
  /// follow the finger like the original client's TabBar.
  let onProgress:((CGFloat)->Void)?
  @ViewBuilder let content:(Choice)->Content
  @Environment(\.activeCatalogPage) private var parentActive
  @State private var visited=Set<Choice>()
  @State private var scrolled:Choice?
  /// The page whose neighbours are mounted. It follows the selection a moment after a swipe
  /// settles, so building the next neighbour (a whole feed) happens on a still screen rather
  /// than in the frames that finish the swipe.
  @State private var center:Choice?
  @State private var pageWidth: CGFloat = 0
  /// No finger and no scroll animation on the pager, and the last request to put it back on a
  /// page (`settleIfNeeded`).
  @State private var resting = true
  @State private var settleRequest = 0
  init(choices:[Choice], selection:Binding<Choice>, swipe:Bool=true, progress:Binding<CGFloat>?=nil,
       viewport: CGSize? = nil, onProgress:((CGFloat)->Void)?=nil,
       @ViewBuilder content:@escaping (Choice)->Content) {
    self.choices=choices; _selection=selection; self.swipe=swipe; self.content=content; self.viewport=viewport
    // A write-only callback lets an indicator observe motion without subscribing the page.
    self.onProgress = onProgress ?? progress.map { binding in { binding.wrappedValue = $0 } }
  }
  @ViewBuilder private func page(_ key:Choice)->some View {
    Group {
      // Neighbours are mounted too, so a swipe reveals a real page instead of a blank one.
      if selection == key || visited.contains(key) || adjacent(key) {
        content(key).environment(\.activeCatalogPage,parentActive && selection==key)
          .environment(\.preparedCatalogPage,parentActive && (selection==key || adjacent(key)))
      } else {Color.clear}
    }.accessibilityHidden(selection != key).allowsHitTesting(selection == key)
  }
  @ViewBuilder private func sizedPage(_ choice: Choice) -> some View {
    if let viewport { page(choice).frame(width: viewport.width, height: viewport.height) }
    else { page(choice).containerRelativeFrame([.horizontal, .vertical]) }
  }
  private func adjacent(_ key:Choice)->Bool {
    guard swipe, let i=choices.firstIndex(of:center ?? selection), let j=choices.firstIndex(of:key) else{return false}
    return abs(i-j)==1
  }
  /// Back onto the selected page after a change of width. On the next turn: scrolled from inside
  /// the change, it landed by the old width, and a width that came straight back (the page
  /// returning under a swipe that took over its opening, 867 → 863 → 867) left the channel a
  /// page count times the difference to one side.
  private func realign(_ proxy: ScrollViewProxy) {
    DispatchQueue.main.async {
      var still = Transaction(); still.disablesAnimations = true
      withTransaction(still) { proxy.scrollTo(selection, anchor: .leading) }
    }
  }
  /// A restored offset can land exactly on a neighbour without any scroll phase
  /// change. Only the selected page accepts taps, so merely rounding to a whole
  /// page would leave a perfectly aligned but untappable feed.
  private func settleIfNeeded(_ position: CGFloat, _ proxy: ScrollViewProxy) {
    guard resting else { return }
    settleRequest &+= 1
    let target = selection
    guard let index = choices.firstIndex(of: target), abs(position - CGFloat(index)) > 0.002 else { return }
    let request = settleRequest
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
      guard request == settleRequest, resting, selection == target else { return }
      var still = Transaction(); still.disablesAnimations = true
      withTransaction(still) { proxy.scrollTo(target, anchor: .leading) }
    }
  }
  var body:some View {
    Group {
      if swipe {
        // A paging ScrollView instead of a page TabView: it reports a continuous offset (the
        // TabView only changed selection after the swipe settled, so the chips jumped), and
        // a tapped channel slides across instead of cutting.
        ScrollViewReader { proxy in
        ScrollView(.horizontal) {
          HStack(spacing: 0) {
            ForEach(choices, id: \.self) { choice in
              sizedPage(choice)
                .id(choice)
            }
          }.scrollTargetLayout()
        }
        // A new page width (interface scale, rotation, split view) kept the old offset, which
        // then sat between two pages: re-align on the selected one.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
          defer { pageWidth = width }
          guard pageWidth > 0, abs(pageWidth - width) > 0.5 else { return }
          realign(proxy)
        }
        // The pages take the given viewport's width, which can change on its own as well.
        .onChange(of: viewport?.width) { old, new in
          guard let old, let new, abs(old - new) > 0.5 else { return }
          realign(proxy)
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.paging)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .scrollPosition(id: $scrolled)
        .piliOnScrollGeometryChange(for: CGFloat.self) { g in
          g.containerSize.width > 0 ? g.contentOffset.x / g.containerSize.width : 0
        } action: { _, value in
          settleIfNeeded(value, proxy)
          onProgress?(min(max(0, value), CGFloat(max(0, choices.count - 1))))
        }
        .onAppear {
          resting = true
          if scrolled == nil { scrolled = selection }
          else if scrolled != selection { realign(proxy) }
        }
        .onDisappear { settleRequest &+= 1 }
        // Commit only once the pager rests, so a tapped jump across several pages does not
        // feed intermediate pages back into the selection mid-animation.
        .piliOnScrollPhaseChange { _, phase, geometry in
          resting = phase == .idle
          guard resting else { settleRequest &+= 1; return }
          if let value = scrolled, value != selection, choices.contains(value) { selection = value }
          if geometry.containerSize.width > 0 {
            settleIfNeeded(geometry.contentOffset.x / geometry.containerSize.width, proxy)
          }
        }
        .onChange(of: selection) { _, value in
          guard scrolled != value else { return }
          withAnimation(.smooth(duration: 0.32)) { scrolled = value }
        }
        }
      } else {
        ZStack {
          ForEach(choices,id:\.self){choice in
            Group {
              if let viewport { page(choice).frame(width: viewport.width, height: viewport.height) }
              else { page(choice) }
            }.opacity(choice==selection ? 1:0)
          }
        }.animation(.easeInOut(duration: 0.2), value: selection)
        // Without the pager the indicator still has to follow the selection.
        .onChange(of: selection, initial: true) { _, value in
          if let i = choices.firstIndex(of: value) {
            withAnimation(.snappy) { onProgress?(CGFloat(i)) }
          }
        }
      }
    }.onChange(of:selection,initial:true){_,v in
      visited.insert(v)
      if center == nil { center = v; return }
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(350))
        if selection == v, center != v { center = v }
      }
    }
      .onChange(of:choices){_,ids in visited.formIntersection(ids)}
  }
}
