import UIKit

/// Device-side harness for the 自动旋转 lock, inert unless launched with `PILI_ORIENT_TRACE=1`.
/// The Mac drives it with Darwin notifications (`devicectl device notification post --name`):
///   pili.orient.dump     print every scene's direction, size, activation and lock state
///   pili.orient.request  ask the scene to turn to the kept directions (requestGeometryUpdate)
///   pili.orient.home     leave for the home screen, as the person swiping up
/// Each return to the foreground prints the state a few times while the scene settles.
@MainActor enum OrientationProbe {
  private static var started = false
  static func start() {
    guard OrientationTrace.on, !started else { return }
    started = true
    let center = CFNotificationCenterGetDarwinNotifyCenter()
    for name in ["pili.orient.dump", "pili.orient.request", "pili.orient.home"] {
      CFNotificationCenterAddObserver(center, nil, { _, _, name, _, _ in
        let command = (name?.rawValue as String?) ?? ""
        DispatchQueue.main.async { MainActor.assumeIsolated { OrientationProbe.handle(command) } }
      }, name as CFString, nil, .deliverImmediately)
    }
    OrientationTrace.log("probe ready")
  }
  private static func handle(_ command: String) {
    OrientationTrace.log("command \(command)")
    switch command {
    case "pili.orient.dump": dump("dump")
    case "pili.orient.request": request()
    case "pili.orient.home": UIApplication.shared.perform(NSSelectorFromString("suspend"))
    default: break
    }
  }
  /// After a return: the state as the opening animation runs and once it has settled.
  static func returned() {
    guard OrientationTrace.on else { return }
    for delay in [0.05, 0.3, 0.7, 1.5, 3.0] {
      DispatchQueue.main.asyncAfter(deadline: .now() + delay) { dump("t+\(delay)") }
    }
  }
  static func dump(_ label: String) {
    for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
      let window = TheaterOrientation.keyWindow(scene)
      var locked = "-"
      if #available(iOS 26.0, *) { locked = "\(scene.effectiveGeometry.isInterfaceOrientationLocked)" }
      let size = scene.coordinateSpace.bounds.size
      let screen = scene.screen.bounds.size
      OrientationTrace.log(
        "STATE \(label) facing \(OrientationTrace.name(scene.interfaceOrientation))"
          + " size \(Int(size.width))x\(Int(size.height)) screen \(Int(screen.width))x\(Int(screen.height))"
          + " \(OrientationTrace.name(scene.activationState)) systemLocked \(locked)"
          + " wish \(TheaterOrientation.lockWish(window).map(String.init) ?? "nil")"
          + " limit \(TheaterOrientation.userLimit(window)?.rawValue ?? 0)"
          + " device \(UIDevice.current.orientation.rawValue)")
    }
  }
  private static func request() {
    for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
      let mask = TheaterOrientation.allowed(TheaterOrientation.keyWindow(scene))
      OrientationTrace.log("REQUEST \(mask.rawValue) from \(OrientationTrace.name(scene.interfaceOrientation))")
      scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
        let e = error as NSError
        OrientationTrace.log("REQUEST refused \(e.domain) \(e.code) \(e.localizedDescription)")
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { dump("after-request") }
    }
  }
}
