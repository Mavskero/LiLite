import AVKit
import SwiftUI

struct AutoTheater: ViewModifier {
  @ObservedObject var model: PlayerModel
  let cid: Int64?
  @Binding var presented: Bool
  var inheritPresentation = false
  @State private var inherited = false
  @State private var entered: Int64?
  @AppStorage("theater.autoEnter") private var enter = false
  @AppStorage("theater.autoExit") private var exit = true
  private struct Trigger: Equatable { let cid:Int64?,ready:Bool,playing:Bool,hasPlayed:Bool }
  func body(content: Content) -> some View {
    content.onChange(of: Trigger(cid:cid,ready:model.ready,playing:model.playing,hasPlayed:model.hasPlayed), initial:true) { previous,next in
      if previous.cid != next.cid { entered = nil }
      if model.ready, let cid, entered != cid,
        (enter && (model.playing || model.hasPlayed)) || (inheritPresentation && !inherited)
      {
        inherited = true
        entered = cid
        presented = true
      }
    }.onChange(of: model.finishedAt) { _, _ in if exit && presented { presented = false } }
  }
}
/// While the video is still loading the player's gestures are not there yet: the middle swipe
/// into fullscreen already works (上下滑动切换全屏), so a page opened to watch fullscreen goes
/// there at once instead of waiting for the first frame.
struct LoadingFullscreenSwipe: View {
  let enter: () -> Void
  var body: some View {
    Color.clear.contentShape(Rectangle())
      .modifier(FullscreenSwipe(fullscreen: false, enabled: true, action: enter))
      .accessibilityHidden(true)
  }
}
struct FullscreenSwipe: ViewModifier {
  let fullscreen: Bool, enabled: Bool, action: () -> Void
  @AppStorage("theater.swipe") private var swipe = true
  @AppStorage("theater.reverseSwipe") private var reverse = false
  func body(content: Content) -> some View {
    GeometryReader { g in
      content.simultaneousGesture(
        DragGesture(minimumDistance: 18).notingSwipeTapGuard().onEnded { v in
          if enabled && swipe
            && FullscreenMode.swipe(
              fullscreen: fullscreen, reverse: reverse, x: v.startLocation.x, width: g.size.width,
              dx: v.translation.width, dy: v.translation.height)
          {
            TouchFeedback.light()
            action()
          }
        })
    }
  }
}
/// `PILI_ORIENT_TRACE=1` in the launch environment: prints how the scene, the device and the
/// 自动旋转 lock move (read with `devicectl device process launch --console`).
enum OrientationTrace {
  static let on = ProcessInfo.processInfo.environment["PILI_ORIENT_TRACE"] != nil
  static func log(_ message: @autoclosure () -> String) {
    guard on else { return }
    print(String(format: "[orient %.3f] ", ProcessInfo.processInfo.systemUptime) + message())
  }
  static func name(_ o: UIInterfaceOrientation) -> String {
    switch o { case .portrait: "P"; case .portraitUpsideDown: "PU"; case .landscapeLeft: "LL"; case .landscapeRight: "LR"; default: "?" }
  }
  static func name(_ s: UIScene.ActivationState) -> String {
    switch s { case .foregroundActive: "active"; case .foregroundInactive: "inactive"; case .background: "bg"; default: "unattached" }
  }
}

@MainActor enum TheaterOrientation {
  struct Entry { let token: UUID, mask: UIInterfaceOrientationMask }
  static let ownerChanged = Notification.Name("PiliTheaterOrientationOwnerChanged")
  /// Posts `ownerChanged`, so a portrait lock that stepped aside for fullscreen takes the scene
  /// back as soon as fullscreen lets go of it.
  static var byScene: [ObjectIdentifier: Entry] = [:] {
    didSet { NotificationCenter.default.post(name: ownerChanged, object: nil) }
  }
  /// Fullscreen direction when the user has not chosen one: like the original, large screens
  /// (iPad, unfolded iPhone Duo) keep the current direction and smaller ones follow the video.
  static var defaultMode: Int {
    (WindowCanvas.shared.large ? FullscreenMode.keep : FullscreenMode.video).rawValue
  }
  static func allowed(_ window: UIWindow?) -> UIInterfaceOrientationMask {
    if let scene = window?.windowScene, let mask = byScene[ObjectIdentifier(scene)]?.mask {
      return restrict(mask, window: window)
    }
    return restrict(idiomDefault(window), window: window)
  }
  private static func idiomDefault(_ window: UIWindow?) -> UIInterfaceOrientationMask {
    (window?.traitCollection.userInterfaceIdiom ?? UIDevice.current.userInterfaceIdiom) == .pad ? .all : .allButUpsideDown
  }
  /// 界面与手势 → 自动旋转: the directions the person keeps for the screen this window is on
  /// (the outer / phone screen or the inner / iPad one), nil when every direction is allowed.
  static func userLimit(_ window: UIWindow?) -> UIInterfaceOrientationMask? {
    guard let window else { return nil }
    let screen = window.windowScene?.screen ?? window.screen
    return RotationLimit.current(large: WindowCanvas.isLarge(screen.bounds.size)).mask
  }
  /// `mask` narrowed to the person's directions. A request with none of them (fullscreen asking
  /// for portrait while only landscape is kept) gets the person's directions instead.
  static func restrict(_ mask: UIInterfaceOrientationMask, window: UIWindow?) -> UIInterfaceOrientationMask {
    guard let limit = userLimit(window) else { return mask }
    let narrowed = mask.intersection(limit)
    if !narrowed.isEmpty { return narrowed }
    let fallback = limit.intersection(idiomDefault(window))
    return fallback.isEmpty ? mask : fallback
  }
  static func keyWindow(_ scene: UIWindowScene?) -> UIWindow? {
    scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
  }
  static var activeWindow: UIWindow? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    return keyWindow(scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)
  }
  /// After the setting changes or the app moves between the outer and inner screens: asks UIKit
  /// for the directions again, turning the scene if it now faces a direction no longer allowed.
  static func refreshAll() {
    for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) { refresh(scene) }
  }
  static func refresh(_ scene: UIWindowScene) {
    guard let window = keyWindow(scene) else { return }
    trackScreen(scene)
    var top = window.rootViewController
    while let next = top?.presentedViewController { top = next }
    top?.setNeedsUpdateOfSupportedInterfaceOrientations()
    let mask = allowed(window)
    let current = UIInterfaceOrientationMask(rawValue: 1 << scene.interfaceOrientation.rawValue)
    if mask.intersection(current).isEmpty {
      // Turned by request, not with the device: says nothing of how the two line up.
      let id = ObjectIdentifier(scene)
      let ticket = UUID()
      forcing[id] = ticket
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        if forcing[id] == ticket { forcing[id] = nil }
      }
      OrientationTrace.log("request \(mask.rawValue) from \(OrientationTrace.name(scene.interfaceOrientation))")
      scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
        OrientationTrace.log("request refused: \(error)")
        DispatchQueue.main.async { updateLock(scene) }
      }
    }
    updateLock(scene)
  }
  /// The unfolded iPhone Duo's inner screen (like an iPad) runs the app in a resizable scene, and
  /// such scenes ignore the supported directions: only `prefersInterfaceOrientationLocked`
  /// (iOS 26) holds the scene still. It is asked of the window's view controllers, which SwiftUI
  /// owns, so their classes get the getter patched once, answering for the person's choice.
  static func updateLock(_ scene: UIWindowScene) {
    guard #available(iOS 26.0, *) else { return }
    trackScreen(scene)
    watchDevice()
    for window in scene.windows { refreshLock(window.rootViewController) }
  }
  /// Every controller in the window, children (pushed pages, hosted players) as well as covers.
  @available(iOS 26.0, *)
  private static func refreshLock(_ controller: UIViewController?) {
    guard let controller else { return }
    OrientationLockHook.patch(controller)
    controller.setNeedsUpdateOfPrefersInterfaceOrientationLocked()
    for child in controller.children { refreshLock(child) }
    refreshLock(controller.presentedViewController)
  }
  /// Whether to lock the scene where it faces now: only when a limit is kept for this screen and
  /// the scene already faces one of the kept directions (a lock keeps the current direction).
  /// nil leaves the view controller's own answer.
  static func lockWish(_ window: UIWindow?) -> Bool? {
    guard let window, let scene = window.windowScene, let limit = userLimit(window) else { return nil }
    let id = ObjectIdentifier(scene)
    if turning[id] != nil { return false }
    // Between states (launch, back from the background) the scene faces no direction yet: keep
    // the last answer rather than let it go, or it follows the device to a direction left out.
    guard scene.interfaceOrientation != .unknown else { return wishes[id] ?? false }
    // In the background or the app switcher the system may lay the scene out upright for its
    // snapshot; that is not where the person holds it, so keep holding where it was.
    if scene.activationState != .foregroundActive, let last = wishes[id] { return last }
    let current = UIInterfaceOrientationMask(rawValue: 1 << scene.interfaceOrientation.rawValue)
    let wish = !limit.intersection(current).isEmpty
    wishes[id] = wish
    OrientationTrace.log("wish \(wish) facing \(OrientationTrace.name(scene.interfaceOrientation)) \(OrientationTrace.name(scene.activationState))")
    return wish
  }
  private static var wishes: [ObjectIdentifier: Bool] = [:]
  /// Scenes just back in the foreground, for a moment.
  private static var returning: [ObjectIdentifier: UUID] = [:]
  /// Back from the background: hold where the scene was, and if the system brought it back facing
  /// a direction left out (laid out upright for the app switcher), ask to turn it round.
  static func returned(_ scene: UIWindowScene) {
    let id = ObjectIdentifier(scene)
    let ticket = UUID()
    returning[id] = ticket
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak scene] in
      guard returning[id] == ticket else { return }
      returning[id] = nil
      if let scene { alignAfterUnfold(scene) }
    }
    refresh(scene)
  }
  /// Scenes `refreshAll` asked to turn: that turn is not the device's.
  private static var forcing: [ObjectIdentifier: UUID] = [:]
  /// The window a view controller answers for. A cover or sheet being presented or dismissed is
  /// asked while its view is out of the window; without one it answered "unlocked", and the inner
  /// screen's scene followed the device upright as fullscreen closed.
  static func window(for controller: UIViewController) -> UIWindow? {
    var current: UIViewController? = controller
    while let vc = current {
      if let window = vc.viewIfLoaded?.window { return window }
      current = vc.presentingViewController ?? vc.parent
    }
    return activeWindow
  }

  /// A lock holds the one direction the scene faces, so landscape left could not turn to landscape
  /// right. When the device itself turns toward another kept direction, the scene is let go until
  /// it has followed (`sceneTurned`), then locked again; toward a direction left out it stays put.
  private struct Turn {
    let ticket = UUID()
    let target: UIInterfaceOrientationMask
    let device: Int
  }
  private static var turning: [ObjectIdentifier: Turn] = [:]
  /// Quarter turns between how the device is held and how a scene on that screen then faces, by
  /// screen (outer / inner). The unfolded Duo's inner screen sits a quarter turn off the body the
  /// device reports its direction for; learned each time a scene follows the device.
  private static var alignments: [Bool: RotationAlignment] = [:]
  private static var screens: [ObjectIdentifier: Bool] = [:]
  private static var awaitingAlignment = Set<ObjectIdentifier>()
  private static var watching = false
  /// The device direction last reported, and per scene which way the device went for the turn it
  /// is let go for: 1 clockwise, -1 the other way.
  private static var lastDevice: Int?
  private static var spins: [ObjectIdentifier: Double] = [:]
  private static func watchDevice() {
    guard !watching else { return }
    watching = true
    UIDevice.current.beginGeneratingDeviceOrientationNotifications()
    NotificationCenter.default.addObserver(
      forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main
    ) { _ in MainActor.assumeIsolated { deviceTurned() } }
    // Where the device is held now, if already known: later reports are then turns, not the start.
    // A scene opens facing where the device is held, so this is also the one chance to learn how
    // the two line up when a lock holds from launch on; the first report usually lands before
    // this and sets lastDevice, which must not skip the learning.
    DispatchQueue.main.async {
      guard let device = turns(UIDevice.current.orientation) else { return }
      if lastDevice == nil { lastDevice = device }
      for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
      where alignments[screenKey(scene)]?.offset == nil && byScene[ObjectIdentifier(scene)] == nil
        && forcing[ObjectIdentifier(scene)] == nil { learn(scene) }
    }
  }
  /// Clockwise quarter turns from portrait.
  private static func turns(_ device: UIDeviceOrientation) -> Int? {
    switch device {
    case .portrait: 0
    case .landscapeRight: 1
    case .portraitUpsideDown: 2
    case .landscapeLeft: 3
    default: nil
    }
  }
  private static let interfaceTurns: [UIInterfaceOrientation] = [.portrait, .landscapeLeft, .portraitUpsideDown, .landscapeRight]
  private static func turns(_ interface: UIInterfaceOrientation) -> Int? { interfaceTurns.firstIndex(of: interface) }
  private static func screenKey(_ scene: UIWindowScene) -> Bool { WindowCanvas.isLarge(scene.screen.bounds.size) }
  private static func alignment(_ scene: UIWindowScene) -> RotationAlignment {
    let large = screenKey(scene)
    return alignments[large] ?? RotationAlignment(innerPhone: large && UIDevice.current.userInterfaceIdiom == .phone)
  }
  private static func learn(_ scene: UIWindowScene) {
    guard let device = turns(UIDevice.current.orientation), let facing = turns(scene.interfaceOrientation) else { return }
    var mapping = alignment(scene)
    mapping.observe(device: device, facing: facing)
    alignments[screenKey(scene)] = mapping
  }
  /// The presenting page can stop receiving layout updates under the fullscreen cover.
  /// Watch the actual scene and discard the previous display's in-flight turn, not the player.
  @discardableResult private static func trackScreen(_ scene: UIWindowScene) -> Bool {
    let id = ObjectIdentifier(scene), large = screenKey(scene)
    guard screens[id] != large else { return false }
    let old = screens.updateValue(large, forKey: id)
    guard old != nil else { return false }
    cancelTurn(scene)
    wishes[id] = nil
    forcing[id] = nil
    if alignment(scene).innerPhone { awaitingAlignment.insert(id) }
    else { awaitingAlignment.remove(id) }
    OrientationTrace.log("screen changed large \(large) fullscreen \(byScene[id] != nil)")
    DispatchQueue.main.async { [weak scene] in
      guard let scene, screens[id] == large, scene.activationState == .foregroundActive else { return }
      refresh(scene)
      alignAfterUnfold(scene)
    }
    return true
  }
  private static func alignAfterUnfold(_ scene: UIWindowScene) {
    let id = ObjectIdentifier(scene)
    guard scene.activationState == .foregroundActive, returning[id] == nil,
      awaitingAlignment.remove(id) != nil, let device = turns(UIDevice.current.orientation) else { return }
    follow(scene, device: device, step: nil)
  }
  private static func cancelTurn(_ scene: UIWindowScene) {
    let id = ObjectIdentifier(scene)
    turning[id] = nil
    if spins.removeValue(forKey: id) != nil { reveal(scene, from: nil) }
  }
  static func disconnected(_ scene: UIWindowScene) {
    let id = ObjectIdentifier(scene)
    cancelTurn(scene)
    screens[id] = nil
    wishes[id] = nil
    forcing[id] = nil
    returning[id] = nil
    awaitingAlignment.remove(id)
  }
  private static func deviceTurned() {
    OrientationTrace.log("device \(UIDevice.current.orientation.rawValue)")
    guard #available(iOS 26.0, *), let device = turns(UIDevice.current.orientation) else { return }
    let step = lastDevice.map { (device - $0 + 4) % 4 }
    lastDevice = device
    for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
      // Away (background, app switcher, Control Center) or just back: the report says where the
      // device went meanwhile, not that the person turned it toward another kept direction.
      let id = ObjectIdentifier(scene)
      guard !trackScreen(scene), scene.activationState == .foregroundActive, returning[id] == nil else { continue }
      follow(scene, device: device, step: step)
    }
  }
  private static func follow(_ scene: UIWindowScene, device: Int, step: Int?) {
    let id = ObjectIdentifier(scene), window = keyWindow(scene), mapping = alignment(scene)
    if mapping.offset == nil, turning[id] == nil, byScene[id] == nil, forcing[id] == nil, lockWish(window) != true {
      learn(scene)
      return
    }
    guard let limit = userLimit(window), let facing = turns(scene.interfaceOrientation) else { return }
    let target: UIInterfaceOrientationMask
    let action = mapping.action(device: device, facing: facing, landscapeOnly: limit.contains(.landscapeLeft))
    switch action {
    case .hold:
      if turning[id] != nil { cancelTurn(scene); updateLock(scene) }
      return
    case .followDevice:
      // No side has been observed yet. UIKit may already be on the right one.
      // Don't dim the window or request a particular side until we know.
      target = limit.subtracting(.init(rawValue: 1 << scene.interfaceOrientation.rawValue))
    case .turn(let to):
      target = .init(rawValue: 1 << interfaceTurns[to].rawValue)
    }
    guard turning[id]?.device != device, !target.isEmpty else { return }
    cancelTurn(scene)
    let turn = Turn(target: target, device: device)
    turning[id] = turn
    OrientationTrace.log("let go \(action) target \(target.rawValue) device \(device)")
    if case .turn(let to) = action, screenKey(scene), (facing - to + 4) % 4 == 2 {
      spins[id] = step == 3 ? -1 : 1
      dip(scene)
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak scene] in
        guard turning[id]?.ticket == turn.ticket, spins.removeValue(forKey: id) != nil, let scene else { return }
        reveal(scene, from: nil)
      }
    }
    updateLock(scene)
    // UIKit can decline the turn, or already be on the right side during calibration.
    DispatchQueue.main.asyncAfter(deadline: .now() + (action == .followDevice ? 0.6 : 1.5)) { [weak scene] in
      guard turning[id]?.ticket == turn.ticket, let scene else { return }
      cancelTurn(scene)
      updateLock(scene)
    }
  }
  /// The scene changed direction or size: locks again once it faces where the device turned.
  static func sceneTurned(_ scene: UIWindowScene, from previous: UIInterfaceOrientation) {
    let id = ObjectIdentifier(scene)
    if trackScreen(scene) { return }
    OrientationTrace.log("scene \(OrientationTrace.name(previous)) -> \(OrientationTrace.name(scene.interfaceOrientation)) \(OrientationTrace.name(scene.activationState)) device \(UIDevice.current.orientation.rawValue)")
    // Turned with the device (not to a direction fullscreen asked for): how the two line up.
    let current = UIInterfaceOrientationMask(rawValue: 1 << scene.interfaceOrientation.rawValue)
    let arrived = turning[id].map { !$0.target.intersection(current).isEmpty } ?? false
    let followed = arrived && turning[id]?.device == turns(UIDevice.current.orientation)
    let free = byScene[id] == nil && turning[id] == nil && returning[id] == nil
    if scene.interfaceOrientation != previous, free || followed, forcing[id] == nil,
      scene.activationState == .foregroundActive { learn(scene) }
    if arrived {
      turning[id] = nil
      // `willTransition` did not come: late, but still better than the jump.
      if let spin = spins.removeValue(forKey: id) { reveal(scene, from: .pi * spin) }
    }
    updateLock(scene)
  }
  /// Let go of the lock, the scene jumps to the new direction with no turn of the system's, and
  /// the jump shows a few frames before the app hears of it. Between the two directions of one
  /// kind (landscape left and right, portrait and upside down) nothing changes size, so the
  /// windows dim first (`dip`), the jump lands while they are dark, and they come back turned to
  /// where they were and brought round (`reveal`), as the system turns them.
  /// Called from the root view controller's `viewWillTransition`, the first the app hears.
  static func willTransition(_ window: UIWindow) {
    guard let scene = window.windowScene, let spin = spins.removeValue(forKey: ObjectIdentifier(scene)) else { return }
    reveal(scene, from: .pi * spin)
  }
  private static func dip(_ scene: UIWindowScene) {
    for window in scene.windows where !window.isHidden {
      let dim = CABasicAnimation(keyPath: "opacity")
      dim.fromValue = window.layer.presentation()?.opacity ?? 1
      dim.toValue = 0
      dim.duration = 0.08
      dim.fillMode = .forwards
      dim.isRemovedOnCompletion = false
      window.layer.add(dim, forKey: "pili.dip")
    }
  }
  /// `angle` nil only brings the windows back (no jump came).
  private static func reveal(_ scene: UIWindowScene, from angle: Double?) {
    let motion = !UIAccessibility.isReduceMotionEnabled
    for window in scene.windows {
      let dimmed = window.layer.animation(forKey: "pili.dip") != nil
      let shown = window.layer.presentation()?.opacity ?? 1
      window.layer.removeAnimation(forKey: "pili.dip")
      guard !window.isHidden else { continue }
      if dimmed {
        let light = CABasicAnimation(keyPath: "opacity")
        light.fromValue = shown
        light.toValue = 1
        light.duration = 0.25
        light.timingFunction = CAMediaTimingFunction(name: .easeOut)
        window.layer.add(light, forKey: "pili.light")
      }
      if motion, let angle {
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = angle
        turn.toValue = 0
        turn.duration = 0.5
        turn.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0, 0.2, 1)
        window.layer.add(turn, forKey: "pili.halfTurn")
      }
    }
  }
}

/// Replaces `prefersInterfaceOrientationLocked` on SwiftUI's view controller classes (see
/// `TheaterOrientation.updateLock`).
@MainActor enum OrientationLockHook {
  private static var patched = Set<ObjectIdentifier>()
  static func patch(_ controller: UIViewController) {
    // The base class too, for covers and sheets presented later with classes not seen yet.
    patch(class: UIViewController.self)
    patch(class: type(of: controller))
    patchTransition(class: type(of: controller))
    patchPresent()
    patchAddChild()
  }
  /// A pushed page or hosted player is a child controller of a class not seen yet, asked during
  /// the push while its view is still out of the window: patch it as it joins.
  private static var addChildPatched = false
  private static func patchAddChild() {
    guard !addChildPatched else { return }
    addChildPatched = true
    let selector = #selector(UIViewController.addChild(_:))
    guard let method = class_getInstanceMethod(UIViewController.self, selector) else { return }
    typealias Original = @convention(c) (AnyObject, Selector, UIViewController) -> Void
    let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
    let replacement: @convention(block) (UIViewController, UIViewController) -> Void = { vc, child in
      MainActor.assumeIsolated { patch(class: type(of: child)) }
      original(vc, selector, child)
    }
    class_replaceMethod(
      UIViewController.self, selector, imp_implementationWithBlock(replacement), method_getTypeEncoding(method))
  }
  /// A presented controller's class may answer for itself; patch it before UIKit first asks it,
  /// which is during the presentation, before any `updateLock` could reach it.
  private static var presentPatched = false
  private static func patchPresent() {
    guard !presentPatched else { return }
    presentPatched = true
    let selector = #selector(UIViewController.present(_:animated:completion:))
    guard let method = class_getInstanceMethod(UIViewController.self, selector) else { return }
    typealias Original = @convention(c) (AnyObject, Selector, UIViewController, Bool, (@convention(block) () -> Void)?) -> Void
    let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
    let replacement: @convention(block) (UIViewController, UIViewController, Bool, (@convention(block) () -> Void)?) -> Void = {
      vc, presented, animated, completion in
      MainActor.assumeIsolated { patch(class: type(of: presented)) }
      original(vc, selector, presented, animated, completion)
    }
    class_replaceMethod(
      UIViewController.self, selector, imp_implementationWithBlock(replacement), method_getTypeEncoding(method))
  }
  private static var transitionPatched = Set<ObjectIdentifier>()
  /// The root view controller hears of the turn first (`TheaterOrientation.willTransition`).
  private static func patchTransition(class cls: AnyClass) {
    guard transitionPatched.insert(ObjectIdentifier(cls)).inserted else { return }
    let selector = #selector(UIViewController.viewWillTransition(to:with:))
    guard let method = class_getInstanceMethod(cls, selector) else { return }
    typealias Original = @convention(c) (AnyObject, Selector, CGSize, AnyObject) -> Void
    let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
    let replacement: @convention(block) (UIViewController, CGSize, AnyObject) -> Void = { vc, size, coordinator in
      MainActor.assumeIsolated {
        if let window = vc.viewIfLoaded?.window, window.rootViewController === vc {
          TheaterOrientation.willTransition(window)
        }
      }
      original(vc, selector, size, coordinator)
    }
    class_replaceMethod(
      cls, selector, imp_implementationWithBlock(replacement), method_getTypeEncoding(method))
  }
  private static func patch(class cls: AnyClass) {
    guard patched.insert(ObjectIdentifier(cls)).inserted else { return }
    let selector = NSSelectorFromString("prefersInterfaceOrientationLocked")
    guard let method = class_getInstanceMethod(cls, selector) else { return }
    typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
    let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
    let replacement: @convention(block) (UIViewController) -> Bool = { vc in
      MainActor.assumeIsolated {
        let answer = TheaterOrientation.lockWish(TheaterOrientation.window(for: vc)) ?? original(vc, selector)
        OrientationTrace.log("asked \(type(of: vc)) window \(vc.viewIfLoaded?.window != nil) -> \(answer)")
        return answer
      }
    }
    class_replaceMethod(
      cls, selector, imp_implementationWithBlock(replacement), method_getTypeEncoding(method))
  }
}

/// 界面与手势 → 自动旋转, one choice for the outer screen (iPhone) and one for the inner screen
/// (unfolded iPhone Duo, iPad). Turning the device toward a direction left out does nothing.
enum RotationLimit: Int, CaseIterable, Identifiable {
  case free, portrait, landscape
  static let compactKey = "rotation.compact", largeKey = "rotation.large"
  var id: Self { self }
  var label: String {
    switch self {
    case .free: "不限制"
    case .portrait: "仅竖屏"
    case .landscape: "仅横屏（左右）"
    }
  }
  var mask: UIInterfaceOrientationMask? {
    switch self {
    case .free: nil
    case .portrait: [.portrait, .portraitUpsideDown]
    case .landscape: .landscape
    }
  }
  static func current(large: Bool, _ d: UserDefaults = .standard) -> Self {
    Self(rawValue: d.integer(forKey: large ? largeKey : compactKey)) ?? .free
  }
}
/// The owner keeps its mask until the cover is gone, including the return rotation.
@MainActor final class PlaybackOrientation {
  private let token = UUID()
  private weak var scene: UIWindowScene?
  private var original: UIInterfaceOrientation = .unknown
  private var last: UIInterfaceOrientationMask?
  private var held: Bool { scene.map { TheaterOrientation.byScene[ObjectIdentifier($0)]?.token == token } ?? false }

  func attach(_ window: UIWindow, original: UIInterfaceOrientation? = nil) {
    guard let next = window.windowScene, scene !== next else { return }
    release(restore: true)
    scene = next
    self.original = original ?? next.interfaceOrientation
  }
  func update(_ mode: FullscreenMode, picture: CGSize, denied: @escaping () -> Void = {}) -> Bool {
    guard let scene else { return false }
    let bounds = scene.screen.bounds
    guard let wanted = mode.wanted(videoWidth: picture.width, videoHeight: picture.height,
      screenWidth: bounds.width, screenHeight: bounds.height) else {
      if last != nil { unlock() }
      return false
    }
    return request(wanted == .landscape ? .landscape : .portrait, denied: denied)
  }
  func restore(denied: @escaping () -> Void = {}) -> Bool {
    guard held, original != .unknown else { return false }
    return request(UIInterfaceOrientationMask(rawValue: 1 << original.rawValue), denied: denied)
  }
  private func request(_ mask: UIInterfaceOrientationMask, denied: @escaping () -> Void) -> Bool {
    guard let scene, last != mask else { return false }
    last = mask
    TheaterOrientation.byScene[ObjectIdentifier(scene)] = .init(token: token, mask: mask)
    invalidate(scene)
    // The person's 自动旋转 choice wins over the direction the video asks for.
    let wanted = TheaterOrientation.restrict(mask, window: TheaterOrientation.keyWindow(scene))
    let current = UIInterfaceOrientationMask(rawValue: 1 << scene.interfaceOrientation.rawValue)
    guard wanted.intersection(current).isEmpty else { return false }
    scene.requestGeometryUpdate(.iOS(interfaceOrientations: wanted)) { [weak self] _ in
      guard let self, self.held, self.last == mask else { return }
      TheaterOrientation.byScene[ObjectIdentifier(scene)] = nil
      self.invalidate(scene)
      denied()
    }
    return true
  }
  private func invalidate(_ scene: UIWindowScene) {
    for window in scene.windows where window.isKeyWindow {
      var top = window.rootViewController
      while let next = top?.presentedViewController { top = next }
      top?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }
    TheaterOrientation.updateLock(scene)
  }
  private func unlock() {
    if let scene, held {
      TheaterOrientation.byScene[ObjectIdentifier(scene)] = nil
      invalidate(scene)
    }
    last = nil
  }
  func release(restore: Bool) {
    if restore { _ = self.restore() }
    unlock()
    scene = nil
  }
}

struct TheaterGeometry: UIViewControllerRepresentable {
  let mode: FullscreenMode, size: CGSize
  func makeUIViewController(context: Context) -> Probe { Probe() }
  func updateUIViewController(_ p: Probe, context: Context) {
    p.mode = mode
    p.size = size
    p.apply()
  }
  static func dismantleUIViewController(_ p: Probe, coordinator: ()) { p.orientation.release(restore: true) }
  final class Probe: UIViewController {
    let orientation = PlaybackOrientation()
    var mode = FullscreenMode.keep, size = CGSize.zero
    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      apply()
    }
    func apply() {
      guard let window = viewIfLoaded?.window else { return }
      orientation.attach(window)
      _ = orientation.update(mode, picture: size)
    }
  }
}

/// iPhone detail pages stay portrait. Turning the phone sideways opens fullscreen and turning it
/// back closes it again, as in the original client. Opening by rotation never animates the
/// cover, so the only motion is the system's own rotation.
struct RotateToFullscreen: ViewModifier {
  @Binding var theater: Bool
  @Binding var byRotation: Bool
  let covering: Bool
  let enabled: Bool
  func body(content: Content) -> some View {
    content
      .background(PortraitLock(active: enabled && !theater, handingOff: enabled && theater && !covering)
        .allowsHitTesting(false))
      .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
        follow(UIDevice.current.orientation)
      }
      .onChange(of: theater) { _, open in if !open { byRotation = false } }
      .onChange(of: enabled) { _, _ in follow(UIDevice.current.orientation) }
      .onAppear {
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        follow(UIDevice.current.orientation)
      }
      .onDisappear { UIDevice.current.endGeneratingDeviceOrientationNotifications() }
  }
  private func follow(_ o: UIDeviceOrientation) {
    guard enabled else { return }
    // A direction left out in 自动旋转 neither opens nor closes fullscreen.
    if let limit = TheaterOrientation.userLimit(TheaterOrientation.activeWindow) {
      if o.isLandscape, !limit.contains(.landscapeLeft) { return }
      if o == .portrait, !limit.contains(.portrait) { return }
    }
    if o.isLandscape, !theater {
      byRotation = true
      theater = true
    } else if o == .portrait, theater, byRotation {
      byRotation = false
      theater = false
    }
  }
}

/// Holds the scene in portrait while active (shares `TheaterOrientation` with fullscreen, which
/// takes over while it is shown).
struct PortraitLock: UIViewControllerRepresentable {
  let active: Bool, handingOff: Bool
  func makeUIViewController(context: Context) -> Probe { Probe() }
  func updateUIViewController(_ p: Probe, context: Context) {
    p.active = active
    p.handingOff = handingOff
    p.apply()
  }
  static func dismantleUIViewController(_ p: Probe, coordinator: ()) { p.release() }
  final class Probe: UIViewController {
    let token = UUID()
    var active = false, handingOff = false
    private weak var scene: UIWindowScene?
    private var visible = false
    override func loadView() {
      view = UIView()
      view.isUserInteractionEnabled = false
      // The fullscreen cover has a clear background, so the page under it never disappears and
      // this probe gets no viewDidAppear when it closes. Without this the page stayed unlocked
      // after the first fullscreen, so a later turn could rotate the whole page (and every
      // column under it) with the device instead of only opening fullscreen.
      NotificationCenter.default.addObserver(
        self, selector: #selector(ownerChanged), name: TheaterOrientation.ownerChanged, object: nil)
    }
    @objc private func ownerChanged() {
      DispatchQueue.main.async { [weak self] in self?.apply() }
    }
    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      visible = true
      apply()
    }
    override func viewDidDisappear(_ animated: Bool) {
      visible = false
      if !handingOff { release() }
      super.viewDidDisappear(animated)
    }
    func apply() {
      // Keep the existing portrait mask until the presented player has mounted and
      // requested its own geometry, even if UIKit hides this probe in between.
      if handingOff { return }
      guard visible, active, let w = viewIfLoaded?.window, let s = w.windowScene,
        w.traitCollection.userInterfaceIdiom == .phone, !WindowCanvas.isLarge(w.bounds.size)
      else {
        release()
        return
      }
      // The fullscreen owner drives the return rotation and keeps the mask until dismissal.
      if TheaterOrientation.byScene[ObjectIdentifier(s)] != nil { return }
      scene = s
      TheaterOrientation.byScene[ObjectIdentifier(s)] = .init(token: token, mask: .portrait)
      top(w.rootViewController)?.setNeedsUpdateOfSupportedInterfaceOrientations()
      let wanted = TheaterOrientation.restrict(.portrait, window: w)
      let current = UIInterfaceOrientationMask(rawValue: 1 << s.interfaceOrientation.rawValue)
      if wanted.intersection(current).isEmpty {
        s.requestGeometryUpdate(.iOS(interfaceOrientations: wanted)) { _ in }
      }
    }
    func release() {
      guard let s = scene else { return }
      scene = nil
      guard TheaterOrientation.byScene[ObjectIdentifier(s)]?.token == token else { return }
      TheaterOrientation.byScene[ObjectIdentifier(s)] = nil
      for w in s.windows where w.isKeyWindow {
        top(w.rootViewController)?.setNeedsUpdateOfSupportedInterfaceOrientations()
      }
    }
    private func top(_ c: UIViewController?) -> UIViewController? {
      if let p = c?.presentedViewController { return top(p) }
      return c
    }
  }
}
