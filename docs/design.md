# Alley 설계 문서

조직 내부에서 macOS 앱을 배포하는 셀프호스팅 앱 스토어를 **무엇을 왜 이렇게**
만드는지에 대한 문서입니다.

무엇을 언제 만드는지는 [구현 계획](implementation-plan.md)을, 개별 결정의 배경과
버려진 대안은 [ADR](adr/README.md)을 보세요.

- 상태: 승인됨 (2026-08-12)
- 최종 갱신: 2026-08-13

---

## 1. 무엇을 만드는가

### 배경

조직 안에서 쓰는 Mac 앱을 나눠주는 과정은 보통 이렇습니다. 누군가 로컬에서 빌드하고,
서명하고, 공증을 기다리고, 결과물을 스토리지나 메신저로 올립니다. 받는 사람은 그게
최신인지, 누가 만들었는지, 안전한지 알기 어렵습니다.

Mac App Store를 쓰면 이 문제가 해결되지만, 조직 내부에서만 쓸 앱을 공개 스토어에
올릴 수는 없습니다. Alley는 그 사이의 빈자리를 채웁니다.

### 결정사항


| 항목       | 결정                                                       |
| -------- | -------------------------------------------------------- |
| 클라이언트    | 웹 콘솔(개발자용) + 네이티브 SwiftUI 스토어 앱(사용자용)                    |
| 배포 형태    | Docker 셀프호스팅. 서버 이미지는 CI 가 발행하고 운영은 그것을 받아 씀 (ADR-0021)      |
| 서명 파이프라인 | 서버 + macOS 서명 워커(pull 방식). 서명 키는 워커 머신에만                 |
| 기술 스택    | Swift 풀스택 (Vapor 서버 + Swift 워커 + SwiftUI 앱 + 공유 DTO 패키지) |
| 인증       | 표준 OIDC. 공급자는 설정으로 정한다 (ADR-0047). 허용 도메인은 서버 설정. 다운로드도 로그인 필수 (예외: 스토어 앱 자신을 받는 `/get`, ADR-0049) |
| MVP 범위   | 코어 배포 루프 (로그인 → 업로드 → 자동 서명·공증 → 다운로드/설치)                |


### 왜 Swift 풀스택인가

세 계층(서버, 워커, 스토어 앱)이 같은 DTO 타입을 공유합니다. API 스펙이 어긋나면
런타임이 아니라 컴파일 단계에서 잡힙니다. 워커와 스토어 앱은 어차피 macOS 전용이라
Swift일 수밖에 없으므로, 서버까지 통일하면 한 팀이 전 계층을 유지보수할 수 있습니다.

절충한 부분도 있습니다. Vapor 생태계는 Node나 Go보다 작아서 없는 라이브러리는 직접
만들어야 할 수 있고, 기여자 풀이 "서버를 아는 Swift 개발자"로 좁아집니다. 이 프로젝트는
Apple 플랫폼 개발자가 주인이므로 이 절충을 받아들였습니다.

---

## 2. 코드 서명에 대해 짚고 갈 점

이 프로젝트의 설계는 macOS 코드 서명의 다음 사실 위에 서 있습니다.

### 서명하는 것은 인증서지 프로비저닝 프로필이 아니다

Developer ID 배포(App Store 외부 배포)에서 Gatekeeper가 보는 것은 두 가지입니다.

1. 유효한 **Developer ID Application 인증서** 서명
2. **Apple 공증(notarization)** 티켓

프로비저닝 프로필은 이 판단에 관여하지 않습니다. Apple의
[Developer ID 문서](https://developer.apple.com/support/developer-id)도 프로필 없는
앱을 정상 케이스로 전제합니다.

### 프로필이 필요한 경우

앱이 **restricted entitlement**를 쓸 때입니다. iCloud/CloudKit, Push Notifications,
App Groups, Sign in with Apple, Associated Domains, Network Extension, DriverKit 등이
여기 해당합니다. 이 경우 프로필이 없으면 Gatekeeper 경고가 아니라 entitlement 검증
실패로 앱이 실행되지 않습니다.

Xcode의 자동 서명이 Developer ID 빌드에서도 App ID와 프로필을 만들어주기 때문에
"항상 필요한 것"으로 오해하기 쉽습니다.

### 설계에 미치는 영향

서명·공증을 스토어가 대행하므로 **개발자는 인증서를 직접 다룰 필요가 없습니다.**
이것이 이 프로젝트가 제공하는 실질적인 편의입니다.

다만 restricted entitlement를 쓰는 앱은 `Contents/embedded.provisionprofile`이
**서명 이전에** 번들 안에 있어야 합니다. 그 프로필은 **스토어가 발급합니다**
([ADR-0085](adr/0085-store-issues-provisioning-profiles.md)). 앱 소유자나 관리자가 앱
상세에서 누르면 서버가 App Store Connect 로 App ID 를 확인하고, 필요한 capability 를 켜고,
워커가 쓰는 Developer ID 인증서를 넣어 프로필을 만들어 보관합니다. 워커는 서명 잡
지시서로 받은 프로필을 번들에 넣고 서명합니다. 개발자가 넣어 온 프로필이 있어도 스토어
것으로 덮어씁니다. 개발자의 프로필에는 워커의 인증서가 없을 수 있어서입니다.

워커는 서명 전에 entitlements 와 프로필이 허용하는 권한을 대조합니다. 키와, 문자열이면
값까지 봅니다(iCloud 컨테이너를 연결하지 않은 프로필이 여기서 걸립니다). 프로필이 없거나
그 권한을 허용하지 않으면 무엇이 모자란지 말하며 멈춥니다. 서명은 됐지만 실행되지 않는
앱이 배포되는 상황을 막기 위해서입니다.

restricted 로 보는 기준은 `com.apple.developer.` 로 시작하는 키와
`keychain-access-groups`, `com.apple.application-identifier` 입니다. 샌드박스·하드닝
권한과 App Group 은 프로필 없이 서명됩니다. Sign in with Apple 처럼 Developer ID 배포에서
아예 못 쓰는 권한은 프로필로도 풀리지 않아서 따로 막습니다.

---

## 3. 번들 ID와 App ID 관리 정책

번들 ID와 개발자 포털의 App ID는 다른 개념이므로 분리해서 다룹니다.

### 번들 ID는 앱마다 고유해야 한다

공유할 수 없습니다. macOS가 번들 ID를 기준으로 LaunchServices 앱 등록,
`UserDefaults` 도메인, Application Support 경로, 키체인 접근 그룹, TCC 권한
(카메라/마이크/화면 녹화) 승인 단위를 결정하기 때문입니다. 스토어 DB의
`apps.bundle_id`도 유니크 키입니다.

### 포털의 App ID는 와일드카드로 묶을 수 있다

조직의 개발자 계정에 App ID 엔트리가 쌓이는 것을 막기 위해 3단 정책을 씁니다.


| 앱 유형                                                                    | 포털 등록                                 | 비고                         |
| ----------------------------------------------------------------------- | ------------------------------------- | -------------------------- |
| 대부분의 내부 앱                                                               | **등록 없음**                             | 번들 ID만 고유하게. 서명 + 공증만으로 배포 |
| 프로필은 필요하나 특수 capability 없음                                              | **와일드카드 App ID 1개 공유** (`<prefix>.*`) | 포털에 엔트리 하나만 유지             |
| Push / iCloud / App Groups / Sign in with Apple / Associated Domains 사용 | explicit App ID 개별 등록                 | 와일드카드로 커버 불가능              |


스토어가 프로필을 발급할 때는 앱마다 explicit App ID 를 씁니다. 실제로 프로필이 필요한
앱은 거의 다 capability 가 필요한데, 와일드카드에는 그것을 켤 수 없어서입니다
([ADR-0085](adr/0085-store-issues-provisioning-profiles.md)). 가운데 칸의 와일드카드는
사람이 직접 프로필을 만들 때를 위해 남아 있습니다.

### 스토어가 ID 대장 역할을 한다

번들 ID 프리픽스는 서버 설정값 `BUNDLE_ID_PREFIX`로 둡니다. 스토어는 앱 등록 시
프리픽스 준수와 중복 여부를 검증하고, 등록된 번들 ID 목록을 웹 콘솔에서 조회할 수
있게 합니다. 포털의 엔트리는 최소로 유지하면서 실제 ID 관리 책임은 스토어가 가져갑니다.

---

## 4. 아키텍처

```mermaid
flowchart LR
    dev["개발자<br/>웹 콘솔"]
    worker["서명 워커 (macOS)<br/>codesign · notarytool<br/>서명 키는 이 머신에만"]
    user["사용자<br/>스토어 앱"]

    subgraph host["서버 (Docker)"]
        direction TB
        api["Vapor API<br/>+ 웹 콘솔"]
        db[("PostgreSQL")]
        s3[("S3 호환<br/>스토리지")]
        api --- db
        api --- s3
    end

    dev -->|앱 등록 · 버전 생성| api
    worker -->|잡 폴링 · 아웃바운드만| api
    user -->|브랜딩 · 로그인 · 탐색| api

    dev ==>|① 미서명 빌드| s3
    s3 ==>|② 미서명 아티팩트| worker
    worker ==>|③ 서명·공증 완료본| s3
    s3 ==>|④ 앱 다운로드| user
```

**굵은 화살표는 바이너리**입니다. presigned URL로 스토리지와 직접 오가므로 서버를
통과하지 않습니다. 번호는 빌드 하나가 개발자에서 사용자에게 닿기까지의 순서입니다.

그래서 **스토리지 주소는 둘입니다.** 서버가 붙는 주소와, 클라이언트에게 내주는 주소가
같으리라는 보장이 없습니다. presigned URL의 서명은 호스트를 포함해서 계산되므로 서명은
클라이언트가 실제로 붙을 주소에 대해 이뤄져야 합니다
([ADR-0024](adr/0024-storage-prefix-endpoints-credentials.md)).

**얇은 화살표는 API 호출**이고, 화살표 방향이 곧 연결을 시작하는 쪽입니다.
워커에서 서버로만 향한다는 점이 중요합니다. 서명 키를 보관한 머신에 인바운드
포트를 열지 않습니다.

스토어 앱은 붙을 서버 주소를 `Info.plist`에 박고 나갑니다. 값은 조립할 때 들어오고
소스에는 없습니다([ADR-0044](adr/0044-store-app-knows-its-server.md)). 주소 없이 만든
빌드는 최초 실행 시 사람에게 묻습니다. 어느 쪽이든 브랜딩과 인증 설정은
`/api/v1/meta`로 받아옵니다.

### 서명 워커가 pull 방식인 이유

워커는 서버로 **나가는 방향으로만** 통신합니다(long-poll). 서명 키를 보관한 머신에
외부에서 들어오는 포트를 열 필요가 없습니다. 서버를 컨테이너 플랫폼에 두고 워커만
격리된 물리 머신에 두는 구성이 자연스럽게 나옵니다.

대안으로 서명 머신에 서버 전체를 올리는 방법도 있었지만, 서비스 가용성이 빌드 머신에
묶이고 macOS에서의 서버 운영 부담이 커지며, 셀프호스팅 진입장벽이 생겨서 택하지
않았습니다. 바이너리 왕복 전송 비용은 공증 대기 시간(수 분)에 비하면 무시할 수준입니다.

### 조직 중립성 원칙

이 프로젝트는 오픈소스 공개를 전제로 합니다.

- 애플리케이션 코드는 표준 인터페이스만 압니다: PostgreSQL URL, S3 호환 엔드포인트,
SMTP, Slack Webhook URL. 전부 환경변수 주입
- 스토리지는 버킷 하나를 통째로 쓴다고 가정하지 않습니다. 버킷 안의 프리픽스 하나만
소유하는 배포도, 액세스 키 없이 인스턴스에 붙은 역할로 인증하는 배포도 설정으로
받습니다 ([ADR-0024](adr/0024-storage-prefix-endpoints-credentials.md))
- 특정 조직의 이름, 내부 호스트, 실제 계정 주소가 코드에 등장하지 않습니다
- 스토어 이름/로고/색상/허용 도메인은 서버가 `GET /api/v1/meta`로 내려줍니다.
클라이언트 바이너리에는 조직 고유값이 들어가지 않습니다
- 조직별 배포 매니페스트(플랫폼 설정, 시크릿, 도메인)는 이 레포 밖에 둡니다
- `scripts/check-denylist.sh`가 CI에서 이 원칙을 강제합니다

### 레포 구조

```
alley-store/
├── Package.swift
├── Sources/
│   ├── AlleyShared/       # DTO, API 경로, 앱 목록 규칙 (서버·워커·앱 공유, 외부 의존 없음)
│   ├── AlleyProcess/      # 외부 명령 실행 (워커·앱이 codesign 등을 부른다)
│   ├── AlleyServer/       # Vapor API 서버 + 웹 콘솔
│   ├── AlleyWorkerCore/   # 서명 워커의 동작
│   ├── AlleyWorker/       # 워커 실행 파일
│   ├── AlleyStoreCore/    # SwiftUI 스토어 앱 (macOS 전용)
│   ├── AlleyStore/        # 앱 실행 파일
│   ├── AlleyCLICore/      # CI 에서 버전을 올리는 alley 명령
│   └── AlleyCLI/          # CLI 실행 파일
├── Tests/
├── Resources/Views/       # 웹 콘솔 Leaf 템플릿
├── Public/                # 웹 콘솔 정적 파일 (CSS, 업로드 스크립트)
├── scripts/               # 워커·앱 번들 조립과 설치, 금칙어·자격증명 검사
├── docker-compose.yml          # 발행된 이미지를 받아 띄운다
├── docker-compose.override.yml # 로컬에서는 소스로 빌드한다 (ADR-0021)
├── Dockerfile
└── docs/
```

실행 파일 타깃(`AlleyWorker`, `AlleyStore`)은 진입점 한 줄만 갖고 나머지는 라이브러리
타깃에 둡니다. 테스트가 `main.swift` 를 가진 타깃을 그대로 임포트할 수 없기 때문입니다.
스토어 앱 타깃은 `#if os(macOS)` 로 감싸서 리눅스에서는 아예 만들어지지 않습니다.

`AlleyShared`는 Vapor를 포함해 어떤 외부 프레임워크에도 의존하지 않습니다.
SwiftUI 스토어 앱이 그대로 임포트해야 하기 때문입니다. HTTP 직렬화 능력은
서버 쪽에서 덧붙입니다.

웹 콘솔은 MVP에서 Vapor + Leaf 서버 렌더링에 최소한의 JS로 갑니다. 스크립트를 쓰는
자리는 두 갈래로 나뉩니다([ADR-0030](adr/0030-read-bundle-info-in-browser.md)).

- **없으면 안 되는 곳**: 버전 업로드. 브라우저가 스토리지로 직접 올리고 진행률을
  보여줘야 합니다([ADR-0012](adr/0012-browser-upload-script.md))
- **없어도 되는 곳**: 새 앱 등록과 버전 업로드의 자동 채우기. 고른 zip 의
  `Info.plist` 를 읽어 입력칸을 채우기만 합니다. 스크립트가 없으면 사람이 적으면
  되고, 그때는 그 칸 자체를 감춥니다

화면이 복잡해지면(통계, 피드백 대시보드) 그때 SPA 전환을 검토합니다.

스토어 앱은 Xcode 프로젝트 없이 SwiftPM 타깃과 번들 조립 스크립트로 만듭니다
([ADR-0014](adr/0014-store-app-without-xcode-project.md)).

---

## 5. 핵심 설계

### 5.1 인증

- 표준 OIDC Authorization Code 플로우. 서버가 콜백을 받아 자체 세션 토큰(JWT) 발급
- **공급자는 조직이 정합니다** (ADR-0047). `OIDC_ISSUER` 하나만 주면 나머지 주소는
서버가 `{issuer}/.well-known/openid-configuration` 에서 읽어옵니다. Google Workspace,
Microsoft Entra ID, Okta, Keycloak 이 같은 길로 지나갑니다. 비워두면 Google 입니다
- ID 토큰은 공급자의 JWKS 로 서명을 검증하고 `iss` 와 `aud` 를 확인합니다
- 이메일 도메인을 **서버 측에서** 허용 도메인 설정과 대조합니다. 클라이언트 검증만으로는
우회할 수 있으므로 반드시 서버에서 봅니다. `email_verified`도 확인합니다.
Google 에서는 `hd`(hosted domain) claim 까지 함께 봅니다. 그 claim 은 Google 고유라
다른 공급자에서는 이메일 도메인만 남습니다
- 사용자 식별자는 `issuer` + `sub` 입니다. `sub` 는 공급자 안에서만 유일합니다
- 스토어 앱은 기본 브라우저로 같은 서버 플로우를 태우고, 커스텀 URL 스킴으로 돌아오는
일회용 코드를 Apple Event 로 받습니다 ([ADR-0068](adr/0068-store-app-signs-in-through-the-default-browser.md)).
그 URL 은 같은 스킴을 등록한 다른 앱도 받을 수 있어서 PKCE(S256)로 코드를 로그인을
시작한 앱에 묶습니다
- 스토어 앱은 세션 토큰 수명의 절반이 지나면 `POST /api/v1/auth/token/renew` 로 새 토큰을
받습니다. 갱신한 토큰도 처음 로그인한 때(`auth_time`)로부터 90일을 넘겨 살지 않습니다.
웹 콘솔 쿠키는 갱신하지 않습니다 ([ADR-0069](adr/0069-store-app-renews-its-session-token.md))
- 역할: `admin` / `developer` / `user`
  - 최초 로그인 시 기본 `user`
  - 서버 설정의 초기 관리자 목록에 있으면 `admin`
  - `admin`이 웹 콘솔에서 `developer`로 승격
- **사람 토큰으로도 붙습니다** ([ADR-0060](adr/0060-mcp-connects-as-a-person.md)).
`alleyu_` 로 시작하는 값이고, 인증에 성공하면 그 사람으로 로그인시킵니다. 그 사람이
**부를 수 있는 경로는 목록으로 정해져 있습니다**(`UserTokenScope`). 거기 없으면 그
사람이 화면에서 할 수 있는 일이어도 되지 않습니다. 90일이면 만료되고, 계정을 탈퇴 처리하면
함께 폐기됩니다
- **나간 사람은 지우지 않고 탈퇴 처리합니다**
([ADR-0061](adr/0061-leavers-are-cut-off-not-deleted.md)). `users.deactivated_at` 만
남기고 행은 그대로 둡니다. 누가 올렸고 누가 받아갔는지가 이 행을 가리키기 때문입니다.
로그인과 세션 양쪽이 막히고, 맡던 앱은 함께 맡던 사람 중 가장 먼저 들어온 사람에게
이전됩니다
- **본인도 나갈 수 있습니다**
([ADR-0063](adr/0063-leaving-is-something-you-can-do-yourself.md)). 끝 상태는 같지만,
맡고 있는 앱을 **하나도 빠짐없이 지목해 이전한 뒤에만** 됩니다. 누가 이어받을지 아는
사람이 그 자리에 있기 때문입니다. 마지막 관리자는 나갈 수 없습니다
- 다운로드 API도 인증 필수. 누가 언제 무슨 버전을 받았는지 기록합니다
- 예외는 스토어 앱 자신을 받는 `/get` 하나입니다. 스토어 앱이 없는 사람에게 로그인을
  먼저 요구하면 순서가 막힙니다. 받아간 사실은 익명으로 남습니다
  ([ADR-0049](adr/0049-public-store-app-download-page.md))

#### 브라우저 쪽 방어

웹 콘솔은 쿠키로 인증합니다. 브라우저가 쿠키를 알아서 붙여주기 때문에, 로그인한
사용자를 시켜 우리 서버에 요청을 보내게 만드는 공격이 성립합니다. 두 겹으로 막습니다.

- **다른 사이트가 보낸 요청**은 `OriginCheckMiddleware`가 `Origin`을 보고 거절합니다
  (ADR-0010 후속). 쿠키로 인증된 상태 변경 요청만 검사합니다
- **다른 사이트가 우리 화면을 iframe으로 덮는 것**은 위 검사로 막히지 않습니다.
  그때 `Origin`은 우리 것이라 통과합니다. `Content-Security-Policy`의
  `frame-ancestors 'none'`이 그 문을 닫습니다
  ([ADR-0026](adr/0026-security-headers.md))

보안 헤더는 미들웨어 스택의 가장 바깥에서 모든 응답에 붙습니다. 오류 처리가
만들어낸 404 화면에도 붙어야 하기 때문입니다.

배포 설정이 이 방어를 무르게 만드는 자리가 있습니다. 세션 쿠키의 `Secure`가
`PUBLIC_BASE_URL`의 스킴으로 정해집니다. 그래서 기동 시점에 그 값과 `JWT_SECRET`
길이를 검사하고, 어긋나면 뜨지 않습니다 ([ADR-0027](adr/0027-fail-fast-on-unsafe-config.md)).

### 5.2 데이터 모델


| 테이블              | 주요 필드                                                      |
| ---------------- | ---------------------------------------------------------- |
| `users`          | google_sub, email, name, avatar_url, role, deactivated_at  |
| `store_settings` | 스토어 이름, 로고, 강조색, 허용 도메인, 번들 ID 프리픽스, 멤버십 만료일 (singleton, [ADR-0011](adr/0011-store-settings-in-database.md)) |
| `branding_assets` | 종류(파비콘·로고·앱 아이콘), 스토리지 키, 크기 ([ADR-0045](adr/0045-branding-assets-in-storage.md)) |
| `store_app_settings` | 스토어 앱의 번들 ID·이름·URL 스킴·베이스 번들 (singleton, [ADR-0046](adr/0046-server-assembles-store-app.md)) |
| `apps`           | bundle_id, 이름, 아이콘, 설명, 분류(`AppCategory` 8개 중 하나, [ADR-0070](adr/0070-app-categories-are-a-fixed-list.md)), 태그(검색용, 10개·20자까지), 스크린샷 키(5장까지, [ADR-0071](adr/0071-app-screenshots-need-sign-in.md)), 동영상 키(하나, [ADR-0079](adr/0079-app-video-goes-through-a-presigned-redirect.md)), owner_id |
| `app_members`    | app_id, user_id (앱별 업로드 권한)                                |
| `versions`       | app_id, short_version, build_number, 릴리즈 노트, min_macos, 상태, entitlements ([ADR-0020](adr/0020-uploader-provides-entitlements.md)) |
| `artifacts`      | version_id, kind(unsigned/signed), s3_key, sha256, size    |
| `signing_jobs`   | version_id, 상태, worker_id, 로그, 시도 횟수                       |
| `workers`        | 이름, 토큰 해시, 마지막 폴링 시각                                       |
| `downloads`      | user_id(익명이면 비어 있음), version_id, 신규 설치/업데이트([ADR-0086](adr/0086-split-downloads-into-installs-and-updates-by-person.md)), timestamp |
| `deploy_tokens`  | app_id, 이름, 토큰 해시 (CI 업로드용, ADR-0015)                     |
| `feed_tokens`    | app_id, 이름, 토큰 해시 (Sparkle 피드용, ADR-0017)                 |
| `user_tokens`    | user_id, 이름, 토큰 해시, 만료 (에이전트용, [ADR-0060](adr/0060-mcp-connects-as-a-person.md)) |
| `feedback`       | app_id, version_id, user_id, 별점(새로 남길 때 필수), 글, 스크린샷, 익명 여부 |
| `notification_targets` | app_id(nullable), 종류, 이름, 엔드포인트                     |
| `expiry_notices` | 만료 감시 대상, 알릴 때 본 만료 시각, 마지막으로 알린 단계 ([ADR-0084](adr/0084-watch-expiry-in-stages-and-ask-for-the-membership-date.md)) |
| `expiry_source_failures` | 만료 정보를 못 읽은 곳, 실패가 시작된 때, 알린 때 (ADR-0084) |
| `store_clients` | 스토어 앱 기기 ID(랜덤 UUID), 마지막 사람, 빌드, macOS, 처음·마지막 본 때, 창·백그라운드·로그인·로그아웃 마지막 시각 ([ADR-0089](adr/0089-store-app-usage-metrics-on-own-server.md)) |
| `store_client_days` | 기기·날(서버 시간대)마다 사람, 창을 열었나, 백그라운드만 돌았나, 로그인·로그아웃 상태였나 (ADR-0089) |
| `store_client_events` | 기기, 사람(로그인했으면), 종류(알림 표시·탭, 앱 상세 열기, 로그인), 알림 갈래, 앱, 시각 (ADR-0089) |


버전 상태 머신:

```mermaid
stateDiagram-v2
    direction LR
    [*] --> draft
    draft --> uploaded: 바이너리 업로드
    uploaded --> signing: 워커가 서명 대행
    signing --> notarizing
    notarizing --> ready
    ready --> released: 출시
    released --> ready: 출시 취소

    draft --> failed
    uploaded --> failed
    signing --> failed
    notarizing --> failed
    ready --> failed
    failed --> uploaded: 재시도
```

**모든 업로드가 워커를 지납니다.** 이미 서명·공증을 마친 번들이어도 그렇습니다.
워커가 번들을 열어보고 서명이 다 됐다고 판정하면 서명·공증만 건너뛰고, 상태는
같은 길을 지납니다 ([ADR-0035](adr/0035-worker-decides-signing-state.md)).
실패하면 업로드된 바이너리부터 다시 시작합니다.

전이 규칙은 `VersionState.allowedNextStates`에 박아두어 단계를 건너뛰는 경로를
타입 수준에서 막습니다. 위 그림과 코드가 어긋나면 코드가 기준입니다.

`draft`에서 아무 데도 가지 못한 버전은 서버가 지웁니다. 업로드를 시작만 하고 완료를
알리지 않으면 행과 오브젝트가 계속 쌓이기 때문입니다. 보관 기간과 그 대가는
[ADR-0019](adr/0019-abandoned-draft-cleanup.md)에 있습니다.

### 5.3 서명 워커

- 서명·공증된 `.app` 번들 + `launchd` LaunchAgent. 설치 스크립트 제공. 번들을 한 번
  만들어 여러 워커 맥에 나눠주므로 워커 맥에는 소스도 Swift 툴체인도 필요 없습니다.
  조립·서명 경로는 스토어 앱과 공통이고(`scripts/lib/bundle.sh`), UI 가 없는데도 번들로
  만드는 것은 공증 티켓을 스테이플할 자리가 필요해서입니다
  ([ADR-0022](adr/0022-worker-as-signed-app-bundle.md))
- 워커가 서버로 long-poll (`GET /api/v1/worker/jobs/next`). 인바운드 포트 불필요
- 워커 등록: 관리자가 웹 콘솔에서 토큰 발급 → 워커 설정에 기입
- 잡 처리 순서:
  1. 잡 클레임 → presigned URL로 미서명 아티팩트 다운로드
  2. 지시서에 스토어가 발급한 프로필이 있으면 번들에 넣는다 (있던 것은 덮어쓴다)
  3. entitlements 검사 (restricted 항목이 있는데 프로필이 없거나 그 권한을 허용하지
   않으면 여기서 실패. Developer ID 로 못 쓰는 권한이거나 Electron 인데 JIT 권한이
   없어도 여기서 실패)
  4. `codesign --force --options runtime --sign "..."` (내부 프레임워크·헬퍼 포함
   inside-out 서명)
  5. 번들 안의 Mach-O 를 훑어 재서명되지 않은 것이 남았는지 따로 센다.
   `codesign --verify --deep --strict` 는 프레임워크 안의 dylib 이 링커가 붙인
   ad-hoc 서명 그대로 남아 있어도 통과시킨다
  6. `xcrun notarytool submit --wait`
  7. `xcrun stapler staple`
  8. 결과물을 presigned URL로 업로드, 상태·로그 보고

#### 서명할 때 붙이는 entitlements

Hardened Runtime은 공증 요건이라 언제나 켭니다. 그런데 그 아래에서 앱이 무엇을 할 수
있는지는 entitlements가 정합니다. 붙일 것을 어디서 얻는지는 두 갈래입니다.

- **업로더가 준 것이 있으면 그것을 씁니다.** 미서명 업로드에는 읽어낼 기존 서명이 없어서
워커가 짐작할 방법이 없습니다. 앱이 무슨 권한을 쓰는지는 그 앱을 만든 사람만 압니다
([ADR-0020](adr/0020-uploader-provides-entitlements.md))
- **없으면 각 대상의 기존 서명에서 읽어 다시 붙입니다.** 서명된 앱을 재서명하는 경우가
여기 해당합니다. `codesign`은 재서명할 때 이전 권한을 물려주지 않습니다

업로더가 준 plist는 `.app` 번들에만 붙입니다. 메인 앱과 그 안의 헬퍼 `.app`이 여기
해당합니다. 프레임워크와 dylib, 홀로 놓인 헬퍼 실행 파일에는 붙이지 않습니다.
`--entitlements`는 번들의 주 실행 파일에 쓰는 것입니다.

프로필을 쓰는 앱이면 두 가지를 더 손봅니다
([ADR-0085](adr/0085-store-issues-provisioning-profiles.md)). 바깥 `.app` 의
`com.apple.application-identifier` 와 `com.apple.developer.team-identifier` 를 프로필
값으로 맞춥니다. 없으면 채우고, 다른 팀의 값이 남아 있으면 덮어씁니다. macOS 는 이 값으로
프로필이 이 앱 것인지 확인합니다. 헬퍼
`.app` 에 업로더 plist 를 붙일 때는, 헬퍼에 자기 프로필이 없으면 프로필이 필요한 권한을
뺍니다. 그대로 두면 헬퍼가 뜨자마자 죽습니다.

Electron 앱은 `com.apple.security.cs.allow-jit` 없이 Hardened Runtime 아래에서 V8을
띄우면 실행되자마자 죽습니다. **그 상태로도 공증은 통과합니다.** 그래서 번들에 Electron
Framework가 있는데 이 권한이 없으면 서명하기 전에 실패시킵니다. 이 검사는 Electron만
알고 다른 JIT 런타임은 잡지 못합니다. 그 한계는 ADR-0020에 적었습니다.
- 공증 자격증명은 환경변수가 아니라 `notarytool` 키체인 프로필 방식을 씁니다.
자격증명이 프로세스 환경에 노출되지 않습니다
- `alley-worker preflight`로 설치 직후 환경을 점검합니다. 잡을 받은 뒤에 환경 문제를
발견하면 원인 파악이 번거롭기 때문입니다
- 워커를 여러 대 등록할 수 있게 설계합니다. 큐가 서버에 있으므로 워커가 죽어도
복구 시 이어서 처리합니다
- 워커가 잡을 가져간 채로 죽으면 서버가 그 잡을 큐로 되돌립니다. 하트비트가 끊긴
`running` 잡을 주기적으로 훑고, 시도 상한을 넘기면 실패로 확정합니다
([ADR-0018](adr/0018-stalled-signing-job-recovery.md))

#### 실패를 갈래로 나눈다

워커는 실패를 보고할 때 문자열만이 아니라 갈래(`SigningFailureCode`)를 함께 보냅니다.
**다시 해도 소용없는 것과 다시 해볼 만한 것을 서버가 구분할 수 있어야** 하기
때문입니다. 인증서 만료는 세 번을 더 해도 같은 결과이고, 네트워크가 한 번 끊긴 것은
다시 하면 됩니다 ([ADR-0023](adr/0023-signing-failure-codes.md)).

- 재시도 여부의 판단은 코드 자신이 갖습니다(`isRetriable`). 서버가 문자열을 다시
해석하는 자리는 없습니다
- 갈래는 워커가 오류 타입에서 뽑습니다. `codesign` 과 `notarytool` 의 출력을 보는 곳이
두 군데 있는데, 종료 코드로는 나눌 수 없어서 그렇습니다. Apple 이 문구를 바꾸면
그 두 곳은 조용히 틀립니다
- **분류하지 못한 실패(`unknown`)는 재시도하지 않습니다.** 잘못된 재시도는 같은 버전을
공증에 두 번 올리고, 자동으로 넘어가면 분류를 늘려야 한다는 신호가 묻힙니다
- 워커가 죽어 아무것도 보고하지 못한 잡은 갈래가 **없습니다.** 그 경우는 예전처럼 시도
상한만 봅니다. "갈래가 없다"와 "분류하지 못했다"는 다릅니다

잡 로그는 덮어쓰지 않고 단계마다 쌓습니다. 실패 원인을 찾을 때 필요한 것은 실패
메시지 자체보다 그 직전 단계가 무엇을 하고 있었는가입니다. 상한은 16KB 이고 넘으면
앞을 버립니다. 원인은 대개 끝에 있습니다.

화면에는 코드 대신 무엇을 해야 하는지를 한국어로 씁니다(`SigningFailureGuidance`).
코드는 지원 문의에 적을 수 있도록 문장 옆에 작게 둡니다.

### 5.4 스토어 앱

- 최초 실행: 번들에 박힌 주소로 연결 → `/api/v1/meta`로 브랜딩·인증 설정 수신
  ([ADR-0044](adr/0044-store-app-knows-its-server.md))
- 주소 없이 만든 빌드만 주소를 입력받습니다. 개발과 셀프호스팅 시연이 그 빌드를 씁니다
- 로그인 → 앱 목록/검색/상세 → presigned URL 다운로드 → 설치
- **서버에 닿지 못한 실패는 얼럿이 아니라 창 위쪽 배너로 알립니다**
  ([ADR-0078](adr/0078-connection-failures-show-as-a-banner.md)). 끊긴 배너는 다시 붙을
  때까지 남고 "다시 시도" 를 두며, 그 사이 스스로 다시 붙어봅니다. 다시 붙으면 초록
  배너를 3초 띄웁니다. 서버가 답을 준 실패(4xx·5xx)는 그대로 얼럿입니다. 업데이트
  배너와 같은 모양(`NoticeBanner`)을 쓰고 색 아이콘과 왼쪽 띠로 구분합니다
- 목록의 검색·정렬·분류 거르기는 웹 콘솔 `/apps` 와 **같은 코드**입니다
  (`AlleyShared` 의 `CatalogFilter`). 조건이 같으면 두 곳의 순서가 같습니다. 웹은
  서버가 거르고 늘어놓는 GET 폼이라 조건이 주소(`?q=&sort=&category=`)에 남고,
  쿠키로 따로 기억하지 않습니다. 스토어 앱은 고른 정렬을 기기에 기억합니다
- 스토어 앱 자체의 첫 배포는 웹에서 직접 다운로드합니다 (부트스트랩). 자리가 둘입니다
  ([ADR-0049](adr/0049-public-store-app-download-page.md))
  - `/get` — 로그인 없이 받는 공개 페이지. 받는 사람에게 알려줄 주소입니다
  - `/apps` 맨 위 안내 줄 — 앱을 올리는 사람이 콘솔 안에서 보는 자리입니다
- **앱마다 공유 주소 `/a/<앱 ID>` 가 있습니다**
  ([ADR-0072](adr/0072-share-apps-through-a-web-page-and-the-custom-scheme.md)).
  로그인 없이 열리는 웹 페이지이고, 출시된 앱만 이름·소개·아이콘을 보여줍니다. 페이지가
  커스텀 스킴 `<scheme>://apps/<앱 ID>` 로 스토어 앱을 부르고, 스토어 앱은 그 앱 상세를
  엽니다. 로그인 전에 받은 링크는 로그인한 뒤에 엽니다. 스토어 앱이 없으면 페이지가
  `/get` 을 앞세웁니다. 유니버설 링크는 프로비저닝 프로필이 있어야 해서 쓰지 않습니다.
  앱을 올리는 사람은 주로 웹 콘솔을 보므로, 콘솔이 출시 직후 이 주소를 한 번 크게 건네고
  앱 상세에도 늘 둡니다. API 와 MCP 의 출시 응답에도 실립니다 (이슈 #64)
- **스토어 앱만 dmg 로도 나갑니다** ([ADR-0050](adr/0050-store-app-ships-as-a-disk-image.md)).
  사람이 손으로 옮기는 것은 이것뿐이고, dmg 안의 Applications 별칭이 그 일을 드래그
  한 번으로 만듭니다. 다른 앱은 스토어 앱이 `/Applications` 에 직접 넣으므로 필요
  없습니다. 서버는 리눅스라 dmg 를 만들지 못해서 워커가 만듭니다

**웹 다운로드는 스토어 앱에만 엽니다.** 다른 앱에 열면 스토어 앱이 하는 검증을
건너뛰는 기본 경로가 됩니다. 그중 "이미 깔린 같은 앱과 서명한 팀이 같은가" 는 로컬에
무엇이 깔렸는지 알아야만 판단할 수 있어서 브라우저에서는 재현할 수 없습니다. 예외는
올릴 권한이 있는 사람입니다. 그 사람들은 어차피 올린 파일을 갖고 있고 서명 결과를
확인할 이유가 있습니다.

#### 스토어 앱은 서버가 조립한다

조직마다 다른 것(이름, 번들 ID, URL 스킴, 아이콘)을 **관리 화면에서 정하고 서버가
번들에 넣습니다** ([ADR-0046](adr/0046-server-assembles-store-app.md)).

```mermaid
flowchart LR
    ci["CI<br/>브랜딩 없는 미서명 번들"]
    admin["관리 &gt; 스토어 앱<br/>이름 · 아이콘 · 버전"]
    server["서버<br/>Info.plist · AppIcon.icns<br/>이름 갈아끼우기"]
    worker["서명 워커<br/>codesign · notarytool"]
    store["스토어에 출시"]

    ci -->|베이스 번들 zip| admin
    admin --> server
    server -->|버전 + 서명 잡| worker
    worker --> store
```

서버가 맥이 아닌데도 할 수 있는 것은 **바꿀 것이 전부 파일 몇 개**여서입니다. 압축을
풀지 않고, 손대지 않는 항목은 압축된 바이트 그대로 옮깁니다. 워커는 이것이 스토어
앱인지 모르고 다른 앱과 같게 처리합니다.

빌드 번호는 서버가 정해 번들의 `CFBundleVersion` 과 스토어의 빌드 번호에 **같은 값**을
씁니다. 정하는 곳이 둘이면 설치된 앱이 자기를 최신이라고 말합니다.

**실행 파일 이름은 ASCII 로 만듭니다.** 비ASCII 문자가 들어가면
`codesign --verify --deep --strict` 가 번들을 거절하는데, 그 실패는 서명이 끝난 뒤에
`a sealed resource is missing or invalid` 한 줄로만 나옵니다. `.app` 폴더 이름과 화면에
보이는 이름은 적은 그대로 둡니다.

#### 샌드박스를 쓰지 않는다

스토어 앱은 App Sandbox 없이, Hardened Runtime만 켜서 배포합니다.

이 앱이 하는 일은 `/Applications`에 앱을 쓰고, 업데이트할 때 실행 중인 대상 앱에
종료를 요청하는 것입니다. 샌드박스는 정확히 그 둘을 막습니다. 우회하려면 사용자가
매번 설치 위치를 직접 고르거나 별도 권한 헬퍼를 두어야 하는데, 보안은 늘지 않고
사용성만 나빠집니다. Developer ID 배포는 샌드박스를 요구하지도 않습니다.

대신 다음으로 방어합니다.

- **Hardened Runtime** (공증 요건이기도 합니다)
- **설치 전 서명 검증**: 내려받은 앱을 `codesign --verify --deep --strict`로 확인하고
Team ID가 기대값과 같은지 대조합니다. 서버가 침해되어 다른 바이너리를 내려줘도
클라이언트에서 걸립니다. 스토어 앱을 샌드박싱하는 것보다 이쪽이 실질적입니다
- **SHA-256 대조**: 서버가 알려준 해시와 내려받은 파일을 대조합니다
- **quarantine 속성 유지**: 첫 실행 시 macOS 표준 Gatekeeper 검증을 그대로 태웁니다

#### 설치 위치

`/Applications`가 기본입니다. 관리자 계정이면 그대로 쓰고, 쓰기 권한이 없으면
`~/Applications`로 폴백합니다. 폴백했다는 사실을 사용자에게 알립니다.

### 5.5 앱 업데이트

업데이트 경로를 두 갈래로 지원합니다. 스토어 앱이 관리하는 경로가 기본이고,
개별 앱이 스스로 업데이트하고 싶으면 Sparkle을 붙일 수 있습니다.

#### 왜 두 갈래인가

스토어 앱만으로 가면 스토어 앱이 안 떠 있는 동안에는 업데이트가 안 됩니다.
Sparkle만으로 가면 모든 앱에 SDK를 통합해야 하고, 통합하지 않은 앱은 영영
업데이트되지 않습니다. 둘 다 열어두면 앱 개발자가 상황에 맞게 고를 수 있고,
이미 Sparkle을 쓰던 앱은 서버 URL만 바꿔서 그대로 흡수됩니다.

appcast는 XML 엔드포인트 하나라 구현 비용이 거의 없습니다.

#### 경로 A: 스토어 앱이 관리

설치된 앱 탐지:

1. `/Applications`와 `~/Applications`를 스캔해 각 번들의 `CFBundleIdentifier`와
 `CFBundleVersion`을 읽습니다
2. 스토어에 등록된 번들 ID와 대조해 설치 여부와 버전을 판단합니다. 견주는 값은
 스토어의 빌드 번호가 아니라 **워커가 서명하며 읽어둔 번들의 `CFBundleVersion`** 입니다.
 스토어의 빌드 번호는 스토어가 매기는 정수라 번들 값과 같다는 보장이 없습니다
 ([ADR-0066](adr/0066-compare-installed-apps-by-bundle-version.md))
3. 사용자가 다른 위치에 설치한 앱은 `NSWorkspace.urlForApplication(withBundleIdentifier:)`로
 보완 조회합니다. 그래도 못 찾으면 미설치로 간주하고, 설치를 시도할 때 중복이
 감지되면 사용자에게 알립니다

교체 절차:

1. 새 버전을 받아 서명·해시를 검증합니다 (5.4의 설치 전 검증과 동일)
2. 대상 앱이 실행 중이면 사용자에게 알리고 동의를 받은 뒤
 `NSRunningApplication.terminate()`로 정상 종료를 요청합니다. 응답이 없으면
 강제 종료하지 않고 "나중에 업데이트"로 미룹니다. 저장하지 않은 작업을
 날리는 것보다 업데이트가 늦는 편이 낫습니다
3. 기존 번들을 휴지통으로 옮기고 새 번들을 같은 위치에 놓습니다.
 교체 중 실패하면 옮겨둔 기존 번들을 되돌립니다
4. 업데이트 전에 실행 중이었다면 다시 실행합니다

**앱 자동 업데이트는 스토어 앱 설정 창에서 사람마다 고릅니다**
([ADR-0073](adr/0073-store-app-updates-apps-without-asking.md)). 기본은 켜짐이고, 30분
주기 확인과 "스토어 업데이트 확인"(⌘R) 때 돕니다. 묻지 않고 받는 것은 **업데이트 있음**
상태이면서 **실행 중이 아닌** 앱뿐입니다. 설치된 것이 더 새것이거나 버전을 알 수 없는 앱은
사람이 누를 때처럼 묻는 쪽으로 남깁니다. 스토어 앱 자신의 자동 업데이트는 끌 수 없습니다.

실행 중이라 건너뛴 앱은 스토어 앱이 앞에 나와 있을 때 얼럿 하나로 **종료하고 업데이트**할지
묻습니다. 위 교체 절차를 따르되 버전마다 한 번만 묻고, "나중에" 를 누른 버전은 목록의 버튼으로
남깁니다 ([ADR-0074](adr/0074-ask-once-to-quit-and-update-running-apps.md)).

**스토어 앱이 꺼져 있어도 4시간마다 업데이트를 확인해 알림으로 알립니다**
([ADR-0080](adr/0080-store-app-checks-updates-through-a-bundled-launch-agent.md)). 번들 안의
LaunchAgent(`Contents/Library/LaunchAgents/update-check.plist`)를 스토어 앱이 로그인한 뒤
`SMAppService` 로 등록하고, launchd 가 같은 실행 파일을 `--check-updates` 로 띄웁니다. 그
실행은 창 없이 목록을 읽어 설치한 앱의 업데이트를 한 통으로 묶어 알리고 끝납니다. 받지는
않습니다. 알림을 누르면 스토어 앱이 열리고 위 자동 업데이트가 그대로 돕니다. 이미 알린
버전만 남았으면 다시 알리지 않고, 스토어 앱이 떠 있거나 토큰이 없으면 조용히 건너뜁니다.

**같은 확인이 세션을 갱신하고, 로그인이 풀린 것과 새 앱도 알립니다**
([ADR-0088](adr/0088-store-app-renews-session-and-notifies-in-background.md)). 목록을 읽기 전에
수명의 절반이 지난 토큰을 창에서와 같은 규칙으로 갱신해 키체인에 넣습니다. 그래도 401 이면
토큰은 지우지 않고 "{스토어 이름} 로그인이 풀렸습니다" 를 그 토큰에 한 번만 알립니다. 스토어
이름은 스토어 앱이 `/meta` 를 받을 때 남겨 둔 값입니다. 새 앱은 처음 보는 출시 앱 가운데 이 맥에
깔리지 않은 것이고, 기억이 아예 없는 첫 확인에서는 알리지 않고 기억만 합니다. 목록 화면에 보인
앱도 본 것으로 칩니다. 새 앱 하나를 알린 알림을 누르면 그 앱 화면이 열립니다. 세 알림 모두 설정
창의 "새 앱 출시 및 앱 업데이트 알림" 으로 끕니다.

**스토어 앱은 기본으로 메뉴 막대에 상주합니다**
([ADR-0090](adr/0090-store-app-stays-in-menu-bar.md)). 설정 창의 "메뉴 막대에 두기" 를 켜 두면
창이 없는 동안 Dock 에서 빠지고(`.accessory`), "로그인 시 자동 실행" 도 켜 두면 맥에 로그인할 때
로그인 항목으로 떠서 창 없이 메뉴 막대에만 있습니다. "Dock에서 숨기기" 를 켜면 창이 있어도 Dock 에
보이지 않습니다. 뒤의 둘은 메뉴 막대에 둘 때만 쓸 수 있습니다
([ADR-0092](adr/0092-store-app-settings-window.md)). 로그인할 때 뜬 것은 로그인 항목 표시나 화면 로그인 뒤 3분 안에 뜬 것으로
압니다. 메뉴 막대 아이콘은 스토어 기본 아이콘을 단색으로 다시 그린 가게 모양이고, 관리자가 관리 >
스토어 앱에서 바꾸면 스토어 앱이 `/meta` 로 받아 다시 빌드하지 않아도 바뀝니다. 아이콘 옆에 업데이트와
새 앱 수를, 로그인이 풀렸으면 점 하나를 붙이고, Dock 아이콘에도 같은 수를 답니다. 패널과 배지의 새
앱은 모르는 앱에 출시 7일 안의 앱을 더한 것이라 창에서 한 번 본 새 앱도 7일 동안 남습니다. 패널에서
바로 업데이트하거나 새 앱을 설치하고, 줄을 누르면 창을 열어 그 앱 상세로 갑니다. 30분 주기
(목록, 세션 갱신, 자기 업데이트)는 창이 아니라 앱에 묶여서 창을 닫아 둔 채 떠 있어도 돕니다. 창이
없을 때 이 주기가 업데이트와 로그인 풀림을 위와 같은 기억으로 알리고, 새 앱은 패널에 남겨 두려고
알리지 않습니다. 새 앱을 본 것으로 치는 때도 **목록 화면이 앞에 있을 때**로 좁혔습니다. 창 없이
자기 업데이트하면 다시 뜰 때도 창 없이 뜨고, 메뉴 막대를 끄고 창도 닫아 두었으면 창을 열 때까지
미룹니다. 끄면 예전처럼 Dock 앱으로 돌아가고 로그인 항목도 내립니다.

#### 경로 B: Sparkle appcast

서버가 앱별로 appcast를 서빙합니다.

```
GET /api/v1/apps/:id/feed/:token/appcast.xml
```

앱에 Sparkle을 통합하고 이 URL을 `SUFeedURL`로 지정하면 스토어 앱 없이도 자체
업데이트가 됩니다. appcast에는 released 상태인 버전만 나갑니다.

인증이 문제가 됩니다. 다른 API는 전부 로그인을 요구하는데 Sparkle은 세션 토큰을
들고 있지 않습니다. appcast와 그 안의 다운로드 URL은 앱별 피드 토큰으로 인증합니다.
토큰은 웹 콘솔에서 앱 단위로 발급·회전할 수 있게 합니다. 사용자 단위 다운로드
이력이 남지 않는다는 한계가 있으므로, 이력이 중요한 앱은 경로 A를 씁니다.

토큰은 경로에 싣습니다. 질의 항목(`?token=...`)으로 받던 것을 옮겼습니다. 액세스
로그에 쿼리스트링을 남기는 환경이 흔하기 때문입니다
([ADR-0025](adr/0025-feed-token-in-path.md)). 옛 질의 형식도 당분간 받습니다.
이미 배포된 앱의 `SUFeedURL`이 그것으로 박혀 있을 수 있어서, 여기서 끊으면 그 앱들이
조용히 업데이트를 멈춥니다.

Sparkle은 내려받은 파일에 EdDSA 서명이 붙어 있어야 설치합니다. 그 서명은 서명 워커가
만듭니다. 서버가 키를 갖지 않는 이유는 코드 서명 키를 서버에 두지 않는 것과 같습니다
([ADR-0017](adr/0017-sparkle-feed-tokens.md)).

#### 스토어 앱 자신의 업데이트

**스토어 앱은 Sparkle을 쓰지 않습니다.** 처음에는 쓰려고 했지만, 만들고 보니 이미
갖춘 것으로 충분했습니다. 스토어 앱은 앱을 받아 해시·서명·공증·Team ID를 검증하고
`/Applications`에 놓는 코드를 이미 갖고 있습니다. Sparkle이 하는 일 중 남는 것은
"실행 중인 자기 자신을 교체하는 것" 하나뿐인데, 그것은 앱이 종료된 뒤 번들을 바꾸고
다시 띄우는 셸 스크립트 하나입니다.

프레임워크를 하나 얹으면 번들에 XPC 서비스가 따라 들어오고, 그것들을 조립
스크립트가 복사하고 서명해야 합니다([ADR-0014](adr/0014-store-app-without-xcode-project.md)의
대가가 여기서 드러납니다). 스크립트 한 장으로 끝나는 일에 그 비용을 치를 이유가
없다고 봤습니다.

다른 앱들이 쓸 appcast는 서버가 그대로 내줍니다. 스토어 앱을 거치고 싶지 않은 앱은
경로 B를 그대로 씁니다.

### 5.6 API 개요

```
GET   /health                          # 헬스체크
GET   /api/v1/meta                     # 브랜딩·인증 설정 (비인증)
GET   /a/:id                           # 앱 공유 페이지 (비인증, 출시된 앱만, ADR-0072)
GET   /auth/google, /auth/google/callback
POST  /api/v1/auth/token               # 앱용 토큰 교환
GET   /api/v1/me
GET   /api/v1/apps,  POST /api/v1/apps
GET   /api/v1/apps/:id,  PATCH /api/v1/apps/:id
POST  /api/v1/apps/:id/versions        # 버전 생성 + 업로드 URL 발급
                                       # entitlements plist 를 함께 받는다 (ADR-0020)
POST  /api/v1/versions/:id/complete    # 업로드 완료 통지 → 서명 잡 생성
POST  /api/v1/versions/:id/release    # announce: true 면 출시 소식도 올린다 (ADR-0075)
GET   /api/v1/versions/:id/download    # 인증 → 이력 기록 → presigned URL
GET   /api/v1/apps/:id/feed/:token/appcast.xml   # Sparkle 피드 (ADR-0025)
GET   /api/v1/apps/:id/appcast.xml?token=...     # 위의 옛 형식. 폐기 예정
GET   /api/v1/worker/jobs/next         # 워커 long-poll (워커 토큰 인증)
PATCH /api/v1/worker/jobs/:id          # 상태·로그 보고
POST  /api/v1/admin/workers            # 워커 등록 토큰 발급
POST  /api/v1/apps/:id/deploy-tokens   # CI 배포 토큰 발급 (ADR-0015)
POST  /api/v1/apps/:id/feed-tokens     # Sparkle 피드 토큰 발급 (ADR-0017)
GET   /api/v1/deploy/app               # 배포 토큰이 자기 앱을 확인
GET   /api/v1/versions/:id/signing     # 서명 상태·실패 갈래·할 일 (ADR-0060)
GET   /api/v1/apps/:id/sparkle         # SUPublicEDKey 와 쓸 수 있는 상태 (ADR-0060)
GET   /api/v1/apps/:id/feedback        # 별점·피드백 목록
GET   /api/v1/apps/:id/screenshots/:sid  # 앱 스크린샷 (로그인 필요, ADR-0071)
GET   /api/v1/apps/:id/video           # 앱 동영상. 로그인 확인 뒤 스토리지로 302 (ADR-0079)
PUT   /api/v1/apps/:id/video           # 앱 동영상 올리기·갈아끼우기. DELETE 로 지운다
POST  /api/v1/versions/:id/feedback    # 별점·피드백 남기기
POST  /api/v1/apps/:id/notification-targets  # 알림 채널 등록 (ADR-0059)
GET   /api/v1/admin/portal/certificates      # 인증서 만료 현황 (ASC API)
GET   /api/v1/admin/stats/downloads    # 다운로드 현황과 달별 추이 (관리자, ADR-0087)
GET   /api/v1/admin/stats/clients      # 스토어 앱 사용 현황 (관리자, ADR-0089)
POST  /api/v1/client-events            # 스토어 앱 행동 이벤트 (로그인 없이도, ADR-0089)
```

경로 상수는 `AlleyShared/APIPath.swift`에서만 정의합니다. 서버·워커·앱이 각자
문자열을 하드코딩하면 스펙이 어긋나기 때문입니다.

### 5.7 개발자용 MCP

릴리스 한 번을 내는 동안 개발자가 자리를 여러 번 옮깁니다. CLI 로 올리고, 콘솔을
새로고침하며 서명을 기다리고, 실패하면 화면의 안내를 읽어 손으로 고치고, Sparkle 을
쓰는 앱이면 `SUPublicEDKey` 를 복사해 `Info.plist` 에 붙입니다.

**그 자리를 코딩 에이전트가 대신 밟게 합니다.** 서명 실패가 특히 그렇습니다. 실패
화면은 이미 "entitlements 에 `com.apple.security.cs.allow-jit` 를 넣고 다시 올리세요"
까지 적어주는데(ADR-0023), 그것을 읽고 파일을 고치고 다시 올리는 것은 사람이 합니다.
에이전트는 그 셋을 이어서 합니다.

내주는 도구는 열여섯입니다.

| 도구 | 하는 일 |
| --- | --- |
| `list_apps` | 나머지 도구에 넣을 앱 id 를 얻는 자리 |
| `upload_version` | 올린다. **기다리지 않는다** ([ADR-0062](adr/0062-mcp-does-not-wait-and-answers-with-results.md)) |
| `signing_status` | 실패 갈래와 무엇을 하면 되는지. 로그는 싣지 않는다 |
| `list_versions` · `release_version` | 올린 것 중에 무엇을 내보낼지. 출시는 `ready` 에서만. 출시 소식은 사람이 고른 경우에만 (`announce`, ADR-0075) |
| `sparkle_feed` | `SUPublicEDKey` 와 지금 쓸 수 있는 상태인지 (ADR-0057). 피드 주소는 서버도 모른다 |
| `app_feedback` | 그 앱에 들어온 별점과 피드백 |
| `download_stats` | 스토어 전체 다운로드 현황과 달별 추이. **관리자만** 받는다 ([ADR-0087](adr/0087-mcp-reads-store-download-stats-for-admins.md)) |
| `store_usage` | 스토어 앱이 쓰이는 기기·사람, 로그인이 풀린 기기, 빌드·macOS 분포, 일별 추이와 이벤트. **관리자만** 받는다 ([ADR-0089](adr/0089-store-app-usage-metrics-on-own-server.md)) |
| `app_details` · `update_app` | 앱 상세의 이름, 소개, 설명, 분류, 태그. 넣은 항목만 바뀌고 빈 값은 그대로 둔다 ([ADR-0077](adr/0077-mcp-edits-app-details-and-screenshots.md)) |
| `add_screenshots` · `remove_screenshot` · `save_screenshots` | 스크린샷을 올리고, 지우고, 내려받는다. 콘솔과 같은 규칙(5장, 5MB, PNG·JPEG)을 지난다 |
| `set_video` · `remove_video` | 동영상을 올리거나 갈아끼우고, 지운다. 콘솔과 같은 규칙(하나, 60초, 50MB, MP4·MOV)을 지난다 ([ADR-0079](adr/0079-app-video-goes-through-a-presigned-redirect.md)) |

**릴리스 둘레의 일까지만 냅니다.** 새 기능을 내면 소개와 화면도 바뀌므로 앱 상세를
고치는 것은 넣었습니다. 글은 다시 고치면 되돌아갑니다. 지운 스크린샷과 동영상만은 되살릴 수
없어서 도구 설명이 먼저 받아두거나 원본을 확인하라고 말합니다. 번들 ID, 아이콘 주소, 멤버, 토큰, 앱
삭제는 넣지 않습니다.

**운영 기능은 넣지 않습니다.** 워커 조작, 워커 릴리스 올리기, 스토어 앱 조립은
스토어 전체를 흔드는 일이라 잘못 부르면 서명 파이프라인이 멈춥니다. 필요해지면 별도
서버로 만들고 자격증명도 나눕니다. 관리자 경로 가운데 사람 토큰에 열린 것은 다운로드
현황과 스토어 앱 사용 현황 읽기 둘뿐입니다 (ADR-0087, ADR-0089).

**실패는 오류가 아니라 결과로 갑니다.** 서명이 실패했다거나 앱 이름을 잘못 적었다는
것은 모델이 읽고 다음 수를 정해야 하는 사실입니다. 전송 오류로 던지면 그 말이 모델에
닿지 않습니다 (ADR-0062).

**사람 토큰으로 붙습니다.** 앱별 배포 토큰은 CI 자격증명이라 업로드만 할 수 있고,
그것을 넓히면 러너를 건드릴 수 있는 사람이 피드백과 통계까지 보게 됩니다. 배포 토큰은
그대로 두고 사람 토큰을 따로 둡니다 ([ADR-0060](adr/0060-mcp-connects-as-a-person.md)).

**CLI 의 `alley mcp` 서브커맨드로 냅니다.** 실행 파일을 따로 두면 서명·공증·배포
경로를 하나 더 만들어야 하는데, CLI 는 그것을 이미 갖고 있습니다. 개발자도 받는 것이
하나로 끝나고 설정 파일을 같이 씁니다. Swift 로 쓰니 `AlleyShared` 의 DTO 를 그대로
써서 서버와 타입이 어긋날 일이 없고, 이 레포에 Node 툴체인을 들이지 않아도 됩니다.

---

### 5.8 출시 소식 알림

새 버전이 나와도 스토어 앱을 열어보지 않으면 아무도 모릅니다. 그래서 출시할 때 앱의
Slack 채널에 소식을 올립니다 ([ADR-0075](adr/0075-announce-releases-to-app-channels-through-the-bot.md)).

- **채널은 앱 관리자가 앱 상세에서 등록합니다.** 피드백이나 서명 실패가 가는 알림
  채널과는 따로입니다. 그쪽은 앱 관리자가 받는 것이고, 이쪽은 앱을 쓸 사람들이 보는 것입니다
- **알릴지는 출시할 때마다 고릅니다.** 웹에서는 출시 팝업에서, API 와 MCP 에서는
  `announce` 로 고릅니다. 고르지 않으면 알리지 않습니다
- **놓쳤으면 나중에 보냅니다.** 알리지 않고 출시한 가장 최근 출시본에는 웹 콘솔에
  "출시 소식 보내기" 가 있습니다. 팝업에서 채널을 등록하러 가면 등록한 뒤 하던 버전의
  팝업이 다시 뜹니다 ([ADR-0082](adr/0082-send-release-news-later-for-the-latest-release.md))
- **스토어의 Slack 봇이 올립니다.** 웹훅이 아니라서 언제나 스토어 이름으로 보이고,
  앱 관리자는 채널에 봇을 초대하기만 하면 됩니다. 봇 토큰이 없는 스토어에서는 쓸 수 없습니다
- **출시는 한 곳을 지납니다** (`VersionRelease`). 웹과 API 가 함께 부르고, MCP 는 API 를
  부르므로 모든 길이 같은 규칙을 지납니다. 한 버전은 한 번만 알립니다
- **채널은 그 채널에 있는 사람만 등록합니다.** 봇과 등록하는 사람이 모두 들어가 있어야
  합니다. 남의 채널에 엉뚱한 앱 소식이 올라가지 않게 합니다
- 스토어 앱은 알리지 않습니다
- **첫 출시는 스토어의 새 앱 출시 채널에도 올라갑니다**
  ([ADR-0091](adr/0091-new-app-channel-and-weekly-developer-report.md)). 관리자가 관리 > 알림에서
  채널 하나를 걸어 두면 어떤 앱이든 첫 출시를 묻지 않고 올립니다. 업데이트는 올리지 않습니다.
  앱 채널과 겹치면 두 곳 모두 가고, 앱마다 한 번만 갑니다

### 5.9 스토어 주간·월간 소식

출시 소식은 앱마다 그 앱 관리자가 정한 채널로만 가서, 스토어 전체에 무슨 일이 있었는지는
아무도 모아 보지 않습니다. 그래서 매주 관리자에게 요약을 보냅니다
([ADR-0076](adr/0076-weekly-store-digest-goes-to-admins-by-dm.md)).

- **월요일 오전 10시(서버 시간대)에 지난 월~일을 묶습니다.** 서버가 여러 대여도 한 주에
  한 번만 갑니다
- **두 통으로 나눕니다.** 공용 채널에 그대로 옮길 "주간 소식" 과 관리자만 볼 "운영 지표" 입니다.
  스토어가 공용 채널에 직접 올리지 않습니다. 관리자가 다듬어 전합니다
- **받을지는 관리자 각자 내 알림에서 정합니다.** 기본은 켜짐이고 각자 고른 수단(Slack DM,
  메일)으로 갑니다
- **월간도 따로 켤 수 있습니다** ([ADR-0081](adr/0081-monthly-store-digest-is-a-separate-opt-in.md)).
  매달 1일 오전 10시에 지난달을 같은 글로 묶어 보냅니다. 기본은 꺼짐이고, 주간과 둘 다 켜면
  둘 다 갑니다. 출시가 드문 스토어는 주간이 거의 비어서 한 달치가 옮겨 붙이기 좋습니다
- **숫자는 신규 설치와 업데이트로 나눠 적고, 순위는 신규 설치로 매깁니다**
  ([ADR-0086](adr/0086-split-downloads-into-installs-and-updates-by-person.md)). 같은 사람이 그
  앱을 처음 받은 것이 신규 설치입니다. 업데이트까지 세면 자동 업데이트가 켜진 앱이 버전을 낼
  때마다 순위에 오릅니다. 콘솔 통계와 스토어 앱의 "많이 설치한 순" 도 같은 기준입니다
- **앱을 올릴 수 있는 사람에게는 내 앱 주간 리포트가 갑니다**
  ([ADR-0091](adr/0091-new-app-channel-and-weekly-developer-report.md)). 같은 때, 같은 기간에
  소유자와 멤버마다 한 통으로 자기 앱의 새로 설치, 업데이트, 상세를 본 사람(기기, 소유자와 멤버
  본인은 뺌), 새 피드백을 모읍니다. 모든 앱이 조용한 주에는 보내지 않습니다. 내 알림에서 끄고, 기본은 켜짐입니다

### 5.10 만료 감시

인증서나 멤버십이 끊기면 앱 하나가 아니라 모든 앱의 서명이 한꺼번에 멈춥니다. 앱 서명
화면은 그 화면을 여는 사람이 있어야 보이므로, 주기 작업이 지켜보고 운영 알림으로
알립니다 ([ADR-0084](adr/0084-watch-expiry-in-stages-and-ask-for-the-membership-date.md)).

| 무엇 | 어디서 읽나 |
| --- | --- |
| 서명용 Developer ID 인증서 | App Store Connect API. 앱 서명 화면의 "서명용 인증서" 와 같은 기준 |
| Apple Developer Program 멤버십 | 관리자가 앱 서명 화면에 적은 날짜. ASC API 에 값이 없습니다 |

- **30·14·7·1일 전에 한 번씩 알립니다.** 처음 볼 때 이미 가까우면 지금 단계 한 통만
  갑니다. 30일은 앱 서명 화면이 빨개지는 날과 같습니다
- **만료됐거나 멤버십 날짜가 비어 있으면 일주일마다 다시 알립니다.** 비어 있는 것을
  끄는 자리는 없습니다
- **ASC 를 하루 넘게 못 읽으면 한 번 알립니다.** API 키 폐기나 멤버십 단절을 날짜와
  별개로 잡습니다
- 알림은 운영 알림 설정(채널 또는 관리자 개인)을 따릅니다. 실제로 닿은 것만 보냈다고
  적고, 아무 데도 닿지 않았으면 다음 주기에 다시 봅니다
- 스토어가 보는 것은 ASC 의 기록입니다. 워커 키체인에 실제로 있는 인증서와는 아직
  대조하지 않습니다

## 6. 리스크와 대응


| 리스크                 | 대응                                                             |
| ------------------- | -------------------------------------------------------------- |
| 서명 워커 단일 장애점        | 큐는 서버 보관, 복구 시 이어서 처리. 워커 다중 등록 가능. 하트비트로 다운 감지 후 알림, 멈춘 잡은 큐로 회수(ADR-0018) |
| 서명 키 유출             | 키는 워커 머신 키체인에만. 워커 토큰은 해시 저장 + 회전 가능. 서명은 서버가 검증한 잡에 한정        |
| 공증 지연 / Apple 장애    | `notarytool --wait` 타임아웃 + 재시도. 상태를 웹 콘솔에 투명하게 노출              |
| OAuth `hd` claim 우회 | 이메일 도메인 + `hd` + `email_verified` 이중 검증을 서버에서 수행               |
| 대용량 업로드 실패          | S3 multipart. MVP는 단순 재시도, 재개 가능 업로드는 후속                       |
| Vapor 생태계 한계        | OAuth/S3/JWT는 검증된 라이브러리 존재. 없는 것은 REST 직접 호출로 대체               |
| 조직 정보가 git 히스토리에 유입 | 처음부터 조직 값은 레포 밖 시크릿으로 분리. CI deny list. 공개 전 히스토리 청소가 필요 없는 구조 |
| 스토어 앱 첫 설치 배포       | 웹 콘솔에서 직접 다운로드(부트스트랩), 이후 자체 업데이트                              |
| 콘솔 화면을 덮어 누르게 만드는 공격 | `frame-ancestors 'none'` 으로 iframe 삽입 차단. 헤더는 오류 응답 포함 모든 응답에 붙임(ADR-0026) |
| 피드 토큰이 액세스 로그에 남음   | 토큰을 경로로 옮김. 다만 전체 URL을 적는 로거에는 그대로 남으므로, 읽기 전용·앱 단위 범위와 즉시 폐기에 기댐(ADR-0025) |
| 배포 설정 실수가 조용히 넘어감   | `PUBLIC_BASE_URL` 스킴과 `JWT_SECRET` 길이를 기동 시점에 검사하고 실패시킴(ADR-0027) |


개별 설계 결정의 트레이드오프는 각 [ADR](adr/README.md)의 "결과" 절에 있습니다.
여기 표는 설계 전반에 걸친 위험만 다룹니다.