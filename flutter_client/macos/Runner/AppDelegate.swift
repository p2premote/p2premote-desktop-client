import Cocoa
import FlutterMacOS
import UserNotifications

@main
class AppDelegate: FlutterAppDelegate, UNUserNotificationCenterDelegate {
  private var statusItem: NSStatusItem?
  private var openMenuItem: NSMenuItem?
  private var logoutMenuItem: NSMenuItem?
  private var closeUiMenuItem: NSMenuItem?
  private var quitAllMenuItem: NSMenuItem?
  private var english = false

  override func applicationDidFinishLaunching(_ notification: Notification) {
    if FlutterAppDelegate.instancesRespond(to: #selector(NSApplicationDelegate.applicationDidFinishLaunching(_:))) {
      super.applicationDidFinishLaunching(notification)
    }
    UNUserNotificationCenter.current().delegate = self
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    if let image = NSImage(named: NSImage.applicationIconName)?.copy() as? NSImage {
      image.size = NSSize(width: 18, height: 18)
      item.button?.image = image
    }
    item.button?.toolTip = "p2pRemote"
    let menu = NSMenu()
    let open = NSMenuItem(title: "打开 p2pRemote", action: #selector(showClient), keyEquivalent: "")
    open.target = self
    menu.addItem(open)
    menu.addItem(.separator())
    let logout = NSMenuItem(title: "退出登录", action: #selector(requestLogout), keyEquivalent: "")
    logout.target = self
    menu.addItem(logout)
    menu.addItem(.separator())
    let closeUi = NSMenuItem(title: "关闭 UI", action: #selector(requestCloseUi), keyEquivalent: "")
    closeUi.target = self
    menu.addItem(closeUi)
    let quitAll = NSMenuItem(title: "完全关闭", action: #selector(requestQuitAll), keyEquivalent: "")
    quitAll.target = self
    menu.addItem(quitAll)
    item.menu = menu
    statusItem = item
    openMenuItem = open
    logoutMenuItem = logout
    closeUiMenuItem = closeUi
    quitAllMenuItem = quitAll
    updateMenuTitles()
  }

  func updateLocale(english: Bool) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      self.english = english
      self.updateMenuTitles()
    }
  }

  private func updateMenuTitles() {
    openMenuItem?.title = english ? "Open p2pRemote" : "打开 p2pRemote"
    logoutMenuItem?.title = english ? "Sign out" : "退出登录"
    closeUiMenuItem?.title = english ? "Close UI" : "关闭 UI"
    quitAllMenuItem?.title = english ? "Quit completely" : "完全关闭"
  }

  @objc private func requestLogout() {
    dispatchTrayAction("logout")
  }

  @objc private func requestCloseUi() {
    dispatchTrayAction("close_ui")
  }

  @objc private func requestQuitAll() {
    dispatchTrayAction("quit_all")
  }

  private func dispatchTrayAction(_ action: String) {
    let wasHidden = !(mainFlutterWindow?.isVisible ?? false)
    showClient()
    (mainFlutterWindow as? MainFlutterWindow)?.dispatchTrayAction(action, wasHidden: wasHidden)
  }

  @objc private func showClient() {
    mainFlutterWindow?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    showClient()
    return true
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter,
      willPresent notification: UNNotification,
      withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler([.alert, .sound])
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter,
      didReceive response: UNNotificationResponse,
      withCompletionHandler completionHandler: @escaping () -> Void) {
    DispatchQueue.main.async {
      self.showClient()
      (self.mainFlutterWindow as? MainFlutterWindow)?.openApprovals()
      completionHandler()
    }
  }
}
