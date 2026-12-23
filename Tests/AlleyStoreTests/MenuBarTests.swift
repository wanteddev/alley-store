import AlleyShared
import AppKit
import Foundation
import ServiceManagement
import Testing

@testable import AlleyStoreCore

/// 메뉴 막대 아이콘과 패널이 보여줄 것 (ADR-0090).
@Suite("메뉴 막대 표시")
struct MenuBarStatusTests {
    @Test("업데이트와 새 앱을 더해 배지로 단다. 없으면 달지 않는다")
    func badgeCounts() {
        #expect(MenuBarStatus.badge(isSignedOut: false, updates: 2, newApps: 1) == .count(3))
        #expect(MenuBarStatus.badge(isSignedOut: false, updates: 0, newApps: 1) == .count(1))
        #expect(MenuBarStatus.badge(isSignedOut: false, updates: 0, newApps: 0) == MenuBarStatus.Badge.none)
    }

    @Test("로그인이 풀렸으면 수 대신 점이다")
    func badgeSignedOut() {
        #expect(MenuBarStatus.badge(isSignedOut: true, updates: 2, newApps: 1) == .signedOut)
        #expect(MenuBarStatus.badge(isSignedOut: true, updates: 0, newApps: 0) == .signedOut)
    }

    @Test("Dock 배지는 메뉴 막대와 같은 수이고, 없거나 로그인이 풀렸으면 지운다")
    func dockBadge() {
        #expect(MenuBarStatus.dockBadgeLabel(.count(3)) == "3")
        #expect(MenuBarStatus.dockBadgeLabel(.count(120)) == "99+")
        #expect(MenuBarStatus.dockBadgeLabel(MenuBarStatus.Badge.none) == nil)
        #expect(MenuBarStatus.dockBadgeLabel(.signedOut) == nil)
        // 메뉴 막대와 Dock 이 같은 배지에서 나온다.
        let badge = MenuBarStatus.badge(isSignedOut: false, updates: 2, newApps: 1)
        #expect(MenuBarStatus.dockBadgeLabel(badge) == "3")
    }

    @Test("요약은 있는 쪽만 적는다")
    func summary() {
        #expect(MenuBarStatus.summary(updates: 2, newApps: 1) == "업데이트 2 · 새 앱 1")
        #expect(MenuBarStatus.summary(updates: 2, newApps: 0) == "업데이트 2")
        #expect(MenuBarStatus.summary(updates: 0, newApps: 1) == "새 앱 1")
        #expect(MenuBarStatus.summary(updates: 0, newApps: 0) == "")
    }

    @Test("버전 줄은 깔린 것에서 새것으로, 실행 중이면 덧붙인다")
    func versionLine() {
        #expect(MenuBarStatus.versionLine(installed: "1.2.0", released: "1.3.0", isRunning: false) == "1.2.0 → 1.3.0")
        #expect(MenuBarStatus.versionLine(installed: "1.2.0", released: "1.3.0", isRunning: true) == "1.2.0 → 1.3.0 · 실행 중")
        #expect(MenuBarStatus.versionLine(installed: nil, released: "1.3.0", isRunning: false) == "1.3.0")
    }

    @Test("마지막 확인 시각을 분, 시간, 일로 적는다")
    func checkedText() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(MenuBarStatus.checkedText(nil, now: now) == nil)
        #expect(MenuBarStatus.checkedText(now.addingTimeInterval(-30), now: now) == "방금 확인함")
        #expect(MenuBarStatus.checkedText(now.addingTimeInterval(-5 * 60), now: now) == "5분 전에 확인함")
        #expect(MenuBarStatus.checkedText(now.addingTimeInterval(-59 * 60), now: now) == "59분 전에 확인함")
        #expect(MenuBarStatus.checkedText(now.addingTimeInterval(-2 * 3600), now: now) == "2시간 전에 확인함")
        #expect(MenuBarStatus.checkedText(now.addingTimeInterval(-3 * 86400), now: now) == "3일 전에 확인함")
        // 시계가 뒤로 가도 음수를 적지 않는다.
        #expect(MenuBarStatus.checkedText(now.addingTimeInterval(120), now: now) == "방금 확인함")
    }
}

/// Dock, 로그인 항목, 로그인할 때 뜬 것의 판단 (ADR-0090).
@Suite("메뉴 막대 상주")
struct MenuBarPresenceTests {
    @Test("메뉴 막대에 두는 동안 창이 없을 때만 Dock 에서 뺀다")
    func activationPolicy() {
        func policy(stays: Bool, hides: Bool = false, window: Bool) -> NSApplication.ActivationPolicy {
            MenuBarPresence.activationPolicy(staysInMenuBar: stays, hidesDockIcon: hides, hasWindow: window)
        }
        #expect(policy(stays: true, window: false) == .accessory)
        #expect(policy(stays: true, window: true) == .regular)
        #expect(policy(stays: false, window: false) == .regular)
        #expect(policy(stays: false, window: true) == .regular)
    }

    @Test("Dock 에서 숨기면 창이 있어도 뺀다. 메뉴 막대에 두지 않으면 숨기지 않는다")
    func hidesDockIcon() {
        #expect(MenuBarPresence.activationPolicy(staysInMenuBar: true, hidesDockIcon: true, hasWindow: true) == .accessory)
        #expect(MenuBarPresence.activationPolicy(staysInMenuBar: false, hidesDockIcon: true, hasWindow: true) == .regular)
        #expect(MenuBarPresence.activationPolicy(staysInMenuBar: false, hidesDockIcon: true, hasWindow: false) == .regular)
    }

    @Test("자동 실행과 Dock 숨기기는 메뉴 막대에 둘 때만 켜진 것으로 친다")
    func dependentPreferences() {
        let store = defaults()
        // 처음에는 메뉴 막대에 두고, 자동 실행은 켜고, Dock 은 숨기지 않는다.
        #expect(UpdatePreferences.launchesAtLogin(store))
        #expect(!UpdatePreferences.hidesDockIcon(store))
        store.set(true, forKey: UpdatePreferences.hidesDockIconKey)
        #expect(UpdatePreferences.hidesDockIcon(store))
        store.set(false, forKey: UpdatePreferences.menuBarKey)
        #expect(!UpdatePreferences.launchesAtLogin(store))
        #expect(!UpdatePreferences.hidesDockIcon(store))
        store.set(true, forKey: UpdatePreferences.menuBarKey)
        store.set(false, forKey: UpdatePreferences.launchAtLoginKey)
        #expect(!UpdatePreferences.launchesAtLogin(store))
    }

    @Test("켜면 등록하고 끄면 내린다. 이미 그 상태면 아무것도 하지 않는다")
    func loginItemTransitions() {
        #expect(MenuBarPresence.loginItemAction(isOn: true, status: .notRegistered, mayRegister: true) == .register)
        #expect(MenuBarPresence.loginItemAction(isOn: true, status: .notFound, mayRegister: true) == .register)
        #expect(MenuBarPresence.loginItemAction(isOn: true, status: .enabled, mayRegister: true) == .none)
        #expect(MenuBarPresence.loginItemAction(isOn: false, status: .enabled, mayRegister: true) == .unregister)
        #expect(MenuBarPresence.loginItemAction(isOn: false, status: .notRegistered, mayRegister: true) == .none)
        #expect(MenuBarPresence.loginItemAction(isOn: false, status: .notFound, mayRegister: true) == .none)
    }

    /// 사람이 시스템 설정에서 끈 것을 앱이 켤 때마다 되살리지 않는다.
    @Test("시스템 설정에서 끈 로그인 항목은 다시 넣지 않고, 끄면 내린다")
    func loginItemRequiresApproval() {
        #expect(MenuBarPresence.loginItemAction(isOn: true, status: .requiresApproval, mayRegister: true) == .none)
        #expect(MenuBarPresence.loginItemAction(isOn: false, status: .requiresApproval, mayRegister: true) == .unregister)
    }

    /// 시스템 설정에서 지운 항목을 뜰 때마다 되살리지 않는다. 끄는 것은 그대로 한다.
    @Test("넣은 적이 있으면 뜰 때 빠져 있어도 다시 넣지 않는다")
    func loginItemRemovedBySystemSettings() {
        #expect(MenuBarPresence.loginItemAction(isOn: true, status: .notRegistered, mayRegister: false) == .none)
        #expect(MenuBarPresence.loginItemAction(isOn: true, status: .notFound, mayRegister: false) == .none)
        #expect(MenuBarPresence.loginItemAction(isOn: false, status: .enabled, mayRegister: false) == .unregister)
    }

    private func defaults() -> UserDefaults {
        let name = "menu-bar-\(UUID().uuidString)"
        let store = UserDefaults(suiteName: name)!
        store.removePersistentDomain(forName: name)
        return store
    }

    @Test("창 없이 자기 업데이트한 표시는 한 번만 읽힌다")
    func quietRelaunchIsTakenOnce() {
        let store = defaults()
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(!MenuBarPresence.takeQuietRelaunch(now: now, store))
        MenuBarPresence.markQuietRelaunch(now: now, store)
        #expect(MenuBarPresence.takeQuietRelaunch(now: now.addingTimeInterval(15), store))
        #expect(!MenuBarPresence.takeQuietRelaunch(now: now.addingTimeInterval(16), store))
    }

    /// 교체가 실패해 다시 뜨지 못했으면 나중에 사람이 띄운 첫 창을 닫으면 안 된다.
    @Test("오래된 표시는 창 없이 다시 뜬 것으로 보지 않고 지운다")
    func staleQuietRelaunchIsIgnored() {
        let store = defaults()
        let now = Date(timeIntervalSince1970: 1_000_000)
        MenuBarPresence.markQuietRelaunch(now: now, store)
        #expect(!MenuBarPresence.takeQuietRelaunch(now: now.addingTimeInterval(10 * 60), store))
        #expect(store.object(forKey: MenuBarPresence.quietRelaunchKey) == nil)
        // 시계가 뒤로 갔으면 믿지 않는다.
        MenuBarPresence.markQuietRelaunch(now: now, store)
        #expect(!MenuBarPresence.takeQuietRelaunch(now: now.addingTimeInterval(-60), store))
    }

    @Test("메뉴 막대에 두면 로그인 항목 표시, 로그인 직후, 창 없이 다시 뜬 것은 창 없이 시작한다")
    func quietLaunchReasons() {
        func reason(
            stays: Bool = true, atLogin: Bool = true, event: Bool = false, relaunch: Bool = false,
            since: TimeInterval? = nil
        ) -> MenuBarPresence.QuietLaunchReason? {
            MenuBarPresence.quietLaunchReason(
                staysInMenuBar: stays, launchesAtLogin: atLogin, loginItemEvent: event,
                quietRelaunch: relaunch, sinceLogin: since
            )
        }
        #expect(reason(event: true) == .loginItemEvent)
        #expect(reason(relaunch: true) == .quietRelaunch)
        // SMAppService 로그인 항목에는 표시가 실리지 않는다. 로그인 직후면 창 없이 시작한다.
        #expect(reason(since: 20) == .loginSession)
        #expect(reason(since: 179) == .loginSession)
        // 세션 기록이 조금 늦게 남아도 받는다.
        #expect(reason(since: -5) == .loginSession)
        // 사람이 나중에 직접 띄우면 창을 띄운다.
        #expect(reason(since: 180) == nil)
        #expect(reason(since: 3600) == nil)
        #expect(reason(since: nil) == nil)
        #expect(reason(since: -120) == nil)
        // 메뉴 막대에 두지 않으면 언제나 창을 띄운다.
        #expect(reason(stays: false, event: true, relaunch: true, since: 10) == nil)
        // 자동 실행을 껐으면 로그인 직후라도 사람이 띄운 것이다. 자기 업데이트는 그대로 창 없이.
        #expect(reason(atLogin: false, event: true) == nil)
        #expect(reason(atLogin: false, since: 20) == nil)
        #expect(reason(atLogin: false, relaunch: true) == .quietRelaunch)
    }

    @Test("이 사용자의 console 로그인 가운데 마지막 것을 세션 시작으로 본다")
    func consoleLogin() {
        let base = Date(timeIntervalSince1970: 1_000_000)
        let records = [
            MenuBarPresence.LoginRecord(user: "me", line: "console", isUserProcess: true, time: base),
            MenuBarPresence.LoginRecord(user: "me", line: "console", isUserProcess: true, time: base.addingTimeInterval(600)),
            // 터미널은 맥에 로그인한 것이 아니다.
            MenuBarPresence.LoginRecord(user: "me", line: "ttys000", isUserProcess: true, time: base.addingTimeInterval(900)),
            MenuBarPresence.LoginRecord(user: "other", line: "console", isUserProcess: true, time: base.addingTimeInterval(1200)),
            MenuBarPresence.LoginRecord(user: "me", line: "console", isUserProcess: false, time: base.addingTimeInterval(1500)),
        ]
        #expect(MenuBarPresence.latestConsoleLogin(records, user: "me") == base.addingTimeInterval(600))
        #expect(MenuBarPresence.latestConsoleLogin(records, user: "nobody") == nil)
    }

    @Test("이 맥의 로그인 기록을 읽는다")
    func readsLoginRecords() {
        // 시험 기기에 따라 기록이 비어 있을 수 있다. 읽다가 죽지 않고 값이 말이 되는지만 본다.
        for record in MenuBarPresence.loginRecords() where record.isUserProcess {
            #expect(record.time.timeIntervalSince1970 > 0)
        }
    }

    private func openEvent(loginItem: Bool) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor.appleEvent(
            withEventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEOpenApplication),
            targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        if loginItem {
            event.setParam(
                NSAppleEventDescriptor(enumCode: OSType(keyAELaunchedAsLogInItem)),
                forKeyword: AEKeyword(keyAEPropData)
            )
        }
        return event
    }

    @Test("로그인 항목 표시가 실린 열기 이벤트만 로그인할 때 뜬 것이다")
    func loginItemLaunch() {
        #expect(MenuBarPresence.isLoginItemLaunch(openEvent(loginItem: true)))
        #expect(!MenuBarPresence.isLoginItemLaunch(openEvent(loginItem: false)))
        #expect(!MenuBarPresence.isLoginItemLaunch(nil))
    }

    @Test("다른 이벤트에 같은 표시가 있어도 로그인할 때 뜬 것이 아니다")
    func otherEventIsNotLoginLaunch() {
        let reopen = NSAppleEventDescriptor.appleEvent(
            withEventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        reopen.setParam(
            NSAppleEventDescriptor(enumCode: OSType(keyAELaunchedAsLogInItem)),
            forKeyword: AEKeyword(keyAEPropData)
        )
        #expect(!MenuBarPresence.isLoginItemLaunch(reopen))
    }
}

/// 패널의 "새 앱" 은 새 앱 알림과 같은 기준으로 고른다 (`NewAppsNotice.fresh`).
@Suite("패널의 새 앱")
struct MenuBarNewAppsTests {
    private func app(_ name: String, released: Bool = true, isStoreApp: Bool? = nil) -> AppDTO {
        let id = UUID()
        return AppDTO(
            id: id, bundleID: "com.example.\(name.lowercased())",
            name: name, summary: nil,
            ownerID: UUID(),
            latestReleasedVersion: released
                ? VersionDTO(
                    id: UUID(), appID: id, shortVersion: "1.0.0", buildNumber: 1,
                    state: .released, createdAt: Date()
                )
                : nil,
            isStoreApp: isStoreApp,
            createdAt: Date(), updatedAt: Date()
        )
    }

    private func fresh(
        _ apps: [AppDTO], installed: [String: InstalledApp] = [:], seen: Set<String>?
    ) -> [String] {
        NewAppsNotice.fresh(apps: apps, installed: installed, isSelf: { $0.isStoreApp == true }, seen: seen)
            .map(\.name)
    }

    @Test("본 앱 기억이 없으면 새 앱도 없다")
    func noMemory() {
        #expect(fresh([app("Notes")], seen: nil).isEmpty)
    }

    @Test("모르는 출시 앱만 이름순으로 고른다")
    func picksUnseen() {
        let known = app("Known")
        let apps = [app("Zeta"), known, app("Alpha"), app("Draft", released: false), app("Store", isStoreApp: true)]
        #expect(fresh(apps, seen: [known.id.uuidString]) == ["Alpha", "Zeta"])
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func released(_ name: String, daysAgo: Double?) -> AppDTO {
        var made = app(name)
        made.firstReleasedAt = daysAgo.map { now.addingTimeInterval(-$0 * 86_400) }
        return made
    }

    private func listed(
        _ apps: [AppDTO], installed: [String: InstalledApp] = [:], seen: Set<String>?
    ) -> [String] {
        NewAppsNotice.listed(apps: apps, installed: installed, isSelf: { $0.isStoreApp == true }, seen: seen, now: now)
            .map(\.name)
    }

    @Test("출시 7일 안의 앱은 본 적이 있어도 패널에 남는다")
    func recentStaysListed() {
        let recent = released("Recent", daysAgo: 2)
        let old = released("Old", daysAgo: 8)
        let unknownOld = released("UnknownOld", daysAgo: 30)
        let seen: Set<String> = [recent.id.uuidString, old.id.uuidString]
        #expect(listed([recent, old, unknownOld], seen: seen) == ["Recent", "UnknownOld"])
        // 알림은 그대로 모르는 것만 알린다. 한 번 알린 앱을 7일 동안 다시 알리지 않는다.
        #expect(fresh([recent, old, unknownOld], seen: seen) == ["UnknownOld"])
    }

    @Test("7일이 지나거나 첫 출시를 모르면 본 앱은 빠진다")
    func boundaryAndUnknownFirstRelease() {
        let edge = released("Edge", daysAgo: 7)
        let legacy = released("Legacy", daysAgo: nil)
        let seen: Set<String> = [edge.id.uuidString, legacy.id.uuidString]
        #expect(listed([edge, legacy], seen: seen).isEmpty)
    }

    @Test("출시 7일 안이어도 깔린 앱과 스토어 앱 자신은 새 앱이 아니다")
    func recentButInstalledOrSelf() {
        let tool = released("Tool", daysAgo: 1)
        var store = released("Store", daysAgo: 1)
        store.isStoreApp = true
        let installed = InstalledApp(
            bundleID: tool.bundleID, shortVersion: "1.0", buildNumber: 1,
            location: URL(fileURLWithPath: "/Applications/Tool.app"), bundleVersion: "1"
        )
        #expect(listed([tool, store], installed: [tool.bundleID: installed], seen: []).isEmpty)
    }

    @Test("본 앱 기억이 없어도 출시 7일 안의 앱은 새 앱이다")
    func recentWithoutMemory() {
        #expect(listed([released("Recent", daysAgo: 1), released("Old", daysAgo: 20)], seen: nil) == ["Recent"])
    }

    @Test("깔려 있는 앱은 새 앱이 아니다")
    func skipsInstalled() {
        let installedApp = app("Tool")
        let installed = InstalledApp(
            bundleID: installedApp.bundleID, shortVersion: "1.0", buildNumber: 1,
            location: URL(fileURLWithPath: "/Applications/Tool.app"), bundleVersion: "1"
        )
        #expect(fresh([installedApp], installed: [installedApp.bundleID: installed], seen: []).isEmpty)
    }
}

/// 메뉴 막대 아이콘 그림과 받아 둔 것 (ADR-0090).
@Suite("메뉴 막대 아이콘")
struct MenuBarIconTests {
    private let server = URL(string: "https://store.example.com")!

    @Test("기본 그림은 18pt 템플릿이다")
    func defaultImageIsTemplate() {
        let image = MenuBarIcon.defaultImage()
        #expect(image.isTemplate)
        #expect(image.size == NSSize(width: 18, height: 18))
    }

    @Test("올린 PNG 를 템플릿으로 바꾸고, 그림이 아니면 버린다")
    func templateFromData() throws {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let image = try #require(MenuBarIcon.templateImage(from: png))
        #expect(image.isTemplate)
        #expect(image.size == MenuBarIcon.size)
        #expect(MenuBarIcon.templateImage(from: Data("not an image".utf8)) == nil)
    }

    @Test("같은 주소면 다시 받지 않고, 바뀌면 받고, 비면 기본으로 돌아간다")
    func syncDecision() {
        let address = "https://store.example.com/branding/menu-bar-icon.png?v=1"
        #expect(MenuBarIcon.sync(iconURL: address, cachedURL: address, hasCachedImage: true, server: server) == .keep)
        #expect(MenuBarIcon.sync(iconURL: address, cachedURL: nil, hasCachedImage: false, server: server)
            == .download(URL(string: address)!))
        // 주소는 같아도 그림 파일이 없으면 다시 받는다.
        #expect(MenuBarIcon.sync(iconURL: address, cachedURL: address, hasCachedImage: false, server: server)
            == .download(URL(string: address)!))
        #expect(MenuBarIcon.sync(
            iconURL: "https://store.example.com/branding/menu-bar-icon.png?v=2",
            cachedURL: address, hasCachedImage: true, server: server
        ) == .download(URL(string: "https://store.example.com/branding/menu-bar-icon.png?v=2")!))
        // 관리자가 지웠거나 예전 서버라 필드가 없다.
        #expect(MenuBarIcon.sync(iconURL: nil, cachedURL: address, hasCachedImage: true, server: server) == .useDefault)
        #expect(MenuBarIcon.sync(iconURL: nil, cachedURL: nil, hasCachedImage: false, server: server) == .keep)
    }

    @Test("상대 주소는 서버 주소에 붙인다")
    func relativeAddress() {
        #expect(MenuBarIcon.sync(
            iconURL: "/branding/menu-bar-icon.png?v=3", cachedURL: nil, hasCachedImage: false, server: server
        ) == .download(URL(string: "https://store.example.com/branding/menu-bar-icon.png?v=3")!))
    }
}
