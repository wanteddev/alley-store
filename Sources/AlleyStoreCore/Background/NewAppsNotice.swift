import AlleyShared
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
        guard let seen else { return (nil, remember) }

        let fresh = released
            .filter { app in
                !seen.contains(app.id.uuidString) && !isSelf(app) && installed[app.bundleID] == nil
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return (notice(for: fresh), remember)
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
                appID: first.id
            )
        }
        let limit = UpdateNotice.namedLimit
        let names = fresh.prefix(limit).map(\.name).joined(separator: ", ")
        let rest = fresh.count - limit
        let who = rest > 0 ? "\(names) 외 \(rest)개" : names
        return NewAppsNotice(title: "새 앱이 나왔습니다", body: "\(who). \(prompt)", appID: nil)
    }
}
