import AlleyShared
import AppKit
import Foundation
import os

/// 서버에 보내는 모든 요청에 싣는 기기 머리글 (ADR-0089).
///
/// 기기 ID 는 처음 쓸 때 랜덤 UUID 를 만들어 `UserDefaults` 에 둔다. 맥의 일련번호나
/// 하드웨어 값을 쓰지 않는다. 지우면 새 기기로 잡힐 뿐이다.
enum ClientIdentity {
    static let deviceKey = "alley.deviceID"

    /// 이 프로세스가 싣는 머리글. 빌드·macOS·모드는 프로세스가 사는 동안 바뀌지 않는다.
    static let current = header()

    // MARK: - 앞에 있나

    /// 스토어 앱이 지금 활성 앱이고 스토어 창이 떠 있는가. 요청을 만드는 자리는 메인 액터가
    /// 아닐 수 있어서 `NSApp.isActive` 를 직접 읽지 않고, 메인 액터가 알림으로 받아 적어 둔
    /// 값을 읽는다.
    ///
    /// **창이 있어야 앞에 있는 것으로 친다.** 메뉴 막대에 상주하면 앱은 창 없이 하루 종일
    /// 떠 있고, 패널을 열면 활성 앱이 되기도 한다. 그것까지 `foreground` 로 세면 메뉴 막대를
    /// 켜 둔 맥이 모두 날마다 "창을 연 기기" 로 잡혀 하루 활성 사용자가 부풀려진다 (ADR-0089).
    private struct Activity {
        var isActive = false
        var hasWindow = false
    }

    private static let activity = OSAllocatedUnfairLock(initialState: Activity())
    @MainActor private static var isTracking = false

    static var isInFront: Bool {
        activity.withLock { isInFront(isActive: $0.isActive, hasWindow: $0.hasWindow) }
    }

    static func isInFront(isActive: Bool, hasWindow: Bool) -> Bool {
        isActive && hasWindow
    }

    /// 스토어 창이 떠 있는지 적는다 (`StoreModel.windowDidOpen`).
    static func setWindowOpen(_ isOpen: Bool) {
        activity.withLock { $0.hasWindow = isOpen }
    }

    /// 활성 상태를 따라가기 시작한다. 스토어 앱이 뜰 때 한 번 부른다. 백그라운드 확인
    /// 프로세스는 부르지 않으므로 늘 뒤에 있는 것으로 친다.
    @MainActor
    static func trackAppActivity() {
        guard !isTracking else { return }
        isTracking = true
        let isActive = NSApp?.isActive ?? false
        activity.withLock { $0.isActive = isActive }
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in
            activity.withLock { $0.isActive = true }
        }
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: nil) { _ in
            activity.withLock { $0.isActive = false }
        }
    }

    // MARK: - 머리글

    static func header(
        defaults: UserDefaults = .standard,
        bundle: Bundle = .main,
        processInfo: ProcessInfo = .processInfo,
        isBackground: Bool = BackgroundUpdateCheck.isRequested
    ) -> StoreClientHeader {
        let os = processInfo.operatingSystemVersion
        let osVersion = os.patchVersion > 0
            ? "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
            : "\(os.majorVersion).\(os.minorVersion)"
        return StoreClientHeader(
            deviceID: deviceID(defaults),
            build: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
            osVersion: osVersion,
            mode: isBackground ? .background : .foreground
        )
    }

    /// 저장해 둔 기기 ID. 없거나 깨졌으면 새로 만들어 둔다.
    static func deviceID(_ defaults: UserDefaults = .standard) -> UUID {
        if let stored = defaults.string(forKey: deviceKey).flatMap(UUID.init(uuidString:)) {
            return stored
        }
        let created = UUID()
        defaults.set(created.uuidString, forKey: deviceKey)
        return created
    }
}
