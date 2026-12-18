@testable import ExtrasJSON
import XCTest

class StringMembersTests: XCTestCase {
    func members(_ document: String) throws -> [[String: String]] {
        try JSONParser().stringMembers(named: ["name", "note"], in: Array(document.utf8)).map { object in
            object.mapValues { String(decoding: $0, as: UTF8.self) }
        }
    }

    func testAnObjectsNamedStringMembersAreReadWithTheirEscapesResolved() throws {
        let document = #"{"name":"a\"b\\c\nd\u00e9\ud83d\ude00","other":{"name":"x"},"count":12,"note":"","list":[1,2.5]}"#
        XCTAssertEqual(try members(document), [["name": "a\"b\\c\nd\u{e9}\u{1F600}", "note": ""]])
    }

    func testEachObjectOfAnArrayHasItsOwnEntryAndOtherElementsAnEmptyOne() throws {
        let document = #" [ {"name":"first"} , 3 , "text", {"note":"second","name":7} ] "#
        XCTAssertEqual(try members(document), [["name": "first"], [:], [:], ["note": "second"]])
        XCTAssertEqual(try members("[]"), [])
        XCTAssertEqual(try members("[ ]"), [])
    }

    func testTheLastOfMembersWithTheSameNameWins() throws {
        XCTAssertEqual(try members(#"{"name":"first","name":"second"}"#), [["name": "second"]])
        XCTAssertEqual(try members(#"{"name":"first","name":null}"#), [[:]])
    }

    func testANumberEndingAMemberOrElementIsRead() throws {
        XCTAssertEqual(try members(#"{"count":12}"#), [[:]])
        XCTAssertEqual(try members(#"{"count":12 ,"name":"a"}"#), [["name": "a"]])
        XCTAssertEqual(try members("[1,2]"), [[:], [:]])
    }

    func testWhatParseRefusesIsRefused() {
        for document in [
            "", "{", #"{"name":"a""#, #"{"name":"a"} x"#, #"{"name":"a\q"}"#, "{\"name\":\"a\nb\"}",
            #"{"name" "a"}"#, #"{"name":"a",}"#, "[{}", "[1,]", #"{"name":"a"}}"#, #"{"name":"\uD801\uDC"#,
        ] {
            XCTAssertThrowsError(try members(document), document)
            XCTAssertThrowsError(try JSONParser().parse(bytes: Array(document.utf8)), document)
        }
    }

    func testADocumentThatIsNeitherAnObjectNorAnArrayIsRefused() {
        for document in ["1", #""name""#, "null"] {
            XCTAssertThrowsError(try members(document), document)
        }
    }
}
