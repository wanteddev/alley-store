import AlleyShared
import Fluent
import Foundation
import SQLKit
import Testing
import VaporTesting

@testable import AlleyServer

/// 스토어 앱 기기 머리글과 행동 이벤트 (ADR-0089).

private extension HTTPHeaders {
    /// 스토어 앱처럼 기기 머리글을 싣는다. 토큰이 있으면 함께 싣는다.
    static func store(
        _ device: UUID,
        mode: StoreClientHeader.Mode = .foreground,
        build: String = "60",
        token: String? = nil
    ) -> HTTPHeaders {
        var headers = HTTPHeaders()
        if let token { headers.bearerAuthorization = .init(token: token) }
        headers.add(
            name: StoreClientHeader.name,
            value: StoreClientHeader(deviceID: device, build: build, osVersion: "15.2", mode: mode).value
        )
        return headers
    }
}

/// 기기 줄 하나를 읽은 것.
private struct ClientRow: Decodable {
    var user_id: UUID?
    var build: String
    var os_version: String
    var last_foreground_at: Date?
    var last_background_at: Date?
    var last_signed_in_at: Date?
    var last_signed_out_at: Date?
}

private struct DayRow: Decodable {
    var user_id: UUID?
    var foreground: Bool
    var background: Bool
    var signed_in: Bool
    var signed_out: Bool
}

private struct EventRow: Decodable {
    var device_id: UUID
    var user_id: UUID?
    var kind: String
    var notification: String?
    var app_id: UUID?
}

private extension Application {
    var sql: any SQLDatabase { db as! any SQLDatabase }

    func client(_ device: UUID) async throws -> ClientRow? {
        try await sql.raw("SELECT * FROM store_clients WHERE device_id = \(bind: device)")
            .first(decoding: ClientRow.self)
    }

    func days(_ device: UUID) async throws -> [DayRow] {
        try await sql.raw("SELECT * FROM store_client_days WHERE device_id = \(bind: device)")
            .all(decoding: DayRow.self)
    }

    func events() async throws -> [EventRow] {
        try await sql.raw("SELECT * FROM store_client_events ORDER BY kind").all(decoding: EventRow.self)
    }
}

@Suite("스토어 앱 기기 기록")
struct StoreClientTrackingTests {
    @Test("머리글이 있으면 기기를 남긴다")
    func recordsDevice() async throws {
        try await withMigratedApp { app in
            let device = UUID()
            try await app.testing().test(.GET, APIPath.meta, headers: .store(device)) {
                #expect($0.status == .ok)
            }

            let row = try #require(try await app.client(device))
            #expect(row.user_id == nil)
            #expect(row.build == "60")
            #expect(row.os_version == "15.2")
            #expect(row.last_foreground_at != nil)
            #expect(row.last_background_at == nil)
            // 로그인이 필요 없는 요청이라 인증 상태는 모른다.
            #expect(row.last_signed_in_at == nil)
            #expect(row.last_signed_out_at == nil)

            let days = try await app.days(device)
            #expect(days.count == 1)
            #expect(days.first?.foreground == true)
            #expect(days.first?.background == false)
        }
    }

    @Test("401 도 로그아웃으로 남긴다")
    func recordsUnauthorized() async throws {
        try await withMigratedApp { app in
            let device = UUID()
            try await app.testing().test(.GET, APIPath.apps, headers: .store(device, token: "expired")) {
                #expect($0.status == .unauthorized)
            }

            let row = try #require(try await app.client(device))
            #expect(row.last_signed_out_at != nil)
            #expect(row.last_signed_in_at == nil)
            #expect(try await app.days(device).first?.signed_out == true)
        }
    }

    @Test("인증되면 사람과 잇고, 로그아웃돼도 마지막 사람은 남는다")
    func linksPerson() async throws {
        try await withMigratedApp { app in
            let (user, token) = try await app.makeUser(email: "reader@example.com", role: .user)
            let device = UUID()

            try await app.testing().test(.GET, APIPath.apps, headers: .store(device, token: token)) {
                #expect($0.status == .ok)
            }
            var row = try #require(try await app.client(device))
            #expect(row.user_id == user.id)
            #expect(row.last_signed_in_at != nil)

            try await app.testing().test(.GET, APIPath.apps, headers: .store(device, token: "expired")) {
                #expect($0.status == .unauthorized)
            }
            row = try #require(try await app.client(device))
            #expect(row.user_id == user.id)
            #expect(row.last_signed_out_at != nil)

            // 같은 날은 한 줄에 모은다.
            let days = try await app.days(device)
            #expect(days.count == 1)
            #expect(days.first?.signed_in == true)
            #expect(days.first?.signed_out == true)
            #expect(days.first?.user_id == user.id)
        }
    }

    @Test("백그라운드 확인은 따로 남긴다")
    func recordsBackground() async throws {
        try await withMigratedApp { app in
            let (_, token) = try await app.makeUser(email: "reader@example.com", role: .user)
            let device = UUID()
            try await app.testing().test(
                .GET, APIPath.apps, headers: .store(device, mode: .background, token: token)
            ) { #expect($0.status == .ok) }

            let row = try #require(try await app.client(device))
            #expect(row.last_background_at != nil)
            #expect(row.last_foreground_at == nil)
            let day = try #require(try await app.days(device).first)
            #expect(day.background)
            #expect(!day.foreground)
        }
    }

    @Test("머리글이 어긋나면 아무것도 남기지 않는다", arguments: [
        "device=not-a-uuid; build=60; os=15.2; mode=foreground",
        "device=\(UUID().uuidString); build=60; os=15.2; mode=sideways",
        "device=\(UUID().uuidString); build=60; os=15 2; mode=foreground",
        String(repeating: "a", count: 300),
    ])
    func ignoresMalformedHeader(_ raw: String) async throws {
        try await withMigratedApp { app in
            var headers = HTTPHeaders()
            headers.add(name: StoreClientHeader.name, value: raw)
            try await app.testing().test(.GET, APIPath.meta, headers: headers) {
                // 요청은 그대로 간다.
                #expect($0.status == .ok)
            }
            let count = try await app.sql.raw("SELECT COUNT(*) AS n FROM store_clients").first()?
                .decode(column: "n", as: Int.self)
            #expect(count == 0)
        }
    }

    /// 꾸민 머리글로 아무 주소나 불러 표를 불리는 길을 좁힌다.
    @Test("API 밖의 경로와 404 는 남기지 않는다")
    func ignoresNonAPIAndNotFound() async throws {
        try await withMigratedApp { app in
            let device = UUID()
            try await app.testing().test(.GET, APIPath.health, headers: .store(device)) {
                #expect($0.status == .ok)
            }
            try await app.testing().test(.GET, "\(APIPath.apiRoot)/nothing-here", headers: .store(device)) {
                #expect($0.status == .notFound)
            }
            #expect(try await app.client(device) == nil)
        }
    }

    @Test("기록을 못 써도 요청은 그대로 가고, 그 기기는 잠깐 다시 쓰지 않는다")
    func writeFailureDoesNotBlock() async throws {
        try await withMigratedApp { app in
            let (_, token) = try await app.makeUser(email: "reader@example.com", role: .user)
            // 일별 표를 없애 쓰기가 실패하게 만든다. 되돌리기는 IF EXISTS 로 지운다.
            try await app.sql.raw("DROP TABLE store_client_days").run()
            let device = UUID()
            try await app.testing().test(.GET, APIPath.apps, headers: .store(device, token: token)) {
                #expect($0.status == .ok)
            }
            // 상태가 바뀌어도 `failureBackoff` 동안은 건너뛴다.
            let signedOut = StoreClientSighting(
                client: StoreClientHeader(deviceID: device, build: "60", osVersion: "15.2", mode: .foreground),
                userID: nil, auth: .signedOut
            )
            let day = StoreClientRecorder.dayLabel(Date(), timeZone: .current)
            #expect(!(await app.storeClientSightings.shouldWrite(signedOut, day: day, now: Date())))
            #expect(await app.storeClientSightings.shouldWrite(
                signedOut, day: day, now: Date().addingTimeInterval(StoreClientRecorder.failureBackoff + 1)
            ))
        }
    }

    @Test("기억이 차면 통째로 비우지 않고, 새 기기만 기억하지 않는다")
    func keepsMemoryWhenFull() async {
        let sightings = StoreClientSightings(capacity: 2)
        let now = Date()
        func sighting(_ id: UUID) -> StoreClientSighting {
            StoreClientSighting(
                client: StoreClientHeader(deviceID: id, build: "60", osVersion: "15.2", mode: .foreground),
                userID: nil, auth: .unknown
            )
        }
        let (a, b, c) = (UUID(), UUID(), UUID())
        #expect(await sightings.shouldWrite(sighting(a), day: "d", now: now))
        #expect(await sightings.shouldWrite(sighting(b), day: "d", now: now))
        // 새 기기는 쓰되 기억하지 않는다.
        #expect(await sightings.shouldWrite(sighting(c), day: "d", now: now))
        #expect(await sightings.count == 2)
        // 정상 기기의 기억은 남는다.
        #expect(!(await sightings.shouldWrite(sighting(a), day: "d", now: now.addingTimeInterval(1))))
        // 기한이 지난 것은 비워 새 기기에 자리를 준다.
        let later = now.addingTimeInterval(StoreClientRecorder.resolution + 1)
        #expect(await sightings.shouldWrite(sighting(c), day: "d", now: later))
        #expect(!(await sightings.shouldWrite(sighting(c), day: "d", now: later.addingTimeInterval(1))))
    }

    @Test("같은 상태는 잠깐 사이에 다시 쓰지 않는다")
    func skipsRepeatedSighting() async {
        let sightings = StoreClientSightings()
        let header = StoreClientHeader(deviceID: UUID(), build: "60", osVersion: "15.2", mode: .foreground)
        let user = UUID()
        let signedIn = StoreClientSighting(client: header, userID: user, auth: .signedIn)
        let now = Date()

        #expect(await sightings.shouldWrite(signedIn, day: "2026-12-21", now: now))
        #expect(!(await sightings.shouldWrite(signedIn, day: "2026-12-21", now: now.addingTimeInterval(10))))
        // 인증을 모르는 요청은 새로 알려주는 것이 없다.
        let unknown = StoreClientSighting(client: header, userID: nil, auth: .unknown)
        #expect(!(await sightings.shouldWrite(unknown, day: "2026-12-21", now: now.addingTimeInterval(20))))
        // 상태가 바뀌면 바로 쓴다.
        let signedOut = StoreClientSighting(client: header, userID: nil, auth: .signedOut)
        #expect(await sightings.shouldWrite(signedOut, day: "2026-12-21", now: now.addingTimeInterval(30)))
        // 날이 바뀌면 쓴다.
        #expect(await sightings.shouldWrite(signedOut, day: "2026-12-22", now: now.addingTimeInterval(40)))
        // 시간이 지나면 쓴다.
        #expect(await sightings.shouldWrite(
            signedOut, day: "2026-12-22", now: now.addingTimeInterval(StoreClientRecorder.resolution + 41)
        ))
    }

    @Test("날이 바뀐 첫 요청이 인증을 몰라도 이어지는 로그인 요청은 쓴다")
    func writesSignedInAfterUnknownOnNewDay() async {
        let sightings = StoreClientSightings()
        let header = StoreClientHeader(deviceID: UUID(), build: "60", osVersion: "15.2", mode: .background)
        let signedIn = StoreClientSighting(client: header, userID: UUID(), auth: .signedIn)
        let unknown = StoreClientSighting(client: header, userID: nil, auth: .unknown)
        let now = Date()

        #expect(await sightings.shouldWrite(signedIn, day: "2026-12-21", now: now))
        // 다음 날 첫 요청은 인증을 모른다(`/meta`). 날이 바뀌어 쓴다.
        #expect(await sightings.shouldWrite(unknown, day: "2026-12-22", now: now.addingTimeInterval(10)))
        // 그 행에는 로그인 정보가 없으므로 이어지는 로그인 요청은 다시 써야 한다.
        #expect(await sightings.shouldWrite(signedIn, day: "2026-12-22", now: now.addingTimeInterval(20)))
        #expect(!(await sightings.shouldWrite(signedIn, day: "2026-12-22", now: now.addingTimeInterval(30))))
    }
}

@Suite("스토어 앱 행동 이벤트")
struct ClientEventTests {
    private func body(_ events: [ClientEventDTO]) throws -> ByteBuffer {
        ByteBuffer(data: try JSONEncoder().encode(ClientEventsRequest(events: events)))
    }

    private func jsonHeaders(_ base: HTTPHeaders) -> HTTPHeaders {
        var headers = base
        headers.contentType = .json
        return headers
    }

    @Test("로그인 없이도 받는다")
    func acceptsAnonymous() async throws {
        try await withMigratedApp { app in
            let device = UUID()
            try await app.testing().test(
                .POST, APIPath.clientEvents,
                headers: jsonHeaders(.store(device)),
                body: try body([.notificationTapped(.signedOut)])
            ) { #expect($0.status == .noContent) }

            let events = try await app.events()
            #expect(events.count == 1)
            #expect(events.first?.device_id == device)
            #expect(events.first?.user_id == nil)
            #expect(events.first?.kind == "notificationTapped")
            #expect(events.first?.notification == "signedOut")
        }
    }

    @Test("토큰이 있으면 사람과 잇는다")
    func linksPerson() async throws {
        try await withMigratedApp { app in
            let (user, token) = try await app.makeUser(email: "reader@example.com", role: .user)
            let appID = UUID()
            try await app.testing().test(
                .POST, APIPath.clientEvents,
                headers: jsonHeaders(.store(UUID(), token: token)),
                body: try body([.appViewed(appID), .signedIn])
            ) { #expect($0.status == .noContent) }

            let events = try await app.events()
            #expect(events.map(\.kind) == ["appViewed", "signedIn"])
            #expect(events.allSatisfy { $0.user_id == user.id })
            #expect(events.first?.app_id == appID)
        }
    }

    @Test("기기 머리글이 없으면 400")
    func requiresHeader() async throws {
        try await withMigratedApp { app in
            var headers = HTTPHeaders()
            headers.contentType = .json
            try await app.testing().test(
                .POST, APIPath.clientEvents, headers: headers, body: try body([.signedIn])
            ) { #expect($0.status == .badRequest) }
            #expect(try await app.events().isEmpty)
        }
    }

    @Test("한 번에 너무 많이 보내면 400")
    func rejectsTooMany() async throws {
        try await withMigratedApp { app in
            let events = Array(repeating: ClientEventDTO.signedIn, count: ClientEventsRequest.maximumEvents + 1)
            try await app.testing().test(
                .POST, APIPath.clientEvents,
                headers: jsonHeaders(.store(UUID())), body: try body(events)
            ) { #expect($0.status == .badRequest) }
            #expect(try await app.events().isEmpty)
        }
    }

    @Test("기기 하나가 하루에 남길 수 있는 수를 넘으면 말없이 버린다")
    func capsPerDevicePerDay() async throws {
        try await withMigratedApp { app in
            let device = UUID()
            let already = ClientEventController.dailyLimit - 2
            try await app.sql.raw(
                """
                INSERT INTO store_client_events (id, device_id, kind, created_at)
                SELECT gen_random_uuid(), \(bind: device), 'signedIn', now()
                  FROM generate_series(1, \(bind: already))
                """
            ).run()
            for _ in 0..<2 {
                try await app.testing().test(
                    .POST, APIPath.clientEvents,
                    headers: jsonHeaders(.store(device)),
                    body: try body([.signedIn, .signedIn, .signedIn])
                ) { #expect($0.status == .noContent) }
            }
            let count = try await app.sql.raw(
                "SELECT COUNT(*) AS n FROM store_client_events WHERE device_id = \(bind: device)"
            ).first()?.decode(column: "n", as: Int.self)
            #expect(count == ClientEventController.dailyLimit)

            // 다른 기기는 따로 센다.
            try await app.testing().test(
                .POST, APIPath.clientEvents,
                headers: jsonHeaders(.store(UUID())), body: try body([.signedIn])
            ) { #expect($0.status == .noContent) }
            #expect(try await app.events().count == ClientEventController.dailyLimit + 1)
        }
    }

    /// 새 빌드가 종류를 늘려도 서버가 그 요청을 통째로 버리지 않는다.
    @Test("모르는 종류와 빠진 칸은 그것만 버린다")
    func dropsUnknownKinds() async throws {
        try await withMigratedApp { app in
            let raw = """
                {"events":[
                  {"kind":"somethingNew"},
                  {"kind":"notificationShown"},
                  {"kind":"notificationShown","notification":"mystery"},
                  {"kind":"appViewed"},
                  {"kind":"notificationShown","notification":"updates"}
                ]}
                """
            try await app.testing().test(
                .POST, APIPath.clientEvents,
                headers: jsonHeaders(.store(UUID())), body: ByteBuffer(string: raw)
            ) { #expect($0.status == .noContent) }

            let events = try await app.events()
            #expect(events.count == 1)
            #expect(events.first?.notification == "updates")
        }
    }
}

@Suite("스토어 앱 사용 현황 API")
struct StoreUsageAPITests {
    @Test("관리자가 아니면 사람 토큰으로도 볼 수 없다")
    func requiresAdmin() async throws {
        try await withMigratedApp { app in
            let (developer, _) = try await app.makeUser(email: "dev@example.com", role: .developer)
            let token = try await app.makeUserToken(for: developer)
            try await app.testing().test(
                .GET, APIPath.adminClientStats, headers: .bearer(token)
            ) { #expect($0.status == .forbidden) }
        }
    }

    @Test("볼 날 수가 범위를 벗어나면 400")
    func rejectsOutOfRangeDays() async throws {
        try await withMigratedApp { app in
            let (admin, _) = try await app.makeUser(email: "admin@example.com", role: .admin)
            let token = try await app.makeUserToken(for: admin)
            for days in [0, StoreUsageDTO.maximumDays + 1] {
                try await app.testing().test(
                    .GET, "\(APIPath.adminClientStats)?days=\(days)", headers: .bearer(token)
                ) { #expect($0.status == .badRequest) }
            }
        }
    }

    @Test("다른 관리자 경로는 사람 토큰으로 열리지 않는다")
    func otherAdminPathsStayClosed() async throws {
        try await withMigratedApp { app in
            let (admin, _) = try await app.makeUser(email: "admin@example.com", role: .admin)
            let token = try await app.makeUserToken(for: admin)
            for path in [APIPath.adminSettings, APIPath.adminUsers, APIPath.adminWorkers] {
                try await app.testing().test(.GET, path, headers: .bearer(token)) {
                    #expect($0.status != .ok, "\(path) 가 열려 있습니다")
                }
            }
        }
    }

    @Test("관리자는 사람 토큰으로 기기·사람·이벤트 숫자를 받는다")
    func returnsNumbers() async throws {
        try await withMigratedApp { app in
            let (first, firstToken) = try await app.makeUser(email: "a@example.com", role: .user)
            let (_, secondToken) = try await app.makeUser(email: "b@example.com", role: .user)
            let (admin, _) = try await app.makeUser(email: "admin@example.com", role: .admin)
            let adminToken = try await app.makeUserToken(for: admin)
            let tool = try await app.seedApp(bundleID: "com.example.tool", name: "도구", owner: admin)
            let toolID = try tool.requireID()

            // A: 첫째 사람이 창을 열었다. B: 둘째 사람의 맥에서 백그라운드 확인만 돌았다.
            // C: 로그인이 풀린 채로 창을 열었다.
            let (a, b, c) = (UUID(), UUID(), UUID())
            try await app.testing().test(.GET, APIPath.apps, headers: .store(a, token: firstToken)) {
                #expect($0.status == .ok)
            }
            try await app.testing().test(
                .GET, APIPath.apps, headers: .store(b, mode: .background, token: secondToken)
            ) { #expect($0.status == .ok) }
            try await app.testing().test(.GET, APIPath.apps, headers: .store(c, token: "expired")) {
                #expect($0.status == .unauthorized)
            }

            // D: 열흘 전에만 본 맥. 최근 7일에서는 빠지고 30일에는 든다.
            let d = UUID()
            let tenDaysAgo = Date().addingTimeInterval(-10 * 24 * 60 * 60)
            try await StoreClientRecorder.write(
                StoreClientSighting(
                    client: StoreClientHeader(deviceID: d, build: "59", osVersion: "14.7", mode: .foreground),
                    userID: try first.requireID(),
                    auth: .signedIn
                ),
                now: tenDaysAgo, timeZone: .current, on: app.db
            )

            var json = HTTPHeaders.store(a, token: firstToken)
            json.contentType = .json
            try await app.testing().test(
                .POST, APIPath.clientEvents, headers: json,
                body: ByteBuffer(data: try JSONEncoder().encode(ClientEventsRequest(events: [.appViewed(toolID)])))
            ) { #expect($0.status == .noContent) }
            json = HTTPHeaders.store(c)
            json.contentType = .json
            try await app.testing().test(
                .POST, APIPath.clientEvents, headers: json,
                body: ByteBuffer(data: try JSONEncoder().encode(ClientEventsRequest(
                    // 없는 앱 ID 는 순위에 들지 않는다.
                    events: [.appViewed(toolID), .notificationTapped(.signedOut), .appViewed(UUID())]
                )))
            ) { #expect($0.status == .noContent) }

            try await app.testing().test(
                .GET, "\(APIPath.adminClientStats)?days=30", headers: .bearer(adminToken)
            ) { response in
                #expect(response.status == .ok)
                let usage = try response.content.decode(StoreUsageDTO.self)
                #expect(usage.days == 30)
                #expect(usage.timeZone == TimeZone.current.identifier)
                #expect(usage.devices == 4)
                #expect(usage.last7Days == .init(devices: 3, people: 2))
                #expect(usage.last30Days == .init(devices: 4, people: 2))
                #expect(usage.signedOutDevices == 1)
                #expect(usage.builds == [.init(value: "60", devices: 3), .init(value: "59", devices: 1)])
                #expect(usage.osVersions.first == .init(value: "15.2", devices: 3))

                // 빈 날도 채워 30일이 오고, 마지막이 오늘이다.
                #expect(usage.daily.count == 30)
                let today = try #require(usage.daily.last)
                #expect(today.day == StoreClientRecorder.dayLabel(Date(), timeZone: .current))
                #expect(today.foreground == .init(devices: 2, people: 1))
                #expect(today.backgroundOnlyDevices == 1)
                #expect(today.signedInDevices == 2)
                #expect(today.signedOutDevices == 1)
                #expect(today.events.contains(.init(kind: .appViewed, notification: nil, count: 3)))
                #expect(usage.daily.filter { $0.foreground.devices > 0 }.count == 2)

                #expect(usage.events == [
                    .init(kind: .notificationTapped, notification: .signedOut, count: 1),
                    .init(kind: .appViewed, notification: nil, count: 3),
                ])
                #expect(usage.topViewedApps == [.init(appID: toolID, name: "도구", views: 2, devices: 2)])
            }
        }
    }
}

@Suite("스토어 앱 사용 현황 경계")
struct StoreUsageBoundaryTests {
    private func usage(_ app: Application, days: Int, now: Date = Date()) async throws -> StoreUsageDTO {
        try await StoreUsageStats.usage(days: days, now: now, timeZone: .current, on: app.db)
    }

    @Test("다시 로그인하면 로그아웃 기기에서 빠진다")
    func signingInAgainClearsSignedOut() async throws {
        try await withMigratedApp { app in
            let (_, token) = try await app.makeUser(email: "reader@example.com", role: .user)
            let device = UUID()
            try await app.testing().test(.GET, APIPath.apps, headers: .store(device, token: "expired")) {
                #expect($0.status == .unauthorized)
            }
            #expect(try await usage(app, days: 1).signedOutDevices == 1)

            try await app.testing().test(.GET, APIPath.apps, headers: .store(device, token: token)) {
                #expect($0.status == .ok)
            }
            #expect(try await usage(app, days: 1).signedOutDevices == 0)
        }
    }

    @Test("하루만 보면 어제 본 기기는 빠진다")
    func oneDayWindow() async throws {
        try await withMigratedApp { app in
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            let yesterday = calendar.startOfDay(for: Date()).addingTimeInterval(-60 * 60)
            let old = UUID()
            try await StoreClientRecorder.write(
                StoreClientSighting(
                    client: StoreClientHeader(deviceID: old, build: "59", osVersion: "15.2", mode: .foreground),
                    userID: nil, auth: .unknown
                ),
                now: yesterday, timeZone: .current, on: app.db
            )
            try await app.testing().test(.GET, APIPath.meta, headers: .store(UUID())) {
                #expect($0.status == .ok)
            }

            let oneDay = try await usage(app, days: 1)
            #expect(oneDay.devices == 1)
            #expect(oneDay.daily.count == 1)
            #expect(oneDay.daily.first?.foreground.devices == 1)
            #expect(oneDay.builds == [.init(value: "60", devices: 1)])

            let twoDays = try await usage(app, days: 2)
            #expect(twoDays.devices == 2)
            #expect(twoDays.daily.map(\.foreground.devices) == [1, 1])
            #expect(twoDays.last7Days.devices == 2)
        }
    }

    /// 조회하는 사이 자정이 지나 다음 날 것이 쌓인 경우다. 합계에만 끼면 일별과 어긋난다.
    @Test("조회를 시작한 날 다음 날의 기록은 세지 않는다")
    func excludesNextDay() async throws {
        try await withMigratedApp { app in
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            // 기록과 조회가 같은 시각을 본다. 자정 언저리에 돌아도 '내일'이 어긋나지 않는다.
            let now = Date()
            let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)))
                .addingTimeInterval(60 * 60)
            let device = UUID()
            try await StoreClientRecorder.write(
                StoreClientSighting(
                    client: StoreClientHeader(deviceID: device, build: "60", osVersion: "15.2", mode: .foreground),
                    userID: nil, auth: .unknown
                ),
                now: tomorrow, timeZone: .current, on: app.db
            )
            let sql = try #require(app.db as? any SQLDatabase)
            try await sql.raw(
                """
                INSERT INTO store_client_events (id, device_id, kind, created_at)
                VALUES (\(bind: UUID()), \(bind: device), \(bind: ClientEventDTO.Kind.appViewed.rawValue), \(bind: tomorrow))
                """
            ).run()

            let today = try await usage(app, days: 1, now: now)
            #expect(today.devices == 0)
            #expect(today.last7Days.devices == 0)
            #expect(today.daily.map(\.foreground.devices) == [0])
            #expect(today.events.isEmpty)
        }
    }
}
