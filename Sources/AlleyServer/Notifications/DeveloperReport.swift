import AlleyShared
import Fluent
import Foundation
import SQLKit
import Vapor

/// 앱을 올릴 수 있는 사람에게 매주 월요일 아침 지난주 내 앱 숫자를 보낸다 (ADR-0091).
///
/// 관리자 주간 소식(`WeeklyDigest`, ADR-0076)이 스토어 전체를 본다면 이것은 내 앱만 본다.
/// 앱을 내고 나면 개발자가 다시 들여다볼 일이 없었다. 받아간 사람이 있는지, 상세만 보고
/// 돌아간 사람이 있는지 알아야 다음 버전을 낼 이유가 생긴다.
///
/// **사람마다 한 통이다.** 앱이 여럿이면 한 통에 모은다. 앱마다 보내면 앱이 많은 사람이
/// 월요일마다 열 통을 받는다. 모든 앱이 조용한 주에는 보내지 않는다.
enum DeveloperReport {
    /// 마지막 출시 뒤 이만큼 지나면 그렇다고 적는다.
    static let staleReleaseDays = 30
    /// 피드백을 몇 자까지 옮기나. 한 줄에 들어갈 만큼만.
    static let quoteLimit = 60

    // MARK: - 돌리기

    /// 보낼 때(월요일 아침, `WeeklyDigest.dueWeek`)면 지난주를 모아 사람마다 보낸다.
    ///
    /// **사람마다 차지한다.** 관리자 소식은 기간 하나를 차지하지만, 이것은 받는 사람이
    /// 많아 한 사람에게 못 보냈다고 전체를 다시 보낼 수 없다. 사람마다 적어 두면 못 받은
    /// 사람만 다음 시간에 다시 간다. 서버가 여러 대이거나 다시 떠도 한 사람에게 한 주에
    /// 한 통이다.
    ///
    /// `notifier` 와 `timeZone` 은 시험이 넣는다.
    static func run(
        on application: Application,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        notifier: Notifier? = nil
    ) async {
        guard let period = WeeklyDigest.dueWeek(at: now, in: timeZone) else { return }
        let database = application.db
        let logger = application.logger
        let base = application.alleyConfig.publicBaseURL.trimmingSuffix("/")

        // 지난 차례에 남은 사람 없이 끝났으면 이번 주는 다 했다. 보낼 창(하루) 동안 매시간
        // 모두를 다시 모으지 않는다.
        let doneKey = "developer:\(period.key):done"
        guard !(await WeeklyDigest.isClaimed(doneKey, on: database, logger: logger)) else { return }

        let week: Week
        let recipients: [(User, [UUID])]
        do {
            week = try await gather(period, now: now, timeZone: timeZone, on: database, baseURL: base)
            recipients = try await self.recipients(of: Set(week.apps.keys), on: database)
        } catch {
            // 아무도 차지하지 않았다. 다음 시간에 다시 해본다.
            logger.error("내 앱 주간 리포트를 모으지 못했습니다: \(error)")
            return
        }

        let notifier = notifier ?? Notifier(
            database: database, channels: application.notificationChannels, logger: logger
        )
        var delivered = 0
        var unreachable = 0
        var retrying = false
        // 차지하지 못해 건너뛴 사람. 다른 서버가 보내는 중이거나, 차지하다 오류가 났다.
        var skipped: [String] = []
        for (person, appIDs) in recipients {
            guard let personID = person.id,
                  let message = compose(Report(
                      periodLabel: period.label,
                      apps: appIDs.compactMap { week.apps[$0] },
                      store: week.store,
                      preferencesLink: "\(base)/me/notifications"
                  ))
            else { continue }
            let key = "developer:\(period.key):\(personID.uuidString)"
            guard await WeeklyDigest.claim(key, on: database, logger: logger) else {
                skipped.append(key)
                continue
            }
            switch await notifier.reach(person: person, message: message) {
            case .delivered:
                delivered += 1
            case .unreachable:
                // 보낼 수단이 없거나 Slack 계정을 찾지 못했다. 매시간 다시 해도 답이 같으니
                // 차지한 채로 둔다. 이번 주 리포트는 이 사람에게 가지 않는다.
                unreachable += 1
            case .failed:
                // 닿지 않았으면 내려놓는다. 다음 시간에 다시 해본다(보낼 때부터 하루 안에서만).
                await WeeklyDigest.unclaim(key, on: database, logger: logger)
                retrying = true
            }
        }
        if retrying {
            // 다른 서버가 먼저 다 했다고 적었어도 이 사람이 남았다. 다음 시간에 다시 모은다.
            await WeeklyDigest.unclaim(doneKey, on: database, logger: logger)
        } else {
            // **다 했다고 먼저 적고, 그 뒤에 건너뛴 사람의 기록이 아직 있는지 본다.** 보내던 다른
            // 서버가 실패해 내려놓았거나 차지하다 오류가 났으면 기록이 없다. 그때 다 했다고
            // 남기면 그 사람은 이번 주에 못 받는다.
            //
            // 순서가 반대면 틈이 생긴다. 여기서 기록을 본 뒤에 다른 서버가 그 사람을 내려놓고
            // "다 했다" 까지 지우면, 그다음 여기서 적은 "다 했다" 가 남는다. 이 순서면 다른
            // 서버가 내려놓은 것이 이 확인보다 앞이면 여기서, 뒤면 그 서버가 "다 했다" 를 지운다.
            _ = await WeeklyDigest.claim(doneKey, on: database, logger: logger)
            for key in skipped {
                if !(await WeeklyDigest.isClaimed(key, on: database, logger: logger)) {
                    await WeeklyDigest.unclaim(doneKey, on: database, logger: logger)
                    break
                }
            }
        }
        if delivered > 0 || unreachable > 0 {
            logger.notice("내 앱 주간 리포트 [\(period.label), 받은 사람 \(delivered)명, 닿을 길이 없는 사람 \(unreachable)명]")
        }
    }

    /// 출시된 앱을 올릴 수 있는 사람들과 그 사람의 앱. 소유자와 멤버다 (`Notifier` 와 같다).
    ///
    /// 관리자는 모든 앱을 올릴 수 있지만 여기 넣지 않는다. 넣으면 관리자는 스토어의 모든
    /// 앱을 한 통에 받는다. 그것은 주간 소식이 한다.
    static func recipients(of appIDs: Set<UUID>, on database: any Database) async throws -> [(User, [UUID])] {
        guard !appIDs.isEmpty else { return [] }
        var apps: [UUID: Set<UUID>] = [:]
        for app in try await App.query(on: database).filter(\.$id ~~ Array(appIDs)).all() {
            guard let appID = app.id else { continue }
            apps[app.$owner.id, default: []].insert(appID)
        }
        for member in try await AppMember.query(on: database).filter(\.$app.$id ~~ Array(appIDs)).all() {
            apps[member.$user.id, default: []].insert(member.$app.id)
        }
        guard !apps.isEmpty else { return [] }
        let people = try await User.query(on: database)
            .filter(\.$id ~~ Array(apps.keys))
            // 탈퇴 처리된 사람은 받지 않는다 (ADR-0061).
            .filter(\.$deactivatedAt == nil)
            .filter(\.$notifyDeveloperReport == true)
            .sort(\.$email)
            .all()
        return people.compactMap { person in
            person.id.flatMap { apps[$0] }.map { (person, Array($0)) }
        }
    }

    /// 이 사람에게 내 앱 주간 리포트 칸을 보여줄까. 올릴 수 있는 앱이 하나라도 있으면.
    ///
    /// 아직 출시하지 않은 앱도 센다. 첫 출시 다음 월요일부터 받을 것을 미리 정할 수 있다.
    /// 스토어 앱은 세지 않는다. 리포트에서 빠지는 앱이다.
    static func hasApps(_ user: User, on request: Request) async throws -> Bool {
        let userID = try user.requireID()
        let storeAppID = try? await request.storeAppSettings().$app.id
        var ids = Set(try await App.query(on: request.db).filter(\.$owner.$id == userID).all().compactMap(\.id))
        ids.formUnion(try await AppMember.query(on: request.db).filter(\.$user.$id == userID).all().map(\.$app.id))
        if let storeAppID { ids.remove(storeAppID) }
        return !ids.isEmpty
    }

    // MARK: - 모으기

    /// 한 주의 숫자. 앱마다 한 줄씩이고, 사람마다 자기 앱 줄만 골라 쓴다.
    struct Week {
        /// 출시된 앱만 있다. 스토어 앱은 없다.
        var apps: [UUID: AppLine]
        var store: Store
    }

    static func gather(
        _ period: WeeklyDigest.Period, now: Date, timeZone: TimeZone, on database: any Database, baseURL: String
    ) async throws -> Week {
        guard let sql = database as? any SQLDatabase else {
            throw Abort(.internalServerError, reason: "내 앱 주간 리포트는 SQL 데이터베이스가 있어야 모읍니다.")
        }
        let base = baseURL.trimmingSuffix("/")
        let storeAppID = try await StoreAppSettings.find(StoreAppSettings.singletonID, on: database)?.$app.id
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now)

        // 출시된 앱마다 가장 높은 출시본과 마지막 출시 시각.
        struct ReleasedRow: Decodable { var app_id: UUID; var name: String; var short_version: String; var last_release: Date }
        let released = try await sql.raw(
            """
            SELECT DISTINCT ON (v.app_id) v.app_id, a.name, v.short_version,
              MAX(v.released_at) OVER (PARTITION BY v.app_id) AS last_release
            FROM versions v JOIN apps a ON a.id = v.app_id
            WHERE v.state = 'released' AND v.released_at IS NOT NULL
            ORDER BY v.app_id, v.build_number DESC
            """
        ).all(decoding: ReleasedRow.self)

        var apps: [UUID: AppLine] = [:]
        for row in released where row.app_id != storeAppID {
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: row.last_release), to: today).day ?? 0
            apps[row.app_id] = AppLine(
                name: row.name,
                link: "\(base)/apps/\(row.app_id.uuidString)",
                version: row.short_version,
                daysSinceRelease: max(0, days)
            )
        }

        struct DownloadRow: Decodable { var app_id: UUID; var installs: Int; var updates: Int }
        for row in try await sql.raw(
            """
            SELECT v.app_id,
              COUNT(d.id) FILTER (WHERE d.kind = 'install') AS installs,
              COUNT(d.id) FILTER (WHERE d.kind = 'update') AS updates
            FROM downloads d JOIN versions v ON v.id = d.version_id
            WHERE d.created_at >= \(bind: period.start) AND d.created_at < \(bind: period.end)
            GROUP BY v.app_id
            """
        ).all(decoding: DownloadRow.self) {
            apps[row.app_id]?.installs = row.installs
            apps[row.app_id]?.updates = row.updates
        }

        // 상세를 본 사람은 기기로 센다 (ADR-0089). 로그인하지 않고 본 기기도 사람이다.
        // 그 앱의 소유자와 멤버가 로그인해 본 것은 뺀다. 자기 앱을 들여다본 것을 "보고 받지
        // 않았다" 로 셀 수 없다.
        struct ViewRow: Decodable { var app_id: UUID; var viewers: Int }
        for row in try await sql.raw(
            """
            SELECT e.app_id, COUNT(DISTINCT e.device_id) AS viewers
            FROM store_client_events e JOIN apps a ON a.id = e.app_id
            WHERE e.kind = \(bind: ClientEventDTO.Kind.appViewed.rawValue)
              AND e.created_at >= \(bind: period.start) AND e.created_at < \(bind: period.end)
              AND (e.user_id IS NULL OR (e.user_id <> a.owner_id AND NOT EXISTS (
                SELECT 1 FROM app_members m WHERE m.app_id = e.app_id AND m.user_id = e.user_id
              )))
            GROUP BY e.app_id
            """
        ).all(decoding: ViewRow.self) {
            apps[row.app_id]?.viewers = row.viewers
        }

        // 앱마다 새 피드백 수와 그 주의 첫 피드백.
        struct FeedbackRow: Decodable { var app_id: UUID; var rating: Int?; var body: String?; var count: Int }
        for row in try await sql.raw(
            """
            SELECT DISTINCT ON (app_id) app_id, rating, body, COUNT(*) OVER (PARTITION BY app_id) AS count
            FROM feedback
            WHERE created_at >= \(bind: period.start) AND created_at < \(bind: period.end)
            ORDER BY app_id, created_at
            """
        ).all(decoding: FeedbackRow.self) {
            apps[row.app_id]?.feedbackCount = row.count
            apps[row.app_id]?.firstFeedback = Quote(rating: row.rating, body: row.body)
        }

        // 스토어 전체 숫자는 관리자 주간 소식과 같은 셈을 쓴다. 두 글이 다른 숫자를 말하지 않게.
        let digest = try await WeeklyDigest.gather(period, now: now, on: database, baseURL: base)
        return Week(
            apps: apps,
            store: Store(installs: digest.installs, updates: digest.updates, newApps: digest.newApps.map(\.app.name))
        )
    }

    // MARK: - 쓰기

    /// 피드백 하나에서 옮길 것.
    struct Quote: Equatable {
        var rating: Int?
        var body: String?
    }

    /// 앱 하나의 지난주.
    struct AppLine: Equatable {
        var name: String
        /// 콘솔의 앱 상세.
        var link: String
        /// 가장 높은 출시본의 버전.
        var version: String
        var installs = 0
        var updates = 0
        /// 상세를 본 서로 다른 기기 수.
        var viewers = 0
        var feedbackCount = 0
        var firstFeedback: Quote?
        /// 마지막 출시가 며칠 전인가. 달력 날짜로 센다. 오늘 냈으면 0.
        var daysSinceRelease: Int

        var isQuiet: Bool {
            installs == 0 && updates == 0 && viewers == 0 && feedbackCount == 0
        }
    }

    struct Store: Equatable {
        var installs: Int
        var updates: Int
        /// 지난주 처음 나온 앱 이름들.
        var newApps: [String]
    }

    /// 한 사람에게 갈 것. 글을 쓰는 쪽(`compose`)은 데이터베이스를 모른다.
    struct Report: Equatable {
        var periodLabel: String
        var apps: [AppLine]
        var store: Store
        /// 내 알림 화면. 끄는 자리를 글에 둔다.
        var preferencesLink: String
    }

    /// 보낼 한 통. 모든 앱이 조용했으면 nil 이다. 조용했다는 것만 알리는 글은 받는 사람이
    /// 다음 주부터 열지 않는다.
    static func compose(_ report: Report) -> NotificationMessage? {
        typealias M = NotificationMarkup
        // 사람이 쓴 글(이름, 버전, 피드백)은 표시 문자를 지우고 넣는다.
        func human(_ value: String) -> String { M.literal(value) }
        func link(_ app: AppLine) -> String { M.link(app.link, human(app.name)) }
        let byName: (AppLine, AppLine) -> Bool = { $0.name < $1.name }

        let active = report.apps.filter { !$0.isQuiet }.sorted(by: byName)
        guard !active.isEmpty else { return nil }

        var sections: [String] = active.map { app in
            var lines = [
                M.strong(link(app)) + " · \(human(app.version))",
                "새로 설치 \(app.installs) · 업데이트 \(app.updates) · 상세를 본 사람 \(app.viewers) · 새 피드백 \(app.feedbackCount)",
            ]
            if app.feedbackCount > 0 {
                let feedback = M.link("\(app.link)#feedback", "피드백 보기")
                if let quote = quote(app.firstFeedback) {
                    let more = app.feedbackCount > 1 ? " 외 \(app.feedbackCount - 1)건" : ""
                    lines.append("\(quote)\(more) · \(feedback)")
                } else {
                    lines.append(feedback)
                }
            }
            var notes: [String] = []
            if app.daysSinceRelease >= staleReleaseDays {
                notes.append("마지막 출시 뒤 \(app.daysSinceRelease)일이 지났습니다.")
            }
            // 본 사람이 없으면 이 문장은 "0명이 들여다보고" 가 된다. 아예 쓰지 않는다.
            if app.viewers > 0, app.installs == 0 {
                notes.append("\(app.viewers)명이 들여다보고 받지 않았습니다. 스크린샷이나 소개를 손보면 도움이 됩니다.")
            }
            if !notes.isEmpty { lines.append(notes.joined(separator: " ")) }
            return lines.joined(separator: "\n")
        }

        let quiet = report.apps.filter(\.isQuiet).sorted(by: byName)
        if !quiet.isEmpty {
            sections.append(quiet.map { app in
                let ago = app.daysSinceRelease == 0 ? "오늘" : "\(app.daysSinceRelease)일 전"
                return "\(link(app)) · 지난주 조용했습니다 · 마지막 출시 \(ago)"
            }.joined(separator: "\n"))
        }

        let store = report.store
        var total = "스토어 전체: 새로 설치 \(store.installs) · 업데이트 \(store.updates) · 새 앱 \(store.newApps.count)"
        if !store.newApps.isEmpty {
            total += " (\(store.newApps.map(human).joined(separator: ", ")))"
        }
        sections.append(total + "\n그만 받으려면 " + M.link(report.preferencesLink, "내 알림") + "에서 끄세요.")

        return NotificationMessage(
            title: "지난주 내 앱 (\(report.periodLabel))",
            body: sections.joined(separator: "\n\n")
        )
    }

    /// 피드백 앞부분. 별점과 글 중 있는 것만. 둘 다 없으면 nil.
    static func quote(_ feedback: Quote?) -> String? {
        guard let feedback else { return nil }
        var parts: [String] = []
        if let rating = feedback.rating { parts.append("★\(rating)") }
        // 줄바꿈은 한 칸으로 접는다. 여러 줄을 옮기면 리포트의 다음 줄과 섞인다.
        let body = NotificationMarkup.literal(feedback.body ?? "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !body.isEmpty {
            let cut = body.count > quoteLimit ? String(body.prefix(quoteLimit)) + "…" : body
            parts.append("“\(cut)”")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}
