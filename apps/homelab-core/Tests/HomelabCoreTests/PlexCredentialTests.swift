import Testing
@testable import HomelabCore

private actor FailingPlexTokens: TokenStoring {
    var stored: String?
    var failSave = false
    var failClear = false

    init(token: String? = nil, failSave: Bool = false, failClear: Bool = false) {
        stored = token
        self.failSave = failSave
        self.failClear = failClear
    }

    func token() async -> String? { stored }
    func save(_ token: String) async throws {
        if failSave { throw StorageFailure.failed }
        stored = token
    }
    func clear() async throws {
        if failClear { throw StorageFailure.failed }
        stored = nil
    }
    func allowClear() { failClear = false }

    enum StorageFailure: Error { case failed }
}

@Suite("Plex credential")
@MainActor
struct PlexCredentialTests {
    @Test("keeps the current token and warns when saving fails")
    func saveFailure() async {
        let credential = PlexCredential(store: FailingPlexTokens(failSave: true))
        await credential.save("token")
        #expect(credential.token == "token")
        #expect(credential.warning == .saveFailed)
    }

    @Test("clears the local token and allows retry when storage removal fails")
    func clearFailure() async {
        let store = FailingPlexTokens(token: "token", failClear: true)
        let credential = PlexCredential(store: store)
        credential.restore("token")
        await credential.clear()
        #expect(credential.token == nil)
        #expect(credential.warning == .clearFailed)
        #expect(await store.token() == "token")
        await store.allowClear()
        await credential.retryClear()
        #expect(await store.token() == nil)
        #expect(credential.warning == nil)
    }
}
