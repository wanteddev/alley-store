import AlleyShared
import AppKit
import SwiftUI

/// 스토어 창의 장면 ID. 메뉴 막대에서 창을 열 때 쓴다.
let storeWindowID = "store"

/// 떠 있는 스토어 창을 찾아 앞으로 가져온다. 메뉴 막대 패널과 알림·링크가 같은 길로 연다.
@MainActor
enum StoreWindow {
    /// 스토어 창을 새로 여는 SwiftUI 동작. 앱 대리자는 SwiftUI 창을 직접 열 길이 없어서, 설정
    /// 창이 떠 있는 동안 그 창이 넘겨 둔다 (`SettingsView`). 설정 창만 떠 있으면 재실행 이벤트로는
    /// SwiftUI 가 스토어 창을 만들지 않는다. 보이는 창이 이미 있다고 보기 때문이다.
    static var open: OpenWindowAction?

    /// 떠 있는 스토어 창이 있으면 앞으로 가져오고 true.
    ///
    /// 설정 창도 떠 있을 수 있다. 장면 ID 로 시작하는 스토어 창만 찾는다. 최소화한 창도
    /// 찾는다. 보이는 창만 찾으면 하나를 더 연다. ⌘H 로 숨긴 앱의 창은 보이지 않는 것으로
    /// 나오므로 숨김부터 푼다.
    static func bringToFront() -> Bool {
        if NSApp.isHidden { NSApp.unhide(nil) }
        guard let window = NSApp.windows.first(where: {
            ($0.isVisible || $0.isMiniaturized) && $0.identifier?.rawValue.hasPrefix(storeWindowID) == true
        }) else { return false }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        return true
    }
}

extension StoreModel {
    /// 업데이트가 있는 앱. 목록과 같은 기준이다 (`catalog`, `state(of:)`). 이름순.
    var menuBarUpdates: [AppDTO] {
        catalog.filter { state(of: $0) == .updateAvailable }
    }

    /// 패널과 배지의 새 앱. 모르는 앱에 출시 7일 안의 앱을 더한다 (`NewAppsNotice.listed`).
    ///
    /// 7일은 마지막으로 확인한 때부터 잰다. 지금 시각은 지켜보는 값이 아니라서, 목록이 그대로면
    /// 배지가 다시 셈하지 않아 7일이 지난 앱이 남는다. 확인 시각은 확인할 때마다 바뀐다.
    var menuBarNewApps: [AppDTO] {
        NewAppsNotice.listed(
            apps: catalog, installed: installed, isSelf: isSelf, seen: seenApps, now: lastCheckedAt ?? .now
        )
    }

    var menuBarBadge: MenuBarStatus.Badge {
        if case .signedOut = phase { return MenuBarStatus.badge(isSignedOut: true, updates: 0, newApps: 0) }
        guard case .ready = phase else { return .none }
        return MenuBarStatus.badge(
            isSignedOut: false, updates: menuBarUpdates.count, newApps: menuBarNewApps.count
        )
    }
}

/// 메뉴 막대의 아이콘 (ADR-0090).
///
/// 메뉴 막대 자리에는 그림 하나와 글자 하나 정도만 그려진다. 그림은 템플릿이라 메뉴 막대
/// 밝기에 맞춰 시스템이 칠한다 (`MenuBarIcon`). 업데이트나 새 앱이 있으면 옆에 수를, 로그인이
/// 풀렸으면 점을 붙인다.
struct MenuBarLabel: View {
    @Environment(StoreModel.self) private var model

    var body: some View {
        let icon = Image(nsImage: model.menuBarIcon ?? MenuBarIcon.defaultImage())
        switch model.menuBarBadge {
        case .none:
            icon
        case .count(let count):
            // 메뉴 막대에는 HStack 이 그림과 글자를 나란히 그린다.
            HStack(spacing: 2) {
                icon
                Text(MenuBarStatus.countText(count))
            }
        case .signedOut:
            // 숫자 자리에 점 하나. 메뉴 막대가 색을 지우면 회색 점으로라도 남는다.
            HStack(spacing: 2) {
                icon
                Text("•").foregroundStyle(.orange)
            }
        }
    }
}

/// 메뉴 막대 아이콘을 누르면 뜨는 패널 (ADR-0090).
struct MenuBarPanel: View {
    @Environment(StoreModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch model.phase {
            case .ready(let meta, _):
                SignedInPanel(storeName: meta.storeName, openStore: openStore)
            case .signedOut:
                signedOut
            case .connecting:
                connecting
            }
        }
        .frame(width: 340)
    }

    // MARK: - 로그아웃

    private var signedOut: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                    Text("로그인이 풀렸습니다")
                }
                .font(.headline)
                Text("다시 로그인하면 새 앱과 업데이트를 여기서 알려 드릴게요.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)

            // 로그인은 창에서 하던 그대로 한다. 기다리는 표시와 실패 얼럿이 창에 있다.
            Button("로그인") {
                openStore()
                Task { await model.signIn() }
            }
            .buttonStyle(.borderedProminent)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, 14)
            .padding(.bottom, 12)

            Divider()
            PanelFooter(checked: nil)
        }
    }

    // MARK: - 붙지 못함

    /// 서버에 닿지 못했을 때. 창의 연결 화면과 같은 말을 쓴다 (`ConnectingView`).
    private var connecting: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if model.isLoading {
                    ProgressView().controlSize(.small)
                    Text("연결하는 중입니다...")
                } else {
                    Image(systemName: "exclamationmark.triangle")
                    Text("스토어에 연결하지 못했습니다")
                }
            }
            .foregroundStyle(.secondary)
            .padding(14)

            Button("스토어 열기", action: openStore)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, 14)
                .padding(.bottom, 12)

            Divider()
            PanelFooter(checked: nil)
        }
    }

    /// 스토어 창을 앞으로 가져온다. 떠 있는 창이 있으면 그 창을, 없으면 새로 연다.
    ///
    /// 창 장면은 부를 때마다 창을 하나 더 만든다. 이 앱은 창이 하나여야 한다 (`AlleyStoreApp`).
    private func openStore() {
        // 로그인 직후 창 없이 시작했어도 사람이 연 창은 닫지 않는다.
        MenuBarPresence.cancelFirstWindowSuppression()
        NSApp.activate()
        if !StoreWindow.bringToFront() { openWindow(id: storeWindowID) }
    }
}

/// 로그인한 패널. 업데이트와 새 앱을 보이고, 바로 받거나 창에서 보게 한다.
private struct SignedInPanel: View {
    @Environment(StoreModel.self) private var model
    /// 서버가 정한 스토어 이름. 조직마다 다르다 (ADR-0003). 창 제목과 같은 것을 쓴다.
    let storeName: String
    let openStore: () -> Void

    var body: some View {
        let updates = model.menuBarUpdates
        let newApps = model.menuBarNewApps

        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(storeName)
                    .font(.headline)
                Spacer()
                Text(MenuBarStatus.summary(updates: updates.count, newApps: newApps.count))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            if updates.isEmpty, newApps.isEmpty {
                Text("모두 최신입니다")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            } else {
                // 앱이 많으면 패널이 화면을 넘는다. 넘치는 만큼만 굴린다.
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if !updates.isEmpty {
                            PanelSection(title: "업데이트") {
                                ForEach(updates) { app in
                                    UpdateRow(app: app) { show(app) }
                                }
                            }
                        }
                        if !newApps.isEmpty {
                            PanelSection(title: "새 앱") {
                                ForEach(newApps) { app in
                                    NewAppRow(app: app) { show(app) }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
                .frame(maxHeight: 360)
                .fixedSize(horizontal: false, vertical: true)
            }

            // 창의 얼럿은 창이 없으면 안 보인다. 패널에서 누른 설치가 왜 실패했는지 여기서 말한다.
            if let message = model.errorMessage {
                Divider()
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("확인") { model.errorMessage = nil }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }

            Divider()

            HStack {
                if !updates.isEmpty {
                    // 목록의 버튼을 차례로 누르는 것과 같다. 동시에 받으면 진행 표시가 뛰고 실패가 겹친다.
                    Button("모두 업데이트") {
                        Task {
                            // 차례를 기다리는 사이 줄의 버튼이나 자동 업데이트가 먼저 받았을 수 있다.
                            for app in updates where model.state(of: app) == .updateAvailable {
                                await model.install(app)
                            }
                        }
                    }
                    .disabled(!model.progress.isEmpty)
                }
                Spacer()
                Button("스토어 열기", action: openStore)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()
            PanelFooter(checked: model.lastCheckedAt)
        }
    }

    /// 줄을 누르면 창을 열고 그 앱 상세로 간다. 공유 링크·알림과 같은 길이다 (ADR-0072).
    private func show(_ app: AppDTO) {
        AppLinkInbox.shared.receive(app.id)
        openStore()
    }
}

/// 줄의 아이콘과 이름 부분. 누르면 그 앱 상세로 간다. 오른쪽 버튼은 따로 눌린다.
private struct RowLink<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                label
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .opacity(isHovered ? 0.7 : 1)
    }
}

/// 패널 안의 구역 하나. 작은 회색 제목 아래 줄들.
private struct PanelSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.top, 6)
            content
        }
    }
}

/// 업데이트 한 줄. 버튼은 목록의 것을 그대로 쓴다. 진행 표시도 그쪽이 그린다.
private struct UpdateRow: View {
    @Environment(StoreModel.self) private var model
    let app: AppDTO
    let show: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            RowLink(action: show) {
                AppIcon(app: app, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name)
                        .lineLimit(1)
                    Text(MenuBarStatus.versionLine(
                        installed: model.installed[app.bundleID]?.shortVersion,
                        released: app.latestReleasedVersion?.shortVersion ?? "",
                        isRunning: AutoUpdate.isRunning(bundleID: app.bundleID)
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }
            InstallButton(app: app)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
    }
}

/// 새 앱 한 줄. 버튼으로 바로 받고, 줄을 누르면 창에서 무엇인지 본다.
private struct NewAppRow: View {
    let app: AppDTO
    let show: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            RowLink(action: show) {
                AppIcon(app: app, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name)
                        .lineLimit(1)
                    if let summary = app.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            // 목록의 버튼을 그대로 쓴다. 진행 표시와 설치 뒤 "열기" 도 그쪽이 그린다.
            InstallButton(app: app)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
    }
}

/// 패널 맨 아래. 언제 확인했는지와 종료.
private struct PanelFooter: View {
    let checked: Date?
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        HStack {
            // 패널을 띄워 둔 채로도 "몇 분 전" 이 따라 바뀌게 1분마다 다시 그린다.
            TimelineView(.periodic(from: .now, by: 60)) { context in
                if let text = MenuBarStatus.checkedText(checked, now: context.date) {
                    Text(text)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Spacer()
            // 메뉴 막대에서는 앱이 앞에 있지 않다. 앞으로 가져와야 설정 창이 다른 창 뒤에 숨지 않는다.
            Button("설정…") {
                NSApp.activate()
                openSettings()
            }
            .buttonStyle(.borderless)
            .font(.caption)
            Button("종료") { NSApp.terminate(nil) }
                .buttonStyle(.borderless)
                .font(.caption)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}
