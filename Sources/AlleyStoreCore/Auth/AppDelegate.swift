import AlleyShared
import AppKit
import Observation
import os
import UserNotifications

/// 커스텀 스킴 URL 을 Apple Event 로 받는다. 로그인 콜백(ADR-0068)과 앱 공유
/// 링크(ADR-0072)가 이리로 온다.
///
/// **SwiftUI 의 `onOpenURL` 을 쓰지 않는다.** `WindowGroup` 은 URL 이 들어오면 그것을
/// 받을 창을 고르는데, 고르지 못하면 새 창을 하나 더 띄운다. 이 앱은 창이 하나뿐이어야
/// 한다(새 창 메뉴도 뺐다). 처리기를 직접 걸면 창과 상관없이 받는다.
///
/// **두 번 건다.** 앱을 띄운 URL 은 `applicationWillFinishLaunching` 과
/// `applicationDidFinishLaunching` 사이에 온다. 공유 링크는 앱이 꺼져 있을 때 누르는
/// 경우가 많아서 그것을 받아야 한다. 그런데 같은 이벤트에 AppKit 도 처리기를 걸고,
/// 나중에 건 것이 이긴다. 그래서 시작 직후에 한 번 더 건다.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 사용자 맥에서 "링크를 눌렀는데 안 열린다" 를 볼 때
    /// `log stream --predicate 'category == "app-link"'` 로 이것만 걸러낸다.
    private static let log = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "alley-store",
        category: "app-link"
    )

    /// 앱 전체가 보는 상태. 창보다 오래 산다 (`AlleyStoreApp`).
    let model = StoreModel()

    func applicationWillFinishLaunching(_ notification: Notification) {
        installURLHandler()
        // 업데이트 알림을 눌러 앱이 켜졌으면 그 응답이 실행 직후에 온다. 그 전에 받을
        // 자리를 걸어둬야 한다 (이슈 #74).
        UNUserNotificationCenter.current().delegate = self
        // 로그인할 때 떴으면 창 없이 메뉴 막대로만 시작한다 (ADR-0090). 여기서 먼저 정해야 Dock
        // 아이콘이 뜨지 않는다. 앱을 연 이벤트는 아직 없어 세션 시각과 자기 업데이트 표시만 본다.
        MenuBarPresence.noteLaunch(nil)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installURLHandler()
        BackgroundUpdateCheck.clearDeliveredNotice()
        // 앱을 연 이벤트는 이때 읽을 수 있다. 로그인 항목 표시가 있으면 여기서 창 없이 시작한다.
        MenuBarPresence.noteLaunch(NSAppleEventManager.shared().currentAppleEvent)
        model.start()
        trackDockBadge()
        MenuBarPresence.requestLoginItemSync(userChanged: false)
        MenuBarPresence.trackSettings { [model] in model.isWindowOpen }
    }

    /// 떠 있는 앱을 Dock·Finder 에서 다시 열었다. 창은 SwiftUI 가 연다. 창 없이 시작한 직후라도
    /// 사람이 연 창이므로 닫지 않게 한다 (`MenuBarPresence.cancelFirstWindowSuppression`).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MenuBarPresence.cancelFirstWindowSuppression()
        return true
    }

    /// Dock 아이콘에 메뉴 막대와 같은 수를 단다 (ADR-0090). 메뉴 막대를 끈 사람도 Dock 에서 본다.
    ///
    /// 창이 아니라 앱에 건다. 수가 바뀌면(목록, 설치, 본 앱, 로그인 상태) 다시 단다.
    private func trackDockBadge() {
        withObservationTracking {
            NSApp.dockTile.badgeLabel = MenuBarStatus.dockBadgeLabel(model.menuBarBadge)
        } onChange: {
            Task { @MainActor [weak self] in self?.trackDockBadge() }
        }
    }

    /// 마지막 창을 닫아도 끝내지 않는다. 메뉴 막대에 두든 아니든 30분 주기가 창 없이 돈다
    /// (`StoreModel.start`). 끝내는 것은 앱 메뉴나 패널의 "종료" 로 한다.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private func installURLHandler() {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURL(_:withReply:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let raw = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: raw)
        else { return }
        route(url, via: "apple-event")
    }

    /// 위 처리기를 거치지 않고 AppKit 이 URL 을 받았을 때 여기로 넘긴다.
    ///
    /// 앱이 꺼진 채 링크를 눌렀을 때 위 처리기에 아무것도 오지 않은 적이 스무여 번 중
    /// 두 번 있었다. 그 URL 이 이리로 오는지는 확인하지 못했다. 같은 링크가 두 길로 와도
    /// 마지막 것만 남기므로 해가 없다 (`AppLinkInbox`).
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { route(url, via: "delegate") }
    }

    private func route(_ url: URL, via path: String) {
        if WebSignIn.shared.handle(url: url) { return }
        if let appID = AppLink.appID(from: url) {
            Self.log.notice("공유 링크를 받았습니다 [앱: \(appID.uuidString, privacy: .public), 경로: \(path, privacy: .public)]")
            AppLinkInbox.shared.receive(appID)
            Task { await Self.showWindowIfNone() }
        } else {
            Self.log.notice("알 수 없는 주소를 버립니다 [호스트: \(url.host ?? "", privacy: .public)]")
        }
    }

    /// 링크를 받았는데 보여줄 창이 없으면 창을 연다.
    ///
    /// 두 경우에 창이 없다. 창을 닫아둔 채 링크를 누르면 앱은 떠 있어도 창이 없다. 앱이
    /// 꺼진 채 링크를 누르면 SwiftUI 가 첫 창을 만들지 않을 때가 있다. 앱을 띄운 URL 을
    /// 이 처리기가 가져가서 SwiftUI 가 받지 못하기 때문으로 보인다. 어느 쪽이든 사람은
    /// 링크를 눌렀는데 아무 일도 없는 것으로 본다.
    ///
    /// **자기 번들을 한 번 더 연다.** 떠 있는 앱을 다시 열면 Dock 아이콘을 누른 것과 같은
    /// 재실행 이벤트가 오고, SwiftUI 는 보이는 창이 없을 때 창을 하나 만든다. 창이 있으면
    /// 아무것도 하지 않으므로 창이 늘지 않는다. SwiftUI 창을 AppKit 에서 직접 여는 공개된
    /// 길이 없다. `newWindowForTab:` 는 받지 않았다.
    ///
    /// **조금 기다렸다가 본다.** 앱이 꺼진 채 링크를 누르면 이 처리기가 첫 창보다 먼저
    /// 불린다. 그때 바로 다시 열면 SwiftUI 가 만들 첫 창과 겹쳐 창이 둘이 될 수 있다.
    ///
    /// **스토어 창만 본다.** 설정 창이 떠 있어도 스토어 창이 없으면 링크를 보여줄 곳이 없다.
    /// 최소화한 스토어 창은 되살린다 (`StoreWindow.bringToFront`).
    private static func showWindowIfNone() async {
        try? await Task.sleep(for: .seconds(1))
        // 메뉴 막대 패널에서 여는 것과 같다. 창 없이 시작했어도 사람이 부른 창은 닫지 않는다.
        MenuBarPresence.cancelFirstWindowSuppression()
        NSApp.activate()
        if StoreWindow.bringToFront() { return }
        // 설정 창이 떠 있으면 재실행 이벤트로는 스토어 창이 생기지 않는다. 설정 창이 넘겨 둔 것으로 연다.
        if let open = StoreWindow.open {
            log.notice("스토어 창이 없어 새로 엽니다")
            open(id: storeWindowID)
            return
        }
        log.notice("보이는 창이 없어 새로 엽니다")
        do {
            _ = try await NSWorkspace.shared.openApplication(
                at: Bundle.main.bundleURL,
                configuration: NSWorkspace.OpenConfiguration()
            )
        } catch {
            log.error("창을 열지 못했습니다 [\(error.localizedDescription, privacy: .public)]")
        }
    }
}

/// 백그라운드 확인이 띄운 알림을 받는다 (이슈 #74, ADR-0088).
///
/// 누르면 앱이 켜지고, 켜질 때 하던 확인과 업데이트가 그대로 돈다
/// (`StoreModel.start`). 로그인이 풀렸으면 로그인 화면이 보인다. 여기서는
/// 창이 보이게만 한다. 앱이 떠 있는데 창을 닫아둔 채 알림을 누르면 아무것도 보이지 않는다.
///
/// 새 앱 하나를 알린 것이면 그 앱 화면을 연다. 공유 링크와 같은 길로 넘긴다
/// (`AppLinkInbox`). 목록이 아직 없으면 생길 때 연다.
extension AppDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        // 어느 알림이 사람을 돌아오게 했는지 센다 (ADR-0089). 종류는 띄운 쪽이 실어 둔다.
        if let kind = (userInfo["kind"] as? String).flatMap(ClientEventDTO.Notification.init(rawValue:)) {
            ClientEvents.shared.record(.notificationTapped(kind))
        }
        let appID = (userInfo["appID"] as? String).flatMap(UUID.init)
        if let appID {
            await MainActor.run { AppLinkInbox.shared.receive(appID) }
        }
        await Self.showWindowIfNone()
    }
}
