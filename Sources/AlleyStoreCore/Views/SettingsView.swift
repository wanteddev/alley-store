import AlleyShared
import AppKit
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
    @Environment(\.openWindow) private var openWindow

    /// 이 맥에만 둔다 (ADR-0073). 기본값은 `UpdatePreferences` 와 같아야 한다.
    @AppStorage(UpdatePreferences.appsKey) private var autoUpdatesApps = UpdatePreferences.defaultValue
    /// 스토어 앱이 꺼져 있어도 업데이트, 새 앱, 로그인이 풀린 것을 알린다 (ADR-0088).
    @AppStorage(UpdatePreferences.backgroundKey) private var checksInBackground = UpdatePreferences.defaultValue
    @AppStorage(UpdatePreferences.menuBarKey) private var staysInMenuBar = UpdatePreferences.defaultValue
    @AppStorage(UpdatePreferences.launchAtLoginKey) private var launchesAtLogin = true
    @AppStorage(UpdatePreferences.hidesDockIconKey) private var hidesDockIcon = false
    /// 로그인 항목이 실제로 들어가 있는가. 창을 열 때와 토글을 바꾼 뒤 다시 읽는다.
    @State private var loginItemEnabled = MenuBarPresence.isLoginItemEnabled
    /// 이 창에서 누른 로그인이 실패한 이유.
    @State private var signInError: String?

    /// 저장된 값이 켜져 있어도 시스템 설정에서 지웠거나 껐으면 꺼진 것으로 보인다. 그때 켜면 다시
    /// 넣고, 시스템 설정에서 끈 것이면 그 자리를 연다. 앱이 대신 켤 수 없다.
    private var launchAtLoginBinding: Binding<Bool> {
        Binding {
            launchesAtLogin && loginItemEnabled
        } set: { isOn in
            launchesAtLogin = isOn
            if isOn { MenuBarPresence.openLoginItemSettingsIfNeeded() }
            let sync = MenuBarPresence.requestLoginItemSync(userChanged: true)
            Task {
                await sync.value
                loginItemEnabled = MenuBarPresence.isLoginItemEnabled
            }
        }
    }

    var body: some View {
        Form {
            Section("계정") {
                AccountRow(signInError: $signInError)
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
                Toggle(isOn: staysInMenuBar ? launchAtLoginBinding : .constant(false)) {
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
        // 메뉴 막대 토글은 앱 대리자가 맞춘다 (`MenuBarPresence.trackSettings`). 아이콘을 끌어내도 바뀐다.
        // 메뉴 막대를 다시 켜면 앱 대리자가 로그인 항목을 넣는다. 끝난 뒤 실제 상태를 다시 읽는다.
        .onChange(of: staysInMenuBar) {
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                await MenuBarPresence.waitForLoginItemSync()
                loginItemEnabled = MenuBarPresence.isLoginItemEnabled
            }
        }
        // 설정 창만 떠 있어도 Dock 에 보여야 ⌘Tab 으로 돌아온다 (`MenuBarPresence.isSettingsOpen`).
        .onAppear {
            loginItemEnabled = MenuBarPresence.isLoginItemEnabled
            MenuBarPresence.isSettingsOpen = true
            MenuBarPresence.applyActivationPolicy(hasWindow: model.isWindowOpen)
            StoreWindow.open = openWindow
        }
        .onDisappear {
            MenuBarPresence.isSettingsOpen = false
            MenuBarPresence.applyActivationPolicy(hasWindow: model.isWindowOpen)
            StoreWindow.open = nil
        }
        // 시스템 설정에서 로그인 항목을 승인하고 돌아오면 그때 켜진다. 앱이 승인을 기다릴 수는
        // 없으니 돌아온 때 다시 읽는다.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItemEnabled = MenuBarPresence.isLoginItemEnabled
        }
        // 설정 창에서 누른 로그인이 실패하면 이 창에 이유를 보인다. 모델의 오류를 그대로 보면
        // 주기 확인의 서버 오류처럼 설정과 무관한 것까지 여기 뜨고, 스토어 창이 있으면 그 창에도
        // 함께 뜬다. 그래서 로그인 결과만 따로 받아 이 창에서만 띄운다.
        .alert(
            "문제가 생겼습니다",
            isPresented: .init(
                get: { signInError != nil },
                set: { if !$0 { signInError = nil } }
            ),
            presenting: signInError
        ) { _ in
            Button("확인", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-"
    }
}

/// 설정 창 맨 위의 계정 줄. 누구로 로그인했는지 보이고, 나가거나 들어온다.
private struct AccountRow: View {
    @Environment(StoreModel.self) private var model
    /// 이 줄에서 누른 로그인이 실패한 이유. 설정 창이 얼럿으로 띄운다.
    @Binding var signInError: String?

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
                Button("로그인") {
                    Task {
                        // 실패 이유는 이 창이 띄운다. 모델에 남겨 두면 스토어 창도 같은 얼럿을 띄운다.
                        model.errorMessage = nil
                        await model.signIn()
                        if let message = model.errorMessage {
                            signInError = message
                            model.errorMessage = nil
                        }
                    }
                }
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
