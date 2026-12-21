import Fluent
import Vapor

/// 버전을 출시한다. 웹 콘솔과 API 가 모두 여기를 지난다 (ADR-0075).
///
/// **출시가 일어나는 곳을 하나로 모은다.** MCP 는 API 를 부르므로, 웹과 API 두
/// 핸들러가 이것을 부르면 모든 갈래가 같은 규칙을 지난다. 갈래마다 따로 붙이면 한
/// 곳에서 빠진다. 실제로 번들 ID 검사가 웹에만 있었다.
enum VersionRelease {
    /// 권한 확인은 부르는 쪽이 한다. 세션과 배포 토큰이 확인하는 방법이 다르다.
    ///
    /// `announce` 가 true 이면 저장한 뒤 앱의 출시 소식 채널에 알린다. 앱의 첫 출시이면
    /// 묻지 않고 스토어의 새 앱 출시 채널에도 알린다 (ADR-0091). 스토어 앱은
    /// 알리지 않는다. 스스로 업데이트하고, 공유 링크도 상세가 아니라 설치 페이지로 간다.
    /// 돌려주는 것은 출시 소식을 실제로 올린 채널 이름들이다. 출시 직후 화면이 "어디에
    /// 알렸는지" 를 말하는 데 쓴다 (이슈 #64).
    @discardableResult
    static func release(_ version: Version, announce: Bool, on request: Request) async throws -> [String] {
        // 번들 ID 가 확정되지 않은 앱은 출시할 수 없다 (ADR-0034).
        //
        // 스토어 앱은 `CFBundleIdentifier` 로 설치 여부를 판단한다. 임시값인 채로
        // 내보내면 받은 사람의 맥에서 영영 "설치 안 됨" 으로 남고, 업데이트도
        // 잡히지 않는다. 받아간 뒤에 고쳐도 이미 나간 것은 되돌릴 수 없다.
        guard !version.app.bundleIDPending else {
            throw Abort(
                .conflict,
                reason: """
                    번들 ID 가 아직 확정되지 않아 출시할 수 없습니다. 서명 워커가 \
                    번들을 열어 번들 ID 를 읽어야 확정됩니다. 서명이 실패했다면 \
                    고친 뒤 다시 올리세요.
                    """
            )
        }

        // 출시하기 전에 센다. 저장한 뒤에 세면 이 버전이 끼어 언제나 업데이트가 된다.
        // 알리지 않기를 골라도 센다. 새 앱 출시 채널은 묻지 않고 첫 출시를 올린다 (ADR-0091).
        let isFirstRelease = try await ReleaseNews.isFirstRelease(of: version, on: request.db)

        try version.transition(to: .released)
        try await version.save(on: request.db)

        guard announce || isFirstRelease else { return [] }
        // 여기서 던지면 출시는 저장됐는데 오류가 돌아간다. CI 는 실패로 알고 다시
        // 출시하려다 409 를 받는다. 스토어 앱인지 모르겠으면 알리지 않는다.
        let storeAppID: UUID?
        do {
            storeAppID = try await request.storeAppSettings().$app.id
        } catch {
            request.logger.warning(
                "스토어 앱인지 확인하지 못해 출시 소식을 보내지 않습니다 [\(version.app.bundleID), 이유: \(error)]"
            )
            return []
        }
        // 스토어 앱이 아직 없는 스토어도 있다. 그때 nil 은 "스토어 앱이 아니다" 다.
        guard storeAppID != version.$app.id else { return [] }
        var delivered: [String] = []
        if announce {
            delivered = await ReleaseNews.announce(
                version, of: version.app, isFirstRelease: isFirstRelease, on: request
            )
        }
        // 앱 채널과 겹쳐도 두 곳 모두 간다. 앱 채널은 그 앱을 쓰는 사람들, 이쪽은 스토어
        // 전체가 보는 곳이다.
        if isFirstRelease {
            await NewAppNews.announce(version, of: version.app, on: request)
        }
        return delivered
    }

    /// 알리지 않고 출시한 버전의 소식을 나중에 보낸다 (이슈 #81, ADR-0082).
    ///
    /// **가장 최근 출시본만 받는다.** 옛 버전의 소식이 뒤늦게 올라가면 사람들이 받는
    /// 버전과 글이 어긋난다. 이미 알린 버전은 `ReleaseNews.announce` 가 한 번 더 막는다.
    /// 돌려주는 것은 실제로 올린 채널 이름들이다. 비어 있으면 한 곳에도 못 보냈다.
    static func announceLater(_ version: Version, on request: Request) async throws -> [String] {
        guard version.state == .released else {
            throw Abort(.conflict, reason: "출시된 버전만 출시 소식을 보낼 수 있습니다.")
        }
        guard version.announcedAt == nil else {
            throw Abort(.conflict, reason: "이미 출시 소식을 보낸 버전입니다.")
        }
        let latest = try await App.latestReleasedVersion(ofApp: version.$app.id, on: request.db)
        guard try latest?.requireID() == version.requireID() else {
            throw Abort(.conflict, reason: "가장 최근에 출시한 버전만 출시 소식을 보낼 수 있습니다.")
        }
        guard try await request.storeAppSettings().$app.id != version.$app.id else {
            throw Abort(.conflict, reason: "스토어 앱은 출시 소식을 보내지 않습니다.")
        }
        return await ReleaseNews.announce(
            version,
            of: version.app,
            isFirstRelease: try await ReleaseNews.isFirstRelease(of: version, on: request.db),
            on: request
        )
    }

    /// 출시 철회. 배포 가능하지만 비공개인 `ready` 로 돌아간다. 저장은 부르는 쪽이 한다.
    ///
    /// 알린 시각(`announcedAt`)은 지우지 않는다. 다시 출시해도 같은 소식이 두 번
    /// 올라가지 않게 한다 (ADR-0075).
    static func unrelease(_ version: Version) throws {
        try version.transition(to: .ready)
        version.releasedAt = nil
    }
}
