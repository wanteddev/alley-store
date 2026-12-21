import AlleyShared
import Fluent
import Foundation
import SQLKit
import Vapor

/// 스토어 앱의 행동 이벤트를 받는다 (ADR-0089).
///
/// **로그인 없이도 받는다.** "로그인이 풀렸다" 알림을 누른 사람은 로그인돼 있지 않다.
/// 그것을 세지 못하면 그 알림이 사람을 돌아오게 하는지 알 수 없다. 토큰이 있고
/// 유효하면 그 사람과 잇는다.
///
/// 기기 머리글은 꼭 있어야 한다. 이벤트는 기기 단위로 센다.
struct ClientEventController: RouteCollection {
    /// 본문 상한. 이벤트 50개가 넉넉히 들어간다.
    static let maximumBodySize: Vapor.ByteCount = "16kb"

    func boot(routes: any RoutesBuilder) throws {
        routes
            .grouped(SessionAuthenticator())
            .on(
                .POST,
                APIPath.clientEvents.pathComponents,
                body: .collect(maxSize: Self.maximumBodySize),
                use: record
            )
    }

    /// 앱이 보낸 그대로. 모르는 kind 를 400 으로 돌려보내지 않으려고 문자열로 받는다.
    /// 새 빌드가 이벤트 종류를 늘렸을 때 서버가 아직 모르면 그것만 버리고 나머지는 남긴다.
    private struct Incoming: Decodable {
        var kind: String
        var notification: String?
        var appID: UUID?
    }

    private struct IncomingBatch: Decodable {
        var events: [Incoming]
    }

    @Sendable
    func record(request: Request) async throws -> HTTPStatus {
        guard let raw = request.headers.first(name: StoreClientHeader.name),
              let client = StoreClientHeader(parsing: raw)
        else {
            throw Abort(.badRequest, reason: "기기 머리글이 없거나 올바르지 않습니다.")
        }
        let batch = try request.content.decode(IncomingBatch.self)
        guard batch.events.count <= ClientEventsRequest.maximumEvents else {
            throw Abort(
                .badRequest,
                reason: "이벤트는 한 번에 \(ClientEventsRequest.maximumEvents)개까지 보낼 수 있습니다."
            )
        }

        let events = batch.events.compactMap { incoming -> ClientEventDTO? in
            guard let kind = ClientEventDTO.Kind(rawValue: incoming.kind) else { return nil }
            var event = ClientEventDTO(kind: kind)
            switch kind {
            case .notificationShown, .notificationTapped:
                // 어느 알림인지 모르면 셀 수 없다.
                guard let notification = incoming.notification
                    .flatMap(ClientEventDTO.Notification.init(rawValue:))
                else { return nil }
                event.notification = notification
            case .appViewed:
                guard let appID = incoming.appID else { return nil }
                event.appID = appID
            case .signedIn:
                break
            }
            return event
        }
        guard !events.isEmpty, let sql = request.db as? any SQLDatabase else { return .noContent }

        let userID = request.auth.get(User.self)?.id
        let now = Date()
        var insert = sql.insert(into: "store_client_events")
            .columns("id", "device_id", "user_id", "kind", "notification", "app_id", "created_at")
        for event in events {
            insert = insert.values(
                SQLBind(UUID()),
                SQLBind(client.deviceID),
                SQLBind(userID),
                SQLBind(event.kind.rawValue),
                SQLBind(event.notification?.rawValue),
                SQLBind(event.appID),
                SQLBind(now)
            )
        }
        try await insert.run()
        return .noContent
    }
}
