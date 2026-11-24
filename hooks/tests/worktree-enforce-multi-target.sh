#!/usr/bin/env bash
# worktree-enforce.sh Bash 모드 — 대상이 여럿일 때 비면제 대상 전부를 git 소유권 확인하는지 검증.
#
# cwd 는 git 밖 디렉토리 N 이다. 레포 A 안 대상이 하나라도 섞이면 순서와 무관하게 차단, 전부 면제 · git 밖이면 통과.
set -uo pipefail

HOOK="${1:-$(cd "$(dirname "$0")/.." && pwd)/worktree-enforce.sh}"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
check() {
  if [ "$2" = "$3" ]; then printf '   PASS %s (exit=%s)\n' "$1" "$3"; pass=$((pass+1))
  else printf '   FAIL %s — 기대 exit=%s 실제 exit=%s\n' "$1" "$2" "$3"; fail=$((fail+1)); fi
}

A="$TMP/repo-a"; mkdir -p "$A/src"
git -C "$A" init -q 2>/dev/null
N="$TMP/nogit"; mkdir -p "$N"
D="$TMP/h/.claude/docs/x"; mkdir -p "$D"   # */.claude/docs/* 면제 매칭

run_bash() { # $1 명령
  local cmd; cmd=$(python -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$1")
  printf '{"session_id":"wtmt-1","tool_name":"Bash","cwd":"%s","tool_input":{"command":%s}}' "$N" "$cmd" \
  | (cd "$N" && bash "$HOOK") > "$TMP/o.txt" 2>&1
  echo $?
}

echo "== 차단 — 레포 대상이 하나라도 섞임 =="
check "1 git 밖 먼저 · 레포 뒤"              2 "$(run_bash "touch $N/a $A/src/b")"
check "2 레포 먼저 · git 밖 뒤 (순서 바꿈)"   2 "$(run_bash "touch $A/src/b $N/a")"
check "3 면제 먼저 · 레포 뒤"                 2 "$(run_bash "touch $D/a $A/src/b")"
check "4 git 밖 · 면제 · 레포 셋"             2 "$(run_bash "touch $N/a $D/b $A/src/c")"
check "5 리다이렉트 git 밖 + 절 뒤 레포"      2 "$(run_bash "echo x > $N/o; touch $A/src/z")"
check "6 전부 레포"                           2 "$(run_bash "touch $A/src/a $A/src/b")"
check "7 레포 안 신규 하위 디렉토리"          2 "$(run_bash "mkdir -p $N/k $A/new/deep")"

echo "== 통과 — 전부 면제 또는 git 밖 =="
check "8 전부 면제"                           0 "$(run_bash "touch $D/a $D/b")"
check "9 전부 git 밖"                         0 "$(run_bash "touch $N/a $N/b")"
check "10 면제 + git 밖"                      0 "$(run_bash "touch $D/a $N/b")"
check "11 git 밖 + 면제 (순서 바꿈)"          0 "$(run_bash "touch $N/b $D/a")"

echo "== 차단 — fail-closed 유지 =="
check "12 미해석 \$X 먼저 · 레포 뒤"           2 "$(run_bash "touch \$X/b $A/src/c")"
check "13 대조 — 미해석만 · cwd git 밖은 기존대로 통과" 0 "$(run_bash "touch \$X/b $N/a")"

check "14 레포 대상 + 대상 없는 rm -f"        2 "$(run_bash "touch $A/src/b; rm -f")"
check "15 레포 대상 + dd of= (대상 미추출)"    2 "$(run_bash "touch $A/src/b; dd if=/dev/null of=x count=0")"
check "16 대조 — git 밖 대상 + rm -f, cwd git 밖" 0 "$(run_bash "touch $N/a; rm -f")"

check "17 상대 .. 로 레포 안 (cwd git 밖)"       2 "$(run_bash "touch ../repo-a/src/rel")"
check "18 절대 N/.. 로 레포 안"              2 "$(run_bash "touch $N/../repo-a/src/abs")"
check "19 대조 — .. 로 git 밖"               0 "$(run_bash "touch $N/../nogit/z")"

echo "== 성능 — git 밖 대상 60개 + 레포 1개 (훅 timeout 15초) =="
many=""; for i in $(seq 1 60); do mkdir -p "$N/d$i"; many="$many $N/d$i/f"; done
t0=$(date +%s)
check "20 다수 대상 뒤 레포"                  2 "$(run_bash "touch$many $A/src/last")"
el=$(( $(date +%s) - t0 ))
check "21 다수 대상 10초 이내 (실측 ${el}s)"   1 "$([ "$el" -lt 10 ] && echo 1 || echo 0)"

echo
echo "===== PASS $pass / FAIL $fail ====="
[ "$fail" -eq 0 ]
