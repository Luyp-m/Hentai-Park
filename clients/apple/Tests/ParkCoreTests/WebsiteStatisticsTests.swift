import Foundation
import XCTest
@testable import ParkCore

final class WebsiteStatisticsTests: XCTestCase {
  private let sample = #"{"schemaVersion":2,"provider":"fixture","category":"adult_video","region":"US","period":"2024-01","rows":[{"rank":9007199254740991,"domain":"Demo.Example.org.","change":-2}]}"#

  private func temporaryDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    addTeardownBlock { try FileManager.default.removeItem(at: dir) }
    return dir
  }

  func testRoundTripAndReopen() async throws {
    let dir = try temporaryDirectory()
    let file = dir.appendingPathComponent("sample.json")
    try Data(sample.utf8).write(to: file)
    let first = try await ProgressSession.open(directory: dir)
    try await first.confirmAge()
    for _ in 0..<2 { try await first.syncStatistics(adult: true, input: .file(file), approved: true) }
    var f = WebsiteFilters()
    f.region = "US"
    let page = try await first.websitePage(adult: true, filters: f)
    XCTAssertEqual(page.last, "unchanged")
    XCTAssertEqual(page.rows.count, 1)
    XCTAssertEqual(page.rows.first?.rank, 9007199254740991)
    XCTAssertEqual(page.rows.first?.change, -2)
    XCTAssertEqual(page.rows.first?.domain, "demo.example.org")
    XCTAssertTrue(try XCTUnwrap(page.rows.first).stale(at: Date(timeIntervalSince1970: 1797292800)))
    try Data("{}".utf8).write(to: file)
    do {
      try await first.syncStatistics(adult: true, input: .file(file), approved: true)
      XCTFail("Invalid response accepted")
    } catch SourceFailure.Parse {}
    await first.close()
    let second = try await ProgressSession.open(directory: dir)
    let restored = try await second.websitePage(adult: true)
    XCTAssertEqual(restored.filters, f)
    XCTAssertEqual(restored.rows.first?.id, page.rows.first?.id)
    XCTAssertEqual(restored.last, "parse")
    let general = try await second.websitePage(adult: false)
    XCTAssertTrue(general.rows.isEmpty)
    try await second.clearStatistics(adult: true)
    let cleared = try await second.websitePage(adult: true)
    XCTAssertTrue(cleared.rows.isEmpty)
    XCTAssertEqual(cleared.filters, WebsiteFilters())
    await second.close()
  }

  func testPrivacyAndConsent() async throws {
    let dir = try temporaryDirectory()
    let session = try await ProgressSession.open(directory: dir)
    do {
      _ = try await session.websitePage(adult: true)
      XCTFail("Missing age check")
    } catch SourceFailure.ConfirmationRequired {}
    try await session.confirmAge()
    do {
      try await session.syncStatistics(adult: false, input: .file(dir), approved: false)
      XCTFail("Missing consent")
    } catch SourceFailure.ConfirmationRequired {}
    try await session.setIncognito(true)
    do {
      _ = try await session.websitePage(adult: false)
      XCTFail("Incognito read")
    } catch SourceFailure.ConfirmationRequired {}
    XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("website-statistics").path))
    await session.close()
  }

  func testDomainAndExistingCapabilities() throws {
    var data: [String: Any] = ["key":"demo", "websiteDomains":["Example.ORG"], "search":true,
      "accountRequired":true, "accountStatus":true, "rankings":true]
    let site = try InstalledSite(data)
    XCTAssertTrue(site.search == true && site.accountRequired && site.accountStatus && site.rankings)
    XCTAssertTrue(site.matchesWebsite("example.org"))
    XCTAssertTrue(site.matchesWebsite("video.example.org"))
    XCTAssertFalse(site.matchesWebsite("badexample.org"))
    XCTAssertFalse(site.matchesWebsite("example.org.invalid"))
    data["enabled"] = false
    XCTAssertFalse(try InstalledSite(data).matchesWebsite("example.org"))
    XCTAssertFalse(try InstalledSite(["key":"legacy"]).matchesWebsite("example.org"))
  }

  func testBundledCatalogAndRankingSelectionSurviveSync() async throws {
    let dir = try temporaryDirectory()
    let session = try await ProgressSession.open(directory: dir)
    try await session.confirmAge()
    let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Generated/ParkSources")
    let library = SourceLibrary(resources: resources, cache: dir.appendingPathComponent("cache"))
    let sites = try await session.installedSites(library)
    let charts = try await session.charts(library, locale: "zh-Hans")
    let work = try XCTUnwrap(charts.first { $0.kind == "work" })
    XCTAssertTrue(sites.contains { $0.search == true })
    XCTAssertTrue(sites.contains { $0.accountStatus || $0.accountRequired })
    XCTAssertTrue(sites.contains { !$0.websiteDomains.isEmpty })
    _ = try await session.rememberChart(work)
    let file = dir.appendingPathComponent("fixture.json")
    try Data(sample.utf8).write(to: file)
    try await session.syncStatistics(adult: true, input: .file(file), approved: true)
    let settings = try await session.chartSettings()
    XCTAssertEqual(settings.board(in: charts)?.id, work.id)
    let after = try await session.installedSites(library)
    XCTAssertEqual(after.filter { $0.search == true }.map(\.key), sites.filter { $0.search == true }.map(\.key))
    XCTAssertEqual(after.filter(\.accountStatus).map(\.key), sites.filter(\.accountStatus).map(\.key))
    await session.close()
  }
}
