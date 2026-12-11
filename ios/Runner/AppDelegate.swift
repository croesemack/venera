import Flutter
import UIKit
import UniformTypeIdentifiers
import Foundation // 添加此行

@main
@objc class AppDelegate: FlutterAppDelegate, UIDocumentPickerDelegate, FlutterStreamHandler {
  var flutterResult: FlutterResult?
  var directoryPath: URL!
  var fileShareSink: FlutterEventSink?
  var pendingSharedFiles = [String]()
  private var deliveredSharedFilePaths = Set<String>()

  // 定义插件通道名称
  private var directoryPicker: DirectoryPicker?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    if let url = launchOptions?[.url] as? URL {
      if url.scheme == "venera" && url.host == "import" {
        drainSharedInbox()
      } else {
        storeSharedFile(url)
      }
    }
    let result = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    GeneratedPluginRegistrant.register(with: self)

    guard let controller = window?.rootViewController as? FlutterViewController else {
          fatalError("rootViewController is not of type FlutterViewController")
    }

    let methodChannel = FlutterMethodChannel(name: "venera/method_channel", binaryMessenger: controller.binaryMessenger)
    methodChannel.setMethodCallHandler { (call, result) in
      if call.method == "getProxy" {
        if let proxySettings = CFNetworkCopySystemProxySettings()?.takeUnretainedValue() as NSDictionary?,
          let dict = proxySettings.object(forKey: kCFNetworkProxiesHTTPProxy) as? NSDictionary,
          let host = dict.object(forKey: kCFNetworkProxiesHTTPProxy) as? String,
          let port = dict.object(forKey: kCFNetworkProxiesHTTPPort) as? Int {
          let proxyConfig = "\(host):\(port)"
          result(proxyConfig)
        } else {
          result("")
        }
      } else if call.method == "setScreenOn" {
        if let arguments = call.arguments as? Bool {
          let screenOn = arguments
          UIApplication.shared.isIdleTimerDisabled = screenOn
        }
        result(nil)
      } else if call.method == "getDirectoryPath" {
        self.flutterResult = result
        self.getDirectoryPath()
      } else if call.method == "stopAccessingSecurityScopedResource" {
        self.directoryPath?.stopAccessingSecurityScopedResource()
        self.directoryPath = nil
        result(nil)
      } else if call.method == "selectDirectory" {
        self.directoryPicker = DirectoryPicker()
        self.directoryPicker?.selectDirectory(result: result)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    let fileShareChannel = FlutterEventChannel(name: "venera/file_share", binaryMessenger: controller.binaryMessenger)
    fileShareChannel.setStreamHandler(self)
    return result
  }

  override func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey : Any] = [:]) -> Bool {
    if url.scheme == "venera" && url.host == "import" {
      drainSharedInbox()
      return true
    }
    if storeSharedFile(url) {
      return true
    }
    return super.application(app, open: url, options: options)
  }

  override func applicationDidBecomeActive(_ application: UIApplication) {
    super.applicationDidBecomeActive(application)
    drainSharedInbox()
  }

  private func drainSharedInbox() {
    let containers = VeneraAppGroup.usableContainers
    if containers.isEmpty {
      NSLog("Venera share group container unavailable (candidates: \(VeneraAppGroup.candidates))")
      return
    }
    for container in containers {
      let inbox = VeneraAppGroup.inboxURL(in: container.url)
      guard let files = try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil) else {
        continue
      }
      for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: file.path, isDirectory: &isDir)
        if isDir.boolValue {
          // Per-share subfolder (keeps the original file name).
          guard let inner = try? FileManager.default.contentsOfDirectory(at: file, includingPropertiesForKeys: nil) else { continue }
          for f in inner.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
          where ["cbz", "zip", "7z", "cb7"].contains(f.pathExtension.lowercased()) {
            sendSharedFile(f.path)
          }
          continue
        }
        // Older builds saved files directly in the inbox as "<UUID>_<name>".
        guard ["cbz", "zip", "7z", "cb7"].contains(file.pathExtension.lowercased()) else { continue }
        sendSharedFile(file.path)
      }
    }
  }

  private func sendSharedFile(_ path: String) {
    guard deliveredSharedFilePaths.insert(path).inserted else { return }
    if let sink = fileShareSink {
      sink(path)
    } else {
      pendingSharedFiles.append(path)
    }
  }

  func storeSharedFile(_ url: URL) -> Bool {
    let ext = url.pathExtension.lowercased()
    guard ["cbz", "zip", "7z", "cb7"].contains(ext) else {
      return false
    }
    let accessed = url.startAccessingSecurityScopedResource()
    defer {
      if accessed {
        url.stopAccessingSecurityScopedResource()
      }
    }
    do {
      let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shared_comics", isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let name = url.lastPathComponent
      // Unique subfolder keeps the original file name (used as comic title).
      let shareDir = dir.appendingPathComponent(UUID().uuidString, isDirectory: true)
      try FileManager.default.createDirectory(at: shareDir, withIntermediateDirectories: true)
      let dest = shareDir.appendingPathComponent(name)
      try FileManager.default.copyItem(at: url, to: dest)
      sendSharedFile(dest.path)
      return true
    } catch {
      NSLog("Failed to receive shared comic: \(error)")
      return false
    }
  }

  func getDirectoryPath() {
    let documentPicker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.folder], asCopy: false)
    documentPicker.delegate = self
    documentPicker.allowsMultipleSelection = false
    documentPicker.directoryURL = nil
    documentPicker.modalPresentationStyle = .formSheet

    if let rootViewController = window?.rootViewController {
      rootViewController.present(documentPicker, animated: true, completion: nil)
    }
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    self.directoryPath = urls.first
    if self.directoryPath == nil {
      flutterResult?(nil)
      return
    }

    let success = self.directoryPath.startAccessingSecurityScopedResource()

    if success {
      flutterResult?(self.directoryPath.path)
    } else {
      flutterResult?(nil)
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    flutterResult?(nil)
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    fileShareSink = events
    for path in pendingSharedFiles {
      events(path)
    }
    pendingSharedFiles.removeAll()
    drainSharedInbox()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    fileShareSink = nil
    return nil
  }
}
