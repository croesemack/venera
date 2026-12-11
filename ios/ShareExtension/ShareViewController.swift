import UIKit
import UniformTypeIdentifiers

private let veneraAppGroup = "group.__APP_GROUP_ID__"
private let supportedExtensions: Set<String> = ["cbz", "zip", "7z", "cb7"]

final class ShareViewController: UIViewController {
  private let statusLabel = UILabel()
  private let actionButton = UIButton(type: .system)
  private var savedFile = false

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    statusLabel.translatesAutoresizingMaskIntoConstraints = false
    statusLabel.textAlignment = .center
    statusLabel.numberOfLines = 0
    statusLabel.font = .preferredFont(forTextStyle: .body)
    statusLabel.text = "正在将漫画发送到 Venera…"

    actionButton.translatesAutoresizingMaskIntoConstraints = false
    actionButton.setTitle("打开 Venera", for: .normal)
    actionButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
    actionButton.isHidden = true
    actionButton.addTarget(self, action: #selector(openVenera), for: .touchUpInside)

    view.addSubview(statusLabel)
    view.addSubview(actionButton)
    NSLayoutConstraint.activate([
      statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
      statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
      statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -24),
      actionButton.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 24),
      actionButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
    ])
    receiveArchive()
  }

  private func receiveArchive() {
    let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
    let providers = items.flatMap { $0.attachments ?? [] }
    guard let provider = providers.first(where: { provider in
      provider.registeredTypeIdentifiers.contains { id in
        guard let type = UTType(id) else { return false }
        return type.conforms(to: .fileURL) || type.conforms(to: .zip) || type.conforms(to: .archive) || type.conforms(to: .data)
      }
    }) else {
      showError("没有收到可导入的漫画文件。")
      return
    }

    let typeId = provider.registeredTypeIdentifiers.first(where: { id in
      guard let type = UTType(id) else { return false }
      return type.conforms(to: .fileURL) || type.conforms(to: .zip) || type.conforms(to: .archive) || type.conforms(to: .data)
    }) ?? UTType.data.identifier

    provider.loadFileRepresentation(forTypeIdentifier: typeId) { [weak self] sourceURL, error in
      guard let self else { return }
      guard let sourceURL else {
        DispatchQueue.main.async { self.showError(error?.localizedDescription ?? "无法读取分享的文件。") }
        return
      }
      do {
        let originalName = provider.suggestedName ?? sourceURL.lastPathComponent
        let ext = URL(fileURLWithPath: originalName).pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else {
          throw NSError(domain: "VeneraShare", code: 1, userInfo: [NSLocalizedDescriptionKey: "仅支持 CBZ、ZIP、7Z 和 CB7 漫画文件。"])
        }
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: veneraAppGroup) else {
          throw NSError(domain: "VeneraShare", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法访问 Venera 共享容器；请确认签名已启用 App Groups。"])
        }
        let inbox = group.appendingPathComponent("shared_comics/inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let safeName = URL(fileURLWithPath: originalName).lastPathComponent
        let destination = inbox.appendingPathComponent("\(UUID().uuidString)_\(safeName)")
        try FileManager.default.copyItem(at: sourceURL, to: destination)
        DispatchQueue.main.async {
          self.savedFile = true
          self.statusLabel.text = "漫画已接收，正在打开 Venera…"
          self.openVenera()
        }
      } catch {
        DispatchQueue.main.async { self.showError(error.localizedDescription) }
      }
    }
  }

  /// Opens the host app and then closes the share sheet. If the app cannot be
  /// opened, the "打开 Venera" button is shown as a manual fallback.
  @objc private func openVenera() {
    guard savedFile, let url = URL(string: "venera://import") else { return }
    openHostApp(url) { [weak self] opened in
      DispatchQueue.main.async {
        guard let self else { return }
        if opened {
          self.extensionContext?.completeRequest(returningItems: nil)
        } else {
          self.statusLabel.text = "漫画已保存在共享收件箱。请打开 Venera 导入。"
          self.actionButton.isHidden = false
        }
      }
    }
  }

  /// `NSExtensionContext.open(_:)` only works for Today/iMessage extensions and
  /// `openURL:` was removed in iOS 18, so a share extension has to walk the
  /// responder chain to UIApplication and call `open(_:options:completionHandler:)`.
  /// It is invoked through the runtime because the method is marked unavailable
  /// in app extensions at compile time.
  private func openHostApp(_ url: URL, completion: @escaping (Bool) -> Void) {
    typealias OpenFn = @convention(c) (
      AnyObject, Selector, URL, [UIApplication.OpenExternalURLOptionsKey: Any],
      (@convention(block) (Bool) -> Void)?
    ) -> Void
    let selector = NSSelectorFromString("openURL:options:completionHandler:")
    var responder: UIResponder? = self
    while let current = responder {
      if current is UIApplication, current.responds(to: selector) {
        let fn = unsafeBitCast(current.method(for: selector), to: OpenFn.self)
        fn(current, selector, url, [:], { success in completion(success) })
        return
      }
      responder = current.next
    }
    completion(false)
  }

  private func showError(_ message: String) {
    statusLabel.text = message
    actionButton.isHidden = true
  }
}
