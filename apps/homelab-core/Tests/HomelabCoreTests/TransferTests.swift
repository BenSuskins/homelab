import Foundation
import Testing
@testable import HomelabCore

struct TransferTests {
    @Test func transferQualityAndETA() throws {
        let request = try JSONDecoder().decode(SeerrRequest.self, from: Data("""
        {"id":1,"status":2,"is4k":true,"media":{"status":5,"status4k":3,
         "downloadStatus":[{"status":"completed","size":20,"sizeLeft":0}],
         "downloadStatus4k":[{"status":"downloading","size":200,"sizeLeft":50,"timeLeft":"00:03:20"}]}}
        """.utf8))
        #expect(request.transfer?.label == "Downloading · 75% · 00:03:20 left")
        #expect(SeerrRequest.summary([request]) == "1 downloading")
    }

    @Test func seasonPacks() throws {
        let request = try JSONDecoder().decode(SeerrRequest.self, from: Data("""
        {"id":2,"status":2,"seasons":[{"seasonNumber":2}],"media":{"status":4,"downloadStatus":[
          {"episode":{"seasonNumber":1},"size":900,"sizeLeft":0},
          {"episode":{"seasonNumber":2},"downloadId":"a","status":"downloading","size":300,"sizeLeft":100,"timeLeft":"00:01:15"},
          {"episode":{"seasonNumber":2},"downloadId":"a","status":"downloading","size":300,"sizeLeft":100},
          {"episode":{"seasonNumber":2},"downloadId":"b","status":"queued","size":100,"sizeLeft":100}
        ]}}
        """.utf8))
        #expect(request.transfer?.label == "Downloading · 50%")
    }

    @Test func incompleteTransfers() throws {
        let requests = try JSONDecoder().decode([SeerrRequest].self, from: Data("""
        [{"id":1,"status":2,"media":{"downloadStatus":[{"status":"paused","size":0,"sizeLeft":0}]}},
         {"id":2,"status":2,"media":{"downloadStatus":[{"status":"failed","size":10,"sizeLeft":11}]}},
         {"id":3,"status":2,"media":{"status":5,"downloadStatus":[{"status":"downloading"}]}},
         {"id":4,"status":2,"is4k":true,"media":{"downloadStatus":[{"status":"downloading"}]}},
         {"id":5,"status":1,"media":{"downloadStatus":[{"status":"failed"}]}}]
        """.utf8))
        #expect(requests.compactMap { $0.transfer?.label } == ["Paused", "Download failed"])
        #expect(requests.filter(SeerrRequestStatusFilter.issues.includes).map(\.id) == [2])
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
