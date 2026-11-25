#!/bin/bash
[ "${SKIP_HOOKS:-0}" = "1" ] && exit 0
# PreToolUse:Monitor Hook — 끝을 모르는 `tail -f` 감시를 막는다.
#
# Monitor 가 만료·TaskStop 으로 끝나면 감싸던 bash 만 죽는다. Windows(MSYS)에선 그 죽음이 파이프 자식에게
# 전달되지 않아 `tail -f 로그 | grep --line-buffered …` 가 고아로 남는다 — tail 은 로그 쓰기가 끝나도
# 기다리고, grep 은 출력할 줄이 없어 SIGPIPE 를 못 받는다. 그래서 tail 이 스스로 끝날 근거를 요구한다:
#   - 같은 tail 에 `--pid=<로그를 쓰는 PID>` (쓰는 쪽이 끝나면 같이 끝난다)
#   - 또는 같은 절 앞에 `timeout <시간>` (Monitor 가 먼저 죽어도 정해진 때 끝난다)
# 판정은 절(| ; && || & 개행) 단위다. 따옴표 안의 구분자도 절로 자르므로 오판은 차단 쪽으로만 난다.

source "$(dirname "$0")/lib/hook-input.sh"
hook_init
hook_read_stdin

[ "$(hook_parse_field tool_name)" = "Monitor" ] || exit 0
hook_parse_command
[ -n "$COMMAND" ] || exit 0

is_follow_flag() { # $1 = tail 뒤 낱말
  case "$1" in
    --follow|--follow=*) return 0 ;;
    --*) return 1 ;;
    -*[fF]*) [[ "$1" =~ ^-[A-Za-z0-9]+$ ]] ;;
    *) return 1 ;;
  esac
}

unbounded=""
while IFS= read -r seg; do
  read -ra w <<< "$seg"
  t=-1
  for i in "${!w[@]}"; do
    [ "${w[$i]##*/}" = tail ] && { t=$i; break; }
  done
  [ "$t" -ge 0 ] || continue
  follow=0; bounded=0
  for ((i = t + 1; i < ${#w[@]}; i++)); do
    is_follow_flag "${w[$i]}" && follow=1
    case "${w[$i]}" in --pid|--pid=*) bounded=1 ;; esac
  done
  for ((i = 0; i < t; i++)); do
    [ "${w[$i]##*/}" = timeout ] && bounded=1
  done
  [ $follow = 1 ] && [ $bounded = 0 ] && unbounded="${unbounded}  ${seg}"$'\n'
done < <(printf '%s\n' "$COMMAND" | sed -E 's/\|\||&&|[|;&]/\n/g')

[ -z "$unbounded" ] && exit 0
{
  echo "[monitor-tail-bound] 끝이 없는 tail -f 감시는 Monitor 가 끝난 뒤 고아로 남는다:"
  printf '%s' "$unbounded"
  echo "  고치기: 그 tail 에 --pid=<로그를 쓰는 PID> 를 붙이거나, 절 앞에 timeout <시간> 을 둔다."
  echo "    tail --pid=\"\$PID\" -n 0 -f run.log | grep --line-buffered -E 'ERROR|exit'"
  echo "    timeout 30m tail -n 0 -f run.log | grep --line-buffered -E 'ERROR|exit'"
  echo "  timeout 은 Monitor timeout_ms 이하로 둔다."
} >&2
exit 2
