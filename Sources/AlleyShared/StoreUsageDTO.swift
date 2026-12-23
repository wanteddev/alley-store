import Foundation

/// 스토어 앱 사용 현황 (ADR-0089). 관리자만 받는다.
///
/// **기기는 머리글 기준이다.** 스토어 앱이 요청마다 싣는 랜덤 기기 ID 로 센다. 추정이
/// 아니지만 머리글을 싣는 빌드부터 쌓이므로, 예전 빌드를 쓰는 맥은 잡히지 않는다.
/// 날은 서버 시간대(`timeZone`)로 끊고, 오늘은 아직 끝나지 않은 날이다.
public struct StoreUsageDTO: Codable, Sendable, Equatable {
    /// 기기와 사람 수.
    public struct Reach: Codable, Sendable, Equatable {
        public var devices: Int
        /// 로그인한 채로 본 사람. 로그인하지 않은 기기는 사람으로 세지 않는다.
        public var people: Int

        public init(devices: Int = 0, people: Int = 0) {
            self.devices = devices
            self.people = people
        }
    }

    /// 값 하나에 기기 몇 대. 빌드·macOS 분포에 쓴다.
    public struct Share: Codable, Sendable, Equatable {
        public var value: String
        public var devices: Int

        public init(value: String, devices: Int) {
            self.value = value
            self.devices = devices
        }
    }

    /// 이벤트 건수.
    public struct EventCount: Codable, Sendable, Equatable {
        public var kind: ClientEventDTO.Kind
        public var notification: ClientEventDTO.Notification?
        public var count: Int

        public init(kind: ClientEventDTO.Kind, notification: ClientEventDTO.Notification?, count: Int) {
            self.kind = kind
            self.notification = notification
            self.count = count
        }
    }

    /// 하루.
    public struct Day: Codable, Sendable, Equatable {
        /// `2026-12-21` 꼴.
        public var day: String
        /// 요청 시점에 스토어 앱이 앞에 있던(활성 앱이던) 기기와 사람. 하루 활성
        /// 사용자(DAU)에 가깝다. 창을 띄워둔 채 뒤에서 도는 확인은 여기 들지 않는다.
        public var foreground: Reach
        /// 스토어 앱이 앞에 온 적 없이 뒤에서만 요청한 기기. 창 없는 백그라운드 확인과
        /// 창을 띄워둔 채 다른 앱을 쓰는 동안의 확인이 여기 든다.
        public var backgroundOnlyDevices: Int
        /// 그날 로그인한 채로 요청을 보낸 기기.
        public var signedInDevices: Int
        /// 그날 401 을 받은 기기. 로그인이 풀린 채로 무언가를 시도한 것이다.
        public var signedOutDevices: Int
        public var events: [EventCount]

        public init(
            day: String,
            foreground: Reach = Reach(),
            backgroundOnlyDevices: Int = 0,
            signedInDevices: Int = 0,
            signedOutDevices: Int = 0,
            events: [EventCount] = []
        ) {
            self.day = day
            self.foreground = foreground
            self.backgroundOnlyDevices = backgroundOnlyDevices
            self.signedInDevices = signedInDevices
            self.signedOutDevices = signedOutDevices
            self.events = events
        }
    }

    /// 상세를 많이 연 앱. 지금 있는 앱만 싣는다.
    public struct ViewedApp: Codable, Sendable, Equatable {
        public var appID: UUID
        public var name: String
        public var views: Int
        /// 연 기기 수. 순위는 이것이 먼저다.
        public var devices: Int

        public init(appID: UUID, name: String, views: Int, devices: Int) {
            self.appID = appID
            self.name = name
            self.views = views
            self.devices = devices
        }
    }

    public var days: Int
    /// 날을 끊은 시간대. `Asia/Seoul` 같은 이름.
    public var timeZone: String
    /// 최근 `days` 일 안에 요청을 보낸 기기. 지금 깔려 쓰이는 기기 수로 본다.
    public var devices: Int
    public var last7Days: Reach
    public var last30Days: Reach
    /// 최근 `days` 일 안에 본 기기 중 마지막 상태가 로그아웃(401)인 기기.
    public var signedOutDevices: Int
    /// 최근 `days` 일 안에 본 기기의 마지막 빌드. 많은 순.
    public var builds: [Share]
    /// 같은 기기의 macOS 버전. 많은 순.
    public var osVersions: [Share]
    /// 오래된 날부터, 빈 날도 0 으로 채운다. 마지막이 오늘이다.
    public var daily: [Day]
    /// 기간 전체의 이벤트 건수.
    public var events: [EventCount]
    /// 상세를 많이 연 앱, 연 기기가 많은 순으로 최대 `topAppsLimit` 개.
    public var topViewedApps: [ViewedApp]

    public init(
        days: Int,
        timeZone: String,
        devices: Int,
        last7Days: Reach,
        last30Days: Reach,
        signedOutDevices: Int,
        builds: [Share],
        osVersions: [Share],
        daily: [Day],
        events: [EventCount],
        topViewedApps: [ViewedApp]
    ) {
        self.days = days
        self.timeZone = timeZone
        self.devices = devices
        self.last7Days = last7Days
        self.last30Days = last30Days
        self.signedOutDevices = signedOutDevices
        self.builds = builds
        self.osVersions = osVersions
        self.daily = daily
        self.events = events
        self.topViewedApps = topViewedApps
    }

    /// 볼 수 있는 날 수. 기본과 상한.
    public static let defaultDays = 30
    public static let maximumDays = 90
    public static let topAppsLimit = 10
}
