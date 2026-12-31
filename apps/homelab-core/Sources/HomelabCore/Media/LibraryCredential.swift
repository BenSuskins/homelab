import Observation

@Observable @MainActor
public final class LibraryCredential {
    public enum Warning: Equatable {
        case saveFailed
        case clearFailed
    }

    private let store: any TokenStoring
    public private(set) var token: String?
    public private(set) var warning: Warning?

    public init(store: any TokenStoring) {
        self.store = store
    }

    public func restore(_ token: String?) {
        self.token = token
    }

    public func save(_ token: String) async {
        self.token = token
        do {
            try await store.save(token)
            warning = nil
        } catch {
            warning = .saveFailed
        }
    }

    public func clear() async {
        token = nil
        await retryClear()
    }

    public func retryClear() async {
        do {
            try await store.clear()
            warning = nil
        } catch {
            warning = .clearFailed
        }
    }
}
