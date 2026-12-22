import AlleyShared
import Foundation

/// 메뉴 막대 아이콘과 패널이 보여줄 말과 숫자 (ADR-0090).
///
/// 화면과 나눠 둔 것은 시험 때문이다. 여기에는 AppKit 도 SwiftUI 도 없다.
enum MenuBarStatus {
    /// 아이콘 옆에 붙는 표시.
    enum Badge: Equatable {
        /// 아무것도 붙이지 않는다.
        case none
        /// 업데이트와 새 앱을 더한 수.
        case count(Int)
        /// 로그인이 풀렸다. 수를 셀 수 없으니 점 하나로 알린다.
        case signedOut
    }

    /// 로그인이 풀렸으면 수 대신 점이다. 풀린 동안은 목록을 읽지 못해 수가 낡았다.
    static func badge(isSignedOut: Bool, updates: Int, newApps: Int) -> Badge {
        if isSignedOut { return .signedOut }
        let total = updates + newApps
        return total > 0 ? .count(total) : .none
    }

    /// 배지에 적는 수. 자리가 좁아 세 자리부터는 줄인다.
    static func countText(_ count: Int) -> String {
        count > 99 ? "99+" : "\(count)"
    }

    /// Dock 아이콘의 배지 (`NSApp.dockTile.badgeLabel`). 메뉴 막대와 같은 수이고, 없으면 nil 로 지운다.
    ///
    /// **로그인이 풀렸으면 지운다.** Dock 의 빨간 배지는 수를 세는 자리라 점이나 느낌표를 달면 무엇을
    /// 세는지 모를 알림처럼 보인다. 풀린 것은 메뉴 막대의 점과 창의 로그인 화면이 알린다.
    static func dockBadgeLabel(_ badge: Badge) -> String? {
        guard case .count(let count) = badge else { return nil }
        return countText(count)
    }

    /// 패널 머리 오른쪽의 요약. "업데이트 2 · 새 앱 1". 없는 쪽은 적지 않고, 둘 다 없으면 빈 줄이다.
    static func summary(updates: Int, newApps: Int) -> String {
        var parts: [String] = []
        if updates > 0 { parts.append("업데이트 \(updates)") }
        if newApps > 0 { parts.append("새 앱 \(newApps)") }
        return parts.joined(separator: " · ")
    }

    /// 업데이트 줄의 버전. "1.2.0 → 1.3.0", 실행 중이면 " · 실행 중" 을 붙인다.
    ///
    /// 깔린 버전을 모르면 새 버전만 적는다. "? → 1.3.0" 은 읽는 사람에게 아무 말도 하지 않는다.
    static func versionLine(installed: String?, released: String, isRunning: Bool) -> String {
        let versions = installed.map { "\($0) → \(released)" } ?? released
        return isRunning ? "\(versions) · 실행 중" : versions
    }

    /// 패널 맨 아래의 "N분 전에 확인함". 한 번도 읽지 못했으면 nil 이고 그 줄을 비운다.
    static func checkedText(_ last: Date?, now: Date) -> String? {
        guard let last else { return nil }
        let minutes = max(0, Int(now.timeIntervalSince(last) / 60))
        switch minutes {
        case 0: return "방금 확인함"
        case ..<60: return "\(minutes)분 전에 확인함"
        case ..<(24 * 60): return "\(minutes / 60)시간 전에 확인함"
        default: return "\(minutes / (24 * 60))일 전에 확인함"
        }
    }
}
