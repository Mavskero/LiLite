import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Resolve horizontal gestures at the UIKit level before SwiftUI drags and scroll views start.
private final class PriorityEdgePan: UIPanGestureRecognizer, UIGestureRecognizerDelegate {
  /// `presentation` closes whatever is presented when nothing above it goes Back; `keyboard` puts
  /// the keyboard away before anything else, as Android's Back does.
  enum Priority: Int { case presentation, navigation, page, fullscreen, keyboard }

  let priority: Priority
  private let canStart: () -> Bool
  private let handle: (PriorityEdgePan) -> Void
  private(set) var inward = 1.0
  private(set) var start: CGPoint?

  init(priority: Priority, canStart: @escaping () -> Bool, handle: @escaping (PriorityEdgePan) -> Void) {
    self.priority = priority
    self.canStart = canStart
    self.handle = handle
    super.init(target: nil, action: nil)
    delegate = self
    maximumNumberOfTouches = 1
    addTarget(self, action: #selector(changed))
  }

  @objc private func changed() { handle(self) }

  override func reset() {
    super.reset()
    start = nil
  }

  private func direction(at point: CGPoint, in host: UIView) -> Double? {
    let setting = (UserDefaults.standard.object(forKey: BackSwipe.key) as? NSNumber)?.doubleValue
      ?? BackSwipe.defaultWidth
    return BackSwipe.direction(from: point.x - host.bounds.minX, width: host.bounds.width, setting: setting)
  }

  func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    guard let host = view else { return false }
    if start != nil { return true }
    // The edge first: window-wide recognizers see every touch, and `canStart` can look around.
    let position = touch.location(in: host)
    guard direction(at: position, in: host) != nil, canStart() else { return false }
    start = position
    return true
  }

  func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
    guard let host = view, let start, canStart() else { return false }
    let movement = translation(in: host)
    let directionSample = movement == .zero ? velocity(in: host) : movement
    guard let direction = direction(at: start, in: host),
      BackSwipe.isInward(x: directionSample.x, y: directionSample.y, direction: direction) else { return false }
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
      speed: velocity(in: host).x * inward, width: host.bounds.width)
  }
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
    let pan = PriorityEdgePan(priority: .navigation, canStart: { [weak back] in back?.pageToPop != nil },
      handle: { [weak back] in back?.drag($0) })
    nav.view.addGestureRecognizer(pan)
    objc_setAssociatedObject(nav, &key, back, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
  }

  private init(nav: UINavigationController) { self.nav = nav }

  static func installed(on nav: UINavigationController) -> Bool { objc_getAssociatedObject(nav, &key) != nil }

  private var pageToPop: UIViewController? {
    guard let nav, nav.viewControllers.count > 1, let top = nav.topViewController,
      nav.visibleViewController === top, !top.navigationItem.hidesBackButton,
      nav.presentedViewController == nil, top.presentedViewController == nil,
      nav.transitionCoordinator == nil, driver == nil, !CardZoom.busy else { return nil }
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
      transition.begin(in: nav, rtl: pan.inward < 0, touch: start) { [weak self] in self?.driver = nil }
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
}

/// A presented player, overlay, or page action can claim Back before the navigation stack.
struct PageEdgeAction: UIViewControllerRepresentable {
  var active = true
  var fullscreen = false
  var requiresPresentedOrPushed = false
  let action: () -> Void

  func makeUIViewController(context: Context) -> Probe { Probe() }
  func updateUIViewController(_ probe: Probe, context: Context) {
    probe.action = active ? action : nil
    probe.fullscreen = fullscreen
    probe.requiresPresentedOrPushed = requiresPresentedOrPushed
    probe.attach()
  }
  static func dismantleUIViewController(_ probe: Probe, coordinator: ()) { probe.detach() }

  final class Probe: UIViewController {
    var action: (() -> Void)?
    var fullscreen = false
    var requiresPresentedOrPushed = false
    private var visible = false
    private var pan: PriorityEdgePan?

    override func loadView() {
      view = UIView()
      view.isUserInteractionEnabled = false
    }
    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      visible = true
      attach()
    }
    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      visible = false
      detach()
    }

    private var available: Bool {
      guard visible, action != nil else { return false }
      guard requiresPresentedOrPushed else { return true }
      guard let nav = navigationController else { return false }
      return nav.viewControllers.count > 1 || nav.presentingViewController != nil
        || nav.parent?.presentingViewController != nil
    }

    func attach() {
      guard available, let marker = viewIfLoaded, marker.window != nil,
        let parentView = parent?.viewIfLoaded else { detach(); return }
      let page = navigationController?.topViewController?.viewIfLoaded
      let host = page.flatMap { marker.isDescendant(of: $0) ? $0 : nil } ?? parentView
      if pan?.view === host { return }
      detach()
      let swipe = PriorityEdgePan(priority: fullscreen ? .fullscreen : .page,
        canStart: { [weak self] in self?.available == true },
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

/// Supply the animator and its interaction only for this pop. SwiftUI continues receiving the
/// navigation delegate callbacks that keep its stack in sync when the user finishes or cancels.
@MainActor final class LeadingPopTransition: NSObject, UINavigationControllerDelegate {
  private let interaction = UIPercentDrivenInteractiveTransition()
  private weak var original: UINavigationControllerDelegate?
  private var animator: UIViewControllerAnimatedTransitioning?
  /// Set for a page opened from a card: it goes back into the card under the finger (一镜到底),
  /// driving itself. Other pages slide, scrubbed by `interaction`.
  private var zoom: CardZoomTransition?
  var zooming: Bool { zoom != nil }

  func update(_ progress: CGFloat, translation: CGPoint) {
    if let zoom { zoom.drag(translation) } else { interaction.update(progress) }
  }
  func end(finish: Bool, velocity: CGPoint) {
    if let zoom { zoom.end(finish: finish, velocity: velocity) }
    else if finish { interaction.finish() }
    else { interaction.cancel() }
  }
  /// `touch` is where the finger went down, in the navigation controller's view.
  func begin(in nav: UINavigationController, rtl: Bool, touch: CGPoint, completion: @escaping () -> Void) {
    original = nav.delegate
    zoom = nav.topViewController.flatMap { CardZoom.interactivePop(from: $0, touch: touch, rtl: rtl) }
    animator = zoom ?? MotionAnimator(mode: rtl ? .fromLeft : .fromRight, opening: false)
    interaction.completionCurve = .easeOut
    nav.delegate = self
    let popped = nav.popViewController(animated: true)
    if popped != nil, let back = nav.topViewController { ListRowSelection.clear(in: back, along: nav.transitionCoordinator) }
    let finish = { [self] in
      if nav.delegate === self { nav.delegate = original }
      completion()
    }
    if popped != nil, let transition = nav.transitionCoordinator,
      transition.animate(alongsideTransition: nil, completion: { _ in finish() }) { return }
    finish()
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
    if operation == .pop { return animator }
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
    let keyboard = PriorityEdgePan(priority: .keyboard, canStart: { [weak back] in back?.editing != nil },
      handle: { [weak back] pan in
        if pan.state == .ended, pan.completed { back?.editing?.resignFirstResponder() }
      })
    let presented = PriorityEdgePan(priority: .presentation, canStart: { [weak back] in back?.step != nil },
      handle: { [weak back] pan in
        if pan.state == .ended, pan.completed { back?.goBack() }
      })
    window.addGestureRecognizer(keyboard)
    window.addGestureRecognizer(presented)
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
