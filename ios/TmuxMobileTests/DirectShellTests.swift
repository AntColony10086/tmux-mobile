import XCTest
@testable import TmuxMobile

final class DirectShellTests: XCTestCase {
    func testIdentifiableIdStable() {
        let id = UUID()
        let a = DirectShell(id: id, name: "shell", initialCwd: nil)
        XCTAssertEqual(a.id, id)
    }

    func testHashableDeduplicatesByAllFields() {
        // Synthesized Hashable on a struct hashes ALL stored properties.
        // Two values that share an id but differ in name/cwd are distinct
        // — this is correct (rows aren't identity-typed); the drawer
        // de-dups by `id` when it cares about identity.
        let id1 = UUID(), id2 = UUID()
        let set: Set<DirectShell> = [
            DirectShell(id: id1, name: "a", initialCwd: nil),
            DirectShell(id: id1, name: "different", initialCwd: nil),
            DirectShell(id: id2, name: "a", initialCwd: nil),
            DirectShell(id: id1, name: "a", initialCwd: nil),  // dup of #1
        ]
        XCTAssertEqual(set.count, 3)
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
