#!/usr/bin/env bash
# agy렌더러 — AGENT-BRIDGE 보드의 렌더 발주 MSG 1건을 agy(Antigravity CLI) 비대화 모드로 실행한다.
#
# 사용:
#   agy-renderer.sh MSG-196                      # 보드 MSG-196 을 실행
#   agy-renderer.sh MSG-196 --model gemini-3.8-flash-high --timeout 90m
#   agy-renderer.sh MSG-196 --no-yolo            # 도구 권한 자동 승인 끄기 (기본은 --dangerously-skip-permissions 켬)
#   agy-renderer.sh MSG-196 --dry-run            # 프롬프트만 출력하고 agy 는 부르지 않는다
#   agy-renderer.sh --job <job_dir>              # 교차검증 job: <job_dir>/job.md 를 읽고 <job_dir>/gemini.json 을 쓴다 (보드 안 씀)
#                                                #   대조 = agy-crosscheck.py <job_dir> <render.json> (RENDER 결과는 job_dir 밖에 둔다)
#
# 환경변수: AGY_REPO(기본 /c/Works/hongcafe_local_athena) · AGY_MODEL(기본 gemini-4-hydrogen-medium)
#
# 발주 조건(읽기 전용 · 임시 관리자만 쓰기 · aurora 가드 · 보드 회신)은 보드 §2 와 HUB 발주문이 정본이다.
# 여기 프롬프트는 그 조건을 매번 다시 읽게 하는 안내일 뿐이다.
set -euo pipefail

REPO="${AGY_REPO:-/c/Works/hongcafe_local_athena}"
MODEL="${AGY_MODEL:-gemini-4-hydrogen-medium}"
TIMEOUT="60m"
YOLO=1
DRY=0
MSG=""
JOB=""

while [ $# -gt 0 ]; do
  case "$1" in
    MSG-[0-9]*) MSG="$1" ;;
    [0-9]*)     MSG="MSG-$1" ;;
    --model)    MODEL="$2"; shift ;;
    --timeout)  TIMEOUT="$2"; shift ;;
    --yolo)     YOLO=1 ;;
    --no-yolo)  YOLO=0 ;;
    --dry-run)  DRY=1 ;;
    --job)      JOB="$2"; shift ;;
    -h|--help)  sed -n '2,14p' "$0"; exit 0 ;;
    *) echo "알 수 없는 인자: $1" >&2; exit 2 ;;
  esac
  shift
done
command -v agy >/dev/null || { echo "agy 명령을 찾을 수 없습니다" >&2; exit 2; }

# 교차검증 job 모드 — RENDER 가 같은 대상을 Playwright 로 따로 재고, 두 결과를 agy-crosscheck.py 로 대조한다.
# 제미나이는 job.md 만 받는다. RENDER 결과값은 프롬프트·job_dir 어디에도 넣지 않는다 (독립 측정).
if [ -n "$JOB" ]; then
  JOB_DIR=$(cd "$JOB" && pwd)
  [ -f "$JOB_DIR/job.md" ] || { echo "job.md 없음: $JOB_DIR/job.md" >&2; exit 2; }
  [ ! -e "$JOB_DIR/gemini.json" ] || { echo "이미 결과가 있습니다: $JOB_DIR/gemini.json (다시 돌리려면 지우십시오)" >&2; exit 4; }
  LOCK="$JOB_DIR/.lock"
  mkdir "$LOCK" 2>/dev/null || { echo "이미 실행 중입니다 ($LOCK)" >&2; exit 4; }
  trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT
  PROMPT=$(cat <<EOF
너는 RENDER 의 교차검증 상대다. RENDER 가 같은 대상을 따로 재고, 두 결과를 기계 대조한다. 작업 디렉터리는 $REPO 이다.
아래 「job」 이 시키는 것만 하고, 결과를 $JOB_DIR/gemini.json 하나로 쓴다. 다른 사람의 결과 파일을 찾거나 읽지 않는다.

지켜야 할 조건 (job 이 더 엄격하면 job 을 따른다):
- 대상은 JP dev 다. DB 는 .env 의 database.default.hostname 으로 접속하고, 조회 전에 SELECT @@aurora_version, DATABASE() 를 실행해 두 값을 결과에 그대로 적는다. 값이 비면(127.0.0.1 샌드박스) 멈춘다.
- 읽기 전용이다. 쓰기는 로그인용 임시 관리자(tb_admin · tb_admin_menu_auth) 생성뿐이고, 끝나면 DELETE 로 지운 뒤 다시 SELECT 해서 잔여 행 수를 temp_admin_left 에 적는다.
- jp-dev-*@local.test 와 시험 계정의 값·비밀번호를 바꾸지 않는다. 저장·입금·통화 종료 등 업무 버튼을 누르지 않는다.
- 비밀값, 실 회원·상담사·관리자의 메일·전화·이름 원값을 결과에 쓰지 않는다.
- docs/AGENT-BRIDGE.md 와 메인 트리 파일은 수정하지 않고 커밋하지 않는다. 임시 파일은 $JOB_DIR 아래에만 둔다.
- 코드 인용은 실제 파일을 열어 그 줄을 다시 읽은 것만 쓴다. text 는 그 줄에 실제로 있는 문자열의 일부여야 한다.
- 행 수·값은 job 의 측정 항목 id 와 집계 기준 그대로 잰다. 어떤 SQL·화면 셀렉터로 쟀는지 basis 에 적는다. 못 쟀으면 value 를 null 로 두고 basis 에 이유를 적는다.
- 판정·수정안은 쓰지 않는다.

결과 파일 스키마 ($JOB_DIR/gemini.json, UTF-8 JSON):
{"db": {"hostname": "<.env hostname>", "aurora_version": "<값>", "database": "<값>"},
 "login": {"first_url": "<로그인 후 첫 화면 URL>", "title": "<그 화면 제목>"},
 "measures": [{"id": "<job 의 id>", "value": <숫자·문자열·목록>, "basis": "<SQL 또는 화면 경로·셀렉터>"}],
 "code_quotes": [{"file": "<레포 상대 경로>", "line": <1부터>, "text": "<그 줄의 일부>"}],
 "temp_admin_left": <정수>}

----- job -----
$(cat "$JOB_DIR/job.md")
EOF
)
  if [ "$DRY" = 1 ]; then printf '%s\n' "$PROMPT"; exit 0; fi
  LOG="$JOB_DIR/agy-$(date +%Y%m%d-%H%M%S).log"
  ARGS=(--model "$MODEL" --print-timeout "$TIMEOUT" --add-dir "$REPO" --add-dir "$JOB_DIR")
  [ "$YOLO" = 1 ] && ARGS+=(--dangerously-skip-permissions)
  echo "[agy렌더러] job=$JOB_DIR · model=$MODEL · timeout=$TIMEOUT · 로그: $LOG"
  cd "$REPO"
  set +e
  agy "${ARGS[@]}" -p="$PROMPT" 2>&1 | tee "$LOG"
  RC=${PIPESTATUS[0]}
  set -e
  if python -c "import json,sys; json.load(open(sys.argv[1], encoding='utf-8'))" "$JOB_DIR/gemini.json" 2>/dev/null; then
    echo "[agy렌더러] 종료 rc=$RC · gemini.json 있음 → agy-crosscheck.py $JOB_DIR <render.json>"
  else
    echo "[agy렌더러] 경고: gemini.json 이 없거나 JSON 이 아닙니다 (rc=$RC)" >&2; [ "$RC" != 0 ] || RC=5
  fi
  exit "$RC"
fi

[ -n "$MSG" ] || { echo "MSG 번호 또는 --job <dir> 이 필요합니다" >&2; exit 2; }

BOARD="$REPO/docs/AGENT-BRIDGE.md"
[ -f "$BOARD" ] || { echo "보드 없음: $BOARD" >&2; exit 2; }
command -v agy >/dev/null || { echo "agy 명령을 찾을 수 없습니다" >&2; exit 2; }

# 대상 MSG 확인 — 표 행과 본문 블록이 모두 있어야 하고, 제미나이 배정이어야 한다
ROW=$(grep -E "^\| \*\*$MSG\*\* \|" "$BOARD" || true)
[ -n "$ROW" ] || { echo "표에 $MSG 행이 없습니다" >&2; exit 3; }
grep -qE "^### $MSG " "$BOARD" || { echo "본문에 ### $MSG 블록이 없습니다" >&2; exit 3; }
STATUS=$(printf '%s' "$ROW" | grep -oE '`[A-Z_]+` \|$' | tr -d '`| ' || true)
echo "$ROW" | grep -q 'GEMINI' || { echo "$MSG 는 [배정: GEMINI] 행이 아닙니다" >&2; exit 3; }
case "$STATUS" in
  PENDING|IN_PROGRESS) ;;
  *) echo "$MSG 상태가 $STATUS 입니다 (PENDING·IN_PROGRESS 만 실행)" >&2; exit 3 ;;
esac

# 같은 MSG 중복 실행 방지
LOGDIR="$REPO/scratch/agy-renderer"
mkdir -p "$LOGDIR"
LOCK="$LOGDIR/$MSG.lock"
if ! mkdir "$LOCK" 2>/dev/null; then
  echo "$MSG 는 이미 실행 중입니다 ($LOCK). 끝난 run 이면 그 폴더를 지우고 다시 실행하십시오." >&2
  exit 4
fi
trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT

PROMPT=$(cat <<EOF
너는 AGENT-BRIDGE 보드의 제미나이 줄(GEMINI) 렌더 실행자다. 작업 디렉터리는 $REPO 이다.

1. docs/AGENT-BRIDGE.md 의 §1·§2 규약과 "### $MSG" 본문 블록을 끝까지 읽고, 그 발주문이 시키는 것만 한다.
2. 착수하면 §3 표의 $MSG 행과 본문 블록의 상태를 둘 다 \`IN_PROGRESS\` 로 바꾼다.
3. 지켜야 할 조건 (발주문이 더 엄격하면 발주문을 따른다):
   - 대상은 JP dev 다. DB 접속은 .env 의 database.default.hostname 으로 하고, 조회 전에 SELECT @@aurora_version 이 값을 돌려주는지 확인해 회신에 적는다. 127.0.0.1 샌드박스는 같은 스키마 이름(athena_dev)이라 헷갈리기 쉽다.
   - 읽기 전용이다. 쓰기는 로그인용 임시 관리자(tb_admin · tb_admin_menu_auth) 생성뿐이고, 끝나면 DELETE 로 원복해 잔여 0 을 회신에 적는다.
   - 화면 확인은 로그인 증거(로그인 후 첫 화면 URL · 제목)를 남긴다.
   - jp-dev-*@local.test 계정과 시험 계정의 값·비밀번호를 쓰거나 바꾸지 않는다. 입금·통화 종료 등 업무 동작 버튼을 누르지 않는다.
   - 비밀값, 실 회원·상담사·관리자의 메일·전화·이름·닉네임 원값을 보드에 쓰지 않는다.
   - 임시 스크립트·캡처·JSON 은 scratch/ 아래에 둔다. 메인 트리의 다른 파일과 이슈 문서는 수정하지 않고 커밋하지 않는다.
   - 측정한 사실만 쓴다. 판정·수정안은 쓰지 않는다. 코드 줄을 인용하면 실제 파일에서 다시 확인한 값만 쓴다.
4. 끝나면 보드에 회신을 남긴다: §3 표 마지막 MSG 행 뒤에 다음 번호 행 1줄(발신 「제미나이 [배정: GEMINI]」, 수신 「클로드 · HUB」, 상태 \`DONE\`)과, 파일 끝에 같은 번호의 "### MSG-N — 제목 (GEMINI → 클로드 · HUB)" 본문 블록을 같이 추가하고, $MSG 행과 본문 상태를 \`DONE\` 으로 바꾼다. 표 행과 본문은 반드시 둘 다 쓴다.
5. 권한·전제가 없어 멈추면 $MSG 를 \`BLOCKED\` 로 바꾸고 회신 MSG 에 멈춘 지점과 필요한 판단을 적는다.
EOF
)

if [ "$DRY" = 1 ]; then
  printf '%s\n' "$PROMPT"
  exit 0
fi

TS=$(date +%Y%m%d-%H%M%S)
LOG="$LOGDIR/$TS-$MSG.log"
ARGS=(--model "$MODEL" --print-timeout "$TIMEOUT" --add-dir "$REPO")
[ "$YOLO" = 1 ] && ARGS+=(--dangerously-skip-permissions)

LAST_BEFORE=$(grep -oE '^\| \*\*MSG-[0-9]+\*\*' "$BOARD" | tail -1 | grep -oE 'MSG-[0-9]+')
echo "[agy렌더러] $MSG · model=$MODEL · timeout=$TIMEOUT · yolo=$YOLO · 시작 전 마지막=$LAST_BEFORE"
echo "[agy렌더러] 로그: $LOG"

cd "$REPO"
set +e
# -p 는 값을 = 로 붙여야 한다. 띄우면 다음 인자(--model 등)를 프롬프트로 먹는다.
agy "${ARGS[@]}" -p="$PROMPT" 2>&1 | tee "$LOG"
RC=${PIPESTATUS[0]}
set -e

LAST_AFTER=$(grep -oE '^\| \*\*MSG-[0-9]+\*\*' "$BOARD" | tail -1 | grep -oE 'MSG-[0-9]+')
NOW=$(grep -E "^\| \*\*$MSG\*\* \|" "$BOARD" | grep -oE '`[A-Z_]+` \|$' | tr -d '`| ' || true)
echo "[agy렌더러] 종료 rc=$RC · $MSG 상태=$NOW · 마지막 MSG $LAST_BEFORE → $LAST_AFTER"
[ "$LAST_AFTER" != "$LAST_BEFORE" ] || echo "[agy렌더러] 경고: 새 회신 MSG 가 보드에 없습니다" >&2
exit "$RC"
