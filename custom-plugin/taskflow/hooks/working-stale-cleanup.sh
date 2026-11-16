#!/bin/bash
# 공유 lib 는 하니스 hooks/lib 에 있다. 스크립트 위치 기준으로 찾아 $HOME 을 바꾼 테스트에서도
# 같은 파일을 쓰고, 플러그인이 캐시 사본으로 로드돼 상대경로가 없으면 $HOME 으로 되돌아간다
HARNESS_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../hooks/lib" 2>/dev/null && pwd)"
[ -f "$HARNESS_LIB/hook-input.sh" ] || HARNESS_LIB="$HOME/.claude/hooks/lib"
[ "${SKIP_HOOKS:-0}" = "1" ] && exit 0
source "$HARNESS_LIB/log-helper.sh" 2>/dev/null && log_event "working-stale-cleanup" "enter" "pid=$$"
# working-stale-cleanup.sh — SessionStart hook 진입 시 잔여 자원 정리 (lock + 빈 worktree 폴더)
#
# SSOT: ~/.claude/docs/claude-harness/tasks/20260515/active-task-registry/2026-05-15-active-task-registry-unified.md
#
# 동작:
#   §A) stale lock 정리 (24h 초과)
#     1. state/sessions/**/*.lock 중 mtime > 24h 인 lock 파일 추출
#     2. 해당 lock 의 slug+sid 매칭 REGISTRY entry → status=stale 변경 (제거 X — 사용자 확인 후 결정)
#     3. lock 파일 자체는 제거 (slug 폴더 비면 rmdir)
#   §B) 빈 worktree 폴더 정리 (비파괴)
#     1. ~/.claude/worktrees/* 디렉토리 스캔
#     2. 비어있는 폴더만 rmdir (비어있지 않으면 자동 실패 = 안전 잠금)
#     3. Windows handle 일시 점유 시 자동 skip (다음 SessionStart 재시도)
#   §C) 정리 결과 stderr 1줄 보고 (각 영역 별)

# shellcheck disable=SC1091
source "$HARNESS_LIB/registry-utils.sh" 2>/dev/null

STALE_HOURS="${STALE_HOURS:-24}"

# §A) stale lock 정리
CLEANED=0
if [ -d "${SESSIONS_DIR:-}" ]; then
  STALE_LOCKS=$(session_lock_list_stale 2>/dev/null)
  if [ -n "$STALE_LOCKS" ]; then
    while IFS= read -r lock_file; do
      [ -z "$lock_file" ] && continue
      [ -f "$lock_file" ] || continue

      # path: $SESSIONS_DIR/{slug}/{sid}.lock
      base=$(basename "$lock_file" .lock)
      slug_dir=$(dirname "$lock_file")
      slug=$(basename "$slug_dir")

      registry_mark_stale "$slug" "$base" 2>/dev/null
      rm -f "$lock_file" 2>/dev/null
      rmdir "$slug_dir" 2>/dev/null || true
      CLEANED=$((CLEANED + 1))
    done <<<"$STALE_LOCKS"
  fi
fi

if [ "$CLEANED" -gt 0 ]; then
  echo "[working-stale-cleanup] ${CLEANED}건 stale lock 정리 (>${STALE_HOURS}h) — REGISTRY status=stale" >&2
fi

# §B) 빈 worktree 폴더 정리 (비파괴 — 비어있지 않으면 rmdir 자동 실패)
WORKTREES_DIR="${HOME}/.claude/worktrees"
WT_CLEANED=0
if [ -d "$WORKTREES_DIR" ]; then
  for wt_dir in "$WORKTREES_DIR"/*/; do
    [ -d "$wt_dir" ] || continue
    if [ -z "$(ls -A "$wt_dir" 2>/dev/null)" ]; then
      if rmdir "$wt_dir" 2>/dev/null; then
        WT_CLEANED=$((WT_CLEANED + 1))
      fi
    fi
  done
fi

if [ "$WT_CLEANED" -gt 0 ]; then
  echo "[working-stale-cleanup] ${WT_CLEANED}건 빈 worktree 폴더 정리" >&2
fi

# §D) 잔존 worktree 감지 (read-only 보고 — 판정은 bin/worktree-gc.sh dry-run 한 곳에서만)
# `merged + ahead 0` 하나로는 "정착 끝"과 "갓 만들어 아직 커밋 전"이 구분되지 않는다. 판정 기준(나이·미커밋·
# code-loop run·발행 요청서 소유)과 제외 사유 집계는 worktree-gc.sh 가 SSOT. 실제 제거는 그 스크립트 --apply 만.
# 이 hook 은 제거 명령을 안내하지 않는다. 실패해도 비차단(exit 0).
GC_SH="$(cd "$(dirname "${BASH_SOURCE[0]}")/../bin" 2>/dev/null && pwd)/worktree-gc.sh"
# 판정은 worktree 수에 비례해 분 단위라 SessionStart timeout(10s) 안에 못 끝난다 — 백그라운드로 다음 회차용
# 캐시를 갱신하고, 이번 회차는 직전 캐시만 보고한다.
GC_CACHE="$HOME/.claude/state/worktree-gc.last.tsv"
if [ -f "$GC_SH" ]; then
  mkdir -p "$(dirname "$GC_CACHE")" 2>/dev/null
  gc_out=$(cat "$GC_CACHE" 2>/dev/null)
  ( bash "$GC_SH" >"$GC_CACHE.tmp" 2>/dev/null && mv "$GC_CACHE.tmp" "$GC_CACHE" ) </dev/null >/dev/null 2>&1 &
  disown 2>/dev/null
  gc_cand=$(printf '%s\n' "$gc_out" | awk -F'\t' '$1=="CANDIDATE"{printf "%s [%s]; ", $3, $4}')
  gc_sum=$(printf '%s\n' "$gc_out" | awk -F'\t' '$1=="SUMMARY"{for(i=2;i<=NF;i++) printf " %s", $i}')
  if [ -n "$gc_cand" ]; then
    echo "[working-stale-cleanup] worktree 정리 후보(병합완료·미커밋0·비소유·48h+): ${gc_cand}— 제거 = bash \"$GC_SH\" --apply (사용자 승인 후)" >&2
  fi
  [ -n "$gc_sum" ] && echo "[working-stale-cleanup] worktree 판정:${gc_sum}" >&2
fi

exit 0
