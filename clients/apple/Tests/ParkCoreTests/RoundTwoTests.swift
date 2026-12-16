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
