import Foundation
import Testing
@testable import HomelabCore

@MainActor
struct DeploymentScreensTests {
    private func answer(_ body: String, status: Int = 200) -> ServerResponse {
        .init(statusCode: status, headers: [:], data: Data(body.utf8))
    }

    private func page(_ status: String) -> ServerResponse {
        answer("""
        {"wait":10,"runs":[{"id":"1","title":"Update","detail":"passed","tone":"positive","url":"https://example.org/1"}],
         "workflows":{"heading":"Workflows","summary":"1 available","rows":[
           {"title":"Update","detail":"All hosts","status":"\(status)","tone":"positive","active":false,
            "url":"https://example.org/1","action":{"label":"Run","path":"deployments/workflows/update.yml/start",
            "authorize":"Run Update","spoken":"Run Update now"}}]},
         "pulls":{"heading":"Pull requests","summary":"0 open","rows":[],
           "empty":{"title":"None","message":"None open.","symbol":"checkmark"}}}
        """)
    }

    @Test func postsAnActionAndShowsWhatChanged() async throws {
        let transport = FakeServerTransport(responses: [page("passed"), answer("", status: 204), page("queued")])
        let screens = DeploymentScreens(client: ScreenClient(transport: transport))
        await screens.refresh()
        let action = try #require(screens.page?.workflows.rows.first?.action)
        #expect(action.spokenLabel == "Run Update now")
        #expect(await screens.perform(action))
        #expect(screens.page?.workflows.rows.first?.status == "queued")
        #expect(screens.page?.delay == .seconds(10))
        #expect(!screens.isBusy(action))
        let sent = await transport.requests
        #expect(sent.map(\.httpMethod) == ["GET", "POST", "GET"])
        #expect(sent[1].url?.relativeString == "/deployments/workflows/update.yml/start")
    }

    @Test func keepsTheServersReasonForARefusal() async throws {
        let transport = FakeServerTransport(responses: [
            page("running"), answer(#"{"message":"This workflow is already running."}"#, status: 409),
        ])
        let screens = DeploymentScreens(client: ScreenClient(transport: transport))
        await screens.refresh()
        let action = try #require(screens.page?.workflows.rows.first?.action)
        #expect(await screens.perform(action) == false)
        #expect((screens.refusal as? ScreenFailure)?.message == "This workflow is already running.")
        screens.dismissRefusal()
        #expect(screens.refusal == nil)
    }

    @Test func asksForFaceIDFirst() async throws {
        let transport = FakeServerTransport(responses: [page("passed")])
        let screens = DeploymentScreens(client: ScreenClient(transport: transport), authorisation: Refusing())
        await screens.refresh()
        let action = try #require(screens.page?.workflows.rows.first?.action)
        #expect(await screens.perform(action) == false)
        #expect(screens.refusal == nil)
        #expect(await transport.requests.count == 1)
    }
}

private struct Refusing: WriteAuthorising {
    func authorise(reason: String) async -> Bool { reason != "Run Update" }
}
