import UIKit
import UniformTypeIdentifiers

private let veneraAppGroup = "group.com.croesemack.venera"
private let supportedExtensions: Set<String> = ["cbz", "zip", "7z", "cb7"]

final class ShareViewController: UIViewController {
  private let statusLabel = UILabel()
  private let openButton = UIButton(type: .system)
  private var savedFile = false

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    statusLabel.translatesAutoresizingMaskIntoConstraints = false
    statusLabel.textAlignment = .center
    statusLabel.numberOfLines = 0
    statusLabel.font = .preferredFont(forTextStyle: .body)
    statusLabel.text = "正在将漫画发送到 Venera…"

    openButton.translatesAutoresizingMaskIntoConstraints = false
    openButton.setTitle("打开 Venera", for: .normal)
    openButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
    openButton.isHidden = true
    openButton.addTarget(self, action: #selector(openVenera), for: .touchUpInside)

    view.addSubview(statusLabel)
    view.addSubview(openButton)
    NSLayoutConstraint.activate([
      statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
      statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
      statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -24),
      openButton.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 24),
      openButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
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

  @objc private func openVenera() {
    guard savedFile, let url = URL(string: "venera://import") else { return }
    extensionContext?.open(url) { [weak self] opened in
      DispatchQueue.main.async {
        guard let self else { return }
        if opened {
          self.extensionContext?.completeRequest(returningItems: nil)
        } else {
          self.statusLabel.text = "漫画已保存在共享收件箱。请打开 Venera 导入。"
          self.openButton.isHidden = false
        }
      }
    }
  }

  private func showError(_ message: String) {
    statusLabel.text = message
    openButton.isHidden = true
  }
}
