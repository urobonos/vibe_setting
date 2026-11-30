#!/usr/bin/env bash
# worktree-enforce.sh Bash 모드 — cd 위치 추적(bash-mutation-parse.py main 의 cd_base · cd_lost) 검증.
# 핵심 질문 = "셸이 실제로 쓰는 자리로 판정하는가" — cd 가 남는 곳(; · 줄바꿈 · &&)은 그 기준으로,
# 위치를 모르는 곳(변수 cd · 없는 디렉토리 · 조건부 · 파이프 · 백그라운드 · 서브셸 밖)은 미해석으로 막는다.
set -uo pipefail

HOOK="${1:-$(cd "$(dirname "$0")/.." && pwd)/worktree-enforce.sh}"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
check() {
  if [ "$2" = "$3" ]; then printf '   PASS %s (exit=%s)\n' "$1" "$3"; pass=$((pass+1))
  else printf '   FAIL %s — 기대 exit=%s 실제 exit=%s\n' "$1" "$2" "$3"; fail=$((fail+1)); fi
}

# cwd = 비면제 git 레포 A. D = 실재하는 면제 디렉토리(*/.claude/docs/*). 파서(Windows python)가 실재를 볼 수 있게 C:/ · /c/ 꼴로 쓴다
A="$TMP/repo-a"; mkdir -p "$A/src"
git -C "$A" init -q 2>/dev/null
printf 'x\n' > "$A/src/f.txt"; git -C "$A" add src/f.txt 2>/dev/null
git -C "$A" -c user.email=t@t -c user.name=t commit -qm init 2>/dev/null
D0="$TMP/h/.claude/docs/x"; mkdir -p "$D0/sub"
D=$(cygpath -m "$D0" 2>/dev/null || echo "$D0")          # C:/…
DU=$(cygpath -u "$D" 2>/dev/null || echo "$D0")          # /c/…
AS=$(cygpath -m "$A/src" 2>/dev/null || echo "$A/src")

run_bash() { # $1 명령
  local cmd; cmd=$(python -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$1")
  printf '{"session_id":"wtcd-1","tool_name":"Bash","cwd":"%s","tool_input":{"command":%s}}' "$A" "$cmd" \
  | (cd "$A" && bash "$HOOK") > "$TMP/o.txt" 2>&1
  echo $?
}
msg_unres() { grep -q '풀지 못해' "$TMP/o.txt" && echo unres || { grep -q 'worktree 진입 필수' "$TMP/o.txt" && echo repo || echo none; }; }

echo "== 1. cd 가 남는다 — 면제 디렉토리 기준으로 통과 =="
check "cd D; > rel"                      0 "$(run_bash "cd $D; echo a > rel.txt")"
check "cd D ⏎ > rel"                     0 "$(run_bash "cd $D
echo a > rel.txt")"
check "/c/ 꼴 cd"                         0 "$(run_bash "cd $DU; echo a > rel.txt")"
check "cd \"D\" && python heredoc ⏎ cat > rel <<EOF (02:05 재현)" 0 "$(run_bash "cd \"$D\" && python - <<'EOF'
p='x.php'
open(p,'w').write('a')
EOF
cat > rel.php <<'EOF'
<?php
EOF")"
check "cd D && cd sub; > rel"            0 "$(run_bash "cd $D && cd sub; echo a > rel.txt")"
check "cd D && a | tee rel (파이프 원소는 기준 유지)" 0 "$(run_bash "cd $D && echo a | tee rel.txt")"
check "(cd D; > rel) 서브셸 안"           0 "$(run_bash "(cd $D; echo a > rel.txt)")"
check "bash <<EOF 본문 안 cd · > rel"     0 "$(run_bash "bash <<EOF
cd $D
echo a > rel.txt
EOF")"

echo "== 2. 기준이 레포면 그 레포 파일로 차단 =="
check "cd 레포/src; > rel"               2 "$(run_bash "cd $AS; echo a > rel.txt")"
check "  └ 메시지 = 레포 경로 판정"       repo "$(msg_unres)"
grep -q "src/rel.txt" "$TMP/o.txt"; check "  └ 파일: …/src/rel.txt" 0 "$?"

echo "== 3. 위치를 모르면 미해석 차단 =="
check "없는 디렉토리로 cd; > rel"         2 "$(run_bash "cd $D/nope; echo a > rel.txt")"
check "  └ 미해석 문구"                   unres "$(msg_unres)"
check "cd \"\$X\"; > rel"                 2 "$(run_bash "cd \"\$X\"; echo a > rel.txt")"
check "  └ 미해석 문구 (이전: cwd 상대로 풀어 레포 판정)" unres "$(msg_unres)"
grep -q '위치를 모르는 cd' "$TMP/o.txt"; check "  └ 걸린 것: 위치를 모르는 cd" 0 "$?"
check "cd D || true; > rel"              2 "$(run_bash "cd $D || true; echo a > rel.txt")"
check "false && cd D; > rel (조건부 cd)"  2 "$(run_bash "false && cd $D; echo a > rel.txt")"
check "cd D | :; > rel"                  2 "$(run_bash "cd $D | :; echo a > rel.txt")"
check "cd D & > rel"                     2 "$(run_bash "cd $D & echo a > rel.txt")"
check "cd -; > rel"                      2 "$(run_bash "cd -; echo a > rel.txt")"
check "pushd D; > rel"                   2 "$(run_bash "pushd $D; echo a > rel.txt")"
check "bash <<EOF cd D EOF ⏎ > rel (본문 cd 는 밖에 안 남음)" 2 "$(run_bash "bash <<EOF
cd $D
EOF
echo a > rel.txt")"
check "echo \"\$(cat > rel)\"; cd D (치환은 끝에 붙는다)" 2 "$(run_bash "echo \"\$(cat > rel.txt)\"; cd $D")"

echo "== 4. 서브셸 · && 목록 밖은 원래 cwd =="
check "(cd D; :); > rel → cwd 레포"      2 "$(run_bash "(cd $D; :); echo a > rel.txt")"
check "  └ 레포 경로 판정"                repo "$(msg_unres)"
check "cd /tmp/없음 && > rel (목록 안은 실재 확인 없이 기준 — 기존 동작)" 0 "$(run_bash "cd /zz-none-$$ && echo a > rel.txt")"
check "cd /zz-none && a; > rel (목록 밖은 위치 미상)" 2 "$(run_bash "cd /zz-none-$$ && echo a; echo b > rel.txt")"

echo "== 5. 변수 차단 문구에 대상 원문 · 불신 사유 (B) =="
run_bash "N=$D; for f in a; do :; done; touch \$N/x" > /dev/null
grep -q '명령 자리에 for' "$TMP/o.txt" && grep -q '\$N/x' "$TMP/o.txt"; check "for → 사유 · 대상" 0 "$?"
run_bash "N=$D; sed 's/a/b/' y > \$N/o" > /dev/null
grep -q '작은따옴표' "$TMP/o.txt"; check "작은따옴표 → 사유" 0 "$?"
run_bash "cd \"\$X\"; echo > rel.txt" > /dev/null
! grep -q '변수 불신' "$TMP/o.txt"; check "변수 대상 없으면 불신 사유는 안 찍음" 0 "$?"

echo
echo "===== PASS $pass / FAIL $fail ====="
[ "$fail" -eq 0 ]
