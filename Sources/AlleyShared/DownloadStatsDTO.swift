import Foundation

/// 스토어 전체 다운로드 현황 (ADR-0087). 관리자 통계 화면과 같은 숫자에 달별 추이를 더했다.
///
/// **"신규 설치"는 서버가 설치를 본 것이 아니다** (ADR-0086). 같은 사람이 그 앱을
/// 처음 받은 것을 신규 설치, 그 뒤로 받은 것을 업데이트로 센다.
public struct DownloadStatsDTO: Codable, Sendable, Equatable {
    /// 신규 설치와 업데이트 수.
    public struct Counts: Codable, Sendable, Equatable {
        public var installs: Int
        public var updates: Int

        public init(installs: Int = 0, updates: Int = 0) {
            self.installs = installs
            self.updates = updates
        }
    }

    /// 한 달. 달은 서버 시간대로 끊는다 (`timeZone`).
    public struct Month: Codable, Sendable, Equatable {
        /// `2026-12` 꼴.
        public var month: String
        public var installs: Int
        public var updates: Int
        /// 그 달에 무언가를 받아간 사람. 로그인하지 않고 받은 줄은 세지 않는다.
        public var people: Int

        public init(month: String, installs: Int = 0, updates: Int = 0, people: Int = 0) {
            self.month = month
            self.installs = installs
            self.updates = updates
            self.people = people
        }
    }

    /// 앱 하나.
    public struct AppRow: Codable, Sendable, Equatable {
        public var appID: UUID
        public var name: String
        /// 확정 전 임시값이면 nil 이다 (ADR-0034).
        public var bundleID: String?
        /// 스토어 앱 자신인가. 스토어 앱은 스스로 업데이트하므로 업데이트 수가 다른 앱과
        /// 뜻이 다르다. 견줄 때 따로 본다.
        public var isStoreApp: Bool
        public var all: Counts
        /// 최근 `recentDays` 일.
        public var recent: Counts
        /// 오래된 달부터. `months` 와 같은 달들이다.
        public var months: [Month]

        public init(
            appID: UUID,
            name: String,
            bundleID: String?,
            isStoreApp: Bool,
            all: Counts,
            recent: Counts,
            months: [Month]
        ) {
            self.appID = appID
            self.name = name
            self.bundleID = bundleID
            self.isStoreApp = isStoreApp
            self.all = all
            self.recent = recent
            self.months = months
        }
    }

    public var recentDays: Int
    /// 달을 끊은 시간대. `Asia/Seoul` 같은 이름.
    public var timeZone: String
    public var all: Counts
    public var recent: Counts
    /// 한 번이라도 무언가를 받아간 사람 수. 로그인하지 않고 받은 줄은 세지 않는다.
    public var activePeople: Int
    /// 스토어 전체, 오래된 달부터. 이번 달은 아직 끝나지 않았다.
    public var months: [Month]
    /// 신규 설치가 많은 순.
    public var apps: [AppRow]

    public init(
        recentDays: Int,
        timeZone: String,
        all: Counts,
        recent: Counts,
        activePeople: Int,
        months: [Month],
        apps: [AppRow]
    ) {
        self.recentDays = recentDays
        self.timeZone = timeZone
        self.all = all
        self.recent = recent
        self.activePeople = activePeople
        self.months = months
        self.apps = apps
    }

    /// 볼 수 있는 달 수. 기본과 상한.
    public static let defaultMonths = 6
    public static let maximumMonths = 24
}
