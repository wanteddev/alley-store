import AlleyShared
import CryptoKit
import Foundation

/// 스토어 앱이 꺼져 있을 때 띄울 새 앱 알림 (ADR-0088).
///
/// 스토어 앱을 열지 않는 사람은 새 앱이 나와도 모른다. 업데이트 알림(`UpdateNotice`)과
/// 같은 자리에서 같은 목록을 보고 고른다. 여기에는 네트워크도 알림 센터도 없다.
struct NewAppsNotice: Equatable {
    var title: String
    var body: String
    /// 앱이 하나면 그 앱. 알림을 누르면 그 앱 화면을 연다 (`AppLinkInbox`).
    var appID: UUID?
    /// 알림 센터에서 이 알림을 가리키는 이름의 뒷부분. 알린 앱들로 정한다.
    ///
    /// 알림마다 다르게 둔다. 같은 이름이면 아직 보지 않은 앞 알림을 다음 알림이 지운다.
    /// 같은 앱들이면 같은 이름이라, 다시 보내도 겹쳐 쌓이지 않는다.
    var identifier: String


    /// 알릴 것과, 알린 뒤 기억해 둘 본 앱.
    ///
    /// **처음에는 알리지 않는다.** 본 앱 기억이 아예 없으면(`seen == nil`) 지금 목록이
    /// 전부 새 앱이다. 스토어에 앱이 스무 개 있다고 스무 개가 나왔다고 알리면 거짓말이다.
    /// 지금 목록을 기억만 하고 다음부터 새로 생긴 것만 알린다.
    ///
    /// 출시본이 없는 앱, 이 맥에 깔린 앱, 스토어 앱 자신은 알리지 않는다. 깔린 앱과 스토어
    /// 앱은 이미 아는 앱이라 기억에는 넣는다. 나중에 지워도 새 앱으로 알리지 않는다.
    /// 출시본이 없는 앱은 기억에 넣지 않는다. 출시되면 그때 알린다.
    static func plan(
        apps: [AppDTO],
        installed: [String: InstalledApp],
        isSelf: (AppDTO) -> Bool,
        seen: Set<String>?
    ) -> (notice: NewAppsNotice?, remember: Set<String>) {
        let released = apps.filter { $0.latestReleasedVersion != nil }
        let remember = (seen ?? []).union(released.map(\.id.uuidString))
        let fresh = fresh(apps: apps, installed: installed, isSelf: isSelf, seen: seen)
        return (notice(for: fresh), remember)
    }

    /// 아직 모르는 출시 앱. 이름순이다. 기억이 아예 없으면 없다고 본다 (위 `plan` 참조).
    ///
    /// 알림은 이것만 알린다. 한 번 알린 앱은 기억에 들어가 다시 알리지 않는다.
    static func fresh(
        apps: [AppDTO],
        installed: [String: InstalledApp],
        isSelf: (AppDTO) -> Bool,
        seen: Set<String>?
    ) -> [AppDTO] {
        listed(apps: apps, installed: installed, isSelf: isSelf, seen: seen, now: nil)
    }

    /// 출시 뒤 이 기간 안의 앱은 본 적이 있어도 메뉴 막대의 새 앱에 남는다 (ADR-0090).
    static let recentPeriod: TimeInterval = 7 * 24 * 60 * 60

    /// 첫 출시가 `now` 기준 `recentPeriod` 안인가. 첫 출시 시각을 모르면(예전 서버) 아니다.
    static func isRecentlyReleased(_ app: AppDTO, now: Date) -> Bool {
        guard let first = app.firstReleasedAt else { return false }
        let elapsed = now.timeIntervalSince(first)
        return elapsed >= 0 && elapsed < recentPeriod
    }

    /// 메뉴 막대 패널과 배지(메뉴 막대, Dock)가 보여줄 새 앱. 이름순이다.
    ///
    /// 알림이 고르는 것(`fresh`)에 **출시 7일 안의 앱**을 더한다. 창이 앞에 있을 때 목록에
    /// 한 번 비친 앱은 본 앱으로 기억되는데, 그것만으로 패널에서 사라지면 사람은 새 앱을 본
    /// 줄도 모르고 놓친다. 7일이 지나면 알림과 같이 모르는 것만 남는다. 둘이 같은 함수를
    /// 지나므로 출시본이 없는 앱, 깔린 앱, 스토어 앱 자신은 어느 쪽에도 나오지 않는다.
    ///
    /// `now` 가 nil 이면 기간을 보지 않는다(알림).
    static func listed(
        apps: [AppDTO],
        installed: [String: InstalledApp],
        isSelf: (AppDTO) -> Bool,
        seen: Set<String>?,
        now: Date?
    ) -> [AppDTO] {
        apps
            .filter { app in
                guard app.latestReleasedVersion != nil, !isSelf(app), installed[app.bundleID] == nil
                else { return false }
                if let now, isRecentlyReleased(app, now: now) { return true }
                guard let seen else { return false }
                return !seen.contains(app.id.uuidString)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// 알림 문구. 하나면 그 앱 이름과 소개를, 여럿이면 이름을 적는다.
    static func notice(for fresh: [AppDTO]) -> NewAppsNotice? {
        guard let first = fresh.first else { return nil }
        let prompt = "눌러서 살펴보세요."
        if fresh.count == 1 {
            let summary = first.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return NewAppsNotice(
                title: "\(Josa.subject(appName: first.name)) 나왔습니다",
                body: summary.isEmpty ? prompt : "\(summary) \(prompt)",
                appID: first.id,
                identifier: first.id.uuidString
            )
        }
        let limit = UpdateNotice.namedLimit
        let names = fresh.prefix(limit).map(\.name).joined(separator: ", ")
        let rest = fresh.count - limit
        let who = rest > 0 ? "\(names) 외 \(rest)개" : names
        // 여럿이면 앱 ID 를 늘어놓기엔 길어 정렬한 ID 들의 지문으로 줄인다.
        let ids = fresh.map(\.id.uuidString).sorted().joined(separator: ",")
        let digest = SHA256.hash(data: Data(ids.utf8)).map { String(format: "%02x", $0) }.joined()
        return NewAppsNotice(
            title: "새 앱이 나왔습니다", body: "\(who). \(prompt)", appID: nil, identifier: digest
        )
    }
}
