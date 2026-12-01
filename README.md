# Asan PC NetConfig

**현재 버전 v6.2.0-beta.1** · 기존 v6.1.x 태그 계보를 잇는 프리뷰입니다. 공개용 설정 방식은 격리된 Windows 환경에서 현장 검증이 더 필요합니다.

Windows PC 교체나 초기화 전후에 네트워크와 자산 설정을 백업하고 복원하는 도구입니다. WinForms 화면과 대화형 CLI를 제공합니다.

- 유선·무선 어댑터 검사, 고정 IPv4/DNS 적용과 연결 확인, 컴퓨터 이름·작업그룹 설정
- JSON 백업과 복원, 외부 CSV 기반 자산 조회, 중복 IP 후보 선택
- NetClient6 실행 창의 자산·사용자 필드 읽기 및 백업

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

[합성 샘플](data/Asan_AssetDB.sample.csv)의 열 순서에 맞춘 UTF-8 CSV를 Asan_AssetDB.csv라는 이름으로 배치 파일과 같은 폴더에 두세요. 열은 OldID, NewID, ReissuedFlag, WorkType, Shift, Dept, Location, DB_IP입니다. 필드에 쉼표가 있으면 큰따옴표로 감싸고, 새 관리번호가 없으면 NewID를 비워 두세요. 동일 IP에 여러 자산이 연결되면 관리번호를 확인해 후보를 선택하세요.

## 빌드 및 테스트

Windows PowerShell 5.1에서 저장소 루트 기준으로 실행합니다.

~~~powershell
.\scripts\build.ps1
.\scripts\test.ps1
~~~

공개용 배치는 dist\Asan_PC_NetConfig.bat에 생성되며 외부 CSV를 참조합니다. 테스트는 합성 CSV를 내장한 별도 배치를 생성합니다. 정적 검사까지 실행하려면 PSScriptAnalyzer를 PowerShell 모듈 경로에 설치하세요.

## 주의사항 및 라이선스

승인된 대상 PC에서만 사용하세요. 적용 작업은 네트워크 연결을 끊거나 컴퓨터 이름·작업그룹을 바꾸고 재부팅을 요청할 수 있습니다. 적용 전에 백업과 복구 경로를 확인하세요. 실자산 CSV, Wi-Fi 인증 정보와 백업 JSON은 기관 내 보호된 위치에서 관리하세요. 소프트웨어는 [MIT 라이선스](LICENSE)에 따라 제공됩니다.
