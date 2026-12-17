import Foundation
import XCTest
@testable import ParkCore

final class RootNavigationTests: XCTestCase {
    func testLegacyOnceAndUnknown() {
        let layout = RootLayout.standard
        for (old, root) in [RootID.home,.library,.downloads,.me].enumerated() {
            XCTAssertEqual(layout.initial(scene:"",legacy:old,privateMode:false),root)
            XCTAssertEqual(layout.initial(scene:root.rawValue,legacy:99,privateMode:false),root)
        }
        XCTAssertEqual(layout.initial(scene:"",legacy:-1,privateMode:false),.home)
        XCTAssertEqual(layout.initial(scene:"future",legacy:1,privateMode:false),.home)
        XCTAssertEqual(layout.roots,[.home,.discover,.library,.downloads,.me])
    }

    func testCustomLengthsAndCorruption() throws {
        for count in 3...5 {
            let value=RootLayout(Array([RootID.browser,.charts,.search,.later,.sites].prefix(count)),start:.search)
            XCTAssertEqual(RootLayout.read(try value.encoded()),value)
        }
        for invalid in [RootLayout([.home,.home,.me]),RootLayout([.home,.library]),
                        RootLayout(Array(RootID.allCases)),RootLayout([.library,.me,.search])] {
            XCTAssertThrowsError(try invalid.encoded())
            XCTAssertEqual(RootLayout.read(try JSONEncoder().encode(invalid)),.standard)
        }
        for broken in ["", "{}", "bad", #"{"version":1,"roots":["home","unknown","search"],"start":"home"}"#,
                        #"{"version":2,"roots":["me","sites","search"],"start":"me"}"#] {
            XCTAssertEqual(RootLayout.read(Data(broken.utf8)),.standard)
        }
    }

    func testWindowReorderAndRemoval() {
        let initial = RootLayout([.search,.sites,.home],start:.sites)
        var a = initial.resolve(.search,privateMode:false)
        let b = initial.resolve(.home,privateMode:false)
        XCTAssertNotEqual(a,b)
        var next = initial
        next.roots.reverse()
        XCTAssertEqual(next.resolve(a,privateMode:false),a)
        next.roots[2] = .browser
        a = next.resolve(a,privateMode:false)
        XCTAssertEqual(a,.sites)
        XCTAssertEqual(next.resolve(b,privateMode:false),b)
        XCTAssertFalse(next.roots.contains(.me))
        for privacy in [false,true] {
            let directory = next.directory(privateMode:privacy)
            XCTAssertTrue(directory.contains(.me))
            XCTAssertEqual(directory.contains(.siteRank),!privacy)
            XCTAssertEqual(directory.contains(.history),!privacy)
            XCTAssertEqual(directory.contains(.later),!privacy)
        }
    }

    func testPersonalOnlySubstitutionDoesNotPersist() throws {
        let layout=RootLayout([.siteRank,.later,.history],start:.history)
        let saved=try layout.encoded()
        let safe=layout.visible(privateMode:true)
        XCTAssertEqual(safe,[.home,.discover,.library])
        XCTAssertEqual(layout.resolve(.siteRank,privateMode:true),.home)
        XCTAssertEqual(layout.visible(privateMode:false),layout.roots)
        XCTAssertEqual(RootLayout.read(saved),layout)
        let mixed=RootLayout([.siteRank,.search,.sites],start:.search)
        XCTAssertEqual(mixed.resolve(.siteRank,privateMode:true),.search)
        XCTAssertEqual(mixed.resolve(.search,privateMode:false),.search)
    }

    func testCancelSaveRelaunchReset() throws {
        let name=UUID().uuidString
        let store=try XCTUnwrap(UserDefaults(suiteName:name))
        defer { store.removePersistentDomain(forName:name) }
        store.set("dhurlf",forKey:"park.blocks")
        store.set(1,forKey:"park.section")
        let before=RootLayout.standard
        var draft=before
        draft.roots.removeFirst()
        draft.start = .downloads
        XCTAssertNil(store.data(forKey:RootLayout.key))
        XCTAssertEqual(before,.standard)
        try draft.save(in:store)
        let restored = RootLayout.read(try XCTUnwrap(UserDefaults(suiteName:name)?.data(forKey:RootLayout.key)))
        XCTAssertEqual(restored.initial(scene:"",legacy:-1,privateMode:false),.downloads)
        try RootLayout.standard.save(in:store)
        XCTAssertEqual(store.string(forKey:"park.blocks"),"dhurlf")
        XCTAssertEqual(store.integer(forKey:"park.section"),1)
    }

    func testHiddenLibraryNotificationDoesNotChangeLayout() {
        let layout=RootLayout([.home,.sites,.browser])
        XCTAssertEqual(layout.noticeTarget(libraryBusy:false),.temporary)
        XCTAssertEqual(layout.roots,[.home,.sites,.browser])
        XCTAssertEqual(RootLayout.standard.noticeTarget(libraryBusy:true),.temporary)
        XCTAssertEqual(RootLayout.standard.noticeTarget(libraryBusy:false),.library)
    }

    func testDraftReplacementMovesStartupAndBounds() throws {
        var layout=RootLayout.standard
        layout.replace(.home,with:.search)
        XCTAssertEqual(layout.start,.search)
        layout.replace(.search,with:.library)
        layout.add(.history)
        XCTAssertEqual(layout.roots.count,5)
        layout.hide(.search)
        XCTAssertEqual(layout.start,.discover)
        layout.hide(.me)
        layout.hide(.discover)
        XCTAssertEqual(layout.roots.count,3)
        layout.add(.browser)
        XCTAssertEqual(layout.roots.count,4)
        XCTAssertTrue(layout.valid)
        let name=UUID().uuidString
        let store=try XCTUnwrap(UserDefaults(suiteName:name))
        defer { store.removePersistentDomain(forName:name) }
        try layout.save(in:store)
        let before=store.data(forKey:RootLayout.key)
        layout.roots=[]
        XCTAssertThrowsError(try layout.save(in:store))
        XCTAssertEqual(before,store.data(forKey:RootLayout.key))
    }

    func testNotificationGate() {
        for bits in 0..<32 {
            let allow=RootLayout.permitsNotice(adult:bits&1 != 0,onboarded:bits&2 != 0,locked:bits&4 != 0,
                                               obscured:bits&8 != 0,privateMode:bits&16 != 0)
            XCTAssertEqual(allow,bits==3)
        }
    }
}

final class NavigationExperienceTests: XCTestCase {
    func testAutomaticAndNarrowLayouts() {
        let layout = ShortcutLayout()
        XCTAssertEqual((2...10).map { layout.gridCount(items:$0,capacity:5) }, [2,3,4,5,3,4,4,3,5])
        XCTAssertEqual(layout.gridCount(items:5,capacity:4),3)
        XCTAssertEqual(layout.gridCount(items:5,capacity:2),2)
        XCTAssertEqual(layout.gridCount(items:0,capacity:0),1)
        for n in 1...10 {
            for width in 1...5 {
                XCTAssertTrue((1...min(n,width)).contains(layout.gridCount(items:n,capacity:width)))
            }
        }
    }

    func testLegacyExplicitShortcutOrderSurvives() throws {
        for value in [0,2,3,4,5] {
            var custom = ShortcutLayout()
            custom.columns = value
            custom.order.reverse()
            custom.hidden.insert(custom.order[0])
            let data = try JSONEncoder().encode(custom)
            struct Build96: Decodable { let columns:Int; let order:[String]; let hidden:Set<String> }
            let old = try JSONDecoder().decode(Build96.self,from:data)
            XCTAssertTrue((2...5).contains(old.columns))
            XCTAssertEqual(old.hidden,custom.hidden)
            XCTAssertEqual(old.order,custom.order)
            let saved = ShortcutLayout.read(data)
            XCTAssertEqual(saved.order,custom.order)
            XCTAssertEqual(saved.hidden,custom.hidden)
            XCTAssertEqual(saved.columns,value)
            XCTAssertEqual(saved.gridCount(items:5,capacity:5),value == 0 ? 5 : value)
        }
        var invalid = ShortcutLayout()
        invalid.columns = 1
        XCTAssertEqual(ShortcutLayout.read(try JSONEncoder().encode(invalid)).columns,0)
    }

    func testDensityAndAccessibility() {
        XCTAssertNotEqual(ParkDensity.key,RootLayout.key)
        XCTAssertNil(ParkDensity(rawValue:"unknown"))
        XCTAssertEqual(ParkDensity.standard.adjustment(accessibility:false),0)
        XCTAssertLessThan(ParkDensity.compact.adjustment(accessibility:false),0)
        XCTAssertEqual(ParkDensity.compact.adjustment(accessibility:true),0)
        XCTAssertGreaterThan(ParkDensity.roomy.adjustment(accessibility:true),0)
    }

    func testSubscriptionCoalescingAndOwnership() {
        var queue = SubscriptionInbox()
        queue.enqueue(scene:"left",now:1)
        queue.enqueue(scene:"right",now:2)
        queue.enqueue(scene:"left",now:3)
        XCTAssertFalse(queue.take(scene:"other",now:4))
        XCTAssertTrue(queue.take(scene:"left",now:5))
        XCTAssertFalse(queue.take(scene:"left",now:6))
        XCTAssertTrue(queue.take(scene:"right",now:7))
        XCTAssertTrue(queue.isEmpty)
        queue.enqueue(scene:nil,now:8)
        XCTAssertTrue(queue.take(scene:"right",now:9))
        XCTAssertFalse(queue.take(scene:"left",now:9))
    }

    func testSubscriptionExpiryAndPrivacyClear() {
        var queue = SubscriptionInbox()
        queue.enqueue(scene:"one",now:10)
        XCTAssertFalse(queue.take(scene:"one",now:131))
        XCTAssertTrue(queue.isEmpty)
        queue.enqueue(scene:nil,now:135)
        queue = SubscriptionInbox()
        XCTAssertFalse(queue.take(scene:"one",now:136))
    }

    func testHiddenNavigationIsBounded() {
        var trail = DirectoryTrail()
        for _ in 0..<20 {
            trail.visit(.library)
            trail.visit(.later)
            trail.visit(.downloads)
            XCTAssertEqual(trail.path,[.library,.later,.downloads])
            XCTAssertEqual(trail.back(),.downloads)
            XCTAssertEqual(trail.current,.later)
        }
        XCTAssertEqual(trail.back(),.later)
        XCTAssertEqual(trail.current,.library)
        XCTAssertEqual(trail.back(),.library)
        XCTAssertNil(trail.current)
    }

    func testPrivateRelaunchAndEdit() throws {
        var layout = RootLayout([.siteRank,.history,.later],start:.siteRank)
        let data = try layout.encoded()
        for _ in 0..<5 {
            layout = RootLayout.read(data)
            XCTAssertEqual(layout.initial(scene:"siteRank",legacy:1,privateMode:true),.home)
            XCTAssertEqual(layout.roots,[.siteRank,.history,.later])
            XCTAssertEqual(layout.start,.siteRank)
        }
        layout.replace(.history,with:.search)
        XCTAssertEqual(layout.visible(privateMode:true),[.search,.home,.discover])
        XCTAssertEqual(RootLayout.read(try layout.encoded()).roots,[.siteRank,.search,.later])
    }

    func testLockPromptIsSingleUseUntilAuthentication() {
        var lock = LibraryLockState()
        lock.load(enabled:true)
        XCTAssertTrue(lock.takeAutomaticPrompt())
        XCTAssertFalse(lock.takeAutomaticPrompt())
        XCTAssertTrue(lock.locked)
        lock.authenticated()
        lock.leave(at:4)
        lock.resume(at:8,grace:5)
        XCTAssertFalse(lock.locked)
        lock.leave(at:10)
        lock.resume(at:15,grace:5)
        XCTAssertTrue(lock.locked)
    }
}

extension NavigationExperienceTests {
    func testRestoringDoesNotWriteStaleHistory() {
        for same in [true,false] {
            XCTAssertFalse(ReaderVisit.shouldRecord(moved:false, first:true, restored:true, explicit:false, sameChapter:same, privateMode:false))
            XCTAssertTrue(ReaderVisit.shouldRecord(moved:true, first:false, restored:true, explicit:false, sameChapter:same, privateMode:false))
            XCTAssertTrue(ReaderVisit.shouldRecord(moved:false, first:true, restored:false, explicit:true, sameChapter:same, privateMode:false))
            XCTAssertFalse(ReaderVisit.shouldRecord(moved:true, first:false, restored:false, explicit:true, sameChapter:same, privateMode:true))
        }
    }
}

extension NavigationExperienceTests {
    func testUnsupportedRootsUseTemporaryPlatformFallback() {
        let old = RootLayout([.browser,.siteRank,.me],start:.siteRank)
        let supported = RootID.allCases.filter { $0 != .siteRank && $0 != .browser }
        let desktop = old.supportedLayout(supported)
        XCTAssertTrue(desktop.valid)
        XCTAssertEqual(desktop.roots,[.home,.discover,.me])
        XCTAssertEqual(desktop.start,.discover)
        XCTAssertEqual(old.supportedLayout(RootID.allCases),old)
    }
}
