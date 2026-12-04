# Android APK 릴리스

[Release APK 요청](https://github.com/expiryclock/expiryclock/actions/workflows/prepare-release.yml)에서 수동으로 실행합니다. OpenGem처럼 배포 도구와 앱 소스를 별도로 체크아웃하고, 지정한 소스를 빌드해 파일 검증이 끝난 뒤 GitHub Release를 공개합니다.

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
2. **Actions → Release APK 요청 → Run workflow**를 열고 브랜치는 `main`을 선택합니다.
3. 그대로 실행하면 다음 앱 버전과 Android 빌드 번호를 자동으로 정합니다. 원하는 값만 직접 입력할 수도 있습니다.

| 입력 | 예시 | 비웠을 때 | 직접 입력할 때 |
| --- | --- | --- | --- |
| `version` | `1.1.0` | 공개된 정식 릴리스 중 가장 큰 `x.y.z` 버전의 마지막 숫자(patch)에 1을 더함. 초안·사전 릴리스 제외 | `v`를 제외한 정식 `x.y.z` 형식 |
| `build_number` | `10` | 공개된 릴리스의 가장 큰 Android versionCode에 1을 더함. 사전 릴리스 포함, 초안 제외 | 기존 설치 및 확인 가능한 모든 이전 릴리스보다 큰 정수 |
| `commit` | 빈 값 | 실행 시점 main의 SHA | main 이력에 포함된 40자리 전체 SHA |

`version`과 `build_number`는 각각 선택 사항이며, 직접 입력한 값이 우선합니다. 릴리스 이력이 없으면 `pubspec.yaml`의 앱 버전과 빌드 번호를 올리지 않고 그대로 사용합니다. 공개된 릴리스에 Android versionCode 정보가 없거나 잘못된 경우에는 빌드 번호 자동 선택을 중단하므로, 이전 배포 번호를 확인해 `build_number`를 직접 입력해야 합니다.

기존 정식 릴리스의 가장 큰 버전이 `1.0.1`, 공개 릴리스의 가장 큰 빌드 번호가 `3`인 경우:

| `version` 입력 | `build_number` 입력 | 배포 결과 |
| --- | --- | --- |
| 빈 값 | 빈 값 | `1.0.2`, 빌드 `4` |
| `1.1.0` | 빈 값 | `1.1.0`, 빌드 `4` |
| 빈 값 | `10` | `1.0.2`, 빌드 `10` |

요청은 먼저 버전과 소스 SHA를 확정한 뒤 **Release APK**를 자동으로 실행합니다. 실제 배포 실행 제목에는 `Release v1.0.2 (Android 4)`처럼 확정된 버전이 표시됩니다. 목록에는 `APK 배포 준비`와 실제 배포가 따로 나타나며, 준비 실행의 Summary에서 실제 배포 링크를 열 수 있습니다. 준비 실행은 실제 배포가 끝날 때까지 기다리고, 다음 자동 요청은 완료된 릴리스 이력으로 번호를 계산합니다. 준비 실행을 취소하면 진행 중인 실제 배포도 취소합니다.

버전과 빌드 번호를 모두 알고 있다면 **Release APK**를 직접 실행할 수도 있습니다. 이 경우 두 입력이 필수입니다.

앱 버전과 빌드 번호는 Flutter 빌드 인자로 주입합니다. `pubspec.yaml`이나 main에 자동 버전 커밋을 만들지 않습니다. 선택한 과거 커밋도 현재 배포 도구를 사용하지만, 해당 소스의 테스트와 빌드가 통과해야 합니다.

Flutter **3.41.1**, Java **17**, Ubuntu **24.04**에서 잠금 파일에 맞춰 의존성을 설치하고 전체 Flutter 테스트를 실행합니다. release APK의 서명, 패키지 ID, 버전, 디버그 비활성화 여부를 확인합니다.

## 다운로드와 재실행

성공한 릴리스는 [GitHub Releases](https://github.com/expiryclock/expiryclock/releases)에 표시됩니다.

- `expiryclock-1.0.1.apk`: Android 기기에 설치하는 범용 APK
- `SHA256SUMS.txt`: APK SHA-256 체크섬

릴리스 본문에는 소스 SHA와 Android 빌드 번호가 기록됩니다. APK는 Actions artifact로도 14일간 보관됩니다.

이미 공개한 버전은 덮어쓰지 않습니다. 빈 입력은 실행할 때마다 다시 계산하므로, 성공한 배포를 같은 빈 입력으로 재실행하면 다음 버전이 배포됩니다.

업로드 또는 게시 중 실패하여 초안이 남았다면 기존 실행에서 선택된 `version`, `build_number`, `commit`을 모두 직접 입력하여 동일한 버전·빌드 번호·소스 SHA로 재실행합니다. 자동 선택값이 충돌하는 경우에도 사용할 값을 직접 지정합니다. 기존 태그가 다른 커밋을 가리키면 배포를 중단합니다.

업로드한 APK와 체크섬의 크기 및 SHA-256이 로컬 빌드 결과와 일치할 때만 초안을 공개합니다.

참고: [Flutter Android 배포](https://docs.flutter.dev/deployment/android), [GitHub Actions workflow 설정](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax).
