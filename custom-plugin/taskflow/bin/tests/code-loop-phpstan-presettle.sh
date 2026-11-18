#!/usr/bin/env bash
# 정착 전 phpstan 표시(phpstan_counts · phpstan_presettle_line) 단위 테스트 — 러너 전체를 돌리지 않는다.
# 가짜 php 를 PATH 에 두어 실제 phpstan 없이 명령 구성·잠금·상한·집계를 검증한다.
# 실행: bash ~/.claude/custom-plugin/taskflow/bin/tests/code-loop-phpstan-presettle.sh
SUT="$(cd "$(dirname "$0")/.." && pwd)/code-loop.sh"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
STATE_DIR="$TMP/state"; mkdir -p "$STATE_DIR"
REGRESSION_TIMEOUT_MIN=60
REGRESSION_LOCK="$STATE_DIR/.regression.lock"
eval "$(sed -n '/^PHPSTAN_MEMORY=/p;/^PHPSTAN_TIMEOUT_MIN=/p;/^PHPSTAN_CHANGED_RE=/p;/^regression_lock()/,/^}/p;/^regression_unlock()/p;/^regression_run()/,/^}/p;/^phpstan_counts()/,/^}/p;/^phpstan_repo_neon()/,/^}/p;/^phpstan_presettle_line()/,/^}/p' "$SUT")"
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "   PASS $1"; else fail=$((fail + 1)); echo "   FAIL $1 — 기대 [$2] 실제 [$3]"; fi; }

echo "== phpstan_counts — 세 출력 꼴 =="
cat > "$TMP/raw.txt" <<'RAW'
C:\w\app\A.php:10:Call to undefined method X::y(). [identifier=method.notFound]
C:\w\app\B.php:?:Return type mismatch. [identifier=return.type]
C:\w\app\Traits\T.php (in context of class App\C):7:Access to undefined property. [identifier=property.notFound]
C:\w\app\C.php:3:Another one. [identifier=method.notFound]
Instructions for interpreting errors
Each error has an associated identifier, like `argument.type`
RAW
check "집계(세 꼴 + 노이즈 제외)" "4|method.notFound=2, property.notFound=1, return.type=1" "$(phpstan_counts "$TMP/raw.txt")"
: > "$TMP/empty.txt"
check "빈 출력" "0|" "$(phpstan_counts "$TMP/empty.txt")"
check "없는 파일" "0|" "$(phpstan_counts "$TMP/none.txt")"

echo "== phpstan_presettle_line — 조건·표시 =="
mkdir -p "$TMP/fakebin"
cat > "$TMP/fakebin/php" <<'PHP'
#!/usr/bin/env bash
echo "args: $*" > "$FAKE_ARGS"
cat "$FAKE_OUT"; exit "${FAKE_RC:-1}"
PHP
chmod +x "$TMP/fakebin/php"; export PATH="$TMP/fakebin:$PATH" FAKE_ARGS="$TMP/args.txt" FAKE_OUT="$TMP/raw.txt"
mkrepo() { # $1 이름 / $2 vendor 있음(1) / $3 neon 파일명 / $4 변경 파일
  local r="$TMP/$1"; mkdir -p "$r"; git -C "$r" init -q; git -C "$r" -c user.email=a@b -c user.name=t commit -q --allow-empty -m init
  [ "$2" = 1 ] && { mkdir -p "$r/vendor/bin"; : > "$r/vendor/bin/phpstan"; }
  [ -n "$3" ] && echo "parameters:" > "$r/$3"
  git -C "$r" add -A 2>/dev/null; git -C "$r" -c user.email=a@b -c user.name=t commit -q --allow-empty -m base
  [ -n "$4" ] && { mkdir -p "$(dirname "$r/$4")"; echo x > "$r/$4"; }
  echo "$r"; }
RUN="$TMP/run"; mkdir -p "$RUN"

R=$(mkrepo ok 1 phpstan.neon app/A.php)
out=$(phpstan_presettle_line "$RUN" "$R")
check "줄 형식" "phpstan: rc=1 오류 4줄 (method.notFound=2, property.notFound=1, return.type=1) — 전체 출력: $RUN/phpstan-presettle.txt" "$out"
check "명령에 상한·포맷·래퍼 neon" 1 "$(grep -c -- '--error-format=raw.*--memory-limit=4G' "$FAKE_ARGS")"
check "래퍼 neon 이 레포 neon include + tmpDir" 1 "$(grep -c 'phpstan.neon\|tmpDir' "$RUN/phpstan-presettle.neon" | grep -qx 2 && echo 1)"
check "레포 neon 무변경" "parameters:" "$(cat "$R/phpstan.neon")"
check "잠금 해제됨" 0 "$([ -d "$REGRESSION_LOCK" ] && echo 1 || echo 0)"

R=$(mkrepo dist 1 phpstan.neon.dist composer.lock)
check "neon.dist + composer.lock 이면 실행" 1 "$(phpstan_presettle_line "$RUN" "$R" | grep -c "^phpstan: rc=1")"
R=$(mkrepo nophp 1 phpstan.neon docs/a.md)
check "변경 파일에 해당 없음 — 줄 없음" "" "$(phpstan_presettle_line "$RUN" "$R")"
R=$(mkrepo nochange 1 phpstan.neon "")
check "변경 없음 — 줄 없음" "" "$(phpstan_presettle_line "$RUN" "$R")"
R=$(mkrepo novendor 0 phpstan.neon app/A.php)
check "vendor/bin/phpstan 없음 — 줄 없음" "" "$(phpstan_presettle_line "$RUN" "$R")"
R=$(mkrepo noneon 1 "" app/A.php)
check "neon 없음 — 줄 없음" "" "$(phpstan_presettle_line "$RUN" "$R")"

echo "== 실패는 표시만 =="
R=$(mkrepo ok2 1 phpstan.neon app/A.php)
check "rc=255 비정상 표시" 1 "$(FAKE_RC=255 phpstan_presettle_line "$RUN" "$R" | grep -c "^phpstan: 비정상 종료 rc=255")"
check "rc=0" 1 "$(FAKE_RC=0 phpstan_presettle_line "$RUN" "$R" | grep -c "^phpstan: rc=0 오류 4줄")"
# 실제 상한 초과는 분 단위라 기다릴 수 없다 — regression_run 이 124 를 돌려주는 경우만 대신 만든다
regression_run_real=$(declare -f regression_run); regression_run() { sleep 0; return 124; }
out=$(phpstan_presettle_line "$RUN" "$R")
check "시간 초과 표시" 1 "$(printf '%s' "$out" | grep -c '^phpstan: 시간 초과(60분)')"
check "시간 초과 뒤 잠금 해제" 0 "$([ -d "$REGRESSION_LOCK" ] && echo 1 || echo 0)"
eval "$regression_run_real"
cat > "$TMP/fakebin/php" <<'PHP'
#!/usr/bin/env bash
echo "args: $*" > "$FAKE_ARGS"; exit 1
PHP
PHPSTAN_MEMORY='4G; rm -rf x' phpstan_presettle_line "$RUN" "$R" >/dev/null
check "메모리 값 형식 불량 — 기본 4G" 1 "$(grep -c -- '--memory-limit=4G' "$FAKE_ARGS")"
PHPSTAN_MEMORY=6G phpstan_presettle_line "$RUN" "$R" >/dev/null
check "메모리 환경변수 덮기" 1 "$(grep -c -- '--memory-limit=6G' "$FAKE_ARGS")"

echo "결과: PASS $pass / FAIL $fail"; [ "$fail" -eq 0 ]
