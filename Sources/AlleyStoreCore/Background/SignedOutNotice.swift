import CryptoKit
import Foundation

/// 스토어 앱이 꺼져 있는 동안 로그인이 풀렸다고 알린다 (ADR-0088).
///
/// 세션이 만료되면 백그라운드 확인은 아무것도 알리지 못한다. 사람은 알림이 끊긴 것도
/// 모른 채 지낸다. 한 번 알려서 스토어 앱을 열게 한다.
///
/// **같은 토큰에는 한 번만 알린다.** 4시간마다 같은 알림이 오면 읽지 않고 끈다. 토큰
/// 자체는 기억하지 않고 지문(SHA256)만 남긴다. `UserDefaults` 는 평문이다. 다시 로그인하면
/// 토큰이 바뀌니, 그 토큰이 만료될 때 다시 알린다.
enum SignedOutNotice {
    /// 이 토큰으로 알려야 하는가. 알렸으면 `fingerprint(of:)` 를 기억해 둔다.
    static func shouldNotify(token: String, notified: String?) -> Bool {
        fingerprint(of: token) != notified
    }

    static func fingerprint(of token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func title(storeName: String) -> String {
        "\(storeName) 로그인이 풀렸습니다"
    }

    static let body = "다시 로그인하면 앱 업데이트를 알려 드릴게요."
}
