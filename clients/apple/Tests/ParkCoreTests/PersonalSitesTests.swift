import XCTest
@testable import ParkCore

final class PersonalSitesTests: XCTestCase {
    func testPrivacyDeduplicationAndClear() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = PersonalSites(root:root)
        let date = Date(timeIntervalSince1970:1700045000)
        await store.configure(true)
        let key = await store.ticket()
        for _ in 0..<2 {
            try await store.record("a",seconds:12,ticket:key,date:date)
            try await store.record("a",work:"demo",ticket:key,date:date)
            try await store.record("a",work:"demo",download:true,ticket:key,date:date)
        }
        await store.configure(false)
        try await store.record("hidden",seconds:5,ticket:key,date:date)
        let hidden = try await store.rows(days:0)
        XCTAssertTrue(hidden.isEmpty)
        await store.configure(true)
        try await store.record("stale",seconds:5,ticket:key,date:date)
        let rows = try await store.rows(days:1,date:date)
        XCTAssertEqual(rows.map(\.values),[[1,24,1,1,1]])
        let reopened = PersonalSites(root:root)
        await reopened.configure(true)
        let prior = try await reopened.rows(days:1,previous:true,date:date.addingTimeInterval(86400))
        XCTAssertEqual(prior.first?.id,"a")
        try await store.clear()
        let empty = try await reopened.rows(days:0)
        XCTAssertTrue(empty.isEmpty)
    }
    func testStableTiesAndCapabilityWeights() {
        let rows = ["b","a"].map { SiteMetric(id:$0,values:[3,20,0,0,1],last:100) }
        let ranked = SiteMetric.ranked(rows,by:0,now:100,browser:["a","b"])
        XCTAssertEqual(ranked.map(\.rank),[1,1])
        XCTAssertEqual(ranked.map(\.id),["a","b"])
        XCTAssertEqual(ranked.first?.score,100)
        XCTAssertTrue(SiteMetric.ranked(rows,by:4,now:100,browser:[]).isEmpty)
    }
    func testPeriodStressAndIsolation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = PersonalSites(root:root)
        await store.configure(true)
        let key = await store.ticket()
        let now = Date()
        let start = Date()
        for i in 0..<1000 {
            let date = Calendar.current.date(byAdding:.day,value:-(i % 100),to:now)!
            try await store.record("demo-\(i)",seconds:5,ticket:key,date:date)
        }
        let query = Date()
        for n in [1,7,30,90,0] {
            let result = try await store.rows(days:n,date:now)
            XCTAssertEqual(result.count, n == 0 ? 1000 : 10*n)
            let sorted = SiteMetric.ranked(result,by:0,now:now.timeIntervalSince1970,browser:[])
            XCTAssertEqual(sorted.count,result.count)
        }
        let file = root.appendingPathComponent("PersonalSites/activity.sqlite")
        let size = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        print("Usage fixture write=\(query.timeIntervalSince(start)) query=\(Date().timeIntervalSince(query)) bytes=\(size)")
        try await store.clear()
        try await store.record("old",seconds:5,ticket:key)
        let empty = try await store.rows(days:0)
        XCTAssertTrue(empty.isEmpty)
    }

    func testRuntimeClassification() {
        let cases: [(SourceFailure, AppleReadOutcome)] = [
            (.LoginRequired,.login),(.AccessDenied,.blocked),(.NotFound,.notFound),
            (.FirewallBlocked,.blocked),(.ConfirmationRequired,.confirmation),
            (.Timeout,.timeout),(.Cancelled,.cancelled)
        ]
        for (error,outcome) in cases { XCTAssertEqual(AppleReadOutcome(error:error),outcome) }
    }
}
