import AppKit
import OSLog
import ServiceManagement

/// 메뉴 막대에 상주하는 방식 (ADR-0090).
///
/// 설정 창의 메뉴 막대 토글 셋이 이것을 정한다.
///
/// - "메뉴 막대에 두기": 메뉴 막대 아이콘이 뜨고(`AlleyStoreApp` 의 `MenuBarExtra`), 창이 없으면
///   Dock 에 보이지 않는다 (`.accessory`). 창을 열면 보통 앱(`.regular`)으로 돌아간다
/// - "로그인 시 자동 실행": 맥에 로그인할 때 뜬다 (`SMAppService.mainApp`). 그렇게 뜨면 창을 열지 않는다
/// - "Dock에서 숨기기": 창을 열어도 `.accessory` 로 둔다
///
/// 뒤의 둘은 메뉴 막대에 둘 때만 쓴다 (`UpdatePreferences`). 창을 닫아도 앱이 끝나지 않는 것은
/// 켜든 끄든 같다 (`AppDelegate`).
@MainActor
enum MenuBarPresence {
    /// `log stream --predicate 'category == "menu-bar"'` 로 이것만 본다.
    static let log = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "alley-store",
        category: "menu-bar"
    )

    // MARK: - Dock

    /// 메뉴 막대에 두는 동안 창이 없으면 Dock 에서 뺀다. 창이 있으면 보통 앱이다. 창이 떠 있는데
    /// Dock 에 없으면 ⌘Tab 으로도 돌아갈 수 없다. 그래도 Dock 에서 숨기기로 했으면 늘 뺀다.
    nonisolated static func activationPolicy(
        staysInMenuBar: Bool, hidesDockIcon: Bool, hasWindow: Bool
    ) -> NSApplication.ActivationPolicy {
        guard staysInMenuBar else { return .regular }
        return hidesDockIcon || !hasWindow ? .accessory : .regular
    }

    /// 설정 창이 떠 있는가 (`SettingsView`). 스토어 창은 아니지만 Dock 을 정할 때는 창으로 친다.
    /// 설정 창만 떠 있는데 Dock 에 없으면 ⌘Tab 으로 돌아갈 수 없다.
    static var isSettingsOpen = false

    /// 지금 설정과 창 상태에 맞게 Dock 에 보일지 정한다. 창이 열리고 닫힐 때와 설정을 바꿀 때 부른다.
    static func applyActivationPolicy(hasWindow: Bool) {
        let policy = activationPolicy(
            staysInMenuBar: UpdatePreferences.staysInMenuBar(),
            hidesDockIcon: UpdatePreferences.hidesDockIcon(),
            hasWindow: hasWindow || isSettingsOpen
        )
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        // 메뉴 막대에서 창을 열면 앱이 앞에 나오지 않은 채 창만 생긴다. 보통 앱으로 돌아갈 때 앞으로
        // 가져와야 창이 다른 창 뒤에 숨지 않는다. 설정 창도 같다.
        if policy == .regular, hasWindow || isSettingsOpen { NSApp.activate() }
    }

    // MARK: - 설정이 바뀔 때

    /// 메뉴 막대 설정 셋의 실제로 쓰이는 값 (`UpdatePreferences`).
    struct Settings: Equatable {
        var staysInMenuBar: Bool
        var launchesAtLogin: Bool
        var hidesDockIcon: Bool

        static func current(_ store: UserDefaults = .standard) -> Settings {
            Settings(
                staysInMenuBar: UpdatePreferences.staysInMenuBar(store),
                launchesAtLogin: UpdatePreferences.launchesAtLogin(store),
                hidesDockIcon: UpdatePreferences.hidesDockIcon(store)
            )
        }
    }

    private static var lastSettings: Settings?
    private static var defaultsObserver: NSObjectProtocol?

    /// 설정이 바뀌면 로그인 항목과 Dock 을 맞춘다. 앱이 뜰 때 한 번 건다 (`AppDelegate`).
    ///
    /// **설정 창에 걸지 않는다.** 메뉴 막대 아이콘을 ⌘ 를 누른 채 끌어내도 "메뉴 막대에 두기" 가
    /// 꺼진다 (`MenuBarExtra(isInserted:)`). 설정 창이 닫혀 있으면 아무도 맞추지 않아, 로그인 항목이
    /// 남아 다음 로그인에 창이 튀어나왔다.
    static func trackSettings(isWindowOpen: @escaping @MainActor () -> Bool) {
        lastSettings = .current()
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                let now = Settings.current()
                guard let before = lastSettings, before != now else { return }
                lastSettings = now
                if before.launchesAtLogin != now.launchesAtLogin {
                    requestLoginItemSync(userChanged: true)
                }
                applyActivationPolicy(hasWindow: isWindowOpen())
            }
        }
    }

    /// 로그인 항목 맞추기를 차례로 돌린다.
    ///
    /// 토글을 빠르게 껐다 켜면 내리는 일(`unregister`, 기다림)이 다시 넣는 일보다 늦게 끝나 켜 둔
    /// 설정에 로그인 항목이 없을 수 있다. 앞의 것이 끝난 뒤 그때 설정으로 다시 맞춘다.
    private static var loginItemSync: Task<Void, Never>?

    @discardableResult
    static func requestLoginItemSync(userChanged: Bool) -> Task<Void, Never> {
        let previous = loginItemSync
        let task = Task {
            await previous?.value
            await syncLoginItem(userChanged: userChanged)
        }
        loginItemSync = task
        return task
    }

    /// 지금 돌고 있는 로그인 항목 맞추기가 끝나길 기다린다.
    static func waitForLoginItemSync() async {
        await loginItemSync?.value
    }

    /// 로그인 항목이 실제로 들어가 있는가. 설정 창의 "로그인 시 자동 실행" 은 저장된 값이 아니라
    /// 이것을 보인다. 시스템 설정에서 지우거나 끈 것을 켜진 것처럼 보이면 안 된다.
    static var isLoginItemEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// 시스템 설정에서 끈 로그인 항목은 앱이 다시 켤 수 없다. 사람이 켜도록 그 자리를 연다.
    static func openLoginItemSettingsIfNeeded() {
        if SMAppService.mainApp.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    // MARK: - 로그인 항목

    enum LoginItemAction: Equatable {
        case register
        case unregister
        case none
    }

    /// 원하는 상태와 지금 상태로 할 일을 정한다.
    ///
    /// **승인을 기다리는 중(`requiresApproval`)이면 켤 때 다시 등록하지 않는다.** 사람이 시스템
    /// 설정의 로그인 항목에서 끈 상태다. 앱이 켤 때마다 다시 넣으면 사람이 끈 것을 앱이 무시한다.
    /// 끌 때는 내린다. 목록에 남아 있으면 사람이 헷갈린다.
    ///
    /// **빠져 있어도 `mayRegister` 가 아니면 넣지 않는다.** 시스템 설정에서 항목을 지우면
    /// `notRegistered` 가 된다. 뜰 때마다 넣으면 지운 것이 다음 실행에 되살아난다. 넣는 것은
    /// 사람이 토글을 켤 때와 처음 한 번뿐이다 (`syncLoginItem`).
    nonisolated static func loginItemAction(
        isOn: Bool, status: SMAppService.Status, mayRegister: Bool
    ) -> LoginItemAction {
        switch status {
        case .enabled:
            return isOn ? .none : .unregister
        case .requiresApproval:
            return isOn ? .none : .unregister
        case .notRegistered, .notFound:
            return isOn && mayRegister ? .register : .none
        @unknown default:
            return isOn && mayRegister ? .register : .none
        }
    }

    /// 로그인 항목에 한 번이라도 넣었는가. 넣은 뒤로는 뜰 때 다시 넣지 않는다.
    static let loginItemRegisteredKey = "loginItemRegistered"

    /// 마지막으로 로그인 항목을 맞추다 실패한 까닭. 없으면 nil.
    ///
    /// 화면에는 띄우지 않는다. 번들 밖(`swift run`)이나 서명이 없는 빌드에서 늘 실패하고, 사람이
    /// 할 수 있는 일이 없다. 사용자 맥에서 "로그인해도 안 뜬다" 를 볼 때 로그와 함께 본다.
    private(set) static var loginItemProblem: String?

    /// 설정에 맞게 로그인 항목을 등록하거나 내린다. 앱이 뜰 때와 설정을 바꿀 때 부른다.
    ///
    /// 뜰 때(`userChanged == false`)는 처음 한 번만 넣는다. 그 뒤로는 상태만 읽고, 꺼 두었으면 내린다.
    static func syncLoginItem(userChanged: Bool, _ store: UserDefaults = .standard) async {
        let service = SMAppService.mainApp
        let isOn = UpdatePreferences.launchesAtLogin(store)
        if service.status == .enabled { store.set(true, forKey: loginItemRegisteredKey) }
        let mayRegister = userChanged || !store.bool(forKey: loginItemRegisteredKey)
        switch loginItemAction(isOn: isOn, status: service.status, mayRegister: mayRegister) {
        case .none:
            if isOn, service.status == .requiresApproval {
                log.notice("로그인 항목이 시스템 설정에서 꺼져 있어 다시 넣지 않습니다")
            } else if isOn, service.status != .enabled {
                log.notice("로그인 항목이 시스템 설정에서 빠져 있어 다시 넣지 않습니다")
            }
            loginItemProblem = nil
        case .register:
            do {
                try service.register()
                store.set(true, forKey: loginItemRegisteredKey)
                loginItemProblem = nil
                log.notice("로그인 항목에 넣었습니다 [상태: \(String(describing: service.status), privacy: .public)]")
            } catch {
                loginItemProblem = error.localizedDescription
                log.error("로그인 항목에 넣지 못했습니다 [\(error.localizedDescription, privacy: .public)]")
            }
        case .unregister:
            do {
                try await service.unregister()
                loginItemProblem = nil
                log.notice("로그인 항목에서 뺐습니다")
            } catch {
                loginItemProblem = error.localizedDescription
                log.error("로그인 항목에서 빼지 못했습니다 [\(error.localizedDescription, privacy: .public)]")
            }
        }
    }

    // MARK: - 로그인할 때 뜬 경우

    /// 이 실행을 띄운 Apple Event 가 로그인 항목으로 띄운 것인가.
    ///
    /// 옛 로그인 항목(`LSSharedFileList`)으로 뜨면 앱을 여는 이벤트(`kAEOpenApplication`)에 그렇다는
    /// 표시(`keyAELaunchedAsLogInItem`)가 실린다. **`SMAppService.mainApp` 으로 뜬 실행에는 실리지
    /// 않았다.** 재부팅 뒤 로그인 항목으로 뜬 스토어 앱이 창과 Dock 아이콘을 띄운 채 있었다. 그래서
    /// 이것 하나로 정하지 않고 로그인 세션 시각과 함께 본다 (`quietLaunchReason`).
    nonisolated static func isLoginItemLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event,
              event.eventClass == AEEventClass(kCoreEventClass),
              event.eventID == AEEventID(kAEOpenApplication)
        else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == OSType(keyAELaunchedAsLogInItem)
    }

    /// 로그인 세션이 시작된 뒤 이 시간 안에 뜬 실행은 로그인할 때 뜬 것으로 본다.
    ///
    /// 로그인 항목은 로그인 직후 차례로 뜨지만, 디스크가 느리거나 앱이 많으면 1분을 넘기기도 한다.
    /// 길게 잡을수록 로그인 직후 사람이 직접 띄운 앱도 창 없이 뜬다. 3분으로 둔다.
    nonisolated static let loginGrace: TimeInterval = 3 * 60

    /// 창 없이 시작하는 까닭. 로그에 남긴다.
    enum QuietLaunchReason: Equatable {
        /// 앱을 연 이벤트에 로그인 항목 표시가 있었다.
        case loginItemEvent
        /// 로그인 세션이 시작된 직후에 떴다. 로그인 항목이나 "다시 로그인할 때 윈도우 다시 열기" 로
        /// 되살아난 실행이 여기 든다.
        case loginSession
        /// 창 없이 자기 업데이트하고 다시 떴다 (`markQuietRelaunch`).
        case quietRelaunch
    }

    /// 이 실행을 창 없이(메뉴 막대로만) 시작할지와 그 까닭. 창을 띄울 실행이면 nil 이다.
    ///
    /// **메뉴 막대에 두지 않으면 언제나 창을 띄운다.** 창 없이 뜨면 Dock 에만 있는 앱이 된다.
    ///
    /// **로그인 시 자동 실행을 껐으면 로그인 직후라도 창을 띄운다.** 그때 뜬 앱은 사람이 직접 띄운
    /// 것이다. 창 없이 자기 업데이트하고 다시 뜬 것은 자동 실행과 상관없이 창 없이 시작한다.
    ///
    /// **로그인 세션 시각은 조금 앞서도 받는다.** 세션 기록과 로그인 항목 실행 중 어느 쪽이
    /// 먼저인지 정해져 있지 않다. 시계가 크게 틀어진 것(1분 넘게 앞섬)만 믿지 않는다.
    nonisolated static func quietLaunchReason(
        staysInMenuBar: Bool,
        launchesAtLogin: Bool,
        loginItemEvent: Bool,
        quietRelaunch: Bool,
        sinceLogin: TimeInterval?
    ) -> QuietLaunchReason? {
        guard staysInMenuBar else { return nil }
        if quietRelaunch { return .quietRelaunch }
        guard launchesAtLogin else { return nil }
        if loginItemEvent { return .loginItemEvent }
        if let sinceLogin, sinceLogin > -60, sinceLogin < loginGrace { return .loginSession }
        return nil
    }

    /// 로그인 기록 한 줄 (utmpx). 판단과 읽기를 나눠 시험하려고 둔다.
    struct LoginRecord: Equatable {
        var user: String
        var line: String
        var isUserProcess: Bool
        var time: Date
    }

    /// 이 사용자가 화면(console)으로 마지막에 로그인한 시각. 없으면 nil.
    ///
    /// 터미널(`ttys000`)이나 원격 로그인은 맥에 로그인한 것이 아니다. console 줄만 본다.
    nonisolated static func latestConsoleLogin(_ records: [LoginRecord], user: String) -> Date? {
        records
            .filter { $0.isUserProcess && $0.line == "console" && $0.user == user }
            .map(\.time)
            .max()
    }

    /// 로그인 기록을 읽는다 (`getutxent`). `who` 가 보여주는 그 기록이다.
    nonisolated static func loginRecords() -> [LoginRecord] {
        func text<T>(_ field: T) -> String {
            withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        var records: [LoginRecord] = []
        setutxent()
        defer { endutxent() }
        while let entry = getutxent() {
            let record = entry.pointee
            records.append(LoginRecord(
                user: text(record.ut_user),
                line: text(record.ut_line),
                isUserProcess: record.ut_type == USER_PROCESS,
                time: Date(timeIntervalSince1970: TimeInterval(record.ut_tv.tv_sec)
                    + TimeInterval(record.ut_tv.tv_usec) / 1_000_000)
            ))
        }
        return records
    }

    // MARK: - 창 없이 자기 업데이트한 경우

    /// 창 없이 자기를 갈아끼우며 남긴 시각 (`markQuietRelaunch`).
    nonisolated static let quietRelaunchKey = "menuBarQuietRelaunchAt"

    /// 창 없이 메뉴 막대에만 떠 있다가 자기를 갈아끼운다. 다시 뜬 앱은 교체 스크립트의 `open` 으로
    /// 뜨므로 로그인 항목 표시가 없다. 이것을 남겨 두지 않으면 첫 창을 띄우고 앞으로 나와, 일하던
    /// 사람 앞에 창이 튀어나온다.
    nonisolated static func markQuietRelaunch(now: Date = .now, _ store: UserDefaults = .standard) {
        store.set(now, forKey: quietRelaunchKey)
    }

    /// 창 없이 다시 뜨기로 한 실행인가. 읽으면 지운다.
    ///
    /// **오래된 표시는 버린다.** 교체 스크립트가 앱을 다시 띄우지 못하고 끝나면 표시가 남는다.
    /// 그 뒤 사람이 직접 띄운 앱의 첫 창을 닫으면 안 된다. 스크립트는 앱이 끝나길 20초까지
    /// 기다리고 번들을 옮기므로 2분이면 넉넉하다.
    nonisolated static func takeQuietRelaunch(now: Date = .now, _ store: UserDefaults = .standard) -> Bool {
        guard let markedAt = store.object(forKey: quietRelaunchKey) as? Date else { return false }
        store.removeObject(forKey: quietRelaunchKey)
        let elapsed = now.timeIntervalSince(markedAt)
        return elapsed >= 0 && elapsed < 120
    }

    /// 창 없이 시작하기로 했으면 그때 시각. 첫 창을 닫는 데 쓰고 한 번 쓰면 비운다.
    private static var loginLaunchAt: ContinuousClock.Instant?

    /// 창 없이 시작할지 이미 정했는가. 한 실행에 한 번만 정한다.
    private static var decidedQuietLaunch = false

    /// 창 없이 시작할 실행이면 그렇게 적어 두고 Dock 에서 뺀다 (`AppDelegate`).
    ///
    /// **두 번 부른다.** `applicationWillFinishLaunching` 에서 먼저 부르면 Dock 아이콘이 잠깐이라도
    /// 뜨지 않는다. 그때는 앱을 연 이벤트가 아직 없어 세션 시각과 자기 업데이트 표시만 본다.
    /// `applicationDidFinishLaunching` 에서 이벤트를 들고 한 번 더 본다. 한 번 창 없이 시작하기로
    /// 했으면 다시 정하지 않는다. 다시 정하면 첫 창을 닫은 뒤에 사람이 연 창까지 닫는다.
    static func noteLaunch(_ event: NSAppleEventDescriptor?, now: Date = .now) {
        guard !decidedQuietLaunch else { return }
        let sinceLogin = latestConsoleLogin(loginRecords(), user: NSUserName()).map { now.timeIntervalSince($0) }
        guard let reason = quietLaunchReason(
            staysInMenuBar: UpdatePreferences.staysInMenuBar(),
            launchesAtLogin: UpdatePreferences.launchesAtLogin(),
            loginItemEvent: isLoginItemLaunch(event),
            quietRelaunch: takeQuietRelaunch(now: now),
            sinceLogin: sinceLogin
        ) else { return }
        decidedQuietLaunch = true
        loginLaunchAt = .now
        switch reason {
        case .quietRelaunch:
            log.notice("창 없이 업데이트하고 다시 떠서 창을 열지 않습니다")
        case .loginItemEvent:
            log.notice("로그인 항목으로 떠서 창을 열지 않습니다")
        case .loginSession:
            log.notice("로그인한 지 \(Int(sinceLogin ?? 0), privacy: .public)초 만에 떠서 창을 열지 않습니다")
        }
        applyActivationPolicy(hasWindow: false)
    }

    /// 지금 뜬 창을 닫아야 하는가. 창 없이 시작한 직후의 첫 창만 닫는다.
    ///
    /// **시간을 둔다.** SwiftUI 가 첫 창을 만들지 않는 때가 있다. 그때 표시가 남아 있으면 한참
    /// 뒤에 사람이 연 창을 닫아 버린다. 뜬 지 몇 초 안의 창만 첫 창으로 친다.
    static func takeFirstWindowSuppression(now: ContinuousClock.Instant = .now) -> Bool {
        guard let launchedAt = loginLaunchAt else { return false }
        loginLaunchAt = nil
        return now - launchedAt < .seconds(10)
    }

    /// 사람이 창을 열려고 했다. 창 없이 시작했어도 이제 뜨는 창은 닫지 않는다.
    ///
    /// 로그인 직후 Dock·Finder 에서 다시 열거나(`applicationShouldHandleReopen`) 패널의 "스토어
    /// 열기" 를 누르면 그 창이 첫 창이 된다. 표시가 남아 있으면 그 창을 닫아 버린다.
    static func cancelFirstWindowSuppression() {
        loginLaunchAt = nil
    }
}
