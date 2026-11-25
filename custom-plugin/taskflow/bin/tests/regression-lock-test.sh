#!/usr/bin/env bash
# 회귀 공용 잠금(lib/regression-lock.sh) — 직렬화 · 죽은 소유자 회수 · 남의 잠금 보존 · 설명 기록 · code-loop 배선
#
# 사용: bash custom-plugin/taskflow/bin/tests/regression-lock-test.sh
set -uo pipefail

LIB="$(cd "$(dirname "$0")/.." && pwd)/lib/regression-lock.sh"
SUT="$(cd "$(dirname "$0")/.." && pwd)/code-loop.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export REGRESSION_LOCK="$TMP/state/.regression.lock" REGRESSION_LOCK_POLL_SEC=0.2

pass=0 fail=0
check() {
  if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "   PASS $1"
  else fail=$((fail + 1)); echo "   FAIL $1 — 기대 [$2] 실제 [$3]"; fi
}

echo "== A. 3 프로세스 동시 — 임계 구역이 겹치지 않는다 =="
worker() {
  ( . "$LIB"; regression_lock "w$1"
    echo "in $1" >> "$TMP/trace"; sleep 0.5; echo "out $1" >> "$TMP/trace"
    regression_unlock )
}
worker 1 & worker 2 & worker 3 & wait
# in 뒤에는 반드시 같은 번호의 out 이 와야 한다
check "겹침 0" 0 "$(awk '{ if ($1=="in") { if (cur!="") bad++; cur=$2 } else { if (cur!=$2) bad++; cur="" } } END { print bad+0 }' "$TMP/trace")"
check "6줄(3회 진입·이탈)" 6 "$(grep -c . "$TMP/trace")"
check "끝나면 잠금 없음" 0 "$([ -d "$REGRESSION_LOCK" ] && echo 1 || echo 0)"

echo "== B. 소유자가 죽으면 다음 대기자가 넘겨받는다 =="
mkdir -p "$REGRESSION_LOCK"; echo 999999 > "$REGRESSION_LOCK/pid"
( . "$LIB"; regression_lock "after-dead"; echo got > "$TMP/b"; regression_unlock ) &
bpid=$!; for i in $(seq 50); do [ -s "$TMP/b" ] && break; sleep 0.2; done; wait "$bpid" 2>/dev/null
check "죽은 잠금 회수" got "$(cat "$TMP/b" 2>/dev/null)"

echo "== C. 남의 잠금은 해제하지 않는다 · 설명은 owner 에 =="
( . "$LIB"; regression_lock "holder-desc"; touch "$TMP/c.held"; for i in $(seq 100); do [ -e "$TMP/c.go" ] && break; sleep 0.1; done; regression_unlock ) &
hpid=$!; for i in $(seq 50); do [ -e "$TMP/c.held" ] && break; sleep 0.1; done
check "owner 설명 기록" holder-desc "$(cut -f1 "$REGRESSION_LOCK/owner" 2>/dev/null)"
( . "$LIB"; regression_unlock )
check "남이 해제 시도 — 잠금 유지" 1 "$([ -d "$REGRESSION_LOCK" ] && echo 1 || echo 0)"
touch "$TMP/c.go"; wait "$hpid"
check "소유자 해제 — 잠금 없음" 0 "$([ -d "$REGRESSION_LOCK" ] && echo 1 || echo 0)"

echo "== D. 설명 없이 호출(code-loop 기존 형태) =="
( . "$LIB"; regression_lock; [ -f "$REGRESSION_LOCK/owner" ] && echo has > "$TMP/d" || echo none > "$TMP/d"; regression_unlock )
check "owner 없음" none "$(cat "$TMP/d")"
check "해제됨" 0 "$([ -d "$REGRESSION_LOCK" ] && echo 1 || echo 0)"

echo "== F. set -e 호출자 — pid 없는 순간을 만나도 죽지 않는다 =="
mkdir -p "$REGRESSION_LOCK"   # pid 없는 잠금(소유자가 mkdir 과 pid 쓰기 사이)
( sleep 1; rmdir "$REGRESSION_LOCK" ) &
check "set -euo pipefail 에서 대기 후 획득" GOT "$(bash -c 'set -euo pipefail; . "$1"; regression_lock think; echo GOT; regression_unlock' _ "$LIB" 2>&1 | tail -1)"
wait

echo "== G. 회수 경합 — 처음 본 죽은 pid 가 아니면 지우지 않는다 =="
# W2 가 죽은 pid 999999 를 보고 회수에 들어가기 전에 W1 이 이미 회수하고 새로 잡은 상황
mkdir -p "$REGRESSION_LOCK"; echo "$BASHPID" > "$REGRESSION_LOCK/pid"
( . "$LIB"; regression_lock_reclaim 999999 )
check "살아 있는 새 소유자의 잠금 유지" "$BASHPID" "$(cat "$REGRESSION_LOCK/pid" 2>/dev/null)"
check "회수 표식 남지 않음" 0 "$([ -d "$REGRESSION_LOCK.reclaim" ] && echo 1 || echo 0)"
rm -f "$REGRESSION_LOCK/pid"; rmdir "$REGRESSION_LOCK"
# pid 없는 신선한 잠금(남이 막 mkdir 하고 pid 쓰기 전) — 빈 p 로 회수에 들어와도 지우지 않는다
mkdir -p "$REGRESSION_LOCK"
( . "$LIB"; regression_lock_reclaim "" )
check "pid 없는 신선한 잠금 유지" 1 "$([ -d "$REGRESSION_LOCK" ] && echo 1 || echo 0)"
rmdir "$REGRESSION_LOCK"
# 대조 — 같은 죽은 pid 면 회수한다
mkdir -p "$REGRESSION_LOCK"; echo 999999 > "$REGRESSION_LOCK/pid"
( . "$LIB"; regression_lock_reclaim 999999 )
check "같은 죽은 pid 는 회수" 0 "$([ -d "$REGRESSION_LOCK" ] && echo 1 || echo 0)"

echo "== H. 오래 방치된 pid 없는 잠금 · 회수 표식은 치운다 =="
mkdir -p "$REGRESSION_LOCK" "$REGRESSION_LOCK.reclaim"
touch -d '10 minutes ago' "$REGRESSION_LOCK" "$REGRESSION_LOCK.reclaim"
check "방치 잠금 회수 후 획득" GOT "$( . "$LIB"; regression_lock; echo GOT; regression_unlock )"
check "방치 표식 정리" 0 "$([ -d "$REGRESSION_LOCK.reclaim" ] && echo 1 || echo 0)"

echo "== I. 다중 대기자가 죽은 잠금을 동시에 회수해도 겹치지 않는다 =="
: > "$TMP/trace2"; mkdir -p "$REGRESSION_LOCK"; echo 999999 > "$REGRESSION_LOCK/pid"
w2() { ( . "$LIB"; regression_lock "r$1"; echo "in $1" >> "$TMP/trace2"; sleep 0.3; echo "out $1" >> "$TMP/trace2"; regression_unlock ); }
w2 1 & w2 2 & w2 3 & w2 4 & wait
check "겹침 0" 0 "$(awk '{ if ($1=="in") { if (cur!="") bad++; cur=$2 } else { if (cur!=$2) bad++; cur="" } } END { print bad+0 }' "$TMP/trace2")"
check "4회 진입" 4 "$(grep -c '^in' "$TMP/trace2")"

echo "== J. 저우선(측정)은 먼저 기다렸어도 우선 대기자(code-loop)에게 양보한다 =="
: > "$TMP/trace3"
( . "$LIB"; regression_lock_high holder; touch "$TMP/j.held"; for i in $(seq 100); do [ -e "$TMP/j.go" ] && break; sleep 0.1; done; regression_unlock ) &
for i in $(seq 50); do [ -e "$TMP/j.held" ] && break; sleep 0.1; done
( . "$LIB"; regression_lock think; echo low >> "$TMP/trace3"; sleep 0.3; regression_unlock ) &
sleep 0.5
( . "$LIB"; regression_lock_high loop; echo high >> "$TMP/trace3"; sleep 0.3; regression_unlock ) &
for i in $(seq 50); do compgen -G "$REGRESSION_LOCK.wait-*" > /dev/null && break; sleep 0.1; done
touch "$TMP/j.go"; wait
check "우선 대기자가 먼저" "high low" "$(tr '\n' ' ' < "$TMP/trace3" | sed 's/ $//')"
check "대기 표지 정리" 0 "$(compgen -G "$REGRESSION_LOCK.wait-*" | grep -c .)"
check "잠금 옆에 디렉토리를 남기지 않는다(run 디렉토리 오인 방지)" 0 "$(find "$(dirname "$REGRESSION_LOCK")" -mindepth 1 -maxdepth 1 -type d | grep -c .)"
# 대조 — 우선 대기자가 없으면 저우선도 바로 잡는다
check "경쟁자 없으면 저우선 즉시 획득" GOT "$( . "$LIB"; regression_lock; echo GOT; regression_unlock )"

echo "== K. 저우선 기아 방지 · 죽은 대기 표지 =="
sleep 60 & live=$!
: > "$REGRESSION_LOCK.wait-$live"
check "살아 있는 우선 대기자가 있으면 저우선은 1초 안에 못 잡는다" TIMEOUT "$(timeout 1 bash -c '. "$1"; regression_lock; echo GOT' _ "$LIB" || echo TIMEOUT)"
check "LOW_MAX_WAIT 가 지나면 경합한다" GOT "$( . "$LIB"; REGRESSION_LOCK_LOW_MAX_WAIT=0 regression_lock; echo GOT; regression_unlock )"
kill "$live" 2>/dev/null; wait "$live" 2>/dev/null
check "주인이 죽은 표지는 무시·정리" GOT "$( . "$LIB"; regression_lock; echo GOT; regression_unlock )"
check "죽은 표지 삭제" 0 "$([ -e "$REGRESSION_LOCK.wait-$live" ] && echo 1 || echo 0)"
rm -rf "$REGRESSION_LOCK" 2>/dev/null

echo "== L. 단위 전용 판정 — 증명될 때만 0, 애매하면 DB 잠금(fail-closed) =="
uo() { ( . "$LIB"; regression_unit_only "$1" "${2:-}" ) && echo Y || echo N; }
while IFS='|' read -r exp c; do check "판정 $exp — $c" "$exp" "$(uo "$c")"; done <<'EOF'
Y|php vendor/bin/phpunit --no-coverage --testsuite unit --filter '(?<![A-Za-z0-9_])(A|B)::'
Y|php vendor/bin/phpunit --testsuite=unit
Y|vendor/bin/phpunit tests/unit/Foo/BarTest.php
Y|php vendor/bin/phpunit --no-coverage tests/unit/A.php tests/unit/B.php --filter X
Y|php vendor/bin/phpunit --testsuite unit --log-junit C:/Users/x/run/junit.xml
Y|php vendor/bin/phpunit --testsuite unit --filter "A|B"
N|php vendor/bin/phpunit --filter '(A|B)::'
N|php vendor/bin/phpunit --testsuite database --filter X
N|php vendor/bin/phpunit --testsuite unit --testsuite feature
N|php vendor/bin/phpunit --testsuite unit,database
N|php vendor/bin/phpunit tests/unit/A.php tests/database/B.php
N|php vendor/bin/phpunit tests/unit/../database/B.php
N|php vendor/bin/phpunit -c phpunit.server.xml --testsuite unit
N|php vendor/bin/phpunit --configuration x.xml --testsuite unit
N|php vendor/bin/phpunit --bootstrap x.php --testsuite unit
N|php -d memory_limit=1G vendor/bin/phpunit --testsuite unit
N|FOO=1 php vendor/bin/phpunit --testsuite unit
N|php vendor/bin/phpunit --testsuite unit; php vendor/bin/phpunit --testsuite database
N|php vendor/bin/phpunit --testsuite unit && echo x
N|php vendor/bin/phpunit --testsuite unit | tail
N|php vendor/bin/phpunit --testsuite unit --filter "$(x)"
N|php vendor/bin/phpunit --testsuite unit --filter 'unclosed
N|php vendor/bin/phpunit --testsuite
N|php vendor/bin/phpunit tests/unit/*.php
Y|vendor/bin/phpunit tests/unit
Y|vendor/bin/phpunit --filter "FooTest|BarTest" tests/unit/
Y|php vendor/bin/phpunit --log-junit C:/x/regression.xml ./tests/unit
N|vendor/bin/phpunit tests/unitx
N|vendor/bin/phpunit tests/unit/..
N|python -m pytest tests/unit
N|php vendor/bin/phpunit --testsuite unit --whatever
N|php vendor/bin/phpunit --testsuite unit 2>&1
N|php vendor/bin/phpunit
EOF
check "판정 N — 개행 든 명령" N "$(uo $'php vendor/bin/phpunit --testsuite unit\nphp vendor/bin/phpunit --testsuite database')"
mkdir -p "$TMP/rootx"; : > "$TMP/rootx/phpunit.xml"
check "판정 N — 실행 루트에 phpunit.xml(스위트 재정의 가능)" N "$(uo 'php vendor/bin/phpunit --testsuite unit' "$TMP/rootx")"
mkdir -p "$TMP/rooty"; : > "$TMP/rooty/phpunit.dist.xml"
check "판정 N — 실행 루트에 phpunit.dist.xml" N "$(uo 'php vendor/bin/phpunit --testsuite unit' "$TMP/rooty")"
check "슬롯 수 0 · 숫자 아님 → 2" "2 2" "$(REGRESSION_UNIT_SLOTS=0 bash -c '. "$1"; echo $REGRESSION_UNIT_SLOTS' _ "$LIB") $(REGRESSION_UNIT_SLOTS=x bash -c '. "$1"; echo $REGRESSION_UNIT_SLOTS' _ "$LIB")"
check "판정 Y — 실행 루트에 phpunit.xml 없음(대조)" Y "$(uo 'php vendor/bin/phpunit --testsuite unit' "$TMP")"

echo "== M. 단위 슬롯 — 동시 2 상한 · DB 잠금과 독립 · 죽은 소유자 회수 =="
: > "$TMP/trace4"
# 시간이 아니라 신호로 맞춘다(부하 걸린 Windows 에서 sleep 겹침은 흔들린다) — 둘이 동시에 쥐고 있는 동안 셋째는 못 잡는다
w4() { ( . "$LIB"; regression_unit_slot_acquire "u$1"; echo "+ $1" >> "$TMP/trace4"; touch "$TMP/m4.$1"
         for i in $(seq 300); do [ -e "$TMP/m4.go" ] && break; sleep 0.1; done; echo "- $1" >> "$TMP/trace4"; regression_unit_slot_release ); }
w4 1 & w4 2 &
for i in $(seq 300); do [ -e "$TMP/m4.1" ] && [ -e "$TMP/m4.2" ] && break; sleep 0.1; done
check "둘이 동시에 쥔다" yes "$([ -e "$TMP/m4.1" ] && [ -e "$TMP/m4.2" ] && echo yes)"
check "다 차면 셋째는 기다린다(상한 2)" TIMEOUT "$(timeout 2 bash -c '. "$1"; regression_unit_slot_acquire x; echo GOT' _ "$LIB" || echo TIMEOUT)"
touch "$TMP/m4.go"; wait
check "2회 진입 · 이탈" "2 2" "$(grep -c '^+' "$TMP/trace4") $(grep -c '^-' "$TMP/trace4")"
check "슬롯 해제 — 남은 슬롯 없음" 0 "$(compgen -G "$REGRESSION_LOCK.unit-*" | grep -c .)"
( . "$LIB"; regression_lock_high holder; touch "$TMP/m.held"; for i in $(seq 100); do [ -e "$TMP/m.go" ] && break; sleep 0.1; done; regression_unlock ) &
for i in $(seq 50); do [ -e "$TMP/m.held" ] && break; sleep 0.1; done
check "DB 잠금이 잡혀 있어도 단위 슬롯은 바로 잡는다" GOT "$(timeout 30 bash -c '. "$1"; regression_unit_slot_acquire x; echo GOT; regression_unit_slot_release' _ "$LIB" || echo TIMEOUT)"
touch "$TMP/m.go"; wait
mkdir -p "$REGRESSION_LOCK.unit-1" "$REGRESSION_LOCK.unit-2"; echo 999999 > "$REGRESSION_LOCK.unit-1/pid"; echo 999998 > "$REGRESSION_LOCK.unit-2/pid"
check "죽은 소유자의 슬롯 회수 후 획득" GOT "$(timeout 60 bash -c '. "$1"; regression_unit_slot_acquire x; echo GOT; regression_unit_slot_release' _ "$LIB" || echo TIMEOUT)"
check "회수 표식 남지 않음" 0 "$(compgen -G "$REGRESSION_LOCK.unit-*.reclaim" | grep -c .)"
rm -f "$REGRESSION_LOCK.unit-"*/pid; rmdir "$REGRESSION_LOCK.unit-"* 2>/dev/null
( . "$LIB"; regression_unit_slot_acquire holder; touch "$TMP/m2.held"; for i in $(seq 100); do [ -e "$TMP/m2.go" ] && break; sleep 0.1; done; regression_unit_slot_release ) &
for i in $(seq 50); do [ -e "$TMP/m2.held" ] && break; sleep 0.1; done
( . "$LIB"; REGRESSION_UNIT_SLOT="$REGRESSION_LOCK.unit-1"; regression_unit_slot_release )
check "남의 슬롯은 해제하지 않는다" 1 "$([ -d "$REGRESSION_LOCK.unit-1" ] && echo 1 || echo 0)"
touch "$TMP/m2.go"; wait

echo "== N. regression_exec — 단위면 슬롯 · 아니면 DB 잠금 · exit 그대로 =="
mkdir -p "$TMP/ex/vendor/bin"; printf '#!/usr/bin/env bash\nls -d "$REGRESSION_LOCK"* 2>/dev/null | sed "s|.*/||" > "$X_OUT"; exit "${X_RC:-0}"\n' > "$TMP/ex/vendor/bin/phpunit"
chmod +x "$TMP/ex/vendor/bin/phpunit"
export X_OUT="$TMP/ex/out"
( cd "$TMP/ex" && . "$LIB" && regression_exec t 'vendor/bin/phpunit --testsuite unit' 2>/dev/null )
check "단위 — 슬롯만 잡혀 있었다" ".regression.lock.unit-1" "$(tr '\n' ' ' < "$X_OUT" | sed 's/ $//')"
( cd "$TMP/ex" && . "$LIB" && regression_exec t 'vendor/bin/phpunit --testsuite database' 2>/dev/null )
check "DB — 공용 잠금만 잡혀 있었다" ".regression.lock" "$(tr '\n' ' ' < "$X_OUT" | sed 's/ $//')"
check "exit 그대로" 3 "$( cd "$TMP/ex" && . "$LIB" && X_RC=3 regression_exec t 'vendor/bin/phpunit --testsuite unit' 2>/dev/null; echo $?)"
check "끝나면 잠금 · 슬롯 없음" 0 "$(compgen -G "$REGRESSION_LOCK*" | grep -c .)"
check "인자 1개면 사용법 2" 2 "$( . "$LIB"; regression_exec 'vendor/bin/phpunit --testsuite unit' 2>/dev/null; echo $?)"

echo "== O. php 부하 게이트 — 직렬화된 회귀 · --list-tests 는 세지 않는다 · 상한 뒤 진행 =="
export PHP_LOAD_GAP_SEC=0
( sleep 60 & wait ) & HOLD=$!   # 회귀 잠금 소유자(서브셸) 흉내 — 그 자손(실제로는 bash -c → php)이 직렬화된 회귀
HC=""; for i in $(seq 50); do for f in /proc/[0-9]*/ppid; do [ "$(cat "$f" 2>/dev/null)" = "$HOLD" ] && { HC=${f%/ppid}; HC=${HC#/proc/}; }; done; [ -n "$HC" ] && break; sleep 0.1; done
HOLD_W=$(cat /proc/$HC/winpid)   # 소유자 자신이 아니라 자손의 winpid — msys_tree 경로를 탄다
# 표본: 1차 · 2차를 파일로 번갈아 낸다(줄 = winpid CPU 명령줄)
pl() { printf '%s\n' "$@" > "$TMP/pl.$((++PL_N))"; }
fake_sample() { local i; i=$(( $(cat "$TMP/pl.i" 2>/dev/null || echo 0) + 1 )); echo "$i" > "$TMP/pl.i"; cat "$TMP/pl.$i"; }   # 표본은 $(…) 안에서 불려 횟수를 파일에 센다
pl_n() { cat "$TMP/pl.i"; }
busy() { echo 0 > "$TMP/pl.i"; ( . "$LIB"; php_load_sample() { fake_sample; }; php_busy ) 2>/dev/null; }
PL_N=0; pl '11 100 php a' '12 100 php b' '13 100 php c'; pl '11 200 php a' '12 200 php b' '13 100 php c'
check "CPU 늘어난 php 2개 → busy 2" 2 "$(busy)"
PL_N=0; pl '11 100 php vendor/bin/phpunit --list-tests' '12 100 php b'; pl '11 200 php vendor/bin/phpunit --list-tests' '12 200 php b'
check "--list-tests 는 세지 않는다" 1 "$(busy)"
mkdir -p "$REGRESSION_LOCK"; echo "$HOLD" > "$REGRESSION_LOCK/pid"
PL_N=0; pl "$HOLD_W 100 php phpunit" '12 100 php b'; pl "$HOLD_W 900 php phpunit" '12 200 php b'
check "회귀 잠금 소유자 아래 php 는 세지 않는다" 1 "$(busy)"
rm -f "$REGRESSION_LOCK/pid"; rmdir "$REGRESSION_LOCK"; mkdir -p "$REGRESSION_LOCK.unit-2"; echo "$HOLD" > "$REGRESSION_LOCK.unit-2/pid"
check "단위 슬롯 소유자 아래 php 도 세지 않는다" 1 "$(PL_N=0; busy)"
rm -f "$REGRESSION_LOCK.unit-2/pid"; rmdir "$REGRESSION_LOCK.unit-2"
check "잠금이 풀리면 다시 센다" 2 "$(busy)"
kill "$HC" "$HOLD" 2>/dev/null; wait "$HOLD" 2>/dev/null
# php_load_wait — busy 가 내려가면 통과 · 상한을 넘기면 경고 후 진행(0)
PL_N=0; pl '11 1 a' '12 1 b'; pl '11 2 a' '12 2 b'; pl '11 2 a' '12 2 b'; pl '11 2 a' '12 2 b'
echo 0 > "$TMP/pl.i"; check "busy 가 내려가면 통과(표본 4번)" "0 4" "$( . "$LIB"; php_load_sample() { fake_sample; }; php_load_wait t 2>/dev/null; echo "$? $(pl_n)")"
PL_N=0; pl '11 1 a' '12 1 b'; pl '11 2 a' '12 2 b'
echo 0 > "$TMP/pl.i"; check "상한 0분 — 경고 남기고 진행" "0 1" "$( . "$LIB"; php_load_sample() { fake_sample; }; PHP_LOAD_MAX_MIN=0 php_load_wait t 2>"$TMP/plw.err"; echo "$? $(grep -c '상한' "$TMP/plw.err")")"
check "조회 실패 — busy 0 · 경고" "0 1" "$( . "$LIB"; php_load_sample() { return 1; }; echo "$(php_busy 2>"$TMP/plf.err") $(grep -c '표본 실패' "$TMP/plf.err")")"
check "php 없음(빈 표본) — busy 0 · 경고 없음" "0 0" "$( . "$LIB"; php_load_sample() { return 0; }; echo "$(php_busy 2>"$TMP/plf.err") $(grep -c '표본 실패' "$TMP/plf.err")")"
# php_gate_exec — --list-tests 단독은 게이트 없이, 그 밖은 게이트 뒤 실행 · exit 그대로
gate_probe() { ( . "$LIB"; php_load_wait() { echo gated >> "$TMP/gate.log"; }; php_gate_exec "$@" ) 2>/dev/null; }
: > "$TMP/gate.log"; gate_probe 'true --list-tests'; check "--list-tests 단독은 게이트 없음" 0 "$(grep -c gated "$TMP/gate.log")"
: > "$TMP/gate.log"; gate_probe 'true --list-tests; true'; check "--list-tests 에 ; 를 붙이면 게이트" 1 "$(grep -c gated "$TMP/gate.log")"
: > "$TMP/gate.log"; check "그 밖 명령은 게이트 뒤 실행 · exit 그대로" "4 1" "$(gate_probe 'exit 4'; echo "$? $(grep -c gated "$TMP/gate.log")")"
check "regression_exec 는 부하 게이트를 부르지 않는다" 0 "$(sed -n '/^regression_exec() {/,/^}/p' "$LIB" | grep -cE 'php_(load_wait|busy|gate_exec)')"
check "인자 없으면 사용법 2" 2 "$( . "$LIB"; php_gate_exec 2>/dev/null; echo $?)"
unset PHP_LOAD_GAP_SEC

echo "== E. 기본 자리 · code-loop 배선 =="
check "기본 자리 = code-loop 잠금" "$HOME/.claude/state/code-loop/.regression.lock" "$( unset REGRESSION_LOCK; . "$LIB"; echo "$REGRESSION_LOCK" )"
check "code-loop 가 lib 를 source" 1 "$(grep -c '^\. .*lib/regression-lock\.sh" \\$' "$SUT")"
check "source 실패면 멈춘다(fail-closed)" 1 "$(grep -A1 '^\. .*lib/regression-lock\.sh" \\$' "$SUT" | grep -c 'exit 1')"
check "code-loop 게이트 2곳은 우선 잠금" 2 "$(grep -cE '^ +regression_lock_high$' "$SUT")"
check "회귀 게이트는 단위 판정 후 슬롯" "1 1 1" "$(grep -c 'regression_unit_only "$cmd" "$root"' "$SUT") $(grep -c '^      regression_unit_slot_acquire ' "$SUT") $(grep -c 'regression_unit_slot_release; else regression_unlock' "$SUT")"
check "reg-NN.md 에 잠금 종류 · 대기 · 실행 초" 1 "$(grep -c '잠금: $held · 대기' "$SUT")"
check "code-loop 에 자체 정의 없음" 0 "$(grep -c '^regression_lock()\|^regression_unlock()' "$SUT")"

echo "===== PASS $pass / FAIL $fail ====="
[ "$fail" -eq 0 ]
