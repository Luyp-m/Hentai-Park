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
