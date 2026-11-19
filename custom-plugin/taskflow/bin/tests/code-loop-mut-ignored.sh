#!/usr/bin/env bash
# code-loop 변이 스크래치 — 명령이 경로로 가리키는 gitignore 파일만 옮기는지 본다 (ISS-1365).
# 실 함수(mutation_split·mutation_scratch_copy_ignored·prepare·remove)를 code-loop.sh 에서 추출하고
# 임시 git 레포에 실 worktree 를 만든다.
#
# 사용: bash custom-plugin/taskflow/bin/tests/code-loop-mut-ignored.sh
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
  awk -v f="$f" '$0 ~ "^"f"\\(\\) \\{" {p=1} p {print} p && /^}/ {p=0}' "$SUT" >> "$FN"
done
git -C "$TMP" init -q repo
mkdir -p "$REPO/tests" "$REPO/big"
printf 'tests/_boot.php\nbig/\n' > "$REPO/.gitignore"
echo '<?php' > "$REPO/a.php"
git -C "$REPO" add .gitignore a.php
git -C "$REPO" -c user.email=t@t -c user.name=t commit -qm init
echo boot > "$REPO/tests/_boot.php"
echo huge > "$REPO/big/x.txt"
echo out > "$TMP/outside.php"

# $1 = MUTATION 줄 목록. 스크래치를 만들고 경로를 돌려준다
prep() {
  local s; s="$(mktemp -d)/code-loop-mut"
  ( source "$FN"; mutation_scratch_prepare "$REPO" "$s" "$TMP/err" "$1" > "$TMP/why"; echo "$?" > "$TMP/rc" )
  echo "$s"
}
has() { [ -f "$1" ] && echo 1 || echo 0; }
done_s() { ( source "$FN"; mutation_scratch_remove "$REPO" "$1" ); }

echo "== A. 명령이 가리키는 ignore 파일은 옮긴다 =="
s=$(prep 'a.php | <?php ==> <?php // | vendor/bin/phpunit --bootstrap tests/_boot.php tests/T.php')
check "준비 성공" 0 "$(cat "$TMP/rc")"
check "bootstrap 복사" 1 "$(has "$s/tests/_boot.php")"
check "가리키지 않은 ignore(big/) 는 안 옮김" 0 "$(has "$s/big/x.txt")"
check "스크래치에서도 ignore — 변경 집합에 안 섞임" 0 "$(git -C "$s" status --porcelain --untracked-files=all | grep -c _boot)"
done_s "$s"

echo "== B. --opt=경로 · 따옴표 형태 =="
s=$(prep 'a.php | <?php ==> <?php // | vendor/bin/phpunit --bootstrap=tests/_boot.php tests/T.php')
check "--bootstrap=경로" 1 "$(has "$s/tests/_boot.php")"
done_s "$s"
s=$(prep "a.php | <?php ==> <?php // | vendor/bin/phpunit --bootstrap \"tests/_boot.php\" tests/T.php")
check "따옴표 경로" 1 "$(has "$s/tests/_boot.php")"
done_s "$s"

echo "== C. 줄 목록 없음(기존 호출) · 스크래치 밖 경로 =="
s=$(prep '')
check "목록 없으면 기존대로 안 옮김" 0 "$(has "$s/tests/_boot.php")"
done_s "$s"
s=$(prep 'a.php | <?php ==> <?php // | vendor/bin/phpunit ../outside.php *')
check "준비 성공(* 토큰 무해)" 0 "$(cat "$TMP/rc")"
check "../ 경로 무시" 0 "$(has "$(dirname "$s")/outside.php")"
done_s "$s"

echo "== D. 호출자 변수(cmd) 를 덮지 않는다 =="
check "cmd 보존" ORIG "$( source "$FN"; cmd=ORIG; s2="$TMP/plain"; mkdir -p "$s2"
  mutation_scratch_copy_ignored "$REPO" "$s2" "$TMP/err" 'a.php | x ==> y | vendor/bin/phpunit tests/_boot.php'; echo "$cmd" )"

echo "== E. vendor 준비 전에는 아무것도 옮기지 않는다 — 명령의 vendor/bin/phpunit 이 ensure 를 convert 로 빠뜨리지 않게 =="
# 별도 레포: composer.lock 추적 + vendor/ ignore + root 에 vendor/bin/phpunit. ensure stub 은 호출 시점 vendor 유무를 기록
R2="$TMP/repo2"; git -C "$TMP" init -q repo2
printf 'vendor/\ntests/_boot.php\n' > "$R2/.gitignore"; echo '{}' > "$R2/composer.lock"; echo '<?php' > "$R2/a.php"
git -C "$R2" add .gitignore composer.lock a.php; git -C "$R2" -c user.email=t@t -c user.name=t commit -qm init
mkdir -p "$R2/vendor/bin" "$R2/tests"; echo root-phpunit > "$R2/vendor/bin/phpunit"; echo boot > "$R2/tests/_boot.php"
mkdir -p "$TMP/home/.claude/bin"
cat > "$TMP/home/.claude/bin/vendor-pool.sh" <<EOF
[ -e "\$2/vendor" ] && echo pre > "$TMP/vp" || echo clean > "$TMP/vp"
mkdir -p "\$2/vendor/bin"; echo pool-phpunit > "\$2/vendor/bin/phpunit"
EOF
s="$(mktemp -d)/code-loop-mut"
( source "$FN"; HOME="$TMP/home" mutation_scratch_prepare "$R2" "$s" "$TMP/err" \
    'a.php | <?php ==> <?php // | vendor/bin/phpunit --bootstrap tests/_boot.php tests/T.php' > /dev/null; echo "$?" > "$TMP/rc" )
check "준비 성공" 0 "$(cat "$TMP/rc")"
check "ensure 시점 vendor 없음" clean "$(cat "$TMP/vp" 2>/dev/null)"
check "vendor 는 ensure 것 그대로(root 복사본이 덮지 않음)" pool-phpunit "$(cat "$s/vendor/bin/phpunit" 2>/dev/null)"
check "bootstrap 은 복사" 1 "$(has "$s/tests/_boot.php")"
( source "$FN"; mutation_scratch_remove "$R2" "$s" )

echo "== F. 무시 규칙이 스크래치에 없는 파일은 복사본을 남기지 않는다 (자기 자신도 ignore 하는 하위 .gitignore) =="
mkdir -p "$REPO/sub"; echo '*' > "$REPO/sub/.gitignore"; echo aux > "$REPO/sub/aux.php"
s=$(prep 'a.php | <?php ==> <?php // | vendor/bin/phpunit sub/aux.php')
check "준비 성공(변경 집합 일치)" 0 "$(cat "$TMP/rc")"
check "스크래치에서 ignore 아님 → 복사본 없음" 0 "$(has "$s/sub/aux.php")"
done_s "$s"

echo "===== PASS $pass / FAIL $fail ====="
[ "$fail" -eq 0 ]
