#!/bin/bash
# 공유 lib 는 하니스 hooks/lib 에 있다. 스크립트 위치 기준으로 찾아 $HOME 을 바꾼 테스트에서도
# 같은 파일을 쓰고, 플러그인이 캐시 사본으로 로드돼 상대경로가 없으면 $HOME 으로 되돌아간다
HARNESS_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../hooks/lib" 2>/dev/null && pwd)"
[ -f "$HARNESS_LIB/hook-input.sh" ] || HARNESS_LIB="$HOME/.claude/hooks/lib"
[ "${SKIP_HOOKS:-0}" = "1" ] && exit 0
source "$HARNESS_LIB/log-helper.sh" 2>/dev/null && log_event "session-completeness-check" "enter" "pid=$$"
# Stop Hook: 세션 종료 시 산출물 누락 검증
# exit 0 경고 — 산출물 미완성 시 세션당 1회 stderr 안내 (차단 안 함, 사유 = 하단 "차단 또는 통과")
#
# 검증 항목:
#   1. Edit/Write 이력 있는 세션 → history.md + YYYYMMDD/summary.md 기록 필수
#   2. 코드 Edit/Write 이력 있는 세션 → 작업 폴더에 최소 1개의 단계 문서(analyze/plan/result 등) 존재 필수
#
# 정책 (v2.0): analyze.md + result.md 쌍 강제 제거.
#   작업 성격에 따라 필요한 단계 문서 하나만 있어도 통과한다.

# stdin 파싱 = lib/hook-input.sh SSOT (grep+sed 재구현 제거).
# lib 도 bash 정규식 primary 라 "python3 경로 제거" 최적화 의도는 그대로 유지된다.
# shellcheck disable=SC1091
source "$HARNESS_LIB/hook-input.sh"
hook_read_stdin
hook_parse_session_id
hook_parse_cwd
# JSON이스케이프된 \\를 실제 \로 복원 (Windows 경로)
CWD="${CWD//\\\\/\\}"

TODAY=$(date +%Y%m%d)
TODAY_DOT=$(date +%Y.%m.%d)
BLOCKED=false
WARNINGS=""

# --- product 및 글로벌 경로 해석 ---
# CWD → product (basename $CWD, `.claude`→`claude-harness`)
# 모든 산출물은 ~/.claude/docs/{product}/tasks/ 하위에 생성된다.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HARNESS_LIB/product-resolver.sh" 2>/dev/null || {
  echo "[session-completeness-check] product-resolver.sh 로드 실패" >&2
  exit 0
}
# shellcheck disable=SC1091
source "$HARNESS_LIB/fast-files.sh" 2>/dev/null || exit 0
PRODUCT=$(resolve_product "$CWD")
# product 불명(제거된 worktree cwd 등) = 기록 대상 없음. 빈 껍데기 tasks/ 를 만들지 않는다.
[ -n "$PRODUCT" ] || exit 0
TASKS_DIR=$(product_tasks_dir "$CWD")

EDIT_FLAG="/tmp/claude_edit_flag_${SESSION_ID}"
NONCODE_FLAG="/tmp/claude_noncode_flag_${SESSION_ID}"

# --- 비코드 전용 세션 면제 ---
# 코드 수정 없이 비코드만 수정한 세션 → tasks 기록 강제 면제
IS_NONCODE_ONLY=false
if [ ! -f "$EDIT_FLAG" ] && [ -f "$NONCODE_FLAG" ]; then
  IS_NONCODE_ONLY=true
fi

# --- 1. 일일 기록 여부 (코드 Edit/Write 이력 있는 세션만) ---
if [ -f "$EDIT_FLAG" ] && [ "$IS_NONCODE_ONLY" = false ]; then
  mkdir -p "$TASKS_DIR" 2>/dev/null
  HISTORY_FILE="$TASKS_DIR/history.md"
  DAILY_FILE="$TASKS_DIR/${TODAY}/summary.md"

  # history.md 오늘 날짜 항목 검사
  if [ ! -f "$HISTORY_FILE" ] || ! grep -q "$TODAY_DOT" "$HISTORY_FILE" 2>/dev/null; then
    WARNINGS="${WARNINGS}\n[BLOCKED] ~/.claude/docs/${PRODUCT}/tasks/history.md 에 오늘($TODAY_DOT) 항목이 없습니다."
    BLOCKED=true
  fi

  # YYYYMMDD/summary.md 존재 검사
  if [ ! -f "$DAILY_FILE" ]; then
    WARNINGS="${WARNINGS}\n[BLOCKED] ~/.claude/docs/${PRODUCT}/tasks/${TODAY}/summary.md 파일이 없습니다."
    BLOCKED=true
  fi
fi

# --- 2. 단계 문서 존재 여부 (코드 수정 세션만) ---
# gate>=2 는 gate-init 이 매 세션 2 로 시작해 항상 참이라 판정에 쓰지 않는다.
# CLAUDE.md §File Paths 규칙:
#   tasks/    → 코드 작업 완료 산출물 (analyze/plan/result 3종 또는 unified 단일 통합)
#   output/   → 분석·문서 생성 프롬프트 ({제목}/*.md 산출물)
#   working/  → 진행 중 단일 통합 작업 문서 (완료 시 tasks/ 로 자동 이동)
# 셋 중 하나라도 오늘자 산출물이 존재하면 통과 (경로 이중화 허용).
if [ -f "$EDIT_FLAG" ] && [ "$IS_NONCODE_ONLY" = false ]; then
  TASK_DIR="$TASKS_DIR/$TODAY"
  OUTPUT_DIR=$(product_output_dir "$CWD")
  WORKING_DIR="$HOME/.claude/docs/working/$TODAY"
  TODAY_ISO=$(date +%Y-%m-%d)
  STAGE_DOC=""
  OUTPUT_DOC=""
  WORKING_DOC=""

  # tasks/ 단계 문서 확인 (코드 작업 세션, unified 단일 통합 포함)
  if [ -d "$TASK_DIR" ]; then
    STAGE_DOC=$(find "$TASK_DIR" \( -name '*analyze*' -o -name '*plan*' -o -name '*result*' -o -name '*unified*' \) -type f 2>/dev/null | head -1)
  fi

  # working/ 진행 중 단일 통합 문서 확인
  # working/ 는 product 분리 없이 글로벌 통합 — 파일명 prefix 로 product 식별
  if [ -d "$WORKING_DIR" ]; then
    WORKING_DOC=$(find "$WORKING_DIR" -name "*${PRODUCT}*" -type f 2>/dev/null | head -1)
  fi

  # output/ 오늘 생성·수정된 .md 확인 (분석·문서 세션)
  # output/ 는 파일이 수십만 개라 훑는 데 오래 걸린다 — 작은 tasks/·working/ 에서 이미 찾았으면 건너뛴다
  if [ -z "$STAGE_DOC" ] && [ -z "$WORKING_DOC" ] && [ -d "$OUTPUT_DIR" ]; then
    OUTPUT_DOC=$(ff_any_md_since "$OUTPUT_DIR" "$TODAY_ISO")
  fi

  if [ -z "$STAGE_DOC" ] && [ -z "$OUTPUT_DOC" ] && [ -z "$WORKING_DOC" ]; then
    WARNINGS="${WARNINGS}\n[BLOCKED] 오늘자 산출물이 없습니다. 아래 중 1종 이상 필요:"
    WARNINGS="${WARNINGS}\n  - (코드 작업 신규 2026-05-12~) ~/.claude/docs/working/$TODAY/{yyyy-mm-dd}-${PRODUCT}-{작업명}.md (진행 중)"
    WARNINGS="${WARNINGS}\n    또는 ~/.claude/docs/${PRODUCT}/tasks/$TODAY/{작업명}/{yyyy-mm-dd}-{작업명}-unified.md (완료 후 자동 이동)"
    WARNINGS="${WARNINGS}\n  - (코드 작업 기존 < 2026-05-12) ~/.claude/docs/${PRODUCT}/tasks/$TODAY/{작업명}/{yyyy-mm-dd}-{작업명}-{analyze|plan|result}.md"
    WARNINGS="${WARNINGS}\n  - (분석·문서) ~/.claude/docs/${PRODUCT}/output/{category}/{제목}/{yyyy-mm-dd}-{제목}-{type}.md"
    BLOCKED=true
  fi
fi

# 차단 또는 통과
# 정책: exit 0 (stderr 경고만, 차단 없음)
# Why: Stop hook 매 턴 호출 + exit 2 차단 시 사용자 응답 대기 진입 자체 불가능
# (단일 응답 종료마다 차단되어 무한 reroll). stderr 안내로 Claude 자가 복구
# (CLAUDE.md §4 "Hook 차단 자가 복구" 룰) 신뢰. 산출물 누락은 1회 알림으로 충분.
if [ "$BLOCKED" = true ]; then
  WARN_FLAG="/tmp/claude_completeness_warned_${SESSION_ID}"
  if [ ! -f "$WARN_FLAG" ]; then
    touch "$WARN_FLAG"
    echo "" >&2
    echo "━━━ Session Completeness: 산출물 누락 알림 ━━━" >&2
    echo -e "$WARNINGS" >&2
    echo "" >&2
    echo "일일 기록 누락 시: ~/.claude/docs/${PRODUCT}/tasks/history.md 에 오늘 날짜 항목 + ~/.claude/docs/${PRODUCT}/tasks/${TODAY}/summary.md 파일 생성 권장" >&2
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" >&2
  fi
fi

# 세션 종료 시 플래그 정리
# NOTE: Stop hook은 "매 assistant 응답 종료"마다 호출됨 (실제 세션 종료 이벤트 아님).
#       gate 리셋을 여기서 하면 승인 누적이 무효화되어 매 턴 재승인이 필요해짐.
#       gate는 SessionStart(gate-init.sh)에서만 초기화하고, Stop에서는 건드리지 않는다.
# echo "0" > "$GATE_FILE" 2>/dev/null   # ← 제거: 매턴 리셋 방지
#
# EDIT_FLAG 도 매 턴 정리하면 다음 hook 인 pre-idle-selfcheck.sh 가 §2 면제 분기에 걸려
# 자가점검을 미발화시키는 결함이 발생함. SELFCHECK_DONE 플래그가 selfcheck 의 1회 제한을
# 자체 보장하므로 EDIT_FLAG 는 정리하지 않아도 무해 (SESSION_ID 별 파일 분리).
# rm -f "$EDIT_FLAG" 2>/dev/null   # ← 제거: selfcheck 미발화 결함 방지
rm -f "$NONCODE_FLAG" 2>/dev/null
#
# TEST_RUN 플래그도 위 EDIT_FLAG·GATE_FILE 과 같은 이유로 정리하지 않는다.
# Stop 은 "매 assistant 응답 종료" 마다 도는데 여기서 지우면, 테스트를 돌린 턴과
# git-quality-gate.sh 가 그 플래그를 읽는 턴 사이에 삭제가 끼어들어 "테스트 이력 없음" 으로
# 오판된다. SESSION_ID 별 파일이라 세션 간 오염 재사용도 없다.
# 근거 = backlog `2026-07-10-git-quality-gate-testflag-race.md` (국면1만 적용 —
# 국면2 cwd 판정 수정은 별도 판단).
# rm -f "/tmp/claude_test_run_${SESSION_ID}" 2>/dev/null   # ← 제거: flag race 방지

exit 0
