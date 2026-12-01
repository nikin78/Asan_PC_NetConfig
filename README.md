# Asan PC NetConfig

**현재 버전 v0.9.0** · 레거시 단일 스크립트 v5.1과 이를 이어받은 v6.x 계보에서, 모듈형 런처와 WinForms GUI의 성숙도를 기준으로 SemVer를 다시 시작합니다. v0.9.0은 비파괴 검증을 통과한 현장 초기 안정화판입니다. 새 스테이징과 시스템 환경 변수 설정 방식은 병원 실기 검증이 더 필요합니다. 기존 v6.x 태그와 릴리즈는 보존합니다.

Windows PC 교체나 초기화 전후에 네트워크와 자산 설정을 백업하고 복원하는 도구입니다. WinForms 화면과 대화형 CLI를 제공합니다.

- 유선·무선 어댑터 검사, 고정 IPv4/DNS 적용과 연결 확인, 컴퓨터 이름·작업그룹 설정
- JSON 백업과 복원, 내장 DB 또는 외부 CSV 기반 자산 조회, 중복 IP 후보 선택
- NetClient6 실행 창의 자산·사용자 필드 읽기, Wi-Fi 설정, 개통 확인 및 지원 보고 카드(현장 내선 3062)

[비공개 최신 릴리즈](https://github.com/nikin78/Asan_PC_NetConfig/releases/latest)에서 실자산 DB가 내장된 `Asan_PC_NetConfig.bat`와 `SHA256SUMS.txt`를 받으세요. 내장 DB는 메모리에서 해제되며 실행 중에는 로컬 스테이징을 사용하며 정상 종료 시 세션 폴더를 정리합니다.

## 환경과 실행

Windows 10 또는 11, Windows PowerShell 5.1, 관리자 권한이 필요합니다. 대상 PC의 Windows 시스템 환경 변수에 현장 관리자가 승인한 값을 설정한 뒤 배치 파일을 실행하세요.

| 시스템 환경 변수 | 값 |
| --- | --- |
| ASAN_DNS_PRIMARY / ASAN_DNS_SECONDARY | 기본 및 보조 DNS의 IPv4 주소 |
| ASAN_WIFI_SSID | 대상 Wi-Fi SSID |
| ASAN_BACKUP_SERVER | 연결 확인에 사용할 서버 IPv4 주소 |
| ASAN_SUPPORT_EXTENSION | 유지보수 연락용 숫자 내선 |

정적 IPv4 설정은 /24 서브넷을 사용합니다. 기관의 네트워크 정책과 일치하는지 확인하세요.

- GUI는 Asan_PC_NetConfig.bat를 실행합니다.
- CLI는 cmd.exe에서 Asan_PC_NetConfig.bat --cli를 실행합니다.
- 배포 파일은 SHA256SUMS.txt의 값과 Get-FileHash -Algorithm SHA256 결과를 비교해 확인하세요.

## 외부 자산 CSV

배포본은 내장 DB를 사용합니다. 별도로 배치한 외부 CSV가 있으면 우선 적용됩니다.

[합성 샘플](data/Asan_AssetDB.sample.csv)의 열 순서에 맞춘 UTF-8 CSV를 Asan_AssetDB.csv라는 이름으로 배치 파일과 같은 폴더에 두세요. 열은 OldID, NewID, ReissuedFlag, WorkType, Shift, Dept, Location, DB_IP입니다. 필드에 쉼표가 있으면 큰따옴표로 감싸고, 새 관리번호가 없으면 NewID를 비워 두세요. 동일 IP에 여러 자산이 연결되면 관리번호를 확인해 후보를 선택하세요.

## 빌드 및 테스트

`VERSION`이 앱 표시, 런처 시작 로그, Git 태그 및 릴리즈의 단일 버전 기준입니다. Windows PowerShell 5.1에서 저장소 루트 기준으로 실행합니다.

~~~powershell
.\scripts\build.ps1
.\scripts\build.ps1 -EmbedDb
.\scripts\test.ps1
~~~

두 빌드는 `dist\Asan_PC_NetConfig.bat`를 생성합니다. 비공개 배포에는 로컬 실자산 CSV를 포함하는 `-EmbedDb`를 사용합니다. 테스트는 합성 CSV가 내장된 별도 배치로 메모리 DB 로드와 런처 스테이징을 검증하고, WinForms 스모크 테스트와 네트워크·시스템 변경 모의 테스트를 실행합니다. 정적 분석에는 PSScriptAnalyzer가 필요합니다.

## 주의사항 및 라이선스

승인된 대상 PC에서만 사용하세요. 적용 작업은 네트워크 연결을 끊거나 컴퓨터 이름·작업그룹을 바꾸고 재부팅을 요청할 수 있습니다. 적용 전에 백업과 복구 경로를 확인하세요. 실자산 CSV, Wi-Fi 인증 정보와 백업 JSON은 기관 내 보호된 위치에서 관리하세요. 소프트웨어는 [MIT 라이선스](LICENSE)에 따라 제공됩니다.
