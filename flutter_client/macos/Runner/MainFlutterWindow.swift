import Cocoa
import FlutterMacOS
import UserNotifications

class MainFlutterWindow: NSWindow, NSWindowDelegate {
  private var windowChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    self.title = "p2pRemote"
    self.delegate = self
    self.isReleasedWhenClosed = false

    RegisterGeneratedPlugins(registry: flutterViewController)
    let channel = FlutterMethodChannel(name: "top.p2premote/window",
        binaryMessenger: flutterViewController.engine.binaryMessenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "NotifyApproval", let message = call.arguments as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      let center = UNUserNotificationCenter.current()
      center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
        guard granted else {
          DispatchQueue.main.async { result(false) }
          return
        }
        let content = UNMutableNotificationContent()
        content.title = "p2pRemote"
        content.body = message
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString,
            content: content, trigger: nil)
        center.add(request) { error in
          DispatchQueue.main.async { result(error == nil) }
        }
      }
    }
    windowChannel = channel

    super.awakeFromNib()
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    sender.orderOut(nil)
    return false
  }

  func openApprovals() {
    windowChannel?.invokeMethod("OpenApprovals", arguments: nil)
  }
}
