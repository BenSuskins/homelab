import Foundation
import Testing
@testable import HomelabCore

struct TransferTests {
    @Test func displaysServerProgress() throws {
        let data = Data("""
        {"id":1,"status":2,"category":"issue",
         "transfer":{"stage":"Downloading","fraction":0.5,"remaining":"01:02:03"}}
        """.utf8)
        let request = try JSONDecoder().decode(SeerrRequest.self, from: data)
        #expect(request.transfer?.label == "Downloading · 50% · 01:02:03 left")
        #expect(request.needsAttention)
    }
}

extension TransferTests {
    @Test func refreshedSelectionReplacesOnlyMatchingID() throws {
        let rows = try JSONDecoder().decode([SeerrRequest].self, from: Data("""
        [{"id":1,"status":2,"seasons":[{"seasonNumber":1}]},
         {"id":2,"status":2,"is4k":true,"seasons":[{"seasonNumber":2}]},
         {"id":1,"status":2,"seasons":[{"seasonNumber":3}]}]
        """.utf8))
        for original in [nil, rows.first] {
            let result = SeerrRequest.forTitle(refreshed: rows.last, original: original, related: rows)
            #expect(result == [rows[2], rows[1]])
        }
    }
}
