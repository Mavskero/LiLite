import AVKit
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// A touch that moved like a swipe never ends as a tap, anywhere in the app:
/// a swipe meant for Back that started outside the edge strip, or any other
/// drag that nothing scrolled, must not open whatever the finger started on.
///
/// Once one finger has moved past `slop`:
/// - UIKit: the touch is withdrawn from the views (buttons, controls, list
///   cells), and a scroll view's held-back "down" is dropped. A sideways swipe in a
///   vertical list never scrolls, so on lift the held "down" and "up" would
///   otherwise reach the row together, as a tap.
/// - SwiftUI (iOS 18+): buttons and tap gestures live in one recognizer per
///   hosting view, together with the app's drags. When the swipe is inside a
///   scroll view that did not scroll, has gone `swiftUICancelDistance` and no
///   SwiftUI drag reported itself (`notingSwipeTapGuard()`), that recognizer
///   is reset, which calls the tap off.
///
/// Gesture recognizers keep their touches, so scrolling, paging, pinching,
/// context menus and the app's pans work as before. Sliders, switches and
/// other tracking controls, text, web views, the system video player and
/// views marked `swipeTapGuardExempt()` keep their drags.
final class SwipeTapGuard: UIGestureRecognizer, UIGestureRecognizerDelegate {
    static let slop: CGFloat = 14
    /// Every drag in the app starts well before this (their minimum distances
    /// are at most 24pt), so by now a drag has had its chance to report.
    static let swiftUICancelDistance: CGFloat = 40

    private nonisolated(unsafe) static var dragNoted = false
    /// A SwiftUI drag started during the current touch: leave SwiftUI alone.
    nonisolated static func noteDrag() { dragNoted = true }

    /// Puts a guard on every window, now and as windows appear.
    @MainActor static func installOnAllWindows() {
        for scene in UIApplication.shared.connectedScenes {
            for window in (scene as? UIWindowScene)?.windows ?? [] { install(on: window) }
        }
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UIWindow.didBecomeVisibleNotification, object: nil, queue: .main
        ) { note in
            MainActor.assumeIsolated {
                if let window = note.object as? UIWindow { install(on: window) }
            }
        }
    }
    private nonisolated(unsafe) static var observer: NSObjectProtocol?

    @MainActor static func install(on window: UIWindow) {
        guard window.gestureRecognizers?.contains(where: { $0 is SwipeTapGuard }) != true else { return }
        window.addGestureRecognizer(SwipeTapGuard())
    }

    private var start: CGPoint?
    private var swiftUICancelled = false
    private let scrollViews = NSHashTable<UIScrollView>.weakObjects()
    private let swiftUIRecognizers = NSHashTable<UIGestureRecognizer>.weakObjects()

    init() {
        super.init(target: nil, action: nil)
        delegate = self
        cancelsTouchesInView = true
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard start == nil, touches.count == 1, event.allTouches?.count ?? 0 <= 1,
              let touch = touches.first, let view else {
            if state == .possible { state = .failed }
            return
        }
        Self.dragNoted = false
        start = touch.location(in: view)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let start, let view, let touch = touches.first else { return }
        let point = touch.location(in: view)
        let distance = hypot(point.x - start.x, point.y - start.y)
        switch state {
        case .possible:
            if event.allTouches?.count ?? 0 > 1 {
                state = .failed
                return
            }
            guard distance > Self.slop else { return }
            if Self.keepsDrag(touch, at: start, in: view) {
                state = .failed
                return
            }
            for recognizer in touch.gestureRecognizers ?? [] {
                if Self.holdsTouches(recognizer) {
                    recognizer.isEnabled = false
                    recognizer.isEnabled = true
                } else if Self.isSwiftUIResponder(recognizer) {
                    swiftUIRecognizers.add(recognizer)
                }
            }
            var ancestor = touch.view
            while let current = ancestor {
                if let scrollView = current as? UIScrollView { scrollViews.add(scrollView) }
                ancestor = current.superview
            }
            // A SwiftUI drag that already owns the swipe (a pager) keeps it
            // whole; cancelling under it leaves the next taps swallowed.
            // Otherwise SwiftUI's own views get their taps from the
            // recognizer above, except List rows, whose cells select on the
            // touch itself.
            cancelsTouchesInView = Self.dragNoted == false
                && (Self.isSwiftUIView(touch.view) == false || Self.isInCell(touch.view))
            state = .began
        case .began, .changed:
            state = .changed
            guard swiftUICancelled == false, distance > Self.swiftUICancelDistance,
                  Self.dragNoted == false, scrollViewsAreStill else { return }
            swiftUICancelled = true
            for recognizer in swiftUIRecognizers.allObjects {
                recognizer.isEnabled = false
                recognizer.isEnabled = true
            }
        default:
            break
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        state = state == .began || state == .changed ? .ended : .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = state == .began || state == .changed ? .cancelled : .failed
    }

    override func reset() {
        super.reset()
        start = nil
        cancelsTouchesInView = true
        swiftUICancelled = false
        scrollViews.removeAllObjects()
        swiftUIRecognizers.removeAllObjects()
    }

    /// Never in anyone's way: it only takes the touch away from views.
    func gestureRecognizer(_ gesture: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    override func canPrevent(_ prevented: UIGestureRecognizer) -> Bool { false }

    /// The touch is inside a scroll view, and none of them is scrolling.
    private var scrollViewsAreStill: Bool {
        let all = scrollViews.allObjects
        return all.isEmpty == false && all.allSatisfy {
            let state = $0.panGestureRecognizer.state
            return state != .began && state != .changed
        }
    }

    /// UIScrollView's private recognizer that delays touches to its content.
    private static func holdsTouches(_ recognizer: UIGestureRecognizer) -> Bool {
        recognizer.delaysTouchesBegan && recognizer.view is UIScrollView
            && (recognizer is UIPanGestureRecognizer) == false
    }

    private static let swiftUIBundle = Bundle(for: UIHostingController<EmptyView>.self)

    /// A view SwiftUI made itself (not a UIKit view hosted inside it).
    private static func isSwiftUIView(_ view: UIView?) -> Bool {
        guard let view else { return false }
        return Bundle(for: type(of: view)) == swiftUIBundle
    }

    private static func isInCell(_ view: UIView?) -> Bool {
        var current = view
        while let candidate = current {
            if candidate is UICollectionViewCell || candidate is UITableViewCell { return true }
            current = candidate.superview
        }
        return false
    }

    /// SwiftUI's recognizer that runs a hosting view's gestures.
    private static func isSwiftUIResponder(_ recognizer: UIGestureRecognizer) -> Bool {
        NSStringFromClass(type(of: recognizer)).contains("ResponderGestureRecognizer")
    }

    /// Views whose own drag is the point of touching them.
    private static func keepsDrag(_ touch: UITouch, at start: CGPoint, in window: UIView) -> Bool {
        var view = touch.view
        while let current = view {
            if current is UITextInput || current is UIDatePicker || current is UIPickerView {
                return true
            }
            // Sliders, switches, scrubbers: controls that track the finger.
            // Plain buttons are what the guard is for.
            if current is UIControl, (current is UIButton) == false {
                return true
            }
            if NSStringFromClass(type(of: current)).hasPrefix("WK") { return true }
            view = current.superview
        }
        // The system video player's scrubber and controls.
        var responder: UIResponder? = touch.view
        while let current = responder {
            if current is AVPlayerViewController { return true }
            responder = current.next
        }
        return SwipeTapGuardExemption.contains(start, in: window)
    }
}

/// Areas whose drags must keep their touches.
@MainActor enum SwipeTapGuardExemption {
    fileprivate static let markers = NSHashTable<UIView>.weakObjects()

    static func contains(_ point: CGPoint, in window: UIView) -> Bool {
        markers.allObjects.contains { marker in
            guard marker.window === window else { return false }
            return marker.convert(marker.bounds, to: window).contains(point)
        }
    }
}

private struct SwipeTapGuardExemptMarker: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        SwipeTapGuardExemption.markers.add(view)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

extension View {
    /// Keeps this area's own drags from being taken away by `SwipeTapGuard`.
    func swipeTapGuardExempt() -> some View {
        background(SwipeTapGuardExemptMarker().accessibilityHidden(true))
    }
}

extension Gesture where Value == DragGesture.Value {
    /// Tells `SwipeTapGuard` this drag is running, so it leaves SwiftUI alone.
    func notingSwipeTapGuard() -> _ChangedGesture<Self> {
        onChanged { _ in SwipeTapGuard.noteDrag() }
    }
}
