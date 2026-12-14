import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Resolve horizontal gestures at the UIKit level before SwiftUI drags and scroll views start.
private final class PriorityEdgePan: UIPanGestureRecognizer, UIGestureRecognizerDelegate {
  /// `presentation` closes whatever is presented when nothing above it goes Back; `keyboard` puts
  /// the keyboard away before anything else, as Android's Back does.
  enum Priority: Int { case presentation, navigation, page, fullscreen, keyboard }

  let priority: Priority
  /// Asked with the swipe's inward direction: 1 from the left edge, -1 from the right one.
  private let canStart: (Double) -> Bool
  private let handle: (PriorityEdgePan) -> Void
  private(set) var inward = 1.0
  private(set) var start: CGPoint?
  /// The finger `start` belongs to.
  private weak var startTouch: UITouch?

  init(priority: Priority, canStart: @escaping (Double) -> Bool, handle: @escaping (PriorityEdgePan) -> Void) {
    self.priority = priority
    self.canStart = canStart
    self.handle = handle
    super.init(target: nil, action: nil)
    delegate = self
    maximumNumberOfTouches = 1
    addTarget(self, action: #selector(changed))
  }

  /// Past the point where letting go goes back; the pulse comes once each time it gets there.
  private var armed = false
  @objc private func changed() {
    switch state {
    case .began:
      armed = false
      GestureFeedback.prepare(InterfaceInteraction.backHaptics)
    case .changed:
      if let host = view {
        let now = BackSwipe.armed(distance: translation(in: host).x * inward, width: host.bounds.width,
          trigger: BackSwipe.trigger)
        if now, !armed { GestureFeedback.armed(InterfaceInteraction.backHaptics) }
        armed = now
      }
    default: armed = false
    }
    handle(self)
  }

  /// A finger that went down in the edge strip is still down.
  var tracking: Bool { start != nil && !stale }

  var drivingPop: Bool {
    (state == .began || state == .changed) && tracking && numberOfTouches > 0
      && view?.window?.windowScene?.activationState == .foregroundActive
  }

  /// Back comes first: a control that already took the touch (a SwiftUI drag such as the
  /// progress bar, which begins on touch down) does not keep it from beginning. Those drags see
  /// `EdgeBackTouch` and give the swipe up.
  override func canBePrevented(by preventing: UIGestureRecognizer) -> Bool {
    preventing is PriorityEdgePan ? super.canBePrevented(by: preventing) : false
  }

  override func reset() {
    super.reset()
    start = nil
    startTouch = nil
    EdgeBackTouch.release(self)
  }

  /// A touch sequence UIKit cut short (a rotation, a cover or the window changing mid-swipe) can
  /// end without `reset`. Its `start` then stayed: every later touch counted as the same swipe and
  /// was read from that old edge, so Back worked only toward one side, or not at all, for good.
  private var stale: Bool {
    guard start != nil else { return false }
    guard let finger = startTouch else { return true }
    return finger.phase == .ended || finger.phase == .cancelled
  }

  private func direction(at point: CGPoint, in host: UIView) -> Double? {
    let screen = EdgeBackScreen.of(host as? UIWindow ?? host.window)
    return BackSwipe.direction(from: point.x - host.bounds.minX, width: host.bounds.width,
      left: BackSwipe.width(screen, .left), right: BackSwipe.width(screen, .right))
  }

  func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    guard let host = view else { return false }
    if stale {
      start = nil
      startTouch = nil
      EdgeBackTouch.release(self)
      if state != .possible {
        // Stuck mid-gesture: turning it off and on makes UIKit reset it, for the next touch.
        DispatchQueue.main.async { [weak self] in
          self?.isEnabled = false
          self?.isEnabled = true
        }
        return false
      }
    }
    if start != nil { return true }
    // The edge first: window-wide recognizers see every touch, and `canStart` can look around.
    let position = touch.location(in: host)
    guard let inward = direction(at: position, in: host), canStart(inward) else { return false }
    start = position
    startTouch = touch
    EdgeBackTouch.claim(self)
    return true
  }

  func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
    guard let host = view, let start, let direction = direction(at: start, in: host),
      canStart(direction) else { return false }
    let movement = translation(in: host)
    let directionSample = movement == .zero ? velocity(in: host) : movement
    guard BackSwipe.isInward(x: directionSample.x, y: directionSample.y, direction: direction) else { return false }
    inward = direction
    return true
  }

  func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
    guard let host = view, let otherView = other.view,
      otherView.isDescendant(of: host) || host.isDescendant(of: otherView) else { return false }
    if let other = other as? PriorityEdgePan {
      if priority != other.priority { return priority.rawValue > other.priority.rawValue }
      return host !== otherView && host.isDescendant(of: otherView)
    }
    return true
  }

  var completed: Bool {
    guard let host = view else { return false }
    return BackSwipe.completes(distance: translation(in: host).x * inward,
      speed: velocity(in: host).x * inward, width: host.bounds.width, trigger: BackSwipe.trigger)
  }
}

/// Set while a finger that went down in the Back edge strip, where Back can be taken, is still
/// down. SwiftUI drags (picture paging, swipe-to-close, section swipes, seeking) do not wait on
/// UIKit recognizers reliably, so the horizontal ones check this and leave the swipe to Back, as
/// Android's edge gesture takes it before the app.
@MainActor enum EdgeBackTouch {
  /// Weak and checked live: a recognizer taken off its view mid-touch (a fullscreen page closing)
  /// may never be reset, and a stale entry would hold every horizontal drag back for good.
  private static let owners = NSHashTable<PriorityEdgePan>.weakObjects()
  static var active: Bool {
    owners.allObjects.contains { $0.tracking && $0.view?.window != nil }
  }
  fileprivate static func claim(_ pan: PriorityEdgePan) { owners.add(pan) }
  fileprivate static func release(_ pan: PriorityEdgePan) { owners.remove(pan) }
}

@MainActor final class NavigationEdgeBack: NSObject {
  private static var key: UInt8 = 0
  private weak var nav: UINavigationController?
  private weak var systemPage: UIViewController?
  private var driver: LeadingPopTransition?

  static func install(on nav: UINavigationController) {
    for gesture in [nav.interactivePopGestureRecognizer, nav.piliContentPopGesture].compactMap({ $0 }) {
      gesture.isEnabled = false
      // UIKit can update isEnabled during a transition. Keep its fixed-width touch gestures inactive.
      gesture.allowedTouchTypes = []
    }
    guard objc_getAssociatedObject(nav, &key) == nil else { return }
    let back = NavigationEdgeBack(nav: nav)
    let pan = PriorityEdgePan(priority: .navigation, canStart: { [weak back] _ in back?.pageToPop != nil },
      handle: { [weak back] in back?.drag($0) })
    nav.view.addGestureRecognizer(pan)
    objc_setAssociatedObject(nav, &key, back, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
  }

  private init(nav: UINavigationController) { self.nav = nav }

  static func installed(on nav: UINavigationController) -> Bool { objc_getAssociatedObject(nav, &key) != nil }

  private var pageToPop: UIViewController? {
    // A pop whose transition ended without calling back (cut short by a rotation, a cover or the
    // window resizing) would leave its driver behind and Back off for good: let it go.
    if let driver, driver.ended, nav?.transitionCoordinator == nil { release(driver) }
    guard let nav, nav.viewControllers.count > 1, let top = nav.topViewController,
      nav.visibleViewController === top, !top.navigationItem.hidesBackButton,
      nav.presentedViewController == nil, top.presentedViewController == nil,
      nav.transitionCoordinator == nil, driver == nil else { return nil }
    // A page still growing out of its card can be swiped back at once: its push is already
    // over for UIKit, and the way back takes the page where it stands (`CardZoomTransition`).
    return top
  }

  private func drag(_ pan: PriorityEdgePan) {
    guard let nav, let host = pan.view else { return }
    let translation = pan.translation(in: host), speed = pan.velocity(in: host)
    let progress = min(1, max(0, pan.inward * translation.x / max(1, host.bounds.width)))
    switch pan.state {
    case .began:
      guard let page = pageToPop, let start = pan.start else { return }
      // Let UIKit supply its own zoom animator on pages opened with the system transition.
      if CardZoom.systemZoom(page) || UIAccessibility.isReduceMotionEnabled {
        systemPage = page
        return
      }
      let transition = LeadingPopTransition()
      driver = transition
      transition.begin(in: nav, rtl: pan.inward < 0, touch: start) { [weak self] finished in
        self?.release(finished)
      }
      watch(transition, pan: pan)
    case .changed:
      driver?.update(progress, translation: translation)
    case .ended:
      if let driver {
        let folded = min(1, max(0, pan.inward * translation.x / CardZoom.dragSpan(host.bounds.width)))
        let finish = driver.zooming
          ? pan.inward * speed.x > 300 || (folded >= 0.25 && pan.inward * speed.x > -200)
          : pan.completed
        driver.end(finish: finish, velocity: speed)
      } else if let systemPage, pageToPop === systemPage, pan.completed {
        nav.popViewController(animated: true)
      }
      systemPage = nil
    case .failed, .cancelled:
      driver?.end(finish: false, velocity: .zero)
      systemPage = nil
    default: break
    }
  }

  /// A late completion from a previous swipe must not detach a new interaction.
  private func release(_ transition: LeadingPopTransition) {
    guard driver === transition else { return }
    if let nav { transition.restoreDelegate(in: nav) }
    driver = nil
  }

  /// An interrupted pan can lose its last action. Until it ends the zoom's animation
  /// deadline has not even started, and UIKit is waiting for finish/cancel, even if
  /// the drag has already uncovered the whole feed. Never time out a held finger.
  private func watch(_ transition: LeadingPopTransition, pan: PriorityEdgePan?) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak transition, weak pan] in
      guard let self, let transition, self.driver === transition, let nav = self.nav else { return }
      if transition.ended, nav.transitionCoordinator == nil {
        // UIKit finished without accepting or delivering the coordinator completion.
        self.release(transition)
        return
      }
      if !transition.ended, pan?.drivingPop != true {
        transition.end(finish: false, velocity: .zero)
        Task { await DiagnosticJournal.shared.add("页面导航", "侧滑返回中断，已取消未结束的转场") }
      }
      self.watch(transition, pan: pan)
    }
  }
}

/// A presented player, overlay, or page action can claim Back before the navigation stack.
struct PageEdgeAction: UIViewControllerRepresentable {
  var active = true
  var fullscreen = false
  var requiresPresentedOrPushed = false
  /// Only swipes from this edge of the page (nil: either). The others are left to whatever is
  /// under it, such as the navigation stack's own Back.
  var edge: HorizontalEdge? = nil
  let action: () -> Void

  func makeUIViewController(context: Context) -> Probe { Probe() }
  func updateUIViewController(_ probe: Probe, context: Context) {
    probe.action = active ? action : nil
    probe.fullscreen = fullscreen
    probe.requiresPresentedOrPushed = requiresPresentedOrPushed
    probe.edge = edge
    probe.attach()
  }
  static func dismantleUIViewController(_ probe: Probe, coordinator: ()) { probe.detach() }

  final class Probe: UIViewController {
    var action: (() -> Void)?
    var fullscreen = false
    var requiresPresentedOrPushed = false
    var edge: HorizontalEdge?
    private var pan: PriorityEdgePan?

    /// `inward` 1 is the left edge of the screen, -1 the right one.
    private func accepts(_ inward: Double) -> Bool {
      guard let edge else { return true }
      let rtl = viewIfLoaded?.effectiveUserInterfaceLayoutDirection == .rightToLeft
      let fromLeading = (inward > 0) != rtl
      return fromLeading == (edge == .leading)
    }

    /// Follows the window itself: appearance callbacks are not reliable for a representable
    /// (a disappear without the matching appear, during quick fullscreen / rotation changes, used
    /// to take Back away until the page was rebuilt).
    private final class Marker: UIView {
      var moved: (() -> Void)?
      override func didMoveToWindow() {
        super.didMoveToWindow()
        moved?()
      }
    }

    override func loadView() {
      let marker = Marker()
      marker.isUserInteractionEnabled = false
      marker.moved = { [weak self] in
        guard let self else { return }
        if self.viewIfLoaded?.window == nil { self.detach() } else { self.attach() }
      }
      view = marker
    }
    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      attach()
    }

    /// Whether this page is the one in front now, read live on every touch.
    private var showing: Bool {
      guard let marker = viewIfLoaded, marker.window != nil, onTop else { return false }
      if let nav = navigationController {
        guard nav.transitionCoordinator == nil,
          let page = nav.topViewController?.viewIfLoaded, marker.isDescendant(of: page) else { return false }
      }
      return true
    }

    private var available: Bool {
      guard action != nil, showing else { return false }
      guard requiresPresentedOrPushed else { return true }
      guard let nav = navigationController else { return false }
      return nav.viewControllers.count > 1 || nav.presentingViewController != nil
        || nav.parent?.presentingViewController != nil
    }

    /// Nothing presented over this page (a sheet over the player goes Back first).
    private var onTop: Bool {
      guard let marker = viewIfLoaded, let window = marker.window else { return false }
      var top = window.rootViewController
      while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
      guard let page = top?.viewIfLoaded else { return false }
      return marker.isDescendant(of: page)
    }

    func attach() {
      guard action != nil, let marker = viewIfLoaded, marker.window != nil,
        let parentView = parent?.viewIfLoaded else { detach(); return }
      let page = navigationController?.topViewController?.viewIfLoaded
      // Fullscreen (the player, the picture viewer) takes Back at the screen's own edges: on the
      // window, measured against the window. On its own view, a cover laid out past the screen
      // while turning (the unfolded iPhone Duo) left the right-hand strip outside, unreachable.
      let host = fullscreen
        ? (marker.window ?? parentView)
        : page.flatMap { marker.isDescendant(of: $0) ? $0 : nil } ?? parentView
      if pan?.view === host { return }
      detach()
      let swipe = PriorityEdgePan(priority: fullscreen ? .fullscreen : .page,
        canStart: { [weak self] inward in self?.available == true && self?.accepts(inward) == true },
        handle: { [weak self] pan in
          if pan.state == .ended, pan.completed { self?.action?() }
        })
      host.addGestureRecognizer(swipe)
      pan = swipe
    }

    func detach() {
      if let pan { pan.view?.removeGestureRecognizer(pan) }
      pan = nil
    }
  }
}

/// A percent-driven interaction that keeps a lift arriving before UIKit has started the
/// transition (a quick flick): `finish` or `cancel` sent then is dropped, which left the pop
/// waiting for a finger that had already gone, and the stack frozen.
@MainActor final class LiftAwarePercentTransition: UIPercentDrivenInteractiveTransition {
  private var started = false
  private var pending: Bool?
  override func startInteractiveTransition(_ context: UIViewControllerContextTransitioning) {
    super.startInteractiveTransition(context)
    started = true
    guard let finish = pending else { return }
    pending = nil
    DispatchQueue.main.async { [self] in finish ? self.finish() : self.cancel() }
  }
  func end(finish: Bool) {
    guard started else { pending = finish; return }
    if finish { self.finish() } else { cancel() }
  }
}

/// Supply the animator and its interaction only for this pop. SwiftUI continues receiving the
/// navigation delegate callbacks that keep its stack in sync when the user finishes or cancels.
@MainActor final class LeadingPopTransition: NSObject, UINavigationControllerDelegate {
  private let interaction = LiftAwarePercentTransition()
  private weak var original: UINavigationControllerDelegate?
  private weak var source: UIViewController?
  private var animator: UIViewControllerAnimatedTransitioning?
  /// Set for a page opened from a card: it goes back into the card under the finger (一镜到底),
  /// driving itself. Other pages slide, scrubbed by `interaction`.
  private var zoom: CardZoomTransition?
  var zooming: Bool { zoom != nil }
  private(set) var ended = false

  func update(_ progress: CGFloat, translation: CGPoint) {
    guard !ended else { return }
    if let zoom { zoom.drag(translation) } else { interaction.update(progress) }
  }
  func end(finish: Bool, velocity: CGPoint) {
    guard !ended else { return }
    ended = true
    if let zoom { zoom.end(finish: finish, velocity: velocity) }
    else { interaction.end(finish: finish) }
  }
  func restoreDelegate(in nav: UINavigationController) {
    if nav.delegate === self { nav.delegate = original }
  }
  /// `touch` is where the finger went down, in the navigation controller's view.
  func begin(in nav: UINavigationController, rtl: Bool, touch: CGPoint,
             completion: @escaping (LeadingPopTransition) -> Void) {
    original = nav.delegate
    source = nav.topViewController
    zoom = source.flatMap { CardZoom.interactivePop(from: $0, touch: touch, rtl: rtl) }
    animator = zoom ?? MotionAnimator(mode: rtl ? .fromLeft : .fromRight, opening: false)
    interaction.completionCurve = .easeOut
    nav.delegate = self
    guard let popped = nav.popViewController(animated: true) else {
      completion(self)
      return
    }
    // A missing coordinator or a rejected completion does not mean the pop is over.
    // A rotation's coordinator must not detach us either. The pan stays connected
    // to its driver and watch() also restores the delegate when the stack is idle.
    let transition = nav.transitionCoordinator
    if let back = nav.topViewController { ListRowSelection.clear(in: back, along: transition) }
    guard let transition, transition.viewController(forKey: .from) === popped else { return }
    transition.animate(alongsideTransition: nil) { [weak self] _ in
      if let self { completion(self) }
    }
  }
  override func responds(to selector: Selector!) -> Bool {
    super.responds(to: selector) || original?.responds(to: selector) == true
  }
  override func forwardingTarget(for selector: Selector!) -> Any? {
    if original?.responds(to: selector) == true { return original }
    return super.forwardingTarget(for: selector)
  }
  func navigationController(_ nav: UINavigationController, animationControllerFor operation: UINavigationController.Operation,
    from fromVC: UIViewController, to toVC: UIViewController) -> UIViewControllerAnimatedTransitioning? {
    if operation == .pop, fromVC === source { return animator }
    return original?.navigationController?(nav, animationControllerFor: operation, from: fromVC, to: toVC)
  }
  func navigationController(_ nav: UINavigationController,
    interactionControllerFor animation: UIViewControllerAnimatedTransitioning) -> UIViewControllerInteractiveTransitioning? {
    if animation === animator { return zoom.map { $0 as UIViewControllerInteractiveTransitioning } ?? interaction }
    return original?.navigationController?(nav, interactionControllerFor: animation)
  }
}

/// Back everywhere else, as on Android: from either edge of any window, the keyboard goes away
/// first; then (when no page, player or stack claimed the swipe) a presented sheet, cover,
/// picture viewer or popover closes. Installed once per window.
@MainActor final class WindowEdgeBack: NSObject {
  private static var key: UInt8 = 0
  private weak var window: UIWindow?

  static func install(on window: UIWindow) {
    guard objc_getAssociatedObject(window, &key) == nil else { return }
    let back = WindowEdgeBack(window: window)
    let keyboard = PriorityEdgePan(priority: .keyboard, canStart: { [weak back] _ in back?.editing != nil },
      handle: { [weak back] pan in
        if pan.state == .ended, pan.completed { back?.editing?.resignFirstResponder() }
      })
    let presented = PriorityEdgePan(priority: .presentation, canStart: { [weak back] _ in back?.step != nil },
      handle: { [weak back] pan in
        if pan.state == .ended, pan.completed { back?.goBack() }
      })
    window.addGestureRecognizer(keyboard)
    window.addGestureRecognizer(presented)
    // A swipe that started outside the edge strip, or anywhere, never ends as a tap.
    SwipeTapGuard.install(on: window)
    objc_setAssociatedObject(window, &key, back, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
  }

  private init(window: UIWindow) { self.window = window }

  /// The text input in this window that has the keyboard.
  private var editing: UIResponder? {
    guard let window, let responder = UIResponder.piliFirstResponder(), responder is UITextInput,
      let view = responder as? UIView, view.window === window else { return nil }
    return responder
  }

  private enum Step { case pop(UINavigationController), dismiss(UIViewController) }

  private var step: Step? {
    guard let window, let root = window.rootViewController else { return nil }
    var top = root
    while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
    guard top !== root, !top.isBeingPresented, top.transitionCoordinator == nil,
      !(top is UIAlertController), !CardZoom.busy else { return nil }
    if let nav = Self.visibleStack(in: top), let page = nav.topViewController {
      // A page that hid its Back button is busy: neither leave it nor close around it.
      guard !page.navigationItem.hidesBackButton, nav.transitionCoordinator == nil else { return nil }
      // Stacks with our own edge Back pop themselves; this one only pops plain stacks.
      if nav.viewControllers.count > 1 { return NavigationEdgeBack.installed(on: nav) ? nil : .pop(nav) }
    }
    if top.isModalInPresentation { return nil }
    if let sheet = top.presentationController,
      sheet.delegate?.presentationControllerShouldDismiss?(sheet) == false { return nil }
    return .dismiss(top)
  }

  private static func visibleStack(in controller: UIViewController) -> UINavigationController? {
    if let nav = controller as? UINavigationController { return nav }
    for child in controller.children where child.viewIfLoaded?.window != nil {
      if let nav = visibleStack(in: child) { return nav }
    }
    return nil
  }

  private func goBack() {
    switch step {
    case .pop(let nav): nav.popViewController(animated: true)
    case .dismiss(let top):
      // Close it the way a pull down does, so SwiftUI resets the state that presented it.
      let sheet = top.presentationController
      if let sheet { sheet.delegate?.presentationControllerWillDismiss?(sheet) }
      top.dismiss(animated: true) {
        if let sheet { sheet.delegate?.presentationControllerDidDismiss?(sheet) }
      }
    case nil: break
    }
  }
}

@MainActor private weak var foundFirstResponder: UIResponder?
extension UIResponder {
  @objc private func piliCaptureFirstResponder(_ sender: Any?) { foundFirstResponder = self }
  /// The current first responder of the app, if any.
  @MainActor static func piliFirstResponder() -> UIResponder? {
    foundFirstResponder = nil
    UIApplication.shared.sendAction(#selector(piliCaptureFirstResponder(_:)), to: nil, from: nil, for: nil)
    return foundFirstResponder
  }
}

// MARK: - Strip width per edge and screen

/// The screen a window is on. The iPhone Duo's inner screen (and an iPad) is
/// at least 600 pt on its short side; the outer screen and every other iPhone
/// are narrower.
enum EdgeBackScreen: String, CaseIterable, Identifiable, Sendable {
  case outer, inner
  var id: String { rawValue }
  var title: String { self == .outer ? "外屏" : "内屏" }

  static func of(size: CGSize) -> Self {
    min(size.width, size.height) >= 600 ? .inner : .outer
  }

  @MainActor static func of(_ window: UIWindow?) -> Self {
    guard let window else { return .outer }
    return of(size: window.windowScene?.screen.bounds.size ?? window.bounds.size)
  }
}

enum EdgeBackSide: String, CaseIterable, Identifiable, Sendable {
  case left, right
  var id: String { rawValue }
  var title: String { self == .left ? "左侧" : "右侧" }
}

enum EdgeBackWidths {
  /// On the inner screen the case's raised rim runs along the left edge, so
  /// its strip starts 40% wider than the others.
  static let innerLeftFactor = 1.4

  /// `base` is the width the app used for every edge before (or the one the
  /// person had set); three edges keep it, the inner screen's left one grows.
  static func defaultWidth(_ screen: EdgeBackScreen, _ side: EdgeBackSide, base: Double,
              clamp: (Double) -> Double = { $0 }) -> Double {
    guard screen == .inner, side == .left else { return clamp(base) }
    return clamp((base * innerLeftFactor).rounded())
  }
}

/// While a width slider moves: a see-through band along that edge of the
/// window, exactly as wide as the strip, so the width is judged on the screen
/// itself.
@MainActor enum EdgeWidthPreview {
  private static weak var band: EdgeWidthBandView?
  private static var hideWork: DispatchWorkItem?

  static func show(side: EdgeBackSide, width: CGFloat, text: String) {
    hideWork?.cancel()
    hideWork = nil
    guard let window = keyWindow() else { return }
    let view: EdgeWidthBandView
    if let band, band.superview === window {
      view = band
    } else {
      band?.removeFromSuperview()
      view = EdgeWidthBandView(frame: window.bounds)
      view.alpha = 0
      window.addSubview(view)
      band = view
      UIView.animate(withDuration: 0.15) { view.alpha = 1 }
    }
    window.bringSubviewToFront(view)
    view.update(side: side, width: width, text: text)
  }

  /// Fades the band out after `delay`, unless it is shown again first.
  static func hide(after delay: TimeInterval = 0.6) {
    hideWork?.cancel()
    let work = DispatchWorkItem { MainActor.assumeIsolated { fade() } }
    hideWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
  }

  /// Shown for a moment: a step from VoiceOver or a reset.
  static func flash(side: EdgeBackSide, width: CGFloat, text: String) {
    show(side: side, width: width, text: text)
    hide(after: 1)
  }

  /// What the band's label says: the edge, its width, and a note when the
  /// slider is for the other screen (the band then only shows the size).
  static func label(screen: EdgeBackScreen, side: EdgeBackSide, width: Double) -> String {
    var text = "\(screen.title)\(side.title) \(Int(width.rounded())) pt"
    if let window = keyWindow(), EdgeBackScreen.of(window) != screen {
      text += " · 当前在\(EdgeBackScreen.of(window).title)"
    }
    return text
  }

  private static func fade() {
    hideWork = nil
    guard let view = band else { return }
    band = nil
    UIView.animate(withDuration: 0.25, animations: { view.alpha = 0 }) { _ in view.removeFromSuperview() }
  }

  private static func keyWindow() -> UIWindow? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let active = scenes.filter { $0.activationState == .foregroundActive }
    return (active + scenes).lazy.flatMap(\.windows).first(where: \.isKeyWindow)
      ?? active.first?.windows.first
  }
}

private final class EdgeWidthBandView: UIView {
  private let fill = UIView()
  private let line = UIView()
  private let label = UILabel()
  private let pill = UIView()
  private var side: EdgeBackSide = .left
  private var width: CGFloat = 0

  override init(frame: CGRect) {
    super.init(frame: frame)
    autoresizingMask = [.flexibleWidth, .flexibleHeight]
    isUserInteractionEnabled = false
    accessibilityElementsHidden = true
    pill.backgroundColor = UIColor.black.withAlphaComponent(0.72)
    pill.layer.cornerRadius = 10
    label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
    label.textColor = .white
    [fill, line, pill].forEach(addSubview)
    pill.addSubview(label)
    tintColorDidChange()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func tintColorDidChange() {
    super.tintColorDidChange()
    fill.backgroundColor = tintColor.withAlphaComponent(0.3)
    line.backgroundColor = tintColor.withAlphaComponent(0.95)
  }

  func update(side: EdgeBackSide, width: CGFloat, text: String) {
    self.side = side
    self.width = width
    label.text = text
    setNeedsLayout()
    layoutIfNeeded()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let strip = min(max(0, width), bounds.width)
    let left = side == .left
    fill.frame = CGRect(x: left ? 0 : bounds.width - strip, y: 0, width: strip, height: bounds.height)
    line.frame = CGRect(x: left ? strip - 1 : bounds.width - strip - 1, y: 0, width: 2, height: bounds.height)
    let size = label.sizeThatFits(CGSize(width: bounds.width, height: 40))
    let pillSize = CGSize(width: size.width + 20, height: size.height + 10)
    let x = left ? strip + 10 : bounds.width - strip - 10 - pillSize.width
    pill.frame = CGRect(origin: CGPoint(x: x, y: (bounds.height - pillSize.height) / 2), size: pillSize)
    label.frame = pill.bounds.insetBy(dx: 10, dy: 5)
  }
}

/// The width slider for one edge of one screen. Moving it shows the band.
struct EdgeWidthSlider: View {
  let screen: EdgeBackScreen
  let side: EdgeBackSide
  @Binding var value: Double
  let range: ClosedRange<Double>
  var step: Double = 1
  @State private var editing = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("\(screen.title)\(side.title)")
        Spacer(minLength: 8)
        Text("\(Int(value.rounded())) pt")
          .foregroundStyle(.secondary)
          .monospacedDigit()
      }
      Slider(value: tracked, in: range, step: step) { isEditing in
        editing = isEditing
        if isEditing { preview() } else { EdgeWidthPreview.hide() }
      }
      .accessibilityLabel("\(screen.title)\(side.title)侧滑宽度")
      .accessibilityValue("\(Int(value.rounded())) 点")
    }
    .onDisappear { EdgeWidthPreview.hide(after: 0) }
  }

  private var tracked: Binding<Double> {
    Binding(get: { value }, set: { next in
      value = next
      if editing { preview() } else { flash() }
    })
  }

  private func preview() {
    EdgeWidthPreview.show(side: side, width: value,
               text: EdgeWidthPreview.label(screen: screen, side: side, width: value))
  }

  private func flash() {
    EdgeWidthPreview.flash(side: side, width: value,
               text: EdgeWidthPreview.label(screen: screen, side: side, width: value))
  }
}
