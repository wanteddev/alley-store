import AlleyShared
import Foundation
import Testing

@testable import AlleyStoreCore

/// 스토어 앱이 꺼져 있을 때 띄울 새 앱 알림과 로그인이 풀렸다는 알림 (ADR-0088).
@Suite("새 앱 알림")
struct NewAppsNoticeTests {
    private func app(
        _ name: String, summary: String? = nil, released: Bool = true, isStoreApp: Bool? = nil
    ) -> AppDTO {
        let id = UUID()
        return AppDTO(
            id: id, bundleID: "com.example.\(name.lowercased().replacingOccurrences(of: " ", with: ""))",
            name: name, summary: summary,
            ownerID: UUID(),
            latestReleasedVersion: released
                ? VersionDTO(
                    id: UUID(), appID: id, shortVersion: "1.0.0", buildNumber: 1,
                    state: .released, createdAt: Date()
                )
                : nil,
            isStoreApp: isStoreApp,
            createdAt: Date(), updatedAt: Date()
        )
    }

    private func installed(_ bundleID: String) -> InstalledApp {
        InstalledApp(
            bundleID: bundleID, shortVersion: "1.0", buildNumber: 1,
            location: URL(fileURLWithPath: "/Applications/x.app"), bundleVersion: "1"
        )
    }

    private func plan(
        _ apps: [AppDTO], installed: [String: InstalledApp] = [:], seen: Set<String>?
    ) -> (notice: NewAppsNotice?, remember: Set<String>) {
        NewAppsNotice.plan(apps: apps, installed: installed, isSelf: { $0.isStoreApp == true }, seen: seen)
    }

    @Test("처음에는 알리지 않고 출시된 앱을 기억만 한다")
    func firstRunOnlyRemembers() {
        let notes = app("Notes")
        let draft = app("Draft", released: false)
        let first = plan([notes, draft], seen: nil)
        #expect(first.notice == nil)
        #expect(first.remember == [notes.id.uuidString])
    }

    @Test("깔린 앱, 스토어 앱 자신, 출시본 없는 앱, 이미 본 앱은 알리지 않는다")
    func skipsKnownApps() {
        let known = app("Known")
        let local = app("Local")
        let store = app("Store", isStoreApp: true)
        let draft = app("Draft", released: false)
        let result = plan(
            [known, local, store, draft],
            installed: [local.bundleID: installed(local.bundleID)],
            seen: [known.id.uuidString]
        )
        #expect(result.notice == nil)
        // 깔린 앱과 스토어 앱은 아는 앱이라 기억한다. 출시본 없는 앱은 출시되면 알린다.
        #expect(result.remember == [known.id.uuidString, local.id.uuidString, store.id.uuidString])
    }

    @Test("하나면 이름과 소개, 누르면 열 앱을 담는다")
    func single() {
        let known = app("Known")
        let draw = app("DrawScreen", summary: "화면에 바로 그립니다.")
        let result = plan([known, draw], seen: [known.id.uuidString])
        #expect(result.notice == NewAppsNotice(
            title: "DrawScreen이 나왔습니다",
            body: "화면에 바로 그립니다. 눌러서 살펴보세요.",
            appID: draw.id,
            identifier: draw.id.uuidString
        ))
        #expect(result.remember == [known.id.uuidString, draw.id.uuidString])
    }

    @Test("소개가 없으면 안내만 적는다")
    func singleWithoutSummary() {
        let usami = app("Usami")
        let notice = plan([usami], seen: []).notice
        #expect(notice?.title == "Usami가 나왔습니다")
        #expect(notice?.body == "눌러서 살펴보세요.")
    }

    @Test("여럿이면 이름순으로 적고 누를 앱은 없다")
    func several() {
        let notice = plan([app("Zen Mode"), app("Picboard")], seen: []).notice
        #expect(notice?.title == "새 앱이 나왔습니다")
        #expect(notice?.body == "Picboard, Zen Mode. 눌러서 살펴보세요.")
        #expect(notice?.appID == nil)
    }

    @Test("넷 이상이면 셋까지 적고 나머지는 수로 줄인다")
    func many() {
        let apps = ["DrawScreen", "Usami", "Picboard", "Zen Mode", "Where Was I"].map { app($0) }
        let notice = plan(apps, seen: []).notice
        #expect(notice?.body == "DrawScreen, Picboard, Usami 외 2개. 눌러서 살펴보세요.")
    }

    @Test("알림 이름은 알린 앱들로 정해, 다른 앱이면 앞 알림을 덮지 않는다")
    func identifierPerApps() {
        let x = app("X"), y = app("Y"), z = app("Z")
        let one = NewAppsNotice.notice(for: [x])?.identifier
        #expect(one == x.id.uuidString)
        #expect(one != NewAppsNotice.notice(for: [y])?.identifier)
        // 여럿이면 순서와 상관없이 같은 묶음은 같은 이름, 다른 묶음은 다른 이름이다.
        let xy = NewAppsNotice.notice(for: [x, y])?.identifier
        #expect(xy == NewAppsNotice.notice(for: [y, x])?.identifier)
        #expect(xy != NewAppsNotice.notice(for: [x, z])?.identifier)
        #expect(xy?.count == 64)
    }

    @Test("한 번 알린 앱은 다시 알리지 않는다")
    func doesNotRepeat() {
        let first = plan([app("Notes")], seen: [])
        #expect(first.notice != nil)
        let apps = [app("Notes")]
        let again = plan(apps, seen: [apps[0].id.uuidString])
        #expect(again.notice == nil)
    }

    @Test("앱 이름 뒤 이/가는 영문 끝 글자로 어림한다")
    func subjectParticle() {
        #expect(Josa.subject(appName: "DrawScreen") == "DrawScreen이")
        #expect(Josa.subject(appName: "Usami") == "Usami가")
        #expect(Josa.subject(appName: "Picboard") == "Picboard가")
        #expect(Josa.subject(appName: "Zen Mode") == "Zen Mode가")
        #expect(Josa.subject(appName: "Where Was I") == "Where Was I가")
        #expect(Josa.subject(appName: "Draw") == "Draw가")
        #expect(Josa.subject(appName: "Journal") == "Journal이")
        #expect(Josa.subject(appName: "메모장") == "메모장이")
        #expect(Josa.subject(appName: "그림판") == "그림판이")
        #expect(Josa.subject(appName: "노트") == "노트가")
        #expect(Josa.subject(appName: "Tool 2") == "Tool 2가")
        #expect(Josa.subject(appName: "Tool 3") == "Tool 3이")
        #expect(Josa.subject(appName: "Tool!") == "Tool!이(가)")
    }

    @Test("본 앱 기억은 없음과 비어 있음을 가르고, 창에서 받은 출시 앱을 더한다")
    func seenAppsInDefaults() throws {
        let suite = "NewAppsNoticeTests.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }

        #expect(UpdatePreferences.seenApps(store) == nil)
        UpdatePreferences.rememberSeen([], store)
        #expect(UpdatePreferences.seenApps(store) == [])
        store.removeObject(forKey: UpdatePreferences.seenAppsKey)

        // 기억이 없을 때 창에서 받으면 그 목록으로 시작한다. 출시본 없는 앱은 넣지 않는다.
        let notes = app("Notes"), draft = app("Draft", released: false)
        UpdatePreferences.markSeen([notes, draft], store)
        #expect(UpdatePreferences.seenApps(store) == [notes.id.uuidString])

        // 있던 기억은 지우지 않고 더한다.
        let usami = app("Usami")
        UpdatePreferences.markSeen([usami], store)
        #expect(UpdatePreferences.seenApps(store) == [notes.id.uuidString, usami.id.uuidString])
    }

    @Test("로그인이 풀렸다는 알림은 같은 토큰에 한 번만")
    func signedOutOnce() {
        let token = "header.payload.signature"
        #expect(SignedOutNotice.shouldNotify(token: token, notified: nil))
        let remembered = SignedOutNotice.fingerprint(of: token)
        #expect(!SignedOutNotice.shouldNotify(token: token, notified: remembered))
        #expect(SignedOutNotice.shouldNotify(token: "header.other.signature", notified: remembered))
        // 토큰을 그대로 남기지 않는다.
        #expect(!remembered.contains("payload"))
        #expect(remembered.count == 64)
    }

    @Test("로그인이 풀렸다는 알림 제목에 스토어 이름을 넣는다")
    func signedOutTitle() {
        #expect(SignedOutNotice.title(storeName: "Example Store") == "Example Store 로그인이 풀렸습니다")
        #expect(SignedOutNotice.body == "다시 로그인하면 앱 업데이트를 알려 드릴게요.")
    }
}
