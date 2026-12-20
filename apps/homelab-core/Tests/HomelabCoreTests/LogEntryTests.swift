import Foundation
import Testing
@testable import HomelabCore

struct LogEntryTests {
    @Test func readsServerEntry() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let data = Data(#"{"timestamp":123,"line":"level=error msg=failed","labels":{"host":"lab","container":"web"}}"#.utf8)
        let entry = try decoder.decode(LokiLogEntry.self, from: data)
        #expect(entry.timestamp.timeIntervalSince1970 == 123)
        #expect(entry.host == "lab")
        #expect(entry.container == "web")
        #expect(entry.level == .error)
    }

    @Test func preservesLiteralPlus() {
        let query = QueryEncoding.encoded([URLQueryItem(name: "search", value: "a+b&c")])
        #expect(query.first?.value == "a%2Bb%26c")
    }
}
