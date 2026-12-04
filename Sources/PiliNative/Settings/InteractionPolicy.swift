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
  /// The single width every edge used before widths were per edge and screen. It stays the
  /// base the per-edge defaults start from, and the field older backups restore.
  static let key = "gesture.backEdgeWidth"
  static let defaultWidth = 28.0
  static let widths: ClosedRange<Double> = 8...96

  static func widthKey(_ screen: EdgeBackScreen, _ side: EdgeBackSide) -> String {
    "gesture.backEdgeWidth.\(screen.rawValue).\(side.rawValue)"
  }
  static let widthKeys: [String] = EdgeBackScreen.allCases.flatMap { screen in
    EdgeBackSide.allCases.map { widthKey(screen, $0) }
  }
  static func clamped(_ value: Double) -> Double {
    InterfaceInteraction.bounded(value, within: widths, fallback: defaultWidth)
  }
  static func defaultWidth(_ screen: EdgeBackScreen, _ side: EdgeBackSide, _ d: UserDefaults = .standard) -> Double {
    let base = (d.object(forKey: key) as? NSNumber)?.doubleValue ?? defaultWidth
    return EdgeBackWidths.defaultWidth(screen, side, base: clamped(base), clamp: clamped)
  }
  static func width(_ screen: EdgeBackScreen, _ side: EdgeBackSide, _ d: UserDefaults = .standard) -> Double {
    guard let stored = (d.object(forKey: widthKey(screen, side)) as? NSNumber)?.doubleValue else {
      return defaultWidth(screen, side, d)
    }
    return clamped(stored)
  }
  static func resetWidths(_ d: UserDefaults = .standard) {
    widthKeys.forEach(d.removeObject(forKey:))
  }

  /// A swipe goes inward from either edge, each with its own strip. Reserve at most a quarter of
  /// a narrow pane per side.
  static func direction(from x: Double, width: Double, left: Double, right: Double) -> Double? {
    guard width.isFinite, width > 0, (0...width).contains(x) else { return nil }
    if x <= min(width / 4, clamped(left)) { return 1 }
    if x >= width - min(width / 4, clamped(right)) { return -1 }
    return nil
  }
  static func direction(from x: Double, width: Double, setting: Double) -> Double? {
    direction(from: x, width: width, left: setting, right: setting)
  }

  static func isInward(x: Double, y: Double, direction: Double) -> Bool {
    x * direction > 1.75 * abs(y)
  }

  /// How far the finger travels inward before letting go goes back. 75 is 0.75 of the old fixed
  /// 100; a narrow pane needs proportionally less (a quarter of its width at 100).
  static let triggerKey = "gesture.backTrigger", triggers: ClosedRange<Double> = 30...200, defaultTrigger = 75.0
  static var trigger: Double {
    InterfaceInteraction.bounded((UserDefaults.standard.object(forKey: triggerKey) as? NSNumber)?.doubleValue
      ?? defaultTrigger, within: triggers, fallback: defaultTrigger)
  }
  static func threshold(width: Double, trigger: Double = defaultTrigger) -> Double {
    min(trigger, width * trigger / 400)
  }

  /// Far enough that letting go goes back, whatever the speed: where the feedback pulse lands.
  static func armed(distance: Double, width: Double, trigger: Double = defaultTrigger) -> Bool {
    distance >= threshold(width: width, trigger: trigger)
  }

  static func completes(distance: Double, speed: Double, width: Double, trigger: Double = defaultTrigger) -> Bool {
    (distance >= threshold(width: width, trigger: trigger) && speed > -200)
      || (distance >= min(24, trigger) && speed > 500)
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
