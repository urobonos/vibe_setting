#!/bin/bash
# 공유 lib 는 하니스 hooks/lib 에 있다. 스크립트 위치 기준으로 찾아 $HOME 을 바꾼 테스트에서도
# 같은 파일을 쓰고, 플러그인이 캐시 사본으로 로드돼 상대경로가 없으면 $HOME 으로 되돌아간다
# 이 hook 은 모든 Edit/Write 마다 돈다. Git Bash 는 fork 1회가 0.1~0.3초라 서브셸·외부 명령을 쓰면
# timeout 5초를 넘어 등록이 조용히 빠진다 — 셸 내장으로 처리한다 (회귀 = hooks/tests/registry-hook-test.sh)
SELF_DIR="${BASH_SOURCE[0]//\\//}"
case "$SELF_DIR" in */*) SELF_DIR="${SELF_DIR%/*}" ;; *) SELF_DIR=. ;; esac
HARNESS_LIB="$SELF_DIR/../../../hooks/lib"
[ -f "$HARNESS_LIB/hook-input.sh" ] || HARNESS_LIB="$HOME/.claude/hooks/lib"
[ "${SKIP_HOOKS:-0}" = "1" ] && exit 0
source "$HARNESS_LIB/log-helper.sh" 2>/dev/null && log_event "working-register" "enter" "pid=$$"
# working-register.sh — PreToolUse Edit/Write working/*.md 진입 시 REGISTRY entry 등록 + lock 생성
#
# SSOT: ~/.claude/docs/claude-harness/tasks/20260515/active-task-registry/2026-05-15-active-task-registry-unified.md
# 짝 hook: working-heartbeat.sh (PostToolUse) / working-release.sh (Stop) / working-stale-cleanup.sh (SessionStart)
#
# 충돌 정책: 동일 slug 다른 session_id 점유 시 stderr 경고 (exit 0, 차단 X — 사용자 결정 우선)

# shellcheck disable=SC1091
source "$HARNESS_LIB/registry-utils.sh" 2>/dev/null || exit 0
# shellcheck disable=SC1091
source "$HARNESS_LIB/path-utils.sh" 2>/dev/null || exit 0

STDIN_DATA=$(cat)

# 파싱 = bash 정규식 (working-heartbeat.sh · hook-input.sh 의 primary 와 같은 식) — python 기동 없음.
# 값은 JSON 이스케이프 원문이다: 경로의 \\ 는 normalize_path 가, cwd 의 \ 는 registry_sanitize_into 가 지운다.
[[ "$STDIN_DATA" =~ \"hook_event_name\"[[:space:]]*:[[:space:]]*\"PreToolUse\" ]] || exit 0
TOOL_NAME=""; [[ "$STDIN_DATA" =~ \"tool_name\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]] && TOOL_NAME="${BASH_REMATCH[1]}"
case "$TOOL_NAME" in Edit|Write|MultiEdit|NotebookEdit) ;; *) exit 0 ;; esac
FILE_PATH=""; [[ "$STDIN_DATA" =~ \"file_path\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]] && FILE_PATH="${BASH_REMATCH[1]}"
SESSION_ID=""; [[ "$STDIN_DATA" =~ \"session_id\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]] && SESSION_ID="${BASH_REMATCH[1]}"
CWD=""; [[ "$STDIN_DATA" =~ \"cwd\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]] && CWD="${BASH_REMATCH[1]}"

[ -z "$FILE_PATH" ] && exit 0
[ -z "$SESSION_ID" ] && exit 0

# 정규화(서브셸 1회) 전에 필요조건으로 거른다 — 정규화는 구분자만 바꾸므로 docs·working 은 그대로 남는다
[[ "$FILE_PATH" == *docs*working* ]] || exit 0

# Windows backslash → forward slash 정규화 (path-utils.sh::normalize_path SSOT)
FILE_PATH_NORM=$(normalize_path "$FILE_PATH")
[[ "$FILE_PATH_NORM" =~ /docs/working/[0-9]{8}/[^/]+\.md$ ]] || exit 0

# step 평면 파일은 마스터 작업의 파생 실행 단위 — 별도 REGISTRY entry/lock 생성 금지 (보완형 step 정책)
# Why: 마스터만 registry 등록, step 등록 시 working-lifecycle move-cleanup(마스터 slug 매칭)이
#      step entry/lock 을 정리하지 못해 orphan 누적 (CLAUDE.md §4.4 장기 누적 경고)
[[ "$FILE_PATH_NORM" =~ -step-[0-9]+-[^/]*\.md$ ]] && exit 0

FILENAME="${FILE_PATH_NORM##*/}"
[[ "$FILENAME" =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2}) ]] || exit 0
DATE_PART="${BASH_REMATCH[1]}"

REST_NAME=${FILENAME#${DATE_PART}-}
REST_NAME=${REST_NAME%.md}

# product 매칭 (working-lifecycle.sh 와 동일 로직)
PRODUCT=""
SLUG=""
DOCS_ROOT="$HOME/.claude/docs"
for candidate in "$DOCS_ROOT"/*/; do
  [ -d "$candidate" ] || continue
  CAND_NAME="${candidate%/}"
  CAND_NAME="${CAND_NAME##*/}"
  case "$CAND_NAME" in
    working|references) continue ;;
  esac
  if [[ "$REST_NAME" == "${CAND_NAME}-"* ]]; then
    if [ -z "$PRODUCT" ] || [ ${#CAND_NAME} -gt ${#PRODUCT} ]; then
      PRODUCT="$CAND_NAME"
      SLUG=${REST_NAME#${CAND_NAME}-}
    fi
  fi
done

[ -z "$SLUG" ] && exit 0
[ -z "$PRODUCT" ] && PRODUCT="claude-harness"

SID8="${SESSION_ID:0:8}"

registry_add "$SLUG" "$PRODUCT" "$SID8" "$CWD" "$FILE_PATH_NORM" SAME_SLUG_ROWS 2>/dev/null

# 충돌 감지 — 갱신 직전 같은 slug 를 다른 세션이 active 로 쥐고 있었으면 경고 (행은 registry_add 가 같은 읽기에서 넘긴다)
for line in "${SAME_SLUG_ROWS[@]}"; do
  # 행 = `| slug | product | sid | started | last_update | status | cwd | working_file |` → '|' 로 잘라 sid·status 칸
  IFS='|' read -r _ _ _ OTHER_SID _ _ OTHER_STATUS _ <<<"$line"
  OTHER_SID="${OTHER_SID//[[:space:]]/}"
  OTHER_STATUS="${OTHER_STATUS//[[:space:]]/}"
  if [ -n "$OTHER_SID" ] && [ "$OTHER_SID" != "$SID8" ] && [ "$OTHER_STATUS" = "active" ]; then
    echo "[working-register] ⚠ 동일 slug '$SLUG' 다른 세션 점유: $OTHER_SID (status=$OTHER_STATUS)" >&2
    echo "                  본 세션 ($SID8) 도 active 등록 — 동시 편집 충돌 주의" >&2
  fi
done

session_lock_create "$SLUG" "$SID8" 2>/dev/null

exit 0
