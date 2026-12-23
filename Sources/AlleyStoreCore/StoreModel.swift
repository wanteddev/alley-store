import AlleyShared
import AppKit
import Foundation
import Observation

/// 앱 전체가 보는 상태.
///
/// 화면은 이 하나만 읽는다. 붙는 중, 로그인 전, 목록을 보는 중이 모두 같은 창에서
/// 이어지므로 상태를 나눠 들고 있으면 어느 것이 진짜인지 흐려진다.
@MainActor
@Observable
final class StoreModel {
    /// 지금 앱이 서 있는 자리.
    enum Phase: Equatable {
        /// 아직 서버에 붙지 못했다. 처음 뜬 직후이거나 연결에 실패한 뒤다.
        case connecting
        /// 서버에 붙었지만 로그인하지 않았다.
        case signedOut(StoreMeta)
        case ready(StoreMeta, UserDTO)
    }

    /// 앱 하나를 설치하는 동안의 진행 상황.
    enum Progress: Equatable {
        case downloading(Double)
        case verifying
        case installing
    }

    private(set) var phase: Phase = .connecting
    private(set) var apps: [AppDTO] = []
    private(set) var installed: [String: InstalledApp] = [:]
    private(set) var isLoading = false
    /// 브라우저에서 로그인이 끝나기를 기다리는 중인지.
    ///
    /// 로그인은 앱 밖에서 일어난다. 이것이 없으면 브라우저를 닫아버린 사람이 앱에서
    /// 아무 표시도 보지 못하고, 무엇을 다시 눌러야 하는지도 모른다.
    private(set) var isWaitingForBrowser = false
    /// 앱별 진행 상황. 목록에서 여러 개를 동시에 받을 수 있다.
    private(set) var progress: [UUID: Progress] = [:]

    var errorMessage: String?
    /// 방금 무엇을 했는지 알리는 한 줄. 설치가 끝났다는 것 정도.
    ///
    /// **잠깐 보였다가 사라진다** (`announce`). 예전에는 다음 설치를 시작할 때까지
    /// 툴바에 남아서, 한참 뒤에 본 사람은 그것이 언제 일인지 알 수 없었다.
    private(set) var statusMessage: String?
    private var statusDismissal: Task<Void, Never>?

    /// 알림이 머무는 시간. 한 줄을 읽기에 충분하고, 다음 일을 가리지 않을 만큼.
    static let statusDuration: Duration = .seconds(4)

    /// 알림을 띄우고 잠시 뒤 거둔다. 연달아 오면 마지막 것만 남기고 시간을 다시 잰다.
    func announce(_ message: String) {
        statusDismissal?.cancel()
        statusMessage = message
        statusDismissal = Task { [weak self] in
            try? await Task.sleep(for: Self.statusDuration)
            guard !Task.isCancelled else { return }
            self?.statusMessage = nil
        }
    }

    // MARK: - 연결

    /// 서버와의 연결을 알리는 배너의 상태.
    enum ConnectionNotice: Equatable {
        /// 서버에 닿지 못했다. 다시 붙을 때까지 떠 있다.
        case lost
        /// 끊겼다가 다시 붙었다. 잠깐 떴다가 사라진다.
        case restored
    }

    /// 지금 띄울 연결 배너. 없으면 배너도 없다.
    ///
    /// 연결 실패는 얼럿으로 띄우지 않는다. 30분마다 배경에서 목록을 읽으므로, 잠자기에서
    /// 깨거나 사내망을 벗어나면 사람이 아무것도 하지 않았는데 얼럿이 뜨고, 닫아도 다음
    /// 차례에 또 떴다. 연결은 사람이 고칠 수 있는 오류가 아니라 상태라서 배너로 둔다.
    private(set) var connectionNotice: ConnectionNotice?
    /// 다시 시도하는 중인지. 배너가 버튼 대신 진행 표시를 띄운다.
    private(set) var isReconnecting = false
    private var restoredDismissal: Task<Void, Never>?
    private var reconnectLoop: Task<Void, Never>?

    /// 다시 붙었다는 배너가 머무는 시간. 테스트가 줄여 쓸 수 있게 인스턴스에 둔다.
    var restoredNoticeDuration: Duration = .seconds(3)
    /// 끊긴 동안 다시 붙어보는 간격. 처음에는 촘촘히, 오래 끊기면 성기게.
    static let reconnectDelays: [Duration] = [.seconds(3), .seconds(6), .seconds(12), .seconds(30)]

    /// 서버에 닿지 못해서 난 실패인지.
    ///
    /// 서버가 답을 준 실패(4xx, 5xx, 해석 실패)는 아니다. 그것은 다시 붙어도 그대로라
    /// 배너로 "자동으로 다시 붙습니다" 라고 하면 거짓말이 된다.
    ///
    /// 스토어 서버로 보낸 요청(`StoreClient`)만 본다. 내려받기는 스토리지에서 받아서
    /// 거기서 난 `URLError` 는 스토어와 무관하고, 사람이 누른 설치가 실패했다는 것을
    /// 배너로 바꾸면 실패했다는 말을 아무도 듣지 못한다. 그것은 얼럿으로 둔다.
    nonisolated static func isConnectionFailure(_ error: any Error) -> Bool {
        guard case StoreClient.ClientError.unreachable(_, let code) = error else { return false }
        // URLSession 이 `URLError` 가 아닌 것을 던지는 일은 드물다. 닿지 못한 것으로 본다.
        guard let code else { return true }
        // 인증서·TLS 실패도 닿지 못한 것이지만 기다린다고 낫지 않는다. 원인을 얼럿으로 보인다.
        switch code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost,
             .cannotFindHost, .dnsLookupFailed, .timedOut, .dataNotAllowed,
             .internationalRoamingOff:
            return true
        default:
            return false
        }
    }

    /// 실패를 알린다. 서버에 닿지 못한 것이면 배너로, 나머지는 얼럿으로.
    func report(_ error: any Error) {
        // 거둔 요청은 실패가 아니다. 알릴 것이 없다.
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        guard Self.isConnectionFailure(error) else {
            // 서버가 답을 줬다면 연결은 된 것이다. 끊긴 배너를 걷어야 재시도가 멈춘다.
            // 걷지 않으면 프록시가 502 를 주는 동안 재시도마다 얼럿이 뜬다.
            if case StoreClient.ClientError.server = error { markConnectionRestored() }
            if case StoreClient.ClientError.malformedResponse = error { markConnectionRestored() }
            errorMessage = error.localizedDescription
            return
        }
        markConnectionLost()
    }

    /// 연결이 끊겼다고 표시하고, 다시 붙을 때까지 주기적으로 붙어본다.
    ///
    /// 붙기 전 화면(`connecting`)에서는 띄우지 않는다. 그 화면이 통째로 실패를 말한다.
    func markConnectionLost() {
        guard phase != .connecting else { return }
        restoredDismissal?.cancel()
        connectionNotice = .lost
        guard reconnectLoop == nil else { return }
        reconnectLoop = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                let delay = Self.reconnectDelays[min(attempt, Self.reconnectDelays.count - 1)]
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self, self.connectionNotice == .lost else { break }
                await self.reconnect()
                attempt += 1
            }
            // 취소됐으면 취소한 쪽이 이미 비웠다. 그 사이 새로 건 주기를 지우면 안 된다.
            if !Task.isCancelled { self?.reconnectLoop = nil }
        }
    }

    /// 요청 하나가 서버에 닿았다. 끊겨 있었으면 다시 붙었다고 알린다.
    func markConnectionRestored() {
        guard connectionNotice == .lost else { return }
        reconnectLoop?.cancel()
        reconnectLoop = nil
        connectionNotice = .restored
        let duration = restoredNoticeDuration
        restoredDismissal = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, self?.connectionNotice == .restored else { return }
            self?.connectionNotice = nil
        }
    }

    /// 연결 배너를 걷는다. 화면이 바뀌어 배너가 뜻을 잃었을 때.
    private func clearConnectionNotice() {
        reconnectLoop?.cancel()
        reconnectLoop = nil
        restoredDismissal?.cancel()
        connectionNotice = nil
    }

    /// 다시 붙어본다. 배너의 "다시 시도" 와 끊긴 동안의 주기가 여기로 온다.
    func reconnect() async {
        guard !isReconnecting else { return }
        isReconnecting = true
        defer { isReconnecting = false }

        switch phase {
        case .ready:
            await refresh()
        case .signedOut:
            guard let client else { return }
            do {
                _ = try await client.meta()
                markConnectionRestored()
            } catch {
                report(error)
            }
        case .connecting:
            await restore()
        }
    }

    /// 이 빌드에 박혀 나온 서버 주소.
    ///
    /// **이 앱은 붙을 곳을 하나만 안다.** 주소는 빌드할 때 `Info.plist` 에 박히고,
    /// 그 파일은 서명 대상 안에 있어서 받은 사람이 고치면 서명이 깨진다
    /// (ADR-0044, ADR-0046).
    ///
    /// 옵셔널로 남겨둔 것은 주소 없이 만든 빌드가 물리적으로 가능하기 때문이다.
    /// 그때는 물어보지 않고 "잘못 만든 빌드" 라고 말한다. 물어보면 그 빌드는 어느
    /// 조직의 서버에도 붙는 앱이 되고, 서명한 조직이 보증하지 않은 곳에 구성원을
    /// 보내게 된다.
    let builtInServer: URL?

    private let credentials = Credentials()
    private var client: StoreClient?

    init(builtInServer: URL? = BuiltInServer.url) {
        self.builtInServer = builtInServer
        // 요청 머리글이 앞에 있었는지를 싣는다 (ADR-0089).
        ClientIdentity.trackAppActivity()
    }

    // MARK: - 시작

    /// 박힌 주소로 붙고, 저장된 토큰으로 되돌아간다.
    func restore() async {
        guard let builtInServer else { return }
        await connect(to: builtInServer)
    }

    /// 서버에 붙는다.
    ///
    /// `/meta` 가 돌아오면 Alley 서버가 맞다. 이름과 색과 허용 도메인을 여기서 받는다.
    func connect(to server: URL) async {
        isLoading = true
        defer { isLoading = false }

        var probe = StoreClient(server: server)
        let iconTicket = nextMenuBarIconTicket()
        do {
            let meta = try await probe.meta()
            // 백그라운드 확인이 로그인이 풀렸다고 알릴 때 쓴다 (ADR-0088).
            UpdatePreferences.rememberStoreName(meta.storeName)
            Task { await syncMenuBarIcon(meta, server: server, ticket: iconTicket) }
            probe.token = credentials.token(for: server)
            client = probe

            if probe.token != nil {
                await loadSession(meta: meta)
            } else {
                phase = .signedOut(meta)
            }
        } catch {
            report(error)
        }
    }

    // MARK: - 로그인

    /// 브라우저로 로그인한다.
    ///
    /// `reportsFailure` 가 false 면 로그인 실패를 알리지 않고 돌려준다. 설정 창처럼
    /// 실패를 제 자리에서 보이는 곳이 쓴다. 로그인한 뒤 목록을 읽거나 자동 업데이트하다
    /// 난 실패는 로그인 실패가 아니므로 그대로 모델에 남는다.
    @discardableResult
    func signIn(reportsFailure: Bool = true) async -> (any Error)? {
        guard let client, case .signedOut(let meta) = phase else { return nil }

        isWaitingForBrowser = true
        defer { isWaitingForBrowser = WebSignIn.shared.isWaiting }

        do {
            let (code, verifier) = try await WebSignIn.shared.authorize(
                server: client.server,
                callbackScheme: meta.callbackURLScheme
            )
            let exchanged = try await client.exchange(code: code, verifier: verifier)
            credentials.setToken(exchanged.token, for: client.server)
            self.client?.token = exchanged.token
            ClientEvents.shared.record(.signedIn)
            phase = .ready(meta, exchanged.user)
        } catch WebSignIn.SignInError.cancelled {
            // 사용자가 창을 닫은 것뿐이다. 오류로 띄우지 않는다.
            return nil
        } catch {
            // 거둔 요청은 실패가 아니다. `report` 와 같은 기준으로 거른다.
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return nil }
            if reportsFailure {
                report(error)
            } else if Self.isConnectionFailure(error) {
                // 실패는 부른 쪽이 보이지만, 끊김 배너와 재시도는 다른 경로와 같이 건다.
                markConnectionLost()
            }
            return error
        }
        await refresh()
        await didBecomeReady()
        return nil
    }

    /// 브라우저에서 하던 로그인을 그만둔다.
    func cancelSignIn() {
        WebSignIn.shared.cancel()
    }

    func signOut() {
        // 로그인 화면에는 목록이 없다. 목록을 못 읽었다는 배너가 남으면 뜻이 어긋난다.
        clearConnectionNotice()
        guard let client else { return }
        credentials.setToken(nil, for: client.server)
        self.client?.token = nil
        apps = []
        // 로그인해야 받는 그림이다. 다음에 로그인한 사람에게 이어 보여주지 않는다.
        screenshotCache.removeAllObjects()

        if case .ready(let meta, _) = phase {
            phase = .signedOut(meta)
        }
    }

    /// 저장된 토큰이 아직 쓸 수 있는지 확인한다.
    private func loadSession(meta: StoreMeta) async {
        guard let client else { return }
        do {
            let user = try await client.currentUser()
            phase = .ready(meta, user)
            await refresh()
            await didBecomeReady()
        } catch StoreClient.ClientError.unauthorized {
            // 만료된 토큰은 지운다. 남겨두면 요청마다 401 을 받는다.
            credentials.setToken(nil, for: client.server)
            self.client?.token = nil
            phase = .signedOut(meta)
        } catch {
            // **로그아웃 화면으로 보내지 않는다.** 토큰이 틀렸다는 답(401)을 받은 것이
            // 아니라 답을 못 받은 것이다. 잠자기에서 막 깨어 네트워크가 붙기 전에 앱이
            // 켜지면 여기로 온다. 예전에는 로그인 화면을 띄웠고, 토큰은 멀쩡한데 사람은
            // 로그아웃된 줄 알았다. `/meta` 가 실패했을 때와 같은 연결 화면에 둔다.
            // 연결 화면이 실패를 통째로 말한다. 목록 화면에서 건 배너와 재시도를 거둔다.
            clearConnectionNotice()
            phase = .connecting
            report(error)
        }
    }

    /// 수명의 절반이 지난 토큰을 새 토큰으로 바꾼다 (ADR-0069).
    ///
    /// **실패해도 로그아웃하지 않는다.** 지금 토큰은 아직 유효하다. 네트워크가 끊겼거나
    /// 로그인한 지 오래되어 서버가 거절해도(403) 남은 수명 동안은 그대로 쓴다. 정말
    /// 만료되면 다음 요청이 401 을 받고 그때 로그인 화면으로 간다.
    private func renewSessionIfDue() async {
        guard let client, let token = client.token, token != unrenewableToken,
              SessionRenewal.isDue(token)
        else { return }

        let renewed: TokenExchangeResponse
        do {
            renewed = try await client.renewSession()
        } catch StoreClient.ClientError.server(let status, _) where status == 403 || status == 404 {
            // 로그인한 지 오래됐거나(403) 갱신 경로가 없는 예전 서버다(404). 다시 물어도
            // 답이 같으니 이 토큰으로는 그만 묻는다. 연결 실패는 다음에 다시 묻는다.
            unrenewableToken = token
            return
        } catch {
            return
        }

        // 기다리는 동안 로그아웃했으면 새 토큰을 넣지 않는다. 넣으면 로그아웃이 되살아난다.
        guard self.client?.token == token else { return }
        credentials.setToken(renewed.token, for: client.server)
        self.client?.token = renewed.token
        // 90일 끝에 닿으면 갱신해도 만료가 늘지 않는다. 그런 토큰으로는 다시 묻지 않는다.
        // 묻지 않으면 수명의 절반 지점이 계속 당겨져 30분마다 헛되이 갱신한다.
        if !SessionRenewal.extends(renewed.token, beyond: token) {
            unrenewableToken = renewed.token
        }
    }

    /// 갱신해도 소용없는 것으로 확인된 토큰. 토큰이 바뀌면 저절로 풀린다.
    private var unrenewableToken: String?

    // MARK: - 목록

    func refresh() async {
        guard case .ready = phase else { return }
        isLoading = true
        defer { isLoading = false }

        // 목록보다 먼저 한다. 앱이 켜질 때와 30분마다 여기를 지나므로 따로 타이머를
        // 두지 않아도 된다.
        await renewSessionIfDue()
        guard let client else { return }

        do {
            // 설치 현황은 디스크를 봐야 안다. 목록과 함께 갱신해야 화면이 어긋나지 않는다.
            async let remote = client.apps()
            let scanned = InstalledApps.scan()
            apps = try await remote
                .map { Self.resolvingIcon($0, against: client.server) }
                .sorted { $0.name < $1.name }
            installed = scanned
            lastCheckedAt = .now
            // 관리자가 메뉴 막대 아이콘을 바꿨을 수 있다. 떠 있는 동안에도 다시 띄우지 않고 받는다.
            let iconTicket = nextMenuBarIconTicket()
            Task { [client] in
                if let meta = try? await client.meta() {
                    await syncMenuBarIcon(meta, server: client.server, ticket: iconTicket)
                }
            }
            // 본 앱 기억이 아예 없으면 지금 목록을 기억해 둔다. 처음 받은 목록을 통째로 새 앱이라
            // 하면 거짓말이다 (`NewAppsNotice.plan`). 이미 있으면 여기서 더하지 않는다. 창이 없을
            // 때 읽은 목록은 사람이 본 것이 아니다 (`markCatalogSeen`).
            if seenApps == nil { markSeen(apps) }
            markConnectionRestored()
        } catch StoreClient.ClientError.unauthorized {
            signOut()
        } catch {
            report(error)
        }
    }

    /// 아이콘 주소가 상대 주소면 서버 주소에 붙인다.
    ///
    /// 예전 서버는 `/apps/<id>/icon.png` 를 그대로 내려준다. `URL(string:)` 은 그것을
    /// 호스트 없는 주소로 만들고, `AsyncImage` 는 아무 데도 가지 않은 채 빈 자리를 남긴다.
    /// 지금 서버는 절대 주소를 주므로 이것은 예전 서버에 붙었을 때의 대비다.
    nonisolated static func resolvingIcon(_ app: AppDTO, against server: URL) -> AppDTO {
        guard let icon = app.iconURL, icon.hasPrefix("/"), !icon.hasPrefix("//"),
              let absolute = URL(string: icon, relativeTo: server)?.absoluteString
        else { return app }
        var resolved = app
        resolved.iconURL = absolute
        return resolved
    }

    // MARK: - 스크린샷

    /// 받아둔 스크린샷. 앱 상세를 다시 열 때 또 받지 않는다.
    ///
    /// 주소에 UUID 가 들어 있어 그림이 바뀌면 주소도 바뀐다. 무효화할 일이 없다.
    /// 한 장이 수 MB 라 끝없이 들고 있지 않는다. 메모리가 모자라면 `NSCache` 가 버린다.
    private let screenshotCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 30
        return cache
    }()

    /// 스크린샷 한 장. 못 받으면 nil 이고 그 자리를 비워둔다.
    func screenshot(_ address: String) async -> NSImage? {
        if let cached = screenshotCache.object(forKey: address as NSString) { return cached }
        guard let client, let token = client.token, let url = URL(string: address),
              let data = try? await client.authenticatedImage(at: url),
              let image = NSImage(data: data)
        else { return nil }
        // 받는 동안 로그아웃했거나 다른 사람으로 바뀌었으면 넣지 않는다. 넣으면 비워둔
        // 캐시가 앞사람의 그림으로 다시 찬다.
        guard self.client?.token == token else { return nil }
        screenshotCache.setObject(image, forKey: address as NSString)
        return image
    }

    /// 앱 동영상을 틀 주소. 못 받으면 nil.
    ///
    /// 받아두지 않는다. 서버가 주는 스토리지 주소는 금방 만료되어서, 앱 상세를 열 때마다
    /// 새로 받는다 (`StoreClient.videoLocation`).
    func videoLocation(_ address: String) async -> URL? {
        guard let client, let url = URL(string: address) else { return nil }
        return try? await client.videoLocation(at: url)
    }

    // MARK: - 피드백

    /// 지금 상세를 보고 있는 앱의 피드백. 앱을 고를 때마다 새로 읽는다.
    private(set) var feedback: [FeedbackDTO] = []
    private(set) var isLoadingFeedback = false

    /// 앱 하나의 피드백을 읽는다.
    ///
    /// 목록을 그릴 때 앱마다 미리 읽지 않는다. 대부분은 열어보지 않는 앱이고,
    /// 목록 한 번에 요청이 앱 수만큼 나가면 서버가 그것부터 힘들어진다.
    func loadFeedback(for app: AppDTO) async {
        guard let client else { return }
        feedback = []
        isLoadingFeedback = true
        defer { isLoadingFeedback = false }

        do {
            feedback = try await client.feedback(ofApp: app.id)
            markConnectionRestored()
        } catch StoreClient.ClientError.unauthorized {
            signOut()
        } catch {
            report(error)
        }
    }

    /// 별점과 글을 남긴다.
    func submitFeedback(
        rating: Int?,
        body: String?,
        isAnonymous: Bool,
        versionID: UUID,
        app: AppDTO
    ) async -> Bool {
        guard let client else { return false }

        do {
            _ = try await client.submitFeedback(
                SubmitFeedbackRequest(rating: rating, body: body, isAnonymous: isAnonymous),
                versionID: versionID
            )
            await loadFeedback(for: app)
            // 평균이 바뀌었으므로 목록도 다시 읽는다.
            await refresh()
            announce("\(app.name)에 피드백을 남겼습니다.")
            return true
        } catch StoreClient.ClientError.unauthorized {
            signOut()
            return false
        } catch {
            report(error)
            return false
        }
    }

    func state(of app: AppDTO) -> InstallState {
        InstallState.compare(
            installed: installed[app.bundleID],
            released: app.latestReleasedVersion
        )
    }

    // MARK: - 업데이트 확인

    /// 배경에서 목록을 다시 읽는 주기.
    ///
    /// 사내 앱은 하루에 몇 번 올라온다. 자주 물어봐야 얻을 것이 없고, 창을 열어둔
    /// 사람마다 요청이 나간다.
    static let refreshInterval: Duration = .seconds(30 * 60)

    /// 업데이트가 있는 앱 수. 창 제목에 붙인다.
    var updateCount: Int {
        apps.filter { state(of: $0) == .updateAvailable }.count
    }

    /// 목록에 보여줄 앱들.
    ///
    /// 두 가지를 뺀다.
    ///
    /// **출시본이 없는 앱.** 서버는 개발자와 관리자에게 준비 중인 앱까지 내려준다.
    /// 웹 콘솔은 그것을 보여줘야 하지만(올린 사람이 상태를 봐야 한다) 여기는 앱을
    /// **받는** 자리다. 받을 수 없는 줄이 서 있으면 눌러도 아무 일이 없고, 목록이
    /// 무엇을 하는 곳인지 흐려진다.
    ///
    /// **스토어 앱 자신.** 남겨두면 "설치됨" 으로 늘 한 칸을 차지하고, 새 버전이
    /// 있을 때는 받기 버튼이 목록 안에 생긴다. 그런데 자기를 갈아끼우는 것은 다른
    /// 앱을 받는 것과 달라서 - 앱이 종료되고 다시 뜬다 - 같은 자리에 같은 모양으로
    /// 두면 안 된다. 그 일은 위쪽 배너가 맡는다(`selfUpdate`, `SelfUpdateBanner`).
    var catalog: [AppDTO] {
        apps.filter { $0.latestReleasedVersion != nil && !isSelf($0) }
    }

    /// 이 앱이 나 자신인가.
    ///
    /// **서버가 말해주는 것을 먼저 믿는다.** 번들 ID 로 견주는 것은 관리자가 스토어
    /// 앱의 번들 ID 를 바꾸는 순간 어긋난다. 이미 깔린 스토어 앱들은 자기를 못
    /// 알아보고 새 스토어 앱을 목록에 세운다. 로컬에서 만든 빌드를 다른 서버에
    /// 붙일 때도 그렇다 (`AppDTO.isStoreApp`).
    ///
    /// 그 표시를 모르는 예전 서버에는 번들 ID 로 견준다. 번들 밖에서 실행할
    /// 때(`swift run`)는 번들 ID 가 없어 아무것도 빠지지 않는다. 개발 중에는 그
    /// 편이 낫다.
    func isSelf(_ app: AppDTO) -> Bool {
        if let flag = app.isStoreApp { return flag }
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        return app.bundleID == bundleID
    }

    /// 스토어 앱 자신의 새 버전. 없으면 nil.
    ///
    /// 자기 자신도 이 스토어로 배포한다(설계 문서 §5.4). 다른 앱과 같은 방식으로
    /// 찾되, 설치는 실행 중인 자기를 갈아끼우는 일이라 경로가 다르다.
    var selfUpdate: AppDTO? {
        guard let entry = apps.first(where: isSelf),
              InstallState.compare(
                  installed: runningSelf,
                  released: entry.latestReleasedVersion
              ) == .updateAvailable
        else { return nil }
        return entry
    }

    /// 지금 도는 스토어 앱 자신. 번들 밖(`swift run`)이면 nil 이다.
    ///
    /// **깔린 앱 목록(`installed`)에서 찾지 않는다.** 목록은 같은 앱이 두 곳에 있으면
    /// `/Applications` 쪽을 고른다. `~/Applications` 나 다운로드 폴더에서 띄운 스토어 앱이
    /// `/Applications` 의 옛 사본을 보고 업데이트가 있다고 판단하면, 갈아끼우는 것은
    /// 지금 도는 번들이라 다시 떠도 옛 사본은 그대로 남는다. 그러면 뜨자마자 또 받고
    /// 또 종료한다. 운영에서 한 사람이 같은 버전을 몇 초 간격으로 수십~수백 번 받아간
    /// 일이 이 모양이었다.
    ///
    /// 앱이 도는 동안 번들은 바뀌지 않는다. 갈아끼우면 앱이 새로 뜨므로 한 번만 읽는다.
    let runningSelf: InstalledApp? = SelfUpdate.currentBundle()
        .flatMap(InstalledApps.read(bundle:))

    /// 앱이 떠 있는 동안 주기적으로 목록을 다시 읽고, 자기 새 버전이 있으면 스스로
    /// 갈아끼운다.
    ///
    /// **창이 아니라 앱에 묶는다.** 예전에는 목록 화면의 `.task` 였어서 창을 닫으면 멈췄다.
    /// 그런데 창을 닫아도 앱은 떠 있고, 떠 있는 동안 백그라운드 확인은 건너뛴다 (ADR-0080).
    /// 그래서 창을 닫아 둔 맥은 아무 확인도 하지 않았다. 메뉴 막대에만 떠 있을 때도 같다.
    ///
    /// **묻지 않고 업데이트한다** (ADR-0073). 스토어 앱 자신은 늘 그렇게 한다. 스토어 앱이
    /// 낡으면 다른 앱을 받는 길 자체가 낡고, 배너를 띄워둬도 "나중에" 가 쌓인다. 다른 앱은
    /// 설정 창의 "앱 자동 업데이트" 가 켜져 있을 때, 실행 중이 아니고 덮어써도 되는 것만
    /// 받는다 (`AutoUpdate`).
    ///
    /// **다른 앱을 먼저 받고 스토어 앱을 나중에 갈아끼운다.** 스토어 앱은 갈아끼우면서
    /// 종료하므로 먼저 하면 그 차례의 앱 업데이트가 사라진다. 사람이 받는 중이면 둘 다
    /// 건드리지 않고 다음 차례로 미룬다.
    ///
    /// 붙지 못한 채(`connecting`)면 다시 붙어 본다. 로그인할 때 앱이 켜지면 네트워크가 붙기
    /// 전일 수 있는데, 그대로 두면 창을 열어 "다시 시도" 를 누를 때까지 아무것도 못 한다.
    /// 그때는 30분을 기다리지 않고 짧게 늘려 가며 다시 붙는다 (`nextWait`).
    func watchForUpdates() async {
        var failedRestores = 0
        while !Task.isCancelled {
            let wait = Self.nextWait(isConnecting: phase == .connecting, failedRestores: failedRestores)
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            let token = client?.token
            if phase == .connecting {
                await restore()
                failedRestores = phase == .connecting ? failedRestores + 1 : 0
            } else {
                failedRestores = 0
                await checkForUpdatesNow()
            }
            await noticeIfUnattended(previousToken: token)
        }
    }

    /// 붙지 못했을 때 다시 붙어 보는 간격. 다 쓰면 `refreshInterval` 로 돌아간다.
    static let connectingRetryDelays: [Duration] = [.seconds(30), .seconds(2 * 60), .seconds(5 * 60)]

    /// 다음 차례까지 기다릴 시간. 붙지 못한 채면 실패한 횟수만큼 늘려 가며 짧게 기다린다.
    static func nextWait(isConnecting: Bool, failedRestores: Int) -> Duration {
        guard isConnecting, connectingRetryDelays.indices.contains(failedRestores) else {
            return refreshInterval
        }
        return connectingRetryDelays[failedRestores]
    }

    // MARK: - 앱 수준의 시작

    private var lifecycle: Task<Void, Never>?

    /// 앱이 뜰 때 한 번 부른다 (`AppDelegate`). 붙고, 로그인돼 있으면 목록을 읽고, 주기를 건다.
    ///
    /// 창의 `.task` 에 두지 않는다. 창을 닫으면 멈추고, 다시 열면 또 붙는다. 창 없이 떠
    /// 있는 동안에도 이 일은 해야 한다. 여러 번 불러도 한 번만 한다.
    func start() {
        guard lifecycle == nil else { return }
        lifecycle = Task {
            let token = credentialsToken()
            await restore()
            await noticeIfUnattended(previousToken: token)
            await watchForUpdates()
        }
    }

    /// 저장된 토큰. 시작하자마자 401 을 받으면 지워지므로 그 전에 읽어 둔다.
    private func credentialsToken() -> String? {
        builtInServer.flatMap { credentials.token(for: $0) }
    }

    /// 로그인 상태가 됐을 때. 앱을 켰을 때와 로그인했을 때 한 번씩 온다.
    ///
    /// 목록만 읽으면 자기 업데이트는 주기의 첫 차례, 즉 30분 뒤에야 적용된다. 예전에는 목록
    /// 화면이 뜰 때 하던 일이다. 백그라운드 확인은 로그인한 뒤에 등록한다. 로그인 전에
    /// 등록하면 확인할 토큰이 없어 헛돈다. 처음이면 여기서 알림 권한을 묻는다 (이슈 #74).
    private func didBecomeReady() async {
        guard case .ready = phase else { return }
        await applyAutomaticUpdates()
        await BackgroundUpdateCheck.sync()
    }

    // MARK: - 창

    /// 지금 떠 있는 스토어 창들. 메뉴 막대 패널은 넣지 않는다.
    ///
    /// 수가 아니라 창마다 받은 식별자로 든다. 열림과 닫힘이 짝이 맞지 않게 와도(닫힌 적 없는
    /// 창을 닫거나 같은 창을 두 번 열어도) 어긋나지 않는다.
    private var openWindows: Set<UUID> = []

    /// 스토어 창이 하나라도 떠 있는가. 창이 없으면 사람이 목록을 보고 있지 않다.
    var isWindowOpen: Bool { !openWindows.isEmpty }

    /// 창이 없어 미뤄 둔 자기 업데이트가 있는가 (`applySelfUpdateIfIdle`).
    private var selfUpdateWaitsForWindow = false

    /// 창이 떴다 (`RootView`).
    ///
    /// 떠 있던 알림을 걷는다. 창을 열었으면 목록과 로그인 화면이 그 알림이 하려던 말을 한다.
    func windowDidOpen(_ window: UUID) {
        openWindows.insert(window)
        ClientIdentity.setWindowOpen(true)
        MenuBarPresence.applyActivationPolicy(hasWindow: true)
        BackgroundUpdateCheck.clearDeliveredNotice()
        if selfUpdateWaitsForWindow {
            selfUpdateWaitsForWindow = false
            Task { await applySelfUpdateIfIdle() }
        }
    }

    func windowDidClose(_ window: UUID) {
        openWindows.remove(window)
        ClientIdentity.setWindowOpen(isWindowOpen)
        // 메뉴 막대에 두는 중이면 마지막 창을 닫을 때 Dock 에서 빠진다.
        MenuBarPresence.applyActivationPolicy(hasWindow: isWindowOpen)
    }

    // MARK: - 메뉴 막대 아이콘

    /// 관리자가 올린 메뉴 막대 아이콘. nil 이면 기본 가게 모양이다 (ADR-0090).
    ///
    /// 받아 둔 것으로 시작한다. 로그인할 때 뜨면 네트워크보다 먼저 메뉴 막대에 그려진다.
    private(set) var menuBarIcon: NSImage? = MenuBarIcon.loadCached()

    /// 메타를 묻기 시작한 차례. 붙을 때와 새로 고칠 때 따로 물으므로 응답이 엇갈려 올 수 있다.
    @ObservationIgnored private var menuBarIconTicket = 0
    /// 반영한 메타 가운데 가장 늦게 물은 것의 차례. 이보다 먼저 물은 메타가 늦게 와도 따르지 않는다.
    @ObservationIgnored private var menuBarIconNewest = 0
    /// 가장 늦게 물은 메타가 말한 아이콘 주소. 받기가 끝났을 때 이 주소의 그림만 반영한다.
    @ObservationIgnored private var menuBarIconTarget: String?

    /// 메타를 묻기 **전에** 받는다. 응답이 온 순서가 아니라 물은 순서로 무엇이 최신인지 가른다.
    func nextMenuBarIconTicket() -> Int {
        menuBarIconTicket += 1
        return menuBarIconTicket
    }

    /// 메타가 말하는 메뉴 막대 아이콘에 맞춘다. 같은 주소면 다시 받지 않는다.
    ///
    /// **받지 못하면 지금 그림을 그대로 둔다.** 받아 둔 것이 없으면 기본 그림이다. 잠깐 끊긴
    /// 것 때문에 올린 아이콘이 기본으로 돌아갔다가 다시 바뀌면 사람은 무엇이 바뀌었나 찾는다.
    ///
    /// 받기가 겹칠 수 있어서 **주소로** 반영할지 정한다. 늦게 끝난 옛 주소의 그림은 버리고, 지금
    /// 원하는 주소의 그림이면 몇 번째 받기였든 쓴다. 같은 주소를 두 번 받다 뒤의 것이 실패해도
    /// 앞의 성공이 남는다. 먼저 물은 메타가 늦게 오면 아예 따르지 않는다.
    func syncMenuBarIcon(_ meta: StoreMeta, server: URL, ticket: Int) async {
        guard ticket >= menuBarIconNewest else { return }
        menuBarIconNewest = ticket
        menuBarIconTarget = meta.menuBarIconURL
        let cachedURL = UserDefaults.standard.string(forKey: MenuBarIcon.cachedURLKey)
        switch MenuBarIcon.sync(
            iconURL: meta.menuBarIconURL, cachedURL: cachedURL, hasCachedImage: menuBarIcon != nil, server: server
        ) {
        case .keep:
            return
        case .useDefault:
            MenuBarIcon.clear()
            menuBarIcon = nil
            MenuBarPresence.log.notice("메뉴 막대 아이콘을 기본 그림으로 되돌립니다")
        case .download(let url):
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                      let image = MenuBarIcon.templateImage(from: data)
                else { throw URLError(.cannotDecodeContentData) }
                guard meta.menuBarIconURL == menuBarIconTarget else { return }
                menuBarIcon = image
                MenuBarPresence.log.notice("메뉴 막대 아이콘을 받았습니다")
                // 남기지 못해도 이번 실행은 받은 그림을 쓴다. 다음 실행에 다시 받는다.
                do {
                    try MenuBarIcon.save(data, from: meta.menuBarIconURL ?? url.absoluteString)
                } catch {
                    MenuBarPresence.log.error(
                        "메뉴 막대 아이콘을 남기지 못했습니다 [\(error.localizedDescription, privacy: .public)]"
                    )
                }
            } catch {
                MenuBarPresence.log.error(
                    "메뉴 막대 아이콘을 받지 못해 지금 그림을 씁니다 [\(error.localizedDescription, privacy: .public)]"
                )
            }
        }
    }

    // MARK: - 창이 없을 때의 알림

    /// 이 사람이 이미 아는 앱 (`UpdatePreferences.seenApps`). 화면이 따라 그리도록 들고 있다.
    private(set) var seenApps: Set<String>? = UpdatePreferences.seenApps()

    /// 마지막으로 목록을 읽은 때.
    private(set) var lastCheckedAt: Date?

    private func markSeen(_ apps: [AppDTO]) {
        UpdatePreferences.markSeen(apps)
        seenApps = UpdatePreferences.seenApps()
    }

    /// 목록 화면이 지금 목록을 보여줬다. 창에서 본 앱은 새 앱으로 알리지 않는다 (ADR-0088).
    func markCatalogSeen() {
        markSeen(apps)
    }

    /// 창 없이 떠 있는 동안 확인한 것을 알림으로 알린다.
    ///
    /// 앱이 떠 있으면 백그라운드 확인은 건너뛴다 (ADR-0080). 그 자리를 이 앱이 맡지 않으면
    /// 창을 닫아 둔 채 떠 있는 맥은 아무 알림도 받지 못한다. **같은 판단과 같은 기억을
    /// 쓴다** (`UpdateNotice`, `NewAppsNotice`, `SignedOutNotice`). 어느 프로세스가 알렸든 같은
    /// 것을 두 번 알리지 않는다. 창이 떠 있으면 화면이 말하므로 알리지 않는다.
    private func noticeIfUnattended(previousToken: String?) async {
        guard !isWindowOpen, UpdatePreferences.checksInBackground() else { return }
        switch phase {
        case .ready:
            let selfIDs = Set(apps.filter(isSelf).map(\.id))
            let isSelf: @Sendable (AppDTO) -> Bool = { selfIDs.contains($0.id) }
            await BackgroundUpdateCheck.noticeUpdates(in: apps, installed: installed, isSelf: isSelf)
            // 메뉴 막대에 두면 새 앱은 패널이 보여준다 (ADR-0090). 알리면 본 앱으로 기억돼 패널에서
            // 사라지고, 사람은 알림을 놓치면 그 앱을 다시 볼 자리가 없다.
            guard !UpdatePreferences.staysInMenuBar() else { return }
            await BackgroundUpdateCheck.noticeNewApps(in: apps, installed: installed, isSelf: isSelf)
            seenApps = UpdatePreferences.seenApps()
        case .signedOut:
            // 이번 확인에서 401 을 받아 로그아웃됐다. 토큰이 없던 사람에게는 알리지 않는다.
            guard let previousToken else { return }
            await BackgroundUpdateCheck.noticeSignedOut(token: previousToken)
        case .connecting:
            break
        }
    }

    /// 사람이 "업데이트 확인" 을 눌렀을 때. 지금 바로 읽고, 있으면 갈아끼운다.
    ///
    /// 주기를 기다리지 않고 확인할 길이 있어야 한다. 새 버전이 나온 것을 다른 데서
    /// 듣고 온 사람에게 "30분 뒤에 뜹니다" 는 답이 아니다.
    func checkForUpdatesNow() async {
        await refresh()
        await applyAutomaticUpdates()
    }

    /// 자동 업데이트를 한다. 다른 앱 먼저, 스토어 앱 나중.
    ///
    /// 실행 중이라 건너뛴 앱은 종료하고 업데이트할지 묻는다 (ADR-0074). 그 얼럿이 떠 있으면
    /// 스토어 앱은 갈아끼우지 않는다. 갈아끼우면 스토어 앱이 종료되면서 얼럿이 사라진다.
    private func applyAutomaticUpdates() async {
        await applyAppUpdatesIfIdle()
        findRunningUpdates()
        await applySelfUpdateIfIdle()
    }

    // MARK: - 실행 중인 앱 (ADR-0074)

    /// 지금 띄운 얼럿에 실린 앱들. 비어 있지 않으면 얼럿이 떠 있다.
    private(set) var runningUpdatePrompt: [AppDTO] = []
    /// 물어볼 앱. 스토어 앱이 뒤에 있으면 앞으로 나올 때까지 여기서 기다린다.
    private var runningUpdatesWaiting: [AppDTO] = []

    /// 실행 중이라 건너뛴 앱 가운데 아직 묻지 않은 버전을 찾는다.
    ///
    /// 앱 자동 업데이트를 끈 사람에게는 묻지 않는다. 끈 것은 "알아서 바꾸지 말라" 는 뜻이고,
    /// 30분마다 묻는 것은 그보다 더 시끄럽다.
    private func findRunningUpdates() {
        guard UpdatePreferences.autoUpdatesApps() else {
            runningUpdatesWaiting = []
            return
        }
        runningUpdatesWaiting = AutoUpdate.runningCandidates(
            in: catalog,
            state: state(of:),
            isRunning: AutoUpdate.isRunning(bundleID:),
            alreadyAsked: UpdatePreferences.askedRunning()
        )
        presentRunningUpdatesIfActive()
    }

    /// 스토어 앱이 앞에 나와 있으면 얼럿을 띄운다.
    ///
    /// **뒤에 있을 때는 띄우지 않는다.** 스토어 앱 창은 대개 다른 창 뒤에 있어서 얼럿이
    /// 떠도 보이지 않는다. 사람이 스토어 앱을 앞으로 가져올 때 다시 부른다 (`CatalogView`).
    /// **창이 없어도 띄우지 않는다.** 얼럿은 목록 화면에 붙어 있다. 창 없이 채워 두면 아무도
    /// 답하지 못하고, 그동안 스토어 앱 자신의 업데이트가 막힌다 (`applySelfUpdateIfIdle`).
    func presentRunningUpdatesIfActive() {
        guard NSApplication.shared.isActive, isWindowOpen, runningUpdatePrompt.isEmpty,
              !runningUpdatesWaiting.isEmpty
        else { return }
        // 기다리는 사이에 사람이 앱을 껐거나 직접 업데이트했을 수 있다.
        let stillNeeded = runningUpdatesWaiting.filter {
            state(of: $0) == .updateAvailable && AutoUpdate.isRunning(bundleID: $0.bundleID)
        }
        runningUpdatesWaiting = []
        runningUpdatePrompt = stillNeeded
    }

    /// "나중에". 이 버전들은 다시 묻지 않는다. 목록의 "업데이트" 버튼은 그대로 남는다.
    func declineRunningUpdates() {
        guard !runningUpdatePrompt.isEmpty else { return }
        UpdatePreferences.rememberAsked(runningUpdatePrompt)
        runningUpdatePrompt = []
    }

    /// "종료하고 업데이트". 앱마다 정상 종료를 요청하고, 종료되면 업데이트한 뒤 다시 실행한다.
    ///
    /// 얼럿은 바로 닫는다. 앱이 저장할지 묻는 창이 그 뒤에 뜨고, 사람은 그쪽에 답해야 한다.
    func acceptRunningUpdates() {
        let apps = runningUpdatePrompt
        guard !apps.isEmpty else { return }
        UpdatePreferences.rememberAsked(apps)
        runningUpdatePrompt = []

        Task {
            var updated: [String] = []
            var skipped: [String] = []
            for app in apps {
                guard await AutoUpdate.quit(bundleID: app.bundleID) else {
                    skipped.append(app.name)
                    continue
                }
                if await install(app, announcing: false) {
                    updated.append(app.name)
                    await open(app)
                }
            }
            var parts: [String] = []
            switch updated.count {
            case 0: break
            case 1: parts.append("\(Josa.object(updated[0])) 업데이트했습니다.")
            default: parts.append("앱 \(updated.count)개를 업데이트했습니다.")
            }
            if !skipped.isEmpty {
                parts.append("종료되지 않아 건너뛴 앱: \(skipped.joined(separator: ", "))")
            }
            if !parts.isEmpty { announce(parts.joined(separator: " ")) }
        }
    }

    /// 실행 중이 아니고 덮어써도 되는 앱을 차례로 받는다 (ADR-0073).
    ///
    /// 하나씩 받는다. 동시에 받으면 진행률이 목록 여기저기서 뛰고, 실패했을 때 무엇이
    /// 실패했는지 알림이 겹친다. 끝나면 몇 개를 받았는지 한 줄로 알린다.
    private func applyAppUpdatesIfIdle() async {
        guard UpdatePreferences.autoUpdatesApps(), progress.isEmpty else { return }
        let targets = AutoUpdate.candidates(
            in: catalog,
            state: state(of:),
            isRunning: AutoUpdate.isRunning(bundleID:)
        )
        guard !targets.isEmpty else { return }

        var updated: [String] = []
        for app in targets {
            // 받는 사이에 사람이 실행했을 수 있다. 바로 앞에서 다시 본다.
            guard !AutoUpdate.isRunning(bundleID: app.bundleID) else { continue }
            if await install(app, announcing: false) {
                updated.append(app.name)
            }
        }
        switch updated.count {
        case 0: break
        case 1: announce("\(Josa.object(updated[0])) 업데이트했습니다.")
        default: announce("앱 \(updated.count)개를 업데이트했습니다.")
        }
    }

    /// 지금 도는 번들을 제자리에서 갈아끼울 수 없는 까닭. 갈아끼울 수 있으면 nil.
    ///
    /// 앱이 도는 동안 자리가 바뀌지 않으므로 한 번만 본다. 번들 밖(`swift run`)이면
    /// 어차피 교체하지 않으니 막을 것도 없다 (`SelfUpdate.blocker`).
    let selfUpdateBlocker: SelfUpdate.Blocker? = SelfUpdate.currentBundle()
        .flatMap { SelfUpdate.blocker(for: $0) }

    /// 다른 일이 없을 때만 자기를 갈아끼운다.
    ///
    /// 못 바꾸는 자리면 시도하지 않는다. 시도하면 앱이 종료됐다가 옛 번들로 다시 뜨고,
    /// 주기마다 그것을 되풀이한다. 그 자리에서는 배너가 까닭과 할 일을 안내한다.
    ///
    /// **같은 출시본은 저절로 두 번 갈아끼우지 않는다.** 한 번 갈아끼웠는데 다시 떠서도
    /// 옛 버전이면 교체가 어디선가 실패한 것이다(스크립트가 옛 번들을 되돌렸거나, 앞으로
    /// 모를 다른 까닭). 그대로 두면 앱은 뜰 때마다 받고 종료하기를 끝없이 되풀이한다.
    /// 배너는 남아 있으니 사람이 눌러 다시 시도할 수 있다.
    private func applySelfUpdateIfIdle() async {
        guard selfUpdateBlocker == nil, progress.isEmpty, runningUpdatePrompt.isEmpty,
              let update = selfUpdate,
              let version = update.latestReleasedVersion,
              SelfUpdate.attemptedVersion() != version.id.uuidString
        else { return }
        // **메뉴 막대에 두지 않았는데 창이 없으면 미룬다.** 다시 뜬 앱은 첫 창을 띄우고 앞으로
        // 나와 일하던 사람 앞에 튀어나온다. 창 없이 띄우면 Dock 에만 있고 창도 메뉴 막대도 없는
        // 앱이 된다. 창을 열 때 한다 (`windowDidOpen`). 메뉴 막대에 두면 창 없이 다시 띄운다.
        guard isWindowOpen || UpdatePreferences.staysInMenuBar() else {
            selfUpdateWaitsForWindow = true
            return
        }
        await updateSelf(update)
    }

    /// 스토어 앱 자신을 새 버전으로 갈아끼운다.
    ///
    /// 받아서 검증하는 데까지는 다른 앱과 같다. 다른 점은 마지막에 스스로 종료한다는
    /// 것이다. 이 함수가 돌아오면 앱은 곧 사라진다.
    func updateSelf(_ app: AppDTO) async {
        guard let client, let version = app.latestReleasedVersion else { return }
        guard progress[app.id] == nil else { return }
        // 받기 전에 멈춘다. 다 받고 나서 못 놓는다고 하면 받은 것이 헛일이 된다.
        if let blocker = selfUpdateBlocker {
            errorMessage = blocker.message
            return
        }

        errorMessage = nil
        progress[app.id] = .downloading(0)
        defer { progress[app.id] = nil }

        do {
            let ticket = try await client.downloadTicket(versionID: version.id)
            markConnectionRestored()
            guard let url = URL(string: ticket.downloadURL) else {
                throw StoreClient.ClientError.malformedResponse
            }

            let archive = try await Downloader.download(from: url) { [weak self] fraction in
                Task { @MainActor in self?.progress[app.id] = .downloading(fraction) }
            }

            progress[app.id] = .verifying
            let unpacked = try await Installer().prepare(
                archive: archive,
                expectedSHA256: ticket.sha256
            )

            progress[app.id] = .installing
            // 종료되기 전에 남긴다. 다시 떠서도 이 버전이 아니면 저절로는 또 하지 않는다.
            SelfUpdate.rememberAttempt(versionID: version.id)
            // 창 없이 메뉴 막대에만 떠 있었으면 다시 뜰 때도 창 없이 뜬다 (ADR-0090).
            if !isWindowOpen { MenuBarPresence.markQuietRelaunch() }
            do {
                // 여기서부터는 되돌릴 수 없다. 앱이 곧 종료된다.
                try SelfUpdate.replaceAndRelaunch(with: unpacked)
            } catch {
                // 앱이 끝나지 않았다. 표시를 남기면 다음에 사람이 띄운 앱의 첫 창을 닫는다.
                UserDefaults.standard.removeObject(forKey: MenuBarPresence.quietRelaunchKey)
                throw error
            }
        } catch StoreClient.ClientError.unauthorized {
            signOut()
        } catch {
            report(error)
        }
    }

    // MARK: - 설치

    /// 깔려 있는 앱을 연다.
    ///
    /// 번들 ID 로 찾지 않고 스캔한 자리를 연다. 같은 앱이 두 곳에 있으면 번들 ID
    /// 로는 Launch Services 가 고른 쪽이 뜨는데, 이 화면이 "설치된 위치" 로 보여주는
    /// 것은 스캔한 쪽이다. 보여준 것과 다른 것을 열면 안 된다.
    ///
    /// completion handler 판을 쓰지 않는다. AppKit 이 그 클로저를 Launch Services
    /// 큐에서 부르는데, SDK 가 클로저를 `@Sendable` 로 들여오지 않으면 메인 액터
    /// 격리를 물려받아 입구에서 트랩이 난다. macOS 15 SDK 로 빌드한 배포본이
    /// 그렇게 죽었다 (#37).
    func open(_ app: AppDTO) async {
        guard let location = installed[app.bundleID]?.location else { return }
        statusDismissal?.cancel()
        statusMessage = nil
        errorMessage = nil
        do {
            _ = try await NSWorkspace.shared.openApplication(
                at: location,
                configuration: NSWorkspace.OpenConfiguration()
            )
        } catch {
            errorMessage = "\(app.name) 을(를) 열지 못했습니다.\n\(error.localizedDescription)"
        }
    }

    /// 최신 출시본을 받아 설치한다.
    func install(_ app: AppDTO) async {
        await install(app, announcing: true)
    }

    /// 설치하고 성공했는지 돌려준다. 자동 업데이트는 앱마다 알리지 않고 끝에 한 번 알린다.
    @discardableResult
    private func install(_ app: AppDTO, announcing: Bool) async -> Bool {
        guard let client, let version = app.latestReleasedVersion else { return false }
        guard progress[app.id] == nil else { return false }
        // 끝난 뒤에는 새것이 깔려 있어서 무엇을 했는지(올렸나, 내렸나) 알 수 없다.
        let before = state(of: app)

        // 사람이 누른 설치만 떠 있던 알림을 걷는다. 자동 업데이트가 배경에서 걷으면 읽던
        // 오류 창이 이유 없이 사라진다.
        if announcing {
            statusDismissal?.cancel()
            statusMessage = nil
            errorMessage = nil
        }
        progress[app.id] = .downloading(0)
        defer { progress[app.id] = nil }

        do {
            let ticket = try await client.downloadTicket(versionID: version.id)
            markConnectionRestored()
            guard let url = URL(string: ticket.downloadURL) else {
                throw StoreClient.ClientError.malformedResponse
            }

            let archive = try await Downloader.download(from: url) { [weak self] fraction in
                Task { @MainActor in self?.progress[app.id] = .downloading(fraction) }
            }
            defer { try? FileManager.default.removeItem(at: archive) }

            progress[app.id] = .verifying
            let result = try await Installer().install(
                archive: archive,
                expectedSHA256: ticket.sha256,
                replacing: installed[app.bundleID]
            )

            progress[app.id] = .installing
            installed = InstalledApps.scan()
            // 설치된 자리는 상세의 "설치된 위치" 가 말한다. 알림은 한눈에 읽히는 길이로 둔다.
            if announcing {
                announce(result.replacedExisting
                    ? before.replacedMessage(appName: app.name, version: version.shortVersion)
                    : "\(Josa.object(app.name)) 설치했습니다.")
            }
            return true
        } catch StoreClient.ClientError.unauthorized {
            signOut()
        } catch {
            report(error)
        }
        return false
    }
}

#if DEBUG
extension StoreModel {
    /// 서버 없이 목록 화면을 세운다. 미리보기와 화면 확인에만 쓴다.
    ///
    /// 로그인해야 목록이 뜨므로, 화면을 눈으로 보려면 서버와 계정이 있어야 했다. 이것은
    /// 그 자리를 건너뛰고 상태만 채운다. 릴리스 빌드에는 들어가지 않는다.
    func stage(
        meta: StoreMeta,
        user: UserDTO,
        apps: [AppDTO],
        installed: [String: InstalledApp] = [:],
        status: String? = nil
    ) {
        phase = .ready(meta, user)
        self.apps = apps
        self.installed = installed
        statusMessage = status
    }
}
#endif

