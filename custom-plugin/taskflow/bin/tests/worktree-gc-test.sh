#!/bin/bash
# worktree-gc.sh 판정 회귀 — 격리 레포·격리 state 로 후보/제외 사유를 실제 git worktree 에서 가른다 (mock 없음).
# 실행: bash worktree-gc-test.sh
GC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/worktree-gc.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
check() { # 이름 기대 실제
  if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (기대 $2, 실제 $3)"; fail=1; fi
}

R="$T/repo"; WT="$T/wts"; ST="$T/state"; WK="$T/works"
mkdir -p "$WT" "$ST/run1" "$WK/proj/docs/wbs/issue/request"
git init -q -b develop "$R" && git -C "$R" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
for n in free runowned reqowned dirty ahead young; do
  git -C "$R" worktree add -q "$WT/$n" -b "wip/$n" develop
done
echo x > "$WT/dirty/f.txt"
echo y > "$WT/ahead/g.txt"; git -C "$WT/ahead" add g.txt; git -C "$WT/ahead" -c user.name=t -c user.email=t@t commit -q -m c
# run 소유 — Windows 백슬래시·대문자 드라이브로 적어도 같은 경로로 읽혀야 한다
printf 'WORKTREE: %s\n' "$(cygpath -w "$WT/runowned" 2>/dev/null || echo "$WT/runowned")" > "$ST/run1/00-spec.md"
# 요청서 소유 — 경로 뒤 설명 토큰은 무시
printf 'x\nWORKTREE: %s  (브랜치 wip/reqowned)\n' "$WT/reqowned" > "$WK/proj/docs/wbs/issue/request/claude_t.txt"
# 나이: young 만 방금, 나머지는 3일 전
for n in free runowned reqowned dirty ahead; do
  d="$(git -C "$WT/$n" rev-parse --absolute-git-dir)"
  touch -d '3 days ago' "$WT/$n" "$d/HEAD" "$d/index"
done

out=$(WORKTREES_DIR="$WT" CODE_LOOP_STATE="$ST" WORKS_DIR="$WK" bash "$GC")
state_of() { printf '%s\n' "$out" | awk -F'\t' -v n="$1" '$3 ~ "/"n"$" {print $1":"$2}'; }
check "빈 정착 worktree = 후보"       "CANDIDATE:-"  "$(state_of free)"
check "code-loop run 소유 = 제외"    "KEEP:run"     "$(state_of runowned)"
check "발행 요청서 소유 = 제외"       "KEEP:request" "$(state_of reqowned)"
check "미커밋 변경 = 제외"            "KEEP:dirty"   "$(state_of dirty)"
check "ahead>0 = 제외"                "KEEP:unmerged" "$(state_of ahead)"
check "갓 만든 worktree = 제외"       "KEEP:young"   "$(state_of young)"

# dry-run 은 아무것도 지우지 않는다
check "dry-run 무삭제" "yes" "$([ -d "$WT/free" ] && git -C "$R" rev-parse -q --verify wip/free >/dev/null && echo yes || echo no)"
# --apply 는 후보만 지운다 (wip/* 브랜치 포함)
WORKTREES_DIR="$WT" CODE_LOOP_STATE="$ST" WORKS_DIR="$WK" bash "$GC" --apply >/dev/null
check "apply 후보 제거" "no" "$([ -d "$WT/free" ] && echo yes || echo no)"
check "apply 브랜치 제거" "no" "$(git -C "$R" rev-parse -q --verify wip/free >/dev/null && echo yes || echo no)"
check "apply 제외분 보존" "yes" "$([ -d "$WT/runowned" ] && [ -d "$WT/reqowned" ] && [ -d "$WT/dirty" ] && [ -d "$WT/ahead" ] && [ -d "$WT/young" ] && echo yes || echo no)"
exit $fail
