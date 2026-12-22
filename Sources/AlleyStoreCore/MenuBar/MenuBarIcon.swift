import AppKit
import Foundation
import OSLog

/// 메뉴 막대 아이콘의 그림 (ADR-0090).
///
/// 기본은 스토어 기본 아이콘(가림막이 달린 가게)을 단색 윤곽으로 다시 그린 것이다. 관리자가
/// 관리 > 스토어 앱에서 올리면 `/api/v1/meta` 의 `menuBarIconURL` 로 받아 그것을 쓴다. 어느
/// 쪽이든 템플릿 그림이라 메뉴 막대 밝기에 따라 시스템이 검정이나 흰색으로 칠한다.
enum MenuBarIcon {
    /// 메뉴 막대에 그리는 크기. 메뉴 막대 높이(24pt)에 맞는 아이콘 크기다.
    static let size = NSSize(width: 18, height: 18)

    // MARK: - 기본 그림

    /// 가림막 물결, 아치형 문, 네 칸 창문. 18pt 에서 알아볼 만큼만 남겼다.
    ///
    /// 리소스 파일로 넣지 않고 코드로 그린다. 스토어 앱 번들은 서버가 다시 쓰는데
    /// (ADR-0046), SwiftPM 리소스는 따로 딸린 번들이라 그 과정에서 빠지기 쉽다.
    static func defaultImage() -> NSImage {
        let image = NSImage(size: size, flipped: true) { _ in
            NSColor.black.setFill()
            NSColor.black.setStroke()

            // 가림막. 위는 곧고 아래는 반원 넷이 이어진 물결이다. 둘째·넷째 줄만 칠해
            // 줄무늬를 남긴다.
            let left: CGFloat = 1.5, right: CGFloat = 16.5, top: CGFloat = 2, hem: CGFloat = 6.5
            let scallop = (right - left) / 4
            let awning = NSBezierPath()
            awning.move(to: NSPoint(x: left, y: hem))
            awning.line(to: NSPoint(x: left, y: top))
            awning.line(to: NSPoint(x: right, y: top))
            awning.line(to: NSPoint(x: right, y: hem))
            for index in stride(from: 3, through: 0, by: -1) {
                let center = NSPoint(x: left + scallop * (CGFloat(index) + 0.5), y: hem)
                awning.appendArc(
                    withCenter: center, radius: scallop / 2, startAngle: 0, endAngle: 180, clockwise: false
                )
            }
            awning.close()
            awning.lineWidth = 1.2
            awning.lineJoinStyle = .round
            awning.stroke()
            NSGraphicsContext.saveGraphicsState()
            awning.addClip()
            for index in [1, 3] {
                NSRect(x: left + scallop * CGFloat(index), y: top, width: scallop, height: hem + scallop).fill()
            }
            NSGraphicsContext.restoreGraphicsState()

            // 가게 벽과 바닥. 위는 가림막이 덮는다.
            let wall = NSBezierPath()
            wall.move(to: NSPoint(x: 2.75, y: hem + scallop / 2))
            wall.line(to: NSPoint(x: 2.75, y: 16.25))
            wall.line(to: NSPoint(x: 15.25, y: 16.25))
            wall.line(to: NSPoint(x: 15.25, y: hem + scallop / 2))
            wall.lineWidth = 1.5
            wall.lineJoinStyle = .round
            wall.stroke()

            // 아치형 문.
            let door = NSBezierPath()
            door.move(to: NSPoint(x: 4.75, y: 16.25))
            door.line(to: NSPoint(x: 4.75, y: 12.5))
            door.appendArc(
                withCenter: NSPoint(x: 6.75, y: 12.5), radius: 2, startAngle: 180, endAngle: 0, clockwise: false
            )
            door.line(to: NSPoint(x: 8.75, y: 16.25))
            door.close()
            door.fill()

            // 네 칸 창문.
            let pane: CGFloat = 1.6, gap: CGFloat = 0.7, originX: CGFloat = 10.25, originY: CGFloat = 10
            for row in 0..<2 {
                for column in 0..<2 {
                    NSRect(
                        x: originX + CGFloat(column) * (pane + gap),
                        y: originY + CGFloat(row) * (pane + gap),
                        width: pane, height: pane
                    ).fill()
                }
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "스토어"
        return image
    }

    /// 관리자가 올린 PNG 를 메뉴 막대 그림으로. 그림이 아니면 nil 이다.
    ///
    /// 템플릿 그림은 알파만 본다. 그래서 검은색과 투명만 쓴 PNG 를 받는다.
    static func templateImage(from data: Data) -> NSImage? {
        guard let image = NSImage(data: data), image.isValid else { return nil }
        image.size = size
        image.isTemplate = true
        return image
    }

    // MARK: - 받아 둔 그림

    /// 메타가 말한 주소와 받아 둔 것을 견줘 할 일을 정한다.
    enum Sync: Equatable {
        /// 받아 둔 것이 그대로 맞다.
        case keep
        /// 서버가 주소를 비웠다. 받아 둔 것을 지우고 기본 그림으로 돌아간다.
        case useDefault
        /// 새로 받는다.
        case download(URL)
    }

    /// 주소에 갱신 표시(`?v=`)가 붙어 있어 그림이 바뀌면 주소도 바뀐다. 같은 주소면 다시 받지 않는다.
    /// 상대 주소면 서버 주소에 붙인다.
    static func sync(iconURL: String?, cachedURL: String?, hasCachedImage: Bool, server: URL) -> Sync {
        guard let iconURL, !iconURL.isEmpty else {
            return cachedURL == nil && !hasCachedImage ? .keep : .useDefault
        }
        if iconURL == cachedURL, hasCachedImage { return .keep }
        guard let url = URL(string: iconURL, relativeTo: server)?.absoluteURL else {
            return .useDefault
        }
        return .download(url)
    }

    /// 받아 둔 그림의 주소. 다음 실행에 같은 주소면 다시 받지 않는다.
    static let cachedURLKey = "menuBarIconURL"

    /// 받아 둔 그림 파일. 앱 지원 폴더에 둔다. 다음 실행에 네트워크보다 먼저 그린다.
    static func cacheFile() -> URL? {
        guard let support = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ) else { return nil }
        let folder = support.appendingPathComponent(Bundle.main.bundleIdentifier ?? "alley-store", isDirectory: true)
        return folder.appendingPathComponent("menu-bar-icon.png")
    }

    /// 받아 둔 그림. 없거나 깨졌으면 nil 이고 기본 그림을 쓴다.
    static func loadCached() -> NSImage? {
        guard let file = cacheFile(), let data = try? Data(contentsOf: file) else { return nil }
        return templateImage(from: data)
    }

    /// 받은 그림을 남긴다. 실패해도 이번 실행은 메모리의 그림을 쓴다.
    static func save(_ data: Data, from url: String, _ store: UserDefaults = .standard) throws {
        guard let file = cacheFile() else { return }
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: file, options: .atomic)
        store.set(url, forKey: cachedURLKey)
    }

    /// 받아 둔 것을 지운다. 서버에서 기본으로 돌아갔을 때.
    static func clear(_ store: UserDefaults = .standard) {
        if let file = cacheFile() { try? FileManager.default.removeItem(at: file) }
        store.removeObject(forKey: cachedURLKey)
    }
}
