import Foundation

/// A page a looked-up fact is from.
struct CommandSource: Codable, Equatable, Sendable {
  let url: URL
  let host: String
  var title: String?

  /// Nil for anything but an ordinary https page.
  init?(address: String, title: String?) {
    guard address.count <= 2_000, let url = URL(string: address), url.scheme == "https",
          url.user == nil, url.password == nil, url.port == nil,
          let host = url.host()?.lowercased(), host.contains("."), !host.hasSuffix(".") else {
      return nil
    }
    self.url = url
    self.host = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    let title = title.map { CommandFact.line($0) } ?? ""
    self.title = title.isEmpty || title.contains("://") ? nil : title
  }
}
