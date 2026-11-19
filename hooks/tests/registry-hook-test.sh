#!/bin/bash
# registry-hook-test.sh — Active Task Registry 등록 hook 회귀
#
# 실행:  bash ~/.claude/hooks/tests/registry-hook-test.sh
#
# 무엇을 지키는가:
#   A. registry_sanitize_into 가 기존 tr 구현(LC_ALL=C tr -cd '[:alnum:]/_:.\200-\377-')과 바이트 동치인가 (로캘 C · C.UTF-8).
#      의미가 바뀌면 slug·경로가 기존 REGISTRY 행과 어긋나 add 가 중복 행을 만들고 release 가 행을 못 찾는다.
#   B. working-register.sh 가 등록·갱신(started 보존)·충돌 경고·제외 규칙을 지키는가 (격리 HOME · REGISTRY · SESSIONS_DIR).
#   C. working/ 문서 1회 등록이 hooks.json timeout(5초) 안에 끝나는가 (3회 중 최소). 넘으면 Claude Code 가 hook 을 취소해 등록이
#      에러 없이 빠진다 — 서브셸·외부 명령을 루프나 필드마다 다시 넣으면 여기서 드러난다.
#   D. REGISTRY lock 회수·해제 — 죽은 소유자 즉시 회수 · 살아 있는 소유자 대기 · 소유자 기록 없음 30초(첫 관측부터) · TTL 안전망 ·
#      남의 lock 미해제 · 동시 회수 경쟁(회수 1명·임계 구역 겹침 0) · 잠금 경로 외부 명령 수(늘면 hook timeout 안 재시도가 준다) ·
#      소유자 파일이 둘 보이면 양보.

set -u
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB_DIR="$(cd "$TESTS_DIR/../lib" && pwd)"
REGISTER="$(cd "$TESTS_DIR/../../custom-plugin/taskflow/hooks" && pwd)/working-register.sh"
TIMEOUT_SEC=5   # custom-plugin/taskflow/hooks/hooks.json 의 working-register timeout
TMP="${TMPDIR:-/tmp}/claude_regtest_$$"
mkdir -p "$TMP"
# 임시 트리 회수 — `rm -r` 계열은 dangerous-ops-guard 차단 대상이라 run-guard-tests.sh 와 같이 find -delete + rmdir 로 지운다
cleanup() {
  case "$TMP" in */claude_regtest_*) ;; *) return 0 ;; esac   # 경로 오인 삭제 방지
  find "$TMP" -type f -delete 2>/dev/null
  find "$TMP" -depth -type d -exec rmdir {} + 2>/dev/null
}
trap 'cleanup' EXIT

PASS=0; FAIL=0
fail_lines=()
check() {  # check <라벨> <기대> <실제>
  if [ "$2" == "$3" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fail_lines+=("$1 — 기대 [$2] 실제 [$3]"); fi
}

# ═══ A. sanitize 동치 ═══════════════════════════════════════════════
corpus=('' '-' '--' 'plain_slug-1.2:3/4' 'a b' 'C:\Works\infra' 'C:\\Users\\PV' 'x|y' '한글-작업명' 'em—dash·dot'
  $'tab\there' $'\x7f del' $'bad\xff\xc3byte' $'trail\xc3' '😀emoji' "q'\"\$\`!#%&*()+,;<=>?@[]^{}~"
  'ＡＢ全角' $'\xe3\x80\x80ideo-space' '\' '*' '[' '?' '[[:alpha:]]')
LIVE_REGISTRY="$HOME/.claude/docs/working/REGISTRY.md"
if [ -f "$LIVE_REGISTRY" ]; then   # 실제 행 값도 대조한다 (읽기 전용)
  while IFS= read -r line; do
    [[ "$line" == '|'* ]] || continue
    IFS='|' read -r -a cells <<<"$line"
    corpus+=("${cells[@]}")
  done <"$LIVE_REGISTRY"
fi
# 오라클 = 기존 tr 구현. 값마다 fork 하면 수백 초라 개행 구분 1회 호출로 묶는다 (개행 포함 값은 아래 단건)
mapfile -t oracle < <(printf '%s\n' "${corpus[@]}" | LC_ALL=C tr -cd '[:alnum:]/_:.\200-\377\n-')
for loc in C C.UTF-8; do
  mapfile -t actual < <(LC_ALL=$loc bash -c '
    source "$1/registry-utils.sh"; shift
    for v in "$@"; do registry_sanitize_into r "$v"; printf "%s\n" "$r"; done' _ "$LIB_DIR" "${corpus[@]}")
  mismatch=0
  for i in "${!corpus[@]}"; do
    [ "${oracle[$i]-}" == "${actual[$i]-}" ] || { mismatch=$((mismatch + 1)); fail_lines+=("A[$loc] $(printf '%q' "${corpus[$i]}") — tr [${oracle[$i]-}] 신규 [${actual[$i]-}]"); }
  done
  check "A[$loc] 동치 ${#corpus[@]}건 불일치 수" 0 "$mismatch"
  [ "$mismatch" -eq 0 ] || FAIL=$((FAIL + mismatch - 1))
  nl_in=$'nl\nx\n'
  nl_old=$(printf '%s' "$nl_in" | LC_ALL=C tr -cd '[:alnum:]/_:.\200-\377-')
  nl_new=$(LC_ALL=$loc bash -c 'source "$1/registry-utils.sh"; registry_sanitize_into r "$2"; printf "%s" "$r"' _ "$LIB_DIR" "$nl_in")
  check "A[$loc] 개행 포함 값" "$nl_old" "$nl_new"
done

# ═══ B. register 기능 ═══════════════════════════════════════════════
FH="$TMP/home"
mkdir -p "$FH/.claude/docs/working/20261118" "$FH/.claude/docs/references" "$FH/.claude/logs"
for p in claude claude-harness infra; do mkdir -p "$FH/.claude/docs/$p"; done
REG="$TMP/REGISTRY.md"
W="$FH/.claude/docs/working/20261118"
command -v cygpath >/dev/null 2>&1 && W=$(cygpath -m "$W")   # Claude Code 가 넘기는 C:/... 형태
A_SID=aaaaaaaa-1111-2222-3333-444444444444; B_SID=bbbbbbbb-1111-2222-3333-444444444444
ERR="$TMP/err.txt"
run_hook() {  # run_hook <json> — Claude Code 처럼 stdin 으로 넘긴다
  printf '%s' "$1" | HOME="$FH" REGISTRY_PATH="$REG" REGISTRY_LOCK="$TMP/lock.d" SESSIONS_DIR="$TMP/sessions" \
    bash "$REGISTER" >/dev/null 2>"$ERR"
}
payload() {  # payload <sid> <event> <tool> <file_path> [cwd] [추가 tool_input]
  printf '{"session_id":"%s","cwd":"%s","hook_event_name":"%s","tool_name":"%s","tool_input":{"file_path":"%s"%s}}' \
    "$1" "${5:-C:/Works/infra}" "$2" "$3" "$4" "${6:-,\"content\":\"x\"}"
}
row() { grep -F "| $1 |" "$REG" 2>/dev/null | grep -F "| $2 |"; }   # row <slug> <sid8>
data_rows() { grep -c -E '^\| [^-]' "$REG" 2>/dev/null | awk '{print $1 - 1}'; }   # 헤더 1줄 제외

run_hook "$(payload "$A_SID" PreToolUse Write "$W/2026-11-18-claude-harness-alpha.md")"
r=$(row alpha aaaaaaaa)
IFS='|' read -r _ c_slug c_product c_sid _ _ c_status c_cwd c_wfile <<<"$r"
check "B1 slug" " alpha " "$c_slug"
check "B1 product(최장 일치 — claude 가 아니라 claude-harness)" " claude-harness " "$c_product"
check "B1 status" " active " "$c_status"
check "B1 cwd" " C:/Works/infra " "$c_cwd"
check "B1 working_file" " $W/2026-11-18-claude-harness-alpha.md " "$c_wfile"
check "B1 lock 파일" yes "$([ -f "$TMP/sessions/alpha/aaaaaaaa.lock" ] && echo yes || echo no)"

# 같은 세션 재편집 = 행 1개 유지 + started 보존 (started 를 과거로 바꿔 두고 확인)
sed -i -E "s/^(\| alpha \| claude-harness \| aaaaaaaa \| )[^|]*\|/\12000-01-01 00:00 |/" "$REG"
run_hook "$(payload "$A_SID" PreToolUse Edit "$W/2026-11-18-claude-harness-alpha.md" "" ',"old_string":"a","new_string":"b"')"
check "B2 같은 slug+sid 행 수" 1 "$(row alpha aaaaaaaa | wc -l | tr -d ' ')"
IFS='|' read -r _ _ _ _ c_started c_last _ <<<"$(row alpha aaaaaaaa)"
check "B2 started 보존" " 2000-01-01 00:00 " "$c_started"
check "B2 last_update 갱신" yes "$([ "$c_last" != " 2000-01-01 00:00 " ] && echo yes || echo no)"

# 다른 세션이 같은 slug = 경고 + 두 행
run_hook "$(payload "$B_SID" PreToolUse MultiEdit "$W/2026-11-18-claude-harness-alpha.md" "C:/Works/x" ',"edits":[]')"
check "B3 충돌 경고" yes "$(grep -q '다른 세션 점유: aaaaaaaa' "$ERR" && echo yes || echo no)"
check "B3 두 세션 행" 1 "$(row alpha bbbbbbbb | wc -l | tr -d ' ')"
run_hook "$(payload "$A_SID" PreToolUse Edit "$W/2026-11-18-claude-harness-alpha.md" "" ',"old_string":"a","new_string":"b"')"
check "B3 반대 방향 경고" yes "$(grep -q '다른 세션 점유: bbbbbbbb' "$ERR" && echo yes || echo no)"
sed -i -E 's/^(\| alpha \| claude-harness \| bbbbbbbb \|[^|]*\|[^|]*\| )active \|/\1paused |/' "$REG"
run_hook "$(payload "$A_SID" PreToolUse Edit "$W/2026-11-18-claude-harness-alpha.md" "" ',"old_string":"a","new_string":"b"')"
check "B3 타 세션이 active 가 아니면 경고 없음" no "$(grep -q '다른 세션 점유' "$ERR" && echo yes || echo no)"
check "B3 paused 행은 그대로" 1 "$(row alpha bbbbbbbb | grep -c '| paused |')"

# JSON 이스케이프 백슬래시 경로 → 정규화된 경로로 등록
WB="${W//\//\\\\}"
run_hook "$(payload "$A_SID" PreToolUse Write "$WB\\\\2026-11-18-infra-bs.md")"
IFS='|' read -r _ c_slug c_product _ _ _ _ _ c_wfile <<<"$(row bs aaaaaaaa)"
check "B4 백슬래시 경로 slug·product" " bs | infra " "$c_slug|$c_product"
check "B4 백슬래시 경로 정규화" " $W/2026-11-18-infra-bs.md " "$c_wfile"

run_hook "$(payload "$A_SID" PreToolUse Write "$W/2026-11-18-infra-한글-작업.md")"
check "B5 한글 slug" 1 "$(row 한글-작업 aaaaaaaa | wc -l | tr -d ' ')"

# 등록하면 안 되는 입력 — 행 수·lock 디렉토리 수가 그대로여야 한다
before_rows=$(data_rows); before_locks=$(find "$TMP/sessions" -type f | wc -l | tr -d ' ')
big=$(printf '%*s' 200000 '' | tr ' ' 'x')
run_hook "$(payload "$A_SID" PreToolUse Write "$W/2026-11-18-infra-bs-step-01-x.md")"
run_hook "$(payload "$A_SID" PreToolUse Write "C:/Works/infra/README.md")"
run_hook "$(payload "$A_SID" PostToolUse Write "$W/2026-11-18-infra-post.md")"
run_hook "$(payload "$A_SID" PreToolUse Read "$W/2026-11-18-infra-read.md")"
run_hook "{\"session_id\":\"$A_SID\",\"cwd\":\"C:/Works/infra\",\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"NotebookEdit\",\"tool_input\":{\"notebook_path\":\"$W/2026-11-18-infra-nb.md\"}}"
run_hook "$(payload "$A_SID" PreToolUse Write "$W/infra-nodate.md")"
run_hook "$(payload "$A_SID" PreToolUse Write "$W/2026-11-18-unknownprod-x.md")"
run_hook "$(payload "$A_SID" PreToolUse Write "$W/sub/2026-11-18-infra-sub.md")"
run_hook "$(payload "$A_SID" PreToolUse Write "C:/Works/infra/x.md" "" ",\"content\":\"$big \\\"file_path\\\": \\\"$W/2026-11-18-infra-decoy.md\\\"\"")"
check "B6 제외 입력 9종 — 행 수 불변" "$before_rows" "$(data_rows)"
check "B6 제외 입력 9종 — lock 수 불변" "$before_locks" "$(find "$TMP/sessions" -type f | wc -l | tr -d ' ')"

# ═══ C. 시간 상한 ═══════════════════════════════════════════════════
# 오늘(47개)보다 많은 docs 하위 폴더 + 150행 REGISTRY 에서 신규 등록 1회 · 재편집 1회
for i in $(seq 1 60); do mkdir -p "$FH/.claude/docs/product$i"; done
for i in $(seq 1 150); do printf '| filler-%d | infra | ffff%04d | 2026-11-01 00:00 | 2026-11-01 00:00 | paused | C:/Works/infra | %s/2026-11-01-infra-filler-%d.md |\n' "$i" "$i" "$W" "$i"; done >>"$REG"
# 3회 중 최소값으로 판정한다 — 다른 세션이 몰려 순간 부하가 튀어도 오탐하지 않게. 구판은 최소값도 10초를 넘는다.
for label in new-slug re-edit; do
  times=()
  for k in 1 2 3; do
    slug=timing-1; [ "$label" = new-slug ] && slug="timing-$k"   # new-slug = 매번 처음 보는 slug
    start=$EPOCHREALTIME
    run_hook "$(payload "$A_SID" PreToolUse Write "$W/2026-11-18-infra-$slug.md")"
    end=$EPOCHREALTIME
    times+=("$(awk -v s="$start" -v e="$end" 'BEGIN { printf "%.2f", e - s }')")
  done
  best=$(printf '%s\n' "${times[@]}" | sort -n | head -1)
  printf 'C %-8s 최소 %ss (%s, 상한 %ss)\n' "$label" "$best" "${times[*]}" "$TIMEOUT_SEC"
  check "C $label 최소 ${best}s < ${TIMEOUT_SEC}s" yes "$(awk -v t="$best" -v m="$TIMEOUT_SEC" 'BEGIN { print (t < m) ? "yes" : "no" }')"
done
check "C 등록 결과 (timing-1~3)" 3 "$(grep -cE '^\| timing-[123] \| infra \| aaaaaaaa \|' "$REG")"

# ═══ D. lock 회수·해제 ══════════════════════════════════════════════
# 잠금 함수를 이 셸에서 직접 부른다(격리 lock·REGISTRY 경로). 재시도 횟수를 줄여 "기다리지 않고 회수했는가"를 본다.
REGISTRY_PATH="$TMP/d-REGISTRY.md"; REGISTRY_LOCK="$TMP/d-lock.d"
source "$LIB_DIR/registry-utils.sh"
LK="$REGISTRY_LOCK"; REGISTRY_LOCK_SLEEP=0.05
entries() { local -a e=("$LK"/*); [ -e "${e[0]-}" ] || e=(); printf '%s ' "${e[@]##*/}"; }
lk_clear() { local -a e=("$LK"/*); [ -e "${e[0]-}" ] || e=(); rm -d -- "${e[@]}" "$LK" 2>/dev/null; }
owner_ok() { [ "$(entries)" = "o.$_REGISTRY_LOCK_TOKEN " ] && echo yes || echo no; }   # lock 안 소유자 = 나 하나
gone() { [ -e "$LK" ] && echo no || echo yes; }
logged() { grep -qF "$1" "$ERR" && echo yes || echo no; }
new_dead() { dead_pid=$(printf '%s' "$BASHPID"); }   # 명령 치환 서브셸 PID — 돌아온 시점에 이미 종료돼 kill -0 이 실패한다(실측)
sleep 120 >/dev/null 2>&1 & live_pid=$!               # 살아 있는 소유자 역할 (출력 연결을 끊어 실행기가 기다리지 않게)
# 운영 hook 은 log-helper.sh 의 log_event(fork 0)를 먼저 source 한다 — 같은 자리에 기록만 하는 대역을 둔다
log_event() { printf '%s|%s|%s\n' "$1" "$2" "$3" >>"$TMP/d-events.log"; }

# D1 (a) 죽은 소유자 → 재시도 없이 회수
new_dead; lk_clear; mkdir "$LK"; printf 'ghost-hook.sh\n' >"$LK/o.$dead_pid.$EPOCHSECONDS.1"
REGISTRY_LOCK_RETRIES=1 registry_lock_acquire 2>"$ERR"; check "D1 죽은 소유자 → 재시도 없이 회수" 0 "$?"
check "D1 회수 후 소유자 = 나 하나" yes "$(owner_ok)"
check "D1 회수 기록 (사유·원 소유자 pid·스크립트)" yes "$(logged "lock 회수 (dead: pid=$dead_pid script=ghost-hook.sh")"
check "D1 log_event 기록" yes "$(grep -qF "registry-lock|reclaim|why=dead owner_pid=$dead_pid owner_script=ghost-hook.sh " "$TMP/d-events.log" && echo yes || echo no)"
registry_lock_release; check "D1 해제 후 lock 없음" yes "$(gone)"

# D2 (b) 살아 있는 소유자 → 회수하지 않고 기다리다 timeout
lk_clear; mkdir "$LK"; o_live="o.$live_pid.$EPOCHSECONDS.1"; : >"$LK/$o_live"
REGISTRY_LOCK_RETRIES=3 registry_lock_acquire 2>"$ERR"; check "D2 살아 있는 소유자 → 회수 안 함" 1 "$?"
check "D2 소유자 파일 그대로" "$o_live " "$(entries)"
# D3 TTL 안전망 — 살아 있어도 획득 시각이 2분을 넘으면 회수 (PID 재사용 대비)
lk_clear; mkdir "$LK"; : >"$LK/o.$live_pid.$((EPOCHSECONDS - 121)).1"
REGISTRY_LOCK_RETRIES=1 registry_lock_acquire 2>"$ERR"; check "D3 TTL 초과 → 생존 소유자라도 회수" 0 "$?"
check "D3 회수 사유 ttl" yes "$(logged 'lock 회수 (ttl:')"
registry_lock_release
# D2b 소유자가 실제로 죽은 뒤 → 회수
lk_clear; mkdir "$LK"; : >"$LK/o.$live_pid.$EPOCHSECONDS.1"
kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null
REGISTRY_LOCK_RETRIES=1 registry_lock_acquire 2>"$ERR"; check "D2b 소유자 종료 후 → 회수" 0 "$?"
registry_lock_release

# D4 (c) 소유자 기록 없음 — 처음 본 대기자가 관측 표식을 남기고, 가장 오래된 표식이 30초를 넘으면 회수.
#   디렉토리 mtime 은 읽지 않는다(stat/find fork) — mtime 을 5분 전으로 돌려도 첫 관측 직후에는 회수하지 않는 것이 의도된 동작이다.
lk_clear; mkdir "$LK"; touch -d '5 minutes ago' "$LK"
REGISTRY_LOCK_RETRIES=2 registry_lock_acquire 2>"$ERR"; check "D4 소유자 기록 없음 (mtime 5분 전, 첫 관측) → 회수 안 함" 1 "$?"
mk=("$LK"/s.*); [ -e "${mk[0]-}" ] || mk=()
check "D4 관측 표식 1개" 1 "${#mk[@]}"
# 30초 경과 재현 — 표식 시각을 31초 전으로 옮긴다(디렉토리 mtime 대신 표식 시각으로 잰다). 나중 표식 1개를 더 둬 해제 청소도 본다.
[ "${#mk[@]}" -eq 1 ] && mv -- "${mk[0]}" "$LK/s.$((EPOCHSECONDS - 31)).x"
s_new="s.$((EPOCHSECONDS - 2)).y"; : >"$LK/$s_new"
REGISTRY_LOCK_RETRIES=1 registry_lock_acquire 2>"$ERR"; check "D4 표식 31초 경과 → 회수" 0 "$?"
check "D4 회수 사유 ownerless" yes "$(logged 'lock 회수 (ownerless:')"
check "D4 회수 후 = 내 소유자 + 나중 표식" "o.$_REGISTRY_LOCK_TOKEN $s_new " "$(entries)"
registry_lock_release; check "D4 해제가 표식까지 치우고 lock 제거" yes "$(gone)"
lk_clear; mkdir "$LK"; : >"$LK/s.$((EPOCHSECONDS - 5)).x"
REGISTRY_LOCK_RETRIES=2 registry_lock_acquire 2>"$ERR"; check "D4 표식 5초 → 회수 안 함" 1 "$?"

# D5 (d) 남의 lock 은 해제하지 않는다 — 내가 회수당한 뒤 다른 프로세스가 같은 디렉토리를 이어받은 상황
lk_clear
registry_lock_acquire 2>"$ERR"; mine=$_REGISTRY_LOCK_TOKEN
rm -- "$LK/o.$mine"; o_other="o.$BASHPID.$EPOCHSECONDS.99"; : >"$LK/$o_other"
registry_lock_release; check "D5 남이 이어받은 lock 미해제" "$o_other " "$(entries)"
_REGISTRY_LOCK_TOKEN=""; registry_lock_release; check "D5 토큰 없이 해제 호출 → 그대로" "$o_other " "$(entries)"

# D6 (f) 동시 회수 경쟁 — 같은 orphan 을 4개 프로세스가 한꺼번에 회수하려 해도 회수 성공은 1명, 임계 구역 겹침 0
race() {  # race <라벨> <orphan 준비 명령>
  local label=$1 n=4 k go="$TMP/race-$1" log="$TMP/race-$1.log" waited=0
  local -a pids=() rd
  lk_clear; : >"$log"; eval "$2"
  for k in $(seq 1 "$n"); do
    REGISTRY_PATH="$REGISTRY_PATH" REGISTRY_LOCK="$LK" REGISTRY_LOCK_RETRIES=400 REGISTRY_LOCK_SLEEP=0.05 bash -c '
      source "$1/registry-utils.sh"; : >"$2.ready.$4"
      while [ ! -e "$2.go" ]; do sleep 0.05; done
      registry_lock_acquire 2>"$2.err.$4" || { echo "TIMEOUT $4" >>"$3"; exit 1; }
      echo "enter $4" >>"$3"; sleep 0.3; echo "exit $4" >>"$3"
      registry_lock_release' _ "$LIB_DIR" "$go" "$log" "$k" &
    pids+=("$!")
  done
  while :; do   # 전원 출발선 도착 후 동시에 출발 (상한 180초)
    rd=("$go".ready.*); [ -e "${rd[0]-}" ] || rd=()
    [ "${#rd[@]}" -ge "$n" ] && break
    waited=$((waited + 1)); [ "$waited" -ge 1800 ] && break
    sleep 0.1
  done
  : >"$go.go"; wait "${pids[@]}"
  check "D6[$label] 전원 lock 획득 ($n)" "$n" "$(grep -c '^enter' "$log")"
  check "D6[$label] 임계 구역 겹침" 0 "$(awk '/^enter/ { if (in_cs) bad++; in_cs = $2 } /^exit/ { if (in_cs != $2) bad++; in_cs = "" } END { print bad + 0 }' "$log")"
  check "D6[$label] 회수 성공 1명" 1 "$(cat "$go".err.* 2>/dev/null | grep -c 'lock 회수')"
  check "D6[$label] 끝난 뒤 lock 없음" yes "$(gone)"
}
race dead 'new_dead; mkdir "$LK"; : >"$LK/o.$dead_pid.$EPOCHSECONDS.1"'
race ownerless 'mkdir "$LK"; : >"$LK/s.$((EPOCHSECONDS - 31)).x"'

# D7 잠금 경로 외부 명령 수 — bash 해시 적중 수로 센다(셸 내장은 세지 않음). 늘면 hook timeout(5초) 안 재시도가 줄어든다.
forks() { local h; h=$(hash 2>/dev/null); awk 'NR > 1 { s += $1 } END { print s + 0 }' <<<"$h"; }
lk_clear; hash -r; registry_lock_acquire 2>/dev/null; registry_lock_release
check "D7 경합 없음 (획득 + 해제)" 2 "$(forks)"
sleep 120 >/dev/null 2>&1 & live2=$!
lk_clear; mkdir "$LK"; : >"$LK/o.$live2.$EPOCHSECONDS.1"
hash -r; REGISTRY_LOCK_RETRIES=3 registry_lock_acquire 2>/dev/null
check "D7 생존 소유자 대기 3회 (mkdir 3 + sleep 2)" 5 "$(forks)"
kill "$live2" 2>/dev/null; wait "$live2" 2>/dev/null
new_dead; lk_clear; mkdir "$LK"; : >"$LK/o.$dead_pid.$EPOCHSECONDS.1"
hash -r; REGISTRY_LOCK_RETRIES=1 registry_lock_acquire 2>/dev/null; registry_lock_release
check "D7 죽은 소유자 회수 + 해제 (mkdir + rm + rm -d)" 3 "$(forks)"

# D8 양보 — 소유자 파일을 쓴 뒤 남의 o.* 가 같이 보이면(늦게 도착한 회수자·동시 claim) 내 파일만 지우고 물러난다
lk_clear; mkdir "$LK"; o_x="o.$BASHPID.$EPOCHSECONDS.77"; : >"$LK/$o_x"; : >"$LK/s.$EPOCHSECONDS.z"
_registry_lock_claim "$LK" "$BASHPID.$EPOCHSECONDS.5"; check "D8 남의 소유자 있음 → 양보" 1 "$?"
check "D8 양보 후 = 남의 소유자만 (내 파일·표식 정리, 디렉토리 유지)" "$o_x " "$(entries)"
check "D8 양보는 토큰을 남기지 않는다" "" "$_REGISTRY_LOCK_TOKEN"
lk_clear

# ═══════════════════════════════════════════════════════════════════
printf '\n────────────────────────────────────────\n'
if [ ${#fail_lines[@]} -gt 0 ]; then
  printf 'FAIL 상세:\n'
  for l in "${fail_lines[@]}"; do printf '  - %s\n' "$l"; done
fi
printf 'PASS=%d  FAIL=%d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
