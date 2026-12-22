import SwiftUI

/// 스토어 앱 그 자체.
///
/// 창 하나짜리 앱이다. 사내 앱을 받고 업데이트하는 것이 전부라 문서 기반으로 만들
/// 이유가 없다. "메뉴 막대에 두기" 를 켜면 메뉴 막대에 아이콘이 함께 뜬다 (ADR-0090).
///
/// `@main` 을 여기 붙이지 않고 실행 타깃의 `main.swift` 가 이 타입을 띄운다.
/// 앱 코드가 라이브러리에 있어야 테스트가 그대로 임포트할 수 있다.
public struct AlleyStoreApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// 상태는 앱 대리자가 든다. 창이 뜨기 전, 창이 없을 때도 목록을 읽고 업데이트해야
    /// 하므로 창보다 오래 사는 자리에 둔다 (`StoreModel.start`).
    private var model: StoreModel { appDelegate.model }

    /// 설정 창의 "메뉴 막대에 두기". 끄면 아이콘이 사라진다.
    @AppStorage(UpdatePreferences.menuBarKey) private var staysInMenuBar = UpdatePreferences.defaultValue

    public init() {}

    public var body: some Scene {
        WindowGroup(id: storeWindowID) {
            RootView()
                .environment(model)
        }
        .windowResizability(.contentMinSize)
        .commands {
            // 새 창을 여러 개 띄울 이유가 없다. 상태가 하나뿐이라 창만 늘어난다.
            CommandGroup(replacing: .newItem) {}

            // 시스템이 넣는 항목은 앱의 언어를 따른다. 이 앱 번들에는 언어 묶음이 없어 영어
            // ("Settings…")로 나온다. 다른 항목과 같은 한국어로 직접 둔다.
            CommandGroup(replacing: .appSettings) {
                SettingsLink { Text("설정…") }
                    .keyboardShortcut(",")
            }

            // 맥 앱이 자기를 갱신하는 자리는 앱 메뉴다. 사람들이 거기서 찾는다.
            // 목록 위의 배너는 새 버전이 있을 때만 나오므로, 없을 때 "지금 최신인가"
            // 를 확인할 길이 그것 말고는 없었다.
            CommandGroup(after: .appInfo) {
                // "앱 자동 업데이트" 와 헷갈리지 않게 무엇을 확인하는지 앞에 적는다.
                Button("스토어 업데이트 확인") {
                    Task { await model.checkForUpdatesNow() }
                }
                // 툴바의 새로 고침 버튼을 공유에 내주고 여기만 남았다. 맥 앱의 새로 고침은 ⌘R 이다.
                .keyboardShortcut("r")
                .disabled(model.isLoading)
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }

        // 패널 모양(.window)으로 띄운다. 메뉴 모양은 줄 안에 버튼을 둘 수 없다.
        MenuBarExtra(isInserted: $staysInMenuBar) {
            MenuBarPanel()
                .environment(model)
        } label: {
            MenuBarLabel()
                .environment(model)
        }
        .menuBarExtraStyle(.window)
    }
}
