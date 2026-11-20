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

echo "== E. 기본 자리 · code-loop 배선 =="
check "기본 자리 = code-loop 잠금" "$HOME/.claude/state/code-loop/.regression.lock" "$( unset REGRESSION_LOCK; . "$LIB"; echo "$REGRESSION_LOCK" )"
check "code-loop 가 lib 를 source" 1 "$(grep -c '^\. .*lib/regression-lock\.sh" \\$' "$SUT")"
check "source 실패면 멈춘다(fail-closed)" 1 "$(grep -A1 '^\. .*lib/regression-lock\.sh" \\$' "$SUT" | grep -c 'exit 1')"
check "code-loop 게이트 2곳은 우선 잠금" 2 "$(grep -c '^  regression_lock_high$' "$SUT")"
check "code-loop 에 자체 정의 없음" 0 "$(grep -c '^regression_lock()\|^regression_unlock()' "$SUT")"

echo "===== PASS $pass / FAIL $fail ====="
[ "$fail" -eq 0 ]
