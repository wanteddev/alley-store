import AlleyShared
import SwiftUI

/// 설정 창. 앱 메뉴의 "설정…"(⌘,), 메뉴 막대 패널, 계정 메뉴에서 연다.
///
/// 예전에는 툴바의 계정 메뉴에 토글을 늘어놓았다. 메뉴에는 설명을 붙일 자리가 마땅치 않고,
/// 메뉴 막대에서 바꾸려면 창부터 열어야 했다.
///
/// **사람이 고를 것만 둔다.** 로그인이 언제 연장되는지, 어느 서버에 붙었는지 같은 것은 사람이
/// 할 일이 없는 정보라 넣지 않는다.
struct SettingsView: View {
    @Environment(StoreModel.self) private var model

    /// 이 맥에만 둔다 (ADR-0073). 기본값은 `UpdatePreferences` 와 같아야 한다.
    @AppStorage(UpdatePreferences.appsKey) private var autoUpdatesApps = UpdatePreferences.defaultValue
    /// 스토어 앱이 꺼져 있어도 업데이트, 새 앱, 로그인이 풀린 것을 알린다 (ADR-0088).
    @AppStorage(UpdatePreferences.backgroundKey) private var checksInBackground = UpdatePreferences.defaultValue
    @AppStorage(UpdatePreferences.menuBarKey) private var staysInMenuBar = UpdatePreferences.defaultValue
    @AppStorage(UpdatePreferences.launchAtLoginKey) private var launchesAtLogin = true
    @AppStorage(UpdatePreferences.hidesDockIconKey) private var hidesDockIcon = false

    var body: some View {
        Form {
            Section("계정") {
                AccountRow()
            }
            Section("업데이트") {
                Toggle(isOn: $autoUpdatesApps) {
                    Text("앱 자동 업데이트")
                    Text("실행 중이 아닌 앱을 자동으로 최신으로 받습니다")
                }
                Toggle(isOn: $checksInBackground) {
                    Text("새 앱 출시 및 앱 업데이트 알림")
                    Text("스토어 앱을 닫아도 알려 줍니다")
                }
            }
            Section("메뉴 막대") {
                Toggle(isOn: $staysInMenuBar) {
                    Text("메뉴 막대에 두기")
                    Text("새 앱과 업데이트를 메뉴 막대에서 바로 볼 수 있습니다")
                }
                // 메뉴 막대에 두지 않으면 둘 다 꺼진 것으로 친다 (`UpdatePreferences`). 고른 값은
                // 남겨 두고 꺼진 것처럼 보인다. 메뉴 막대를 다시 켜면 고른 대로 돌아온다.
                Toggle(isOn: staysInMenuBar ? $launchesAtLogin : .constant(false)) {
                    Text("로그인 시 자동 실행")
                    Text("Mac에 로그인하면 메뉴 막대에서 조용히 시작합니다")
                }
                .disabled(!staysInMenuBar)
                Toggle(isOn: staysInMenuBar ? $hidesDockIcon : .constant(false)) {
                    Text("Dock에서 숨기기")
                    Text("창을 열어도 Dock에 아이콘이 나타나지 않습니다")
                }
                .disabled(!staysInMenuBar)
            }
            Section {
                LabeledContent("버전", value: Self.version)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: checksInBackground) {
            Task { await BackgroundUpdateCheck.sync() }
        }
        .onChange(of: staysInMenuBar) {
            Task { await MenuBarPresence.syncLoginItem(userChanged: true) }
            MenuBarPresence.applyActivationPolicy(hasWindow: model.isWindowOpen)
        }
        .onChange(of: launchesAtLogin) {
            Task { await MenuBarPresence.syncLoginItem(userChanged: true) }
        }
        .onChange(of: hidesDockIcon) {
            MenuBarPresence.applyActivationPolicy(hasWindow: model.isWindowOpen)
        }
        // 설정 창만 떠 있어도 Dock 에 보여야 ⌘Tab 으로 돌아온다 (`MenuBarPresence.isSettingsOpen`).
        .onAppear {
            MenuBarPresence.isSettingsOpen = true
            MenuBarPresence.applyActivationPolicy(hasWindow: model.isWindowOpen)
        }
        .onDisappear {
            MenuBarPresence.isSettingsOpen = false
            MenuBarPresence.applyActivationPolicy(hasWindow: model.isWindowOpen)
        }
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-"
    }
}

/// 설정 창 맨 위의 계정 줄. 누구로 로그인했는지 보이고, 나가거나 들어온다.
private struct AccountRow: View {
    @Environment(StoreModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            switch model.phase {
            case .ready(_, let user):
                Avatar(user: user)
                VStack(alignment: .leading, spacing: 2) {
                    Text(user.name).font(.body.weight(.medium))
                    Text(user.email).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("로그아웃", action: model.signOut)
            case .signedOut, .connecting:
                Avatar(user: nil)
                Text("로그인하면 앱을 받고 업데이트 소식을 받을 수 있습니다.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("로그인") { Task { await model.signIn() } }
                    .buttonStyle(.borderedProminent)
                    // 서버에 붙기 전에는 어디로 로그인할지 모른다.
                    .disabled(model.isWaitingForBrowser || !isSignedOut)
            }
        }
        .padding(.vertical, 2)
    }

    private var isSignedOut: Bool {
        if case .signedOut = model.phase { return true }
        return false
    }
}

/// 계정 사진. 없으면 이름 첫 글자, 로그인하지 않았으면 빈 사람 모양.
private struct Avatar: View {
    let user: UserDTO?

    var body: some View {
        Group {
            if let user {
                AsyncImage(url: user.avatarURL.flatMap(URL.init(string:))) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    ZStack {
                        Circle().fill(Color.accentColor.gradient)
                        Text(String(user.name.prefix(1)))
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                }
            } else {
                ZStack {
                    Circle().fill(Color.secondary.opacity(0.25))
                    Image(systemName: "person.fill").foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 40, height: 40)
        .clipShape(Circle())
    }
}
