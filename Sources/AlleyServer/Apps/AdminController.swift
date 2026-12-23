import AlleyShared
import Fluent
import Foundation
import Vapor

/// 관리자 전용 경로. 스토어 설정과 사용자 역할.
///
/// 실제 규칙은 `AdminOperations` 에 있다. 웹 콘솔의 관리자 화면이 같은 코드를 지난다.
public struct AdminController: RouteCollection, Sendable {
    public init() {}

    public func boot(routes: any RoutesBuilder) throws {
        let admin = routes
            .grouped(SessionAuthenticator(), User.guardMiddleware())
            .grouped(APIPath.adminRoot.pathComponents)

        admin.get("settings", use: readSettings)
        admin.patch("settings", use: updateSettings)
        admin.get("users", use: listUsers)
        admin.patch("users", ":userID", use: updateUserRole)
        admin.get("workers", use: listWorkers)
        admin.post("workers", use: registerWorker)
        admin.delete("workers", ":workerID", use: revokeWorker)
        admin.get("stats", "downloads", use: downloadStats)
        admin.get("stats", "clients", use: clientStats)
    }

    // MARK: - 스토어 앱 사용 현황

    /// 스토어 앱 기기와 행동 이벤트 집계 (ADR-0089). MCP `store_usage` 가 읽는다.
    @Sendable
    func clientStats(request: Request) async throws -> StoreUsageDTO {
        _ = try request.requireAdmin()
        let requested = try request.query.get(Int?.self, at: APIPath.daysQueryItem)
            ?? StoreUsageDTO.defaultDays
        guard (1...StoreUsageDTO.maximumDays).contains(requested) else {
            throw Abort(
                .badRequest,
                reason: "days 는 1 에서 \(StoreUsageDTO.maximumDays) 사이여야 합니다."
            )
        }
        return try await StoreUsageStats.usage(days: requested, timeZone: .current, on: request.db)
    }

    // MARK: - 다운로드 현황

    /// 관리자 통계 화면과 같은 숫자에 달별 추이를 더한 것 (ADR-0087).
    ///
    /// 화면은 사람이 보고, 이것은 MCP 로 에이전트가 읽는다. 스토어가 조용해졌을 때 "언제부터,
    /// 어느 앱에서" 를 물으려면 누적과 최근 30일만으로는 모자란다.
    @Sendable
    func downloadStats(request: Request) async throws -> DownloadStatsDTO {
        _ = try request.requireAdmin()
        let requested = try request.query.get(Int?.self, at: APIPath.monthsQueryItem)
            ?? DownloadStatsDTO.defaultMonths
        guard (1...DownloadStatsDTO.maximumMonths).contains(requested) else {
            throw Abort(
                .badRequest,
                reason: "months 는 1 에서 \(DownloadStatsDTO.maximumMonths) 사이여야 합니다."
            )
        }

        let timeZone = TimeZone.current
        let overview = try await DownloadStats.overview(on: request.db)
        let monthly = try await DownloadStats.monthly(
            count: requested, timeZone: timeZone, on: request.db
        )
        let storeAppID = try await request.storeAppSettings().$app.id

        func counts(_ value: DownloadStats.Counts) -> DownloadStatsDTO.Counts {
            DownloadStatsDTO.Counts(installs: value.installs, updates: value.updates)
        }

        return DownloadStatsDTO(
            recentDays: DownloadStats.recentDays,
            timeZone: timeZone.identifier,
            all: counts(overview.all),
            recent: counts(overview.recent),
            activePeople: overview.activePeople,
            months: monthly.storeMonths(),
            apps: overview.rows.map { row in
                DownloadStatsDTO.AppRow(
                    appID: row.appID,
                    name: row.appName,
                    // 확정 전 임시값은 내보내지 않는다 (ADR-0034).
                    bundleID: AppRegistration.isProvisional(row.bundleID) ? nil : row.bundleID,
                    isStoreApp: row.appID == storeAppID,
                    all: counts(row.all),
                    recent: counts(row.recent),
                    months: monthly.months(ofApp: row.appID)
                )
            }
        )
    }

    // MARK: - 스토어 설정

    @Sendable
    func readSettings(request: Request) async throws -> StoreSettingsDTO {
        _ = try request.requireAdmin()
        return try await request.storeSettings().toDTO()
    }

    @Sendable
    func updateSettings(request: Request) async throws -> StoreSettingsDTO {
        let admin = try request.requireAdmin()
        let payload = try request.content.decode(UpdateStoreSettingsRequest.self)
        let settings = try await request.storeSettings()

        try await AdminOperations.updateSettings(
            payload,
            of: settings,
            by: admin,
            on: request.db,
            logger: request.logger
        )
        return settings.toDTO()
    }

    // MARK: - 사용자 역할

    @Sendable
    func listUsers(request: Request) async throws -> [UserDTO] {
        _ = try request.requireAdmin()
        return try await User.query(on: request.db)
            .sort(\.$email)
            .all()
            .map { try $0.toDTO() }
    }

    @Sendable
    func updateUserRole(request: Request) async throws -> UserDTO {
        let admin = try request.requireAdmin()
        let target = try await request.findUser()
        let payload = try request.content.decode(UpdateUserRoleRequest.self)

        try await AdminOperations.changeRole(
            of: target,
            to: payload.role,
            by: admin,
            on: request.db,
            logger: request.logger
        )
        return try target.toDTO()
    }

    // MARK: - 워커

    @Sendable
    func listWorkers(request: Request) async throws -> [WorkerDTO] {
        _ = try request.requireAdmin()
        return try await Worker.query(on: request.db)
            .sort(\.$name)
            .all()
            .map { try $0.toDTO() }
    }

    @Sendable
    func registerWorker(request: Request) async throws -> Response {
        let admin = try request.requireAdmin()
        let payload = try request.content.decode(CreateWorkerRequest.self)
        let created = try await AdminOperations.registerWorker(
            named: payload.name,
            by: admin,
            on: request.db,
            logger: request.logger
        )

        let response = Response(status: .created)
        try response.content.encode(created)
        return response
    }

    @Sendable
    func revokeWorker(request: Request) async throws -> WorkerDTO {
        let admin = try request.requireAdmin()
        guard let workerID = request.parameters.get("workerID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "워커 ID 형식이 올바르지 않습니다.")
        }
        let worker = try await AdminOperations.revokeWorker(
            workerID,
            by: admin,
            on: request.db,
            logger: request.logger
        )
        return try worker.toDTO()
    }
}

extension Request {
    /// 경로 파라미터의 사용자를 찾는다. 없으면 404.
    func findUser() async throws -> User {
        guard let id = parameters.get("userID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "사용자 ID 형식이 올바르지 않습니다.")
        }
        guard let user = try await User.find(id, on: db) else {
            throw Abort(.notFound, reason: "사용자를 찾을 수 없습니다.")
        }
        return user
    }
}

extension WorkerDTO: Content {}
extension CreateWorkerRequest: Content {}
extension CreatedWorker: Content {}
extension StoreSettingsDTO: Content {}
extension UpdateStoreSettingsRequest: Content {}
extension UpdateUserRoleRequest: Content {}
extension DownloadStatsDTO: Content {}
extension StoreUsageDTO: Content {}
