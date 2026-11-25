#!/usr/bin/env bash
# monitor-tail-bound.sh — Monitor 의 끝없는 tail -f 차단 판정.
# 통과 케이스가 대조군이다: 같은 tail -f 에 --pid / timeout 만 더한 꼴이 0 이어야 차단이 형태 때문임이 갈린다.
set -uo pipefail

HOOK="${1:-$(cd "$(dirname "$0")/.." && pwd)/monitor-tail-bound.sh}"
pass=0; fail=0
check() {
  if [ "$2" = "$3" ]; then printf '   PASS %s (exit=%s)\n' "$1" "$3"; pass=$((pass+1))
  else printf '   FAIL %s — 기대 exit=%s 실제 exit=%s\n' "$1" "$2" "$3"; fail=$((fail+1)); fi
}
run() { # $1 도구 $2 명령
  local cmd; cmd=$(python -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$2")
  printf '{"session_id":"mtb-1","tool_name":"%s","tool_input":{"description":"d","timeout_ms":1800000,"command":%s}}' "$1" "$cmd" \
  | bash "$HOOK" > /dev/null 2>&1
  echo $?
}
M() { run Monitor "$1"; }

echo "== 차단 — 끝 근거 없는 follow =="
check "tail -f | grep"                     2 "$(M "tail -f a.log | grep --line-buffered X")"
check "tail -n 0 -F"                       2 "$(M "tail -n 0 -F a.log | grep --line-buffered X")"
check "tail -fn0 묶음 플래그"              2 "$(M "tail -fn0 a.log")"
check "tail --follow=name"                 2 "$(M "tail --follow=name a.log")"
check "절대경로 /usr/bin/tail -f"          2 "$(M "/usr/bin/tail -f a.log")"
check "cd && tail -f"                      2 "$(M "cd /c/x && tail -f a.log | grep --line-buffered X")"
check "둘째 줄의 tail -f"                  2 "$(M $'echo start\ntail -f a.log | grep --line-buffered X')"
check "timeout 이 다른 절에만"             2 "$(M "timeout 60 cat a.log; tail -f b.log")"
check "--pid 가 다른 tail 에만"            2 "$(M "tail --pid=1 -f a.log; tail -f b.log")"

echo "== 통과 — 끝 근거 있음 (대조군) =="
check "tail --pid=N -f"                    0 "$(M "tail --pid=123 -f a.log | grep --line-buffered X")"
check "tail -f --pid \$P"                  0 "$(M "tail -n 0 -f --pid \$P a.log | grep --line-buffered X")"
check "timeout 1800 tail -f"               0 "$(M "timeout 1800 tail -f a.log | grep --line-buffered X")"
check "timeout --foreground 30m tail -F"   0 "$(M "timeout --foreground 30m tail -F a.log")"
check "follow 없는 tail -n +1"             0 "$(M "tail -n +1 a.log | grep X")"
check "tail -n 50 (n 값만)"                0 "$(M "tail -n 50 a.log")"
check "grep -f (tail 아님)"                0 "$(M "grep -f pats.txt a.log")"
check "poll 루프"                          0 "$(M "while true; do gh pr checks 1 || true; sleep 30; done")"

echo "== 범위 밖 =="
check "Bash 도구의 tail -f"                0 "$(run Bash "tail -f a.log")"
check "ws 감시 (command 없음)"             0 "$(printf '{"tool_name":"Monitor","tool_input":{"description":"d","timeout_ms":1000,"ws":{"url":"wss://x"}}}' | bash "$HOOK" >/dev/null 2>&1; echo $?)"
check "SKIP_HOOKS=1"                       0 "$(cmd='"tail -f a"'; printf '{"tool_name":"Monitor","tool_input":{"command":%s}}' "$cmd" | SKIP_HOOKS=1 bash "$HOOK" >/dev/null 2>&1; echo $?)"

echo "== 결과: PASS $pass / FAIL $fail"
[ "$fail" = 0 ]
