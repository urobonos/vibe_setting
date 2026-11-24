# server — NCP 레거시 서버 작업 플러그인

한국 hc3·일본·통화·홍스토어·이미지 서버(NCP)를 인계 묶음(2026-11-23) 규칙대로 다룬다. AWS 글로벌 서버는 `hongcafe:prod-debug`.

## 구성
| 구성 | 위치 | 하는 일 |
|------|------|---------|
| 접속층 | `bin/server_run.py` | 대장 이름 → develop 로그인 → su root → 읽기 전용 스크립트 실행. 인증 1회·잠금·금지 패턴 검사·승인 기록 |
| 가드 hook | `hooks/server-guard.sh` → `server_hooks.py guard` | 비밀 파일 열람, 잠금 조작, 접속층 우회, hook.php URL 호출을 막음 |
| 해제 hook | `hooks/server-unlock.sh` → `server_hooks.py unlock` | 잠금 알림, 사용자 「<이름> 다시」에만 잠금 해제 |
| 스킬 | `skills/rules` · `skills/run` | 규칙·멈춤 조건 / 실행 절차 |

## 처음 준비 (사용자가 직접)
1. `py -3 -m pip install --user paramiko` (5.x 확인 완료)
2. `~/.claude/secrets/` 에 비밀 파일을 만든다. 값은 대화창에 쓰지 않는다.
   - `server-develop.pw`, `server-root.pw`: 공통 비밀번호. 인계 때 「비번이 다 동일, 2개만 등록」이라고 했다.
   - `server-develop-tel.pw`: 통화 묶음 develop 값이 다를 때만 만든다.
   - `root@<이름>.pw` / `develop@<이름>.pw`: 서버별 값이 다를 때만 만든다.
3. `~/.claude/secrets/servers.tsv` — 형식은 `servers.example.tsv` (IP 가 들어가므로 저장소에 두지 않는다)
4. 활성화는 작업 폴더에서만 한다: `<작업 폴더>/.claude/settings.json` 에 `"enabledPlugins": {"server@pv-local": true}`.
   이 플러그인의 hook 은 켜진 세션의 모든 도구 호출에 걸린다.

## 끝 코드 (server_run.py)
0 원격 0 · 1 원격 0 아님/RC 없음 · 2 SSH AUTH FAIL · 3 SU AUTH FAIL · 4 시간 초과 · 5 연결·채널 · 6 호스트 키 · 7 su 뒤 실행 안 됨 · 8 너무 큼 · 9 비밀 없음 · 10 잠김 · 11 금지 패턴 · 12 승인 없음 · 13 대장 거부

## 상태 파일 (`~/.claude/state/server/`)
- `auth-lock`: 이름·실패 종류·시각. 있으면 모든 서버 접속이 거부된다(10). 사용자가 「<이름> 다시」라고 하면 hook 이 지운다(1회).
- `run-log.tsv`: 승인 뒤 시도 기록(시각·이름·환경·스크립트·승인 문구·끝 코드). IP·비밀 없음.

## 시험
- `powershell -File bin/tests/test_server_run.ps1`: Docker 가짜 sshd. 실서버·실비밀은 쓰지 않는다.
- `py -3 bin/tests/test_lint.py`: 금지 패턴 검사의 오탐·누락 대조.
- `bash hooks/tests/test_server_hooks.sh`: 가드·해제 hook.

## 아직 없는 것
- 2단계: read/change/db-query/incident 스킬, DB 실행기와 DB hook, status
- 3단계: 이미지 서버 감시. OpenSSH 5.3 은 paramiko 5.x 로 못 붙는다(ssh-rsa·sha1 키 교환 없음). 접속 방식을 정한 뒤 만든다. jp-recheck·weekly 도 이 단계다.
