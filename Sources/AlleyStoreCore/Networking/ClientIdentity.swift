import AlleyShared
import Foundation

/// 서버에 보내는 모든 요청에 싣는 기기 머리글 (ADR-0089).
///
/// 기기 ID 는 처음 쓸 때 랜덤 UUID 를 만들어 `UserDefaults` 에 둔다. 맥의 일련번호나
/// 하드웨어 값을 쓰지 않는다. 지우면 새 기기로 잡힐 뿐이다.
enum ClientIdentity {
    static let deviceKey = "alley.deviceID"

    /// 이 프로세스가 싣는 머리글. 빌드·macOS·모드는 프로세스가 사는 동안 바뀌지 않는다.
    static let current = header()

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
