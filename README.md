# Asan PC NetConfig

**현재 버전 v0.9.2** · 최신 주간·야간 작업대상목록 내장 DB 및 다단 현장 설정 로더를 지원합니다. 현장 [U] 갱신은 시트별 헤더 위치와 표기 차이, 중복 열을 처리하며 버전이 포함된 배치 파일명을 사용합니다. 기존 v6.x 태그와 릴리즈는 보존합니다.

Windows PC 교체나 초기화 전후에 네트워크와 자산 설정을 백업하고 복원하는 도구입니다. WinForms 화면과 대화형 CLI를 제공합니다.

- 유선·무선 어댑터 검사, 고정 IPv4/DNS 적용과 연결 확인, 컴퓨터 이름·작업그룹 설정
- JSON 백업과 복원, 내장 DB 또는 외부 CSV 기반 자산 조회, 중복 IP 후보 선택
- NetClient6 실행 창의 자산·사용자 필드 읽기, Wi-Fi 설정, 개통 확인 및 지원 내선 보고 카드

[비공개 최신 릴리즈](https://github.com/nikin78/Asan_PC_NetConfig/releases/latest)에서 실자산 DB와 현장 기본 설정이 내장된 `Asan_PC_NetConfig_v0.9.2.bat`와 `SHA256SUMS.txt`를 받으세요. 내장 DB는 메모리에서 해제되며 실행 중에는 검증된 로컬 스테이징 폴더를 사용하고 정상 종료 시 세션 폴더를 정리합니다.

## 환경과 실행

Windows 10 또는 11, Windows PowerShell 5.1, 관리자 권한이 필요합니다. 아래 5개 현장 설정은 `Process → User → Machine 환경 변수 → 실행 폴더의 site.local.json → 빌드 내장 기본값` 순서로 로드됩니다. `-EmbedDb` 배포판은 내장 기본값만으로 대상 PC에서 즉시 1클릭 실행되며, 비내장 빌드도 앱이 정상 기동되어 백업·DB 조회·DB 갱신을 바로 사용할 수 있고 IP 적용·Wi-Fi·Ping 실행 시에만 누락 항목을 안내합니다.

| 설정 키 (환경 변수 / JSON) | 값 |
| --- | --- |
| ASAN_DNS_PRIMARY / ASAN_DNS_SECONDARY | 기본 및 보조 DNS의 IPv4 주소 |
| ASAN_WIFI_SSID | 대상 Wi-Fi SSID |
| ASAN_BACKUP_SERVER | 연결 확인에 사용할 서버 IPv4 주소 |
| ASAN_SUPPORT_EXTENSION | 유지보수 연락용 숫자 내선 |

정적 IPv4 설정은 /24 서브넷을 사용합니다. 기관의 네트워크 정책과 일치하는지 확인하세요.

- GUI는 `Asan_PC_NetConfig_v0.9.2.bat`를 실행합니다.
- CLI는 `cmd.exe`에서 `Asan_PC_NetConfig_v0.9.2.bat --cli`를 실행합니다.
- 현장 `[U]` 갱신을 공유폴더나 이동식 매체에서 실행하면 바탕화면에 `Asan_PC_NetConfig_v0.9.2_Updated_YYYYMMDD.bat` 형식으로 저장됩니다.
- 배포 파일은 `SHA256SUMS.txt`의 값과 `Get-FileHash -Algorithm SHA256` 결과를 비교해 확인하세요.

## 외부 자산 CSV 및 로컬 현장 설정

배포본은 내장 DB를 사용합니다. 별도로 배치한 외부 CSV가 있으면 우선 적용됩니다. 로컬 개발·배포 빌드 시에는 [샘플 설정](config/site.sample.json)을 참고해 Git 비추적 파일 `config/site.local.json`을 구성하세요.

[합성 샘플](data/Asan_AssetDB.sample.csv)의 열 순서에 맞춘 UTF-8 CSV를 `Asan_AssetDB.csv`라는 이름으로 배치 파일과 같은 폴더에 두세요. 열은 OldID, NewID, ReissuedFlag, WorkType, Shift, Dept, Location, DB_IP입니다. 필드에 쉼표나 줄바꿈이 있으면 큰따옴표로 감싸고, 새 관리번호가 없으면 NewID를 비워 두세요. 동일 IP에 여러 자산이 연결되면 관리번호를 확인해 후보를 선택하세요.

## 빌드 및 테스트

`VERSION`이 앱 표시, 런처 시작 로그, 배포 파일명, Git 태그 및 릴리즈의 단일 버전 기준입니다. Windows PowerShell 5.1에서 저장소 루트 기준으로 실행합니다.

~~~powershell
.\scripts\build.ps1
.\scripts\build.ps1 -EmbedDb
.\scripts\test.ps1
~~~

두 빌드는 기본적으로 `dist\Asan_PC_NetConfig_v0.9.2.bat`를 생성합니다(`-OutputPath` 지정 시 해당 경로 우선). 비공개 배포에는 로컬 실자산 CSV와 `config\site.local.json`(또는 `-SiteConfig`) 기본값을 함께 내장하는 `-EmbedDb`를 사용합니다. 테스트는 합성 CSV·합성 설정으로 다단 설정 우선순위, 비내장 안전 폴백, 파일명 버저닝, 스테이징 폴백, WinForms 레이아웃 및 네트워크 모의 테스트를 검증합니다. 정적 분석에는 PSScriptAnalyzer가 필요합니다.

## 주의사항 및 라이선스

승인된 대상 PC에서만 사용하세요. 적용 작업은 네트워크 연결을 끊거나 컴퓨터 이름·작업그룹을 바꾸고 재부팅을 요청할 수 있습니다. 적용 전에 백업과 복구 경로를 확인하세요. 실자산 CSV, Wi-Fi 인증 정보와 백업 JSON은 기관 내 보호된 위치에서 관리하세요. 소프트웨어는 [MIT 라이선스](LICENSE)에 따라 제공됩니다.
