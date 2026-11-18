#!/usr/bin/env bash
# 셸 재검증 phpstan 의 CI4 임시 설정(phpstan_ci4_neon) 단위 테스트 + verify_mechanical 이 -c 를 넘기는지.
# 실제 phpstan·백엔드 레포가 있으면 실측 1건(lang 등 function.notFound 소멸)도 돈다.
# 실행: bash ~/.claude/custom-plugin/taskflow/bin/tests/code-loop-phpstan-ci4.sh
SUT="$(cd "$(dirname "$0")/.." && pwd)/code-loop.sh"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
eval "$(sed -n '/^phpstan_repo_neon()/,/^}/p;/^phpstan_ci4_neon()/,/^}/p;/^phpstan_new_errors()/,/^}/p;/^phpstan_paths()/,/^}/p;/^in_phpstan_paths()/,/^}/p;/^verify_mechanical()/,/^}/p' "$SUT")"
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "   PASS $1"; else fail=$((fail + 1)); echo "   FAIL $1 — 기대 [$2] 실제 [$3]"; fi; }
has() { grep -qF -- "$2" "$1" && echo yes || echo no; }

mk() { # $1 이름 → 레포 경로. 이후 호출자가 파일을 얹는다
  local r="$TMP/$1"; mkdir -p "$r"; git -C "$r" init -q
  git -C "$r" -c user.email=a@b -c user.name=t commit -q --allow-empty -m init; echo "$r"; }
ci4() { mkdir -p "$1/vendor/codeigniter4/framework/system/Helpers"; echo '<?php' > "$1/vendor/codeigniter4/framework/system/Common.php"; }

echo "== phpstan_ci4_neon — 조건 =="
R=$(mk neon); ci4 "$R"; echo 'parameters:' > "$R/phpstan.neon"; mkdir -p "$TMP/o1"
check "레포 phpstan.neon 있음 → 출력 없음" "" "$(phpstan_ci4_neon "$R" "$TMP/o1")"
check "  파일도 안 만듦" "no" "$([ -e "$TMP/o1/phpstan-ci4.neon" ] && echo yes || echo no)"
R=$(mk dist); ci4 "$R"; echo 'parameters:' > "$R/phpstan.neon.dist"
check "레포 phpstan.neon.dist 있음 → 출력 없음" "" "$(phpstan_ci4_neon "$R" "$TMP/o1")"
R=$(mk dist2); ci4 "$R"; echo 'parameters:' > "$R/phpstan.dist.neon"
check "레포 phpstan.dist.neon 있음 → 출력 없음" "" "$(phpstan_ci4_neon "$R" "$TMP/o1")"
R=$(mk noci4)
check "CI4 아님(Common.php 없음) → 출력 없음" "" "$(phpstan_ci4_neon "$R" "$TMP/o1")"

echo "== phpstan_ci4_neon — 생성 내용 =="
R=$(mk bare); ci4 "$R"; mkdir -p "$TMP/o2"
o=$(phpstan_ci4_neon "$R" "$TMP/o2"); f="$TMP/o2/phpstan-ci4.neon"
check "경로 출력" "yes" "$([ -n "$o" ] && [ -f "$f" ] && echo yes || echo no)"
check "level 0" "yes" "$(has "$f" 'level: 0')"
check "system/Common.php bootstrap" "yes" "$(has "$f" 'framework/system/Common.php"')"
check "system/Helpers scan" "yes" "$(has "$f" 'framework/system/Helpers"')"
check "app/Common.php 없으면 scanFiles 없음" "no" "$(has "$f" 'scanFiles')"
R=$(mk full); ci4 "$R"; mkdir -p "$R/app/Helpers"; echo '<?php' > "$R/app/Common.php"; mkdir -p "$TMP/o3"
phpstan_ci4_neon "$R" "$TMP/o3" >/dev/null; f="$TMP/o3/phpstan-ci4.neon"
check "app/Helpers scan" "yes" "$(has "$f" '/app/Helpers"')"
check "app/Common.php 는 scanFiles(실행 안 함)" "yes" "$(awk '/scanFiles:/{s=1;next} s&&/app\/Common.php/{print "yes";exit}' "$f")"
check "app/Common.php 가 bootstrap 에 없음" "no" "$(awk '/bootstrapFiles:/{s=1;next} /^\t[a-z]/{s=0} s&&/app\/Common.php/{print "yes";exit}' "$f" | grep -q yes && echo yes || echo no)"

echo "== verify_mechanical — phpstan 에 -c 전달 =="
worktree_of() { cat "$TMP/wt"; }
files_of() { echo "app/X.php"; }
mkfake() { # $1 레포 — vendor/bin/phpstan 가짜: 인자 기록, 에러 0
  mkdir -p "$1/vendor/bin" "$1/app"; echo '<?php' > "$1/app/X.php"
  printf '#!/usr/bin/env bash\necho "$*" > "%s/args"\nexit 0\n' "$1" > "$1/vendor/bin/phpstan"; chmod +x "$1/vendor/bin/phpstan"; }
R=$(mk vm1); ci4 "$R"; mkfake "$R"; echo "$R" > "$TMP/wt"; D="$TMP/d1"; mkdir -p "$D"
verify_mechanical "$D" 01 >/dev/null 2>&1
check "CI4·설정 없음 → -c phpstan-ci4.neon" "yes" "$(grep -q -- '-c .*phpstan-ci4.neon' "$R/args" && echo yes || echo no)"
R=$(mk vm2); ci4 "$R"; mkfake "$R"; echo 'parameters:' > "$R/phpstan.neon"; echo "$R" > "$TMP/wt"; D="$TMP/d2"; mkdir -p "$D"
verify_mechanical "$D" 01 >/dev/null 2>&1
check "레포 설정 있음 → -c 없음(레포 설정 그대로)" "no" "$(grep -q -- '-c ' "$R/args" && echo yes || echo no)"
check "  phpstan 은 돌았음" "yes" "$([ -s "$R/args" ] && echo yes || echo no)"

B=/c/Works/hongcafe_global_backend; T=app/Modules/Auth/Filters/SsoApiKeyFilter.php
if command -v phpstan >/dev/null 2>&1 && [ -f "$B/$T" ] && [ -f "$B/vendor/codeigniter4/framework/system/Common.php" ] && [ ! -f "$B/phpstan.neon" ]; then
  echo "== 실측 — 백엔드 $T =="
  mkdir -p "$TMP/real"; n=$(phpstan_ci4_neon "$B" "$TMP/real")
  before=$(cd "$B" && phpstan analyse --no-progress --error-format=raw "$T" 2>&1 | grep -c 'function.notFound')
  after=$(cd "$B" && phpstan analyse -c "$n" --no-progress --error-format=raw "$T" 2>&1 | grep -c 'function.notFound')
  check "설정 없이 function.notFound > 0 (대조군)" "yes" "$([ "$before" -gt 0 ] && echo yes || echo no)"
  check "CI4 설정으로 function.notFound 0" "0" "$after"
else
  echo "== 실측 skip (phpstan·백엔드 레포 없음) =="
fi

echo "== 결과: PASS $pass / FAIL $fail"
[ "$fail" = 0 ]
