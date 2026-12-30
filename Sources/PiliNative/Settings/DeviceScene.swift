import CFirebaseTelemetry
import UIKit

@MainActor final class DeviceSceneDelegate: NSObject, UIWindowSceneDelegate {
  @available(iOS 26.0, *)
  func preferredWindowingControlStyle(for windowScene: UIWindowScene) -> UIWindowScene.WindowingControlStyle {
    .minimal
  }
  /// iOS 27 asks the scene, not the app delegate, for its directions.
  @available(iOS 27.0, *)
  func supportedInterfaceOrientations(for windowScene: UIWindowScene) -> UIInterfaceOrientationMask {
    TheaterOrientation.allowed(TheaterOrientation.keyWindow(windowScene))
  }
  /// Turning the device or moving between the Duo's screens: lock again where the scene now faces
  /// (界面与手势 → 自动旋转).
  @available(iOS 26.0, *)
  func windowScene(_ windowScene: UIWindowScene, didUpdateEffectiveGeometry previous: UIWindowScene.Geometry) {
    guard windowScene.effectiveGeometry.interfaceOrientation != previous.interfaceOrientation
      || windowScene.effectiveGeometry.coordinateSpace.bounds.size != previous.coordinateSpace.bounds.size
    else { return }
    TheaterOrientation.sceneTurned(windowScene, from: previous.interfaceOrientation)
  }
  func sceneDidDisconnect(_ scene: UIScene) {
    if let scene = scene as? UIWindowScene { TheaterOrientation.disconnected(scene) }
  }
  func sceneWillResignActive(_ scene: UIScene) {
    OrientationTrace.log("willResignActive \((scene as? UIWindowScene).map { OrientationTrace.name($0.interfaceOrientation) } ?? "")")
  }
  func sceneDidEnterBackground(_ scene: UIScene) {
    OrientationTrace.log("didEnterBackground \((scene as? UIWindowScene).map { OrientationTrace.name($0.interfaceOrientation) } ?? "")")
  }
  /// Back from the background or the app switcher: lock again before the scene follows the device.
  func sceneWillEnterForeground(_ scene: UIScene) {
    OrientationTrace.log("willEnterForeground \((scene as? UIWindowScene).map { OrientationTrace.name($0.interfaceOrientation) } ?? "")")
    OrientationProbe.start()
    OrientationProbe.returned()
    if let scene = scene as? UIWindowScene { TheaterOrientation.returned(scene) }
  }
  func sceneDidBecomeActive(_ scene: UIScene) {
    OrientationTrace.log("didBecomeActive \((scene as? UIWindowScene).map { OrientationTrace.name($0.interfaceOrientation) } ?? "")")
    OrientationProbe.start()
    if let scene = scene as? UIWindowScene { TheaterOrientation.returned(scene) }
  }
}

extension DownloadLifecycle {
  func application(_ application: UIApplication,
                   didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    application.applicationSupportsShakeToEdit = false
    LiLiteConfigureFirebase()
    return true
  }
  func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                   options: UIScene.ConnectionOptions) -> UISceneConfiguration {
    let config = UISceneConfiguration(name: nil, sessionRole: session.role)
    if session.role == .windowApplication { config.delegateClass = DeviceSceneDelegate.self }
    return config
  }
}
