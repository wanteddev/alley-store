import AlleyShared
import Fluent
import Foundation
import SQLKit
import Testing
import Vapor
import VaporTesting

@testable import AlleyServer

/// 내 앱 주간 리포트 (ADR-0091).
@Suite("내 앱 주간 리포트")
struct DeveloperReportTests {
    private static let seoul = TimeZone(identifier: "Asia/Seoul")!
    private static let base = "https://store.example.com"

    /// 서울 시간으로 그때.
    private static func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = seoul
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    /// 2026년 12월 21일은 월요일이다. 지난주는 14일(월)부터 20일(일)까지다.
    private static let monday = at(2026, 12, 21, 10, 30)

    // MARK: - 글

    private func line(
        _ name: String,
        installs: Int = 0, updates: Int = 0, viewers: Int = 0, feedback: Int = 0,
        quote: DeveloperReport.Quote? = nil, days: Int = 3
    ) -> DeveloperReport.AppLine {
        .init(
            name: name, link: "\(Self.base)/apps/\(name)", version: "1.2",
            installs: installs, updates: updates, viewers: viewers, feedbackCount: feedback,
            firstFeedback: quote, daysSinceRelease: days
        )
    }

    private func report(_ apps: [DeveloperReport.AppLine], newApps: [String] = []) -> DeveloperReport.Report {
        .init(
            periodLabel: "12월 14일 ~ 12월 20일",
            apps: apps,
            store: .init(installs: 40, updates: 120, newApps: newApps),
            preferencesLink: "\(Self.base)/me/notifications"
        )
    }

    @Test("활동한 앱은 숫자 넷과 첫 피드백을, 조용한 앱은 한 줄을, 끝에는 스토어 전체를 싣는다")
    func composesSections() throws {
        let message = try #require(DeveloperReport.compose(report([
            line("클립보드", installs: 3, updates: 5, viewers: 12, feedback: 3,
                 quote: .init(rating: 4, body: "메뉴 막대에서\n바로 열려서 좋아요"), days: 45),
            line("메모장", days: 12),
        ], newApps: ["계산기", "번역기"])))

        #expect(message.title == "지난주 내 앱 (12월 14일 ~ 12월 20일)")
        let body = NotificationMarkup.mrkdwn(try #require(message.body))
        #expect(body == """
            *<\(Self.base)/apps/클립보드|클립보드>* · 1.2
            새로 설치 3 · 업데이트 5 · 상세를 본 사람 12 · 새 피드백 3
            ★4 “메뉴 막대에서 바로 열려서 좋아요” 외 2건 · <\(Self.base)/apps/클립보드#feedback|피드백 보기>
            마지막 출시 뒤 45일이 지났습니다.

            <\(Self.base)/apps/메모장|메모장> · 지난주 조용했습니다 · 마지막 출시 12일 전

            스토어 전체: 새로 설치 40 · 업데이트 120 · 새 앱 2 (계산기, 번역기)
            그만 받으려면 <\(Self.base)/me/notifications|내 알림>에서 끄세요.
            """)
    }

    @Test("본 사람이 있는데 아무도 받지 않았으면 손볼 곳을 권한다")
    func suggestsWhenViewedButNotInstalled() throws {
        let body = NotificationMarkup.plain(try #require(
            DeveloperReport.compose(report([line("클립보드", viewers: 9, days: 30)]))?.body
        ))
        #expect(body.contains(
            "마지막 출시 뒤 30일이 지났습니다. 9명이 들여다보고 받지 않았습니다. 스크린샷이나 소개를 손보면 도움이 됩니다."
        ))
    }

    /// "0명이 들여다보고" 나 "외 0건" 같은 문장은 나오지 않는다.
    @Test("숫자가 0이면 그것을 말하는 문장을 쓰지 않는다")
    func noZeroSentences() throws {
        let body = NotificationMarkup.plain(try #require(
            DeveloperReport.compose(report([
                line("클립보드", updates: 4, feedback: 1, quote: .init(rating: 5, body: nil), days: 29),
            ]))?.body
        ))
        #expect(!body.contains("0명이"))
        #expect(!body.contains("들여다보고"))
        #expect(!body.contains("외 "))
        #expect(!body.contains("마지막 출시 뒤"))
        #expect(body.contains("★5 · 피드백 보기"))
        #expect(body.contains("새 앱 0\n"))
        #expect(!body.contains("새 앱 0 ("))
    }

    @Test("모든 앱이 조용하면 보내지 않는다")
    func silentWhenAllQuiet() {
        #expect(DeveloperReport.compose(report([line("클립보드"), line("메모장")])) == nil)
        #expect(DeveloperReport.compose(report([])) == nil)
    }

    @Test("오늘 출시한 조용한 앱은 오늘이라고 적는다")
    func quietToday() throws {
        let body = NotificationMarkup.plain(try #require(
            DeveloperReport.compose(report([line("클립보드", installs: 1), line("메모장", days: 0)]))?.body
        ))
        #expect(body.contains("· 지난주 조용했습니다 · 마지막 출시 오늘"))
    }

    @Test("긴 피드백은 앞부분만 옮긴다")
    func quoteCut() throws {
        let quote = try #require(DeveloperReport.quote(.init(rating: nil, body: String(repeating: "가", count: 100))))
        #expect(quote == "“" + String(repeating: "가", count: DeveloperReport.quoteLimit) + "…”")
        #expect(DeveloperReport.quote(.init(rating: nil, body: "  \n ")) == nil)
    }

    // MARK: - 모으기와 보내기

    private struct Fixture {
        var owner: User
        var member: User
        var admin: User
        var clipID: UUID
        var memoID: UUID
    }

    /// 클립보드(11월 1일 출시, 멤버 하나)와 메모장(12월 10일 출시, 지난주 아무 일 없음).
    /// 클립보드에는 지난주 경계 안팎으로 받기와 상세 보기와 피드백을 둔다.
    private func seed(on app: Application) async throws -> Fixture {
        let (owner, _) = try await app.makeUser(email: "dev@example.com", role: .developer, name: "홍길동")
        let (member, _) = try await app.makeUser(email: "kim@example.com", role: .developer)
        let (admin, _) = try await app.makeUser(email: "admin@example.com", role: .admin)
        let sql = try #require(app.db as? any SQLDatabase)

        let clip = try await app.seedApp(bundleID: "com.example.clip", name: "클립보드", owner: owner)
        let clipID = try clip.requireID()
        try await AppMember(appID: clipID, userID: try member.requireID()).save(on: app.db)
        let clipVersion = try await app.seedVersion(appID: clipID, short: "1.0", build: 1, state: .released, by: owner)
        clipVersion.releasedAt = Self.at(2026, 11, 1, 12)
        try await clipVersion.save(on: app.db)

        let memo = try await app.seedApp(bundleID: "com.example.memo", name: "메모장", owner: owner)
        let memoID = try memo.requireID()
        let memoVersion = try await app.seedVersion(appID: memoID, short: "2.0", build: 3, state: .released, by: owner)
        memoVersion.releasedAt = Self.at(2026, 12, 10, 12)
        try await memoVersion.save(on: app.db)

        // 경계: 월요일 0시는 지난주, 일요일 23시 30분까지 지난주. 그 밖은 뺀다. 서울 시간이다.
        // 서버가 UTC 로 주를 끊으면 월요일 0시 10분(UTC 로는 일요일)이 끼어든다.
        for (index, when) in [
            Self.at(2026, 12, 14, 0), Self.at(2026, 12, 20, 23, 30),
            Self.at(2026, 12, 13, 23, 59), Self.at(2026, 12, 21, 0, 10),
        ].enumerated() {
            let (reader, _) = try await app.makeUser(email: "reader\(index)@example.com", role: .user)
            let download = try await Download.record(userID: try reader.requireID(), version: clipVersion, on: app.db)
            try await sql.raw(
                "UPDATE downloads SET created_at = \(bind: when) WHERE id = \(bind: try download.requireID())"
            ).run()
        }

        // 상세를 본 기기: 한 기기가 두 번, 다른 기기가 한 번. 이번 주에 본 기기는 세지 않는다.
        let deviceA = UUID(), deviceB = UUID(), deviceC = UUID()
        for (device, when) in [
            (deviceA, Self.at(2026, 12, 15, 9)), (deviceA, Self.at(2026, 12, 16, 9)),
            (deviceB, Self.at(2026, 12, 17, 9)), (deviceC, Self.at(2026, 12, 21, 1)),
        ] {
            try await sql.raw(
                """
                INSERT INTO store_client_events (id, device_id, kind, app_id, created_at)
                VALUES (\(bind: UUID()), \(bind: device), \(bind: ClientEventDTO.Kind.appViewed.rawValue),
                        \(bind: clipID), \(bind: when))
                """
            ).run()
        }
        // 소유자와 멤버가 로그인해 자기 앱을 본 것은 세지 않는다.
        for person in [owner, member] {
            try await sql.raw(
                """
                INSERT INTO store_client_events (id, device_id, user_id, kind, app_id, created_at)
                VALUES (\(bind: UUID()), \(bind: UUID()), \(bind: try person.requireID()),
                        \(bind: ClientEventDTO.Kind.appViewed.rawValue), \(bind: clipID),
                        \(bind: Self.at(2026, 12, 18, 9)))
                """
            ).run()
        }

        for (index, (rating, text, when)) in [
            (5, "정말 좋아요\n최고", Self.at(2026, 12, 15, 12)),
            (3, "가끔 멈춰요", Self.at(2026, 12, 16, 12)),
        ].enumerated() {
            let (rater, _) = try await app.makeUser(email: "rater\(index)@example.com", role: .user)
            let feedback = Feedback(
                appID: clipID, versionID: try clipVersion.requireID(), userID: try rater.requireID(),
                rating: rating, body: text
            )
            try await feedback.save(on: app.db)
            try await sql.raw(
                "UPDATE feedback SET created_at = \(bind: when) WHERE id = \(bind: try feedback.requireID())"
            ).run()
        }
        return Fixture(owner: owner, member: member, admin: admin, clipID: clipID, memoID: memoID)
    }

    @Test("지난 월~일을 서울 시간으로 끊어 앱마다 센다")
    func gathersWeekInSeoul() async throws {
        try await withMigratedApp { app in
            let fixture = try await seed(on: app)
            let week = try #require(WeeklyDigest.dueWeek(at: Self.monday, in: Self.seoul))

            let gathered = try await DeveloperReport.gather(
                week, now: Self.monday, timeZone: Self.seoul, on: app.db, baseURL: Self.base
            )

            let clip = try #require(gathered.apps[fixture.clipID])
            #expect(clip.installs == 2)
            #expect(clip.updates == 0)
            #expect(clip.viewers == 2)
            #expect(clip.feedbackCount == 2)
            #expect(clip.firstFeedback == .init(rating: 5, body: "정말 좋아요\n최고"))
            #expect(clip.daysSinceRelease == 50)
            #expect(clip.version == "1.0")
            let memo = try #require(gathered.apps[fixture.memoID])
            #expect(memo.isQuiet)
            #expect(memo.daysSinceRelease == 11)
            #expect(gathered.store == .init(installs: 2, updates: 0, newApps: []))
        }
    }

    @Test("앱을 올릴 수 있는 사람마다 한 주에 한 통씩 보낸다")
    func sendsOncePerPersonPerWeek() async throws {
        try await withMigratedApp { app in
            let fixture = try await seed(on: app)
            let dm = RecordingChannel(kind: .slackDirectMessage)
            let notifier = Notifier(database: app.db, channels: [dm], logger: app.logger)

            await DeveloperReport.run(on: app, now: Self.monday, timeZone: Self.seoul, notifier: notifier)
            await DeveloperReport.run(
                on: app, now: Self.monday.addingTimeInterval(3600), timeZone: Self.seoul, notifier: notifier
            )

            // 관리자는 앱을 올릴 수 있어도 받지 않는다. 그것은 주간 소식이 한다.
            #expect(dm.endpoints.sorted() == ["dev@example.com", "kim@example.com"])
            let mine = try #require(dm.messages.first { $0.body?.contains("메모장") == true })
            #expect(mine.title == "지난주 내 앱 (12월 14일 ~ 12월 20일)")
            let body = NotificationMarkup.plain(try #require(mine.body))
            let clipLink = "\(Self.base)/apps/\(fixture.clipID.uuidString)"
            #expect(body.contains("클립보드 (\(clipLink)) · 1.0\n새로 설치 2 · 업데이트 0 · 상세를 본 사람 2 · 새 피드백 2"))
            #expect(body.contains("★5 “정말 좋아요 최고” 외 1건 · 피드백 보기 (\(clipLink)#feedback)"))
            #expect(body.contains("마지막 출시 뒤 50일이 지났습니다."))
            #expect(body.contains("메모장 (\(Self.base)/apps/\(fixture.memoID.uuidString)) · 지난주 조용했습니다 · 마지막 출시 11일 전"))
            // 멤버는 자기 앱(클립보드)만 받는다.
            let members = try #require(dm.messages.first { $0.body?.contains("메모장") == false })
            #expect(members.body?.contains("클립보드") == true)
        }
    }

    @Test("월요일 보낼 때가 아니면 보내지 않는다")
    func notDueOutsideWindow() async throws {
        try await withMigratedApp { app in
            _ = try await seed(on: app)
            let dm = RecordingChannel(kind: .slackDirectMessage)
            let notifier = Notifier(database: app.db, channels: [dm], logger: app.logger)

            await DeveloperReport.run(on: app, now: Self.at(2026, 12, 21, 9, 59), timeZone: Self.seoul, notifier: notifier)
            await DeveloperReport.run(on: app, now: Self.at(2026, 12, 22, 10, 30), timeZone: Self.seoul, notifier: notifier)

            #expect(dm.messages.isEmpty)
        }
    }

    @Test("내 앱이 모두 조용했거나 리포트를 끈 사람에게는 보내지 않는다")
    func skipsQuietAndOptedOut() async throws {
        try await withMigratedApp { app in
            let fixture = try await seed(on: app)
            // 메모장만 가진 사람. 메모장은 지난주 조용했다.
            let (quiet, _) = try await app.makeUser(email: "quiet@example.com", role: .developer)
            try await AppMember(appID: fixture.memoID, userID: try quiet.requireID()).save(on: app.db)
            fixture.member.notifyDeveloperReport = false
            try await fixture.member.save(on: app.db)

            let dm = RecordingChannel(kind: .slackDirectMessage)
            let notifier = Notifier(database: app.db, channels: [dm], logger: app.logger)
            await DeveloperReport.run(on: app, now: Self.monday, timeZone: Self.seoul, notifier: notifier)

            #expect(dm.endpoints == ["dev@example.com"])
        }
    }

    @Test("스토어 앱은 리포트에서 빠진다")
    func excludesStoreApp() async throws {
        try await withMigratedApp { app in
            let fixture = try await seed(on: app)
            let settings = try await StoreAppSettings.loadOrSeed(on: app.db, config: app.alleyConfig, logger: app.logger)
            settings.$app.id = fixture.clipID
            try await settings.save(on: app.db)

            let week = try #require(WeeklyDigest.dueWeek(at: Self.monday, in: Self.seoul))
            let gathered = try await DeveloperReport.gather(
                week, now: Self.monday, timeZone: Self.seoul, on: app.db, baseURL: Self.base
            )
            #expect(gathered.apps[fixture.clipID] == nil)
        }
    }

    @Test("닿지 않은 사람에게는 다음 시간에 다시 보낸다")
    func retriesUndelivered() async throws {
        try await withMigratedApp { app in
            _ = try await seed(on: app)

            let down = RecordingChannel(kind: .slackDirectMessage)
            down.shouldFail = true
            await DeveloperReport.run(
                on: app, now: Self.monday, timeZone: Self.seoul,
                notifier: Notifier(database: app.db, channels: [down], logger: app.logger)
            )
            #expect(down.messages.isEmpty)

            let up = RecordingChannel(kind: .slackDirectMessage)
            await DeveloperReport.run(
                on: app, now: Self.monday.addingTimeInterval(3600), timeZone: Self.seoul,
                notifier: Notifier(database: app.db, channels: [up], logger: app.logger)
            )
            #expect(up.endpoints.sorted() == ["dev@example.com", "kim@example.com"])
        }
    }

    /// Slack 계정이 없는 사람에게 매시간 다시 보내 봐야 답이 같다.
    @Test("다시 보내도 닿지 않는 사람은 차지한 채 두고 다시 보내지 않는다")
    func keepsUnreachableClaimed() async throws {
        try await withMigratedApp { app in
            let fixture = try await seed(on: app)
            let sql = try #require(app.db as? any SQLDatabase)
            let week = try #require(WeeklyDigest.dueWeek(at: Self.monday, in: Self.seoul))

            let dm = NoSlackAccountChannel(missing: ["kim@example.com"])
            await DeveloperReport.run(
                on: app, now: Self.monday, timeZone: Self.seoul,
                notifier: Notifier(database: app.db, channels: [dm], logger: app.logger)
            )
            #expect(dm.recorded.endpoints == ["dev@example.com"])
            let key = "developer:\(week.key):\(try fixture.member.requireID().uuidString)"
            #expect(await WeeklyDigest.isClaimed(key, on: app.db, logger: app.logger))

            // 한 사람의 기록을 지워도 이번 주가 다 끝났다는 표시가 있으면 다시 모으지 않는다.
            try await sql.raw("DELETE FROM weekly_digests WHERE week = \(bind: key)").run()
            let later = RecordingChannel(kind: .slackDirectMessage)
            await DeveloperReport.run(
                on: app, now: Self.monday.addingTimeInterval(3600), timeZone: Self.seoul,
                notifier: Notifier(database: app.db, channels: [later], logger: app.logger)
            )
            #expect(later.messages.isEmpty)
        }
    }

    /// 다른 서버가 한 사람을 차지한 채 보내다 실패하면 그 사람을 내려놓는다. 그 사이 이 서버가
    /// 그 사람을 건너뛰고 다 했다고 적으면 그 사람은 이번 주에 못 받는다.
    @Test("건너뛴 사람을 다른 서버가 내려놓았으면 다 했다고 적지 않는다")
    func keepsGoingWhenSkippedPersonWasReleased() async throws {
        try await withMigratedApp { app in
            let fixture = try await seed(on: app)
            let sql = try #require(app.db as? any SQLDatabase)
            let week = try #require(WeeklyDigest.dueWeek(at: Self.monday, in: Self.seoul))
            let ownerKey = "developer:\(week.key):\(try fixture.owner.requireID().uuidString)"
            // 다른 서버가 소유자를 차지해 보내는 중이다.
            #expect(await WeeklyDigest.claim(ownerKey, on: app.db, logger: app.logger))

            // 이 서버가 멤버에게 보내는 동안 다른 서버가 소유자에게 못 보내고 내려놓는다.
            let dm = SideEffectChannel(target: "kim@example.com") {
                try await sql.raw("DELETE FROM weekly_digests WHERE week = \(bind: ownerKey)").run()
            }
            await DeveloperReport.run(
                on: app, now: Self.monday, timeZone: Self.seoul,
                notifier: Notifier(database: app.db, channels: [dm], logger: app.logger)
            )
            #expect(dm.recorded.endpoints == ["kim@example.com"])
            #expect(!(await WeeklyDigest.isClaimed("developer:\(week.key):done", on: app.db, logger: app.logger)))

            let later = RecordingChannel(kind: .slackDirectMessage)
            await DeveloperReport.run(
                on: app, now: Self.monday.addingTimeInterval(3600), timeZone: Self.seoul,
                notifier: Notifier(database: app.db, channels: [later], logger: app.logger)
            )
            #expect(later.endpoints == ["dev@example.com"])
        }
    }

    // MARK: - 설정

    @Test("올릴 수 있는 앱이 있는 사람만 내 알림에서 리포트 칸을 본다")
    func settingNeedsApps() async throws {
        try await withMigratedApp { app in
            let (owner, ownerToken) = try await app.makeUser(email: "dev@example.com", role: .developer)
            let (_, plainToken) = try await app.makeUser(email: "user@example.com", role: .developer)
            _ = try await app.seedApp(bundleID: "com.example.clip", name: "클립보드", owner: owner)

            try await app.testing().test(.GET, "/me/notifications", headers: .sessionCookie(ownerToken)) {
                let html = $0.body.string
                #expect(html.contains("내 앱 주간 리포트"))
                // 피드백이 왔을 때 다음에 선다.
                let feedback = try #require(html.range(of: "피드백이 왔을 때"))
                let report = try #require(html.range(of: "내 앱 주간 리포트"))
                #expect(feedback.lowerBound < report.lowerBound)
                #expect(html.contains(#"name="developerReport" checked"#))
            }
            try await app.testing().test(.GET, "/me/notifications", headers: .sessionCookie(plainToken)) {
                #expect(!$0.body.string.contains("내 앱 주간 리포트"))
            }
        }
    }

    @Test("앱이 있는 사람이 끄면 저장되고, 앱이 없는 사람의 저장은 이 값을 건드리지 않는다")
    func savesOnlyWithApps() async throws {
        try await withMigratedApp { app in
            let (owner, ownerToken) = try await app.makeUser(email: "dev@example.com", role: .developer)
            let (plain, plainToken) = try await app.makeUser(email: "user@example.com", role: .developer)
            _ = try await app.seedApp(bundleID: "com.example.clip", name: "클립보드", owner: owner)

            for token in [ownerToken, plainToken] {
                try await app.testing().test(
                    .POST, "/me/notifications",
                    headers: .form(cookie: token),
                    beforeRequest: { try $0.content.encode(["feedback": "on"], as: .urlEncodedForm) }
                ) { #expect($0.status == .ok) }
            }

            #expect(try await User.find(try owner.requireID(), on: app.db)?.notifyDeveloperReport == false)
            #expect(try await User.find(try plain.requireID(), on: app.db)?.notifyDeveloperReport == true)
        }
    }
}

/// 정해 둔 이메일에 보낼 때 다른 일을 함께 일으킨다. 다른 서버가 그 사이 한 일을 흉내 낸다.
private struct SideEffectChannel: NotificationChannel {
    let kind: NotificationChannelKind = .slackDirectMessage
    let target: String
    let effect: @Sendable () async throws -> Void
    let recorded = RecordingChannel(kind: .slackDirectMessage)

    func send(_ message: NotificationMessage, to endpoint: String) async throws {
        if endpoint == target { try await effect() }
        try await recorded.send(message, to: endpoint)
    }
}

/// 정해 둔 이메일은 Slack 계정이 없는 것처럼 실패하고, 나머지는 받는다.
private struct NoSlackAccountChannel: NotificationChannel {
    let kind: NotificationChannelKind = .slackDirectMessage
    let missing: Set<String>
    let recorded = RecordingChannel(kind: .slackDirectMessage)

    func send(_ message: NotificationMessage, to endpoint: String) async throws {
        if missing.contains(endpoint) {
            throw SlackDirectMessageChannel.ChannelError.noSuchUser(email: endpoint)
        }
        try await recorded.send(message, to: endpoint)
    }
}
