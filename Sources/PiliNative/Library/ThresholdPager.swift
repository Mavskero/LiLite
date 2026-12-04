import SwiftUI

/// Keep neighboring pages available while the user's pan is in progress without relying on
/// UIPageViewController's non-configurable recognition distance.
struct ThresholdPager<Page: View>: View {
  let count: Int
  @Binding var page: Int
  var indicators = false
  var allows: (CGFloat) -> Bool = { _ in true }
  @ViewBuilder let content: (Int) -> Page
  @AppStorage(InterfaceInteraction.horizontal) private var threshold = 24.0
  @AppStorage(PagerDistance.key) private var distance = PagerDistance.standard
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var accepted: Bool?
  @State private var offset: CGFloat = 0
  @GestureState private var touched = false
  /// Settles on `page + delta`, carrying on from where the finger left the pages and at its
  /// speed, so a turn glides into place instead of jumping there.
  private func move(_ delta: Int, width: CGFloat = 0, speed: CGFloat = 0) {
    let target = min(max(0, page + delta), max(0, count - 1))
    // How far the pages still travel, and the finger's speed as a share of that per second.
    let travel = CGFloat(page - target) * width - offset
    let velocity = abs(travel) > 1 ? min(12, max(0, speed / travel)) : 0
    withAnimation(reduced ? nil : .interpolatingSpring(duration: 0.42, bounce: 0.04, initialVelocity: velocity)) {
      page = target
      offset = 0
    }
    accepted = nil
  }
  var body: some View {
    GeometryReader { g in
      let w = g.size.width
      ZStack {
        if count > 0 {
          ForEach(max(0, page - 1)..<max(max(0, page - 1), min(count, page + 2)), id: \.self) { i in
            content(i).frame(width: w, height: g.size.height)
              .offset(x: CGFloat(i - page) * w + offset)
              .allowsHitTesting(i == page).accessibilityHidden(i != page)
          }
        }
      }.frame(width: w, height: g.size.height).clipped().contentShape(Rectangle())
        .simultaneousGesture(
          DragGesture(minimumDistance: max(1, min(12, threshold)), coordinateSpace: .local).notingSwipeTapGuard()
            .updating($touched) { _, state, _ in state = true }
            .onChanged { v in
              let x = v.translation.width
              let y = v.translation.height
              guard count > 1 else { return }
              if accepted == nil {
                if EdgeBackTouch.active {
                  // Started in the Back edge strip: the swipe goes Back, not to the next page.
                  accepted = false
                } else if abs(y) > max(6, threshold) && abs(y) >= abs(x) {
                  accepted = false
                } else if InterfaceInteraction.horizontalDrag(x: x, y: y, threshold: threshold) {
                  accepted = allows(x)
                }
              }
              if accepted == true {
                let edge = (x > 0 && page == 0) || (x < 0 && page == count - 1)
                offset = edge ? x * 0.14 : x
              }
            }.onEnded { v in
              let x = v.translation.width
              let share = PagerDistance.clamped(distance)
              // 图片翻页距离: how far to drag; a flick needs to be heading half as far again.
              let enough =
                abs(x) >= w * share
                || (x * v.predictedEndTranslation.width > 0
                  && abs(v.predictedEndTranslation.width) >= w * min(0.9, share * 1.5))
              let delta = accepted == true && enough && allows(x) ? (x < 0 ? 1 : -1) : 0
              move(delta, width: w, speed: v.velocity.width)
            }
        )
        .onChange(of: touched) { _, down in
          if !down {
            Task { @MainActor in
              await Task.yield()
              if !touched && accepted != nil { move(0) }
            }
          }
        }
        .overlay(alignment: .bottom) {
          if indicators && count > 1 {
            HStack {
              Button {
                move(-1)
              } label: {
                Image(systemName: "chevron.left")
              }.disabled(page == 0).accessibilityLabel("上一张")
              Text("\(page + 1)/\(count)").monospacedDigit()
              Button {
                move(1)
              } label: {
                Image(systemName: "chevron.right")
              }.disabled(page + 1 >= count).accessibilityLabel("下一张")
            }.font(.caption.weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 4)
              .background(.regularMaterial, in: Capsule()).padding(6)
          }
        }.accessibilityAction(named: "上一页") { move(-1) }.accessibilityAction(named: "下一页") {
          move(1)
        }
    }.onChange(of: count, initial: true) { _, n in
      let valid = max(0, min(page, n - 1))
      if page != valid {
        page = valid
        offset = 0
        accepted = nil
      }
    }
  }
}
/// 图片与实况照片 → 翻页距离: the share of the page's width a drag must cover to turn it.
enum PagerDistance {
  static let key = "images.pageDistance"
  static let standard = 0.25
  static let range: ClosedRange<Double> = 0.1...0.5
  static func clamped(_ v: Double) -> CGFloat {
    CGFloat(v.isFinite ? min(range.upperBound, max(range.lowerBound, v)) : standard)
  }
}

@MainActor final class GalleryPagingEdges: ObservableObject {
  weak var scroll: UIScrollView?
  func allows(_ dx: CGFloat) -> Bool {
    guard let s = scroll, s.window != nil else { return true }
    guard !s.isZooming, s.pinchGestureRecognizer?.numberOfTouches ?? 0 < 2 else { return false }
    let left = -s.adjustedContentInset.left
    let right = max(left, s.contentSize.width + s.adjustedContentInset.right - s.bounds.width)
    return dx > 0 ? s.contentOffset.x <= left + 2 : s.contentOffset.x >= right - 2
  }
}

private struct SectionSwipe: ViewModifier {
  let enabled: Bool, action: (Int) -> Void
  @AppStorage(InterfaceInteraction.horizontal) private var threshold = 24.0
  @State private var yielded = false
  func body(content: Content) -> some View {
    content.simultaneousGesture(
      DragGesture(minimumDistance: max(1, min(12, threshold))).notingSwipeTapGuard().onChanged { _ in
        if EdgeBackTouch.active { yielded = true }
      }.onEnded { v in
        defer { yielded = false }
        guard enabled, !yielded,
          InterfaceInteraction.horizontalDrag(
            x: v.translation.width, y: v.translation.height, threshold: threshold)
        else { return }
        action(v.translation.width < 0 ? 1 : -1)
      })
  }
}
extension View {
  func piliSectionSwipe(enabled: Bool = true, action: @escaping (Int) -> Void) -> some View {
    modifier(SectionSwipe(enabled: enabled, action: action))
  }
}
