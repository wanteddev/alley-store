import AlleyShared
import AVKit
import SwiftUI

/// 앱 목록과 상세.
///
/// 목록만으로 대부분의 일이 끝나야 한다. 여기 오는 사람은 대개 하나를 받으러 온다.
/// 그래서 설치 버튼을 상세로 들어가지 않고 목록에서 바로 누를 수 있게 뒀다.
struct CatalogView: View {
    @Environment(StoreModel.self) private var model
    let meta: StoreMeta
    let user: UserDTO

    @State private var selection: AppDTO.ID?
    @State private var search = ""
    /// 고른 정렬. 다음에 켰을 때도 그대로 둔다. 매번 다시 고르게 하면 고르지 않는다.
    @AppStorage("catalogSort") private var sort: CatalogSort = .name
    /// 계정 메뉴의 "앱 자동 업데이트". 이 맥에만 둔다 (ADR-0073).
    @AppStorage(UpdatePreferences.appsKey) private var autoUpdatesApps = UpdatePreferences.defaultValue
    /// 계정 메뉴의 "새 앱 출시 및 앱 업데이트 알림". 스토어 앱이 꺼져 있어도 업데이트, 새 앱,
    /// 로그인이 풀린 것을 알린다 (이슈 #74, ADR-0088).
    @AppStorage(UpdatePreferences.backgroundKey) private var checksInBackground = UpdatePreferences.defaultValue
    /// 계정 메뉴의 "메뉴 막대에 두기" (ADR-0090).
    @AppStorage(UpdatePreferences.menuBarKey) private var staysInMenuBar = UpdatePreferences.defaultValue
    /// 거를 분류. nil 이면 전부 보인다.
    @State private var categoryFilter: AppCategory?
    /// 이 창이 앞에 있는가. 최소화됐거나 스토어 앱이 뒤에 있으면 `.inactive` 다.
    @Environment(\.controlActiveState) private var controlActiveState

    init(meta: StoreMeta, user: UserDTO, selection: AppDTO.ID? = nil) {
        self.meta = meta
        self.user = user
        // 처음 고른 앱을 밖에서 줄 수 있게 한다. 화면을 서버 없이 그려볼 때 쓴다.
        _selection = State(initialValue: selection)
    }

    /// 사람이 이 창을 보고 있을 때만 지금 목록을 본 것으로 기억한다.
    private func markSeenIfWatched() {
        guard controlActiveState != .inactive else { return }
        model.markCatalogSeen()
    }

    /// 웹 콘솔 목록과 같은 함수를 부른다. 조건이 같으면 순서도 같아야 한다 (이슈 #56).
    private var selectedApp: AppDTO? {
        model.apps.first(where: { $0.id == selection })
    }

    private var visible: [AppDTO] {
        CatalogFilter.apply(model.catalog, category: categoryFilter, sort: sort, query: search)
    }

    /// 목록에 실제로 있는 분류만 고르게 한다. 고르면 빈 목록이 되는 칸은 내지 않는다.
    private var availableCategories: [AppCategory] {
        CatalogFilter.categories(in: model.catalog)
    }

    var body: some View {
        NavigationSplitView {
            List(visible, selection: $selection) { app in
                AppRow(app: app)
                    .tag(app.id)
            }
            .searchable(text: $search, prompt: "이름, 개발자, 태그, 설명")
            .navigationSplitViewColumnWidth(min: 280, ideal: 320)
            .overlay {
                if model.catalog.isEmpty, !model.isLoading {
                    ContentUnavailableView(
                        "받을 수 있는 앱이 없습니다",
                        systemImage: "shippingbox",
                        description: Text("출시된 앱이 생기면 여기에 나타납니다.")
                    )
                }
            }
        } detail: {
            if let selected = selectedApp {
                AppDetailView(app: selected, meta: meta)
            } else {
                ContentUnavailableView(
                    "앱을 고르세요",
                    systemImage: "sidebar.left",
                    description: Text("왼쪽에서 앱을 고르면 자세한 내용이 보입니다.")
                )
            }
        }
        .navigationTitle(meta.storeName)
        .navigationSubtitle(
            model.updateCount > 0 ? "업데이트 \(model.updateCount)개" : ""
        )
        .toolbar {
            if !availableCategories.isEmpty {
                ToolbarItem {
                    Picker(selection: $categoryFilter) {
                        Text("모든 분류").tag(AppCategory?.none)
                        Divider()
                        ForEach(availableCategories) { category in
                            Text(category.title).tag(AppCategory?.some(category))
                        }
                    } label: {
                        Label("분류", systemImage: "line.3.horizontal.decrease.circle")
                    }
                    .pickerStyle(.menu)
                    .help("분류로 거르기")
                }
            }
            ToolbarItem {
                Picker(selection: $sort) {
                    ForEach(CatalogSort.allCases) { option in
                        Text(option.title).tag(option)
                    }
                } label: {
                    Label("정렬", systemImage: "arrow.up.arrow.down")
                }
                .pickerStyle(.menu)
                .help("목록 정렬")
            }
            // 지금 보고 있는 앱의 링크를 건넨다 (ADR-0072). 상세 머리에 두면 설치 버튼과
            // 나란히 서는데, 한쪽에만 아이콘이 있어 어울리지 않았다. 고른 앱에 줄 주소가
            // 없으면(예전 서버) 누를 수 없게 둔다.
            ToolbarItem {
                ShareButton(
                    appName: selectedApp?.name ?? "",
                    url: selectedApp?.shareURL.flatMap(URL.init(string:))
                )
            }
            ToolbarItem {
                Menu {
                    Text(user.email)
                    Divider()
                    // 툴바의 새로 고침 자리를 공유에 내주고 여기로 옮겼다. 앱 메뉴의 같은
                    // 항목과 같은 일을 하고, 바로 부를 때는 ⌘R 이 있다.
                    //
                    // 아래 "앱 자동 업데이트" 와 이름이 비슷해서, 한 번 누르는 이쪽은 무엇을
                    // 확인하는지 앞에 적고 둘 다 설명을 붙인다.
                    //
                    // **설명은 항목 아래 회색 줄로 따로 둔다.** 레이블에 두 번째 `Text` 를 넣으면
                    // 메뉴 부제목이 될 줄 알았는데, 그려지지 않고 줄 높이만 늘었다. 체크 항목은
                    // 체크 표시까지 사라졌다. 이메일 줄처럼 `Text` 만 두면 누를 수 없는 회색
                    // 줄로 그려진다.
                    Button("스토어 업데이트 확인") {
                        Task { await model.checkForUpdatesNow() }
                    }
                    .disabled(model.isLoading)
                    Text("앱 목록과 스토어 앱 새 버전을 지금 확인합니다")
                    Divider()
                    // 켜두는 설정이라 체크로 보인다 (ADR-0073).
                    Toggle("앱 자동 업데이트", isOn: $autoUpdatesApps)
                    Text("실행 중이 아닌 앱을 자동으로 최신으로 받습니다")
                    Toggle("새 앱 출시 및 앱 업데이트 알림", isOn: $checksInBackground)
                    Text("스토어 앱을 닫아도 4시간마다 확인해 알려줍니다")
                    Toggle("메뉴 막대에 두기", isOn: $staysInMenuBar)
                    Text("로그인하면 메뉴 막대에서 시작해 새 앱과 업데이트를 보여 줍니다")
                    Divider()
                    Button("로그아웃", action: model.signOut)
                } label: {
                    Label(user.name, systemImage: "person.crop.circle")
                }
            }
        }
        // 목록을 읽는 주기와 자동 업데이트, 백그라운드 확인 등록은 앱이 맡는다
        // (`StoreModel.start`). 창을 닫아도 멈추지 않아야 한다.
        //
        // 이 화면에 보인 앱은 본 것으로 기억한다. 창에서 본 앱을 새 앱으로 알리지 않는다
        // (ADR-0088). 창 없이 읽은 목록은 기억하지 않는다. 사람이 본 것이 아니다. 창이
        // 최소화됐거나 다른 앱 뒤에 있을 때 읽은 목록도 같다. 앞으로 나올 때 기억한다.
        .onAppear(perform: markSeenIfWatched)
        .onChange(of: controlActiveState) { _, _ in markSeenIfWatched() }
        .onChange(of: checksInBackground) {
            Task { await BackgroundUpdateCheck.sync() }
        }
        // 창에서 바꾸므로 창은 떠 있다. Dock 은 창을 닫을 때 정해진다.
        .onChange(of: staysInMenuBar) {
            Task { await MenuBarPresence.syncLoginItem(userChanged: true) }
        }
        // 방금 한 일을 아래쪽 가운데에 잠깐 띄운다 (`StoreModel.announce`). 툴바 상태 칸에
        // 회색 글자로 두면 눈에 안 띄고, 사라지지 않아 언제 일인지 알 수 없었다. 위쪽에
        // 띄우면 상세의 앱 이름을 가린다.
        .overlay(alignment: .bottom) {
            if let status = model.statusMessage {
                StatusToast(message: status)
                    .padding(.bottom, 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35), value: model.statusMessage)
        // 연결 배너를 위에 둔다. 끊긴 동안에는 업데이트도 받을 수 없어서 그것이 먼저다.
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                ConnectionBanner()
                if let update = model.selfUpdate {
                    SelfUpdateBanner(app: update)
                }
            }
            .animation(.spring(duration: 0.35), value: model.connectionNotice)
        }
        .onChange(of: model.apps) { _, _ in
            markSeenIfWatched()
            openLinkedApp()
            // 목록이 있는데 오른쪽이 비어 있으면 화면이 절반만 채워진 것처럼 보인다.
            // 사용자가 고르기 전에도 볼 것이 있게 첫 앱을 미리 편다.
            //
            // 목록에 없는 것(스토어 앱 자신)을 고르면 안 된다. 왼쪽에 표시되지 않는
            // 줄이 오른쪽에 펼쳐진다.
            if selection == nil {
                selection = model.catalog.first?.id
            }
        }
        // 공유 링크로 들어온 앱을 연다 (ADR-0072). 로그인 전에 들어온 링크는 이 화면이
        // 처음 뜰 때 연다. 목록을 다 읽기 전이면 위의 `apps` 변화에서 다시 본다.
        .onChange(of: AppLinkInbox.shared.pending) { _, _ in openLinkedApp() }
        .onChange(of: model.isLoading) { _, _ in openLinkedApp() }
        .onAppear(perform: openLinkedApp)
        // 실행 중인 앱의 업데이트를 묻는다 (ADR-0074). 스토어 앱이 뒤에 있을 때 찾은 것은
        // 앞으로 나올 때 묻는다.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.presentRunningUpdatesIfActive()
        }
        .alert(
            "실행 중인 앱에 업데이트가 있습니다",
            isPresented: Binding(
                get: { !model.runningUpdatePrompt.isEmpty },
                // Esc 로 닫은 것은 "나중에" 와 같다. 버튼으로 닫았으면 이미 비어 있어 아무 일도 없다.
                set: { if !$0 { model.declineRunningUpdates() } }
            )
        ) {
            Button("나중에", role: .cancel) { model.declineRunningUpdates() }
            Button("종료하고 업데이트") { model.acceptRunningUpdates() }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("""
                \(model.runningUpdatePrompt.map(\.name).joined(separator: ", "))
                앱을 종료하고 업데이트한 뒤 다시 실행합니다.
                저장하지 않은 작업이 있으면 앱이 먼저 물어봅니다.
                """)
        }
    }

    private func openLinkedApp() {
        switch AppLinkInbox.shared.resolve(
            catalog: model.catalog.map(\.id),
            isLoading: model.isLoading
        ) {
        case .select(let appID):
            // 검색어나 분류에 걸려 왼쪽 목록에서 빠져 있으면 고른 줄이 안 보인다.
            search = ""
            categoryFilter = nil
            selection = appID
        case .notFound:
            model.errorMessage = "이 앱을 찾을 수 없습니다. 아직 출시되지 않았거나 내려간 앱입니다."
        case .wait, nil:
            break
        }
    }
}

/// 목록의 한 줄.
struct AppRow: View {
    @Environment(StoreModel.self) private var model
    let app: AppDTO

    var body: some View {
        HStack(spacing: 12) {
            // 아이콘으로 앱을 알아보는 자리라 작게 두지 않는다. 32 에서는 아이콘의 그림이
            // 뭉개져 이름을 읽어야 했다.
            AppIcon(app: app, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                // 설치 상태는 적지 않는다. 오른쪽 버튼(설치·업데이트·열기)이 이미 말한다.
                // 그 자리에는 누가 만들었고 얼마나 받아갔는지를 둔다. 폭이 모자라면 이름이
                // 먼저 줄어들고 숫자는 남는다.
                HStack(spacing: 6) {
                    if let category = AppCategory(stored: app.category) {
                        Text(category.title).fixedSize()
                    }
                    if let developers = app.developerNames, !developers.isEmpty {
                        Text(developers.joined(separator: ", "))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(-1)
                    }
                    if let count = DownloadLabel(app) {
                        // 그림을 글자 안에 넣는다. `Label` 은 그림과 숫자 사이를 넓게 벌려,
                        // 좁은 행에서 개발자 이름이 먼저 잘려 나간다.
                        Text("\(Image(systemName: "arrow.down.circle")) \(count.number)")
                            .fixedSize()
                            .accessibilityLabel(count.text)
                    }
                    if let rating = app.rating, let average = rating.displayAverage {
                        // 개수를 함께 보인다. 한 명이 준 5.0 과 서른 명이 준 4.6 이 같아
                        // 보이면 별점을 믿을 수 없다. 개발자 이름보다 먼저 잘리지 않게 고정한다.
                        Text("★ \(average) (\(rating.count.formatted()))")
                            .fixedSize()
                            .accessibilityLabel("별점 \(average), \(rating.count.formatted())명")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            InstallButton(app: app)
                .fixedSize()
        }
        .padding(.vertical, 4)
    }
}

/// 설치·업데이트 버튼. 받는 동안에는 진행률이 된다.
struct InstallButton: View {
    @Environment(StoreModel.self) private var model
    let app: AppDTO
    /// 목록 줄에서는 작게, 상세 머리에서는 크게 둔다. 버튼 안에서 크기를 정하므로
    /// 바깥에서 `.controlSize` 를 걸어도 먹지 않는다. 그래서 값으로 받는다.
    var size: ControlSize = .small
    /// 띄울 확인. 있으면 창이 떠 있다.
    @State private var pendingWarning: ReinstallWarning?

    var body: some View {
        if let progress = model.progress[app.id] {
            switch progress {
            case .downloading(let fraction):
                ProgressView(value: fraction)
                    .frame(width: 60)
                    .controlSize(.small)
            case .verifying, .installing:
                ProgressView()
                    .controlSize(.small)
            }
        } else if app.latestReleasedVersion != nil {
            let state = model.state(of: app)
            Button(state.actionTitle) {
                if state.opensInstalledApp {
                    Task { await model.open(app) }
                } else {
                    install(state)
                }
            }
            .buttonStyle(.bordered)
            // 모양을 정해둔다. 맡겨두면 크기와 빌드한 SDK 마다 다르게 그려져(작으면 둥근
            // 사각형, 크면 캡슐) 목록 줄과 상세 머리의 버튼이 서로 다른 버튼처럼 보였다.
            .buttonBorderShape(.capsule)
            .controlSize(size)
            // 깔린 것을 덮어쓰기 전에 한 번 묻는다. 개발자가 직접 넣은 빌드일 때가
            // 많고, 덮어쓰면 그 빌드는 스토어 어디에도 없다.
            .alert(
                pendingWarning?.title ?? "",
                isPresented: Binding(
                    get: { pendingWarning != nil },
                    set: { if !$0 { pendingWarning = nil } }
                ),
                presenting: pendingWarning
            ) { _ in
                Button("다시 설치", role: .destructive) {
                    Task { await model.install(app) }
                }
                Button("취소", role: .cancel) {}
            } message: { warning in
                Text(warning.message(installed: installedLabel, released: releasedLabel))
            }
            .contextMenu {
                // 최신인데 앱이 깨졌을 때 고칠 길이다. 버튼이 "열기" 가 되면서
                // 다시 받는 길이 눈앞에서 사라져서 여기 남긴다.
                if state.opensInstalledApp {
                    Button("다시 설치") { install(state) }
                }
            }
        }
    }

    /// 덮어쓰는 경우면 먼저 묻고, 아니면 바로 받는다.
    private func install(_ state: InstallState) {
        if let warning = state.reinstallWarning {
            pendingWarning = warning
        } else {
            Task { await model.install(app) }
        }
    }

    private var installedLabel: String {
        model.installed[app.bundleID].map(Self.label) ?? "설치된 버전"
    }

    /// 두 라벨 모두 번들에 적힌 값을 쓴다 (ADR-0066). 깔린 쪽은 번들 값, 출시본은 스토어
    /// 번호로 적으면 "빌드 250 → 빌드 1" 처럼 내려가는 것으로 읽힌다.
    private var releasedLabel: String {
        app.latestReleasedVersion.map { version in
            "\(version.shortVersion) (빌드 \(version.bundleVersion ?? String(version.buildNumber)))"
        } ?? "스토어의 출시본"
    }

    private static func label(_ app: InstalledApp) -> String {
        let version = app.shortVersion ?? "알 수 없는 버전"
        return app.bundleVersion.map { "\(version) (빌드 \($0))" } ?? version
    }
}

/// 앱 하나의 상세.
struct AppDetailView: View {
    @Environment(StoreModel.self) private var model
    let app: AppDTO
    let meta: StoreMeta

    private var installed: InstalledApp? {
        model.installed[app.bundleID]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header

                if let summary = app.summary {
                    Text(summary).font(.title3)
                }
                if let description = app.description {
                    Text(description).textSelection(.enabled)
                }
                let screenshots = app.screenshotURLs ?? []
                if app.videoURL != nil || !screenshots.isEmpty {
                    ScreenshotStrip(video: app.videoURL, addresses: screenshots)
                }
                if let tags = app.tags, !tags.isEmpty {
                    // 왜 검색에 걸렸는지 알 수 있게 보인다.
                    Text(tags.map { "#\($0)" }.joined(separator: "  "))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                Divider()

                if let category = AppCategory(stored: app.category) {
                    LabeledContent("분류") { Text(category.title) }
                }
                // 위쪽 한 줄에도 있지만, 앱 정보를 훑는 사람은 여기서 찾는다.
                if let developers = app.developerNames, !developers.isEmpty {
                    LabeledContent("개발자") {
                        Text(developers.joined(separator: ", ")).textSelection(.enabled)
                    }
                }
                LabeledContent("번들 ID") {
                    Text(app.bundleID).font(.callout.monospaced()).textSelection(.enabled)
                }
                if let version = app.latestReleasedVersion {
                    LabeledContent("최신 출시본") {
                        // 번들에 적힌 값을 보인다. 스토어의 빌드 번호는 번들과 다를 수 있다 (ADR-0066).
                        Text("\(version.shortVersion) (빌드 \(version.bundleVersion ?? String(version.buildNumber)))")
                    }
                    if let size = version.fileSize {
                        LabeledContent("크기") {
                            Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        }
                    }
                    if let minimum = version.minimumOSVersion {
                        LabeledContent("필요한 macOS") { Text(minimum) }
                    }
                }
                if let installed {
                    LabeledContent("설치된 위치") {
                        Text(installed.location.path)
                            .font(.callout)
                            .textSelection(.enabled)
                    }
                }

                if let notes = app.latestReleasedVersion?.releaseNotes, !notes.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("릴리즈 노트").font(.headline)
                        Text(notes).textSelection(.enabled)
                    }
                }

                Divider()
                FeedbackSection(
                    app: app,
                    reviewableVersion: reviewableVersion,
                    allowsAnonymous: meta.allowsAnonymousFeedback
                )

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .task(id: app.id) { await model.loadFeedback(for: app) }
        // 상세를 연 것을 센다 (ADR-0089).
        .task(id: app.id) { ClientEvents.shared.record(.appViewed(app.id)) }
    }

    /// 피드백을 남길 수 있는 버전.
    ///
    /// 받아본 버전에만 남길 수 있다(서버 규칙). 앱은 "지금 깔려 있는 것"만 알고
    /// 있으므로, 깔려 있고 그것이 최신 출시본과 같을 때만 폼을 띄운다. 예전 버전을
    /// 깔아둔 사람이 그 버전에 남기는 경로는 웹 콘솔에 있다.
    private var reviewableVersion: VersionDTO? {
        // 빌드 번호를 직접 견주지 않는다. 스토어의 빌드 번호와 번들의 값은 다를 수 있다
        // (ADR-0066). 목록의 "최신" 표시와 같은 판단을 쓴다.
        guard model.state(of: app) == .upToDate, let released = app.latestReleasedVersion else {
            return nil
        }
        return released
    }

    /// "김개발, 이동료 · 다운로드 1,234회 · ★ 4.6 (12)". 아는 것만 잇는다.
    private var byline: String? {
        var parts: [String] = []
        if let developers = app.developerNames, !developers.isEmpty {
            parts.append(developers.joined(separator: ", "))
        }
        if let count = DownloadLabel(app) {
            parts.append(count.text)
        }
        if let rating = app.rating, let average = rating.displayAverage {
            parts.append("★ \(average) (\(rating.count))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var header: some View {
        // 아이콘이 커서 위쪽에 맞추면 이름이 아이콘 꼭대기에 붙어 보인다. 가운데로 맞춘다.
        HStack(alignment: .center, spacing: 20) {
            AppIcon(app: app, size: 96)
            VStack(alignment: .leading, spacing: 4) {
                Text(app.name).font(.largeTitle.weight(.semibold))
                // 누가 만들었고 얼마나 받아갔는지를 이름 바로 아래에 둔다. 받을지 말지를
                // 정하는 사람이 가장 먼저 보는 것이 이 둘이다. 설치 상태는 적지 않는다.
                // 오른쪽 버튼이 이미 말한다.
                if let byline {
                    Text(byline)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            Spacer()
            if app.latestReleasedVersion == nil {
                Text("출시본 없음").foregroundStyle(.secondary)
            } else {
                InstallButton(app: app, size: .large)
            }
        }
    }
}

/// 앱 공유 주소를 건네는 툴바 버튼 (ADR-0072).
///
/// 누르면 버튼에 붙어 macOS 공유 창(`NSSharingServicePicker`)이 뜬다. 슬랙·메시지·메일로
/// 보내는 길은 거기 있다.
///
/// **SwiftUI `ShareLink` 를 쓰지 않는다.** 처음에는 `Menu` 안에 넣었는데, 메뉴가 닫히면서
/// 공유 창이 붙을 자리를 잃고 창 왼쪽 위에 떴다. 버튼 뷰를 직접 잡아 그 자리에 띄운다.
///
/// **링크 복사를 공유 창 맨 위에 넣는다.** macOS 공유 창에는 복사 항목이 없을 때가 있는데,
/// 이 버튼을 누르는 사람 대부분이 하려는 일은 슬랙 입력칸에 붙여넣는 것이다. 메뉴를 하나
/// 더 두지 않고 같은 창에서 고르게 한다.
private struct ShareButton: View {
    @Environment(StoreModel.self) private var model
    let appName: String
    let url: URL?
    @State private var picker = LinkSharePicker()

    var body: some View {
        Button {
            guard let url else { return }
            picker.show(url: url) {
                model.announce("\(appName) 링크를 복사했습니다.")
            }
        } label: {
            Label("공유", systemImage: "square.and.arrow.up")
        }
        .disabled(url == nil)
        .background(ViewAnchor(picker: picker))
        .help("이 앱의 링크를 보낸다")
    }
}

/// 공유 창을 띄울 버튼 뷰를 잡아둔다.
private struct ViewAnchor: NSViewRepresentable {
    let picker: LinkSharePicker

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        picker.anchor = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        picker.anchor = nsView
    }
}

/// macOS 공유 창에 "링크 복사" 를 더해 띄운다.
///
/// 공유 창은 대리자를 약하게 잡으므로, 창이 떠 있는 동안 이 객체가 살아 있어야 한다.
/// 버튼의 `@State` 가 잡고 있다.
@MainActor
private final class LinkSharePicker: NSObject, NSSharingServicePickerDelegate {
    weak var anchor: NSView?
    private var url: URL?
    private var onCopy: (() -> Void)?

    func show(url: URL, onCopy: @escaping () -> Void) {
        guard let anchor else { return }
        self.url = url
        self.onCopy = onCopy
        let picker = NSSharingServicePicker(items: [url])
        picker.delegate = self
        picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    nonisolated func sharingServicePicker(
        _ sharingServicePicker: NSSharingServicePicker,
        sharingServicesForItems items: [Any],
        proposedSharingServices proposedServices: [NSSharingService]
    ) -> [NSSharingService] {
        let copy = NSSharingService(
            title: "링크 복사",
            image: NSImage(systemSymbolName: "link", accessibilityDescription: nil) ?? NSImage(),
            alternateImage: nil
        ) { [weak self] in
            MainActor.assumeIsolated { self?.copyLink() }
        }
        return [copy] + proposedServices
    }

    private func copyLink() {
        guard let url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        onCopy?()
    }
}

/// 앱 상세의 스크린샷 줄. 가로로 넘겨 본다.
///
/// 그림은 로그인한 요청으로만 받는다 (`StoreModel.screenshot`). 받기 전과 실패했을
/// 때는 같은 크기의 빈 칸을 둬서 줄 높이가 흔들리지 않게 한다.
struct ScreenshotStrip: View {
    /// 동영상 주소. 있으면 맨 앞에 둔다 (이슈 #73).
    var video: String?
    let addresses: [String]
    static let height: CGFloat = 220
    /// 크게 보고 있는 스크린샷의 자리. nil 이면 닫혀 있다.
    @State private var enlarged: Int?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 12) {
                if let video {
                    VideoTile(address: video)
                }
                ForEach(Array(addresses.enumerated()), id: \.element) { index, address in
                    Screenshot(address: address) { enlarged = index }
                }
            }
        }
        .frame(height: Self.height)
        .sheet(isPresented: Binding(
            get: { enlarged != nil },
            set: { if !$0 { enlarged = nil } }
        )) {
            ScreenshotViewer(addresses: addresses, index: $enlarged)
        }
    }
}

private struct Screenshot: View {
    @Environment(StoreModel.self) private var model
    let address: String
    let open: () -> Void
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .onTapGesture(perform: open)
                    .help("눌러서 크게 보기")
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(.quaternary)
                    .aspectRatio(16 / 10, contentMode: .fit)
            }
        }
        .frame(height: ScreenshotStrip.height)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
        .accessibilityLabel("스크린샷")
        .task(id: address) { image = await model.screenshot(address) }
    }
}

/// 앱 동영상 칸 (이슈 #73).
///
/// 앱 상세를 열면 틀 주소를 받아 첫 프레임을 보여주고, 가운데 단추를 누르면 그 자리에서
/// 튼다. **스스로 재생하지 않는다.** 소리가 갑자기 나고, 보지도 않을 영상을 수십 MB 받는다.
/// 크게 보려면 재생 막대의 전체 화면 단추를 쓴다.
private struct VideoTile: View {
    @Environment(StoreModel.self) private var model
    let address: String
    @State private var player: AVPlayer?
    @State private var started = false

    var body: some View {
        ZStack {
            if let player {
                PlayerView(player: player)
            } else {
                RoundedRectangle(cornerRadius: 6).fill(.quaternary)
            }
            if !started {
                Button {
                    started = true
                    player?.play()
                } label: {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 52))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.black.opacity(0.8), .white.opacity(0.9))
                }
                .buttonStyle(.plain)
                .disabled(player == nil)
                .help("동영상 재생")
            }
        }
        .aspectRatio(16 / 10, contentMode: .fit)
        .frame(height: ScreenshotStrip.height)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
        .accessibilityLabel("동영상")
        .task(id: address) {
            started = false
            player = await model.videoLocation(address).map { AVPlayer(url: $0) }
        }
        // 다른 앱으로 넘어가면 소리가 남지 않게 멈춘다.
        .onDisappear { player?.pause() }
    }
}

/// `AVPlayerView` 를 SwiftUI 에 놓는다.
///
/// **SwiftUI 의 `VideoPlayer` 를 쓰지 않는다.** Xcode 프로젝트 없이 SwiftPM 으로 만든 이
/// 번들에서는 `VideoPlayer` 의 형식 정보를 만들다가 AVKit 의 상위 클래스를 찾지 못해 앱이
/// 켜지자마자 죽었다(`_AVKit_SwiftUI`, `getSuperclassMetadata`). `AVPlayerView` 를 직접
/// 부르면 AVKit 이 링크된다.
private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.allowsPictureInPicturePlayback = false
        // 기본값이 꺼짐이다. 켜지 않으면 220pt 칸 밖으로 키울 길이 없다 (이슈 #80).
        view.showsFullScreenToggleButton = true
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

/// 스크린샷을 크게 보며 앞뒤로 넘긴다.
///
/// 방향키로 넘긴다. 한 장씩 닫고 다시 여는 것은 여러 장을 훑는 사람에게 번거롭다.
/// 끝에서 더 넘기면 멈춘다. 처음으로 돌아가면 몇 장째인지 놓친다.
private struct ScreenshotViewer: View {
    @Environment(StoreModel.self) private var model
    let addresses: [String]
    @Binding var index: Int?
    @State private var image: NSImage?

    private var current: Int { index ?? 0 }

    var body: some View {
        VStack(spacing: 12) {
            Group {
                if let image {
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                } else {
                    ProgressView()
                }
            }
            .frame(minWidth: 720, idealWidth: 960, minHeight: 450, idealHeight: 600)

            HStack {
                Button { move(-1) } label: { Image(systemName: "chevron.left") }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(current == 0)
                    .help("이전 (←)")
                Text("\(current + 1) / \(addresses.count)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Button { move(1) } label: { Image(systemName: "chevron.right") }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .disabled(current >= addresses.count - 1)
                    .help("다음 (→)")
                Spacer()
                // Esc 로도 닫힌다. 시트를 닫는 길이 그림 클릭뿐이면 찾지 못한다.
                Button("닫기") { index = nil }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding()
        .task(id: current) {
            guard addresses.indices.contains(current) else { return }
            image = await model.screenshot(addresses[current])
        }
    }

    private func move(_ step: Int) {
        let next = current + step
        guard addresses.indices.contains(next) else { return }
        image = nil
        index = next
    }
}

/// 앱 아이콘.
///
/// **아이콘이 없으면 목록이 글자만 남는다.** 그러면 찾는 앱을 이름으로 읽어야 하고,
/// 아이콘으로 알아보던 습관이 통하지 않는다. 그래서 없을 때도 빈자리를 두지 않고
/// 이름 첫 글자로 자리를 채운다. 회색 상자 하나보다 앱마다 달라 보이는 편이 낫다.
struct AppIcon: View {
    let app: AppDTO
    let size: CGFloat

    /// 아이콘이 없을 때 쓸 글자. 한글도 이모지도 한 글자면 된다.
    private var initial: String {
        app.name.trimmingCharacters(in: .whitespaces).first.map(String.init) ?? "?"
    }

    /// 이름에서 뽑은 색.
    ///
    /// 무작위로 고르면 목록을 다시 그릴 때마다 색이 바뀐다. 이름에서 뽑으면 같은
    /// 앱은 언제나 같은 색이라 눈이 기억한다.
    private var tint: Color {
        Color(hue: Double(abs(app.bundleID.hashValue) % 360) / 360, saturation: 0.45, brightness: 0.75)
    }

    /// 여백을 걷어낸 아이콘 (`IconImages`). 받기 전이나 실패하면 nil 이고 그동안 글자를 그린다.
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                // 받는 동안과 실패했을 때가 같다. 둘 다 "그림이 없다" 이고,
                // 자리가 비어 있으면 줄 높이가 흔들린다.
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        .task(id: app.iconURL) {
            image = nil
            guard let url = app.iconURL.flatMap(URL.init(string:)) else { return }
            image = await IconImages.shared.image(for: url)
        }
    }

    private var placeholder: some View {
        ZStack {
            tint
            Text(initial)
                .font(.system(size: size * 0.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
        }
    }
}

/// 스토어 앱 자신에게 새 버전이 있을 때 위에 뜨는 줄.
///
/// 목록 안에 섞어두면 자기 자신을 업데이트하는 것이 다른 앱을 받는 것과 같아 보인다.
/// 실제로는 앱이 종료되고 다시 뜨므로 미리 알려야 한다.
struct SelfUpdateBanner: View {
    @Environment(StoreModel.self) private var model
    let app: AppDTO

    var body: some View {
        NoticeBanner(
            symbol: "arrow.down",
            tint: .accentColor,
            title: "\(app.name) 새 버전이 있습니다",
            caption: caption
        ) {
            if model.selfUpdateBlocker != nil {
                // 누를 버튼을 주지 않는다. 눌러도 할 수 있는 일이 없다.
                EmptyView()
            } else if let progress = model.progress[app.id] {
                switch progress {
                case .downloading(let fraction):
                    ProgressView(value: fraction).frame(width: 80).controlSize(.small)
                case .verifying, .installing:
                    ProgressView().controlSize(.small)
                }
            } else {
                Button("업데이트") {
                    Task { await model.updateSelf(app) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
    }

    private var caption: String? {
        if let blocker = model.selfUpdateBlocker { return blocker.message }
        guard let version = app.latestReleasedVersion else { return nil }
        return "업데이트하면 앱이 다시 시작합니다 · \(version.shortVersion)"
    }
}

/// 방금 한 일을 알리는 한 줄. 잠깐 떴다가 사라진다.
struct StatusToast: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "checkmark.circle.fill")
            .font(.callout.weight(.medium))
            .symbolRenderingMode(.multicolor)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.separator, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
            // 알림이 떠 있는 동안에도 아래를 누를 수 있어야 한다.
            .allowsHitTesting(false)
            .accessibilityAddTraits(.isStaticText)
    }
}


/// 앱이 얼마나 퍼졌는지를 보여줄 숫자 (ADR-0086).
///
/// 신규 설치를 보여준다. 받아간 횟수 전부를 보여주면 자동 업데이트가 켜진 앱이 버전을
/// 낼 때마다 숫자가 같이 올라가서 실제보다 많이 쓰이는 것처럼 보인다. 신규 설치를 모르는
/// 예전 서버에서는 받아간 횟수를 예전 문구 그대로 보여준다.
struct DownloadLabel {
    var number: String
    var text: String

    init?(_ app: AppDTO) {
        if let installs = app.installCount {
            number = installs.formatted()
            text = "신규 설치 \(number)회"
        } else if let downloads = app.downloadCount {
            number = downloads.formatted()
            text = "다운로드 \(number)회"
        } else {
            return nil
        }
    }
}
