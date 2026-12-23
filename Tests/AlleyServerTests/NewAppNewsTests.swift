import AlleyShared
import Fluent
import Foundation
import SQLKit
import Testing
import Vapor
import VaporTesting

@testable import AlleyServer

/// 새 앱 출시 채널 (ADR-0091).
@Suite("새 앱 소식 글")
struct NewAppNewsMessageTests {
    @Test("첫 줄 다음에 아이콘과 이름, 소개, 만든 사람, 단추가 온다")
    func fullMessage() {
        let message = NewAppNews.compose(
            appName: "클립보드 매니저",
            summary: "메뉴 막대에서 클립보드 기록을 관리합니다",
            shortVersion: "1.0",
            ownerName: "홍길동",
            category: "생산성",
            iconURL: "https://store.example.com/apps/1/icon.png",
            link: "https://store.example.com/a/abc"
        )
        #expect(message.text == "스토어에 새 앱이 나왔습니다: 클립보드 매니저 1.0")
        #expect(message.blocks == [
            .section("*스토어에 새 앱이 나왔습니다*"),
            .sectionWithImage(
                "*클립보드 매니저 1.0*\n메뉴 막대에서 클립보드 기록을 관리합니다\n만든 사람 홍길동 · 생산성",
                imageURL: "https://store.example.com/apps/1/icon.png",
                altText: "클립보드 매니저"
            ),
            .linkButton("스토어에서 열기", url: "https://store.example.com/a/abc"),
        ])
    }

    @Test("없는 것은 빼고 사람이 쓴 글의 꺾쇠는 바꾼다")
    func partialMessage() {
        let message = NewAppNews.compose(
            appName: "A <B>", summary: "  ", shortVersion: "2.0", ownerName: nil, category: "기타",
            iconURL: nil, link: "https://store.example.com/a/x"
        )
        #expect(message.blocks[1] == .section("*A &lt;B&gt; 2.0*\n기타"))
    }

    /// 블록이 Slack 이 읽는 꼴로 나가는지 본다. 그림은 본문 옆에, 단추는 따로 선다.
    @Test("그림과 단추는 Slack 블록 꼴로 나간다")
    func encodesBlocks() throws {
        let data = try JSONEncoder().encode([
            SlackBlock.sectionWithImage("본문", imageURL: "https://example.com/i.png", altText: "앱"),
            SlackBlock.linkButton("열기", url: "https://example.com/a"),
        ])
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(json.contains(#""accessory":{"#))
        #expect(json.contains(#""image_url":"https:\/\/example.com\/i.png""#))
        #expect(json.contains(#""type":"actions""#))
        #expect(json.contains(#""type":"button""#))
        let decoded = try JSONDecoder().decode([SlackBlock].self, from: data)
        #expect(decoded == [
            .sectionWithImage("본문", imageURL: "https://example.com/i.png", altText: "앱"),
            .linkButton("열기", url: "https://example.com/a"),
        ])
    }
}

@Suite("새 앱 소식 보내기")
struct NewAppNewsDeliveryTests {
    private let botEnv = ["SLACK_BOT_TOKEN": "xoxb-test"]
    private static let storeChannel = "CSTORE00001"

    private struct Fixture {
        var owner: User
        var token: String
        var appID: UUID
        var versionID: UUID
    }

    private func seed(
        on app: Application, stub: SlackAPIStub, appChannel: Bool = false, icon: Bool = false
    ) async throws -> Fixture {
        app.clients.use { _ in stub }
        let (owner, token) = try await app.makeUser(email: "dev@example.com", role: .developer, name: "홍길동")
        let record = try await app.seedApp(bundleID: "com.example.clip", name: "클립보드 매니저", owner: owner)
        record.summary = "메뉴 막대에서 클립보드 기록을 관리합니다"
        record.category = AppCategory.productivity.rawValue
        if icon { record.iconURL = "/apps/\(try record.requireID().uuidString)/icon.png" }
        try await record.save(on: app.db)
        let appID = try record.requireID()
        if appChannel {
            try await ReleaseChannel(
                appID: appID, slackChannelID: "C0123456789", name: "team-clip",
                createdByID: try owner.requireID()
            ).save(on: app.db)
        }
        let settings = try await StoreSettings.find(StoreSettings.singletonID, on: app.db)
            ?? StoreSettings(storeName: "Alley Store")
        settings.newAppChannelID = Self.storeChannel
        settings.newAppChannelName = "mac-apps"
        try await settings.save(on: app.db)
        let version = try await app.seedVersion(appID: appID, short: "1.0", build: 1, state: .ready, by: owner)
        return Fixture(owner: owner, token: token, appID: appID, versionID: try version.requireID())
    }

    private func release(
        _ fixture: Fixture, versionID: UUID? = nil, announce: Bool, on app: Application
    ) async throws {
        try await app.testing().test(
            .POST,
            "/apps/\(fixture.appID.uuidString)/versions/\((versionID ?? fixture.versionID).uuidString)/release",
            headers: .form(cookie: fixture.token),
            beforeRequest: { request in
                try request.content.encode(["announce": announce ? "1" : ""], as: .urlEncodedForm)
            }
        ) { #expect($0.status == .seeOther) }
    }

    private func storePosts(_ stub: SlackAPIStub) -> [String] {
        stub.posts.filter { $0.contains("\"channel\":\"\(Self.storeChannel)\"") }
    }

    @Test("첫 출시는 묻지 않고 새 앱 채널에 올린다")
    func postsFirstReleaseWithoutAsking() async throws {
        try await withMigratedApp(overrides: botEnv) { app in
            let stub = SlackAPIStub()
            let fixture = try await seed(on: app, stub: stub)

            try await release(fixture, announce: false, on: app)

            let posts = storePosts(stub)
            #expect(posts.count == 1)
            #expect(posts.first?.contains("스토어에 새 앱이 나왔습니다") == true)
            #expect(posts.first?.contains("만든 사람 홍길동 · 생산성") == true)
            #expect(posts.first?.contains("스토어에서 열기") == true)
            let settings = try #require(try await StoreSettings.find(StoreSettings.singletonID, on: app.db))
            #expect(settings.newAppChannelLastSentAt != nil)
            #expect(settings.newAppChannelLastError == nil)
        }
    }

    @Test("앱 채널과 겹치면 두 곳 모두 올린다")
    func postsToBothChannels() async throws {
        try await withMigratedApp(overrides: botEnv) { app in
            let stub = SlackAPIStub()
            let fixture = try await seed(on: app, stub: stub, appChannel: true)

            try await release(fixture, announce: true, on: app)

            #expect(stub.posts.count == 2)
            #expect(storePosts(stub).count == 1)
        }
    }

    @Test("업데이트와 다시 출시는 올리지 않는다")
    func onlyOncePerApp() async throws {
        try await withMigratedApp(overrides: botEnv) { app in
            let stub = SlackAPIStub()
            let fixture = try await seed(on: app, stub: stub)

            try await release(fixture, announce: false, on: app)
            // 철회했다가 다시 출시한다.
            try await app.testing().test(
                .POST,
                "/apps/\(fixture.appID.uuidString)/versions/\(fixture.versionID.uuidString)/unrelease",
                headers: .form(cookie: fixture.token)
            ) { #expect($0.status == .seeOther) }
            try await release(fixture, announce: false, on: app)
            // 다음 버전은 업데이트다.
            let next = try await app.seedVersion(
                appID: fixture.appID, short: "1.1", build: 2, state: .ready, by: fixture.owner
            )
            try await release(fixture, versionID: try next.requireID(), announce: false, on: app)

            #expect(storePosts(stub).count == 1)
        }
    }

    /// 두 요청이 함께 "첫 출시" 를 봐도 앱 줄을 먼저 차지한 쪽만 보낸다.
    @Test("같은 앱의 첫 출시를 두 번 보내지 않는다")
    func claimsOncePerApp() async throws {
        try await withMigratedApp(overrides: botEnv) { app in
            let stub = SlackAPIStub()
            let fixture = try await seed(on: app, stub: stub)
            let second = try await app.seedVersion(
                appID: fixture.appID, short: "1.0.1", build: 2, state: .ready, by: fixture.owner
            )
            // 둘 다 출시 전에 센다. 둘 다 첫 출시로 본다.
            let first = try #require(try await Version.find(fixture.versionID, on: app.db))
            #expect(try await ReleaseNews.isFirstRelease(of: first, on: app.db))
            #expect(try await ReleaseNews.isFirstRelease(of: second, on: app.db))

            let request = Request(application: app, on: app.eventLoopGroup.next())
            let record = try #require(try await App.find(fixture.appID, on: app.db))
            async let one: Void = NewAppNews.announce(first, of: record, on: request)
            async let two: Void = NewAppNews.announce(second, of: record, on: request)
            _ = await (one, two)

            #expect(storePosts(stub).count == 1)
        }
    }

    @Test("스토어 앱은 올리지 않는다")
    func skipsStoreApp() async throws {
        try await withMigratedApp(overrides: botEnv) { app in
            let stub = SlackAPIStub()
            let fixture = try await seed(on: app, stub: stub)
            let settings = try await StoreAppSettings.loadOrSeed(on: app.db, config: app.alleyConfig, logger: app.logger)
            settings.$app.id = fixture.appID
            try await settings.save(on: app.db)

            try await app.testing().test(
                .POST, APIPath.release(versionID: fixture.versionID),
                headers: .bearer(fixture.token),
                beforeRequest: { try $0.content.encode(ReleaseVersionRequest(announce: false)) }
            ) { #expect($0.status == .ok) }

            #expect(stub.posts.isEmpty)
        }
    }

    /// 사내망 안의 스토어는 Slack 이 아이콘을 받아가지 못해 글이 통째로 거절된다.
    @Test("거절되면 아이콘을 빼고 한 번 더 보내고, 그래도 안 되면 이유를 남기고 다시 보낼 수 있게 둔다")
    func retriesWithoutIconThenRecordsFailure() async throws {
        try await withMigratedApp(overrides: botEnv) { app in
            let stub = SlackAPIStub(post: #"{"ok":false,"error":"invalid_blocks"}"#)
            let fixture = try await seed(on: app, stub: stub, icon: true)

            try await release(fixture, announce: false, on: app)

            let posts = storePosts(stub)
            #expect(posts.count == 2)
            #expect(posts.first?.contains("image_url") == true)
            #expect(posts.last?.contains("image_url") == false)
            let stored = try #require(try await Version.find(fixture.versionID, on: app.db))
            #expect(stored.state == .released)
            let settings = try #require(try await StoreSettings.find(StoreSettings.singletonID, on: app.db))
            #expect(settings.newAppChannelLastError?.contains("invalid_blocks") == true)

            struct Row: Decodable { var new_app_announced_at: Date? }
            let sql = try #require(app.db as? any SQLDatabase)
            let row = try await sql.raw(
                "SELECT new_app_announced_at FROM apps WHERE id = \(bind: fixture.appID)"
            ).first(decoding: Row.self)
            #expect(row?.new_app_announced_at == nil)
        }
    }

    @Test("채널이 없으면 올리지 않지만 첫 출시는 지나간 것으로 적는다")
    func noChannelStillMarks() async throws {
        try await withMigratedApp(overrides: botEnv) { app in
            let stub = SlackAPIStub()
            let fixture = try await seed(on: app, stub: stub)
            let settings = try #require(try await StoreSettings.find(StoreSettings.singletonID, on: app.db))
            settings.newAppChannelID = nil
            try await settings.save(on: app.db)

            try await release(fixture, announce: false, on: app)

            #expect(stub.posts.isEmpty)
            struct Row: Decodable { var new_app_announced_at: Date? }
            let sql = try #require(app.db as? any SQLDatabase)
            let row = try await sql.raw(
                "SELECT new_app_announced_at FROM apps WHERE id = \(bind: fixture.appID)"
            ).first(decoding: Row.self)
            #expect(row?.new_app_announced_at != nil)
        }
    }
}

@Suite("새 앱 출시 채널 설정")
struct NewAppChannelSettingTests {
    private let botEnv = ["SLACK_BOT_TOKEN": "xoxb-test"]

    @Test("관리자만 알림 화면에서 새 앱 출시 채널을 정한다")
    func adminOnly() async throws {
        try await withMigratedApp(overrides: botEnv) { app in
            app.clients.use { _ in SlackAPIStub() }
            let (_, adminToken) = try await app.makeUser(email: "admin@example.com", role: .admin)
            let (_, devToken) = try await app.makeUser(email: "dev@example.com", role: .developer)

            try await app.testing().test(.GET, "/admin/notifications", headers: .sessionCookie(adminToken)) {
                #expect($0.status == .ok)
                let html = $0.body.string
                #expect(html.contains("새 앱 출시 채널"))
                #expect(html.contains("어떤 앱이든 처음 출시되면 이 Slack 채널에 알립니다."))
                #expect(html.contains("placeholder=\"#mac-apps\""))
                #expect(html.contains("/invite @alley"))
                #expect(html.contains("채널은 하나만 둘 수 있습니다."))
            }
            try await app.testing().test(
                .POST, "/admin/notifications/new-app-channel",
                headers: .form(cookie: devToken),
                beforeRequest: { try $0.content.encode(["channel": "#mac-apps"], as: .urlEncodedForm) }
            ) { #expect($0.status == .forbidden) }
        }
    }

    @Test("봇이 있는 채널을 넣으면 하나로 갈아끼우고 지울 수 있다")
    func savesAndRemoves() async throws {
        try await withMigratedApp(overrides: botEnv) { app in
            app.clients.use { _ in
                SlackAPIStub(list: #"{"ok":true,"channels":[{"id":"C0123456789","name":"mac-apps","is_member":true},{"id":"C0987654321","name":"new-apps","is_member":true}]}"#)
            }
            let (_, token) = try await app.makeUser(email: "admin@example.com", role: .admin)

            for name in ["#mac-apps", "#new-apps"] {
                try await app.testing().test(
                    .POST, "/admin/notifications/new-app-channel",
                    headers: .form(cookie: token),
                    beforeRequest: { try $0.content.encode(["channel": name], as: .urlEncodedForm) }
                ) { #expect($0.status == .seeOther) }
            }
            var settings = try #require(try await StoreSettings.find(StoreSettings.singletonID, on: app.db))
            #expect(settings.newAppChannelID == "C0987654321")
            #expect(settings.newAppChannelName == "new-apps")

            try await app.testing().test(.GET, "/admin/notifications", headers: .sessionCookie(token)) {
                #expect($0.body.string.contains("#new-apps"))
                #expect($0.body.string.contains("보낸 적 없음"))
            }

            try await app.testing().test(
                .POST, "/admin/notifications/new-app-channel/delete", headers: .form(cookie: token)
            ) { #expect($0.status == .seeOther) }
            settings = try #require(try await StoreSettings.find(StoreSettings.singletonID, on: app.db))
            #expect(settings.newAppChannelID == nil)
        }
    }

    @Test("봇이 없는 채널은 넣지 않고 초대하라고 알린다")
    func refusesWithoutBot() async throws {
        try await withMigratedApp(overrides: botEnv) { app in
            app.clients.use { _ in
                SlackAPIStub(list: #"{"ok":true,"channels":[{"id":"C0123456789","name":"mac-apps","is_member":false}]}"#)
            }
            let (_, token) = try await app.makeUser(email: "admin@example.com", role: .admin)

            try await app.testing().test(
                .POST, "/admin/notifications/new-app-channel",
                headers: .form(cookie: token),
                beforeRequest: { try $0.content.encode(["channel": "#mac-apps"], as: .urlEncodedForm) }
            ) {
                #expect($0.status == .conflict)
                #expect($0.body.string.contains("/invite @alley"))
            }
            let settings = try await StoreSettings.find(StoreSettings.singletonID, on: app.db)
            #expect(settings?.newAppChannelID == nil)
        }
    }

    @Test("봇이 없는 스토어는 채널 칸 대신 연결하라고 알린다")
    func noBotNotice() async throws {
        try await withMigratedApp { app in
            let (_, token) = try await app.makeUser(email: "admin@example.com", role: .admin)
            try await app.testing().test(.GET, "/admin/notifications", headers: .sessionCookie(token)) {
                let html = $0.body.string
                #expect(html.contains("Slack 봇이 연결되어 있지 않아 새 앱 소식을 보낼 수 없습니다."))
                #expect(!html.contains("placeholder=\"#mac-apps\""))
            }
        }
    }
}
