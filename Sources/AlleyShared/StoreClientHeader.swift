import Foundation

/// 스토어 앱이 모든 요청에 싣는 기기 머리글 (ADR-0089).
///
/// `device=<UUID>; build=<CFBundleVersion>; os=<macOS 버전>; mode=foreground|background`
///
/// 요청을 따로 보내지 않고 원래 보내던 요청에 얹는다. 서버는 이것으로 "이 맥이 언제
/// 창을 열었고, 언제 백그라운드 확인만 돌았고, 로그인 상태였는지"를 안다. 기기 ID 는
/// 스토어 앱이 처음 쓸 때 만든 랜덤 UUID 라 맥의 일련번호나 사람과 아무 관계가 없다.
///
/// **서버는 이 값을 믿지 않는다.** 누구나 아무 값이나 실을 수 있으므로 지표로만 쓰고
/// 권한 판단에는 쓰지 않는다. 형식이 조금이라도 어긋나면 통째로 버린다.
public struct StoreClientHeader: Sendable, Equatable {
    public static let name = "X-Alley-Client"

    /// 요청 시점에 스토어 앱이 앞에(활성 앱으로) 있었나.
    ///
    /// `foreground` 는 사람이 스토어 앱을 보고 있던 때다. 창 없는 백그라운드 확인과,
    /// 창을 띄워둔 채 다른 앱을 쓰는 동안 도는 주기 확인은 `background` 다.
    public enum Mode: String, Sendable, CaseIterable {
        case foreground
        case background
    }

    public var deviceID: UUID
    /// 스토어 앱의 `CFBundleVersion`.
    public var build: String
    /// `15.2` 또는 `15.2.1` 꼴.
    public var osVersion: String
    public var mode: Mode

    public init(deviceID: UUID, build: String, osVersion: String, mode: Mode) {
        self.deviceID = deviceID
        self.build = build
        self.osVersion = osVersion
        self.mode = mode
    }

    /// 머리글 전체 길이의 상한. 정상 값은 100자 남짓이다.
    public static let maximumLength = 200
    /// `build`, `os` 값 하나의 상한.
    public static let maximumFieldLength = 32

    /// 머리글에 실을 값. 칸 안의 값은 다듬어 넣고, 다듬어도 안 되면 `unknown` 으로 둔다.
    public var value: String {
        "device=\(deviceID.uuidString.lowercased()); build=\(Self.sanitized(build)); "
            + "os=\(Self.sanitized(osVersion)); mode=\(mode.rawValue)"
    }

    /// 받은 머리글을 읽는다. 어긋나면 nil 이다.
    ///
    /// 네 칸이 모두 있어야 하고, 같은 칸이 두 번 오거나 모르는 칸이 오면 버린다.
    /// 느슨하게 받으면 무엇이 정상 값인지 흐려지고, 표에 이상한 문자열이 쌓인다.
    public init?(parsing raw: String) {
        guard !raw.isEmpty, raw.utf8.count <= Self.maximumLength else { return nil }

        var fields: [String: String] = [:]
        for part in raw.split(separator: ";", omittingEmptySubsequences: false) {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { return nil }
            let key = pair[0].trimmingCharacters(in: .whitespaces)
            let value = pair[1].trimmingCharacters(in: .whitespaces)
            guard ["device", "build", "os", "mode"].contains(key), fields[key] == nil else { return nil }
            fields[key] = value
        }

        guard let device = fields["device"].flatMap(UUID.init(uuidString:)),
              let build = fields["build"], Self.isToken(build),
              let os = fields["os"], Self.isToken(os),
              let mode = fields["mode"].flatMap(Mode.init(rawValue:))
        else {
            return nil
        }
        self.init(deviceID: device, build: build, osVersion: os, mode: mode)
    }

    /// 칸 값으로 받을 수 있는가. 영숫자와 `.`, `-`, `_` 만, 1~32자.
    static func isToken(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= maximumFieldLength else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "._-".unicodeScalars.contains(scalar))
        }
    }

    static func sanitized(_ value: String) -> String {
        isToken(value) ? value : "unknown"
    }
}
