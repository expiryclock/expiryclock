# Android APK 릴리스

[Release APK Actions](https://github.com/expiryclock/expiryclock/actions/workflows/release.yml)에서 수동으로 실행합니다. OpenGem처럼 배포 도구와 앱 소스를 별도로 체크아웃하고, 지정한 소스를 빌드해 파일 검증이 끝난 뒤 GitHub Release를 공개합니다.

## 최초 설정

저장소 **Settings → Secrets and variables → Actions**에 다음 Repository secrets를 등록합니다.

| Secret | 값 |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | 기존 Android 릴리스 keystore 파일의 Base64 |
| `ANDROID_KEYSTORE_PASSWORD` | keystore 암호 (`storePassword`) |
| `ANDROID_KEY_ALIAS` | 서명 키 별칭 (`keyAlias`) |
| `ANDROID_KEY_PASSWORD` | 서명 키 암호 (`keyPassword`) |

기존 설치 앱을 업데이트하려면 같은 서명 키를 계속 사용해야 합니다. 현재 로컬 빌드의 `android/key.properties`가 가리키는 키를 등록하고, 키와 암호는 저장소 밖에 백업합니다. keystore, `key.properties`, 암호 및 Base64 값은 Git에 커밋하지 않습니다.

workflow는 runner에서만 키와 `android/key.properties`를 복원하며, 성공·실패 여부와 관계없이 마지막 단계에서 삭제합니다. GitHub Release 게시에는 기본 `GITHUB_TOKEN`을 사용하므로 별도 배포용 PAT는 필요하지 않습니다.

## 배포 실행

1. 배포할 변경을 `main`에 반영합니다.
2. **Actions → Release APK → Run workflow**를 열고 브랜치는 `main`을 선택합니다.
3. 다음 값을 입력하고 실행합니다.

| 입력 | 예시 | 설명 |
| --- | --- | --- |
| `version` | `1.0.1` | 앱 버전. `v`를 제외한 정식 `x.y.z` 형식 |
| `build_number` | `3` | Android versionCode. 기존 설치 및 이전 릴리스보다 큰 정수 |
| `commit` | 빈 값 | 비우면 실행 시점 main의 SHA. 지정하면 main 이력에 포함된 40자리 전체 SHA |

앱 버전과 빌드 번호는 Flutter 빌드 인자로 주입합니다. `pubspec.yaml`이나 main에 자동 버전 커밋을 만들지 않습니다. 선택한 과거 커밋도 현재 배포 도구를 사용하지만, 해당 소스의 테스트와 빌드가 통과해야 합니다.

Flutter **3.41.1**, Java **17**, Ubuntu **24.04**에서 잠금 파일에 맞춰 의존성을 설치하고 전체 Flutter 테스트를 실행합니다. release APK의 서명, 패키지 ID, 버전, 디버그 비활성화 여부를 확인합니다.

## 다운로드와 재실행

성공한 릴리스는 [GitHub Releases](https://github.com/expiryclock/expiryclock/releases)에 표시됩니다.

- `expiryclock-1.0.1.apk`: Android 기기에 설치하는 범용 APK
- `SHA256SUMS.txt`: APK SHA-256 체크섬

릴리스 본문에는 소스 SHA와 Android 빌드 번호가 기록됩니다. APK는 Actions artifact로도 14일간 보관됩니다.

이미 공개한 버전은 덮어쓰지 않습니다. 새 버전과 더 큰 빌드 번호로 다시 배포합니다. 업로드 또는 게시 중 실패하여 초안이 남았다면 동일한 버전·빌드 번호·소스 SHA로 재실행할 수 있습니다. 기존 태그가 다른 커밋을 가리키면 배포를 중단합니다.

업로드한 APK와 체크섬의 크기 및 SHA-256이 로컬 빌드 결과와 일치할 때만 초안을 공개합니다.

참고: [Flutter Android 배포](https://docs.flutter.dev/deployment/android), [GitHub Actions workflow 설정](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax).
