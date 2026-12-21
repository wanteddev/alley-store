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

    /// 스토어 앱이 지금 활성 앱인가. 요청을 만드는 자리는 메인 액터가 아닐 수 있어서
    /// `NSApp.isActive` 를 직접 읽지 않고, 메인 액터가 알림으로 받아 적어 둔 값을 읽는다.
    private static let active = OSAllocatedUnfairLock(initialState: false)
    @MainActor private static var isTracking = false

    static var isAppActive: Bool { active.withLock { $0 } }

    /// 활성 상태를 따라가기 시작한다. 스토어 앱이 뜰 때 한 번 부른다. 백그라운드 확인
    /// 프로세스는 부르지 않으므로 늘 뒤에 있는 것으로 친다.
    @MainActor
    static func trackAppActivity() {
        guard !isTracking else { return }
        isTracking = true
        let isActive = NSApp?.isActive ?? false
        active.withLock { $0 = isActive }
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in
            active.withLock { $0 = true }
        }
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: nil) { _ in
            active.withLock { $0 = false }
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
