import SQLite3
import XCTest
@testable import ParkCore

final class RoundTwoTests: XCTestCase {
    func testLateCallbacksAndBatchInvalidation() {
        var attempts = TransferAttempts()
        for i in 0..<128 {
            let id = LibraryWorkID(source:"demo",work:String(i))
            let a = UUID(), b = UUID()
            attempts[id] = a
            attempts[id] = nil
            attempts[id] = b
            XCTAssertFalse(attempts.accepts(id,a))
            XCTAssertTrue(attempts.accepts(id,b))
        }
        attempts.removeAll()
        for i in 0..<128 { XCTAssertNil(attempts[LibraryWorkID(source:"demo",work:String(i))]) }
    }
    func testWindowOrdering() async {
        let store = PersonalSites(), a = UUID(), b = UUID()
        await store.window(a,revision:1,active:true,restricted:false)
        let original = await store.ticket()
        XCTAssertNotNil(original)
        await store.window(b,revision:2,active:false,restricted:false)
        await store.window(b,revision:1,active:false,restricted:true)
        let same = await store.ticket()
        XCTAssertEqual(original,same)
        await store.window(b,revision:3,active:false,restricted:true)
        let hidden = await store.ticket()
        XCTAssertNil(hidden)
        await store.window(b,revision:4,active:false,restricted:false)
        let restored = await store.ticket()
        XCTAssertNotEqual(original,restored)
    }
}

extension RoundTwoTests {
    func testMidnightTimerLagAndSeparateVisitClock() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = PersonalSites(root:root)
        await store.configure(true)
        let midnight = Calendar.current.startOfDay(for:Date())
        try await store.interval("demo",elapsed:95,end:midnight.addingTimeInterval(15),first:true)
        let key = await store.ticket()
        try await store.record("demo",work:"a",ticket:key,date:midnight.addingTimeInterval(89))
        try await store.interval("demo",elapsed:10,end:midnight.addingTimeInterval(100),first:true)
        let all = try await store.rows(days:0)
        XCTAssertEqual(all.first?.values,[2,105,1,0,2])
        let today = try await store.rows(days:1)
        XCTAssertEqual(today.first?.values[1],25)
    }
    func testHeatAndMissingCapability() {
        let rows = [SiteMetric(id:"a",values:[100,3600,2,0,7],last:900),
                    SiteMetric(id:"b",values:[1,4,0,1,1],last:1000)]
        XCTAssertEqual(SiteMetric.ranked(rows,by:5,now:1000,browser:[]).first?.id,"a")
        XCTAssertEqual(SiteMetric.ranked(rows,by:0,now:900,browser:[],noDownloads:["a"]).first?.score,100)
    }
}

extension RoundTwoTests {
    func testDenseHistory() async throws {
        for days in [100,365] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:root) }
            let store = PersonalSites(root:root)
            await store.configure(true)
            try await store.clear()
            let url = root.appendingPathComponent("PersonalSites/activity.sqlite")
            var db: OpaquePointer?
            XCTAssertEqual(sqlite3_open(url.path,&db),SQLITE_OK)
            defer { sqlite3_close(db) }
            let start = Date()
            let base = Int(Calendar.current.startOfDay(for:start).timeIntervalSince1970)
            let sql = """
            WITH RECURSIVE sites(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM sites WHERE n<1000),
            days(d) AS (VALUES(0) UNION ALL SELECT d+1 FROM days WHERE d<\(days-1))
            INSERT INTO usage SELECT \(base)-86400*d,'demo-'||n,1,60,1,1,\(base)-86400*d FROM sites CROSS JOIN days;
            """
            XCTAssertEqual(sqlite3_exec(db,sql,nil,nil,nil),SQLITE_OK)
            let q=Date()
            let rows = try await store.rows(days:0,date:start)
            let sort=Date()
            let output = SiteMetric.ranked(rows,by:0,now:start.timeIntervalSince1970,browser:[])
            let end=Date()
            XCTAssertEqual(output.count,1000)
            XCTAssertTrue(output.allSatisfy { $0.values[0] == Double(days) })
            let bytes=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
            print("dense",days,"write",q.timeIntervalSince(start),"read",sort.timeIntervalSince(q),"sort",end.timeIntervalSince(sort),"size",bytes)
            let key = await store.ticket()
            try await withThrowingTaskGroup(of:Void.self) { group in
                for i in 0..<100 {
                    group.addTask {
                        try await store.record("dup",work:String(i%10),ticket:key)
                        _ = try await store.rows(days:1)
                    }
                }
                try await group.waitForAll()
            }
            let counts = try await store.rows(days:1)
            XCTAssertEqual(counts.first(where:{$0.id=="dup"})?.values[2],10)
            try await store.clear()
            try await store.clear()
        }
    }
}

extension RoundTwoTests {
    func testHomeRecovery() {
        XCTAssertEqual(HomePolicy.order("ldrhf").joined(),"ldrhfu")
        XCTAssertEqual(HomePolicy.order("???").joined(),"dhurlf")
        XCTAssertEqual(HomePolicy.order("ddrhf").count,6)
        func status(_ loaded:Bool,_ enabled:Int,_ matches:Int,_ failed:Bool=false,_ offline:Bool=false,_ hidden:Bool=false)->HomePolicy.State {
            HomePolicy.state(started:true,loaded:loaded,enabled:enabled,matching:matches,failed:failed,offline:offline,hidden:hidden)
        }
        XCTAssertEqual(status(false,0,0),.loading)
        XCTAssertEqual(status(true,0,0),.unavailable)
        XCTAssertEqual(status(true,4,0),.noMatch)
        XCTAssertEqual(status(true,4,1,true),.partial)
        XCTAssertEqual(status(true,4,1,true,true),.cached)
        XCTAssertEqual(status(true,0,0,true,true),.offline)
        XCTAssertEqual(status(true,0,0,true),.failed)
        XCTAssertEqual(status(true,4,1,false,false,true),.hidden)
        XCTAssertEqual(status(true,4,1),.ready)
    }
}
