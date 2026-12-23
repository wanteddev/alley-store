import AlleyShared
import Fluent
import Foundation
import SQLKit

/// 스토어 앱 사용 현황을 센다 (ADR-0089).
///
/// 기기·일별 표(`store_clients`, `store_client_days`)와 이벤트 표를 읽는다. 날은
/// `timeZone` 으로 끊고, 오늘까지 `days` 일을 본다.
enum StoreUsageStats {
    static func usage(
        days: Int,
        now: Date = Date(),
        timeZone: TimeZone,
        on database: any Database
    ) async throws -> StoreUsageDTO {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now)
        func start(daysBack count: Int) -> Date {
            calendar.date(byAdding: .day, value: -(count - 1), to: today) ?? today
        }
        func label(_ date: Date) -> String {
            StoreClientRecorder.dayLabel(date, timeZone: timeZone)
        }

        let windowStart = start(daysBack: days)
        // 끝도 처음에 정한다. 조회하는 사이 자정이 지나면 다음 날 것이 합계에만 끼고 일별에는 빠진다.
        let windowEnd = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        let todayLabel = label(today)
        let labels = (0..<days).reversed().compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: today).map(label)
        }
        var result = StoreUsageDTO(
            days: days,
            timeZone: timeZone.identifier,
            devices: 0,
            last7Days: .init(),
            last30Days: .init(),
            signedOutDevices: 0,
            builds: [],
            osVersions: [],
            daily: labels.map { StoreUsageDTO.Day(day: $0) },
            events: [],
            topViewedApps: []
        )
        guard let sql = database as? any SQLDatabase else { return result }

        // 기간별 기기와 사람. 사람은 로그인한 채로 본 날만 센다.
        let start7 = label(start(daysBack: 7))
        let start30 = label(start(daysBack: 30))
        let windowLabel = label(windowStart)
        let earliest = min(windowLabel, start7, start30)
        if let row = try await sql.raw(
            """
            SELECT
                COUNT(DISTINCT device_id) FILTER (WHERE day >= CAST(\(bind: windowLabel) AS date)) AS devices,
                COUNT(DISTINCT device_id) FILTER (WHERE day >= CAST(\(bind: start7) AS date)) AS devices7,
                COUNT(DISTINCT user_id) FILTER (WHERE day >= CAST(\(bind: start7) AS date) AND signed_in) AS people7,
                COUNT(DISTINCT device_id) FILTER (WHERE day >= CAST(\(bind: start30) AS date)) AS devices30,
                COUNT(DISTINCT user_id) FILTER (WHERE day >= CAST(\(bind: start30) AS date) AND signed_in) AS people30
              FROM store_client_days
             WHERE day >= CAST(\(bind: earliest) AS date)
               AND day <= CAST(\(bind: todayLabel) AS date)
            """
        ).first() {
            result.devices = int(row, "devices")
            result.last7Days = .init(devices: int(row, "devices7"), people: int(row, "people7"))
            result.last30Days = .init(devices: int(row, "devices30"), people: int(row, "people30"))
        }

        // 마지막 상태가 로그아웃인 기기. 401 을 받은 뒤로 로그인한 요청이 없는 것이다.
        if let row = try await sql.raw(
            """
            SELECT COUNT(*) AS n FROM store_clients
             WHERE last_seen_at >= \(bind: windowStart)
               AND last_signed_out_at IS NOT NULL
               AND (last_signed_in_at IS NULL OR last_signed_out_at > last_signed_in_at)
            """
        ).first() {
            result.signedOutDevices = int(row, "n")
        }

        result.builds = try await shares(of: "build", since: windowStart, on: sql)
        result.osVersions = try await shares(of: "os_version", since: windowStart, on: sql)

        // 일별 기기.
        var daily = Dictionary(uniqueKeysWithValues: result.daily.map { ($0.day, $0) })
        for row in try await sql.raw(
            """
            SELECT to_char(day, 'YYYY-MM-DD') AS day,
                   COUNT(*) FILTER (WHERE foreground) AS foreground_devices,
                   COUNT(DISTINCT user_id) FILTER (WHERE foreground AND signed_in) AS foreground_people,
                   COUNT(*) FILTER (WHERE background AND NOT foreground) AS background_only,
                   COUNT(*) FILTER (WHERE signed_in) AS signed_in,
                   COUNT(*) FILTER (WHERE signed_out) AS signed_out
              FROM store_client_days
             WHERE day >= CAST(\(bind: windowLabel) AS date)
               AND day <= CAST(\(bind: todayLabel) AS date)
             GROUP BY day
            """
        ).all() {
            guard let key = try? row.decode(column: "day", as: String.self), var entry = daily[key] else { continue }
            entry.foreground = .init(devices: int(row, "foreground_devices"), people: int(row, "foreground_people"))
            entry.backgroundOnlyDevices = int(row, "background_only")
            entry.signedInDevices = int(row, "signed_in")
            entry.signedOutDevices = int(row, "signed_out")
            daily[key] = entry
        }

        // 이벤트. 날과 종류별로 세고, 기간 합계는 여기서 더한다.
        struct EventKey: Hashable {
            var kind: ClientEventDTO.Kind
            var notification: ClientEventDTO.Notification?
        }
        var totals: [EventKey: Int] = [:]
        for row in try await sql.raw(
            """
            SELECT to_char(created_at AT TIME ZONE \(bind: timeZone.identifier), 'YYYY-MM-DD') AS day,
                   kind, notification, COUNT(*) AS n
              FROM store_client_events
             WHERE created_at >= \(bind: windowStart)
               AND created_at < \(bind: windowEnd)
             GROUP BY 1, 2, 3
            """
        ).all() {
            guard let key = try? row.decode(column: "day", as: String.self),
                  let kind = (try? row.decode(column: "kind", as: String.self)).flatMap(ClientEventDTO.Kind.init)
            else { continue }
            let notification = (try? row.decode(column: "notification", as: String?.self))
                .flatMap { $0 }
                .flatMap(ClientEventDTO.Notification.init)
            let count = int(row, "n")
            totals[EventKey(kind: kind, notification: notification), default: 0] += count
            daily[key]?.events.append(.init(kind: kind, notification: notification, count: count))
        }
        result.daily = labels.compactMap { label in
            daily[label].map { day in
                var day = day
                day.events.sort(by: eventOrder)
                return day
            }
        }
        result.events = totals
            .map { StoreUsageDTO.EventCount(kind: $0.key.kind, notification: $0.key.notification, count: $0.value) }
            .sorted(by: eventOrder)

        // 상세를 많이 연 앱. 없는 앱 ID 는 뺀다. 로그인 없이 받는 경로라 아무 ID 나 올 수 있다.
        // 한 기기가 여러 번 연 것보다 여러 기기가 연 것을 앞에 둔다. 한 기기가 부풀린
        // 숫자가 순위를 차지하지 않게 한다.
        result.topViewedApps = try await sql.raw(
            """
            SELECT e.app_id AS app_id, a.name AS name,
                   COUNT(*) AS views, COUNT(DISTINCT e.device_id) AS devices
              FROM store_client_events e
              JOIN apps a ON a.id = e.app_id
             WHERE e.kind = \(bind: ClientEventDTO.Kind.appViewed.rawValue)
               AND e.app_id IS NOT NULL
               AND e.created_at >= \(bind: windowStart)
               AND e.created_at < \(bind: windowEnd)
             GROUP BY e.app_id, a.name
             ORDER BY devices DESC, views DESC, e.app_id
             LIMIT \(unsafeRaw: String(StoreUsageDTO.topAppsLimit))
            """
        ).all().compactMap { row in
            guard let appID = try? row.decode(column: "app_id", as: UUID.self) else { return nil }
            return StoreUsageDTO.ViewedApp(
                appID: appID,
                name: (try? row.decode(column: "name", as: String.self)) ?? "",
                views: int(row, "views"),
                devices: int(row, "devices")
            )
        }
        return result
    }

    /// 최근 본 기기의 마지막 값별 기기 수. 많은 순.
    private static func shares(
        of column: String,
        since: Date,
        on sql: any SQLDatabase
    ) async throws -> [StoreUsageDTO.Share] {
        try await sql.raw(
            """
            SELECT \(ident: column) AS value, COUNT(*) AS devices
              FROM store_clients
             WHERE last_seen_at >= \(bind: since)
             GROUP BY \(ident: column)
             ORDER BY devices DESC, value
            """
        ).all().compactMap { row in
            guard let value = try? row.decode(column: "value", as: String.self) else { return nil }
            return StoreUsageDTO.Share(value: value, devices: int(row, "devices"))
        }
    }

    /// 종류 선언 순서, 그다음 알림 선언 순서. 매번 같은 순서로 나가야 견주기 쉽다.
    private static func eventOrder(_ lhs: StoreUsageDTO.EventCount, _ rhs: StoreUsageDTO.EventCount) -> Bool {
        let kinds = ClientEventDTO.Kind.allCases
        let notifications = ClientEventDTO.Notification.allCases
        let left = (kinds.firstIndex(of: lhs.kind) ?? 0, lhs.notification.flatMap(notifications.firstIndex) ?? -1)
        let right = (kinds.firstIndex(of: rhs.kind) ?? 0, rhs.notification.flatMap(notifications.firstIndex) ?? -1)
        return left < right
    }

    private static func int(_ row: any SQLRow, _ column: String) -> Int {
        (try? row.decode(column: column, as: Int.self)) ?? 0
    }
}
