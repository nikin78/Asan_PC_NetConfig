# AGENTS.md — Asan_PC_NetConfig

## 1. 언어 및 자율 실행 원칙
- 모든 설명과 보고는 **한국어**로 10줄 이내로 간결하게 작성한다.
- 워크스페이스 내 코드 수정, 빌드, 테스트, 커밋, 푸시는 중간 승인 질문 없이 자율적으로 진행한다. `--force`는 금지한다.
- 변경 폭이 크거나 사전 확인이 필요한 구간은 직전 정상 상태를 `git commit`(원격 설정 시 `git push`, `--force` 금지)으로 백업한 뒤 계속 진행한다.
- **개발 PC 절대 보호:** 실제 IP/DNS/NIC 변경(`netsh`, `Set-NetIP*`, `Disable-NetAdapter`), 컴퓨터명/작업그룹 변경(`Rename-Computer`, `Add-Computer`), 실제 재부팅, 워크스페이스 외부 삭제는 절대 실행하지 않는다.

## 2. 토큰 절약 — 대용량/생성 파일 전체 읽기 금지
- 아래 파일의 전체 본문은 절대 읽지 않는다:
  - `data/Asan_AssetDB.csv` (스키마 확인 시 헤더만 조회)
  - `reference/Asan_PC_NetConfig_v5.1.txt` (구버전 레거시)
  - `dist/Asan_PC_NetConfig*.bat` (빌드 결과물, 예: `dist/Asan_PC_NetConfig_v0.9.2.bat`)

## 3. 절대 준수 기술·보안·도메인 제약
- **Zero USB Write & 흔적 제거:** USB·공유폴더(원본 경로)에 1바이트도 쓰지 않는다. 스테이징은 로컬 `C:\Users\Public\AsanNetCfg`(1차 실패 시 `ProgramData\AsanNetCfg` 등 검증된 고정 로컬 디스크 폴백)만 사용하고 정상 종료 시 세션 폴더를 완전 삭제한다. 내장 DB는 디스크에 풀지 않고 RAM(`MemoryStream` + `GZipStream`)에서만 해제한다.
- **배치 헤더(`src/launcher.bat`):** Pure ASCII, CRLF, 캐럿(`^`)·파이프(`|`) 금지, `rem` 내 `.csv`/`&` 금지, 마커 분할 결합(`'##__POWERSHELL_'+'PAYLOAD__'`, `'##__EMBEDDED_'+'ASSET_DB__'`). 최종 배포 `.bat`은 **UTF-8(No BOM) + CRLF**.
- **PowerShell 5.1 / C# 5.0 엄격 호환:**
  - `New-Object Type($arg)` 금지(반드시 `-ArgumentList`), `Import-Csv -LiteralPath` 금지, PS 7+ 문법(`?:`, `??`, `&&`, `||`, `-AsByteStream`) 금지.
  - `Add-Type` 인라인 C#은 **C# 5.0 문법만** 사용(`$""`, `?.`, `nameof` 금지)하고 핸들/COM 누수를 방지한다.
  - `netsh interface ipv4`는 숫자 `InterfaceIndex`, `netsh wlan`은 `Invoke-NativeCommandCP949`, 모든 `Read-Host`는 `([string](Read-Host ...)).Trim()`.
- **WMI 손상 PC 대응:** 골든 이미지 복제 PC에서 `Win32_ComputerSystem`, `NetAdapter`, `NetTCPIP` CIM 호출 실패 시 크래시 없이 레지스트리/.NET/`netsh` 폴백으로 동작해야 한다.
- **도메인·자산 DB 고정 규칙:**
  - 네트워크는 /24를 사용한다. DNS, Wi-Fi SSID, 연결 확인 서버, 지원 내선은 `Process → User → Machine 환경 변수 → 실행 폴더 site.local.json → -EmbedDb/-SiteConfig 내장 기본값` 순으로 로드하며, Git 추적 파일에는 `config/site.sample.json` 더미 값만 유지한다 (README 참조).
  - 기종 분류: 재활용(`S8, S9, D1, H1, H2, H7` + **2024년형 `C24xxxxH3`**) / 폐기(`S5, H4, H5, H6, H8, S4, H0, HS, HD` + **구형 `C13/C14xxxxH3`**).
  - 끝자리 `_` 자동 제거, `DB_IP` 중복(216개 IP) 시 첫 1건 맹목 덮어쓰기 금지(다건 매칭 시 사용자 선택 또는 명확 안내).
  - Find-AsanWifiSetupExe는 지정된 하위 폴더의 제한된 깊이만 탐색한다.
- **NetClient6 규칙:** UIA 금지(실기 0건), `n6cfg.db` 변조·직접 주입 금지. `NC6_LiveProbe_Guide.md`의 검증된 Win32 `Nc6Win32Probe` 패턴(`EnumChildWindows` + `GetClassName` + `GetDlgCtrlID` + `WM_GETTEXT` + **`ClassName == "Edit"` 필터**)을 이식해 `1070`(관리번호), `1085`(사용부서), `1087`(설치장소), `1089`(세부위치), `1050`(사번), `1051`(사용자명), `1053`(부서명), `1055/1057/1059/1061/1063`을 읽는다.

## 4. 완료 검증 기준
- 모든 수정 후 `scripts/build.ps1` 및 `scripts/build.ps1 -EmbedDb` 통과, `scripts/test.ps1`(Phase 3 신설 후) 100% PASS를 확인한다.
