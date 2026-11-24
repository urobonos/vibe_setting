# server — NCP 레거시 서버 작업 플러그인

한국 hc3·일본·통화·홍스토어·이미지 서버(NCP)를 인계 묶음(2026-11-23) 규칙대로 다룬다. AWS 글로벌 서버는 `hongcafe:prod-debug`.

## 구성
| 구성 | 위치 | 하는 일 |
|------|------|---------|
| 접속층 | `bin/server_run.py` | 대장 이름 → develop 로그인 → su root → 읽기 전용 스크립트 실행. 인증 1회·잠금·승인 대조·실행 기록 |
| 금지 패턴 검사 | `bin/server_lint.py` | 서버에 흔적을 남기는 명령을 셸 낱말 단위로 찾는다($( )·bash -c·find -exec·awk 안까지) |
| 공용 | `bin/server_common.py` | 대장 해석, 잠금·인증 중 표시·재시도 허용, 발화 기록·승인 대조, hook.php URL 정규화 |
| 비밀 입력 | `bin/set_secret.ps1` | 사용자가 비밀 파일 1개를 화면에 안 보이게 만든다 |
| 가드 hook | `hooks/server-guard.sh` → `server_hooks.py guard` | 비밀 열람·대장 수정, 상태 파일 조작·판정기 직접 실행, 접속층 우회, hook.php URL 호출을 막는다 |
| 발화 hook | `hooks/server-unlock.sh` → `server_hooks.py unlock` | 발화 기록(승인 대조용), 잠금 알림, 「<이름> 다시」에만 해제 |
| 스킬 | `skills/rules` · `skills/run` | 규칙·멈춤 조건 / 실행 절차(끝 코드 표는 run §6 하나) |

## 처음 준비 (사용자가 직접)
1. `py -3 -m pip install --user paramiko` (5.x 확인 완료)
2. 비밀 파일을 만든다. 값은 대화창에 쓰지 않는다. 파일마다 한 번씩:
   `powershell -ExecutionPolicy Bypass -File <플러그인>\bin\set_secret.ps1 server-root.pw`
   - `server-develop.pw`, `server-root.pw`: 공통 비밀번호. 인계 때 「비번이 다 동일, 2개만 등록」이라고 했다.
   - `server-develop-tel.pw`: 통화 묶음 develop 값이 다를 때만.
   - `root@<이름>.pw` / `develop@<이름>.pw`: 서버별 값이 다를 때만.
   - 손으로 만들면 UTF-8 한 줄로 저장한다. PowerShell `Set-Content`·`>` 는 UTF-16·BOM 이 섞여 끝 코드 9 가 난다.
3. `~/.claude/secrets/servers.tsv` — 형식은 `servers.example.tsv`. IP 가 들어가므로 저장소에 두지 않는다.
   형식 오류가 한 줄이라도 있으면 어느 서버에도 접속하지 않는다(13).
4. 활성화는 작업 폴더에서만: `<작업 폴더>/.claude/settings.json` 에 `"enabledPlugins": {"server@pv-local": true}`.
   이 플러그인의 hook 은 켜진 세션의 모든 도구 호출에 걸린다. **꺼진 세션에는 가드가 하나도 없다** — 비밀 열람·상태 파일
   조작·직접 접속을 막지 않는다. 발화 기록(`prompts.jsonl`)은 켜진 세션들이 함께 쓴다. 최근 60분 안에 켜진 세션에서 한
   발화가 없으면 접속층이 승인 대조에서 멈춘다(12).

## 승인과 잠금
- `--approval` 에는 사용자 발화를 그대로 넣는다. 승인 낱말이 있어야 하고(예·네·넵·ㅇㅇ·ㅇㅋ·ok·yes·승인·진행 + 「요·해요·합니다」
  같은 어미. 「실행」「시작」은 그 말만 단독일 때 — 인계 묶음 00 §5-1), 최근 60분 발화와 같거나 그 안의 6자 이상 조각이어야 한다.
  같은 승인 발화로 여러 서버를 읽는 것은 막지 않는다(읽기 전용 범위).
- 처음 보는 호스트 키(6)는 사용자가 지문을 대화에 직접 붙여 넣어야 `--trust-fp` 가 받는다(없으면 12).
- 비밀번호를 보내기 전에 서버가 비밀번호 방식을 받는지 먼저 확인한다. 안 받으면 비밀번호를 보내지 않고 멈춘다(5).
- SSH·su 인증이 실패하거나 결과를 알 수 없으면(응답 없음·su 뒤 시작 표시 없음·인증 중 오류) 잠긴다.
  사용자가 정확히 「<이름> 다시」라고만 입력하면 그 이름 잠금이 풀리고, 그 이름 1회만 허용된다(60분 안, 그 실행이 끝나면 결과와
  무관하게 사라진다). 다른 서버는 그 재시도가 인증을 마칠 때까지 막힌다.
- 인증 중 표시는 인증 단계 동안만 있다. 주인 실행이 살아 있으면 「다시」로 지우지 않는다(10 AUTH IN PROGRESS — 기다린다).
  주인 없이 남았으면 결과를 모르는 인증이므로 잠금과 같게 「<이름> 다시」로 푼다(10 AUTH INTERRUPTED).

## 상태 파일 (`~/.claude/state/server/`, 손대지 않는다 — hook R2)
| 파일 | 내용 |
|------|------|
| `auth-lock` | 잠금 `이름 종류 시각`(줄마다). 있으면 모든 접속 거부(10). 비었거나 깨지면 잠긴 것으로 본다 |
| `attempt` | 인증 단계 동안만 있는 표시. 주인 실행이 OS 잠금을 쥐고 있어 살았는지 안다. 동시 인증을 막고, 주인 없이 남으면 잠긴 것으로 본다 |
| `retry-allow` | 「<이름> 다시」 뒤 그 이름 1회 허용(60분). 그 실행의 인증이 끝나거나 실행이 끝나면 지워진다 |
| `prompts.jsonl` | 최근 사용자 발화 20건·6시간(승인 대조용) |
| `run-log.tsv` | 승인 뒤 시도의 시작·끝 줄(시각·이름·환경·스크립트·승인 문구·끝 코드). IP·비밀 없음 |

## 시험 (실서버·실비밀은 쓰지 않는다)
- `py -3 bin/tests/test_lint.py` — 금지 패턴 오탐·누락 대조
- `bash hooks/tests/test_server_hooks.sh` — 가드·발화 hook
- `powershell -ExecutionPolicy Bypass -File bin/tests/test_server_run.ps1` — Docker 가짜 sshd(동시 실행·재시도 허용·잠금 포함)

## 한계 (반박 검수·승인이 주 방어선)
- 금지 패턴 검사는 변수로 만든 명령 이름(`$X …`), perl·python·php 코드 안, 함수·alias 를 거친 호출은 못 본다.
- hook 은 실수 방지용이다. 접속층을 복사·수정해 돌리거나, 플러그인이 꺼진 세션에서 대장을 고치는 것은 못 막는다.
- 상위 폴더를 통째로 Grep 하면 `.gitignore`(secrets/·state/ 제외)에 기대어 비밀 파일을 건너뛴다.
  Bash 로 상위 폴더를 재귀 grep·find 하는 것은 이름 와일드카드(`*.pw`·`*.cnf`)를 쓸 때만 잡는다.
- 판정기·공용 모듈 직접 실행은 명령 낱말로만 막는다. 문자열을 이어 붙여 모듈을 부르는 것은 못 막는다.

## 아직 없는 것
- 2단계: read/change/db-query/incident 스킬, DB 실행기와 DB hook, status
- 3단계: 이미지 서버 감시. OpenSSH 5.3 은 paramiko 5.x 로 못 붙는다(ssh-rsa·sha1 키 교환 없음). 접속 방식을 정한 뒤 만든다. jp-recheck·weekly 도 이 단계다.
