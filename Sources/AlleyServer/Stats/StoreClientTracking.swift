import AlleyShared
import Fluent
import Foundation
import SQLKit
import Vapor

/// 스토어 앱의 기기 머리글을 보고 그 맥이 언제 무엇을 했는지 남긴다 (ADR-0089).
///
/// **요청을 더 받지 않는다.** 스토어 앱이 원래 보내던 요청에 머리글 하나가 얹혀 올 뿐이다.
/// 머리글이 없거나 어긋나면 아무것도 하지 않는다.
///
/// 인증보다 바깥에 둔다. 401 도 남겨야 "로그인이 풀린 채로 쓰는 맥"을 알 수 있고,
/// 그 401 은 안쪽(라우트 가드나 `UserTokenAuthenticator`)에서 던져진다. 인증 결과는
/// 안쪽이 끝난 뒤 `request.auth` 와 상태 코드로 본다.
///
/// **쓰기가 요청을 망치지 않는다.** 실패는 로그만 남기고 삼킨다. 같은 기기가 같은
/// 상태로 계속 오면 `resolution` 안에서는 다시 쓰지 않는다 (`StoreClientSightings`).
///
/// **API 경로에서 404 가 아닌 응답만 남긴다.** 머리글은 누구나 꾸며 보낼 수 있다. 아무
/// 주소에나 랜덤 기기 ID 를 실어 보내 표를 불리는 길을 좁힌다. 스토어 앱은 API 만 부른다.
struct StoreClientTracker: AsyncMiddleware {
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        guard request.url.path.hasPrefix(APIPath.apiRoot + "/"),
              let raw = request.headers.first(name: StoreClientHeader.name)
        else {
            return try await next.respond(to: request)
        }
        guard let client = StoreClientHeader(parsing: raw) else {
            request.logger.debug("기기 머리글을 읽지 못해 무시합니다")
            return try await next.respond(to: request)
        }

        let response: Response
        do {
            response = try await next.respond(to: request)
        } catch {
            let status = (error as? any AbortError)?.status ?? .internalServerError
            await record(client, status: status, on: request)
            throw error
        }
        await record(client, status: response.status, on: request)
        return response
    }

    private func record(_ client: StoreClientHeader, status: HTTPResponseStatus, on request: Request) async {
        guard status != .notFound else { return }
        let auth: StoreClientSighting.Auth
        if status == .unauthorized {
            auth = .signedOut
        } else if request.auth.has(User.self) {
            auth = .signedIn
        } else {
            auth = .unknown
        }
        let sighting = StoreClientSighting(
            client: client,
            userID: auth == .signedIn ? request.auth.get(User.self)?.id : nil,
            auth: auth
        )
        await StoreClientRecorder.record(sighting, on: request)
    }
}

/// 요청 하나에서 본 것.
struct StoreClientSighting: Sendable, Equatable {
    enum Auth: Sendable, Equatable {
        /// 인증된 요청이었다.
        case signedIn
        /// 401 을 받았다.
        case signedOut
        /// 인증이 필요 없는 요청이라 알 수 없다 (`/meta` 등).
        case unknown
    }

    var client: StoreClientHeader
    var userID: UUID?
    var auth: Auth
}

enum StoreClientRecorder {
    /// 같은 상태를 다시 쓰기까지 기다리는 시간. 사람 토큰의 마지막 사용 시각과 같다.
    static let resolution: TimeInterval = UserTokenAuthenticator.usageResolution
    /// 쓰기에 실패한 기기를 다시 쓰기까지 기다리는 시간.
    static let failureBackoff: TimeInterval = 30

    static func record(_ sighting: StoreClientSighting, now: Date = Date(), on request: Request) async {
        let timeZone = TimeZone.current
        let day = dayLabel(now, timeZone: timeZone)
        let sightings = request.application.storeClientSightings
        guard await sightings.shouldWrite(sighting, day: day, now: now) else {
            return
        }
        do {
            try await write(sighting, now: now, timeZone: timeZone, on: request.db)
        } catch {
            // 곧바로 다시 쓰지 않는다. 데이터베이스가 아프면 그 기기의 요청마다 실패할 쓰기를
            // 기다리게 된다. `failureBackoff` 동안은 건너뛰고 그 뒤에 다시 쓴다.
            await sightings.failed(sighting.client.deviceID, now: now)
            request.logger.warning("스토어 앱 기기 기록을 남기지 못했습니다: \(error)")
        }
    }

    static func write(
        _ sighting: StoreClientSighting,
        now: Date,
        timeZone: TimeZone,
        on database: any Database
    ) async throws {
        guard let sql = database as? any SQLDatabase else { return }
        let client = sighting.client
        let foreground = client.mode == .foreground
        let signedIn = sighting.auth == .signedIn
        let signedOut = sighting.auth == .signedOut
        // 그 상태가 아니면 NULL 을 넣고, 갱신할 때 COALESCE 로 예전 값을 지킨다.
        let foregroundAt: Date? = foreground ? now : nil
        let backgroundAt: Date? = foreground ? nil : now
        let signedInAt: Date? = signedIn ? now : nil
        let signedOutAt: Date? = signedOut ? now : nil

        // 사람은 로그인한 요청에서만 바꾼다. 로그아웃된 뒤에도 마지막 사람을 남겨야
        // "누가 로그인이 풀린 채로 있나"를 알 수 있다.
        try await sql.raw(
            """
            INSERT INTO store_clients (
                device_id, user_id, build, os_version, first_seen_at, last_seen_at,
                last_foreground_at, last_background_at, last_signed_in_at, last_signed_out_at
            ) VALUES (
                \(bind: client.deviceID), \(bind: sighting.userID), \(bind: client.build), \(bind: client.osVersion),
                \(bind: now), \(bind: now),
                \(bind: foregroundAt), \(bind: backgroundAt), \(bind: signedInAt), \(bind: signedOutAt)
            )
            ON CONFLICT (device_id) DO UPDATE SET
                user_id = COALESCE(EXCLUDED.user_id, store_clients.user_id),
                build = EXCLUDED.build,
                os_version = EXCLUDED.os_version,
                last_seen_at = EXCLUDED.last_seen_at,
                last_foreground_at = COALESCE(EXCLUDED.last_foreground_at, store_clients.last_foreground_at),
                last_background_at = COALESCE(EXCLUDED.last_background_at, store_clients.last_background_at),
                last_signed_in_at = COALESCE(EXCLUDED.last_signed_in_at, store_clients.last_signed_in_at),
                last_signed_out_at = COALESCE(EXCLUDED.last_signed_out_at, store_clients.last_signed_out_at)
            """
        ).run()

        try await sql.raw(
            """
            INSERT INTO store_client_days (device_id, day, user_id, foreground, background, signed_in, signed_out)
            VALUES (
                \(bind: client.deviceID), CAST(\(bind: dayLabel(now, timeZone: timeZone)) AS date), \(bind: sighting.userID),
                \(bind: foreground), \(bind: !foreground), \(bind: signedIn), \(bind: signedOut)
            )
            ON CONFLICT (device_id, day) DO UPDATE SET
                user_id = COALESCE(EXCLUDED.user_id, store_client_days.user_id),
                foreground = store_client_days.foreground OR EXCLUDED.foreground,
                background = store_client_days.background OR EXCLUDED.background,
                signed_in = store_client_days.signed_in OR EXCLUDED.signed_in,
                signed_out = store_client_days.signed_out OR EXCLUDED.signed_out
            """
        ).run()
    }

    /// `2026-12-21` 꼴. 날은 서버 시간대로 끊는다.
    static func dayLabel(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

/// 기기마다 마지막으로 쓴 것을 프로세스 안에 들고 있는다.
///
/// 스토어 앱은 창을 열면 목록·아이콘·스크린샷을 한꺼번에 부른다. 그때마다 두 표에
/// upsert 를 끼우면 읽기만 하는 요청의 왕복이 늘어난다. 같은 날, 같은 빌드·모드,
/// 새로 알게 된 인증 상태가 없으면 `resolution` 안에서는 건너뛴다.
///
/// 서버가 여러 대면 각자 따로 기억한다. 한 기기가 대수만큼 더 쓰일 뿐 틀리지 않는다.
actor StoreClientSightings {
    private struct Entry {
        var sighting: StoreClientSighting
        var day: String
        var writtenAt: Date
        /// 쓰기에 실패했으면 이때까지 건너뛴다.
        var retryAfter: Date?
    }

    /// 들고 있을 기기 수.
    ///
    /// **넘쳐도 통째로 비우지 않는다.** 꾸민 기기 ID 를 쏟아부을 때 통째로 비우면 정상
    /// 기기까지 기억을 잃고 요청마다 다시 쓴다. 넘치면 이미 기한이 지난 것만 버리고,
    /// 그래도 차 있으면 처음 보는 기기는 기억하지 않는다(쓰기는 한다).
    private let capacity: Int
    private var entries: [UUID: Entry] = [:]

    init(capacity: Int = 10_000) {
        self.capacity = capacity
    }

    func shouldWrite(_ sighting: StoreClientSighting, day: String, now: Date) -> Bool {
        let id = sighting.client.deviceID
        if let retryAfter = entries[id]?.retryAfter, now < retryAfter {
            return false
        }
        if let last = entries[id],
           last.retryAfter == nil,
           now.timeIntervalSince(last.writtenAt) < StoreClientRecorder.resolution,
           last.day == day,
           last.sighting.client == sighting.client,
           // 인증을 모르는 요청은 새로 알려주는 것이 없다.
           sighting.auth == .unknown
            || (sighting.auth == last.sighting.auth && sighting.userID == last.sighting.userID)
        {
            return false
        }
        if entries[id] == nil, entries.count >= capacity {
            entries = entries.filter { now.timeIntervalSince($0.value.writtenAt) < StoreClientRecorder.resolution }
            guard entries.count < capacity else { return true }
        }
        // 인증을 모르는 요청은 기억한 인증 상태를 덮지 않는다.
        var remembered = sighting
        if sighting.auth == .unknown, let last = entries[id] {
            remembered.auth = last.sighting.auth
            remembered.userID = last.sighting.userID
        }
        entries[id] = Entry(sighting: remembered, day: day, writtenAt: now)
        return true
    }

    /// 쓰기에 실패했다. `failureBackoff` 동안 그 기기는 건너뛰고, 그 뒤에는 상태가 같아도 쓴다.
    func failed(_ deviceID: UUID, now: Date) {
        guard var entry = entries[deviceID] else { return }
        entry.retryAfter = now.addingTimeInterval(StoreClientRecorder.failureBackoff)
        entries[deviceID] = entry
    }

    var count: Int { entries.count }
}

extension Application {
    private struct StoreClientSightingsKey: StorageKey {
        typealias Value = StoreClientSightings
    }

    var storeClientSightings: StoreClientSightings {
        if let existing = storage[StoreClientSightingsKey.self] { return existing }
        let sightings = StoreClientSightings()
        storage[StoreClientSightingsKey.self] = sightings
        return sightings
    }
}

/// 스토어 앱 기기와 행동 이벤트를 담는 표 (ADR-0089).
///
/// IP 는 담지 않는다. 기기 ID 는 스토어 앱이 만든 랜덤 값이다.
public struct CreateStoreClients: AsyncMigration {
    public init() {}

    public func prepare(on database: any Database) async throws {
        guard let sql = database as? any SQLDatabase else {
            throw MigrationError.needsSQLDatabase
        }
        try await sql.raw(
            """
            CREATE TABLE store_clients (
                device_id UUID PRIMARY KEY,
                user_id UUID REFERENCES users(id) ON DELETE SET NULL,
                build TEXT NOT NULL,
                os_version TEXT NOT NULL,
                first_seen_at TIMESTAMPTZ NOT NULL,
                last_seen_at TIMESTAMPTZ NOT NULL,
                last_foreground_at TIMESTAMPTZ,
                last_background_at TIMESTAMPTZ,
                last_signed_in_at TIMESTAMPTZ,
                last_signed_out_at TIMESTAMPTZ
            )
            """
        ).run()
        try await sql.raw("CREATE INDEX store_clients_last_seen_idx ON store_clients (last_seen_at)").run()

        try await sql.raw(
            """
            CREATE TABLE store_client_days (
                device_id UUID NOT NULL REFERENCES store_clients(device_id) ON DELETE CASCADE,
                day DATE NOT NULL,
                user_id UUID REFERENCES users(id) ON DELETE SET NULL,
                foreground BOOLEAN NOT NULL DEFAULT FALSE,
                background BOOLEAN NOT NULL DEFAULT FALSE,
                signed_in BOOLEAN NOT NULL DEFAULT FALSE,
                signed_out BOOLEAN NOT NULL DEFAULT FALSE,
                PRIMARY KEY (device_id, day)
            )
            """
        ).run()
        try await sql.raw("CREATE INDEX store_client_days_day_idx ON store_client_days (day)").run()

        // 이벤트는 기기 표를 참조하지 않는다. 기기를 처음 본 요청이 이벤트 요청이면
        // 기기 줄은 응답 뒤에야 생긴다. 앱도 참조하지 않는다. 앱을 지워도 숫자는 남긴다.
        try await sql.raw(
            """
            CREATE TABLE store_client_events (
                id UUID PRIMARY KEY,
                device_id UUID NOT NULL,
                user_id UUID REFERENCES users(id) ON DELETE SET NULL,
                kind TEXT NOT NULL,
                notification TEXT,
                app_id UUID,
                created_at TIMESTAMPTZ NOT NULL
            )
            """
        ).run()
        try await sql.raw(
            "CREATE INDEX store_client_events_created_idx ON store_client_events (created_at)"
        ).run()
        // 기기·날 상한(`ClientEventController.dailyLimit`)을 셀 때 쓴다.
        try await sql.raw(
            "CREATE INDEX store_client_events_device_idx ON store_client_events (device_id, created_at)"
        ).run()
    }

    public func revert(on database: any Database) async throws {
        guard let sql = database as? any SQLDatabase else {
            throw MigrationError.needsSQLDatabase
        }
        try await sql.raw("DROP TABLE IF EXISTS store_client_events").run()
        try await sql.raw("DROP TABLE IF EXISTS store_client_days").run()
        try await sql.raw("DROP TABLE IF EXISTS store_clients").run()
    }
}
