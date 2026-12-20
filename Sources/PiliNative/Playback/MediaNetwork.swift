import Foundation
import Network

final class MediaNetwork: @unchecked Sendable {
  static let shared = MediaNetwork()
  let monitor = NWPathMonitor()
  let reconnected = Notification.Name("pili.media.reconnected")
  // Read and written only on the monitor's serial queue.
  private var wasOffline = false
  private init() {
    monitor.pathUpdateHandler = { [weak self] path in
      guard let self else { return }
      let online = path.status == .satisfied
      if wasOffline && online {
        DispatchQueue.main.async { [reconnected] in
          NotificationCenter.default.post(name: reconnected, object: nil)
        }
      }
      wasOffline = !online
    }
    monitor.start(queue: DispatchQueue(label: "pili.media.network"))
  }
  var cellular: Bool { monitor.currentPath.usesInterfaceType(.cellular) }
}
