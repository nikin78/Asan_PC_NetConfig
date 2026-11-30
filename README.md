# Asan_PC_NetConfig

병원 PC 교체 시 기존 장비의 네트워크·컴퓨터 이름·작업 그룹을 백업하고, 자산 DB와 대조해 새 장비에 복원하는 현장 도구입니다.
최신 버전은 **v6.0.0**입니다. 비공개 저장소의 [최신 릴리즈](https://github.com/nikin78/Asan_PC_NetConfig/releases/latest)에서 `Asan_PC_NetConfig.bat`를 내려받으세요. Windows 10/11의 기본 Windows PowerShell 5.1에서 별도 설치 없이 실행하며, UAC 관리자 권한 승인이 필요합니다.

## 실행 구조와 현장 제약

- 배치 파일을 실행하면 WinForms가 열립니다. 콘솔이 필요하면 `Asan_PC_NetConfig.bat --cli`로 실행하세요. WinForms를 초기화할 수 없는 환경에서도 콘솔 메뉴가 열립니다.
- 단일 배치 파일에 ASCII 런처, UTF-8 PowerShell 모듈, 선택적 GZip+Base64 자산 DB를 담습니다. 실행 시 `C:\Users\Public\AsanNetCfg`에서 작업하며 정상 종료 시 스테이징을 정리합니다. 내장 DB는 메모리에서 해제합니다.
- BSone 매체제어 환경에서 USB와 공유폴더는 읽기 전용으로 사용합니다. 백업 및 갱신 결과는 고정 로컬 디스크에 저장합니다.
- Fasoo DRM으로 보호된 작업표는 현장 PC 권한으로 Excel에서 열 수 있는 경우 Excel 경유로 읽습니다. CSV도 입력할 수 있습니다.
- Genian NAC 개통에 실패하면 보고 카드로 내선 3062에 MAC 등록 또는 IP 차단 해제를 요청합니다.
- WMI/CIM 조회가 실패하면 작업 그룹은 Windows 로컬 가입 정보·레지스트리·`WORKGROUP` 순으로 확인합니다. 네트워크 조회는 .NET과 레지스트리로 대체할 수 있고, IPv4 적용에는 숫자 인터페이스 인덱스로 `netsh`를 사용합니다.

| `src/` 파일 | 역할 |
| --- | --- |
| `launcher.bat` | 로컬 스테이징, UAC, PowerShell 추출, 종료 정리 |
| `00_config.ps1` | 버전, 표준값, 관리번호 판별, 네이티브 명령 실행 |
| `10_db_engine.ps1` | DB 로드·검색, CSV/XLSX 갱신, 내장 배치 생성 |
| `20_netclient6.ps1` | Win32 Edit 컨트롤에서 NetClient6 정보 읽기 |
| `30_network_wifi.ps1` | 어댑터, 무선 인증, 현재 시스템 설정 조회 및 폴백 |
| `40_ipv4_3062.ps1` | IPv4 적용·검증, 유선 리셋, 개통 Ping과 3062 보고 카드 |
| `50_workflows.ps1` | 대시보드, 백업·복원·수동 설정, DB 조회·갱신, 등록 도우미 |
| `60_gui_winforms.ps1`, `61_gui_actions.ps1` | WinForms 화면, 이벤트, 비동기 작업 및 상태 표시 |
| `70_entry.ps1` | WinForms 및 콘솔 실행 분기 |

## 고정 표준값과 관리번호

| 항목 | 설정값 |
| --- | --- |
| 서브넷 | `255.255.255.0 (/24)` |
| 기본 / 보조 DNS | `10.71.1.5` / `210.122.171.5` |
| Wi-Fi SSID | `ASAN` |
| 개통 확인용 백업 서버 | `172.25.152.232` |
| 유지보수실 | 내선 `3062` |

관리번호는 `C` + 숫자 6자리 + 기종 코드 2자리입니다. 입력은 대문자로 정규화하고 끝자리 `_`를 제거합니다. 신규 관리번호 표준은 기종 코드가 영문 1자와 숫자 1자인 형식입니다.

| 구분 | 기종과 예외 |
| --- | --- |
| 재활용 | `S8`, `S9`, `D1`, `H1`, `H2`, `H7`, 2024년형 `C24xxxxH3` |
| 폐기 | `S5`, `H4`, `H5`, `H6`, `H8`, `S4`, `H0`, `HS`, `HD`, `C13xxxxH3`·`C14xxxxH3`를 포함한 2024년형 외 `H3` |
| 기타 | 표준 양식에 맞으나 위 분류에 없는 기종 |

## 현장 작업 순서

1. **기존 PC 백업**에서 네트워크, 컴퓨터 이름, NetClient6 값과 자산 DB 매칭을 확인합니다. 바탕화면, `C:\`, `D:\` 중 사용할 수 있는 로컬 저장 위치를 선택합니다.
2. **새 PC 복원 및 수정**에서 자동 탐색된 JSON을 열거나 수동으로 입력합니다. 동일 IP 자산이 여러 대면 부서와 위치를 비교해 선택합니다. 관리번호, 작업그룹, IPv4, 어댑터와 게이트웨이를 확인한 뒤 적용합니다. 유선은 랜선 상태를 확인하고, 무선은 `자동설정.exe`와 `ASAN` 연결 안내를 따릅니다. 개통 실패 시 내선 3062 보고 카드를 복사하고 재검증합니다. 설정 후 넷클라 등록, 로컬 백업 정리, 재부팅 여부를 확인합니다.
3. **DB 검색 및 갱신**에서 구·신 관리번호와 IP를 검색하거나 `.xlsx`·`.csv` 작업표를 선택합니다. 고정 로컬에서 실행한 배치는 원본을 백업한 뒤 갱신합니다. USB나 공유폴더에서 시작하면 로컬 바탕화면에 새 배치를 저장합니다.
4. **유지보수 및 빠른 도구**에서 유선 어댑터 리셋, 개통 Ping, 네트워크 연결, 시스템 속성, 넷클라 등록 도우미와 작업 로그를 엽니다. `F5`로 상태를 갱신하고 `Alt+R`, `Alt+B`, `Alt+U`로 각각 어댑터 재탐색, 유선 리셋, DB 갱신을 실행합니다.

## 버전, 빌드, 오프라인 검증

`VERSION`은 `MAJOR.MINOR.PATCH` 형식의 기준입니다. 호환성을 깨는 변경은 MAJOR, 하위 호환 기능 추가는 MINOR, 하위 호환 오류 수정은 PATCH를 올립니다. 버전을 변경할 때 `00_config.ps1`의 `$AppVersion`, `launcher.bat` 시작 로그, Git 태그를 `v{VERSION}` 형식으로 맞춥니다. 빌드는 두 소스의 버전 일치를 검사합니다.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\build.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\build.ps1 -EmbedDb
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\test.ps1
```

`-EmbedDb` 빌드는 `dist\Asan_PC_NetConfig.bat`를 생성합니다. 테스트는 내장 DB를 메모리에서 검증하고, 네트워크·컴퓨터 이름·작업그룹 변경은 모의 호출로 실행합니다. WinForms 스모크 테스트는 Windows 대화형 세션에서 네 탭, 1040×720 및 960×640 레이아웃과 정상 종료를 확인합니다. 배포 파일의 SHA-256은 릴리즈의 `SHA256SUMS.txt`에서 확인할 수 있습니다.
