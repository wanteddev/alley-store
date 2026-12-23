import AlleyShared
import Foundation
import OSLog

/// 행동 이벤트를 서버에 남긴다 (ADR-0089).
///
/// **지표가 기능을 막으면 안 된다.** 모든 실패를 조용히 버린다. 다시 보내지도 않는다.
/// 몇 건 빠지는 것보다 재시도가 쌓여 요청이 늘어나는 쪽이 더 나쁘다.
///
/// 창이 떠 있는 동안에는 `record(_:)` 로 쌓아두고 잠깐 뒤 한 번에 보낸다. 상세를
/// 여러 개 넘겨볼 때 하나마다 요청이 나가지 않게 한다. 곧 끝나는 프로세스(백그라운드
/// 확인)는 `send(now:)` 를 기다린 뒤 끝내야 한다. 기다리지 않으면 보내기 전에 죽는다.
///
/// 서버 주소와 토큰은 보낼 때마다 저장된 것을 읽는다. 로그인하지 않았으면 토큰 없이
/// 보낸다. 로그인이 풀린 사람의 행동도 세야 하기 때문이다.
actor ClientEvents {
    static let shared = ClientEvents()

    /// 쌓인 것을 보내기까지 기다리는 시간.
    static let batchDelay: Duration = .seconds(5)
    /// 보내지 못하고 쌓아둘 수 있는 상한. 넘치면 오래된 것부터 버린다.
    static let pendingLimit = 200

    typealias Sender = @Sendable ([ClientEventDTO]) async -> Void

    private let sender: Sender
    private let delay: Duration
    private var pending: [ClientEventDTO] = []
    private var scheduled: Task<Void, Never>?

    init(delay: Duration = ClientEvents.batchDelay, sender: @escaping Sender = ClientEvents.post) {
        self.delay = delay
        self.sender = sender
    }

    /// 쌓아두고 잠깐 뒤 보낸다. 기다리지 않는다.
    nonisolated func record(_ event: ClientEventDTO) {
        Task { await self.enqueue(event) }
    }

    /// 쌓인 것과 함께 지금 보내고 끝날 때까지 기다린다.
    func send(now events: ClientEventDTO...) async {
        append(events)
        await flush()
    }

    /// 쌓인 것을 지금 보낸다.
    func flush() async {
        scheduled?.cancel()
        scheduled = nil
        while !pending.isEmpty {
            let batch = Array(pending.prefix(ClientEventsRequest.maximumEvents))
            pending.removeFirst(batch.count)
            await sender(batch)
        }
    }

    private func enqueue(_ event: ClientEventDTO) {
        append([event])
        guard scheduled == nil else { return }
        let delay = delay
        scheduled = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.fire()
        }
    }

    /// 타이머가 깨어났다. **보내기 전에 `scheduled` 부터 비운다.** 그대로 두면 `flush()`
    /// 가 지금 도는 이 타이머 Task 를 취소하고, 취소된 Task 안의 요청은 네트워크에
    /// 닿기 전에 끝나 그 묶음이 버려진다. 보내는 중에 `send(now:)` 가 와도 마찬가지다.
    private func fire() async {
        scheduled = nil
        await flush()
    }

    private func append(_ events: [ClientEventDTO]) {
        pending.append(contentsOf: events)
        if pending.count > Self.pendingLimit {
            pending.removeFirst(pending.count - Self.pendingLimit)
        }
    }

    /// 저장된 서버로 보낸다. 서버를 모르면 버린다.
    @Sendable
    static func post(_ events: [ClientEventDTO]) async {
        let credentials = Credentials()
        guard let server = BuiltInServer.url ?? credentials.serverURL else { return }
        var client = StoreClient(server: server)
        client.token = credentials.token(for: server)
        do {
            try await client.sendEvents(events)
        } catch {
            log.debug("이벤트를 보내지 못해 버립니다 [\(error.localizedDescription, privacy: .public)]")
        }
    }

    private static let log = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "alley-store",
        category: "client-events"
    )
}
