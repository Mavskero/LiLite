import Foundation

enum InterfaceInteraction {
  static let preinitialize = "play.preinitialize", pauseWhenBackground = "play.pauseWhenBackground"
  static let horizontal = "gesture.horizontalThreshold", displacement = "list.refreshDisplacement",
    scale = "layout.interfaceScale"
  /// How far the finger pulls before letting go refreshes. 70 is where the old fixed rule
  /// (indicator height + 49) armed at the default height.
  static let trigger = "list.refreshTrigger", triggers: ClosedRange<Double> = 40...240, defaultTrigger = 70.0
  static let refreshHaptics = "list.refreshHaptics", backHaptics = "gesture.backHaptics"
  static func bounded(_ v: Double, within range: ClosedRange<Double>, fallback: Double) -> Double {
    v.isFinite ? min(range.upperBound, max(range.lowerBound, v)) : fallback
  }
  static func horizontalDrag(x: Double, y: Double, threshold: Double) -> Bool {
    abs(x) > bounded(threshold, within: 0...200, fallback: 24) && abs(x) > 3 * abs(y)
  }
  static func distance(_ value: Double) -> Double { bounded(value, within: 10...100, fallback: 20) }
  static func refreshThreshold(_ value: Double) -> Double {
    bounded(value, within: triggers, fallback: defaultTrigger)
  }
  static func interfaceScale(_ value: Double) -> Double {
    bounded(value, within: 0.5...2, fallback: 1)
  }
}

enum BackSwipe {
  static let key = "gesture.backEdgeWidth"
  static let defaultWidth = 28.0
  static let widths: ClosedRange<Double> = 8...96

  /// A swipe goes inward from either edge. Reserve at most a quarter of a narrow pane per side.
  static func direction(from x: Double, width: Double, setting: Double) -> Double? {
    guard width.isFinite, width > 0, (0...width).contains(x) else { return nil }
    let edge = min(width / 4, InterfaceInteraction.bounded(setting, within: widths, fallback: defaultWidth))
    if x <= edge { return 1 }
    if x >= width - edge { return -1 }
    return nil
  }

  static func isInward(x: Double, y: Double, direction: Double) -> Bool {
    x * direction > 1.75 * abs(y)
  }

  /// Far enough that letting go goes back, whatever the speed: where the feedback pulse lands.
  static func armed(distance: Double, width: Double) -> Bool { distance >= min(100, width / 4) }

  static func completes(distance: Double, speed: Double, width: Double) -> Bool {
    (distance >= min(100, width / 4) && speed > -200) || (distance >= 24 && speed > 500)
  }
}

struct PlaybackEntryID: Equatable {
  let source: String, cid: Int64, owner: String?
}
enum PlaybackEntryMode { case cover, preparePaused, play }
enum PlaybackEntryPolicy {
  static func mode(preinitialize: Bool, autoplay: Bool, manual: Bool, continuation: Bool)
    -> PlaybackEntryMode
  {
    if autoplay || manual || continuation { return .play }
    return preinitialize ? .preparePaused : .cover
  }
}

struct SceneResumeMemory<Item: Equatable> {
  private(set) var item: Item?, rate: Float = 0, background = false
  mutating func capture(item: Item?, rate: Float, wanted: Bool) {
    self = Self()
    guard wanted, let item, rate.isFinite, rate > 0 else { return }
    self.item = item
    self.rate = rate
  }
  mutating func enter(current: Item?, eligible: Bool) -> Bool {
    guard let item, current == item, eligible else {
      self = Self()
      return false
    }
    background = true
    return true
  }
  func restore(current: Item?, eligible: Bool, paused: Bool) -> Float? {
    guard background, eligible, paused, let item, current == item else { return nil }
    return rate
  }
}
