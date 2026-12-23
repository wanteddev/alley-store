import AlleyShared
import Fluent
import Vapor

/// 운영 알림을 어디로 보낼지 정하는 화면.
///
/// **여기서 정하는 것은 스토어 전체에 걸린 것뿐이다.** 워커가 조용해지거나 인증서가
/// 만료될 때 가는 운영 알림과, 어떤 앱이든 처음 출시되면 올리는 새 앱 출시 채널
/// (ADR-0091)이다.
///
/// 앱 채널(앱 상세 > 알림)과 개인 알림(내 알림)은 각자 다른 화면에 있다. 셋은
/// 받는 사람도 정하는 사람도 다르다. 한 화면에 모으면 저장 버튼 하나가 세 가지
/// 뜻을 갖는다.
///
/// 전역 알림 대상은 지금까지 API 로만 만들 수 있었다. 화면이 없으니 아무도 만들어
/// 두지 않았고, 그래서 워커가 죽어도 아무 데도 가지 않았다.
struct AdminNotificationPagesController: RouteCollection, Sendable {
    func boot(routes: any RoutesBuilder) throws {
        let pages = routes
            .grouped(SessionAuthenticator(), User.guardMiddleware())
            .grouped("admin", "notifications")

        pages.get(use: page)
        pages.post("target", use: submitTarget)
        pages.post("targets", use: addTarget)
        pages.post("targets", ":targetID", "remove", use: removeTarget)
        pages.post("new-app-channel", use: saveNewAppChannel)
        pages.post("new-app-channel", "delete", use: removeNewAppChannel)
    }

    @Sendable
    func page(request: Request) async throws -> View {
        _ = try request.requireAdmin()
        return try await render(error: nil, on: request)
    }

    /// 채널이냐 관리자 개인이냐.
    @Sendable
    func submitTarget(request: Request) async throws -> Response {
        let admin = try request.requireAdmin()
        let values = try request.content.decode(OperationalTargetValues.self)
        guard let target = AlertDelivery(rawValue: values.target ?? "") else {
            throw Abort(.badRequest, reason: "알 수 없는 값입니다: \(values.target ?? "")")
        }
        // 받아 봐야 아무 데도 가지 않는 설정이 저장되고, 관리자는 골라뒀으니 받고
        // 있다고 믿는다. 오류 화면으로 보내지 않고 이 화면에 이유만 띄운다.
        if target == .people, !request.application.canReachPeople {
            let view = try await render(
                error: "Slack 봇도 메일도 연결되어 있지 않아 관리자 개인에게 보낼 수 없습니다.",
                on: request
            )
            let response = Response(status: .conflict)
            response.headers.contentType = .html
            response.body = .init(buffer: view.data)
            return response
        }

        let settings = try await request.storeSettings()
        settings.operationalAlerts = target
        settings.$updatedBy.id = try admin.requireID()
        try await settings.save(on: request.db)
        request.logger.notice(
            "운영 알림 대상 변경 [\(target.rawValue), 관리자: \(admin.email)]"
        )
        return request.redirect(to: "/admin/notifications")
    }

    @Sendable
    func addTarget(request: Request) async throws -> Response {
        let admin = try request.requireAdmin()
        let values = try request.content.decode(NotificationTargetFormValues.self)
        do {
            _ = try await NotificationTargets.create(
                CreateNotificationTargetRequest(
                    name: values.name ?? "",
                    endpoint: values.endpoint ?? ""
                ),
                appID: nil,
                by: admin,
                on: request.db,
                logger: request.logger
            )
        } catch let abort as any AbortError where abort.status.code < 500 {
            // 주소를 잘못 적은 경우다. 목록을 그대로 두고 왜 안 되는지만 위에 띄운다.
            let view = try await render(error: abort.reason, on: request)
            let response = Response(status: abort.status)
            response.headers.contentType = .html
            response.body = .init(buffer: view.data)
            return response
        }
        return request.redirect(to: "/admin/notifications")
    }

    @Sendable
    func removeTarget(request: Request) async throws -> Response {
        _ = try request.requireAdmin()
        guard let targetID = request.parameters.get("targetID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "대상 ID 형식이 올바르지 않습니다.")
        }
        try await NotificationTargets.remove(targetID, appID: nil, on: request.db)
        return request.redirect(to: "/admin/notifications")
    }

    /// 새 앱 출시 채널을 정한다. 하나뿐이라 새로 넣으면 앞의 것을 갈아끼운다 (ADR-0091).
    ///
    /// **넣을 때 봇이 그 채널에 있는지 본다.** 봇을 초대하지 않은 채널을 받아두면 첫
    /// 출시 때에야 실패를 알게 되고, 그 앱의 첫 출시 소식은 다시 올릴 길이 없다.
    @Sendable
    func saveNewAppChannel(request: Request) async throws -> Response {
        let admin = try request.requireAdmin()
        let input = (try? request.content.decode(ReleaseChannelFormValues.self))?.channel ?? ""

        guard let bot = request.application.slackBot else {
            return try await newAppChannelError(
                "Slack 봇이 연결되어 있지 않아 새 앱 소식을 보낼 수 없습니다.", status: .conflict, on: request
            )
        }
        guard !input.trimmingCharacters(in: .whitespaces).isEmpty else {
            return try await newAppChannelError(
                "채널 이름이 비어 있습니다. #mac-apps 처럼 적으세요.", status: .badRequest, on: request
            )
        }
        let channel: SlackBot.Channel
        do {
            channel = try await bot.findChannel(input)
        } catch let error as SlackBot.BotError {
            return try await newAppChannelError(error.description, status: .badRequest, on: request)
        }
        guard channel.isMember else {
            let handle = await request.application.slackBotHandle().map { "@\($0)" } ?? "스토어 봇"
            return try await newAppChannelError(
                "#\(channel.name) 에 \(handle) 봇이 없습니다. 채널에서 /invite \(handle) 를 보낸 뒤 다시 저장하세요.",
                status: .conflict, on: request
            )
        }

        let settings = try await request.storeSettings()
        if settings.newAppChannelID != channel.id {
            settings.newAppChannelID = channel.id
            settings.newAppChannelLastSentAt = nil
            settings.newAppChannelLastError = nil
        }
        settings.newAppChannelName = channel.name
        settings.$updatedBy.id = try admin.requireID()
        try await settings.save(on: request.db)
        request.logger.notice("새 앱 출시 채널 [#\(channel.name), 관리자: \(admin.email)]")
        return request.redirect(to: "/admin/notifications#new-app-channel")
    }

    @Sendable
    func removeNewAppChannel(request: Request) async throws -> Response {
        let admin = try request.requireAdmin()
        let settings = try await request.storeSettings()
        settings.newAppChannelID = nil
        settings.newAppChannelName = nil
        settings.newAppChannelLastSentAt = nil
        settings.newAppChannelLastError = nil
        settings.$updatedBy.id = try admin.requireID()
        try await settings.save(on: request.db)
        request.logger.notice("새 앱 출시 채널 지움 [관리자: \(admin.email)]")
        return request.redirect(to: "/admin/notifications#new-app-channel")
    }

    private func newAppChannelError(
        _ message: String, status: HTTPResponseStatus, on request: Request
    ) async throws -> Response {
        let view = try await render(error: nil, newAppChannelError: message, on: request)
        let response = Response(status: status)
        response.headers.contentType = .html
        response.body = .init(buffer: view.data)
        return response
    }

    private func render(
        error: String?, newAppChannelError: String? = nil, on request: Request
    ) async throws -> View {
        let settings = try await request.storeSettings()
        let targets = try await NotificationTarget.query(on: request.db)
            .filter(\.$app.$id == nil)
            .sort(\.$name)
            .all()
        let adminCount = try await User.query(on: request.db)
            .filter(\.$role == .admin)
            // 실제로 받는 사람 수와 같아야 한다 (`Notifier.notifyAdmins`).
            .filter(\.$deactivatedAt == nil)
            .count()
        let botReady = request.application.slackBot != nil

        return try await request.view.render(
            "admin-notifications",
            AdminNotificationsContext(
                page: try await request.pageContext(adminTab: .notifications),
                alerts: AlertDeliveryContext(
                    target: settings.operationalAlerts.rawValue,
                    // 사람에게 보낼 수단이 없으면 개별 전송을 골라도 아무 데도 가지
                    // 않는다. 고르기 전에 알려야 한다.
                    canReachPeople: request.application.canReachPeople,
                    peopleName: "스토어 관리자에 개별전송",
                    peopleNote: "스토어 관리자 \(adminCount)명에게 개별로 보냅니다.",
                    saveAction: "/admin/notifications/target",
                    channelAction: "/admin/notifications/targets",
                    channels: AlertDeliveryContext.channels(targets) { id in
                        "/admin/notifications/targets/\(id.uuidString)/remove"
                    },
                    error: error
                ),
                newAppChannel: NewAppChannelContext(
                    botReady: botReady,
                    botHandle: botReady ? await request.application.slackBotHandle() : nil,
                    channel: settings.newAppChannelID == nil ? nil : AlertChannelRow(
                        name: "#\(settings.newAppChannelName ?? settings.newAppChannelID ?? "")",
                        lastSentAt: settings.newAppChannelLastSentAt.map { DateStyle.minute.string(from: $0) },
                        lastError: settings.newAppChannelLastError,
                        deletePath: "/admin/notifications/new-app-channel/delete"
                    ),
                    saveAction: "/admin/notifications/new-app-channel",
                    error: newAppChannelError
                )
            )
        ).get()
    }
}

struct AdminNotificationsContext: Encodable {
    var page: PageContext
    /// 보내는 방법. 앱 알림 화면과 같은 부품을 쓴다 (ADR-0059).
    var alerts: AlertDeliveryContext
    var newAppChannel: NewAppChannelContext
}

/// "새 앱 출시 채널" 섹션이 쓰는 값 (ADR-0091). 앱 상세의 출시 소식 섹션과 모양을 맞춘다.
struct NewAppChannelContext: Encodable {
    var botReady: Bool
    /// 채널에 초대할 봇의 핸들. 못 물어봤으면 nil.
    var botHandle: String?
    /// 등록된 채널. 하나뿐이다.
    var channel: AlertChannelRow?
    var saveAction: String
    var error: String?
}

struct OperationalTargetValues: Codable {
    var target: String?
}

extension OperationalTargetValues: Content {}
