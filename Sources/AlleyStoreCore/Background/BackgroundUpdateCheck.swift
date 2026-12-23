import AlleyShared
import AppKit
import Foundation
import OSLog
import ServiceManagement
import UserNotifications

/// 스토어 앱이 꺼져 있어도 설치한 앱의 업데이트를 확인해 알림으로 알린다 (이슈 #74, ADR-0080).
///
/// 스토어 앱을 자주 열지 않는 사람은 새 버전이 나와도 모른 채 옛 버전을 쓴다. 번들 안의
/// LaunchAgent 가 4시간마다 같은 실행 파일을 `--check-updates` 로 띄우고, 그 실행은 창을
/// 열지 않고 이 타입의 `runAndExit()` 만 돌고 끝난다 (`main.swift`).
///
/// 같은 자리에서 세션 토큰을 갱신하고, 새 앱과 로그인이 풀린 것도 알린다 (ADR-0088).
///
/// **알리기만 한다.** 받는 것은 사람이 알림을 눌러 스토어 앱을 연 뒤, 열 때 하던 그대로
/// 한다. 창 없는 프로세스가 실행 중인 앱을 건드리면 사람이 모르는 사이에 앱이 바뀐다.
public enum BackgroundUpdateCheck {
    /// `log stream --predicate 'category == "update-check"'` 로 이것만 본다.
    static let log = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "alley-store",
        category: "update-check"
    )

    /// 알림 센터에서 이 알림을 가리키는 이름. 새 알림이 앞의 것을 갈아끼운다. 업데이트
    /// 수가 바뀔 때마다 알림이 쌓이면 무엇이 지금 것인지 알 수 없다.
    static let notificationID = "update-check"
    /// 새 앱 알림 이름의 앞부분. 뒤에 무엇을 알렸는지가 붙는다 (`NewAppsNotice.identifier`).
    /// 업데이트 알림과 달리 쌓는다. 갈아끼우면 아직 보지 않은 앞 알림의 앱이 사라지는데,
    /// 그 앱은 이미 본 것으로 기억돼 다시 알리지 않는다.
    static let newAppsNotificationPrefix = "new-apps."
    /// 로그인이 풀렸다는 알림.
    static let signedOutNotificationID = "signed-out"

    /// 창 없이 띄워졌는가.
    public static var isRequested: Bool {
        CommandLine.arguments.contains(StoreAppUpdateCheck.argument)
    }

    /// 확인하고 프로세스를 끝낸다. 어떤 실패도 사람에게 보이지 않는다. 다음 차례에 다시 본다.
    public static func runAndExit() -> Never {
        Task {
            await run()
            exit(0)
        }
        dispatchMain()
    }

    static func run() async {
        guard UpdatePreferences.checksInBackground() else {
            log.notice("백그라운드 확인이 꺼져 있어 건너뜁니다")
            return
        }
        // 스토어 앱이 떠 있으면 그쪽이 30분마다 확인하고, 창이 없으면 같은 알림을 그쪽이
        // 띄운다 (`StoreModel.noticeIfUnattended`). 여기서 또 할 이유가 없다.
        if isStoreAppRunning() {
            log.notice("스토어 앱이 실행 중이라 건너뜁니다")
            return
        }
        let credentials = Credentials()
        guard let server = BuiltInServer.url ?? credentials.serverURL,
              let token = credentials.token(for: server)
        else {
            log.notice("로그인하지 않아 건너뜁니다")
            return
        }

        var client = StoreClient(server: server)
        client.token = token
        switch await renewIfDue(token, client: client, credentials: credentials) {
        case .kept:
            break
        case .renewed(let renewed):
            client.token = renewed
        case .superseded:
            // 기다리는 사이 사람이 스토어 앱에서 로그아웃하거나 다시 로그인했다. 그쪽이 정한
            // 것을 따르고 이번 차례는 그만둔다.
            log.notice("갱신하는 사이 키체인의 토큰이 바뀌어 그만둡니다")
            return
        }
        let apps: [AppDTO]
        do {
            apps = try await client.apps()
        } catch StoreClient.ClientError.unauthorized {
            // 토큰이 만료됐다(ADR-0069). 여기서 지우지 않는다. 스토어 앱을 열면 그쪽이 로그인
            // 화면으로 보낸다. 창 없는 프로세스가 로그아웃시키면 사람은 이유를 모른다.
            // 대신 한 번 알린다. 알리지 않으면 업데이트 알림이 끊긴 것도 모른다 (ADR-0088).
            log.notice("토큰이 만료됐습니다")
            await noticeSignedOut(token: client.token ?? token)
            return
        } catch {
            log.notice("서버에 묻지 못했습니다 [\(error.localizedDescription, privacy: .public)]")
            return
        }

        let installed = InstalledApps.scan()
        let isSelf: (AppDTO) -> Bool = { app in
            if let flag = app.isStoreApp { return flag }
            return app.bundleID == Bundle.main.bundleIdentifier
        }
        await noticeUpdates(in: apps, installed: installed, isSelf: isSelf)
        await noticeNewApps(in: apps, installed: installed, isSelf: isSelf)
    }

    private enum Renewal {
        /// 갱신하지 않았거나 못 했다. 지금 토큰으로 계속한다.
        case kept
        case renewed(String)
        /// 갱신하는 사이 키체인의 토큰이 바뀌었다. 새 토큰을 넣지 않았다.
        case superseded
    }

    /// 수명의 절반이 지난 토큰을 갱신하고 키체인에 넣는다 (ADR-0088).
    ///
    /// 스토어 앱 창에서만 갱신하면 7일 안에 한 번도 열지 않은 사람은 로그아웃된다. 이
    /// 확인은 4시간마다 돌므로 여기서도 갱신한다. **실패하면 지금 토큰으로 계속한다.** 아직
    /// 유효하다. 로그인한 지 오래됐거나(403) 예전 서버(404)여도, 연결이 끊겨도 같다
    /// (`StoreModel.renewSessionIfDue` 와 같은 원칙). 창과 달리 "갱신해도 소용없는 토큰" 을
    /// 기억하지 않는다. 로그인 90일에 닿으면 4시간마다 403 을 한 번씩 받는다. 하루 여섯 번이라
    /// 기억할 자리를 따로 두지 않았다.
    ///
    /// **넣기 직전에 키체인을 다시 읽는다.** 확인을 시작할 때 스토어 앱이 떠 있지 않았어도,
    /// 갱신 답을 기다리는 사이 사람이 스토어 앱을 열어 로그아웃할 수 있다. 그때 새 토큰을
    /// 넣으면 로그아웃이 되살아난다. 다시 읽은 것과 넣는 것 사이의 아주 짧은 틈은 남는다.
    private static func renewIfDue(_ token: String, client: StoreClient, credentials: Credentials) async -> Renewal {
        guard SessionRenewal.isDue(token) else { return .kept }
        let renewed: TokenExchangeResponse
        do {
            renewed = try await client.renewSession()
        } catch {
            log.notice("세션을 갱신하지 못해 지금 토큰으로 계속합니다 [\(error.localizedDescription, privacy: .public)]")
            return .kept
        }
        guard credentials.token(for: client.server) == token else { return .superseded }
        if credentials.setToken(renewed.token, for: client.server) {
            log.notice("세션을 갱신했습니다")
        } else {
            // 이번 차례는 새 토큰으로 묻는다. 다음 차례는 키체인에 남은 옛 토큰으로 다시
            // 갱신을 시도한다. 옛 토큰도 아직 유효하다.
            log.error("세션을 갱신했지만 키체인에 넣지 못했습니다")
        }
        return .renewed(renewed.token)
    }

    // 아래 셋은 창 없이 떠 있는 스토어 앱도 부른다 (`StoreModel.noticeIfUnattended`).
    // 같은 기억을 쓰므로 어느 쪽이 알렸든 다시 알리지 않는다.

    static func noticeUpdates(
        in apps: [AppDTO],
        installed: [String: InstalledApp],
        isSelf: (AppDTO) -> Bool
    ) async {
        let pending = UpdateNotice.pending(in: apps, installed: installed, isSelf: isSelf)
        let (notice, remember) = UpdateNotice.plan(
            pending: pending,
            notified: UpdatePreferences.notifiedUpdates()
        )
        log.notice("업데이트 \(pending.count)개, 새로 알릴 것 \(notice == nil ? "없음" : "있음", privacy: .public)")

        guard let notice else {
            UpdatePreferences.rememberNotified(remember)
            return
        }
        // 보내지 못했으면 기억하지 않는다. 기억하면 다음 차례에 "이미 알렸다" 로 넘어간다.
        if await post(title: notice.title, body: notice.body, id: notificationID, kind: .updates) {
            UpdatePreferences.rememberNotified(remember)
            await reportShown(.updates)
        }
    }

    static func noticeNewApps(
        in apps: [AppDTO],
        installed: [String: InstalledApp],
        isSelf: (AppDTO) -> Bool
    ) async {
        let (notice, remember) = NewAppsNotice.plan(
            apps: apps,
            installed: installed,
            isSelf: isSelf,
            seen: UpdatePreferences.seenApps()
        )
        log.notice("새 앱 알림 \(notice == nil ? "없음" : "있음", privacy: .public)")

        guard let notice else {
            UpdatePreferences.rememberSeen(remember)
            return
        }
        var userInfo: [String: String] = [:]
        if let appID = notice.appID { userInfo["appID"] = appID.uuidString }
        let id = newAppsNotificationPrefix + notice.identifier
        if await post(title: notice.title, body: notice.body, id: id, kind: .newApps, userInfo: userInfo) {
            UpdatePreferences.rememberSeen(remember)
            await reportShown(.newApps)
        }
    }

    static func noticeSignedOut(token: String) async {
        guard SignedOutNotice.shouldNotify(token: token, notified: UpdatePreferences.notifiedSignedOut()) else {
            return
        }
        // 스토어 앱을 이 기능이 생긴 뒤로 한 번도 열지 않았으면 이름이 남아 있지 않다. 그때는
        // 번들 이름을 쓴다. 대개 스토어 이름과 같다.
        var storeName = UpdatePreferences.storeName()
            ?? FileManager.default.displayName(atPath: Bundle.main.bundlePath)
        if storeName.hasSuffix(".app") { storeName = String(storeName.dropLast(4)) }
        if await post(
            title: SignedOutNotice.title(storeName: storeName),
            body: SignedOutNotice.body,
            id: signedOutNotificationID,
            kind: .signedOut
        ) {
            UpdatePreferences.rememberSignedOut(SignedOutNotice.fingerprint(of: token))
            await reportShown(.signedOut)
        }
    }

    /// 띄운 알림을 지표로 보낸다 (ADR-0089). **기억한 뒤에 부른다.** 보내기가 늦거나
    /// 프로세스가 그 사이 끝나도 같은 알림을 다음 차례에 또 띄우지 않게 하려는 것이다.
    /// 이 프로세스는 곧 끝나므로 기다린다. 실패는 `ClientEvents` 가 버린다.
    private static func reportShown(_ kind: ClientEventDTO.Notification) async {
        await ClientEvents.shared.send(now: .notificationShown(kind))
    }

    private static func isStoreAppRunning() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .contains { $0.processIdentifier != me }
    }

    /// `kind` 는 알림 종류다. 띄운 것을 지표로 보내고(ADR-0089), `userInfo` 에도 실어 누른
    /// 쪽(`AppDelegate`)이 탭 이벤트에 같은 종류를 적게 한다. 값을 바꾸면 집계가 갈린다.
    private static func post(
        title: String,
        body: String,
        id: String,
        kind: ClientEventDTO.Notification,
        userInfo: [String: String] = [:]
    ) async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            // 권한은 스토어 앱이 켜질 때 묻는다. 창 없는 프로세스에서 물으면 사람은 무엇이
            // 묻는지 모른다.
            log.notice("알림 권한이 없어 보내지 않습니다")
            return false
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = userInfo.merging(["kind": kind.rawValue]) { current, _ in current }
        do {
            try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
            return true
        } catch {
            log.error("알림을 보내지 못했습니다 [\(error.localizedDescription, privacy: .public)]")
            return false
        }
    }

    // MARK: - 등록

    /// 설정에 맞게 LaunchAgent 를 등록하거나 내린다. 스토어 앱이 로그인한 뒤와 설정을 바꿀
    /// 때 부른다.
    ///
    /// 켤 때 알림 권한을 묻는다. 처음 한 번만 시스템 창이 뜨고 그 뒤로는 답이 바로 온다.
    @MainActor
    static func sync() async {
        let service = SMAppService.agent(plistName: StoreAppUpdateCheck.plistName)
        if UpdatePreferences.checksInBackground() {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            guard service.status != .enabled else { return }
            do {
                try service.register()
                log.notice("백그라운드 확인을 등록했습니다 [상태: \(String(describing: service.status), privacy: .public)]")
            } catch {
                // 번들 밖에서 띄웠거나(`swift run`) 서명이 없으면 여기로 온다. 앱을 쓰는 데는
                // 지장이 없으니 기록만 남긴다.
                log.error("백그라운드 확인을 등록하지 못했습니다 [\(error.localizedDescription, privacy: .public)]")
            }
        } else {
            guard service.status == .enabled || service.status == .requiresApproval else { return }
            do {
                try await service.unregister()
                log.notice("백그라운드 확인을 내렸습니다")
            } catch {
                log.error("백그라운드 확인을 내리지 못했습니다 [\(error.localizedDescription, privacy: .public)]")
            }
        }
    }

    /// 스토어 앱을 열었으면 띄워둔 알림은 낡은 것이다. 열면서 확인을 다시 하고, 목록에서
    /// 새 앱도 보이고, 로그인이 풀렸으면 로그인 화면이 보이니 걷는다.
    ///
    /// 새 앱 알림은 이름이 그때그때 달라 떠 있는 것을 훑어 앞부분으로 고른다.
    static func clearDeliveredNotice() {
        Task {
            let center = UNUserNotificationCenter.current()
            let newApps = await center.deliveredNotifications()
                .map(\.request.identifier)
                .filter { $0.hasPrefix(newAppsNotificationPrefix) }
            center.removeDeliveredNotifications(withIdentifiers: [notificationID, signedOutNotificationID] + newApps)
        }
    }
}
