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

run_bash_in() { # $1 cwd / $2 명령
  local cmd; cmd=$(python -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$2")
  printf '{"session_id":"wtmt-1","tool_name":"Bash","cwd":"%s","tool_input":{"command":%s}}' "$1" "$cmd" | (cd "$1" && bash "$HOOK") > "$TMP/o.txt" 2>&1
  echo $?
}
run_bash() { run_bash_in "$N" "$1"; }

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

echo "== 성능 — git 밖 대상 60개 + 레포 1개: git 밖 대상에서는 git 을 부르지 않는다 =="
many=""; for i in $(seq 1 60); do mkdir -p "$N/d$i"; many="$many $N/d$i/f"; done
mkdir -p "$TMP/shim"; RG=$(command -v git)
printf '#!/usr/bin/env bash
echo x >> "%s/gitcalls"
exec "%s" "$@"
' "$TMP" "$RG" > "$TMP/shim/git"; chmod +x "$TMP/shim/git"
: > "$TMP/gitcalls"; t0=$(date +%s)
check "20 다수 대상 뒤 레포"                  2 "$(PATH="$TMP/shim:$PATH" run_bash "touch$many $A/src/last")"
n=$(wc -l < "$TMP/gitcalls" | tr -d ' ')
check "21 git 호출 5회 이하 (실측 ${n}회 · $(( $(date +%s) - t0 ))s 참고)" 1 "$([ "$n" -le 5 ] && echo 1 || echo 0)"

echo "== 링크 — git 밖 경로가 레포를 가리킴 =="
MSYS=winsymlinks:nativestrict ln -s "$A/src" "$N/sl" 2>/dev/null || echo "   (심볼릭 링크 생성 실패 — 개발자 모드/권한)"
cmd //c mklink //J "$(cygpath -w "$N/jx")" "$(cygpath -w "$A/src")" >/dev/null 2>&1
run_edit() { printf '{"session_id":"wtmt-1","tool_name":"Edit","cwd":"%s","tool_input":{"file_path":"%s"}}' "$N" "$1" | (cd "$N" && bash "$HOOK") > "$TMP/o.txt" 2>&1; echo $?; }
skip=0
if [ -L "$N/sl" ]; then
  check "22 심볼릭 링크 안 (절대)"   2 "$(run_bash "touch $N/sl/s2")"
  check "23 심볼릭 링크 안 (cwd 상대)" 2 "$(run_bash "touch sl/s3")"
  check "25 Edit 심볼릭 링크 안"      2 "$(run_edit "$N/sl/e.php")"
else echo "   SKIP 22·23·25 — 심볼릭 링크를 만들지 못했다(개발자 모드/권한)"; skip=$((skip+3)); fi
if [ -d "$N/jx" ]; then
  check "24 정션 안"                2 "$(run_bash "touch $N/jx/j1")"
  check "26 Edit 정션 안 (C:/ 표기)"  2 "$(run_edit "$(cygpath -m "$N/jx/j.php")")"
else echo "   SKIP 24·26 — 정션을 만들지 못했다(Windows 밖)"; skip=$((skip+2)); fi

if [ -L "$N/sl" ]; then
  ( cd "$N" && MSYS=winsymlinks:nativestrict ln -s sl l2 2>/dev/null && MSYS=winsymlinks:nativestrict ln -s l2 l3 2>/dev/null )
fi
if [ -L "$N/l3" ] && [ -d "$N/l3" ]; then
  check "27 링크 체인 cwd · 명령 치환 대상"  2 "$(run_bash_in "$N/l3" 'touch $(echo zz)')"
  check "28 링크 체인 cwd · 대상 미추출 dd"  2 "$(run_bash_in "$N/l3" 'dd if=/dev/null of=dd1 count=0')"
  check "29 링크 체인 안 대상"             2 "$(run_bash "touch $N/l3/c1")"
  check "30 Edit 링크 체인 안"             2 "$(run_edit "$N/l3/c.php")"
else echo "   SKIP 27~30 — 링크 체인을 만들지 못했다"; skip=$((skip+4)); fi

echo "== fail-closed — .git 이 있는데 git 이 판정을 못 함 =="
mkdir -p "$N/bad"; printf 'gitdir: /nonexistent-wtmt
' > "$N/bad/.git"
check "31 손상된 .git 아래 대상"          2 "$(run_bash "touch $N/bad/x")"
check "32 대조 — git 밖 형제"            0 "$(run_bash "touch $N/a")"
check "33 레포 .git 디렉토리 안 (rev-parse false)" 2 "$(run_bash "touch $A/.git/zz")"
check "34 GIT_WORK_TREE 만 설정 · git 밖 대상" 0 "$(export GIT_WORK_TREE="$A"; run_bash "touch $N/a")"
check "35 GIT_WORK_TREE 만 설정 · 레포 대상"  2 "$(export GIT_WORK_TREE="$A"; run_bash "touch $A/src/q")"

echo
echo "===== PASS $pass / FAIL $fail / SKIP ${skip:-0} ====="
[ "$fail" -eq 0 ]
