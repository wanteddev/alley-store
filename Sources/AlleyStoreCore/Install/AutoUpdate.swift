import AlleyShared
import AppKit
import Foundation

/// 앱 자동 업데이트 설정 (ADR-0073). 사람마다 자기 맥에 둔다.
///
/// 서버에 두지 않는 이유는 조직이 정할 일이 아니어서다. 앱을 쓰는 중에 바뀌는 것을 싫어하는
/// 사람도, 늘 최신이길 바라는 사람도 있다.
///
/// **스토어 앱 자신은 여기에 없다.** 끌 수 없다. 스토어 앱이 낡으면 다른 앱을 받는 길
/// 자체가 낡는다.
enum UpdatePreferences {
    /// 다른 앱을 묻지 않고 업데이트할지. 설정 창의 "앱 자동 업데이트" 가 이 값이다.
    static let appsKey = "autoUpdateApps"

    /// 기본으로 켠다. 사내 앱은 대개 최신을 쓰는 편이 낫고, 켜두지 않으면 기능이 있어도
    /// 대부분 모른다. 설정 창의 `@AppStorage` 기본값도 이 값과 같아야 한다.
    static let defaultValue = true

    static func autoUpdatesApps(_ store: UserDefaults = .standard) -> Bool {
        store.object(forKey: appsKey) as? Bool ?? defaultValue
    }

    /// 스토어 앱이 꺼져 있어도 확인해 알릴지 (이슈 #74, ADR-0088). 업데이트, 새 앱, 로그인이
    /// 풀린 것을 모두 이 값 하나로 켜고 끈다. 설정 창의 "새 앱 출시 및 앱 업데이트 알림" 이
    /// 이 값이다. 로그인이 풀렸다는 알림은 이름에 없지만 같은 값을 따른다. 기본으로 켠다.
    /// 설정 창의 `@AppStorage` 기본값도 같아야 한다.
    ///
    /// 키 이름은 업데이트만 알리던 때의 것이다. 바꾸면 이미 끈 사람의 설정이 풀린다.
    static let backgroundKey = "backgroundUpdateCheck"

    static func checksInBackground(_ store: UserDefaults = .standard) -> Bool {
        store.object(forKey: backgroundKey) as? Bool ?? defaultValue
    }

    /// 메뉴 막대에 둘지 (ADR-0090). 설정 창의 "메뉴 막대에 두기" 가 이 값이다. 켜면 창이 없을 때
    /// Dock 에 보이지 않는다. 기본으로 켠다. 설정 창의 `@AppStorage` 기본값도 같아야 한다.
    static let menuBarKey = "staysInMenuBar"

    static func staysInMenuBar(_ store: UserDefaults = .standard) -> Bool {
        store.object(forKey: menuBarKey) as? Bool ?? defaultValue
    }

    /// 맥에 로그인할 때 메뉴 막대로 띄울지. 설정 창의 "로그인 시 자동 실행" 이 이 값이다. 기본으로 켠다.
    ///
    /// **메뉴 막대에 두지 않으면 꺼진 것으로 친다.** 메뉴 막대 없이 로그인할 때 뜨면 매번 창이
    /// 튀어나온다. 알림은 스토어 앱이 꺼져 있어도 오므로(ADR-0088) 띄워서 얻을 것이 없다.
    static let launchAtLoginKey = "launchesAtLogin"

    static func launchesAtLogin(_ store: UserDefaults = .standard) -> Bool {
        staysInMenuBar(store) && (store.object(forKey: launchAtLoginKey) as? Bool ?? true)
    }

    /// 창을 열어도 Dock 에 아이콘을 띄우지 않을지. 설정 창의 "Dock에서 숨기기" 가 이 값이다.
    ///
    /// **기본으로 끈다.** 켜면 창이 떠 있어도 화면 위 앱 메뉴가 없고 ⌘Tab 에서 빠진다. 바라는
    /// 사람만 켠다. 메뉴 막대에 두지 않으면 꺼진 것으로 친다. 둘 다 숨으면 앱으로 돌아갈 길이 없다.
    static let hidesDockIconKey = "hidesDockIcon"

    static func hidesDockIcon(_ store: UserDefaults = .standard) -> Bool {
        staysInMenuBar(store) && store.bool(forKey: hidesDockIconKey)
    }

    /// 백그라운드 확인이 이미 알린 업데이트. 번들 ID → 출시본의 버전 ID (`UpdateNotice`).
    static let notifiedKey = "notifiedBackgroundUpdates"

    static func notifiedUpdates(_ store: UserDefaults = .standard) -> [String: String] {
        store.dictionary(forKey: notifiedKey) as? [String: String] ?? [:]
    }

    static func rememberNotified(_ notified: [String: String], _ store: UserDefaults = .standard) {
        store.set(notified, forKey: notifiedKey)
    }

    /// 이 사람이 이미 아는 앱. 앱 ID 문자열들 (`NewAppsNotice`).
    ///
    /// 키가 없으면 nil 이다. "아직 아무것도 기억하지 않았다" 와 "본 앱이 없다" 는 다르다.
    /// 앞의 것이면 알리지 않고 기억부터 한다.
    static let seenAppsKey = "seenApps"

    static func seenApps(_ store: UserDefaults = .standard) -> Set<String>? {
        (store.array(forKey: seenAppsKey) as? [String]).map(Set.init)
    }

    static func rememberSeen(_ ids: Set<String>, _ store: UserDefaults = .standard) {
        store.set(ids.sorted(), forKey: seenAppsKey)
    }

    /// 스토어 앱 창에서 목록을 받았을 때 부른다. 창에서 이미 본 앱을 새 앱으로 알리지 않는다.
    /// 출시본이 없는 앱은 넣지 않는다. 출시되면 새 앱이다.
    static func markSeen(_ apps: [AppDTO], _ store: UserDefaults = .standard) {
        let released = apps.filter { $0.latestReleasedVersion != nil }.map(\.id.uuidString)
        rememberSeen((seenApps(store) ?? []).union(released), store)
    }

    /// 로그인이 풀렸다고 이미 알린 토큰의 지문 (`SignedOutNotice`).
    static let signedOutNoticeKey = "notifiedSignedOutToken"

    static func notifiedSignedOut(_ store: UserDefaults = .standard) -> String? {
        store.string(forKey: signedOutNoticeKey)
    }

    static func rememberSignedOut(_ fingerprint: String, _ store: UserDefaults = .standard) {
        store.set(fingerprint, forKey: signedOutNoticeKey)
    }

    /// 서버가 알려준 스토어 이름. 스토어 앱이 `/meta` 를 받을 때 남긴다.
    ///
    /// 조직마다 이름이 다르다. 백그라운드 확인은 로그인이 풀렸을 때도 이름을 써야 하는데,
    /// 그때 서버에 다시 묻지 않으려고 남겨둔다.
    static let storeNameKey = "storeName"

    static func storeName(_ store: UserDefaults = .standard) -> String? {
        store.string(forKey: storeNameKey)
    }

    static func rememberStoreName(_ name: String, _ store: UserDefaults = .standard) {
        store.set(name, forKey: storeNameKey)
    }

    /// 실행 중이라 물어본 업데이트. 번들 ID → 물어본 출시본의 버전 ID (ADR-0074).
    ///
    /// 버전마다 한 번만 묻는다. "나중에" 를 누른 사람에게 30분마다 같은 것을 물으면 결국
    /// 읽지 않고 닫게 된다. 새 버전이 나오면 ID 가 바뀌어 다시 묻는다.
    static let askedRunningKey = "askedRunningUpdates"

    static func askedRunning(_ store: UserDefaults = .standard) -> [String: String] {
        store.dictionary(forKey: askedRunningKey) as? [String: String] ?? [:]
    }

    static func rememberAsked(_ apps: [AppDTO], _ store: UserDefaults = .standard) {
        var asked = askedRunning(store)
        for app in apps {
            guard let version = app.latestReleasedVersion else { continue }
            asked[app.bundleID] = version.id.uuidString
        }
        store.set(asked, forKey: askedRunningKey)
    }
}

/// 묻지 않고 업데이트할 앱을 고른다 (ADR-0073).
enum AutoUpdate {
    /// 자동으로 받을 앱들.
    ///
    /// **업데이트 있음(`updateAvailable`)인 앱만 고른다.** 깔린 것이 스토어보다 새것이거나
    /// 버전을 알 수 없으면 사람이 누를 때도 덮어쓸지 묻는다 (`reinstallWarning`). 개발자가
    /// 직접 넣은 빌드일 때가 많아서, 묻던 것을 묻지 않고 하면 그 빌드가 사라진다.
    ///
    /// **실행 중인 앱은 건너뛴다.** 쓰는 중에 바꿔치면 저장하지 않은 것이 날아간다. 다음
    /// 확인 때 다시 본다.
    static func candidates(
        in catalog: [AppDTO],
        state: (AppDTO) -> InstallState,
        isRunning: (String) -> Bool
    ) -> [AppDTO] {
        catalog.filter { app in
            state(app) == .updateAvailable && !isRunning(app.bundleID)
        }
    }

    /// 실행 중이라 건너뛴 앱 가운데 종료하고 업데이트할지 물어볼 것들 (ADR-0074).
    ///
    /// 자동으로 받을 앱과 기준이 같고 실행 중이라는 것만 다르다. 이 버전을 이미 물어봤으면
    /// 빼고, 그 앱은 목록의 "업데이트" 버튼으로 남는다.
    static func runningCandidates(
        in catalog: [AppDTO],
        state: (AppDTO) -> InstallState,
        isRunning: (String) -> Bool,
        alreadyAsked: [String: String]
    ) -> [AppDTO] {
        catalog.filter { app in
            guard state(app) == .updateAvailable, isRunning(app.bundleID),
                  let version = app.latestReleasedVersion
            else { return false }
            return alreadyAsked[app.bundleID] != version.id.uuidString
        }
    }

    /// 그 번들 ID 의 앱이 지금 떠 있는가.
    @MainActor
    static func isRunning(bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }
}

extension AutoUpdate {
    /// 앱에 정상 종료를 요청하고 끝날 때까지 기다린다. 끝나면 true.
    ///
    /// **강제로 종료하지 않는다.** `terminate()` 는 앱에 종료를 요청할 뿐이라, 저장하지
    /// 않은 작업이 있으면 앱이 묻는다. 사람이 거기서 취소하거나 앱이 응답하지 않으면 시간이
    /// 다 될 때까지 기다리고 그 앱은 건너뛴다. 업데이트가 늦는 편이 작업을 날리는 것보다
    /// 낫다 (설계 문서 5.5 교체 절차).
    @MainActor
    static func quit(bundleID: String, timeout: Duration = .seconds(30)) async -> Bool {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
            app.terminate()
        }
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if !isRunning(bundleID: bundleID) { return true }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return !isRunning(bundleID: bundleID)
    }
}
