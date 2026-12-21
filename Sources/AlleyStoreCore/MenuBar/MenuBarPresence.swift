import AppKit
import OSLog
import ServiceManagement

/// 메뉴 막대에 상주하는 방식 (ADR-0090).
///
/// "메뉴 막대에 두기" 를 켜면 셋이 함께 바뀐다.
///
/// - 맥에 로그인할 때 스토어 앱이 뜬다 (`SMAppService.mainApp`). 그렇게 뜨면 창을 열지 않는다
/// - 창이 없으면 Dock 에 보이지 않는다 (`.accessory`). 창을 열면 보통 앱(`.regular`)으로 돌아간다
/// - 메뉴 막대 아이콘이 뜬다 (`AlleyStoreApp` 의 `MenuBarExtra`)
///
/// 끄면 셋 다 되돌린다. 창을 닫아도 앱이 끝나지 않는 것은 켜든 끄든 같다 (`AppDelegate`).
@MainActor
enum MenuBarPresence {
    /// `log stream --predicate 'category == "menu-bar"'` 로 이것만 본다.
    static let log = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "alley-store",
        category: "menu-bar"
    )

    // MARK: - Dock

    /// 메뉴 막대에 두는 동안 창이 없으면 Dock 에서 뺀다. 창이 있으면 보통 앱이다. 창이 떠 있는데
    /// Dock 에 없으면 ⌘Tab 으로도 돌아갈 수 없다.
    nonisolated static func activationPolicy(staysInMenuBar: Bool, hasWindow: Bool) -> NSApplication.ActivationPolicy {
        staysInMenuBar && !hasWindow ? .accessory : .regular
    }

    /// 지금 설정과 창 상태에 맞게 Dock 에 보일지 정한다. 창이 열리고 닫힐 때와 설정을 바꿀 때 부른다.
    static func applyActivationPolicy(hasWindow: Bool) {
        let policy = activationPolicy(staysInMenuBar: UpdatePreferences.staysInMenuBar(), hasWindow: hasWindow)
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        // 메뉴 막대에서 창을 열면 앱이 앞에 나오지 않은 채 창만 생긴다. 보통 앱으로 돌아갈 때 앞으로
        // 가져와야 창이 다른 창 뒤에 숨지 않는다.
        if policy == .regular, hasWindow { NSApp.activate() }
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
        let isOn = UpdatePreferences.staysInMenuBar(store)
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
    /// 로그인 항목으로 뜨면 앱을 여는 이벤트(`kAEOpenApplication`)에 그렇다는 표시
    /// (`keyAELaunchedAsLogInItem`)가 실린다. 사람이 직접 띄운 것과 가를 다른 공개된 길이 없다.
    nonisolated static func isLoginItemLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event,
              event.eventClass == AEEventClass(kCoreEventClass),
              event.eventID == AEEventID(kAEOpenApplication)
        else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == OSType(keyAELaunchedAsLogInItem)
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

    /// 로그인 항목으로 떴으면 그때 시각. 첫 창을 닫는 데 쓰고 한 번 쓰면 비운다.
    private static var loginLaunchAt: ContinuousClock.Instant?

    /// 로그인 항목으로 뜬 것, 또는 창 없이 자기 업데이트하고 다시 뜬 것을 적어 둔다
    /// (`AppDelegate`). 메뉴 막대에 두지 않기로 했으면 창을 연다.
    static func noteLaunch(_ event: NSAppleEventDescriptor?) {
        let quietRelaunch = takeQuietRelaunch()
        guard UpdatePreferences.staysInMenuBar(), isLoginItemLaunch(event) || quietRelaunch else { return }
        guard loginLaunchAt == nil else { return }
        loginLaunchAt = .now
        if quietRelaunch {
            log.notice("창 없이 업데이트하고 다시 떠서 창을 열지 않습니다")
        } else {
            log.notice("로그인할 때 떠서 창을 열지 않습니다")
        }
        applyActivationPolicy(hasWindow: false)
    }

    /// 지금 뜬 창을 닫아야 하는가. 로그인 항목으로 뜬 직후의 첫 창만 닫는다.
    ///
    /// **시간을 둔다.** SwiftUI 가 첫 창을 만들지 않는 때가 있다. 그때 표시가 남아 있으면 한참
    /// 뒤에 사람이 연 창을 닫아 버린다. 뜬 지 몇 초 안의 창만 첫 창으로 친다.
    static func takeFirstWindowSuppression(now: ContinuousClock.Instant = .now) -> Bool {
        guard let launchedAt = loginLaunchAt else { return false }
        loginLaunchAt = nil
        return now - launchedAt < .seconds(10)
    }
}
