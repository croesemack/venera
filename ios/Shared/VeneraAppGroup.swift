import Foundation

/// Resolves the App Group shared by the Venera app and its share extension at
/// runtime, so the IPA keeps working after it is re-signed with someone else's
/// certificate/profile (whose App Groups differ from the build-time one).
///
/// This single file is compiled into BOTH the Runner and the ShareExtension
/// targets.
///
/// Resolution rule (identical in both processes):
///  1. Candidate groups are collected, in order, from
///       a. the entitlements blob embedded in this bundle's code signature
///          (what iOS actually enforces),
///       b. `embedded.mobileprovision` (this bundle, then the containing app
///          bundle when running inside the .appex),
///       c. the build-time default (`group.__APP_GROUP_ID__`, substituted by CI).
///     Duplicates are removed, keeping the first occurrence.
///  2. If the build-time default is among the signed groups (a or b) it is
///     moved to the front; otherwise the signer's order is kept.
///  3. The primary group is the first candidate whose container exists and whose inbox
///     directory can be created (if none, the first non-nil container). The share extension writes into the primary group; the app
///     additionally drains every usable candidate, so a signer that gave the
///     two targets different group subsets still works as long as one overlaps.
enum VeneraAppGroup {
  static let buildTimeDefault = "group.__APP_GROUP_ID__"
  private static let entitlementKey = "com.apple.security.application-groups"

  /// Number of groups parsed from the code signature / provisioning profiles (diagnostics).
  private(set) static var signatureGroupCount = 0
  private(set) static var profileGroupCount = 0
  private(set) static var sources = [String: String]()

  /// Candidate group identifiers in resolution order (see rule above).
  static let candidates: [String] = {
    var signed = [String]()
    func add(_ groups: [String]) {
      for g in groups where !g.isEmpty && !signed.contains(g) { signed.append(g) }
    }
    if let exe = Bundle.main.executableURL {
      let g = groupsFromCodeSignature(of: exe)
      signatureGroupCount = g.count
      for x in g where sources[x] == nil { sources[x] = "sig" }
      add(g)
    }
    for url in provisionURLs() {
      let g = groupsFromProvision(at: url)
      profileGroupCount += g.count
      for x in g where sources[x] == nil { sources[x] = "prof" }
      add(g)
    }
    var result = signed
    if let idx = result.firstIndex(of: buildTimeDefault) {
      result.remove(at: idx)
      result.insert(buildTimeDefault, at: 0)
    } else {
      // Keep the build-time default as the last candidate (last resort only).
      result.append(buildTimeDefault)
      sources[buildTimeDefault] = "default"
    }
    return result
  }()

  /// One line per candidate explaining why it is (not) usable.
  private(set) static var diagnostics = [String]()

  /// Usable containers for all candidates, in resolution order. A candidate is
  /// usable when `containerURL(forSecurityApplicationGroupIdentifier:)` returns
  /// a URL and the inbox directory exists or can be created inside it.
  static let usableContainers: [(group: String, url: URL)] = {
    var out = [(group: String, url: URL)]()
    var notes = [String]()
    var nonNil = [(group: String, url: URL)]()
    for g in candidates {
      guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: g) else {
        notes.append("\(g) [\(sources[g] ?? "default")]: nil container")
        continue
      }
      nonNil.append((g, url))
      do {
        try FileManager.default.createDirectory(
          at: inboxURL(in: url), withIntermediateDirectories: true)
        out.append((g, url))
        notes.append("\(g) [\(sources[g] ?? "default")]: ok")
      } catch {
        notes.append("\(g) [\(sources[g] ?? "default")]: mkdir failed (\((error as NSError).domain) \((error as NSError).code))")
      }
    }
    if out.isEmpty && !nonNil.isEmpty {
      // Never give up while a container exists; later file operations report the real error.
      out = nonNil
      notes.append("fallback: using first non-nil container")
    }
    diagnostics = notes
    return out
  }()

  /// The group both targets agree on, or nil if none is usable.
  static var primaryContainer: URL? { usableContainers.first?.url }
  static var primaryGroup: String? { usableContainers.first?.group }

  static func inboxURL(in container: URL) -> URL {
    container.appendingPathComponent("shared_comics/inbox", isDirectory: true)
  }

  /// Human-readable summary for error messages.
  static var diagnosticSummary: String {
    _ = usableContainers
    return "sig=\(signatureGroupCount) prof=\(profileGroupCount) default=\(buildTimeDefault)\n" + diagnostics.joined(separator: "\n")
  }

  // MARK: - Code signature entitlements

  private static func groupsFromCodeSignature(of exe: URL) -> [String] {
    guard let data = try? Data(contentsOf: exe, options: .mappedIfSafe) else { return [] }
    guard let blob = embeddedEntitlements(in: data) else { return [] }
    return groups(fromPlistData: blob)
  }

  private static func be32(_ d: Data, _ o: Int) -> UInt32? {
    guard o >= 0, o + 4 <= d.count else { return nil }
    let s = d.startIndex + o
    return (UInt32(d[s]) << 24) | (UInt32(d[s + 1]) << 16) | (UInt32(d[s + 2]) << 8) | UInt32(d[s + 3])
  }

  private static func le32(_ d: Data, _ o: Int) -> UInt32? {
    guard o >= 0, o + 4 <= d.count else { return nil }
    let s = d.startIndex + o
    return UInt32(d[s]) | (UInt32(d[s + 1]) << 8) | (UInt32(d[s + 2]) << 16) | (UInt32(d[s + 3]) << 24)
  }

  /// Finds CSMAGIC_EMBEDDED_ENTITLEMENTS (0xfade7171) in the LC_CODE_SIGNATURE
  /// of a thin or fat Mach-O and returns its XML plist payload.
  private static func embeddedEntitlements(in file: Data) -> Data? {
    if let magic = be32(file, 0), magic == 0xcafebabe || magic == 0xcafebabf {
      // Fat binary: use the first slice whose code signature parses.
      let is64 = magic == 0xcafebabf
      let n = Int(be32(file, 4) ?? 0)
      let entry = is64 ? 32 : 20
      for i in 0..<min(n, 8) {
        let off = 8 + i * entry
        let sliceOff = is64
          ? Int((UInt64(be32(file, off + 8) ?? 0) << 32) | UInt64(be32(file, off + 12) ?? 0))
          : Int(be32(file, off + 8) ?? 0)
        if let r = entitlements(inSliceAt: sliceOff, of: file) { return r }
      }
      return nil
    }
    return entitlements(inSliceAt: 0, of: file)
  }

  private static func entitlements(inSliceAt base: Int, of file: Data) -> Data? {
    guard let magic = le32(file, base), magic == 0xfeedfacf || magic == 0xfeedface else { return nil }
    let is64 = magic == 0xfeedfacf
    guard let ncmds = le32(file, base + 16) else { return nil }
    var off = base + (is64 ? 32 : 28)
    var sigOff: Int?
    var sigSize = 0
    for _ in 0..<Int(ncmds) {
      guard let cmd = le32(file, off), let size = le32(file, off + 4), size >= 8 else { return nil }
      if cmd == 0x1d { // LC_CODE_SIGNATURE
        guard let dOff = le32(file, off + 8), let dSize = le32(file, off + 12) else { return nil }
        sigOff = base + Int(dOff)
        sigSize = Int(dSize)
        break
      }
      off += Int(size)
    }
    guard let sig = sigOff, sigSize > 12 else { return nil }
    // SuperBlob header: magic, length, count (big endian), then (type, offset) pairs.
    guard be32(file, sig) == 0xfade0cc0, let count = be32(file, sig + 8) else { return nil }
    for i in 0..<min(Int(count), 64) {
      guard let blobOff = be32(file, sig + 12 + i * 8 + 4) else { return nil }
      let start = sig + Int(blobOff)
      guard be32(file, start) == 0xfade7171, let length = be32(file, start + 4), length > 8 else { continue }
      let lo = file.startIndex + start + 8
      let hi = file.startIndex + start + Int(length)
      guard hi <= file.endIndex, lo < hi else { continue }
      return file.subdata(in: lo..<hi)
    }
    return nil
  }

  // MARK: - Provisioning profile

  private static func provisionURLs() -> [URL] {
    var urls = [URL]()
    let bundle = Bundle.main.bundleURL
    urls.append(bundle.appendingPathComponent("embedded.mobileprovision"))
    if bundle.pathExtension == "appex" {
      // .../Runner.app/PlugIns/X.appex -> .../Runner.app
      urls.append(bundle.deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("embedded.mobileprovision"))
    }
    return urls.filter { FileManager.default.fileExists(atPath: $0.path) }
  }

  private static func groupsFromProvision(at url: URL) -> [String] {
    guard let data = try? Data(contentsOf: url),
          let start = data.range(of: Data("<?xml".utf8)),
          let end = data.range(of: Data("</plist>".utf8), options: .backwards),
          start.lowerBound < end.upperBound,
          let plist = try? PropertyListSerialization.propertyList(
            from: data.subdata(in: start.lowerBound..<end.upperBound), options: [], format: nil) as? [String: Any],
          let ent = plist["Entitlements"] as? [String: Any]
    else { return [] }
    return ent[entitlementKey] as? [String] ?? []
  }

  private static func groups(fromPlistData data: Data) -> [String] {
    guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
    else { return [] }
    return plist[entitlementKey] as? [String] ?? []
  }
}
