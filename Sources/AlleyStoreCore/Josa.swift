import Foundation

/// 앞말의 받침을 보고 조사를 고른다.
///
/// 알림에 "메모장 을(를) 1.2 로" 처럼 둘 다 적으면 기계가 쓴 문장으로 읽힌다. 앱 이름과
/// 버전은 그때그때 달라서 조사를 미리 정할 수 없으니, 마지막 글자를 보고 고른다.
///
/// 판단할 수 없는 글자(영문 등)는 둘 다 적는다. 틀린 조사를 붙이는 것보다 낫다.
enum Josa {
    /// 마지막 글자의 받침. 없으면 `.none`, 알 수 없으면 nil.
    enum Final: Equatable {
        case none
        /// ㄹ 받침. "으로" 대신 "로" 를 쓴다.
        case rieul
        case other
    }

    static func final(of word: String) -> Final? {
        guard let last = word.trimmingCharacters(in: .whitespaces).unicodeScalars.last else {
            return nil
        }
        // 한글 음절은 받침 번호가 (코드 - 0xAC00) % 28 이다. 0 이면 받침이 없고 8 이 ㄹ 이다.
        if (0xAC00...0xD7A3).contains(last.value) {
            switch (last.value - 0xAC00) % 28 {
            case 0: return Final.none
            case 8: return .rieul
            default: return .other
            }
        }
        // 숫자는 읽는 소리로 본다. 버전 끝자리가 대개 숫자다.
        switch last {
        case "2", "4", "5", "9": return Final.none          // 이, 사, 오, 구
        case "1", "7", "8": return .rieul                    // 일, 칠, 팔
        case "0", "3", "6": return .other                    // 영, 삼, 육
        default: return nil
        }
    }

    /// 을/를
    static func object(_ word: String) -> String {
        switch final(of: word) {
        case .none?: return word + "를"
        case .rieul?, .other?: return word + "을"
        case nil: return word + "을(를)"
        }
    }

    /// 으로/로
    static func direction(_ word: String) -> String {
        switch final(of: word) {
        case .none?, .rieul?: return word + "로"
        case .other?: return word + "으로"
        case nil: return word + "(으)로"
        }
    }

    /// 앱 이름 뒤의 이/가.
    ///
    /// 앱 이름은 대개 영문이라 `final(of:)` 로는 "이(가)" 가 된다. 알림 제목 첫머리라 눈에
    /// 띈다. 영문은 끝 글자로 어림한다. m, n, l 로 끝나면 받침으로 읽히고("DrawScreen이"),
    /// 나머지는 모음으로 끝나는 것으로 본다("Usami가", "Picboard가"). 틀릴 때가 있어도
    /// 대부분 맞고, "이(가)" 보다 덜 거슬린다. 한글과 숫자는 `final(of:)` 를 따른다.
    static func subject(appName word: String) -> String {
        if let last = word.trimmingCharacters(in: .whitespaces).unicodeScalars.last,
           last.isASCII, last.properties.isAlphabetic {
            return word + ("mnlMNL".unicodeScalars.contains(last) ? "이" : "가")
        }
        switch final(of: word) {
        case .none?: return word + "가"
        case .rieul?, .other?: return word + "이"
        case nil: return word + "이(가)"
        }
    }
}
