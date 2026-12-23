import AlleyShared
import Fluent
import Testing
import VaporTesting

@testable import AlleyServer

@Suite("설정 로딩")
struct AppConfigTests {
    @Test("필수 항목이 모두 있으면 로딩된다")
    func loadsWithRequiredKeys() throws {
        let config = try TestSupport.config()
        #expect(config.storage.bucket == "alley-artifacts")
        #expect(!config.database.url.isEmpty)
    }

    @Test("필수 항목이 빠지면 어떤 키인지 알려준다", arguments: [
        "DATABASE_URL", "S3_BUCKET", "GOOGLE_CLIENT_ID", "JWT_SECRET", "PUBLIC_BASE_URL",
    ])
    func reportsMissingKey(_ key: String) {
        var environment = TestSupport.minimalEnvironment
        environment.removeValue(forKey: key)

        #expect(throws: AppConfig.LoadError.self) {
            try AppConfig.load(from: environment)
        }
    }

    @Test("빈 문자열은 값이 없는 것으로 본다")
    func treatsEmptyStringAsMissing() {
        var environment = TestSupport.minimalEnvironment
        environment["JWT_SECRET"] = ""

        #expect(throws: AppConfig.LoadError.self) {
            try AppConfig.load(from: environment)
        }
    }

    @Test("쉼표로 구분한 도메인 목록을 파싱하고 소문자로 맞춘다")
    func parsesDomainList() throws {
        let config = try TestSupport.config(overrides: [
            "ALLOWED_EMAIL_DOMAINS": " Example.com, sub.Example.COM ,"
        ])
        #expect(config.store.seed.allowedEmailDomains == ["example.com", "sub.example.com"])
    }

    @Test("도메인 목록이 없으면 빈 배열이 된다")
    func defaultsToEmptyDomainList() throws {
        #expect(try TestSupport.config().store.seed.allowedEmailDomains.isEmpty)
    }

    @Test("잘못된 정수 설정을 거부한다")
    func rejectsInvalidInteger() {
        #expect(throws: AppConfig.LoadError.self) {
            try TestSupport.config(overrides: ["SESSION_TTL": "-1"])
        }
    }

    @Test("불리언 설정을 여러 표기로 받는다", arguments: [
        ("true", true), ("1", true), ("yes", true), ("on", true),
        ("false", false), ("0", false), ("no", false),
    ])
    func parsesBooleanForms(_ raw: String, _ expected: Bool) throws {
        let config = try TestSupport.config(overrides: ["ENFORCE_BUNDLE_ID_PREFIX": raw])
        #expect(config.store.seed.enforceBundleIDPrefix == expected)
    }

    @Test("커스텀 URL 스킴은 설정이 아니라 환경변수에서만 온다")
    func callbackSchemeStaysInEnvironment() throws {
        // 스토어 앱의 Info.plist 에 박히는 값이라 관리자 화면에서 바꾸면 안 된다.
        let config = try TestSupport.config(overrides: ["STORE_APP_URL_SCHEME": "examplestore"])
        #expect(config.store.callbackURLScheme == "examplestore")
    }

    // MARK: - 잘못된 배포 설정

    @Test("loopback 이 아닌 http 공개 주소로는 뜨지 않는다", arguments: [
        "http://store.example.com",
        "http://store.example.com:8080",
        // loopback 이 아닌 IP 도 마찬가지다. RFC 5737 문서용 주소를 쓴다.
        "http://192.0.2.10",
    ])
    func rejectsInsecurePublicBaseURL(_ url: String) {
        // 이 값의 scheme 이 세션 쿠키의 Secure 를 정한다. 그대로 뜨면 Secure 없는
        // 쿠키가 아무 경고 없이 나가고, 증상이 없어서 아무도 모른다.
        #expect(throws: AppConfig.LoadError.self) {
            try TestSupport.config(overrides: ["PUBLIC_BASE_URL": url])
        }
    }

    @Test("로컬 개발은 http 로 계속 된다", arguments: [
        "http://localhost:8080",
        "http://127.0.0.1:8080",
        "http://localhost",
    ])
    func allowsLoopbackOverHTTP(_ url: String) throws {
        let config = try TestSupport.config(overrides: ["PUBLIC_BASE_URL": url])
        #expect(config.publicBaseURL == url)
    }

    @Test("주소 형식이 아니면 무엇이 틀렸는지 말한다", arguments: [
        "store.example.com", "ftp://store.example.com", "https://",
    ])
    func rejectsMalformedPublicBaseURL(_ url: String) {
        #expect(throws: AppConfig.LoadError.self) {
            try TestSupport.config(overrides: ["PUBLIC_BASE_URL": url])
        }
    }

    @Test("짧은 JWT 시크릿을 거부하고 고치는 법을 알려준다")
    func rejectsShortJWTSecret() {
        // HMAC-SHA256 서명 키다. 해시 출력(32 바이트)보다 짧으면 서명을 깨는 비용이
        // 그만큼 내려간다.
        var thrown: AppConfig.LoadError?
        #expect(throws: AppConfig.LoadError.self) {
            do {
                _ = try TestSupport.config(overrides: ["JWT_SECRET": "change-me"])
            } catch let error as AppConfig.LoadError {
                thrown = error
                throw error
            }
        }
        // 오류만 던지고 무엇을 어떻게 하라는 말이 없으면 읽는 사람이 다시 헤맨다.
        #expect(thrown?.description.contains("openssl") == true)
    }

    @Test("32 바이트를 채우면 통과한다")
    func acceptsLongEnoughJWTSecret() throws {
        let secret = String(repeating: "a", count: 32)
        #expect(try TestSupport.config(overrides: ["JWT_SECRET": secret]).security.jwtSecret == secret)
    }
}

@Suite("스토어 메타 변환")
struct StoreMetaConversionTests {
    @Test("설정을 메타로 옮길 때 노출할 항목만 간다")
    func metaCarriesOnlyPublicFields() throws {
        let settings = StoreSettings(
            storeName: "Example Store",
            logoURL: "https://example.com/logo.png",
            accentColor: "#FF8800",
            allowedEmailDomains: ["example.com"],
            bundleIDPrefix: "com.example",
            enforceBundleIDPrefix: true
        )

        let meta = settings.toMeta(callbackURLScheme: "examplestore")
        #expect(meta.storeName == "Example Store")
        #expect(meta.accentColor == "#FF8800")
        #expect(meta.allowedEmailDomains == ["example.com"])
        #expect(meta.callbackURLScheme == "examplestore")

        // 번들 ID 정책은 밖에 알릴 이유가 없다. 관리자만 본다.
        let json = String(decoding: try JSONEncoder().encode(meta), as: UTF8.self)
        #expect(!json.contains("com.example"))
        #expect(!json.contains("enforce"))
    }

    /// 로그인 버튼 문구가 이 값을 본다. Keycloak 같은 IdP 에 붙은 서버가 "Google
    /// 계정으로 로그인" 을 띄우면 사용자는 엉뚱한 계정을 찾는다.
    @Test("로그인이 Google 로 가는지 메타에 싣는다")
    func metaTellsWhetherSignInIsGoogle() {
        let settings = StoreSettings(storeName: "Example Store")
        #expect(settings.toMeta(callbackURLScheme: "x").signsInWithGoogle == false)
        #expect(settings.toMeta(callbackURLScheme: "x", signsInWithGoogle: true).signsInWithGoogle == true)
    }

    /// 올리지 않았으면 비운다. 스토어 앱은 비어 있으면 직접 그린 기본 그림을 쓴다 (ADR-0090).
    @Test("메뉴 막대 아이콘은 올렸을 때만 주소를 싣는다")
    func menuBarIconOnlyWhenUploaded() {
        let settings = StoreSettings(storeName: "Example Store")
        let none = settings.toMeta(callbackURLScheme: "x", publicBaseURL: "https://store.example.com/")
        #expect(none.menuBarIconURL == nil)
        // 앱 아이콘은 올리지 않아도 제품 기본 그림 주소가 간다. 둘의 규칙이 다르다.
        #expect(none.appIconURL == "https://store.example.com/branding/app-icon.png")

        let asset = BrandingAsset(
            kind: .menuBarIcon, storageKey: "branding/menu-bar-icon-x.png",
            contentType: "image/png", width: 64, height: 64, byteCount: 100
        )
        asset.updatedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let uploaded = settings.toMeta(
            callbackURLScheme: "x", assets: [.menuBarIcon: asset], publicBaseURL: "https://store.example.com"
        )
        #expect(uploaded.menuBarIconURL == "https://store.example.com/branding/menu-bar-icon.png?v=1700000000")
    }

    /// 새 앱이 이 값을 모르는 예전 서버에 붙어도 메타를 읽을 수 있어야 한다.
    @Test("로그인 방식이 없는 예전 메타도 읽는다")
    func olderMetaWithoutSignInProviderStillDecodes() throws {
        let json = """
        {"storeName":"Example Store","allowedEmailDomains":[],"authorizationPath":"/auth/google",
         "callbackURLScheme":"x","apiVersion":1,"allowsAnonymousFeedback":true}
        """
        let meta = try JSONDecoder().decode(StoreMeta.self, from: Data(json.utf8))
        #expect(meta.signsInWithGoogle == nil)
        #expect(meta.menuBarIconURL == nil)
    }
}

@Suite("부트스트랩 엔드포인트")
struct MetaEndpointTests {
    @Test("헬스체크는 데이터베이스 없이도 응답한다")
    func healthRespondsWithoutDatabase() async throws {
        // 오케스트레이터가 찌르는 경로다. 데이터베이스가 죽었을 때도 프로세스가
        // 살아 있다는 것은 알려줘야 한다.
        try await withConfiguredApp { app in
            try await app.testing().test(.GET, APIPath.health) { response in
                #expect(response.status == .ok)
                let body = try response.content.decode(HealthResponse.self)
                #expect(body.status == "ok")
                #expect(body.apiVersion == APIPath.currentAPIVersion)
            }
        }
    }

    @Test("메타 엔드포인트가 환경변수 초기값을 씨앗으로 심는다")
    func metaSeedsFromEnvironmentOnFirstAccess() async throws {
        try await withMigratedApp(overrides: [
            "STORE_NAME": "Example Store",
            "STORE_ACCENT_COLOR": "#FF8800",
            "ALLOWED_EMAIL_DOMAINS": "example.com",
            "STORE_APP_URL_SCHEME": "examplestore",
        ]) { app in
            try await app.testing().test(.GET, APIPath.meta) { response in
                #expect(response.status == .ok)
                let meta = try response.content.decode(StoreMeta.self)
                #expect(meta.storeName == "Example Store")
                #expect(meta.accentColor == "#FF8800")
                #expect(meta.allowedEmailDomains == ["example.com"])
                #expect(meta.callbackURLScheme == "examplestore")
                #expect(meta.apiVersion == APIPath.currentAPIVersion)
            }

            // 씨앗은 한 번만 심긴다. 행이 실제로 생겼는지 확인한다.
            let stored = try await StoreSettings.find(StoreSettings.singletonID, on: app.db)
            #expect(stored?.storeName == "Example Store")
        }
    }

    @Test("씨앗을 심은 뒤에는 환경변수를 무시하고 데이터베이스를 따른다")
    func databaseWinsOverEnvironmentAfterSeeding() async throws {
        try await withMigratedApp(overrides: ["STORE_NAME": "Example Store"]) { app in
            // 관리자가 화면에서 이름을 바꾼 상황을 만든다.
            let settings = try await StoreSettings.loadOrSeed(
                on: app.db,
                seed: app.alleyConfig.store.seed,
                logger: app.logger
            )
            settings.storeName = "Renamed Store"
            try await settings.save(on: app.db)

            // 환경변수는 그대로 "Example Store" 지만 데이터베이스가 이긴다.
            // 그러지 않으면 화면에서 바꾼 값이 재시작마다 되돌아간다.
            try await app.testing().test(.GET, APIPath.meta) { response in
                let meta = try response.content.decode(StoreMeta.self)
                #expect(meta.storeName == "Renamed Store")
            }
        }
    }

    @Test("메타 엔드포인트는 인증 없이 열려 있고 비밀값을 담지 않는다")
    func metaIsPublicAndCarriesNoSecrets() async throws {
        try await withMigratedApp(overrides: ["STORE_NAME": "Example Store"]) { app in
            // 스토어 앱이 로그인 전에 부트스트랩해야 하므로 열려 있어야 한다.
            try await app.testing().test(.GET, APIPath.meta) { response in
                #expect(response.status == .ok)

                let json = response.body.string
                #expect(!json.contains("client-secret"))
                #expect(!json.contains("test-secret"))
                #expect(!json.contains("secret"))
            }
        }
    }
}
