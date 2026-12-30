import Foundation

/// Clockwise quarter turns from portrait. A Duo's inner display is mounted a quarter
/// turn from the body. This tells us the axis even before UIKit has shown us which
/// landscape is which. A player-forced orientation is not a calibration sample.
struct RotationAlignment {
  enum Action: Equatable {
    case hold
    case followDevice
    case turn(to: Int)
  }

  let innerPhone: Bool
  private(set) var offset: Int?

  mutating func observe(device: Int, facing: Int) {
    let delta = (facing - device + 4) % 4
    guard !innerPhone || delta % 2 == 1 else { return }
    offset = delta
  }

  func action(device: Int, facing: Int, landscapeOnly: Bool) -> Action {
    if let offset {
      let next = (device + offset) % 4
      guard next != facing, (next % 2 == 1) == landscapeOnly else { return .hold }
      return .turn(to: next)
    }
    // The first unfold can happen under a fullscreen lock. Let UIKit choose the
    // side on the permitted axis without guessing a sign or forcing a half-turn.
    guard innerPhone, (device % 2 == 0) == landscapeOnly else { return .hold }
    return .followDevice
  }
}

enum FullscreenMode: Int, CaseIterable {
  case video = 0
  case keep, portrait, landscape, ratio
  var title: String {
    switch self {
    case .video: "跟随视频方向"
    case .keep: "保持当前方向"
    case .portrait: "竖屏"
    case .landscape: "横屏"
    case .ratio: "按屏幕和视频比例"
    }
  }
  enum Orientation { case portrait, landscape }
  func wanted(videoWidth: Double, videoHeight: Double, screenWidth: Double, screenHeight: Double)
    -> Orientation?
  {
    switch self {
    case .keep: return nil
    case .portrait: return .portrait
    case .landscape: return .landscape
    case .ratio:
      let small = min(screenWidth, screenHeight)
      let large = max(screenWidth, screenHeight)
      if small > 0 && large / small < 1.2 { return .portrait }
      fallthrough
    case .video:
      guard videoWidth > 0, videoHeight > 0 else { return nil }
      return videoWidth >= videoHeight ? .landscape : .portrait
    }
  }
  static func swipe(
    fullscreen: Bool, reverse: Bool, x: Double, width: Double, dx: Double, dy: Double
  ) -> Bool {
    guard width > 0, x >= width / 3, x <= width * 2 / 3, abs(dy) > 2.5, abs(dy) > abs(dx) * 3 else {
      return false
    }
    return ((dy < 0) != reverse) != fullscreen
  }
}

enum PlayerSlide {
  enum Axis { case seek, brightness, volume, fullscreen, diagonalFullscreen }
  /// How far a finger travels from where it went down before its slide's direction is decided,
  /// as in the official client (`singlePan:`, 10 pt), which is also how far a long press allows.
  static let decisionDistance: Double = 10
  static func axis(_ travel: CGSize, from start: CGPoint, size: CGSize, levels: Bool,
    screen: Bool, diagonal: Bool) -> Axis? {
    guard size.width > 0, size.height > 0 else { return nil }
    if diagonal, isFullscreenDiagonal(travel, from: start, size: size) { return .diagonalFullscreen }
    if abs(travel.width) > 1.5 * abs(travel.height) { return .seek }
    guard abs(travel.height) > 3 * abs(travel.width) else { return nil }
    if start.x < size.width / 3 { return levels ? .brightness : nil }
    if start.x >= size.width * 2 / 3 { return levels ? .volume : nil }
    return screen ? .fullscreen : nil
  }

  private static func isFullscreenDiagonal(_ travel: CGSize, from start: CGPoint, size: CGSize) -> Bool {
    let up = -travel.height
    return start.x <= size.width / 3 && start.y >= size.height * 2 / 3
      && travel.width > 0 && up >= travel.width * 0.6 && up <= travel.width * 1.7
  }

  static func completesFullscreenDiagonal(_ travel: CGSize, from start: CGPoint, size: CGSize) -> Bool {
    hypot(travel.width, travel.height) >= 48 && isFullscreenDiagonal(travel, from: start, size: size)
  }

  /// Drag the current playhead by the same fraction of the duration as the finger travels.
  static func scrubTime(from seconds: Double, travel: Double, width: Double, duration: Double) -> Double {
    guard duration.isFinite, duration > 0 else { return 0 }
    let start = seconds.isFinite ? min(duration, max(0, seconds)) : 0
    guard travel.isFinite, width.isFinite, width > 0 else { return start }
    return min(duration, max(0, start + travel / width * duration))
  }
  /// Brightness / volume while sliding, as the official client's tracker: the level moves by the
  /// finger's travel over the picture's height times a factor (brightness 0.5, volume 1.5), and
  /// turning back starts from the level reached, so there is no dead travel after hitting 0 or 1.
  struct LevelTracker {
    let factor: Double
    private var base: Double, anchor = 0.0, last = 0.0, rising: Bool?
    init(start: Double, brightness: Bool) {
      factor = brightness ? 0.5 : 1.5
      base = min(1, max(0, start))
    }
    /// `progress` is the upward travel so far as a fraction of the picture's height.
    mutating func level(_ progress: Double) -> Double {
      let up = progress > last ? true : progress < last ? false : rising
      if let up, up != rising {
        let reached = min(1, max(0, base + (last - anchor) * factor))
        anchor = last
        base = reached
        rising = up
      }
      last = progress
      return min(1, max(0, base + (progress - anchor) * factor))
    }
  }
}
