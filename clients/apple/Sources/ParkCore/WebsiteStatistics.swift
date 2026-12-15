import Foundation

public struct WebsiteFilters: Codable, Hashable, Sendable {
  public var provider = "", category = "", region = "", period = ""
  public init() {}
}

public struct WebsiteRank: Decodable, Identifiable, Sendable {
  public let provider, category, region, period, domain: String
  public let rank, updated: Int64
  public let change: Int64?
  public var id: String { [provider, category, region, period, domain].joined(separator: "|") }
  public var date: Date { Date(timeIntervalSince1970: TimeInterval(updated)) }

  public func stale(at now: Date) -> Bool {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    guard let lastMonth = calendar.date(byAdding: .month, value: -1, to: now) else { return true }
    let threshold = String(format: "%04d-%02d", calendar.component(.year, from: lastMonth),
                           calendar.component(.month, from: lastMonth))
    return period < threshold || now.timeIntervalSince(date) > 45 * 86400
  }
}

public struct WebsitePage: Decodable, Sendable {
  public let filters: WebsiteFilters
  public let options: [WebsiteFilters]
  public let rows: [WebsiteRank]
  public let more: Bool
  public let last: String?
}

extension InstalledSite {
  public func matchesWebsite(_ domain: String) -> Bool {
    enabled && unavailable != true && websiteDomains.contains { suffix in
      suffix.contains(".") && (domain == suffix || domain.hasSuffix("." + suffix))
    }
  }
}

private func protectDirectory(_ root: URL) throws {
  var url = root.appendingPathComponent("website-statistics", isDirectory: true)
  let files = FileManager.default
  try files.createDirectory(at: url, withIntermediateDirectories: true)
  guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
  else { throw SourceFailure.Storage }
  var values = URLResourceValues()
  values.isExcludedFromBackup = true
  try url.setResourceValues(values)
  #if os(iOS)
  try files.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
  #endif
}

extension ProgressSession {
  private func statisticsRoot() async throws -> URL {
    let settings = try await privacySettings()
    guard settings.adultConfirmed == true, settings.incognito != true else {
      throw SourceFailure.ConfirmationRequired
    }
    return directory
  }

  public func websitePage(adult: Bool, filters: WebsiteFilters? = nil, offset: UInt32 = 0) async throws -> WebsitePage {
    let root = try await statisticsRoot()
    return try await run { store, request in
      try protectDirectory(root)
      let encoded = try filters.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
      let result = try store.websiteStatistics(adult: adult, filters: encoded, offset: offset, request: request)
      return try JSONDecoder().decode(WebsitePage.self, from: Data(result.utf8))
    }
  }

  public enum StatisticsInput: Sendable {
    case file(URL)
    case remote(String, SourceLibrary)
  }

  public func syncStatistics(adult: Bool, input: StatisticsInput, approved: Bool) async throws {
    guard approved else { throw SourceFailure.ConfirmationRequired }
    let root = try await statisticsRoot()
    try await run { store, request in
      try protectDirectory(root)
      let text: String
      let service: SourceService?
      switch input {
      case let .remote(endpoint, library):
        text = endpoint
        service = try library.service(directory: root, request: request)
      case let .file(url):
        guard url.isFileURL else { throw SourceFailure.Configuration }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
          throw SourceFailure.Parse
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let limit = 4 * 1024 * 1024
        guard let data = try handle.read(upToCount: limit + 1), data.count <= limit,
              let value = String(data: data, encoding: .utf8) else { throw SourceFailure.Parse }
        text = value
        service = nil
      }
      try store.syncWebsiteStatistics(adult: adult, approved: approved, input: text, remote: service, request: request)
    }
  }

  public func clearStatistics(adult: Bool) async throws {
    let root = try await statisticsRoot()
    try await run { store, _ in
      try protectDirectory(root)
      try store.clearWebsiteStatistics(adult: adult)
    }
  }
}
