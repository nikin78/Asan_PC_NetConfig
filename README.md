# Asan PC NetConfig

Windows PC 교체 전후에 네트워크와 자산 정보를 백업하고 복원합니다. **현재 버전 v0.10.0**

[![최신 릴리즈](https://img.shields.io/github/v/release/nikin78/asan_pc_netconfig)](https://github.com/nikin78/asan_pc_netconfig/releases/latest)
[![MIT License](https://img.shields.io/badge/license-MIT-blue)](https://github.com/nikin78/asan_pc_netconfig/blob/main/LICENSE)
[![Windows 10/11 · PS 5.1](https://img.shields.io/badge/Windows%2010%2F11-PowerShell%205.1-006769)](https://github.com/nikin78/asan_pc_netconfig#요구-환경)

## 빠른 시작

1. [Releases](https://github.com/nikin78/asan_pc_netconfig/releases/latest)에서 버전이 붙은 배치 파일을 받습니다.
2. `Asan_PC_NetConfig_v0.10.0.bat`를 더블클릭하고 관리자 권한 요청을 승인합니다. GUI 작업 로그는 창 아래쪽의 **상세 로그 보기**에서 확인할 수 있습니다.
3. 대화형 CLI는 명령 프롬프트에서 `Asan_PC_NetConfig_v0.10.0.bat --cli`로 실행합니다.

![합성 샘플 PC를 사용한 Asan PC NetConfig 백업 화면 예시](docs/images/gui_overview.svg)

```mermaid
flowchart LR
    A["기존 PC · JSON 백업"] --> B["새 PC · 자산 확인 및 복원"]
    B --> C["게이트웨이·DNS·서버 응답 확인"]
    C -->|응답 실패| D["지원 내선에 IPv4·MAC 보고"]
    C -->|응답 확인| E["개통 확인 · NetClient6 자동입력"]
    D --> C
```

## 기능과 설정

- 현재 PC와 NetClient6 창에서 읽은 설정을 로컬 JSON에 백업합니다.
- 백업에서 고정 IPv4(/24), DNS, PC 이름과 작업그룹을 복원합니다.
- 자산 DB에서 교체 번호를 조회하고, 같은 IP에 여러 자산이 있으면 후보를 제시합니다.
- 유선·무선 연결을 점검하고 필요 시 지원 내선에 전달할 개통 보고 카드를 표시합니다.
- 개통 Ping 통과 시 로컬 `n6iclient_*.exe` 설치 파일을 탐색·실행하고 쓰기 가능한 Win32 `Edit` 컨트롤만 검증 입력한 뒤(저장 자동 클릭 없음), 좌·우 자동 도킹 보조 창에서 수동 입력 항목 복사와 재시도를 지원합니다.

| 항목 | 적용 방법 |
| --- | --- |
| 외부 CSV | 배치와 같은 폴더에 `Asan_AssetDB.csv`를 두면 내장 DB보다 우선합니다. [UTF-8 CSV 형식](data/Asan_AssetDB.sample.csv) |
| 현장값 우선순위 | Process → User → Machine 환경 변수 → 배치와 같은 폴더의 `site.local.json` → 빌드 내장값 |
| DNS · Wi-Fi | `ASAN_DNS_PRIMARY`, `ASAN_DNS_SECONDARY`, `ASAN_WIFI_SSID` |
| 연결 확인 · 지원 | `ASAN_BACKUP_SERVER`(IPv4), `ASAN_SUPPORT_EXTENSION`(숫자 내선) |

누락된 설정은 GUI 상단과 해당 작업을 시작할 때 표시됩니다. [현장 설정 JSON 예시](config/site.sample.json)

## 요구 환경

Windows 10/11, Windows PowerShell 5.1, 관리자 권한이 필요합니다. 내장 DB는 메모리에서 해제하고 로컬 스테이징 세션은 정상 종료 시 삭제합니다.

다운로드 무결성은 `Get-FileHash .\Asan_PC_NetConfig_v0.10.0.bat -Algorithm SHA256`의 결과를 `SHA256SUMS.txt`와 비교해 확인합니다.

## 빌드와 테스트

```powershell
.\scripts\build.ps1
.\scripts\build.ps1 -EmbedDb
.\scripts\test.ps1
Invoke-ScriptAnalyzer -Path .\src -Recurse -Severity Error,Warning
Invoke-ScriptAnalyzer -Path .\scripts -Recurse -Severity Error,Warning
```

기본 출력은 `dist\Asan_PC_NetConfig_v0.10.0.bat`입니다. `-EmbedDb`에는 `data\Asan_AssetDB.csv`와 `config\site.local.json`이 필요합니다.
현장값만 내장하려면 `-SiteConfig`를, 설정 파일을 따로 지정하려면 `-SiteConfigPath`를 사용합니다.

공유 폴더나 이동식 매체에서 `[U]`로 DB를 갱신하면 버전과 날짜가 붙은 배치를 로컬 바탕화면에 저장합니다.

## 주의사항

승인된 PC에서 실행하고 적용 전에 백업을 확인하세요. 복원 중 네트워크, PC 이름, 작업그룹이 바뀌며 재부팅을 요청할 수 있습니다.
이 소프트웨어는 보증 없이 현 상태(AS IS)로 제공됩니다.

버그는 민감 정보를 제거한 재현 절차와 함께 [GitHub Issues](https://github.com/nikin78/asan_pc_netconfig/issues)에 등록해 주세요. [MIT 라이선스](LICENSE)
