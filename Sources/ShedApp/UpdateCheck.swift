import AppKit
import Foundation

/// Asks GitHub whether a newer release exists, only when the user chooses
/// Check for Updates. Nothing runs at launch, and nothing is downloaded or
/// installed: a newer release opens its page in the browser.
enum UpdateCheck {
  struct Release: Decodable, Equatable {
    let tag: String
    let page: URL
    enum CodingKeys: String, CodingKey {
      case tag = "tag_name"
      case page = "html_url"
    }
  }

  static let endpoint = URL(string: "https://api.github.com/repos/vrennat/shedcraft/releases/latest")!

  /// Whether `tag` ("v0.2.0") names a later version than `current` ("0.1.0").
  static func isNewer(_ tag: String, than current: String) -> Bool {
    func parts(_ text: String) -> [Int]? {
      let digits = text.hasPrefix("v") ? String(text.dropFirst()) : text
      let numbers = digits.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
      return numbers.contains(nil) || numbers.isEmpty ? nil : numbers.compactMap { $0 }
    }
    guard var a = parts(tag), var b = parts(current) else { return false }
    while a.count < b.count { a.append(0) }
    while b.count < a.count { b.append(0) }
    return a.lexicographicallyPrecedes(b) ? false : a != b
  }

  static func latest() async throws -> Release {
    var request = URLRequest(url: endpoint, timeoutInterval: 15)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    let (data, response) = try await URLSession.shared.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
    return try JSONDecoder().decode(Release.self, from: data)
  }

  @MainActor static func run() async {
    let current =
      Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    let alert = NSAlert()
    do {
      let release = try await latest()
      if isNewer(release.tag, than: current) {
        alert.messageText = "Shedcraft \(release.tag.trimmingCharacters(in: ["v"])) is available"
        alert.informativeText = "You have \(current)."
        alert.addButton(withTitle: "Open Download Page")
        alert.addButton(withTitle: "Not Now")
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(release.page) }
        return
      }
      alert.messageText = "Shedcraft is up to date"
      alert.informativeText = "You have \(current), the latest release."
    } catch {
      alert.messageText = "Could not check for updates"
      alert.informativeText = "Check your connection and try again."
    }
    alert.runModal()
  }
}
