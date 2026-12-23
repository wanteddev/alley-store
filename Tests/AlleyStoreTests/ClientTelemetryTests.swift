import AlleyShared
import Foundation
import Testing

@testable import AlleyStoreCore

@Suite("기기 머리글")
struct ClientIdentityTests {
    private func defaults() -> UserDefaults {
        let name = "alley-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test("기기 ID 는 처음 만든 것을 계속 쓴다")
    func keepsDeviceID() {
        let store = defaults()
        let first = ClientIdentity.deviceID(store)
        #expect(ClientIdentity.deviceID(store) == first)
        #expect(store.string(forKey: ClientIdentity.deviceKey) == first.uuidString)
    }

    @Test("깨진 값이면 새로 만든다")
    func replacesBrokenID() {
        let store = defaults()
        store.set("not-a-uuid", forKey: ClientIdentity.deviceKey)
        let created = ClientIdentity.deviceID(store)
        #expect(store.string(forKey: ClientIdentity.deviceKey) == created.uuidString)
    }

    @Test("백그라운드 확인이면 background 로 싣는다")
    func carriesMode() {
        let store = defaults()
        #expect(ClientIdentity.header(defaults: store, isBackground: true).mode == .background)
        #expect(ClientIdentity.header(defaults: store, isBackground: false).mode == .foreground)
    }

    @Test("서버로 가는 요청에 서버가 읽을 수 있는 머리글이 붙는다")
    func stampsRequests() throws {
        var client = StoreClient(server: URL(string: "https://store.example.com")!)
        client.identity = ClientIdentity.header(defaults: defaults(), isBackground: true)
        let request = client.makeRequest(URL(string: "https://store.example.com/api/v1/apps")!)
        let raw = try #require(request.value(forHTTPHeaderField: StoreClientHeader.name))
        #expect(StoreClientHeader(parsing: raw) == client.identity)
    }
}

@Suite("앞에 있을 때만 foreground")
struct ClientActivityTests {
    /// 창을 띄워둔 채 다른 앱을 쓰는 동안의 주기 확인이 "창을 연 기기" 로 잡히지 않게 한다.
    @Test("앱이 앞에 없으면 background 로 싣는다", arguments: [true, false])
    func followsActivity(_ isActive: Bool) throws {
        var client = StoreClient(server: URL(string: "https://store.example.com")!)
        client.identity = StoreClientHeader(deviceID: UUID(), build: "60", osVersion: "15.2", mode: .foreground)
        client.isInFront = { isActive }
        let request = client.makeRequest(URL(string: "https://store.example.com/api/v1/apps")!)
        let raw = try #require(request.value(forHTTPHeaderField: StoreClientHeader.name))
        #expect(StoreClientHeader(parsing: raw)?.mode == (isActive ? .foreground : .background))
    }

    @Test("백그라운드 프로세스는 앞에 있어도 background 다")
    func backgroundStaysBackground() throws {
        var client = StoreClient(server: URL(string: "https://store.example.com")!)
        client.identity = StoreClientHeader(deviceID: UUID(), build: "60", osVersion: "15.2", mode: .background)
        client.isInFront = { true }
        let raw = try #require(
            client.makeRequest(URL(string: "https://store.example.com/api/v1/apps")!)
                .value(forHTTPHeaderField: StoreClientHeader.name)
        )
        #expect(StoreClientHeader(parsing: raw)?.mode == .background)
    }

    /// 메뉴 막대에 상주하는 동안 패널을 열면 앱이 활성이 되지만 창은 없다 (ADR-0090).
    @Test("창이 없으면 활성이어도 앞에 있지 않다")
    func needsWindow() {
        #expect(ClientIdentity.isInFront(isActive: true, hasWindow: true))
        #expect(!ClientIdentity.isInFront(isActive: true, hasWindow: false))
        #expect(!ClientIdentity.isInFront(isActive: false, hasWindow: true))
        #expect(!ClientIdentity.isInFront(isActive: false, hasWindow: false))
    }

    @Test("이벤트 전송은 짧게 끊는다")
    func eventsTimeoutIsShort() {
        #expect(StoreClient.eventsTimeout <= 5)
    }
}

@Suite("행동 이벤트 보내기")
struct ClientEventsTests {
    /// 보낸 묶음을 모은다.
    private actor Sent {
        var batches: [[ClientEventDTO]] = []
        /// 보낼 때 그 Task 가 취소돼 있었는가. 취소된 Task 의 요청은 네트워크에 닿지 않는다.
        var cancelled: [Bool] = []
        func add(_ batch: [ClientEventDTO], cancelled isCancelled: Bool = false) {
            batches.append(batch)
            cancelled.append(isCancelled)
        }
    }

    @Test("send(now:) 는 쌓인 것과 함께 보내고 끝날 때까지 기다린다")
    func sendsNow() async {
        let sent = Sent()
        let events = ClientEvents(delay: .seconds(60)) { await sent.add($0) }
        await events.send(now: .notificationShown(.updates), .notificationTapped(.updates))
        #expect(await sent.batches == [[.notificationShown(.updates), .notificationTapped(.updates)]])
    }

    @Test("record 는 잠깐 모았다가 한 번에 보낸다")
    func batchesRecords() async throws {
        let sent = Sent()
        let events = ClientEvents(delay: .milliseconds(100)) { batch in
            await sent.add(batch, cancelled: Task.isCancelled)
        }
        let app = UUID()
        events.record(.appViewed(app))
        events.record(.signedIn)
        try await Task.sleep(for: .milliseconds(600))
        let batches = await sent.batches
        #expect(batches.count == 1)
        #expect(Set(batches.first?.map(\.kind) ?? []) == [.appViewed, .signedIn])
        // 타이머가 보내는 묶음은 취소되지 않은 채로 나가야 한다.
        #expect(await sent.cancelled == [false])
    }

    @Test("서버 상한을 넘으면 나눠 보낸다")
    func splitsLargeBatches() async {
        let sent = Sent()
        let events = ClientEvents(delay: .seconds(60)) { await sent.add($0) }
        for _ in 0..<(ClientEventsRequest.maximumEvents + 4) { events.record(.signedIn) }
        // record 의 Task 가 쌓을 틈을 준다.
        try? await Task.sleep(for: .milliseconds(200))
        await events.send(now: .signedIn)
        #expect(await sent.batches.map(\.count) == [ClientEventsRequest.maximumEvents, 5])
    }
}
