# Asan_PC_NetConfig (아산병원 망분리 PC 네트워크·관리번호·작업그룹 마이그레이션 도구) 인수인계 명세서

---

## 1. 프로젝트 개요 및 최종 목표

### 1.1 프로그램 목적
서울아산병원 망분리(Windows 10 → Windows 11 교체 및 업그레이드) 현장 작업 시, 기존 PC의 **고정 IPv4/DNS, 컴퓨터 이름(전산비품관리번호), 작업 그룹(Workgroup), 유/무선 연결 정보, 넷클라이언트(NetClient6) 자산·사용자 정보**를 로컬에 안전하게 백업하고, 신규/업그레이드 PC(오프라인 초기 부팅 상태)에서 **아산병원 자산 DB 및 기종별 교체·재활용 규칙에 맞춰 검증·수정·복원**하는 단일 파일 기반 현장 자동화 도구이다. *(프린터 마이그레이션 도구 `Asan_Printer_Manager.bat`과는 별도의 선행 작업용 독립 스크립트)*

### 1.2 실행 환경 및 의존성
* **대상 OS:** Windows 10 (기존 백업 대상) 및 Windows 11 (신규 교체/업그레이드 복원 대상) — 한글 Windows 환경 기준
* **런타임 의존성:** Windows 내장 `cmd.exe` + **Windows PowerShell 5.1** 및 기본 .NET Framework (`user32.dll` P/Invoke 포함)만 사용 (외부 모듈, 인터넷 연결, 별도 런타임 사전 설치 불필요)
* **권한:** **관리자 권한(Administrator) 필수** — 실행 시 자동 UAC 승격
* **보안/현장 특수 환경:**
  * **BSone (매체제어):** USB 쓰기 차단 정책이 활성화되어 있으므로 **USB 및 네트워크 실행 경로에는 단 1바이트도 기록하지 않아야 함 (Zero USB Write)**
  * **파수(Fasoo) DRM:** 사내 PC에 저장된 `.xlsx` 원본 일정표가 DRM 암호화되어 있을 수 있음
  * **지니안(Genian) NAC:** 신규/교체 PC에 IP를 넣으면 보통 자동 개통되나, 간헐적으로 MAC 미등록 또는 IP 블락으로 통신이 막힐 수 있음 (내선 `3062` 유지보수실 전화 해제 요청 후 어댑터 리셋 필요)
  * **V3 / NetClient6 커널 보호 드라이버:** 백그라운드 에이전트 파일·DB(`n6cfg.db`) 외부 변조 감시

### 1.3 사용자 시나리오 (현장 동선)
1. **기존 PC 백업 (온라인/오프라인 무관):**
   * USB, 공유 폴더 또는 로컬에서 `Asan_PC_NetConfig.bat` 실행 → `[1] 백업` 선택 → `바탕화면`, `C:\`, `D:\` 중 로컬 경로를 선택해 `AsanNetBackup_컴퓨터명(IP).json` 1개 파일 생성.
   * **NetClient6 자동 보강:** PC 이름이 관리번호 양식이 아니거나, 사번·세부위치 백업이 필요할 때 `n6clientui.exe`의 Win32 `Edit` 컨트롤에서 **전산비품관리번호·사번·세부위치·사용부서·설치장소**를 함께 읽어 JSON에 저장.
   * 작업자가 사용자 데이터(`D:\`, 바탕화면, Outlook 폴더 등)와 함께 JSON 파일을 새 환경으로 이동.
2. **신규/업그레이드 Win 11 PC 복원 (오프라인 부팅 직후):**
   * 백업 JSON 파일을 새 PC의 바탕화면(`C:\`, `D:\` 가능)에 배치 → `Asan_PC_NetConfig.bat` 실행 → `[2] 복원 및 수정` 선택.
   * **자동 관리번호 매칭:** 구 관리번호(PC명 → NetClient6 추출 번호 → IP DB 일치 `OldID` 승계 순)로 내장 자산 DB를 조회해 교체용 신규 관리번호를 자동 제안 (재활용 재출고 끝자리 `_` 자동 제거). DB 미매칭 시 기종별(재활용 vs 폐기) 규칙에 따라 분기.
   * **유/무선 분기:** 유선은 랜선 물리 연결 여부 경고 게이트 통과, 무선은 `wifi\자동설정.exe` 설치 → `ASAN` 정식 와이파이 사번/비번 인증 확인 완료 후 고정 IP 복원.
   * **4중 IPv4 적용 및 개통 점검:** 고정 IP/서브넷/게이트웨이/DNS 적용 → 영구 레지스트리 및 활성 OS 스택 실시간 검증 → IP 충돌(`Duplicate`) 및 Ping 개통 점검 → 차단 시 내선 `3062` 보고 카드(IP·MAC·관리번호) 출력 및 통화 후 `[B]` 어댑터 리셋·재검증.
   * **시스템 설정 및 넷클라 등록 보조:** 작업 그룹 변경 → 컴퓨터 이름 변경 및 레지스트리 예약 사후 검증 → 필요 시 넷클라 등록용 3대 항목(`신규 관리번호` / `사번` / `세부위치`) 원클릭 클립보드 복사 → 임시 백업 JSON 정리 여부 확인 → 즉시 재부팅.
3. **사후 보안 흔적 제거:**
   * 스크립트 정상 종료 시 로컬 스테이징 폴더(`C:\Users\Public\AsanNetCfg`) 내 임시 `.ps1`, 자산 DB 및 스크립트 사본을 모두 자동 삭제.

---

## 2. 핵심 기능 명세

### 2.1 아산병원 표준 네트워크 고정값
* **서브넷 마스크:** `255.255.255.0` (PrefixLength `24`)
* **기본 DNS:** `10.71.1.5`
* **보조 DNS:** `210.122.171.5`
* **기본 게이트웨이:** IPv4(`A.B.C.x`) 기준 동일 C-Class 대역이면 백업 게이트웨이 유지, 아니면 `A.B.C.1` 자동 계산 *(특수 VLAN `.254` 등 대응을 위해 최종 확인 화면 `[5]`에서 수동 수정 허용)*
* **개통 점검용 Ping 대상:** 기본 게이트웨이, 기본 DNS(`10.71.1.5`), 사내 백업/공유 서버(`172.25.152.232`)

### 2.2 아산병원 관리번호 양식 및 기종 판별 규칙
* **양식 정규식:**
  * 신규/입력 표준 양식: `^C\d{6}([A-Z]\d)$` (총 9자리: 앞 `C` + 숫자 6자리 + 영문 1자리 + 숫자 1자리, 예: `C170116H6`, `C260170D8`)
  * 기존 구형 호환 양식: `^C\d{6}([A-Z][A-Z0-9])$` (실제 DB 내 구형 `HS` 기종 96건 호환)
* **기종 코드(끝 2자리) 분류:**
  * **업그레이드 / 수거 시 재활용 대상:** `S8`, `S9`, `D1`, `H1`, `H2`, `H7`
  * **무조건 신규 PC(D8 등) 교체 후 폐기 대상:** `S5`, `H4`, `H5`, `H6`, `H8` *(+ 실제 DB 확인 구형 교체 대상: `S4`, `H0`, `H3`, `HS`)*
* **복원 시 관리번호 결정 분기 (우선순위 순):**
  1. **기준 구 관리번호 확보:** 1순위 백업된 PC명(표준 양식인 경우) → 2순위 백업 JSON에 기록된 NetClient6 `전산비품관리번호` → 3순위 DB `DB_IP` 일치 시 해당 레코드의 `OldID` 자동 승계.
  2. **DB 조회 (1순위 `OldID` 일치 → 2순위 `DB_IP` 일치):**
     * **DB에 유효한 `NewID` 존재 시:** 해당 `NewID`를 기본 적용 제안 (`Enter/Y`=적용, `N`=직접 입력, 재활용 기종은 `K`=기존 번호 유지 선택지 추가).
     * **끝자리 언더바(`_`) 자동 제거 규칙:** 아산병원 작업팀 DB에서 회수 후 재활용 재출고된 관리번호는 중복 방지를 위해 끝에 `_`가 붙어 있음 (예: `C190274S8_`, 411건). 실무 현장 입력값에서는 **무조건 끝자리 `_`를 제거한 정식 번호(`C190274S8`)를 사용**하며, 화면에 *"재활용 재출고(끝자리 '_' 자동 제거 완료)"* 안내 표시. 수동 입력 시에도 끝자리 `_` 자동 제거.
  3. **DB에 `NewID` 없음 + 양식 불일치:** 무조건 새 관리번호 입력 강제.
  4. **DB에 `NewID` 없음 + 폐기 대상 기종:** 빨간색 경고 출력 후 무조건 새 관리번호 입력 강제.
  5. **DB에 `NewID` 없음 + 재활용 대상 기종:** 현재 작업이 **`[1] 업그레이드 (기존 관리번호 유지)`**인지 **`[2] PC 본체 교체 (새 관리번호 입력)`**인지 질문 후 분기.
  6. **폐기 기종 수동 입력 방지:** 사용자가 새 관리번호로 폐기 대상 기종 코드를 입력하면 경고 후 재확인.

### 2.3 자산 DB 구조, 단일 파일 내장 및 자체 갱신 (`[U]`)
* **원본 데이터 출처:** 아산병원 망분리 일정표 Excel(`.xlsx`) 내 **주간 작업대상목록** + **야간 작업대상목록** 시트 통합 (`XXXX사용안함XXXX` 시트는 반드시 제외).
  * 기준 데이터 통계(`cmyoo_1113`): 총 **9,840대** 고유 `OldID` / 유효 매칭 `NewID` **4,576건** / 끝자리 `_` 정제 **411건**.
  * 정제 CSV 스키마: `OldID,NewID,ReissuedFlag,WorkType,Shift,Dept,Location,DB_IP`
  * 데이터 정제 예외 처리:
    * `신규 관리번호` 열에 오기입된 날짜 문자열(`26.07.22`, `2026-08-19` 등)은 `^C\d{6}[A-Z]\d_?$` 정규식으로 제외.
    * 주간 시트 말미 대체열(`Unnamed: 39`) 및 야간 시트 보조열(`교체작업필요사항/신규 관리번호`) 폴백 참조.
    * `IP` 열에 비정상 문자열(`-`, `X`, `확인불가`, `없음`, `CCTV PC` 등)이 섞여 있으므로 유효한 IPv4 형식만 IP 조회 인덱스에 적재.
    * 주간·야간 중복 `OldID` 병합 시 `NewID`/부서/위치/IP 중 비어 있지 않은 값을 보존.
* **단일 파일 내장 아키텍처 (Step 3 구현 대상):**
  * 정제 CSV(원본 ~844.5 KB)를 **GZip(level 9) + Base64(약 169.4 KB)**로 압축해 `.bat` 파일 최하단 `##__EMBEDDED_ASSET_DB__` 마커 아래에 내장.
  * 실행 시 디스크에 CSV를 풀지 않고 **메모리(RAM)에서 `MemoryStream` + `GZipStream`으로 직접 해제**하여 0.3초 이내 로드.
  * 실행 폴더·바탕화면에 외부 `Asan_AssetDB.csv`가 별도로 놓여 있으면 임시 오버라이드(외부 파일 우선 로드) 지원.
* **`[U]` 자체 DB 갱신기 (Step 4 구현 대상):**
  * 정제 CSV, 원본 주간·야간 CSV, 또는 **원본 `.xlsx` 엑셀 파일 직접 선택** 지원.
  * **`.xlsx` 2중 파싱 엔진:**
    * 1차(고속/엑셀 불필요): 순수 .NET `System.IO.Compression.ZipArchive` + `System.Xml.XmlReader` 스트리밍 파서로 주간/야간 시트 자동 탐색 및 2단 헤더 파싱.
    * 2차(파수 DRM 암호화 대응 폴백): 1차 ZIP 열기 실패 시 로컬에 설치된 `Excel.Application` COM 객체로 읽어 파수 자동 복호화 통과.
  * **저장 분기 (USB 쓰기 금지 준수):** 스크립트가 로컬 고정 디스크(`DriveType = Fixed`)에 있으면 자기 자신을 갱신, USB/이동식/네트워크 경로에서 실행 중이면 **로컬 바탕화면에 갱신본 `.bat` 생성**.

### 2.4 네트워크 어댑터 필터링 및 유/무선 전용 절차
* **어댑터 엄격 필터링:** `NdisPhysicalMedium`, `PnPDeviceID`(`BTH\`, `BTHENUM\`, `ROOT\`, `SWD\`), 이름·설명 기반으로 **블루투스(PAN), Wi-Fi Direct, Loopback, vEthernet, VMware, VirtualBox, Hyper-V, VPN(TAP/Wintun/WireGuard/OpenVPN/Cisco/Fortinet/Pulse/Juniper/Check Point), WAN Miniport, Teredo, ISATAP, 6to4, WWAN, RNDIS**를 완전히 제외. 순수 물리 유선 LAN과 물리 Wi-Fi만 감지 및 선택 목록에 표시.
* **유선(Ethernet) 랜선 물리 미연결 경고:**
  * 어댑터 상태가 `Up`이 아니면(Disconnected 등) **① 메인 대시보드 상단**, **② 복원 최종 확인 화면**, **③ IP 적용 직전 게이트** 3곳에 붉은색 경고 표시.
  * 적용 직전 게이트에서는 `[Enter]`(랜선 연결 후 재확인) / `[F]`(미연결 상태로 영구 설정만 선기록) / `[Q]`(취소) 분기 제공.
* **무선(Wi-Fi) 자동 감지 및 아산병원 표준 복원 절차:**
  * 백업 시 활성 IP가 Wi-Fi 어댑터이면 JSON에 `ConnectionType: "WIFI"`, `WifiSSID` 저장.
  * 복원 시 무선 대상이면 고정 IP 적용 **이전에** 아래 절차 강제 선행:
    1. `WlanSvc` 서비스 기동 및 비활성화된 Wi-Fi 어댑터 자동 활성화.
    2. 이미 정식 `ASAN`에 연결되어 있으면 건너뛰기 옵션 제공.
    3. `wifi\자동설정.exe` 자동 탐색(탐색 범위는 `C:\Users\admin\드라이버*`, `win10*`, `win11*`, `wifi*`, `바탕화면\admin`, `C:\admin`, 원본 실행 폴더로 한정해 1초 이내 탐색) 및 `-Wait` 실행.
    4. `ASAN` 프로파일 연결 트리거 + `ms-availablenetworks:` 팝업 실행 → 사용자가 새로 뜨는 로그인 창에 **병원 사번/비밀번호** 입력 대기.
    5. CP949 디코딩 기반 `netsh wlan show interfaces`로 **정확히 `SSID == ASAN`**(`ASAN_Guest` 등 게스트망은 빨간 경고로 차단) 연결이 확인된 뒤에만 IPv4 복원 단계로 진입.
    6. 무선 IPv4 적용 시에는 802.1X 인증 세션 유지를 위해 어댑터를 강제 Disable하지 않고 반영 확인(미반영 시에만 `ASAN` 재접속 시도).

### 2.5 IPv4 4중 강화 적용 엔진, 실시간 검증 및 내선 3062 대응
* **미반영 방지 4중 적용 엔진:**
  1. `ActiveStore` + `PersistentStore` 양쪽에서 기존 DHCP, IPv4, 기본 게이트웨이(`0.0.0.0/0`) 완전 초기화.
  2. **숫자 인터페이스 인덱스(`$ifIdx`)**를 사용하여 4중 교차 적용:
     * 1차: `netsh interface ipv4` (`name=$ifIdx`, persistent + active)
     * 2차: `New-NetIPAddress` / `Set-DnsClientServerAddress`
     * 3차: WMI/CIM `Win32_NetworkAdapterConfiguration` (`EnableStatic`, `SetGateways`, `SetDNSServerSearchOrder`)
     * 4차: 앞선 3단계가 레지스트리에 기록하지 못했을 때만 `HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\{GUID}` 직접 보정.
  3. 유선 어댑터 강제 리셋(`Disable-NetAdapter` → 1.5초 → `Enable-NetAdapter`) + 최대 6초 폴링 검증.
  4. **2중 검증:** ① 영구 TCP/IP 레지스트리 설정 일치 여부 + ② 활성 OS 스택(IP·GW·DNS) 일치 여부 + **`AddressState = Duplicate`(IP 충돌) 감지**.
  5. 미반영 시 IP를 클립보드에 자동 복사하고 `[R]`(재적용) / `[N]`(`ncpa.cpl` 열기) / `[Enter]`(계속) 제공.
* **개통 점검 및 내선 3062 대응 흐름 (Step 2 구현 대상):**
  * IPv4 적용 직후 게이트웨이, DNS(`10.71.1.5`), 백업서버(`172.25.152.232`)로 1회 Ping 수행.
  * **정상 개통 시:** 별도 중단 없이 작업그룹/컴퓨터명 변경으로 직행.
  * **개통 차단(Ping 실패) 시에만 `3062 보고 카드` 출력:** 전화 보고용으로 **[적용 IP / 현재 PC 물리 MAC 주소 / 구→신 관리번호]**를 크게 표시하고 *"유지보수실(내선 3062)에 망분리 작업 MAC 등록 또는 IP 블락 해제 요청 후, 통화 완료 시 `[B]`를 누르세요"* 안내.
  * **`[B]` 어댑터 리셋 및 재검증:** 유선 어댑터 `사용 안 함 → 사용` 재시작 후 3~5초 대기 → Ping 재검증 수행 (메인 메뉴에도 `[B]` 상시 배치).

### 2.6 작업 그룹 및 컴퓨터 이름 변경·검증
* 반드시 **작업 그룹 먼저 변경** (`Add-Computer -WorkgroupName` + WMI `JoinDomainOrWorkgroup` 폴백), 이어서 **컴퓨터 이름 변경** (`Rename-Computer -Force` + WMI `Rename` 폴백).
* 변경 직후 `HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ComputerName` 값을 다시 읽어 예약 성공 여부를 사후 검증하고, 실패 시 경고 및 `sysdm.cpl` 수동 열기 옵션 제공.
* 완료 후 임시 백업 JSON 파일 삭제 여부 질문 및 즉시 재부팅(`Restart-Computer -Force`) 확인.

### 2.7 NetClient6 실환경 연동 명세 (사내망 실기 검증 완료)
실제 사내망 PC(`NC6_LiveProbe_Masked.txt`)에서 프로브한 결과, **UI Automation(UIA)은 0건(사용 불가)**으로 확인되었고, **Win32 MFC `EnumChildWindows` + `GetDlgCtrlID` + `WM_GETTEXT` 방식이 100% 모든 필드를 정확히 추출함**을 검증 완료하였다.

* **대상 프로세스 및 다이얼로그 구조:**
  * 실행 파일: `C:\Program Files (x86)\NetClient6\n6clientui.exe` (프로세스명: `n6clientui`, 창 제목: `NetClient6 Agent`)
  * 기본정보 페이지 컨테이너: `CtrlId=5025` (`NDlgPageContainer:...`) → 하위 다이얼로그 `CtrlId=5034` (`#32770`)
* **확정된 Win32 `Edit` 컨트롤 ID 매핑표 (모두 `[VIS]` 상태, `WM_GETTEXT`로 즉시 읽기 가능):**

| 구분 | 항목명 | `Edit` `CtrlId` | 짝 라벨 `CtrlId` (`Static`) | 중복 ID 주의사항 |
| :--- | :--- | :---: | :---: | :--- |
| **자산 정보** | **전산비품관리번호** | **`1070`** | `1069` (`전산비품관리번호:`) | 고유 (`Edit` 필터 권장) |
| **자산 정보** | **사용부서** | **`1085`** | `1072` (`사용부서:`) | 고유 |
| **자산 정보** | **설치장소** | **`1087`** | `1086` (`설치장소:`) | 숨김 탭에 `Static` 중복 존재 → **`ClassName == "Edit"` 필수** |
| **자산 정보** | **세부위치** | **`1089`** | `1088` (`세부위치:`) | 고유 |
| **사용자 정보** | **사번** | **`1050`** | `1046` (`사 번:`) | 고유 |
| **사용자 정보** | **사용자 명** | **`1051`** | `1047` (`사용자 명:`) | 고유 |
| **사용자 정보** | **부서명** | **`1053`** | `1049` (`부 서 명:`) | 숨김 탭에 `Button` 중복 존재 → **`ClassName == "Edit"` 필수** |
| **네트워크** | **IP 주소** | **`1055`** | `1054` (`IP 주소:`) | 고유 |
| **네트워크** | **서브넷 마스크** | **`1057`** | `1056` (`서브넷 마스크:`) | 고유 |
| **네트워크** | **게이트웨이** | **`1059`** | `1058` (`게이트웨이:`) | 고유 |
| **네트워크** | **DNS 서버** | **`1061`** | `1060` (`DNS 서버:`) | 숨김 탭에 `Button` 중복 존재 → **`ClassName == "Edit"` 필수** |
| **네트워크** | **장비 ID** | **`1063`** | `1062` (`장비 ID:`) | 숨김 탭에 `Button` 중복 존재 → **`ClassName == "Edit"` 필수** |

* **추출 실행 규칙:**
  1. **필터 조건 필수:** 숨겨진 탭 페이지의 `Button`/`Static`과 `CtrlId`가 일부 겹치므로, 반드시 **`ClassName -eq 'Edit'`** (및 `Visible -eq $true` 또는 부모 `CtrlId=5034` 하위) 조건으로 필터링해 읽을 것.
  2. **자동 창 제어:** 백업 시 `n6clientui`가 이미 열려 있으면 그대로 읽기만 하고 창을 닫지 않음. 닫혀 있으면 `C:\Program Files (x86)\NetClient6\n6clientui.exe`를 실행해 `CtrlId=1070`(전산비품관리번호) 또는 `CtrlId=1050`(사번) 값이 채워질 때까지 최대 4~5초 폴링 후 읽고, 스크립트가 직접 띄운 창만 정상 종료(`CloseMainWindow()`).
  3. **PC 이름 우선 정책:** 원래대로 PC 이름(`$env:COMPUTERNAME`)에서 관리번호를 우선 확인하되, **PC 이름이 표준 관리번호 양식이 아닌 경우 NetClient6 `CtrlId=1070`에서 추출한 `전산비품관리번호`를 자동 채택**. PC 이름이 정상이더라도 NetClient6에서 `사번(1050)`·`세부위치(1089)`·`사용부서(1085)`·`설치장소(1087)`를 함께 백업 JSON에 기록.
  4. **보조 확인 경로 (참고):** 레지스트리 `HKLM:\SOFTWARE\WOW6432Node\Dr.Soft\NetClient6`에 `UID`(장비ID), `LocalIP`, `OnLine` 존재. `C:\ProgramData\Dr.Soft\NetClient6\n6agent.exe.log` 및 `n6clientui.exe.log`에도 관리번호가 평문 기록되나 로그 로테이션으로 유실될 수 있으므로 **Win32 `n6clientui.exe` 추출을 1차 주력 수단**으로 사용.
* **새 PC 복원 시 정책 (`[넷클라 등록 도우미]`):**
  * `n6cfg.db`는 암호화 + 커널 드라이버(`nxpm64.sys`, `n6fp64.sys`) 보호 + 서버 실시간 `[조회]→[저장]` 필수 및 하드웨어 `EquipCode` 종속 구조이므로 **DB 직접 주입 절대 금지**.
  * 대신 복원 완료/메뉴에서 **`신규 관리번호` / `백업된 사번` / `백업된 세부위치`**를 표시하고 키 하나로 클립보드에 순서대로 복사해 붙여넣기만 할 수 있는 **`[넷클라 등록 도우미]`** 기능 제공.

---

## 3. UI/UX 및 입출력 구조

### 3.1 화면 구성 (콘솔 TUI, UTF-8 색상 대시보드)
* **메인 대시보드 상단 상태 영역:**
  * 유선 랜선 물리 미연결 시 최상단 붉은색 경고 배너
  * 현재 컴퓨터명 + `[기종 판별 태그]` + `(재부팅 후 변경 예정: ...)` 표시
  * 현재 작업 그룹, 감지된 연결(`[유선 LAN]` 또는 `[무선 Wi-Fi]` + 상태/SSID), 현재 IPv4/GW + `[고정 IP / DHCP]`
  * 관리번호 DB 상태 (`내장 DB` 또는 `외부 CSV 오버라이드`, 총 대수 및 매칭 건수)
* **메인 메뉴 키맵:**
  * `[1]` 기존 PC 설정 로컬 백업 (`바탕화면` / `C:\` / `D:\` 선택 + NetClient6 Win32 자동 추출)
  * `[2]` 새 PC 설정 복원 및 수정 (로컬 백업 JSON 자동 탐색 → DB 매칭 → 기종 판별 → 확인/수정 → 유/무선 게이트 → IPv4/3062/작업그룹/이름 적용 → 넷클라 등록 도우미)
  * `[3]` 백업 파일 없이 즉시 수동 세팅 (구 관리번호 또는 IP 입력으로 DB 조회 가능)
  * `[4]` 관리번호 교체 DB 빠른 검색 (구번호 / 신번호 / IP 부분 일치 최대 15건 표 출력)
  * `[B]` *(Step 2 추가)* 유선 어댑터 리셋 및 개통 Ping 점검 (지니안 3062 해제 후 재연결용)
  * `[U]` *(Step 4 추가)* 내장 자산 DB 업데이트 (`.xlsx` / `.csv` 선택)
  * `[N]` 네트워크 연결(`ncpa.cpl`) 바로 열기
  * `[Q]` 종료 (스테이징 폴더 및 DB 흔적 자동 삭제 후 창 닫기)

### 3.2 복원 최종 확인 및 수정 화면
* `[1]` 컴퓨터 이름(관리번호) 수정
* `[2]` 작업 그룹(Workgroup) 수정
* `[3]` 고정 IPv4 주소 수정 (수정 시 게이트웨이 자동 재계산)
* `[4]` 대상 네트워크 어댑터 변경 (블루투스/가상 제외 물리 어댑터만 표시)
* `[5]` 기본 게이트웨이 수동 수정 (특수 VLAN용, `A` 입력 시 자동계산 복귀)
* `[R]` 어댑터 재탐색 (랜선 연결/USB 무선랜 장착 직후 새로고침)
* `[Enter]` 또는 `[A]` 복원 적용 시작 / `[Q]` 취소

### 3.3 입출력 파일 포맷 및 경로
* **백업 JSON 출력 경로:** 사용자 선택 로컬 경로(`바탕화면`, `C:\`, `D:\`)에 단일 파일 `AsanNetBackup_{컴퓨터명}({IP}).json` 저장 (UTF-8 with BOM).
* **백업 JSON 탐색 경로 (복원 시):** 현재 사용자 바탕화면, `C:\Users\admin\Desktop`, `C:\Users\Public\Desktop`, `C:\`, `D:\` (최신 수정일순 자동 정렬, 없으면 전체 경로 수동 입력 또는 `[M]` 수동 모드).
* **백업 JSON 스키마:**
  `SavedAt`, `ComputerName`, `Workgroup`, `ConnectionType`(`WIRED`/`WIFI`), `WifiSSID`, `IsDHCP`, `IPAddress`, `SubnetMask`, `ActualSubnetMask`, `Gateway`, `DnsPrimary`, `DnsSecondary`, `OldAdapter`, `OldMac`, `NetClientAssetId`, `NetClientEmpId`, `NetClientUserName`, `NetClientDept`, `NetClientLocation`, `NetClientDetailLoc`, `NetClientEquipId`
* **실행/진단 로그:** 스테이징 중 `C:\Users\Public\AsanNetCfg\startup.log`에 기록되며, 정상 종료 시 스테이징 폴더째 삭제(비정상 종료 시 오류 진단용으로 유지).

---

## 4. 기술 스택 및 아키텍처

### 4.1 기술 스택
* **언어:** Windows Batch (`.bat` 부트스트랩 런처) + Windows PowerShell 5.1 (`.ps1` 본문 페이로드) + 인라인 C# (`Add-Type`, `user32.dll` P/Invoke)
* **사용 내장 API/모듈:** `NetTCPIP`, `NetAdapter`, `CimCmdlets`, `netsh.exe`, `user32.dll` (`EnumChildWindows`, `GetClassName`, `GetDlgCtrlID`, `SendMessage` `WM_GETTEXT`/`WM_GETTEXTLENGTH`, `IsWindowVisible`), .NET Framework (`System.IO.Compression`, `System.Xml.XmlReader`, `System.Net.NetworkInformation.Ping`, `System.Diagnostics.Process`), 선택적 `Excel.Application` COM.

### 4.2 폴리글롯(Polyglot) 단일 배포 파일 아키텍처
현장 휴대성과 Zero USB Write를 동시에 만족시키기 위해 **배포 결과물은 단일 `.bat` 파일 안에 3개 섹션**을 마커로 구분해 결합한다.

```text
[Section 1: Pure ASCII Batch Launcher]
  - 실행 파일을 로컬 C:\Users\Public\AsanNetCfg (폴백 %TEMP%\AsanNetCfg)로 스테이징
  - 원본 경로(orig_dir.txt, orig_self.txt) 기록 + 외부 Asan_AssetDB.csv가 있으면 임시 복사
  - 관리자 권한 없으면 cmd.exe /d /k call "..." __ELEVATED__ 로 UAC 승격
  - Section 2 추출 -> 임시 .ps1 실행 -> 종료 시 스테이징 폴더 비동기 완전 삭제
##__POWERSHELL_PAYLOAD__
[Section 2: PowerShell 5.1 Core Application]
  - 설정/상수, CP949 네이티브 실행 헬퍼, 유효성 검증
  - DB 엔진 (내장 GZip+Base64 RAM 로더 / 외부 CSV 고속 로더 / [U] XLSX·CSV 갱신기)
  - NetClient6 Win32 추출기 (Get-NetClient6Info) & 넷클라 등록 도우미
  - 어댑터 필터링 & 유/무선 감지 & Wi-Fi 자동설정/ASAN 연결 모듈
  - IPv4 4중 적용·검증 엔진 & Ping/3062 보고 카드 & [B] 리셋 모듈
  - 백업 / 복원 / DB 빠른 조회 / 메인 대시보드 루프
##__EMBEDDED_ASSET_DB__
[Section 3: Embedded Asset DB Payload]
  - Asan_AssetDB.csv (9,840행) 의 GZip(9) + Base64 인코딩 문자열 (~169 KB)
```

### 4.3 IDE 권장 모듈 분리 및 빌드 구조
Antigravity IDE에서는 유지보수와 단위 테스트를 위해 아래와 같이 소스를 분리 관리하고, 빌드 스크립트(`build.ps1`)가 최종 단일 `dist/Asan_PC_NetConfig.bat`을 조립하는 구조를 권장한다.

```text
Asan_PC_NetConfig/
├─ src/
│  ├─ launcher.bat          # Section 1: Pure ASCII 부트스트랩 런처
│  ├─ 00_config.ps1         # 상수, 정규식, 기종 분류, CP949/유틸리티 헬퍼
│  ├─ 10_db_engine.ps1      # RAM GZip/Base64 내장 DB 로더, 고속 CSV 파서, [U] XLSX/CSV 갱신기
│  ├─ 20_netclient6.ps1     # Win32 MFC P/Invoke 추출기(1070/1050/1089 등) & 등록 도우미
│  ├─ 30_network_wifi.ps1   # 어댑터 필터링, 랜선 미연결 경고, Wi-Fi 자동설정/ASAN 연결
│  ├─ 40_ipv4_3062.ps1      # 4중 IPv4 엔진, Duplicate 감지, Ping 점검, 3062 카드, [B] 리셋
│  ├─ 50_workflows.ps1      # 백업 / 복원·수정 / DB 빠른 조회 / 메인 대시보드 루프
├─ data/
│  └─ Asan_AssetDB.csv      # 기준 정제 DB (9,840건, 빌드 시 GZip+Base64 압축 내장)
├─ scripts/
│  └─ build.ps1             # PS 5.1 정적 검사 + UTF-8(No BOM)/CRLF 단일 .bat 조립기
└─ dist/
   └─ Asan_PC_NetConfig.bat # 현장 배포용 최종 단일 파일 (~250 KB)
```

---

## 5. 현재까지의 진행 상황 및 미해결 이슈

### 5.1 이미 구현 및 검증 완료된 기능
* **v5.1 (`Asan_PC_NetConfig_v5.1.txt` — 실제 로컬 PC 실행·대시보드·DB 연결 테스트 통과 완료):**
  * Zero USB Write 로컬 스테이징 (`C:\Users\Public\AsanNetCfg`) 및 `/d /k` 기반 무결성 UAC 승격 런처
  * 외부 `Asan_AssetDB.csv` (9,840대 / 4,576건 매칭 / 411건 `_` 제거) 로드 및 관리번호·IP 자동 매칭, `[4]` 빠른 검색
  * 기종별(재활용 vs 폐기) 자동 판별 및 업그레이드/교체 분기
  * 블루투스/가상 어댑터 완전 제외, 유선 랜선 미연결 3중 경고
  * 무선 Wi-Fi 감지 → `wifi\자동설정.exe` 실행 → `ASAN` 정식 와이파이 연결 검증 후 IP 복원
  * IPv4 4중 적용 엔진(숫자 InterfaceIndex 기반 `netsh` → `NetTCPIP` → WMI → Registry) + 어댑터 리셋 + 2중 실시간 검증 + 실패 시 클립보드 복사/`ncpa.cpl`
  * 작업그룹 → 컴퓨터명 변경 및 재부팅 흐름
* **v6 Step 1 (설계 및 정적 검증 완료 — IDE에서 v5.1 베이스에 바로 이식 가능):**
  * 종료 시 `C:\Users\Public\AsanNetCfg` 및 DB 잔류 흔적 자동 삭제 + 복원 후 백업 JSON 삭제 확인
  * 배치 헤더에 `##__EMBEDDED_ASSET_DB__` 경계 분리 및 `orig_self.txt` 기록 반영
  * `Invoke-NativeCommandCP949` 도입으로 한글 Windows `netsh wlan` 파싱 깨짐 해결
  * `Find-AsanWifiSetupExe` 탐색 범위 최적화 (전체 `C:\Users\admin` 재귀 제거)
  * IP 매칭 시 비표준 PC명의 `OldID` 자동 승계
  * `Rename-Computer` 레지스트리 예약 사후 검증 + 실패 시 `sysdm.cpl` 폴백
  * 백업 저장·탐색 경로에 `D:\` 추가, `IsDHCP`·`ActualSubnetMask` 기록, `[5]` 게이트웨이 수동 수정, 고속 CSV 파서(`Split-CsvLineFast` + `[IO.File]::ReadLines`) 설계
* **NetClient6 실환경 리버스 프로브 완료 (사내망 실기 검증 통과):**
  * UIA 미지원(0건) 확인 및 Win32 MFC `Edit` 컨트롤 ID 12개(`1070`, `1050`, `1089` 등) 전수 확보 완료.

### 5.2 작성 중이거나 미해결 이슈
* **v6 핵심 신규 기능 미통합:** v5.1 기준 파일에서 v6 Step 1~5 및 NetClient6 Win32 추출 모듈을 최종 단일 파일로 통합 빌드해야 함.
* **동반 스크립트(`Asan_Printer_Manager.bat`) 정비 대기:** 별도 프린터 마이그레이션 스크립트에도 과거 `New-Object Text.UTF8Encoding($true)` 문법 결함이 존재하므로 추후 동일 런처 헤더로 동기화 필요.

### 5.3 앞으로 남은 작업 목록 (우선순위 순)
1. **[최우선 / 기반 정리] IDE 모듈 분리 및 v6 Step 1 개선사항 반영**
   * `Asan_PC_NetConfig_v5.1.txt`를 4.3절 구조로 분리하고, Step 1 항목(종료 시 스테이징 폴더 삭제, CP949 `netsh wlan`, Wi-Fi 탐색 최적화, IP 매칭 `OldID` 승계, `Rename-Computer` 예약 검증, `D:\` 백업/탐색, `[5]` 게이트웨이 수정, 고속 CSV 파서) 적용.
2. **[최우선 / v6 Step 2] IP 충돌 감지 · 개통 Ping 점검 · 내선 3062 보고 카드 · `[B]` 어댑터 리셋 구현**
   * `Apply-And-Verify-IPv4`에 `AddressState = Duplicate` 검사 추가.
   * 적용 직후 게이트웨이 / `10.71.1.5` / `172.25.152.232` Ping 점검 함수 구현.
   * Ping 차단 시 `3062 보고 카드`(IP, MAC, 구→신 관리번호, 전화 요청 안내) 출력 및 `[B]` 원클릭 어댑터 리셋+재검증 연동 (메인 메뉴에도 `[B]` 추가).
3. **[최우선 / NetClient6 통합] Win32 MFC 자동 추출기 및 `[넷클라 등록 도우미]` 구현**
   * `user32.dll` P/Invoke로 `n6clientui.exe`의 `ClassName == "Edit"` 컨트롤(`1070`, `1050`, `1051`, `1053`, `1085`, `1087`, `1089` 등) 읽기 구현.
   * 미실행 시 자동 실행 → 최대 4~5초 폴링 → 읽기 → 직접 띄운 창만 종료 처리.
   * PC명이 비표준일 때 `CtrlId=1070` 자동 채택 및 복원 후 클립보드 등록 도우미(`신규 관리번호`/`사번`/`세부위치`) 연동.
4. **[높음 / v6 Step 3] 단일 파일 내장 DB 엔진 구현**
   * `##__EMBEDDED_ASSET_DB__` 마커 하단 Base64+GZip 데이터를 RAM에서 직접 해제해 로드하고, 외부 `Asan_AssetDB.csv` 존재 시 우선 오버라이드.
5. **[높음 / v6 Step 4] `[U]` 자체 DB 갱신기 (`.xlsx` / `.csv` 직접 지원) 구현**
   * 순수 .NET `ZipArchive` + `XmlReader` `.xlsx` 파서 + 파수 DRM 암호화 대응 `Excel.Application` COM 폴백 구현.
   * 로컬 실행 시 자기 자신 갱신 / USB·네트워크 실행 시 바탕화면에 갱신본 `.bat` 출력 분기.
6. **[높음 / v6 Step 5] 자동 빌드(`build.ps1`) · 정적 검증 · 실기 테스트**
   * `Asan_AssetDB.csv`(9,840건)를 압축 내장해 최종 `dist/Asan_PC_NetConfig.bat` 조립 및 VM + 사내망 실기 테스트.

---

## 6. 절대 준수 제약사항 (에이전트 임의 변경 금지)

1. **Zero USB Write 절대 준수:**
   * USB나 네트워크 공유 폴더(원본 실행 위치)에 임시 파일, 로그, 백업 JSON, 갱신본 `.bat`을 절대 기록하지 말 것. 스테이징은 반드시 로컬 `C:\Users\Public\AsanNetCfg`(폴백 `%TEMP%\AsanNetCfg`)에서만 수행할 것.
2. **로컬 PC 보안 흔적 제거:**
   * 정상 종료 시 `C:\Users\Public\AsanNetCfg` 내 임시 `.ps1`, 스테이징된 `Asan_AssetDB.csv` 및 폴더 자체를 삭제할 것. 내장 DB는 디스크에 풀지 말고 RAM에서만 해제할 것.
3. **`.bat` 파일 포맷 및 배치 헤더 절대 규칙:**
   * 최종 배포 `.bat` 인코딩은 **UTF-8 (BOM 없음)**, 줄바꿈은 반드시 **Windows CRLF (`\r\n`)**로 저장할 것.
   * `##__POWERSHELL_PAYLOAD__` 이전 배치 헤더 영역에는 **비ASCII 문자(한글), 캐럿(`^`) 줄바꿈, 따옴표 밖 파이프(`|`), `.csv` 파일명이나 `&`가 포함된 `rem` 주석**을 절대 넣지 말 것.
   * `%~dp0`(끝에 `\` 포함)를 PowerShell CLI 따옴표 인자로 직접 넘기지 말고 반드시 환경변수(`ASAN_STAGE_DIR`)로 전달할 것.
   * `chcp 65001`은 반드시 `goto STAGED_ENTRY` 이후에 실행할 것.
   * UAC 승격은 `cmd.exe /d /k call "..." __ELEVATED__`를 유지하고, 정상 종료 시에만 `exit 0`(비정상 시 `pause`)로 닫히게 하여 무응답 즉시 닫힘을 방지할 것.
   * 추출기 내부 마커 문자열은 반드시 `'##__POWERSHELL_' + 'PAYLOAD__'`, `'##__EMBEDDED_' + 'ASSET_DB__'`처럼 분할 결합해 `LastIndexOf` 자기 자신 오매칭을 방지할 것.
4. **Windows PowerShell 5.1 엄격 호환성:**
   * `New-Object Type($arg)` (공백 없는 괄호) 문법 **절대 금지** → 반드시 `New-Object System.Text.UTF8Encoding -ArgumentList $true` 형식 사용.
   * `Import-Csv -LiteralPath` **절대 금지** (PS 5.1 미지원) → `[IO.File]::ReadLines` + 자체 CSV 파서 또는 `Import-Csv -Path ([WildcardPattern]::Escape(...))` 사용.
   * PowerShell 7+ 전용 문법(`?:`, `??`, `&&`, `||`, `-AsByteStream`) **절대 금지**.
   * `netsh interface ipv4` 호출 시 한글 어댑터명(`"이더넷"`) 대신 반드시 **숫자 `InterfaceIndex`(`name=$ifIdx`)**를 전달할 것.
   * `netsh wlan` 명령 출력은 반드시 **CP949(`Encoding.GetEncoding(949)`)**로 디코딩해 파싱할 것.
   * 모든 `Read-Host` 호출은 `([string](Read-Host ...)).Trim()`으로 null-safe 처리할 것.
5. **도메인 고정 규칙 및 NetClient6 제약사항 임의 변경 금지:**
   * 고정 네트워크 값(`255.255.255.0`, DNS `10.71.1.5` / `210.122.171.5`, Wi-Fi SSID `ASAN`, 백업서버 `172.25.152.232`, 유지보수실 내선 `3062`) 임의 변경 금지.
   * 기종 분류 목록(재활용: `S8, S9, D1, H1, H2, H7` / 폐기: `S5, H4, H5, H6, H8` + 구형 `S4, H0, H3, HS`) 및 DB 끝자리 `_` 제거 규칙 임의 변경 금지.
   * 백업 파일 네이밍 패턴 `AsanNetBackup_*.json` 및 마커명(`##__POWERSHELL_PAYLOAD__`, `##__EMBEDDED_ASSET_DB__`) 유지.
   * **NetClient6 추출 시 UIA 사용 금지** (실환경 0건 확인됨) → 반드시 **Win32 `GetDlgCtrlID` + `WM_GETTEXT` + `ClassName == "Edit"` 필터**를 사용할 것.
   * NetClient6 `n6cfg.db` 직접 복호화·변조 또는 새 PC 오프라인 강제 주입 로직 도입 금지.
   * `Find-AsanWifiSetupExe`에서 `C:\Users\admin` 전체 무제한 `-Recurse` 스캔 금지.