#!/bin/bash
# 공유 lib 는 하니스 hooks/lib 에 있다. 스크립트 위치 기준으로 찾아 $HOME 을 바꾼 테스트에서도
# 같은 파일을 쓰고, 플러그인이 캐시 사본으로 로드돼 상대경로가 없으면 $HOME 으로 되돌아간다
HARNESS_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../hooks/lib" 2>/dev/null && pwd)"
[ -f "$HARNESS_LIB/hook-input.sh" ] || HARNESS_LIB="$HOME/.claude/hooks/lib"
[ "${SKIP_HOOKS:-0}" = "1" ] && exit 0
source "$HARNESS_LIB/log-helper.sh" 2>/dev/null && log_event "working-release" "enter" "pid=$$"
# working-release.sh — Stop hook 진입 시 본인 세션 active entry 를 status=paused 로 변경 + lock 정리
#
# SSOT: ~/.claude/docs/claude-harness/tasks/20260515/active-task-registry/2026-05-15-active-task-registry-unified.md
# 트리거: 응답이 끝날 때마다 (Claude Code Stop event — 세션당 여러 번, 마지막 회가 세션 끝)
#
# 동작:
#   1. REGISTRY 의 본 세션 entry (status=active) 전체 → status=paused
#   2. 바꾼 entry 의 session lock(state/sessions/{slug}/{본 sid}.lock) 제거 (slug 폴더 비면 rmdir)
#   (1·2 = lib registry_release_session 한 번)
#
# Done 자동 이동은 working-lifecycle.sh 가 별도 처리 — 본 hook 은 lifecycle 보조.

# shellcheck disable=SC1091
source "$HARNESS_LIB/registry-utils.sh" 2>/dev/null || exit 0

STDIN_DATA=$(cat)

# session_id 추출 — bash 내장 (python 起動 제거)
SESSION_ID=""
[[ "$STDIN_DATA" =~ \"session_id\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]] && SESSION_ID="${BASH_REMATCH[1]}"

[ -z "$SESSION_ID" ] && exit 0

SID8="${SESSION_ID:0:8}"

# 위 1·2. 결과 줄·rc 는 버리고 출력 없이 끝낸다 (못 바꾼 행이 어떻게 남는지는 lib registry_release_session 주석).
#   lock 대기 예산 = 시도 4회 — working-lifecycle.sh WL_LOCK_RETRIES 와 같은 값·근거(바꾸면 둘을 함께 — 테스트 H2 가 E2 와 같은지 본다).
#   호출 앞 대입이라 env REGISTRY_LOCK_RETRIES 보다 우선한다. 기본 50회면 한 번만 기다려도 sleep 4.9초 + 시도마다 fork 라 Stop hook
#   timeout(5초)을 넘는다.
REGISTRY_LOCK_RETRIES=4 registry_release_session "$SID8" paused >/dev/null 2>&1

# DISPATCH 본 세션 claim 태그 release — orphan claim 원천 차단
#  REGISTRY/session-lock 만 정리하고 DISPATCH claim 을 남기면 세션 종료 후 orphan claim/lock 이
#  남아 다중 세션 race 의 원인이 된다. dispatch_release_session
#  으로 본 sid claim 태그를 available 복귀 + dispatch lock 정리. REGISTRY 해제 결과와 무관하게 실행.
source "$(dirname "${BASH_SOURCE[0]}")/lib/dispatch-utils.sh" 2>/dev/null \
  && dispatch_release_session "$SID8" >/dev/null 2>&1

exit 0
