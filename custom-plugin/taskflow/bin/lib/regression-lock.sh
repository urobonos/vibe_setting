#!/usr/bin/env bash
# 회귀 공용 잠금 — 샌드박스 DB(athena_dev 등)를 쓰는 회귀·측정을 전부 하나로 직렬화한다 (SSOT).
# code-loop.sh 의 셸 회귀·phpstan 과 THINK 계열 측정 스크립트가 같은 잠금을 source 해서 쓴다.
#
# 사용 (스크립트 — 잠금·실행·해제를 한 프로세스 안에서):
#   . ~/.claude/custom-plugin/taskflow/bin/lib/regression-lock.sh
#   regression_lock "claude_iss1348-regression (THINK-SUB 측정)"   # 기본 = 저우선. code-loop 회귀 게이트만 regression_lock_high
#   trap regression_unlock EXIT
#   php vendor/bin/phpunit ...
#   regression_unlock
# 도구 호출을 나눠 잠그고 다음 호출에서 실행하면 안 된다 — 잠근 셸이 끝나는 순간 다음 대기자가 넘겨받는다.
#
# 소유자는 잠금을 잡은 셸의 $BASHPID 다 — 서브셸에서 돌아도 그 서브셸이 살아 있는 동안만 잠금이 유효하고,
# 죽으면 다음 대기자가 넘겨받는다($$ 는 호출 셸이라 먼저 죽으면 살아 있는 잠금을 뺏긴다).
# 해제는 같은 셸에서 한다. 소유 pid 가 내 것이 아니면 아무것도 하지 않는다(남의 잠금을 지우지 않는다).
# Git Bash 엔 flock 이 없어 mkdir 로 잡는다. set -e 셸에서도 쓰므로 실패가 정상인 명령은 전부 `|| true`.

REGRESSION_LOCK="${REGRESSION_LOCK:-$HOME/.claude/state/code-loop/.regression.lock}"
REGRESSION_LOCK_STALE_SEC="${REGRESSION_LOCK_STALE_SEC:-60}"   # pid 없는 잠금·회수 표식을 죽은 것으로 보는 나이

regression_lock_age() {
  local m
  m=$(stat -c %Y "$1" 2>/dev/null || true)
  [ -n "$m" ] || { echo 0; return 0; }
  echo $(( $(date +%s) - m ))
}

# 소유자가 죽었으면(또는 pid 없이 STALE 초 넘게 방치됐으면) 잠금을 치운다.
# 회수는 별도 표식(.reclaim) 하나로 한 번에 한 명만 한다 — 표식 안에서 pid 를 다시 읽어 처음 본 죽은 pid 와
# 같을 때만 지운다. 그 사이 다른 대기자가 이미 회수하고 새로 잡았으면 pid 가 달라 건드리지 않는다.
regression_lock_reclaim() {
  local p="$1" mark="$REGRESSION_LOCK.reclaim" now
  # 표식을 못 잡으면 1 — 호출자는 곧바로 재시도하지 않고 폴링 간격만큼 쉰다(남이 회수 중이면 헛돌지 않게)
  if ! mkdir "$mark" 2>/dev/null; then
    [ "$(regression_lock_age "$mark")" -gt "$REGRESSION_LOCK_STALE_SEC" ] && { rmdir "$mark" 2>/dev/null || true; }
    return 1
  fi
  now=$(cat "$REGRESSION_LOCK/pid" 2>/dev/null || true)
  # pid 없는 잠금은 표식 안에서 나이도 다시 본다 — 그 사이 남이 회수하고 새로 mkdir 한(아직 pid 를 못 쓴) 잠금일 수 있다
  if [ "$now" = "$p" ] && { [ -n "$p" ] || [ "$(regression_lock_age "$REGRESSION_LOCK")" -gt "$REGRESSION_LOCK_STALE_SEC" ]; }; then
    rm -f "$REGRESSION_LOCK/pid" "$REGRESSION_LOCK/owner"; rmdir "$REGRESSION_LOCK" 2>/dev/null || true
  fi
  rmdir "$mark" 2>/dev/null || true
}

# 살아 있는 우선 대기자 수. 주인이 죽은 대기 표지는 치운다
regression_lock_waiters() {
  local f n=0
  for f in "$REGRESSION_LOCK.wait-"*; do
    [ -e "$f" ] || continue
    if kill -0 "${f##*.wait-}" 2>/dev/null; then n=$((n + 1)); else rm -f "$f"; fi
  done
  echo "$n"
}

# $1 = 소유 설명(선택, 진단용 — `owner` 파일). 잡을 때까지 기다린다.
# 기본은 저우선 — 우선 대기자가 있으면 시도하지 않고 양보한다. 기아 방지로 LOW_MAX_WAIT 초가 지나면 똑같이 경합한다.
# 규칙을 모르는 새 호출자(측정 스크립트)가 자동으로 저우선이 되도록 기본을 이쪽에 둔다
regression_lock() { regression_lock_acquire low "${1:-}"; }
# 우선(code-loop 회귀 게이트 전용) — 기다리는 동안 대기 표지($REGRESSION_LOCK.wait-$BASHPID)를 세워 저우선을 비키게 한다.
# 표지는 디렉토리가 아니라 파일이다 — 잠금 옆 run 디렉토리를 훑는 도구가 run 으로 오인하지 않게
regression_lock_high() { regression_lock_acquire high "${1:-}"; }

regression_lock_acquire() {
  local mode="$1" p since
  mkdir -p "$(dirname "$REGRESSION_LOCK")"
  [ "$mode" = high ] && : > "$REGRESSION_LOCK.wait-$BASHPID"
  since=$(date +%s)
  until { [ "$mode" = high ] \
          || [ $(( $(date +%s) - since )) -ge "${REGRESSION_LOCK_LOW_MAX_WAIT:-1800}" ] \
          || [ "$(regression_lock_waiters)" -eq 0 ]; } \
        && mkdir "$REGRESSION_LOCK" 2>/dev/null; do
    p=$(cat "$REGRESSION_LOCK/pid" 2>/dev/null || true)
    if { [ -n "$p" ] && ! kill -0 "$p" 2>/dev/null; } \
       || { [ -z "$p" ] && [ "$(regression_lock_age "$REGRESSION_LOCK")" -gt "$REGRESSION_LOCK_STALE_SEC" ]; }; then
      regression_lock_reclaim "$p" && continue
    fi
    sleep "${REGRESSION_LOCK_POLL_SEC:-10}"
  done
  echo "$BASHPID" > "$REGRESSION_LOCK/pid"
  rm -f "$REGRESSION_LOCK.wait-$BASHPID"
  if [ -n "${2:-}" ]; then printf '%s\t%s\n' "$2" "$(date '+%Y-%m-%d %H:%M:%S')" > "$REGRESSION_LOCK/owner"; fi
}

regression_unlock() {
  [ "$(cat "$REGRESSION_LOCK/pid" 2>/dev/null || true)" = "$BASHPID" ] || return 0
  rm -f "$REGRESSION_LOCK/pid" "$REGRESSION_LOCK/owner"; rmdir "$REGRESSION_LOCK" 2>/dev/null || true
}

# ── 단위 전용 회귀 — DB 잠금 밖 · 단위 슬롯(동시 REGRESSION_UNIT_SLOTS, 기본 2) ──
# 단위 스위트(tests/unit)는 DB 를 쓰지 않는다 — 정적 가드(TestSuiteDdlGuardTest) · 실행 가드(UnitSqlExecutionGuard,
# SQL 1건이면 실패)가 막고, 11-25 실측(DB 주소를 db.invalid 로 강제한 채 unit 전량)으로 접속 0 을 확인했다.
# 그래서 명령이 **단위 스위트만** 돈다고 증명될 때만 DB 잠금 대신 단위 슬롯을 잡는다. 슬롯 상한은 메모리 때문이다.
# 판정은 fail-closed — 해석이 애매하면 전부 DB 잠금(1)으로 보낸다:
#   단일 명령(따옴표 밖 메타문자 · 백슬래시 · 개행 0, 큰따옴표 안 `$` · 백틱 0) · 접두 `php vendor/bin/phpunit` 또는
#   `vendor/bin/phpunit` · 옵션은 아래 화이트리스트만(-c · --configuration · --bootstrap · -d · 환경 변수 접두는 거부)
#   · (`--testsuite unit` 만) 또는 (경로 인자가 전부 tests/unit/ 아래, `..` 없음). `--filter` 만 있고 스위트 · 경로가 없으면 거부
#   · $2(선택) = 실행 루트. 거기 phpunit.xml · phpunit.dist.xml 이 있으면(PHPUnit 10 탐색 순서상 .xml.dist 보다 먼저
#     읽혀 스위트 정의가 바뀔 수 있다) 거부
REGRESSION_UNIT_SLOTS="${REGRESSION_UNIT_SLOTS:-2}"
case "$REGRESSION_UNIT_SLOTS" in ''|*[!0-9]*|0) REGRESSION_UNIT_SLOTS=2 ;; esac   # 0 · 숫자 아님이면 슬롯이 없어 영원히 기다린다
REGRESSION_UNIT_FLAGS=' --no-coverage --stop-on-failure --stop-on-error --stop-on-defect --stop-on-warning --stop-on-risky --testdox --colors --do-not-cache-result --no-progress --no-results --no-output --fail-on-warning --fail-on-risky --fail-on-empty-test-suite --display-warnings --display-notices --display-deprecations --display-errors --display-incomplete --display-skipped --display-phpunit-deprecations --random-order --reverse-order '
REGRESSION_UNIT_VALUED=' --filter --testsuite --log-junit --order-by --group --exclude-group --random-order-seed --colors '

regression_unit_only() { # $1 명령 / $2 실행 루트(선택). 0 = 단위 전용 증명
  local cmd="$1" root="${2:-}" toks t v i=0 n suites=0 paths=0 ok_suite=1
  local -a a=()
  [ -n "$cmd" ] || return 1
  case "$cmd" in *$'\n'*|*$'\r'*|*'…'*) return 1 ;; esac
  if [ -n "$root" ] && { [ -e "$root/phpunit.xml" ] || [ -e "$root/phpunit.dist.xml" ]; }; then return 1; fi
  # 셸과 같은 따옴표 상태기계로 토큰을 가른다(한 줄에 토큰 하나 — 개행은 위에서 거부했다)
  toks=$(printf '%s' "$cmd" | awk '
    { s = $0 }
    END {
      n = length(s); tok = ""; has = 0; sq = 0; dq = 0
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (sq) { if (c == "\047") sq = 0; else tok = tok c; continue }
        if (dq) { if (c == "\"") dq = 0; else if (c ~ /[$`\\]/) exit 1; else tok = tok c; continue }
        if (c == "\047") { sq = 1; has = 1; continue }
        if (c == "\"") { dq = 1; has = 1; continue }
        if (c == " " || c == "\t") { if (has) print tok; tok = ""; has = 0; continue }
        if (c ~ /[;&|<>`$()\\*?{}~#!=]/ || c == "[" || c == "]") {
          if (!(c == "=" && tok ~ /^--[a-z-]+$/)) exit 1
        }
        tok = tok c; has = 1
      }
      if (sq || dq) exit 1
      if (has) print tok
    }') || return 1
  mapfile -t a <<< "$toks"
  n=${#a[@]}
  case "${a[0]:-}" in
    php|php.exe) [ "${a[1]:-}" = vendor/bin/phpunit ] || return 1; i=2 ;;
    vendor/bin/phpunit|./vendor/bin/phpunit) i=1 ;;
    *) return 1 ;;
  esac
  while [ "$i" -lt "$n" ]; do
    t="${a[$i]}"; i=$((i + 1))
    case "$t" in
      --*=*) v="${t#*=}"; t="${t%%=*}"
             case "$REGRESSION_UNIT_VALUED" in *" $t "*) ;; *) return 1 ;; esac ;;
      --*)   case "$REGRESSION_UNIT_FLAGS" in *" $t "*) continue ;; esac
             case "$REGRESSION_UNIT_VALUED" in *" $t "*) ;; *) return 1 ;; esac
             [ "$i" -lt "$n" ] || return 1
             v="${a[$i]}"; i=$((i + 1)) ;;
      -*)    return 1 ;;
      *)     case "$t" in tests/unit|tests/unit/|./tests/unit|./tests/unit/|tests/unit/?*|./tests/unit/?*) ;; *) return 1 ;; esac
             case "/$t/" in */../*) return 1 ;; esac
             paths=$((paths + 1)); continue ;;
    esac
    if [ "$t" = --testsuite ]; then suites=$((suites + 1)); [ "$v" = unit ] || ok_suite=0; fi
  done
  [ "$ok_suite" -eq 1 ] && [ $((suites + paths)) -gt 0 ]
}

# 단위 슬롯 — $REGRESSION_LOCK.unit-1 … unit-N 중 빈 것 하나를 mkdir 로 잡는다(소유 = $BASHPID). 다 차면 기다린다.
# 죽은 소유자의 슬롯은 DB 잠금과 같은 회수(.reclaim 표식으로 한 명만)를 슬롯 자리로 돌린다
regression_unit_slot_acquire() { # $1 = 소유 설명(선택)
  local i s p
  mkdir -p "$(dirname "$REGRESSION_LOCK")"
  while :; do
    for i in $(seq 1 "$REGRESSION_UNIT_SLOTS"); do
      s="$REGRESSION_LOCK.unit-$i"
      if mkdir "$s" 2>/dev/null; then
        echo "$BASHPID" > "$s/pid"
        if [ -n "${1:-}" ]; then printf '%s\t%s\n' "$1" "$(date '+%Y-%m-%d %H:%M:%S')" > "$s/owner"; fi
        REGRESSION_UNIT_SLOT="$s"
        return 0
      fi
      p=$(cat "$s/pid" 2>/dev/null || true)
      if { [ -n "$p" ] && ! kill -0 "$p" 2>/dev/null; } \
         || { [ -z "$p" ] && [ "$(regression_lock_age "$s")" -gt "$REGRESSION_LOCK_STALE_SEC" ]; }; then
        REGRESSION_LOCK="$s" regression_lock_reclaim "$p" || true
      fi
    done
    sleep "${REGRESSION_LOCK_POLL_SEC:-10}"
  done
}

regression_unit_slot_release() {
  local s="${REGRESSION_UNIT_SLOT:-}"
  [ -n "$s" ] && [ "$(cat "$s/pid" 2>/dev/null || true)" = "$BASHPID" ] || return 0
  rm -f "$s/pid" "$s/owner"; rmdir "$s" 2>/dev/null || true
  REGRESSION_UNIT_SLOT=""
}

# 측정 · 정착 회귀 한 줄 실행 — 단위 전용이면 단위 슬롯, 아니면 공용 잠금(저우선)을 잡고 돌린 뒤 놓는다.
# 잠금 · 실행 · 해제가 한 서브셸 안이라 도중에 죽어도 다음 대기자가 넘겨받는다. 명령의 exit 를 그대로 돌려준다
#   . lib/regression-lock.sh && regression_exec "think-oneshot 레인 2" 'php vendor/bin/phpunit --testsuite unit --filter X'
regression_exec() { # $1 소유 설명 / $2 명령(문자열 1개)
  [ $# -eq 2 ] && [ -n "$2" ] || { echo "regression_exec: 사용법 — regression_exec <설명> '<명령>'" >&2; return 2; }
  (
    if regression_unit_only "$2" "$PWD"; then
      echo "--- regression_exec: 단위 전용 — 단위 슬롯(동시 $REGRESSION_UNIT_SLOTS)" >&2
      regression_unit_slot_acquire "$1 (단위)"; trap regression_unit_slot_release EXIT
    else
      echo "--- regression_exec: DB 잠금" >&2
      regression_lock "$1"; trap regression_unlock EXIT
    fi
    bash -c "$2" < /dev/null
  )
}

# ── php 부하 게이트 (measure 측정 — 회귀 잠금 · 단위 슬롯 밖의 무거운 명령 앞) ─────────────────
# 프로세스 수로 걸지 않는다(상주 php 가 10개 넘게 늘 있다). 간격 사이 CPU 시간이 늘어난 php 가 PHP_LOAD_BUSY 이상이면 기다린다.
# 회귀 잠금 · 단위 슬롯 소유자 아래의 php 는 이미 직렬화된 회귀라 세지 않는다 — 세면 code-loop 회귀만으로 busy 가
# 늘 2 이상이라 측정이 끝없이 기다린다(1412 실측 busy 3 · 52분). `--list-tests` 수 대조도 가벼워 세지 않는다.
# 상한(PHP_LOAD_MAX_MIN)을 넘기면 경고를 남기고 진행한다 — 부하 양보용 게이트가 run 상한을 먹지 않게.
#   . lib/regression-lock.sh && php_gate_exec 'php vendor/bin/phpstan analyse ...'
PHP_LOAD_BUSY="${PHP_LOAD_BUSY:-2}"
PHP_LOAD_GAP_SEC="${PHP_LOAD_GAP_SEC:-20}"
PHP_LOAD_MAX_MIN="${PHP_LOAD_MAX_MIN:-30}"
declare -F msys_tree >/dev/null || . "$(dirname "${BASH_SOURCE[0]}")/claude-run.sh"

# php.exe 표본 — 줄마다 "<winpid> <CPU 100ns> <명령줄>". php 가 없으면 빈 출력 · 0, 조회 실패면 1. 시험은 이 함수를 바꿔 끼운다
php_load_sample() {
  local o
  o=$(powershell.exe -NoProfile -NonInteractive -Command "Get-CimInstance Win32_Process -Filter \"Name='php.exe'\" | ForEach-Object { '{0} {1} {2}' -f \$_.ProcessId, (\$_.KernelModeTime + \$_.UserModeTime), \$_.CommandLine }" 2>/dev/null) || return 1
  printf '%s\n' "$o" | tr -d '\r' | grep . || true
}

# 회귀 잠금 · 단위 슬롯 소유자와 그 자손의 winpid
php_load_serialized() {
  local d p k
  for d in "$REGRESSION_LOCK" "$REGRESSION_LOCK".unit-*; do
    p=$(cat "$d/pid" 2>/dev/null || true); [ -n "$p" ] || continue
    for k in $p $(msys_tree "$p"); do cat "/proc/$k/winpid" 2>/dev/null || true; done
  done
}

# 간격 사이 CPU 가 는 php 수 — 직렬화된 회귀 · --list-tests 제외. 조회 실패면 경고 · 0, php 가 없으면 조용히 0
php_busy() {
  local a b ser
  { a=$(php_load_sample) && sleep "$PHP_LOAD_GAP_SEC" && b=$(php_load_sample); } || { echo "!!! php 부하 표본 실패 — busy 0 으로 본다" >&2; echo 0; return 0; }
  [ -n "$a" ] && [ -n "$b" ] || { echo 0; return 0; }
  ser=" $(php_load_serialized | tr '\n' ' ') "
  awk -v ser="$ser" 'NR == FNR { c[$1] = $2; next }
    ($1 in c) && $2 + 0 > c[$1] + 0 && index(ser, " " $1 " ") == 0 && $0 !~ /--list-tests/ { n++ }
    END { print n + 0 }' <(printf '%s\n' "$a") <(printf '%s\n' "$b")
}

php_load_wait() { # $1 = 설명(선택). busy < PHP_LOAD_BUSY 까지 기다린다. 늘 0
  local t0 n; t0=$(date +%s)
  while n=$(php_busy); [ "$n" -ge "$PHP_LOAD_BUSY" ]; do
    if [ $(( $(date +%s) - t0 )) -ge $(( PHP_LOAD_MAX_MIN * 60 )) ]; then
      echo "!!! php 부하 게이트 ${PHP_LOAD_MAX_MIN}분 상한 — busy $n 인 채 진행${1:+ ($1)}" >&2; return 0
    fi
    echo "--- php 부하 대기 busy=$n${1:+ ($1)}" >&2
  done
}

# 부하 게이트를 지나 한 줄 실행 — `--list-tests` 단독(메타문자 없음)은 게이트 없이. exit 를 그대로 돌려준다.
# 회귀는 regression_exec 로 돌린다(잠금 · 슬롯이 직렬화하므로 이 게이트를 다시 거치지 않는다)
php_gate_exec() { # $1 = 명령(문자열 1개)
  [ $# -eq 1 ] && [ -n "$1" ] || { echo "php_gate_exec: 사용법 — php_gate_exec '<명령>'" >&2; return 2; }
  case "$1" in
    *[\;\&\|\<\>\`\$\(\)]*|*$'\n'*) php_load_wait "$1" ;;
    *--list-tests*) ;;
    *) php_load_wait "$1" ;;
  esac
  bash -c "$1" < /dev/null
}
