# expiryclock

만료기한 관리 앱

## 프로젝트 버전

- **Java 17**  
  Flutter 개발 시 Java 17 버전이 권장됩니다.

## 프로젝트 구조

```
lib/
├── main.dart                           # 앱 진입점
│
├── core/                               # 핵심 기능 모듈
│   ├── app/                           # 앱 설정
│   ├── constants/                     # 상수 정의
│   ├── data/                          # 데이터 저장소
│   ├── models/                        # 데이터 모델
│   └── security/                      # 보안 관련
│
├── screens/                            # 화면(UI) 모듈
│   ├── camera/                        # 카메라 화면
│   ├── item_management/               # 아이템 관리 화면
│   └── settings/                      # 설정 화면
│
└── shared/                             # 공유 모듈
    ├── ai/clients/                    # AI 클라이언트 (OpenAI, OpenRouter, Google)
    ├── models/                        # 공유 모델
    └── services/                      # 공유 서비스
```

## 개발 가이드

### 개발 환경 설정

#### 1. Java 버전 지정 (권장)

```
flutter config --jdk-dir "D:\java\jdk-17.0.0.1"
```

- Java 버전을 직접 지정하는 것을 권장합니다.
- 지정하지 않으면 `JAVA_HOME` 환경 변수의 경로를 기본으로 참고합니다.

##### 1-1. Gradle에서 Java 버전 지정

- `GRADLE_USER_HOME` 환경 변수의 경로 내에 `gradle.properties` 파일을 생성합니다.
  - 만약, 별도의 경로를 설정하지 않았다면, `C:\Users\<사용자>\.gradle`경로에 해당 파일 생성합니다.
- 아래의 내용을 추가하여 Java 버전을 직접 지정합니다.

```
org.gardle.java.home=D:\\java\\jdk-17.0.0.1
```

- 위의 Java 버전을 별도로 지정하지 않았다면 설정할 필요가 없습니다.

##### 1-2. IDE 설정 (VSCode)

- VSCode를 사용할 경우, 해당 workspace내의 `.vscode/settings.json` 파일 내에 다음의 내용을 추가합니다.
- IDE가 직접 지정한 jdk 버전을 인식하기 위함입니다.

```
{
  "java.configuration.runtimes": [
    {
      "name": "JavaSE-17",
      "path": "D:/java/jdk-17.0.0.1",
      "default": true
    }
  ],
  "terminal.integrated.env.windows": {
    "JAVA_HOME": "D:/java/jdk-17.0.0.1",
    "PATH": "D:/java/jdk-17.0.0.1/bin;${env:PATH}"
  }
}
```

#### 2. 패키지 설치

```
flutter pub get
```

- 개발 중에 pubspec.yaml에 패키지를 추가한 경우에도 위 명령어를 실행해야 합니다.

### 개발 공통 작업

#### 데이터 모델 변경 적용하는 방법

```
flutter pub run build_runner build --delete-conflicting-outputs
```

- 충돌나면 깔끔하게 지우고 빌드하게끔 명령어 실행합니다.
- .g.dart 만들기 위해서는 빌드하고자 하는 파일에 해당 파일명.g.dart가 import 되어 있어야 합니다.

#### 앱 아이콘 변경 적용하는 방법

```
flutter pub run flutter_launcher_icons
```

- 앱 아이콘을 변경한 후에 적용하려면 위 명령어를 실행해야 합니다.
- `flutter_launcher_icons.yaml` 파일에 아이콘 설정이 정의되어 있어야 합니다.
- 현재 Android와 iOS만 아이콘 생성되도록 설정됩니다. (web, windows, macos는 `generate: false`)

#### 스플래쉬 화면 적용하는 방법

```
flutter pub run flutter_native_splash:create
```

- 스플래쉬 화면을 변경한 후에 적용하려면 위 명령어를 실행해야 합니다.
- `pubspec.yaml`파일에 `flutter_native_splash`가 정의되어 있어야 합니다.

### 빌드 모드

#### Debug 모드

```
flutter run
```

- 디버깅 기능 활성화
- Hot Reload 가능
- 성능 최적화 X

#### Release 모드

```
flutter run --release
```

- 디버깅 기능 완전 제거
- 코드 최적화 및 최대 성능
- 실제 배포용과 동일한 빌드

#### Release APK 모드

```
flutter build apk --release
```

- .apk 파일 형식으로 만드는 모드

## Android ChatGPT 연결 시제품

설정 → **ChatGPT 연결** → **Continue with ChatGPT**에서 로그인하고
ChatGPT 구독 사용 권한을 허용합니다. 브라우저에 완료 안내가 뜨면
**앱으로 돌아가기**를 누릅니다. 계정에 제공되는 모델 목록에서 사진 분석 모델을
확인한 뒤 촬영하면 기존 제품명·카테고리·만료일 추출에 사용됩니다.

- Android 우선 시제품이며, 현재 한 계정의 연결/재연결을 지원합니다.
- 사진 분석에 ChatGPT 사용을 켜면 기존 ChatGPT 한도를 사용합니다.
  사용량은 연결 화면의 **ChatGPT 사용량 관리**에서 확인할 수 있습니다.
- 이 옵션이 켜진 상태의 인증·한도 오류는 다른 공급자 API 키로 자동 전환하지
  않습니다. 옵션을 직접 끄거나 연결 해제하면 기존 API 키 우선순위가 적용됩니다.
- 실패한 사진은 수동 입력할 수 있도록 보존합니다.
- 브라우저 로그인 중 앱을 종료하면 다시 연결해야 합니다. 브라우저 응답과
  앱 복귀는 각각 최대 3분 기다리며 앱에서 취소할 수도 있습니다.
- Android에서는 앱이 다시 화면에 표시된 뒤 토큰 교환을 시작합니다.
  브라우저가 열린 동안 앱 통신이 제한되는 기기에서도 연결을 완료하기 위한 처리입니다.
- 토큰은 기존 보안 저장소에 저장하고 갱신합니다. 연결 해제 시 서버의 세션 폐기를
  시도합니다. 네트워크 문제로 원격 해제를 확인하지 못하면 화면에 안내합니다.

### 개발 및 검증

공개 Sign in with ChatGPT의 동적 클라이언트 등록을 사용합니다.
별도 API 키나 공용 client secret은 필요하지 않습니다.
기기별 host ID, PKCE, state/nonce 및 서명 검증을 적용하며,
브라우저 콜백은 기기의 127.0.0.1 임시 포트에서 받습니다.
expiryclock://oauth/complete 링크는 앱 복귀만 담당하고 토큰을 전달하지 않습니다.

사진은 공개 Responses API로 직접 전송됩니다. 모델은 계정의 모델 목록에서
조회하며 스트리밍의 완료 이벤트를 확인한 결과만 저장합니다.

- [OAuth 등록·로그인](https://developers.openai.com/siwc/token-sharing-open-source/sign-in)
- [지원 범위](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations)
- [이용 가능 대상](https://developers.openai.com/siwc/token-sharing-open-source)

공개 소스·로컬 개인용 앱 경로를 검증하는 시제품입니다. 유료 서비스 또는
원격 호스팅 형태로 제공하려면 OpenAI의 별도 연동 신청 조건을 확인해야 합니다.
Android 실기기에서 로그인, 모델 목록 조회, 앱 재실행 후 연결 유지를 확인했습니다.
iOS 로그인과 실제 사진을 보낸 분석 요청은 아직 검증하지 않았습니다.

기능 테스트:

```sh
flutter test test/chatgpt_auth_test.dart test/chatgpt_client_test.dart test/chatgpt_connection_test.dart test/camera_shoot_service_test.dart
```

## GitHub APK 배포

GitHub Actions의 **Release APK 요청 → Run workflow**에서 그대로 실행하면 앱 버전과 Android 빌드 번호를 자동으로 올려 서명된 APK를 GitHub Release에 게시합니다. 앱 버전은 공개된 정식 릴리스의 가장 큰 버전에서 patch를 1 올리고, 빌드 번호는 공개 릴리스의 가장 큰 Android versionCode에 1을 더합니다. 릴리스 이력이 없으면 `pubspec.yaml` 값을 그대로 사용합니다.

두 입력은 각각 선택 사항이므로 원하는 값만 직접 지정할 수도 있습니다. 실패한 초안을 재시도할 때는 기존 실행의 버전·빌드 번호·소스 SHA를 직접 입력합니다.

서명 Secret 설정과 실행 방법은 [Android APK 릴리스 가이드](docs/release.md)를 참고하세요.

## 앱 업데이트 확인

Android 앱의 **설정 → 업데이트 확인**에서 현재 설치 버전과 GitHub의 최신 정식 릴리스를 비교합니다. 새 버전이 있으면 **APK 다운로드**를 눌러 브라우저에서 설치 파일을 받을 수 있습니다. 다운로드한 APK를 열어 기존 앱을 업데이트합니다.

현재 버전은 설치된 앱에서 읽으며, Android 빌드 번호가 더 큰 릴리스만 업데이트로 안내합니다. GitHub 조회는 버튼을 누를 때만 실행합니다.
