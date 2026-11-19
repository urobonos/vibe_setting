#!/usr/bin/env bash
# code-loop 변이 스크래치 소유 PID — 호출 셸이 먼저 죽어도 다른 run 의 고아 청소가 살아 있는 스크래치를
# 지우지 않는지, 진짜 고아는 여전히 지우는지 본다. 실 함수(mutation_scratch_prepare·remove)를 code-loop.sh 에서
# 추출하고 임시 git 레포에 실 worktree 를 만든다.
#
# 사용: bash custom-plugin/taskflow/bin/tests/code-loop-mut-owner.sh
set -uo pipefail

SUT="$(cd "$(dirname "$0")/.." && pwd)/code-loop.sh"
[ -f "$SUT" ] || { echo "code-loop.sh 를 못 찾았다: $SUT"; exit 1; }

TMP=$(mktemp -d)
trap 'git -C "$TMP/repo" worktree list --porcelain 2>/dev/null | sed -n "s/^worktree //p" | grep "/code-loop-mut$" | while IFS= read -r w; do git -C "$TMP/repo" worktree remove --force "$w" 2>/dev/null; done; rm -rf "$TMP"' EXIT

pass=0 fail=0
check() {
  if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "   PASS $1"
  else fail=$((fail + 1)); echo "   FAIL $1 — 기대 [$2] 실제 [$3]"; fi
}

FN="$TMP/fn.sh" REPO="$TMP/repo"
for f in mutation_split mutation_scratch_copy_ignored mutation_scratch_prepare mutation_scratch_remove; do
  awk -v h="$f() {" 'index($0, h) == 1 {p=1} p {print} p && /^}/ {p=0}' "$SUT" >> "$FN"
done
git -C "$TMP" init -q repo
echo a > "$REPO/a"; git -C "$REPO" add a 2>/dev/null
git -C "$REPO" -c user.email=t@t -c user.name=t commit -qm init
echo b > "$REPO/a"

echo "== A. 소유 표시는 루프 서브셸 PID(\$BASHPID) — 호출 셸 PID(\$\$) 가 아니다 =="
check "owner.pid 가 BASHPID" 1 "$(grep -c 'echo "\$BASHPID" > "\$(dirname "\$scratch")/owner.pid"' "$SUT")"
check "회귀 잠금 pid 가 BASHPID" 1 "$(grep -c 'echo "\$BASHPID" > "\$REGRESSION_LOCK/pid"' "$(dirname "$SUT")/lib/regression-lock.sh")"

# 러너 A: 실 러너처럼 서브셸에서 스크래치를 잡고, 호출 셸은 먼저 끝난다. $1 = 소유 표시 식
runner_a() {
  cat > "$TMP/a.sh" <<EOF
source "$FN"
( s="\$(mktemp -d)/code-loop-mut"; echo "$1" > "\$(dirname "\$s")/owner.pid"
  mutation_scratch_prepare "$REPO" "\$s" "$TMP/a.err" > /dev/null; echo "\$s" > "$TMP/a.path"
  # 고정 sleep 이 아니라 B 의 청소가 끝난 신호를 기다린다 — 부하가 크면 B 가 늦어 판정이 앞서 버린다
  for i in \$(seq 600); do [ -e "$TMP/b.done" ] && break; sleep 0.2; done
  [ -f "\$s/a" ] && echo alive > "$TMP/a.res" || echo removed > "$TMP/a.res" ) &
exit 0
EOF
  rm -f "$TMP/a.path" "$TMP/a.res" "$TMP/b.done"
  bash "$TMP/a.sh"
  local i; for i in $(seq 600); do [ -s "$TMP/a.path" ] && break; sleep 0.2; done
}
# 러너 B: 자기 스크래치를 준비하면서 고아 청소를 돈다. 끝나면 b.done
runner_b() {
  ( source "$FN"; s="$(mktemp -d)/code-loop-mut"; echo "$BASHPID" > "$(dirname "$s")/owner.pid"
    mutation_scratch_prepare "$REPO" "$s" "$TMP/b.err" > /dev/null; echo "$?" > "$TMP/b.rc"
    mutation_scratch_remove "$REPO" "$s" )
  : > "$TMP/b.done"
}
wait_res() { local i; for i in $(seq 600); do [ -s "$TMP/a.res" ] && break; sleep 0.2; done; cat "$TMP/a.res" 2>/dev/null; }
# A 스크래치가 git 등록에 남았는가 — 1 남음 / 0 B 의 청소가 지웠다 (파일 생존과 별개로 청소 시도 여부를 본다)
a_registered() { git -C "$REPO" worktree list --porcelain | grep -c "^worktree .*$(basename "$(dirname "$(cat "$TMP/a.path")")")/code-loop-mut$"; }

echo "== B. 호출 셸이 먼저 죽어도 BASHPID 소유 스크래치는 남의 청소를 견딘다 =="
runner_a '$BASHPID'
runner_b
check "B 준비 성공" 0 "$(cat "$TMP/b.rc")"
check "A 등록 유지" 1 "$(a_registered)"
check "A 스크래치 생존" alive "$(wait_res)"

echo "== C. 대조군 — \$\$ 소유면 같은 상황에서 지워진다 (B 가 재현 조건을 실제로 만들었는지) =="
runner_a '$$'
runner_b
check "\$\$ 소유 — B 가 등록을 지움" 0 "$(a_registered)"
check "\$\$ 소유 스크래치는 지워진다" removed "$(wait_res)"

echo "== D. 진짜 고아(소유 프로세스 없음)는 여전히 청소한다 =="
orphan="$(mktemp -d)/code-loop-mut"
( echo "$BASHPID" > "$(dirname "$orphan")/owner.pid" )
( source "$FN"; mutation_scratch_prepare "$REPO" "$orphan" "$TMP/o.err" > /dev/null )
echo 999999 > "$(dirname "$orphan")/owner.pid"
runner_b
check "고아 등록 사라짐" 0 "$(git -C "$REPO" worktree list --porcelain | grep -c "^worktree .*$(basename "$(dirname "$orphan")")/code-loop-mut$")"

echo "===== PASS $pass / FAIL $fail ====="
[ "$fail" -eq 0 ]
