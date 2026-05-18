import XCTest
@testable import TmuxMobile

final class DirectShellTests: XCTestCase {
    func testIdentifiable() {
        let a = DirectShell(id: UUID(), name: "shell", initialCwd: nil)
        XCTAssertEqual(a.id, a.id)
    }

    func testHashableUsableInSet() {
        let id1 = UUID(), id2 = UUID()
        let set: Set<DirectShell> = [
            DirectShell(id: id1, name: "a", initialCwd: nil),
            DirectShell(id: id2, name: "b", initialCwd: "/tmp"),
            DirectShell(id: id1, name: "a", initialCwd: nil),
        ]
        XCTAssertEqual(set.count, 2)
    }

    func testNameMutable() {
        var s = DirectShell(id: UUID(), name: "old", initialCwd: nil)
        s.name = "new"
        XCTAssertEqual(s.name, "new")
    }

    func testInitialCwdOptional() {
        let none = DirectShell(id: UUID(), name: "a", initialCwd: nil)
        let some = DirectShell(id: UUID(), name: "b", initialCwd: "/home/me")
        XCTAssertNil(none.initialCwd)
        XCTAssertEqual(some.initialCwd, "/home/me")
    }
}
