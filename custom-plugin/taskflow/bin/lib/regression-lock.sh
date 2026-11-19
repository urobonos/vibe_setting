#!/usr/bin/env bash
# 회귀 공용 잠금 — 샌드박스 DB(athena_dev 등)를 쓰는 회귀·측정을 전부 하나로 직렬화한다 (SSOT).
# code-loop.sh 의 셸 회귀·phpstan 과 THINK 계열 측정 스크립트가 같은 잠금을 source 해서 쓴다.
#
# 사용 (스크립트 — 잠금·실행·해제를 한 프로세스 안에서):
#   . ~/.claude/custom-plugin/taskflow/bin/lib/regression-lock.sh
#   regression_lock "claude_iss1348-regression (THINK-SUB 측정)"
#   trap regression_unlock EXIT
#   php vendor/bin/phpunit ...
#   regression_unlock
# 도구 호출을 나눠 잠그고 다음 호출에서 실행하면 안 된다 — 잠근 셸이 끝나는 순간 다음 대기자가 넘겨받는다.
#
# 소유자는 잠금을 잡은 셸의 $BASHPID 다 — 서브셸에서 돌아도 그 서브셸이 살아 있는 동안만 잠금이 유효하고,
# 죽으면 다음 대기자가 넘겨받는다($$ 는 호출 셸이라 먼저 죽으면 살아 있는 잠금을 뺏긴다).
# 해제는 같은 셸에서 한다. 소유 pid 가 내 것이 아니면 아무것도 하지 않는다(남의 잠금을 지우지 않는다).
# Git Bash 엔 flock 이 없어 mkdir 로 잡는다. set -e 셸에서도 쓰므로 실패가 정상인 명령은 전부 `|| true`.

REGRESSION_LOCK="${REGRESSION_LOCK:-$HOME/.claude/state/code-loop/.regression.lock}"
REGRESSION_LOCK_STALE_SEC="${REGRESSION_LOCK_STALE_SEC:-60}"   # pid 없는 잠금·회수 표식을 죽은 것으로 보는 나이

regression_lock_age() {
  local m
  m=$(stat -c %Y "$1" 2>/dev/null || true)
  [ -n "$m" ] || { echo 0; return 0; }
  echo $(( $(date +%s) - m ))
}

# 소유자가 죽었으면(또는 pid 없이 STALE 초 넘게 방치됐으면) 잠금을 치운다.
# 회수는 별도 표식(.reclaim) 하나로 한 번에 한 명만 한다 — 표식 안에서 pid 를 다시 읽어 처음 본 죽은 pid 와
# 같을 때만 지운다. 그 사이 다른 대기자가 이미 회수하고 새로 잡았으면 pid 가 달라 건드리지 않는다.
regression_lock_reclaim() {
  local p="$1" mark="$REGRESSION_LOCK.reclaim" now
  # 표식을 못 잡으면 1 — 호출자는 곧바로 재시도하지 않고 폴링 간격만큼 쉰다(남이 회수 중이면 헛돌지 않게)
  if ! mkdir "$mark" 2>/dev/null; then
    [ "$(regression_lock_age "$mark")" -gt "$REGRESSION_LOCK_STALE_SEC" ] && { rmdir "$mark" 2>/dev/null || true; }
    return 1
  fi
  now=$(cat "$REGRESSION_LOCK/pid" 2>/dev/null || true)
  # pid 없는 잠금은 표식 안에서 나이도 다시 본다 — 그 사이 남이 회수하고 새로 mkdir 한(아직 pid 를 못 쓴) 잠금일 수 있다
  if [ "$now" = "$p" ] && { [ -n "$p" ] || [ "$(regression_lock_age "$REGRESSION_LOCK")" -gt "$REGRESSION_LOCK_STALE_SEC" ]; }; then
    rm -f "$REGRESSION_LOCK/pid" "$REGRESSION_LOCK/owner"; rmdir "$REGRESSION_LOCK" 2>/dev/null || true
  fi
  rmdir "$mark" 2>/dev/null || true
}

# $1 = 소유 설명(선택, 진단용 — `owner` 파일). 잡을 때까지 기다린다
regression_lock() {
  local p
  mkdir -p "$(dirname "$REGRESSION_LOCK")"
  until mkdir "$REGRESSION_LOCK" 2>/dev/null; do
    p=$(cat "$REGRESSION_LOCK/pid" 2>/dev/null || true)
    if { [ -n "$p" ] && ! kill -0 "$p" 2>/dev/null; } \
       || { [ -z "$p" ] && [ "$(regression_lock_age "$REGRESSION_LOCK")" -gt "$REGRESSION_LOCK_STALE_SEC" ]; }; then
      regression_lock_reclaim "$p" && continue
    fi
    sleep "${REGRESSION_LOCK_POLL_SEC:-10}"
  done
  echo "$BASHPID" > "$REGRESSION_LOCK/pid"
  if [ -n "${1:-}" ]; then printf '%s\t%s\n' "$1" "$(date '+%Y-%m-%d %H:%M:%S')" > "$REGRESSION_LOCK/owner"; fi
}

regression_unlock() {
  [ "$(cat "$REGRESSION_LOCK/pid" 2>/dev/null || true)" = "$BASHPID" ] || return 0
  rm -f "$REGRESSION_LOCK/pid" "$REGRESSION_LOCK/owner"; rmdir "$REGRESSION_LOCK" 2>/dev/null || true
}
