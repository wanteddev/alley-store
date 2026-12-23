import Foundation

/// 스토어 앱이 서버에 남기는 행동 하나 (ADR-0089).
///
/// 요청마다 실리는 기기 머리글(`StoreClientHeader`)로는 "창을 열었다"까지만 안다.
/// 알림을 띄웠는지, 눌렀는지, 어느 앱 상세를 봤는지는 따로 보내야 안다.
public struct ClientEventDTO: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// 알림을 띄웠다. 어느 알림인지는 `notification`.
        case notificationShown
        /// 알림을 눌렀다.
        case notificationTapped
        /// 앱 상세를 열었다. 어느 앱인지는 `appID`.
        case appViewed
        /// 로그인했다 (토큰 교환 성공).
        case signedIn
    }

    /// 어느 알림인가.
    public enum Notification: String, Codable, Sendable, CaseIterable {
        /// 받아둔 앱의 업데이트.
        case updates
        /// 새로 올라온 앱.
        case newApps
        /// 로그인이 풀렸다.
        case signedOut
    }

    public var kind: Kind
    public var notification: Notification?
    public var appID: UUID?

    public init(kind: Kind, notification: Notification? = nil, appID: UUID? = nil) {
        self.kind = kind
        self.notification = notification
        self.appID = appID
    }

    public static func notificationShown(_ notification: Notification) -> Self {
        Self(kind: .notificationShown, notification: notification)
    }

    public static func notificationTapped(_ notification: Notification) -> Self {
        Self(kind: .notificationTapped, notification: notification)
    }

    public static func appViewed(_ appID: UUID) -> Self {
        Self(kind: .appViewed, appID: appID)
    }

    public static let signedIn = Self(kind: .signedIn)
}

/// `POST /api/v1/client-events` 의 본문.
public struct ClientEventsRequest: Codable, Sendable, Equatable {
    public var events: [ClientEventDTO]

    public init(events: [ClientEventDTO]) {
        self.events = events
    }

    /// 한 번에 보낼 수 있는 이벤트 수. 넘으면 서버가 400 을 준다.
    public static let maximumEvents = 50
}
