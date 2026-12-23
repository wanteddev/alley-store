import AlleyShared
import Fluent
import Foundation
import SQLKit
import Vapor

/// 어떤 앱이든 처음 출시되면 스토어의 새 앱 출시 채널에 알린다 (ADR-0091).
///
/// 앱 채널(`ReleaseNews`, ADR-0075)과 따로 간다. 그쪽은 앱 관리자가 채널을 걸고 출시하는
/// 사람이 그때마다 고른다. 이쪽은 관리자가 스토어에 채널 하나를 걸어 두면 **묻지 않고**
/// 첫 출시만 올린다. 앱마다 채널을 걸어야 알려지던 시절에는 거의 아무 앱도 알려지지 않았다.
///
/// **알림 실패가 출시를 막지 않는다.** 출시가 저장된 뒤에 부르고, 실패하면 이유를 설정에
/// 적고 넘어간다.
enum NewAppNews {
    /// 이 앱의 첫 출시를 알린다. 이미 알렸거나 보낼 곳이 없으면 조용히 지나간다.
    ///
    /// 첫 출시인지는 부르는 쪽이 출시 **전에** 정해서 이것을 부를지 고른다
    /// (`VersionRelease.release`). 스토어 앱은 부르는 쪽이 거른다.
    static func announce(_ version: Version, of app: App, on request: Request) async {
        guard let appID = try? app.requireID() else { return }

        // **보낼 곳이 없어도 먼저 차지한다.** 첫 출시는 앱마다 한 번뿐이다. 채널을 나중에
        // 걸었다고 오래전에 나온 앱이 철회했다 다시 나올 때 "새 앱" 으로 올라가면 안 된다.
        guard await claim(appID: appID, on: request.db) else {
            request.logger.info("이미 새 앱 소식을 보낸 앱이라 건너뜁니다 [\(app.bundleID)]")
            return
        }
        guard let bot = request.application.slackBot else { return }
        let settings: StoreSettings
        do {
            settings = try await request.storeSettings()
        } catch {
            // 채널이 없는 것과 다르다. 차지한 채 두면 채널이 있어도 이 앱은 영영 알려지지 않는다.
            request.logger.error("새 앱 소식을 보낼 채널을 읽지 못했습니다 [\(app.bundleID)]: \(error)")
            await unclaim(appID: appID, on: request.db)
            return
        }
        guard let channelID = settings.newAppChannelID else { return }

        let base = request.application.alleyConfig.publicBaseURL
        let owner = try? await User.find(app.$owner.id, on: request.db)
        func message(icon: Bool) -> ReleaseNews.Message {
            compose(
                appName: app.name,
                summary: app.summary,
                shortVersion: version.shortVersion,
                ownerName: owner?.isActive == true ? owner?.name : nil,
                category: AppCategory(stored: app.category)?.title,
                iconURL: icon ? App.absolute(app.iconURL, base: base) : nil,
                link: App.absolute(AppLink.webPath(appID: appID), base: base) ?? AppLink.webPath(appID: appID)
            )
        }

        var failure: String?
        do {
            let withIcon = message(icon: true)
            try await bot.post(text: withIcon.text, blocks: withIcon.blocks, to: channelID)
        } catch {
            failure = String(describing: error)
            // **아이콘을 빼고 한 번 더 보낸다.** Slack 은 그림 주소를 직접 받아간다. 사내망
            // 안의 스토어라 Slack 이 닿지 못하면 글 전체를 거절한다. 아이콘 없는 글이
            // 안 가는 글보다 낫다.
            if app.iconURL != nil {
                let plain = message(icon: false)
                do {
                    try await bot.post(text: plain.text, blocks: plain.blocks, to: channelID)
                    failure = nil
                } catch {
                    failure = String(describing: error)
                }
            }
        }
        await record(failure: failure, channelID: channelID, on: request.db)

        // **한 번도 못 보냈으면 알린 것으로 치지 않는다.** 고친 뒤 철회했다 다시 출시하면
        // 그때 다시 보낸다 (`ReleaseNews` 와 같은 규칙).
        if let failure {
            request.logger.warning("새 앱 소식을 보내지 못했습니다 [\(app.bundleID), 이유: \(failure)]")
            await unclaim(appID: appID, on: request.db)
        } else {
            request.logger.notice("새 앱 소식 [\(app.bundleID) \(version.shortVersion)]")
        }
    }

    /// 이 앱에 "새 앱 소식을 보냈다" 를 적는다. 이미 적혀 있으면 false.
    private static func claim(appID: UUID, on database: any Database) async -> Bool {
        guard let sql = database as? any SQLDatabase else { return false }
        let rows = try? await sql.raw(
            """
            UPDATE apps SET new_app_announced_at = \(bind: Date())
            WHERE id = \(bind: appID) AND new_app_announced_at IS NULL
            RETURNING id
            """
        ).all()
        return !(rows ?? []).isEmpty
    }

    private static func unclaim(appID: UUID, on database: any Database) async {
        guard let sql = database as? any SQLDatabase else { return }
        try? await sql.raw(
            "UPDATE apps SET new_app_announced_at = NULL WHERE id = \(bind: appID)"
        ).run()
    }

    /// 채널 결과를 설정에 적는다.
    ///
    /// 모델로 저장하지 않는다. 그러면 설정의 `updated_at` 이 움직여 관리자가 설정을 바꾼
    /// 것처럼 보인다. 그 사이 관리자가 채널을 바꿨으면 새 채널에 옛 결과를 적지 않는다.
    private static func record(failure: String?, channelID: String, on database: any Database) async {
        guard let sql = database as? any SQLDatabase else { return }
        if let failure {
            try? await sql.raw(
                """
                UPDATE store_settings SET new_app_channel_last_error = \(bind: failure)
                WHERE id = \(bind: StoreSettings.singletonID) AND new_app_channel_id = \(bind: channelID)
                """
            ).run()
        } else {
            try? await sql.raw(
                """
                UPDATE store_settings
                SET new_app_channel_last_sent_at = \(bind: Date()), new_app_channel_last_error = NULL
                WHERE id = \(bind: StoreSettings.singletonID) AND new_app_channel_id = \(bind: channelID)
                """
            ).run()
        }
    }

    // MARK: - 글

    /// 올릴 글을 만든다. 네트워크도 데이터베이스도 쓰지 않는다.
    ///
    /// 릴리즈 노트는 싣지 않는다. 처음 보는 사람에게는 무엇이 바뀌었는지보다 무엇인지가
    /// 먼저다.
    static func compose(
        appName: String,
        summary: String?,
        shortVersion: String,
        ownerName: String?,
        category: String?,
        iconURL: String?,
        link: String
    ) -> ReleaseNews.Message {
        let escaped = ReleaseNews.escaped
        let headline = "스토어에 새 앱이 나왔습니다"
        var card = "*\(escaped(appName)) \(escaped(shortVersion))*"
        if let summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            let cut = ReleaseNews.prefix(of: summary, slackLength: ReleaseNews.summaryCharacterLimit)
            card += "\n\(escaped(cut.isCut ? cut.text + "…" : cut.text))"
        }
        let credits = [ownerName.map { "만든 사람 \(escaped($0))" }, category.map(escaped)].compactMap { $0 }
        if !credits.isEmpty {
            card += "\n\(credits.joined(separator: " · "))"
        }

        var blocks: [SlackBlock] = [.section("*\(headline)*")]
        if let iconURL {
            blocks.append(.sectionWithImage(card, imageURL: iconURL, altText: appName))
        } else {
            blocks.append(.section(card))
        }
        blocks.append(.linkButton("스토어에서 열기", url: link))
        return ReleaseNews.Message(text: "\(headline): \(appName) \(shortVersion)", blocks: blocks)
    }
}
