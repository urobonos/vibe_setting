#!/usr/bin/env bash
# gate-enforce.sh plan-before 게이트의 think-oneshot measure 측정 트리 인정 경로 검증.
# 핵심 질문 = "환경변수만 세우면 열리는가 · 측정 트리 밖까지 열리는가" — 둘 다 아니어야 한다.
set -uo pipefail

HOOK="${1:-$(cd "$(dirname "$0")/../.." && pwd)/hooks/gate-enforce.sh}"
TMP=$(mktemp -d)
# 판정은 고정 경로(~/.claude/state/think-oneshot · ~/.claude/worktrees/think-measure)만 본다 — 시험 폴더를 실제 그 아래에 둔다
RUN="$HOME/.claude/state/think-oneshot/zz-gatetest-$$"
NAME="zz-gatetest-$$-m"
TREE="$HOME/.claude/worktrees/think-measure/$NAME"
trap 'rm -rf "$TMP" "$RUN" "$TREE"' EXIT
mkdir -p "$RUN" "$TREE/app"

pass=0; fail=0
check() {
  if [ "$2" = "$3" ]; then printf '   PASS %s (exit=%s)\n' "$1" "$3"; pass=$((pass+1))
  else printf '   FAIL %s — 기대 exit=%s 실제 exit=%s\n' "$1" "$2" "$3"; fail=$((fail+1)); fi
}

# REGISTRY 에 없을 SID 를 쓴다 — 계획 문서 경로로 통과하지 않게 (HOME 을 바꾸면 lib 를 못 찾아 검사 자체가 빠진다)
run_hook() { # $1 sid · $2 대상 · $3 run 폴더(빈 값 = 변수 없음)
  : > "/tmp/claude_gate_$1"
  printf '{"session_id":"%s","tool_name":"Write","cwd":"%s","tool_input":{"file_path":"%s"}}' "$1" "$TMP" "$2" \
  | if [ -n "$3" ]; then THINK_ONESHOT_RUN_DIR="$3" bash "$HOOK"; else env -u THINK_ONESHOT_RUN_DIR bash "$HOOK"; fi > "$TMP/o.txt" 2>&1
  local rc=$?
  rm -f "/tmp/claude_gate_$1" "/tmp/claude_code_touched_$1"
  echo $rc
}
mkrun() { # $1 STATE · $2 MODE · $3 MEASURE_DIR 이름
  printf '%s\n' "$1" > "$RUN/STATE"
  printf 'MODE: %s\nMEASURE_DIR: %s\nPUBLISH: claude_x.txt\n\n본문\n' "$2" "C:/Users/PV/.claude/docs/x/output/verification/$3" > "$RUN/request.md"
}
F="$TREE/app/Foo.php"

echo "== 1. 변수 없음 → 차단 (기존 동작 보존) =="
mkrun 'running (레인 3)' measure "$NAME"
check "변수 없음" 2 "$(run_hook bbbbbbb1-1 "$F" "")"

echo "== 2. running · measure · 측정 트리 안 → 통과 =="
check "측정 트리 인정" 0 "$(run_hook bbbbbbb1-2 "$F" "$RUN")"
WF=$(cygpath -m "$F" 2>/dev/null || echo "$F")
check "C:/ 꼴 · 대문자 경로" 0 "$(run_hook bbbbbbb1-3 "${WF^^}" "$RUN")"

echo "== 3. 상태 · 모드가 다르면 → 차단 =="
mkrun 'rejected' measure "$NAME"
check "STATE 가 running 아님" 2 "$(run_hook bbbbbbb1-4 "$F" "$RUN")"
mkrun 'running (레인 3)' doc "$NAME"
check "MODE doc" 2 "$(run_hook bbbbbbb1-5 "$F" "$RUN")"
printf 'running\n' > "$RUN/STATE"; printf '본문 먼저\n\nMODE: measure\nMEASURE_DIR: x/%s\n' "$NAME" > "$RUN/request.md"
check "머리 밖 MODE 줄은 판정 아님" 2 "$(run_hook bbbbbbb1-6 "$F" "$RUN")"

echo "== 4. 측정 트리 밖 → 차단 =="
mkrun 'running (레인 3)' measure "$NAME"
check "다른 이름 측정 트리" 2 "$(run_hook bbbbbbb1-7 "$HOME/.claude/worktrees/think-measure/other-$$/app/Foo.php" "$RUN")"
check "레인 worktree" 2 "$(run_hook bbbbbbb1-8 "$HOME/.claude/worktrees/think-oneshot-3/app/Foo.php" "$RUN")"
check "측정 트리 루트 이름 접두만 같음" 2 "$(run_hook bbbbbbb1-9 "$HOME/.claude/worktrees/think-measure/${NAME}x/Foo.php" "$RUN")"

echo "== 5. run 폴더가 state/think-oneshot 밖 → 차단 (같은 파일을 둬도) =="
cp "$RUN/STATE" "$RUN/request.md" "$TMP/"
check "가짜 run 폴더" 2 "$(run_hook bbbbbbb1-10 "$F" "$TMP")"
check "run 폴더 .. 세그먼트" 2 "$(run_hook bbbbbbb1-11 "$F" "$HOME/.claude/state/think-oneshot/../../../$(basename "$TMP")")"

echo
echo "===== PASS $pass / FAIL $fail ====="
[ "$fail" -eq 0 ]
