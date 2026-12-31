import Testing
@testable import HomelabCore

struct QueryEncodingTests {
    @Test func preservesLiteralPlus() {
        #expect(QueryEncoding.escape("a+b&c") == "a%2Bb%26c")
    }
}
