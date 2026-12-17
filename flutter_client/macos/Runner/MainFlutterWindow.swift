import Cocoa
import Darwin
import FlutterMacOS
import Metal
import UserNotifications
import WebKit

private typealias NativeCommandFn = @convention(c) (UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
private typealias NativeFreeFn = @convention(c) (UnsafeMutablePointer<CChar>?) -> Void

/// 动态加载包内 `libp2premote_flutter.dylib`，供无 Metal 时的 WKWebView 回退容器直接复用原生命令通道。
private final class NativeCommandLibrary {
  static let shared = NativeCommandLibrary()

  private let lock = NSLock()
  private var handle: UnsafeMutableRawPointer?
  private var commandFn: NativeCommandFn?
  private var freeFn: NativeFreeFn?
  private var loadError: String?

  private init() {}

  deinit {
    if let handle = handle {
      dlclose(handle)
    }
  }

  private func ensureLoaded() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if commandFn != nil && freeFn != nil {
      return true
    }
    if loadError != nil {
      return false
    }
    guard let executableDir = Bundle.main.executableURL?.deletingLastPathComponent() else {
      loadError = "无法定位应用可执行文件目录"
      return false
    }
    let dylibPath = executableDir.appendingPathComponent("libp2premote_flutter.dylib").path
    guard let loaded = dlopen(dylibPath, RTLD_NOW | RTLD_LOCAL) else {
      let reason = dlerror().map { String(cString: $0) } ?? "unknown dlopen error"
      loadError = "无法加载原生桥接库：\(reason)"
      return false
    }
    guard let cmdSym = dlsym(loaded, "p2premote_command"),
          let freeSym = dlsym(loaded, "p2premote_free") else {
      dlclose(loaded)
      loadError = "原生桥接库缺少导出符号"
      return false
    }
    handle = loaded
    commandFn = unsafeBitCast(cmdSym, to: NativeCommandFn.self)
    freeFn = unsafeBitCast(freeSym, to: NativeFreeFn.self)
    return true
  }

  func execute(requestJson: String) -> String {
    guard ensureLoaded(), let invoke = commandFn, let release = freeFn else {
      return encodeErrorEnvelope(loadError ?? "原生桥接库不可用")
    }
    return requestJson.withCString { pointer in
      guard let rawOutput = invoke(pointer) else {
        return encodeErrorEnvelope("客户端后台没有返回结果")
      }
      defer { release(rawOutput) }
      return String(cString: rawOutput)
    }
  }

  private func encodeErrorEnvelope(_ message: String) -> String {
    if let data = try? JSONSerialization.data(withJSONObject: ["error": message], options: []),
       let text = String(data: data, encoding: .utf8) {
      return text
    }
    return "{\"error\":\"Native bridge error\"}"
  }
}

/// 将包内静态 Flutter Web 资源通过自定义 scheme (`p2premote-app://localhost/`) 离线提供给 WKWebView。
private final class BundledWebSchemeHandler: NSObject, WKURLSchemeHandler {
  static let scheme = "p2premote-app"

  private let rootDirectory: URL
  private let rootPrefix: String

  init(rootDirectory: URL) {
    self.rootDirectory = rootDirectory.standardizedFileURL
    let basePath = self.rootDirectory.path
    self.rootPrefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
    super.init()
  }

  func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
    guard let url = urlSchemeTask.request.url else {
      urlSchemeTask.didFailWithError(NSError(domain: NSURLErrorDomain, code: NSURLErrorBadURL))
      return
    }
    let rawPath = url.path
    let relativePath = rawPath.isEmpty || rawPath == "/"
      ? "index.html"
      : String(rawPath.drop(while: { $0 == "/" }))

    var fileURL = rootDirectory.appendingPathComponent(relativePath).standardizedFileURL
    guard fileURL.path.hasPrefix(rootPrefix) || fileURL.path == rootDirectory.path else {
      respond(to: urlSchemeTask, url: url, statusCode: 403, mimeType: "text/plain", data: Data("Forbidden".utf8))
      return
    }

    var isDir: ObjCBool = false
    if !FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDir) || isDir.boolValue {
      if fileURL.pathExtension.isEmpty {
        fileURL = rootDirectory.appendingPathComponent("index.html")
      }
    }

    guard let data = try? Data(contentsOf: fileURL) else {
      respond(to: urlSchemeTask, url: url, statusCode: 404, mimeType: "text/plain", data: Data("Not Found".utf8))
      return
    }
    respond(
      to: urlSchemeTask,
      url: url,
      statusCode: 200,
      mimeType: mimeType(for: fileURL.pathExtension.lowercased()),
      data: data
    )
  }

  func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

  private func respond(
    to task: WKURLSchemeTask,
    url: URL,
    statusCode: Int,
    mimeType: String,
    data: Data
  ) {
    let headers: [String: String] = [
      "Content-Type": mimeType,
      "Content-Length": "\(data.count)",
      "Cache-Control": "no-cache",
    ]
    if let response = HTTPURLResponse(
      url: url,
      statusCode: statusCode,
      httpVersion: "HTTP/1.1",
      headerFields: headers
    ) {
      task.didReceive(response)
      task.didReceive(data)
      task.didFinish()
    } else {
      task.didFailWithError(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotLoadFromNetwork))
    }
  }

  private func mimeType(for ext: String) -> String {
    switch ext {
    case "html", "htm": return "text/html; charset=utf-8"
    case "js", "mjs": return "application/javascript; charset=utf-8"
    case "css": return "text/css; charset=utf-8"
    case "json": return "application/json; charset=utf-8"
    case "svg": return "image/svg+xml"
    case "png": return "image/png"
    case "jpg", "jpeg": return "image/jpeg"
    case "ico": return "image/x-icon"
    case "ttf": return "font/ttf"
    case "otf": return "font/otf"
    case "woff": return "font/woff"
    case "woff2": return "font/woff2"
    case "wasm": return "application/wasm"
    default: return "application/octet-stream"
    }
  }
}

/// 避免 WKUserContentController 强引用 WKScriptMessageHandler 造成循环引用。
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
  weak var delegate: WKScriptMessageHandler?

  init(delegate: WKScriptMessageHandler) {
    self.delegate = delegate
    super.init()
  }

  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    delegate?.userContentController(userContentController, didReceive: message)
  }
}

/// 无 Metal 环境下的 macOS WKWebView 宿主控制器：加载同一套 Flutter Web (HTML) 界面并桥接至原生 dylib。
private final class WebViewFallbackViewController: NSViewController, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
  private static let handlerName = "p2premote"

  private let webRoot: URL?
  private let onNotifyApproval: (String, @escaping (Bool) -> Void) -> Void
  private var webView: WKWebView?

  init(webRoot: URL?, onNotifyApproval: @escaping (String, @escaping (Bool) -> Void) -> Void) {
    self.webRoot = webRoot
    self.onNotifyApproval = onNotifyApproval
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) {
    return nil
  }

  deinit {
    webView?.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName)
  }

  override func loadView() {
    let configuration = WKWebViewConfiguration()
    if let webRoot = webRoot {
      configuration.setURLSchemeHandler(
        BundledWebSchemeHandler(rootDirectory: webRoot),
        forURLScheme: BundledWebSchemeHandler.scheme
      )
    }
    let contentController = configuration.userContentController
    contentController.add(WeakScriptMessageHandler(delegate: self), name: Self.handlerName)
    contentController.addUserScript(
      WKUserScript(
        source: buildBootstrapScript(),
        injectionTime: .atDocumentStart,
        forMainFrameOnly: true
      )
    )

    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700), configuration: configuration)
    view.autoresizingMask = [.width, .height]
    view.navigationDelegate = self
    view.uiDelegate = self
    self.webView = view
    self.view = view

    if webRoot != nil, let entryURL = URL(string: "\(BundledWebSchemeHandler.scheme)://localhost/index.html") {
      view.load(URLRequest(url: entryURL))
    } else {
      let html = """
      <!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8"><title>p2pRemote</title>
      <style>body{font-family:-apple-system,sans-serif;display:flex;align-items:center;justify-content:center;height:100vh;margin:0;background:#f5f5f5;color:#222;}
      .card{background:#fff;padding:28px 32px;border-radius:10px;box-shadow:0 2px 12px rgba(0,0,0,.08);max-width:460px;line-height:1.6;}</style></head>
      <body><div class="card"><h3>当前 macOS 环境不支持 Metal</h3>
      <p>应用未找到内置 Web 回退资源，无法启动图形界面。请重新安装完整安装包，或通过浏览器访问本地管理地址 <code>http://127.0.0.1:48083</code>。</p></div></body></html>
      """
      view.loadHTMLString(html, baseURL: nil)
    }
  }

  func openApprovals() {
    DispatchQueue.main.async { [weak self] in
      self?.webView?.evaluateJavaScript(
        "window.__p2premoteOnOpenApprovals && window.__p2premoteOnOpenApprovals();",
        completionHandler: nil
      )
    }
  }

  func dispatchTrayAction(_ action: String, wasHidden: Bool) {
    guard let encoded = encodeJSONLiteral([
      "action": action,
      "was_hidden": wasHidden,
    ]) else { return }
    DispatchQueue.main.async { [weak self] in
      self?.webView?.evaluateJavaScript(
        "window.__p2premoteOnTrayAction && window.__p2premoteOnTrayAction(\(encoded));",
        completionHandler: nil
      )
    }
  }

  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    guard message.name == Self.handlerName,
          let body = message.body as? [String: Any],
          let requestId = body["id"] as? String,
          let action = body["action"] as? String else {
      return
    }
    let payload = body["payload"] as? String ?? ""

    switch action {
    case "command":
      DispatchQueue.global(qos: .userInitiated).async { [weak self] in
        let result = NativeCommandLibrary.shared.execute(requestJson: payload)
        self?.resolveCall(id: requestId, payload: result)
      }
    case "notifyApproval":
      onNotifyApproval(payload) { [weak self] delivered in
        self?.resolveCall(id: requestId, payload: delivered ? "true" : "false")
      }
    case "openExternal":
      let opened = openExternalURL(payload)
      resolveCall(id: requestId, payload: opened ? "true" : "false")
    case "setWindowLocale":
      (NSApp.delegate as? AppDelegate)?.updateLocale(english: payload.lowercased().hasPrefix("en"))
      resolveCall(id: requestId, payload: "true")
    case "quitInterface":
      resolveCall(id: requestId, payload: "true")
      DispatchQueue.main.async {
        NSApp.terminate(nil)
      }
    case "hideWindow":
      DispatchQueue.main.async { [weak self] in
        self?.view.window?.orderOut(nil)
      }
      resolveCall(id: requestId, payload: "true")
    default:
      rejectCall(id: requestId, message: "Unsupported native action: \(action)")
    }
  }

  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    guard let url = navigationAction.request.url else {
      decisionHandler(.allow)
      return
    }
    if url.scheme == BundledWebSchemeHandler.scheme || url.scheme == "about" {
      decisionHandler(.allow)
      return
    }
    if openExternalURL(url.absoluteString) {
      decisionHandler(.cancel)
      return
    }
    decisionHandler(.cancel)
  }

  func webView(
    _ webView: WKWebView,
    createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction,
    windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    if let url = navigationAction.request.url {
      _ = openExternalURL(url.absoluteString)
    }
    return nil
  }

  private func openExternalURL(_ raw: String) -> Bool {
    guard let url = URL(string: raw),
          let scheme = url.scheme?.lowercased(),
          scheme == "http" || scheme == "https" else {
      return false
    }
    return NSWorkspace.shared.open(url)
  }

  private func resolveCall(id: String, payload: String) {
    evaluateBridgeCallback(functionName: "__p2premoteNativeResolve", args: [id, payload])
  }

  private func rejectCall(id: String, message: String) {
    evaluateBridgeCallback(functionName: "__p2premoteNativeReject", args: [id, message])
  }

  private func evaluateBridgeCallback(functionName: String, args: [String]) {
    guard let encoded = encodeJSONLiteral(args) else { return }
    let script = "window.\(functionName) && window.\(functionName).apply(null, \(encoded));"
    DispatchQueue.main.async { [weak self] in
      self?.webView?.evaluateJavaScript(script, completionHandler: nil)
    }
  }

  private func buildBootstrapScript() -> String {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    let homeDir = NSHomeDirectory()
    let metadata = encodeJSONLiteral([
      "platform": "macos",
      "version": version,
      "homeDir": homeDir,
    ]) ?? "{\"platform\":\"macos\",\"version\":\"\",\"homeDir\":\"\"}"
    return """
    (function() {
      var meta = \(metadata);
      var nextId = 1;
      var pending = Object.create(null);
      window.__p2premoteNativeResolve = function(id, payload) {
        var entry = pending[id];
        if (!entry) return;
        delete pending[id];
        entry.resolve(payload);
      };
      window.__p2premoteNativeReject = function(id, message) {
        var entry = pending[id];
        if (!entry) return;
        delete pending[id];
        entry.reject(new Error(message || 'Native request failed'));
      };
      window.__p2premoteNativeHost = {
        platform: meta.platform,
        version: meta.version,
        homeDir: meta.homeDir,
        invoke: function(action, payload) {
          return new Promise(function(resolve, reject) {
            var id = String(nextId++);
            pending[id] = { resolve: resolve, reject: reject };
            try {
              window.webkit.messageHandlers.\(Self.handlerName).postMessage({
                id: id,
                action: action,
                payload: payload == null ? '' : String(payload)
              });
            } catch (err) {
              delete pending[id];
              reject(err);
            }
          });
        }
      };
    })();
    """
  }

  private func encodeJSONLiteral(_ object: Any) -> String? {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: []),
          var text = String(data: data, encoding: .utf8) else {
      return nil
    }
    text = text.replacingOccurrences(of: "\u{2028}", with: "\\u2028")
    text = text.replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    return text
  }
}

class MainFlutterWindow: NSWindow, NSWindowDelegate {
  private var windowChannel: FlutterMethodChannel?
  private var webViewFallbackController: WebViewFallbackViewController?

  override func awakeFromNib() {
    let windowFrame = self.frame
    if Self.shouldUseWebViewFallback() {
      let fallbackController = WebViewFallbackViewController(
        webRoot: Self.resolveBundledWebDirectory(),
        onNotifyApproval: { [weak self] message, completion in
          self?.sendApprovalNotification(message: message, completion: completion)
        }
      )
      self.contentViewController = fallbackController
      self.webViewFallbackController = fallbackController
    } else {
      let flutterViewController = FlutterViewController()
      self.contentViewController = flutterViewController
      RegisterGeneratedPlugins(registry: flutterViewController)
      let channel = FlutterMethodChannel(
        name: "top.p2premote/window",
        binaryMessenger: flutterViewController.engine.binaryMessenger
      )
      channel.setMethodCallHandler { [weak self] call, result in
        switch call.method {
        case "SetWindowLocale":
          let locale = (call.arguments as? String)?.lowercased() ?? ""
          (NSApp.delegate as? AppDelegate)?.updateLocale(english: locale.hasPrefix("en"))
          result(nil)
        case "QuitInterface":
          result(nil)
          DispatchQueue.main.async {
            NSApp.terminate(nil)
          }
        case "HideWindow":
          DispatchQueue.main.async { [weak self] in
            self?.orderOut(nil)
          }
          result(nil)
        case "NotifyApproval":
          guard let message = call.arguments as? String else {
            result(FlutterMethodNotImplemented)
            return
          }
          self?.sendApprovalNotification(message: message) { delivered in
            result(delivered)
          }
        default:
          result(FlutterMethodNotImplemented)
        }
      }
      windowChannel = channel
    }

    self.setFrame(windowFrame, display: true)
    self.title = "p2pRemote"
    self.delegate = self
    self.isReleasedWhenClosed = false

    super.awakeFromNib()
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    sender.orderOut(nil)
    return false
  }

  func openApprovals() {
    if let fallback = webViewFallbackController {
      fallback.openApprovals()
      return
    }
    windowChannel?.invokeMethod("OpenApprovals", arguments: nil)
  }

  func dispatchTrayAction(_ action: String, wasHidden: Bool) {
    if let fallback = webViewFallbackController {
      fallback.dispatchTrayAction(action, wasHidden: wasHidden)
      return
    }
    windowChannel?.invokeMethod("TrayAction", arguments: [
      "action": action,
      "was_hidden": wasHidden,
    ])
  }

  /// 检测是否需要启用 WKWebView 回退渲染：支持通过环境变量强制切换，默认按 Metal 设备与命令队列可用性自动决定。
  private static func shouldUseWebViewFallback() -> Bool {
    if let forced = ProcessInfo.processInfo.environment["P2PREMOTE_MACOS_RENDERER"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
      if forced == "webview" { return true }
      if forced == "flutter" { return false }
    }
    guard let device = MTLCreateSystemDefaultDevice(),
          device.makeCommandQueue() != nil else {
      return true
    }
    return false
  }

  private static func resolveBundledWebDirectory() -> URL? {
    var candidates: [URL] = []
    if let resourceURL = Bundle.main.resourceURL {
      candidates.append(resourceURL.appendingPathComponent("resources/web", isDirectory: true))
    }
    candidates.append(URL(fileURLWithPath: "/Library/Application Support/p2pRemote/resources/web", isDirectory: true))
    for candidate in candidates {
      let indexFile = candidate.appendingPathComponent("index.html")
      if FileManager.default.fileExists(atPath: indexFile.path) {
        return candidate
      }
    }
    return nil
  }

  private func sendApprovalNotification(message: String, completion: @escaping (Bool) -> Void) {
    let center = UNUserNotificationCenter.current()
    center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
      guard granted else {
        DispatchQueue.main.async { completion(false) }
        return
      }
      let content = UNMutableNotificationContent()
      content.title = "p2pRemote"
      content.body = message
      content.sound = .default
      let request = UNNotificationRequest(
        identifier: UUID().uuidString,
        content: content,
        trigger: nil
      )
      center.add(request) { error in
        DispatchQueue.main.async { completion(error == nil) }
      }
    }
  }
}
