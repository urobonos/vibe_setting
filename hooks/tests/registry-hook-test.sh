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
#      남의 lock 미해제 · 동시 회수 경쟁(전원 획득·임계 구역 겹침 0) · 잠금 경로 외부 명령 수(늘면 hook timeout 안 재시도가 준다) ·
#      회수는 rename 하지 않음 · 소유자 파일이 둘 보이면 양보 · 회수자가 비생존 파일을 지우자마자 죽어도 소유자 공백 없이 즉시 재회수 ·
#      비생존 소유자 여럿을 한 번에 회수 · 죽은 소유자의 임시 파일 정리(ttl·malformed 는 보존) · 남의 임시 파일(구판 고정 이름 포함)과 무관한 게시 ·
#      회수 중 산 소유자가 끼어들어 양보한 회수자는 회수 기록(stderr · log_event)을 남기지 않음 · 획득(mkdir) 경로도 쓰고-확인
#      (막 만든 디렉토리에 늦은 회수자의 소유자 파일이 끼면 양보).
#   E. working-lifecycle 완료 이동의 REGISTRY 행 정리 — lib(lock + 소유자별 임시 파일) 경유 · 결과는 구판 awk 와 같음(정제해도 그대로인 작업명) ·
#      살아 있는 lock 소유자가 있으면 쓰지 않고 짧은 대기 예산 안에서 포기(행 1개 잔존 — env 재시도 상한보다 호출부 예산이 우선) ·
#      lib 를 못 읽으면 lock 없이 쓰지 않고 건너뜀 · 그 대기가 hook timeout 에 잘려도 history·summary 는 이미 끝났음(행 정리 = 이동의 마지막 단계) ·
#      정제로 바뀌는 작업명(`#`·공백·괄호)도 행·session lock 을 등록과 같은 정제 키로 정리 · 정제 키가 세션 폴더 바로 아래 한 칸이 아니면
#      (빈 키·`.`·`..`·`/`) 세션 폴더 자체나 그 밖은 건드리지 않음.
#   F. registry_release_session(/taskflow:done 끝 — 본 세션 active 행 일괄 paused) — 본 세션 active 행만 바꿈 · 남이 lock 을 쥐면 첫 행
#      대기 초과 뒤 남은 행은 시도하지 않음(대기 = 호출 1회 예산, 행 수에 비례하지 않음) · 바뀐 행만 집계하고 실패 건수 보고(rc 1) ·
#      못 바꾼 행(lock 대기 초과 · 쓰기 실패)의 session lock 은 남김 · lifecycle 은 env 재시도 상한과 무관하게 호출부 예산으로 hook 안에서 끝남.
#   G. working-lifecycle 외부 명령 수 — 경로마다 외부 명령 목록·서브셸 수가 실측 기준값 그대로인가: 일반 파일 Edit·일반 프롬프트(stdin 을
#      읽는 cat 하나 · 서브셸 1) · 완료 이동(.bak 충돌·step·작업분석 전파 포함 — 문자열 가공 명령(basename·dirname·tr·date·sed·head) 0 ·
#      product 폴더 수와 무관) · 진행 중 문서 Edit · Self-Critique 헤딩 오류 · 잔여 미체크 이동 차단 · 자연어 done · /taskflow:done.
#      (외부 명령 수를 고정하는 이유 = working-lifecycle.sh 머리 주석)
#   H. working-release.sh(Stop) 세션 해제 — 본 세션 active 행만 paused · 그 행들의 session lock 삭제 · 출력 없음 · 남이 lock 을 쥐어도
#      행 정리(E2)와 같은 호출부 예산만 기다리고 끝남(env 재시도 상한과 무관) · 그때 못 바꾼 행의 session lock 은 남김.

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
# 잠금 함수를 이 셸에서 직접 부른다(격리 lock·REGISTRY·세션 폴더 경로). 재시도 횟수를 줄여 "기다리지 않고 회수했는가"를 본다.
#   lib 는 source 할 때 비어 있는 경로 변수를 실제 경로(~/.claude/…)로 채우므로 source 전에 정한다 — 뒤 구간의 호출이 경로 접두를 빠뜨려도
#   실제 REGISTRY·lock·세션 lock 을 건드리지 않게.
REGISTRY_PATH="$TMP/d-REGISTRY.md"; REGISTRY_LOCK="$TMP/d-lock.d"; SESSIONS_DIR="$TMP/d-sessions"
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

# D6 (f) 동시 회수 경쟁 — 같은 orphan 을 4개 프로세스가 한꺼번에 회수하려 해도 전원 획득 · 임계 구역 겹침 0 · 끝난 뒤 lock 없음.
#   회수 기록 개수는 단언하지 않는다 — 기록은 확인을 통과한 쪽만 남겨 함께 양보하면 0, 늦은 관측이면 2 도 나올 수 있다.
race() {  # race <라벨> <orphan 준비 명령>
  local label=$1 n=4 k go="$TMP/race-$1" log="$TMP/race-$1.log" waited=0
  local -a pids=() rd
  lk_clear; : >"$log"; eval "$2"
  for ((k = 1; k <= n; k++)); do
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
# 회수는 rename 하지 않는다 — Windows rename 은 핸들 기반이라 늦게 실행된 남의 rename 이 확인을 끝낸 산 소유자 파일 이름을 바꿀 수 있다
check "D7 회수는 rename 하지 않는다 (mv 0)" 0 "$(hash 2>/dev/null | grep -c '/mv$')"
# 죽은 소유자의 임시 파일은 소유자 파일과 같은 rm 으로 지운다 — 외부 명령이 늘지 않는다 (위와 같은 3)
new_dead; t7="$dead_pid.$EPOCHSECONDS.1"; lk_clear; mkdir "$LK"; : >"$LK/o.$t7"; : >"$REGISTRY_PATH.tmp.$t7"
hash -r; REGISTRY_LOCK_RETRIES=1 registry_lock_acquire 2>/dev/null; registry_lock_release
check "D7 죽은 소유자 + 남은 임시 파일 (mkdir + rm 1회 + rm -d)" 3 "$(forks)"
# 쓰기 1회 — 임시 파일이 소유자별로 바뀌어도 늘지 않는다 (게시 뒤 정리는 남았을 때만 fork)
registry_init_if_missing; lk_clear
hash -r; registry_update nosuch nosid 2>/dev/null
check "D7 쓰기 1회 registry_update (mkdir + awk + mv + rm -d)" 4 "$(forks)"

# D8 양보 — 소유자 파일을 쓴 뒤 남의 o.* 가 같이 보이면(늦게 도착한 회수자·동시 claim) 내 파일만 지우고 물러난다
#   (헬퍼를 직접 부른다 — 호출부 고정은 D13 회수 두 경로 · D14 획득 경로)
lk_clear; mkdir "$LK"; o_x="o.$BASHPID.$EPOCHSECONDS.77"; : >"$LK/$o_x"; : >"$LK/s.$EPOCHSECONDS.z"
_registry_lock_claim "$LK" "$BASHPID.$EPOCHSECONDS.5"; check "D8 남의 소유자 있음 → 양보" 1 "$?"
check "D8 양보 후 = 남의 소유자만 (내 파일·표식 정리, 디렉토리 유지)" "$o_x " "$(entries)"
check "D8 양보는 토큰을 남기지 않는다" "" "$_REGISTRY_LOCK_TOKEN"
lk_clear

# D9 회수자가 비생존 파일을 지우자마자 죽음(hook timeout 강제 종료) — 내 소유자 파일을 그보다 먼저 쓰므로 디렉토리에 회수자 PID 의
#   소유자 파일이 남아 다음 대기자가 곧바로 회수한다. 소유자 파일보다 먼저 rm 으로 표를 잡던 2차 판은 그 사이 소유자가 0개가 돼,
#   다음 대기자가 "소유자 없음" 30초를 기다렸다.
die_after_delete() {  # 회수가 비생존 파일을 지우는 rm 직후 종료하는 서브셸 회수자 (mv 회수로 돌아가도 같은 시점을 보도록 mv 도 감싼다)
  ( rm() { command rm "$@"; exit 0; }; mv() { command mv "$@"; exit 0; }
    printf '%s' "$BASHPID" >"$TMP/d9-pid"; REGISTRY_LOCK_RETRIES=1 registry_lock_acquire 2>/dev/null )
  read -r d9_pid <"$TMP/d9-pid"
}
for d9 in dead ownerless; do
  lk_clear; mkdir "$LK"
  if [ "$d9" = dead ]; then new_dead; : >"$LK/o.$dead_pid.$EPOCHSECONDS.1"; else : >"$LK/s.$((EPOCHSECONDS - 31)).x"; fi
  die_after_delete
  check "D9[$d9] 회수자 사망 직후 = 회수자 PID 의 소유자 파일" yes "$([[ "$(entries)" =~ ^o\.$d9_pid\.[0-9]+\.[0-9]+\ $ ]] && echo yes || echo no)"
  REGISTRY_LOCK_RETRIES=1 registry_lock_acquire 2>"$ERR"; check "D9[$d9] 다음 대기자 → 재시도 없이 회수" 0 "$?"
  check "D9[$d9] 회수 대상 = 죽은 회수자" yes "$(logged "lock 회수 (dead: pid=$d9_pid ")"
  registry_lock_release; check "D9[$d9] 해제 후 lock 없음" yes "$(gone)"
done

# D10 비생존 소유자 여럿 — 한 번에 모두 지우고 재시도 없이 획득한다 (죽은 소유자 2 + 형식 밖 이름 1)
new_dead; d_a=$dead_pid; new_dead; d_b=$dead_pid
lk_clear; mkdir "$LK"; : >"$LK/o.$d_a.$EPOCHSECONDS.1"; : >"$LK/o.$d_b.$EPOCHSECONDS.2"; : >"$LK/o.bogus"
REGISTRY_LOCK_RETRIES=1 registry_lock_acquire 2>"$ERR"; check "D10 비생존 소유자 3명 → 재시도 없이 한 번에 회수" 0 "$?"
check "D10 수렴 후 소유자 = 나 하나" yes "$(owner_ok)"
check "D10 회수 기록 (dead 2 · malformed 1)" "2 1" "$(grep -c 'lock 회수 (dead:' "$ERR") $(grep -c 'lock 회수 (malformed:' "$ERR")"
registry_lock_release; check "D10 해제 후 lock 없음" yes "$(gone)"

# D11 죽은 소유자의 임시 파일은 회수 때 지운다 — 살아남은 자식 mv 가 나중에 옛 스냅샷을 게시하지 못하게.
#   ttl(소유자 생존 — 아직 쓰는 중일 수 있다)·malformed(토큰 불명)는 건드리지 않는다.
exists() { [ -e "$1" ] && echo yes || echo no; }
new_dead; t11="$dead_pid.$EPOCHSECONDS.1"; lk_clear; mkdir "$LK"; : >"$LK/o.$t11"; : >"$REGISTRY_PATH.tmp.$t11"
REGISTRY_LOCK_RETRIES=1 registry_lock_acquire 2>"$ERR"; check "D11[dead] 회수" 0 "$?"
check "D11[dead] 죽은 소유자의 임시 파일 삭제" no "$(exists "$REGISTRY_PATH.tmp.$t11")"
registry_lock_release
sleep 120 >/dev/null 2>&1 & live3=$!
t11="$live3.$((EPOCHSECONDS - 121)).1"; lk_clear; mkdir "$LK"; : >"$LK/o.$t11"; : >"$REGISTRY_PATH.tmp.$t11"
REGISTRY_LOCK_RETRIES=1 registry_lock_acquire 2>"$ERR"; check "D11[ttl] 회수" 0 "$?"
check "D11[ttl] 소유자 생존 → 임시 파일 그대로" yes "$(exists "$REGISTRY_PATH.tmp.$t11")"
registry_lock_release; kill "$live3" 2>/dev/null; wait "$live3" 2>/dev/null; rm -- "$REGISTRY_PATH.tmp.$t11"
lk_clear; mkdir "$LK"; : >"$LK/o.bogus"; : >"$REGISTRY_PATH.tmp.bogus"
REGISTRY_LOCK_RETRIES=1 registry_lock_acquire 2>"$ERR"; check "D11[malformed] 회수" 0 "$?"
check "D11[malformed] 토큰 불명 → 임시 파일 그대로" yes "$(exists "$REGISTRY_PATH.tmp.bogus")"
registry_lock_release; rm -- "$REGISTRY_PATH.tmp.bogus"

# D12 남의 임시 파일(구판 고정 이름 · 다른 토큰)이 있어도 쓰기 5종은 내 토큰 임시 파일로만 게시하고, 남의 파일은 건드리지 않는다.
#   구판(고정 이름)이면 남이 쓰다 만 REGISTRY.md.tmp 에 덧쓰거나 그것을 게시한다.
lk_clear; registry_init_if_missing
registry_add keep-1 infra k1sid C:/w W1 2>/dev/null; registry_add keep-2 infra k2sid C:/w W2 2>/dev/null
of_body='| orphan | x | y | 2000 | 2000 | active | c | w |'; printf '%s\n' "$of_body" >"$REGISTRY_PATH.tmp"
ot_tmp="$REGISTRY_PATH.tmp.999.1.1"; printf '| orphan2 |\n' >"$ot_tmp"
: >"$TMP/d12-mv"
d12() { ( mv() { printf '%s|%s\n' "$_REGISTRY_LOCK_TOKEN" "$*" >>"$TMP/d12-mv"; command mv "$@"; }; "$@" ) >/dev/null 2>&1; }
d12 registry_add d12-a infra asid C:/w WA
d12 registry_update keep-1 k1sid paused
d12 registry_claim d12-c infra csid C:/w WC
d12 registry_remove d12-a asid
d12 registry_remove_slug keep-2
check "D12 게시 5회 · 전부 <REGISTRY>.tmp.<내 토큰> → REGISTRY" "5 0" \
  "$(wc -l <"$TMP/d12-mv" | tr -d ' ') $(awk -F'|' -v r="$REGISTRY_PATH" '$1 == "" || $2 != r ".tmp." $1 " " r { b++ } END { print b + 0 }' "$TMP/d12-mv")"
check "D12 표 = 헤더 + keep-1(paused) · d12-c" "1|keep-1:paused d12-c:active " \
  "$(grep -c '^| slug | product |' "$REGISTRY_PATH")|$(awk -F"$REGISTRY_FS" '/^\|/ && $2 != "slug" && !($2 ~ /^-+$/ && $3 ~ /^-+$/) { printf "%s:%s ", $2, $7 }' "$REGISTRY_PATH")"
check "D12 남의 임시 파일 그대로 (구판 고정 이름 · 다른 토큰)" "$of_body|| orphan2 |" "$(cat "$REGISTRY_PATH.tmp")|$(cat "$ot_tmp")"
tl=("$REGISTRY_PATH".tmp.*); [ -e "${tl[0]-}" ] || tl=()
check "D12 내 임시 파일 잔존 0" "$ot_tmp " "$(printf '%s ' "${tl[@]}")"
# 게시(mv) 실패 — REGISTRY 는 그대로, 내 임시 파일은 남기지 않는다 (소유자별 이름이라 남기면 쌓인다)
cp -- "$REGISTRY_PATH" "$TMP/d12-before"
( mv() { return 1; }; registry_update keep-1 k1sid active ) 2>/dev/null; d12_rc=$?
check "D12 게시 실패 → REGISTRY 그대로 · rc 2 (호출부가 못 바꾼 것을 안다)" "yes 2" "$(cmp -s "$REGISTRY_PATH" "$TMP/d12-before" && echo yes || echo no) $d12_rc"
tl=("$REGISTRY_PATH".tmp.*); [ -e "${tl[0]-}" ] || tl=()
check "D12 게시 실패 → 내 임시 파일 정리 · lock 해제" "$ot_tmp |yes" "$(printf '%s ' "${tl[@]}")|$(gone)"
rm -- "$REGISTRY_PATH.tmp" "$ot_tmp"

# D13 양보한 회수자는 회수 기록을 남기지 않는다 — 회수가 비생존 파일·표식을 지운 직후 산 소유자 파일이 끼어들면(늦게 쓴 동시 회수자)
#   확인에서 양보하고, 기록(stderr · log_event)은 확인을 통과했을 때만이라 0 이다. 끼워 넣기 = 서브셸에서 rm·mv 첫 호출 직후 한 번만
#   (mv 회수로 돌아가도 같은 시점에 끼어들도록 mv 도 감싼다 · 양보 정리의 rm -d 도 같은 함수를 지나므로 1회 플래그).
#   감싼 함수 안 이름은 _d13_* 만 쓴다 — bash 는 동적 스코프라 lib 지역 변수(L·f·pid·live·own 등)와 겹치면 그 값으로 풀린다.
for _d13_why in dead ownerless; do
  lk_clear; mkdir "$LK"
  if [ "$_d13_why" = dead ]; then new_dead; : >"$LK/o.$dead_pid.$EPOCHSECONDS.1"; else : >"$LK/s.$((EPOCHSECONDS - 31)).x"; fi
  _d13_owner="$LK/o.$$.$EPOCHSECONDS.13"   # 끼어드는 산 소유자 — 이 셸 PID 라 kill -0 이 성공한다
  : >>"$TMP/d-events.log"; _d13_ev=$(grep -c '|reclaim|' "$TMP/d-events.log")
  ( _d13_inject() { [ -n "${_d13_hit-}" ] && return 0; _d13_hit=1; : >"$_d13_owner"; }
    rm() { command rm "$@"; set -- "$?"; _d13_inject; return "$1"; }
    mv() { command mv "$@"; set -- "$?"; _d13_inject; return "$1"; }
    REGISTRY_LOCK_RETRIES=1 registry_lock_acquire 2>"$ERR" ); check "D13[$_d13_why] 회수 중 산 소유자 끼어듦 → 양보 (획득 실패)" 1 "$?"
  check "D13[$_d13_why] 양보한 회수자 → stderr 회수 기록 0" 0 "$(grep -c 'lock 회수' "$ERR")"
  check "D13[$_d13_why] 양보한 회수자 → log_event reclaim 증가 0" 0 "$(($(grep -c '|reclaim|' "$TMP/d-events.log") - _d13_ev))"
  check "D13[$_d13_why] 남은 것 = 끼어든 산 소유자 파일 하나 (비생존 파일 · 내 파일 없음)" "${_d13_owner##*/} " "$(entries)"
  lk_clear
done

# D14 획득(mkdir) 경로도 쓰고-확인 — 회수자가 kill -0 판정 직후 밀린 사이 lock 이 회수·해제되고 내가 mkdir 에 성공하면, 늦게 재개한
#   회수자가 막 만든 디렉토리에 자기 소유자 파일을 쓰고 확인을 통과한다(rename 없는 회수라 늦은 쪽이 실패하지 않는다). 이때 상호배제는
#   획득 쪽 확인이 지킨다 — 확인 없이 쓰고 들어가면 둘이 함께 임계 구역에 든다. 끼워 넣기 = 서브셸에서 mkdir 성공 직후 한 번만
#   (감싼 함수 안 이름은 _d14_* 만 — D13 과 같은 이유). 토큰은 서브셸에서 파일로 내보내 본다(못 내보내면 '미기록' 이 남아 실패한다).
lk_clear
_d14_owner="$LK/o.$$.$EPOCHSECONDS.14"   # 늦게 쓴 회수자 — 이 셸 PID 라 kill -0 이 성공한다
printf '미기록' >"$TMP/d14-tok"
( mkdir() { command mkdir "$@"; set -- "$?"; [ "$1" -eq 0 ] && [ -z "${_d14_hit-}" ] && { _d14_hit=1; : >"$_d14_owner"; }; return "$1"; }
  _REGISTRY_LOCK_TOKEN=""; REGISTRY_LOCK_RETRIES=1 registry_lock_acquire 2>"$ERR"; _d14_rc=$?
  printf '%s' "$_REGISTRY_LOCK_TOKEN" >"$TMP/d14-tok"; exit "$_d14_rc" ); check "D14 막 만든 디렉토리에 산 소유자 파일 끼어듦 → 양보 (획득 실패)" 1 "$?"
check "D14 양보 후 = 끼어든 소유자 파일 하나 (내 파일 지움 · 디렉토리 유지)" "${_d14_owner##*/} " "$(entries)"
check "D14 양보는 토큰을 남기지 않는다" "" "$(<"$TMP/d14-tok")"
lk_clear

# ═══ E. working-lifecycle 완료 이동의 REGISTRY 행 정리 ══════════════
# 행 정리는 lib registry_remove_slug(lock + 소유자별 임시 파일)로 한다 — 결과는 구판(lock 없이 고정 임시 파일로 직접 쓰던 awk)과 같아야 하고
#   (정제해도 그대로인 작업명에서. `#`·공백·괄호처럼 정제로 바뀌는 작업명은 등록과 같은 정제 키로 지운다 — 구판은 원문으로 비교해 0행),
# 살아 있는 lock 소유자가 있으면 쓰지 않고 짧은 대기 예산 안에서 포기한다(행 1개 잔존). 격리 HOME 의 working/ 문서를 완료 마커와 함께 저장한 PostToolUse 로 부른다.
LIFECYCLE="$(cd "$TESTS_DIR/../../custom-plugin/taskflow/hooks" && pwd)/working-lifecycle.sh"
ER="$TMP/e-REGISTRY.md"; EL="$TMP/e-lock.d"; mkdir -p "$TMP/e-sessions"
e_env=("HOME=$FH" "REGISTRY_PATH=$ER" "REGISTRY_LOCK=$EL" "SESSIONS_DIR=$TMP/e-sessions")   # E 구간 lifecycle 격리 env 한 벌 — run_lifecycle·E4 가 함께 쓴다
e_json() { printf '{"session_id":"%s","cwd":"C:/Works/infra","hook_event_name":"PostToolUse","tool_name":"Edit","tool_input":{"file_path":"%s"}}' "$A_SID" "$1"; }   # e_json <문서> — 그 문서를 저장한 PostToolUse 입력
run_lifecycle() {  # run_lifecycle <스크립트> <문서> [추가 env...] [timeout <초>] — env 는 대입 뒤 첫 단어부터 명령으로 실행한다
  local script=$1 doc=$2; shift 2
  e_json "$doc" |
    env "${e_env[@]}" "$@" bash "$script" >/dev/null 2>>"$TMP/e-err.txt"
}
tally_on() {  # tally_on <파일> — sleep 을 감싸 1회마다 <파일>에 점 1개를 붙인다. export 라 lifecycle(자식 bash)도 물려받는다 — 다 쓰면 tally_off
  : >"$1"; export SLEEP_TALLY=$1
  sleep() { printf . >>"$SLEEP_TALLY"; command sleep "$@"; }
  export -f sleep
}
tally_off() {  # tally_off <변수> — 감싼 sleep 을 풀고 그동안 부른 횟수를 <변수>에 넣는다
  local dots; dots=$(<"$SLEEP_TALLY")
  unset -f sleep; unset SLEEP_TALLY
  printf -v "$1" %d "${#dots}"
}
done_doc() { printf 'Status: Done\n\n## Self-Critique\n- ok\n' >"$W/2026-11-18-infra-$1.md"; }
moved() { [ -f "$FH/.claude/docs/infra/tasks/20261118/$1/2026-11-18-$1-unified.md" ] && echo yes || echo no; }
e_rows() {  # e_rows <slug> — 같은 slug 두 세션 · 접두 slug · step slug · 다른 slug · 대시 slug 행
  local r
  { printf '| slug | product | session_id | started | last_update | status | cwd | working_file |\n'
    printf '|------|---------|-----------|---------|-------------|--------|-----|-------------|\n'
    for r in "$1 aaaaaaaa" "$1 bbbbbbbb" "$1-2 aaaaaaaa" "$1-step-01 aaaaaaaa" "other aaaaaaaa" "- cccccccc"; do
      printf '| %s | infra | %s | 2026-11-18 00:00 | 2026-11-18 00:00 | active | C:/Works/infra | x.md |\n' "${r% *}" "${r#* }"
    done; } >"$ER"
}
oracle() {  # oracle <slug> <입력> — 구판 working-lifecycle 의 행 정리 awk 그대로 (비교 기준)
  awk -v slug="$1" -F"$REGISTRY_FS" '
    /^\|/ && $2 != "slug" && $2 !~ /^-+$/ && $2 == slug { next }
    { print }
  ' "$2"
}
ehist() { grep -c "2026-11-18-$1-unified" "$FH/.claude/docs/infra/tasks/history.md" 2>/dev/null; }
esum() { grep -c "$1/2026-11-18-$1-unified" "$FH/.claude/docs/infra/tasks/20261118/summary.md" 2>/dev/null; }

# E1 결과 동치 — 같은 slug 행만(세션 무관) 지우고 접두·step·다른·대시 slug 행은 남긴다
e_rows qdone; oracle qdone "$ER" >"$TMP/e1-oracle"
check "E1 비교 기준 = qdone 2행 제거" 2 "$(( $(wc -l <"$ER") - $(wc -l <"$TMP/e1-oracle") ))"
done_doc qdone; e1_t0=$EPOCHREALTIME; run_lifecycle "$LIFECYCLE" "$W/2026-11-18-infra-qdone.md"
e1_sec=$(( (10#${EPOCHREALTIME/[.,]/} - 10#${e1_t0/[.,]/}) / 1000000 + 1 ))   # 경합 없는 1회 소요(올림)
e_cap=$((e1_sec * 4 + 60))   # E2·F3 상한 = E1 1회 소요의 4배 + 60초 — 호출부 대기 예산이 없으면 이 상한에 잘린다(124)
check "E1 문서 이동" yes "$(moved qdone)"
check "E1 REGISTRY 행 정리 = 구판 결과와 동일" yes "$(cmp -s "$ER" "$TMP/e1-oracle" && echo yes || echo no)"
tl=("$ER".tmp*); [ -e "${tl[0]-}" ] || tl=()
check "E1 lock 해제 · 임시 파일 잔존 0" "no 0" "$(exists "$EL") ${#tl[@]}"
check "E1 history 기록" 1 "$(ehist qdone)"

# E2 살아 있는 lock 소유자가 있으면 쓰지 않는다 — 짧은 대기 예산 안에서 포기하고 "행 정리 못 함"을 남긴 채 나머지를 끝낸다 (타이밍 무관).
#   env 재시도 상한을 크게 줘도 호출부 예산이 우선한다 — 일괄 이동(/taskflow:done)이 파일마다 hook timeout 을 다 쓰지 않게.
#   lock 없이 쓰는 구현이면 REGISTRY 가 바뀌고, 호출부 예산이 없으면 넉넉한 상한 timeout 에 잘려(124) 결정적으로 실패한다.
#   상한 = e_cap (대기가 TTL 회수로 끝나지 않게 TTL 을 늘린다). 예산 값은 대기 횟수로 고정한다 — F3 이 이 횟수와 같은지 본다.
sleep 600 >/dev/null 2>&1 & e_live=$!
e_rows qwait; oracle qwait "$ER" >"$TMP/e2-oracle"; cp -- "$ER" "$TMP/e2-before"
mkdir "$EL"; e_tok="$e_live.$EPOCHSECONDS.1"; : >"$EL/o.$e_tok"
done_doc qwait
tally_on "$TMP/e2-sleeps"
run_lifecycle "$LIFECYCLE" "$W/2026-11-18-infra-qwait.md" REGISTRY_LOCK_RETRIES=100000 REGISTRY_LOCK_TTL_MIN=60 timeout "$e_cap"; e2_rc=$?
tally_off e2_sleeps
check "E2 소유자 생존 중 → 대기 예산 안에서 포기 · 이동 · history · summary (종료 코드 0)" "0 yes 1 1" "$e2_rc $(moved qwait) $(ehist qwait) $(esum qwait)"
check "E2 대기 = 호출부 예산 시도 4회(sleep 3회) — env 의 10만 회가 아니라" 3 "$e2_sleeps"
check "E2 소유자 생존 중 → REGISTRY 그대로 (lock 없이 쓰지 않음)" yes "$(cmp -s "$ER" "$TMP/e2-before" && echo yes || echo no)"
check "E2 '행 정리 못 함' 기록" 1 "$(grep -c "행 정리 못 함 (lock 대기 초과) — 'qwait' 행 잔존" "$TMP/e-err.txt")"
_registry_lock_drop "$EL" "$e_tok"   # 소유자 해제 (운영 해제와 같은 경로)
kill "$e_live" 2>/dev/null; wait "$e_live" 2>/dev/null
tl=("$ER".tmp*); [ -e "${tl[0]-}" ] || tl=()
check "E2 해제 뒤 lock · 임시 파일 잔존 0 (포기한 lifecycle 이 남긴 것 없음)" "no 0" "$(exists "$EL") ${#tl[@]}"
REGISTRY_PATH="$ER" REGISTRY_LOCK="$EL" registry_remove_slug qwait 2>/dev/null   # lifecycle 과 같은 정리 호출
check "E2 해제 뒤 같은 정리 호출 → 행 정리 = 구판 결과와 동일" yes "$(cmp -s "$ER" "$TMP/e2-oracle" && echo yes || echo no)"

# E3 lib(registry-utils.sh)를 못 읽으면 행 정리만 건너뛰고 이동은 끝낸다 — lock 없는 쓰기로 되돌아가지 않는다.
#   스크립트 위치 기준으로 lib 를 찾으므로, registry-utils.sh 만 뺀 사본 트리에서 돌린다.
EP="$TMP/e3"; mkdir -p "$EP/custom-plugin/taskflow/hooks/lib" "$EP/hooks/lib"
cp -- "$LIFECYCLE" "$EP/custom-plugin/taskflow/hooks/"
cp -- "$(dirname "$LIFECYCLE")/lib/template-patterns.sh" "$EP/custom-plugin/taskflow/hooks/lib/"
for f in hook-input.sh path-utils.sh log-helper.sh; do cp -- "$LIB_DIR/$f" "$EP/hooks/lib/"; done
e_rows qnolib; cp -- "$ER" "$TMP/e3-before"
done_doc qnolib; run_lifecycle "$EP/custom-plugin/taskflow/hooks/working-lifecycle.sh" "$W/2026-11-18-infra-qnolib.md"; e3_rc=$?
check "E3 lib 없음 → 이동은 완료 · 종료 코드 0" "yes 0" "$(moved qnolib) $e3_rc"
check "E3 lib 없음 → REGISTRY 그대로" yes "$(cmp -s "$ER" "$TMP/e3-before" && echo yes || echo no)"

# E4 lock 대기가 hook timeout 에 잘려도 history·summary 는 이미 끝났다 — 행 정리는 이동의 마지막 단계다.
#   살아 있는 소유자가 lock 을 쥔 채로 lifecycle 을 띄워 행 정리 대기에 세워 두고(재시도 상한은 호출부 예산이 정하므로 대기 1회 =
#   REGISTRY_LOCK_SLEEP 를 길게), 이동·history·summary 가 끝난 것을 폴링으로 본 뒤 명시적으로 자른다 (운영 = hooks.json timeout 10초에 종료).
#   잃는 것은 REGISTRY 행뿐이어야 한다. 행 정리를 history·summary 앞으로 옮기면 상태가 기한까지 "yes 0 0" 에 머물러 실패한다.
#   시간으로 자르지 않는다 — 고정 시간에 자르면 부하가 오를 때 history 전에 잘려 순서와 무관하게 실패한다.
#   TERM 은 진행을 본 뒤에만 보낸다 — 이 PC(MSYS)에서 띄운 직후(exec 전) 보낸 TERM 은 유실돼 wait 가 끝나지 않았다(실측). 진행 뒤 TERM 은
#   timeout 이 프로세스 그룹(손자 sleep 포함)에 전파해 143. 바깥 timeout 300 은 신호가 유실돼도 무한 대기 대신 124 로 끝나게 하는 상한이다.
#   대기가 TTL(2분) 회수로 끝나지 않게 TTL 을 늘린다.
sleep 600 >/dev/null 2>&1 & e_live=$!
e_rows qcut; cp -- "$ER" "$TMP/e4-before"
mkdir "$EL"; e_tok="$e_live.$EPOCHSECONDS.1"; : >"$EL/o.$e_tok"
done_doc qcut; e_json "$W/2026-11-18-infra-qcut.md" >"$TMP/e4.json"
# 파이프가 아닌 단순 명령으로 띄워야 $! 가 timeout 이다
env "${e_env[@]}" REGISTRY_LOCK_SLEEP=600 REGISTRY_LOCK_TTL_MIN=60 \
  timeout 300 bash "$LIFECYCLE" <"$TMP/e4.json" >/dev/null 2>>"$TMP/e-err.txt" & e_run=$!
e4_dl=$((EPOCHSECONDS + 240))   # 기한 = 실패 판정 상한일 뿐 — 정상이면 상태가 맞는 즉시 멈춘다
while e4_state="$(moved qcut) $(ehist qcut) $(esum qcut)"
  [ "$e4_state" != "yes 1 1" ] && kill -0 "$e_run" 2>/dev/null && [ "$EPOCHSECONDS" -lt "$e4_dl" ]; do
  sleep 0.5
done
kill -0 "$e_run" 2>/dev/null && e4_alive=alive || e4_alive=dead
check "E4 행 정리 대기 중 = 이동 · history · summary 완료 · lifecycle 은 아직 대기(생존)" "yes 1 1 alive" "$e4_state $e4_alive"
check "E4 대기 중 REGISTRY 그대로" yes "$(cmp -s "$ER" "$TMP/e4-before" && echo yes || echo no)"
kill -TERM "$e_run" 2>/dev/null; wait "$e_run"; e4_rc=$?
tl=("$ER".tmp*); [ -e "${tl[0]-}" ] || tl=()
check "E4 TERM 으로 잘림(143) · REGISTRY 그대로 · 임시 파일 0" "143 yes 0" "$e4_rc $(cmp -s "$ER" "$TMP/e4-before" && echo yes || echo no) ${#tl[@]}"
_registry_lock_drop "$EL" "$e_tok"
kill "$e_live" 2>/dev/null; wait "$e_live" 2>/dev/null

# E5 정제로 바뀌는 작업명(`fix#1`) — REGISTRY 행과 session lock 을 등록과 같은 정제 키(fix1)로 정리한다.
#   등록(registry_add · session_lock_create)이 정제 키로 만들므로 원문으로 찾으면 lock 이 남는다. 접두 slug(fix1-2) lock 은 남아야 한다.
#   session_lock_create 는 테스트 셸에서 부르므로 lifecycle 과 같은 세션 폴더($TMP/e-sessions)를 호출 앞에 준다.
e_rows fix1; oracle fix1 "$ER" >"$TMP/e5-oracle"
for e_s in "fix#1 aaaaaaaa" "fix#1 bbbbbbbb" "fix1-2 aaaaaaaa"; do SESSIONS_DIR="$TMP/e-sessions" session_lock_create "${e_s% *}" "${e_s#* }"; done
done_doc 'fix#1'; run_lifecycle "$LIFECYCLE" "$W/2026-11-18-infra-fix#1.md"
check "E5 'fix#1' 이동 · history" "yes 1" "$(moved 'fix#1') $(ehist 'fix#1')"
check "E5 REGISTRY — 정제 키 fix1 행만 제거 (구판 awk 에 정제 키를 준 결과와 동일)" yes "$(cmp -s "$ER" "$TMP/e5-oracle" && echo yes || echo no)"
check "E5 session lock — 정제 키 폴더 삭제 · 접두 slug(fix1-2) lock 유지" "no yes" "$(exists "$TMP/e-sessions/fix1") $(exists "$TMP/e-sessions/fix1-2/aaaaaaaa.lock")"

# E5b 정제하면 빈 키가 되는 작업명(`###`) — session lock 정리가 세션 폴더($SESSIONS_DIR) 자체를 지우지 않는다 (비어 있어도).
mkdir -p "$TMP/e5b-sessions"; cp -- "$ER" "$TMP/e5b-before"
done_doc '###'; run_lifecycle "$LIFECYCLE" "$W/2026-11-18-infra-###.md" SESSIONS_DIR="$TMP/e5b-sessions"
check "E5b '###' 이동 · 빈 세션 폴더 유지 · REGISTRY 그대로" "yes yes yes" "$(moved '###') $(exists "$TMP/e5b-sessions") $(cmp -s "$ER" "$TMP/e5b-before" && echo yes || echo no)"

# E5c 정제해도 `.`·`..`·`/` 가 남는 키(파일명 `…-infra-...md` 면 작업명 `..`) — 세션 폴더 바로 아래 한 칸이 아니면 지우지 않는다.
#   가드가 빠지면 `..` 는 세션 폴더 밖(부모)의 *.lock 을 지운다. 실제로 지우지 않도록 rm·rmdir 를 함수로 감싸 부른 횟수만 센다.
mkdir -p "$TMP/e5c/sessions/ok" "$TMP/e5c/out"
e5c_calls() {  # e5c_calls <작업명> → 그 작업명으로 정리할 때 부른 rm·rmdir 수 (명령 치환 안에서만 감싼다)
  local n=0
  rm() { n=$((n + 1)); }
  rmdir() { n=$((n + 1)); }
  SESSIONS_DIR="$TMP/e5c/sessions" session_lock_remove_slug "$1"
  echo "$n"
}
check "E5c 세션 폴더 밖 키(. · .. · ../out)는 rm·rmdir 0 · 정상 키(ok)는 2" "0 0 0 2" "$(e5c_calls .) $(e5c_calls ..) $(e5c_calls ../out) $(e5c_calls ok)"

# ═══ F. release_session 대기 상한 ═══════════════════════════════════
# lib 함수는 이 셸에서 직접 부른다(격리 lock·REGISTRY 경로). session_lock_* 는 이 구간 세션 폴더($F_SESS — F3 의 lifecycle 과 같은 폴더)를 호출 앞에 준다.
REGISTRY_PATH="$TMP/f-REGISTRY.md"; REGISTRY_LOCK="$TMP/f-lock.d"; F_SESS="$TMP/f-sessions"
f_rows() {  # 본 세션(aaaaaaaa) active 2 · 본 세션 paused 1 · 남의 세션 active 1
  local r s i st
  { printf '| slug | product | session_id | started | last_update | status | cwd | working_file |\n'
    printf '|------|---------|-----------|---------|-------------|--------|-----|-------------|\n'
    for r in "fa aaaaaaaa active" "fb aaaaaaaa active" "fc aaaaaaaa paused" "fd bbbbbbbb active"; do
      read -r s i st <<<"$r"
      printf '| %s | infra | %s | 2026-11-18 00:00 | 2026-11-18 00:00 | %s | C:/Works/infra | x.md |\n' "$s" "$i" "$st"
    done; } >"$REGISTRY_PATH"
}
f_st() { awk -F"$REGISTRY_FS" '/^\|/ && $2 ~ /^f[a-d]$/ { printf "%s%s=%s", sep, $2, $7; sep = " " }' "$REGISTRY_PATH"; }   # "fa=상태 fb=… fc=… fd=…"
f_locks() {  # f_locks <세션 폴더> — 본 세션 fa·fb 와 남의 세션 fd 의 session lock
  local s
  for s in "fa aaaaaaaa" "fb aaaaaaaa" "fd bbbbbbbb"; do SESSIONS_DIR="$1" session_lock_create "${s% *}" "${s#* }"; done
}

# F1 경합 없음 — 본 세션 active 2행만 paused · 이미 paused 인 행·남의 세션 행 그대로 · 본 세션 lock 만 삭제 · rc 0
f_rows; f_locks "$F_SESS"
f1_out=$(SESSIONS_DIR="$F_SESS" registry_release_session aaaaaaaa paused); f1_rc=$?
check "F1 경합 없음 — 본 세션 active 행만 paused · rc 0" "fa=paused fb=paused fc=paused fd=active 0" "$(f_st) $f1_rc"
check "F1 결과 줄 = 2건 → paused" yes "$([[ $f1_out == *"entry 2건 → paused" ]] && echo yes || echo no)"
check "F1 session lock — 본 세션 행만 삭제" "no no yes" "$(exists "$F_SESS/fa") $(exists "$F_SESS/fb") $(exists "$F_SESS/fd/bbbbbbbb.lock")"

# F2 남이 lock 을 쥔 동안 — 첫 행 대기 초과(시도 4회 = sleep 3회) 뒤 남은 행은 시도하지 않는다 · rc 1 · 실패 건수 보고 · REGISTRY 그대로.
#   행마다 기다리면 sleep 6회, 못 바꾼 행까지 세면 rc 0 · "2건 → paused" 로 실패한다.
#   못 바꾼 행(active)의 session lock 은 남긴다 — 지우면 세션이 그대로 끝났을 때 lock 으로 행을 찾는 SessionStart stale-cleanup 이 그 행을 못 찾는다.
f_rows; f_locks "$F_SESS"; cp -- "$REGISTRY_PATH" "$TMP/f2-before"
sleep 600 >/dev/null 2>&1 & f_live=$!
mkdir "$REGISTRY_LOCK"; f_tok="$f_live.$EPOCHSECONDS.1"; : >"$REGISTRY_LOCK/o.$f_tok"
tally_on "$TMP/f2-sleeps"
SESSIONS_DIR="$F_SESS" REGISTRY_LOCK_RETRIES=4 REGISTRY_LOCK_SLEEP=0.05 registry_release_session aaaaaaaa paused >"$TMP/f2-out"; f2_rc=$?
tally_off f2_sleeps
check "F2 생존 소유자 — 대기 예산 1회분(sleep 3회)만 쓰고 rc 1" "1 3" "$f2_rc $f2_sleeps"
check "F2 결과 줄 = 0건 바뀜 · 2건 그대로" yes "$(grep -q 'entry 0건 → paused · 2건 lock 대기 초과' "$TMP/f2-out" && echo yes || echo no)"
check "F2 REGISTRY 그대로 · 못 바꾼 행의 session lock 유지" "yes yes yes" "$(cmp -s "$REGISTRY_PATH" "$TMP/f2-before" && echo yes || echo no) $(exists "$F_SESS/fa/aaaaaaaa.lock") $(exists "$F_SESS/fb/aaaaaaaa.lock")"

# F3 /taskflow:done 끝의 release — 남이 lock 을 쥔 동안에도 hook 안에서 끝난다 (env 재시도 상한을 크게 줘도 호출부 예산이 우선).
#   격리 HOME(이동할 문서 없음) · DISPATCH lock 격리. 호출부 예산이 없으면 상한(e_cap) timeout 에 잘려(124) 실패한다.
#   예산 값은 대기 횟수로 본다 — 행 정리(E2)와 다른 예산(예: 50회)은 e_cap 안에 끝나도 hook timeout(10초)을 넘으므로 여기서 잡는다.
f_rows; cp -- "$REGISTRY_PATH" "$TMP/f3-before"
mkdir -p "$TMP/f-home/.claude/docs/working/20261118" "$TMP/f-home/.claude/logs"
tally_on "$TMP/f3-sleeps"
printf '{"session_id":"%s","cwd":"C:/Works/infra","hook_event_name":"UserPromptSubmit","prompt":"/taskflow:done"}' "$A_SID" |
  env HOME="$TMP/f-home" REGISTRY_PATH="$REGISTRY_PATH" REGISTRY_LOCK="$REGISTRY_LOCK" SESSIONS_DIR="$F_SESS" DISPATCH_LOCK="$TMP/f-dlock.d" \
    REGISTRY_LOCK_RETRIES=100000 REGISTRY_LOCK_TTL_MIN=60 timeout "$e_cap" bash "$LIFECYCLE" >/dev/null 2>"$TMP/f3-err"; f3_rc=$?
tally_off f3_sleeps
check "F3 /taskflow:done — 생존 소유자에도 상한 안에 끝남 (rc 0)" 0 "$f3_rc"
check "F3 대기 = 행 정리(E2)와 같은 호출부 예산 (첫 행 대기 초과 뒤 남은 행은 시도 안 함)" "$e2_sleeps" "$f3_sleeps"
check "F3 실패 건수 보고 · REGISTRY 그대로" "yes yes" "$(grep -q '2건 lock 대기 초과' "$TMP/f3-err" && echo yes || echo no) $(cmp -s "$REGISTRY_PATH" "$TMP/f3-before" && echo yes || echo no)"
_registry_lock_drop "$REGISTRY_LOCK" "$f_tok"
kill "$f_live" 2>/dev/null; wait "$f_live" 2>/dev/null

# F4 일부만 바뀜 — 둘째 행의 쓰기(게시 mv)만 실패. lock 은 얻었지만 REGISTRY 를 못 바꾼 행도 못 바꾼 행이다: 집계에서 빠지고 rc 1.
#   session lock 은 행 단위다 — 바꾼 행(fa)만 지우고 못 바꾼 행(fb)은 남긴다.
#   registry_update 가 쓰기 실패를 rc 로 알리지 않으면 "2건 → paused" · rc 0 으로 세고 fb 의 lock 까지 지운다.
f_rows; f_locks "$F_SESS"
f4_out=$(f4_n=0; mv() { f4_n=$((f4_n + 1)); [ "$f4_n" -ne 2 ] && command mv "$@"; }
         SESSIONS_DIR="$F_SESS" registry_release_session aaaaaaaa paused 2>/dev/null); f4_rc=$?
check "F4 둘째 행 쓰기 실패 — 바꾼 행만 집계(rc 1 · 1건 바뀜 · 1건 그대로) · 상태" "1 yes fa=paused fb=active fc=paused fd=active" \
  "$f4_rc $([[ $f4_out == *'entry 1건 → paused · 1건 '* ]] && echo yes || echo no) $(f_st)"
check "F4 session lock — 바꾼 행만 삭제 · 못 바꾼 행·남의 세션 행 유지" "no yes yes" "$(exists "$F_SESS/fa") $(exists "$F_SESS/fb/aaaaaaaa.lock") $(exists "$F_SESS/fd/bbbbbbbb.lock")"

# ═══ G. working-lifecycle 외부 명령 수 ═══════════════════════════════
# lifecycle 1회를 xtrace(BASH_XTRACEFD · PS4 에 BASHPID)로 받아 명령 단어가 외부 파일(type -t = file)인 줄을 세고, 서브셸 = 트레이스에 나온 BASHPID 수 − 1.
#   격리 HOME 에 logs 를 미리 둔다(log-helper 는 처음 한 번 mkdir 한다). type -t 결과는 파일 리다이렉트로 받아 캐시 — 세는 쪽도 fork 를 늘리지 않게.
#   기준값 = 경로마다 "명령:횟수(처음 나온 순) 서브셸 수" 실측 그대로. 셸 내장 변환은 분기(.bak·step·전파·마커 미충족·잔여·done)마다 흩어져 있어
#   그 분기를 지나는 입력과 절대 기준값이 있어야 하나만 되돌려도 red 다(상대 비교·문자열 명령 0 만으로는 grep·python3·서브셸 되돌림을 못 본다).
#   lib 가 바뀌어 값이 달라지면 그 차이가 곧 hook 비용 변화다 — 차이를 확인하고 기준값을 고친다.
GH="$TMP/g-home"; GW="$GH/.claude/docs/working/20261118"; GT="$GH/.claude/docs/infra/tasks"
mkdir -p "$GW" "$GT/20261118" "$GH/.claude/docs/references" "$GH/.claude/logs" "$TMP/g-sessions"
printf '# infra tasks 이력\n\n' >"$GT/history.md"; printf '# infra 작업 요약\n\n## 진행 작업\n\n' >"$GT/20261118/summary.md"
printf '| slug | product | session_id | started | last_update | status | cwd | working_file |\n|------|---------|-----------|---------|-------------|--------|-----|-------------|\n' >"$TMP/g-REGISTRY.md"
g_trace() {  # <입력 JSON> | g_trace <트레이스 파일>
  env HOME="$GH" REGISTRY_PATH="$TMP/g-REGISTRY.md" REGISTRY_LOCK="$TMP/g-lock.d" SESSIONS_DIR="$TMP/g-sessions" DISPATCH_LOCK="$TMP/g-dlock.d" \
    BASH_XTRACEFD=9 PS4='+[$BASHPID] ' bash -x "$LIFECYCLE" >/dev/null 2>"$1.err" 9>"$1"
}
g_prompt() { printf '{"session_id":"%s","cwd":"C:/Works/infra","hook_event_name":"UserPromptSubmit","prompt":"%s"}' "$A_SID" "$1"; }   # g_prompt <프롬프트> — 그 프롬프트의 UserPromptSubmit 입력
declare -A g_type=()
g_count() {  # g_count <트레이스> → G_LIST "명령:횟수 …"(외부 명령, 처음 나온 순) · G_S 서브셸 수 · G_STR 문자열 가공 명령 수
  local line w t
  local -A pids=() n=()
  local order=()
  G_STR=0; G_LIST=""
  while IFS= read -r line; do
    [[ $line =~ ^\++\[([0-9]+)\]\ ([^ ]+) ]] || continue
    pids[${BASH_REMATCH[1]}]=1; w=${BASH_REMATCH[2]}
    [[ $w == *=* ]] && continue   # 대입
    if [ -z "${g_type[$w]+x}" ]; then t=""; type -t -- "$w" >"$TMP/g-type" 2>/dev/null; read -r t <"$TMP/g-type"; g_type[$w]=$t; fi
    [ "${g_type[$w]}" = file ] || continue
    [ -n "${n[$w]+x}" ] || order+=("$w"); n[$w]=$(( ${n[$w]:-0} + 1 ))
    case $w in basename | dirname | tr | date | sed | head) G_STR=$((G_STR + 1)) ;; esac
  done <"$1"
  G_S=$(( ${#pids[@]} - 1 ))
  for w in "${order[@]}"; do G_LIST+="${G_LIST:+ }$w:${n[$w]}"; done
}

# G1 일반 파일 Edit — 선필터에서 끝난다(정규화 서브셸도 없음)
e_json "C:/Works/infra/README.md" | g_trace "$TMP/g1.trace"; g_count "$TMP/g1.trace"
check "G1 일반 파일 Edit — 외부 명령 = stdin 의 cat 하나 · 서브셸 1" "cat:1 1" "$G_LIST $G_S"

# G2 일반 프롬프트 — 프롬프트 추출·키워드 판정까지 셸 내장
g_prompt "지금은 측정만 하고있는거 맞지?" | g_trace "$TMP/g2.trace"; g_count "$TMP/g2.trace"
check "G2 일반 프롬프트 — 외부 명령 = stdin 의 cat 하나 · 서브셸 1" "cat:1 1" "$G_LIST $G_S"

# G3 완료 이동 — 기존 대상(.bak 충돌) · step 1개 · 작업분석 링크 2개(없는 문서 · 그 작업 행이 있는 문서)로 이동의 분기를 전부 지난다.
#   product 판정 루프(폴더마다)에 fork 가 없으면 폴더를 30개 늘려도 목록이 같다. 결과도 확인한다(중간에 죽은 실행은 목록이 짧아진다)
g_move_doc() {  # g_move_doc <작업명> — 완료 문서 + 기존 대상 + step + 작업분석 문서
  local d="$GT/20261118/$1"
  mkdir -p "$d"; printf 'old\n' >"$d/2026-11-18-$1-unified.md"
  printf 'step\n' >"$GW/2026-11-18-infra-$1-step-01-x.md"
  printf '| %s | ⏳ Plan | [w](~/.claude/docs/working/20261118/2026-11-18-infra-%s.md) |\n' "$1" "$1" >"$GH/.claude/docs/infra/작업분석-$1.md"
  printf 'Status: Done\n\n출처: ~/.claude/docs/infra/작업분석-none.md\n출처: ~/.claude/docs/infra/작업분석-%s.md\n\n## Self-Critique\n- ok\n' "$1" >"$GW/2026-11-18-infra-$1.md"
}
g_move_ok() {  # g_move_ok <작업명> → 이동(대상 = 새 문서) · .bak(= 이전 대상) · step · 전파(그 행 ✓ Done) 각 y/n
  local d="$GT/20261118/$1" r=""
  grep -q '^Status: Done' "$d/2026-11-18-$1-unified.md" && r+=y || r+=n
  grep -qx 'old' "$d/2026-11-18-$1-unified.md.bak-"* 2>/dev/null && r+=y || r+=n
  [ -f "$d/steps/01-x.md" ] && r+=y || r+=n
  grep -q '✓ Done' "$GH/.claude/docs/infra/작업분석-$1.md" && r+=y || r+=n
  echo "$r"
}
g_move_doc gmove1
e_json "$GW/2026-11-18-infra-gmove1.md" | g_trace "$TMP/g3a.trace"; g_count "$TMP/g3a.trace"; g3a="$G_LIST $G_S"; g3a_str=$G_STR
mkdir -p "$GH/.claude/docs/gp"{1..30}
g_move_doc gmove2
e_json "$GW/2026-11-18-infra-gmove2.md" | g_trace "$TMP/g3b.trace"; g_count "$TMP/g3b.trace"
check "G3 완료 이동 2회 — 이동·.bak·step·전파 (+0 · +30)" "yyyy yyyy" "$(g_move_ok gmove1) $(g_move_ok gmove2)"
check "G3 문자열 가공 명령(basename·dirname·tr·date·sed·head) 0 — +0 · +30" "0 0" "$g3a_str $G_STR"
check "G3 완료 이동 — 외부 명령·서브셸 = 기준" "cat:2 grep:4 awk:2 mkdir:3 cp:1 sort:1 mv:3 python3:2 mktemp:1 rm:2 6" "$g3a"
check "G3 product 폴더 +30 — 목록이 +0 과 같다(폴더마다 fork 없음)" "$g3a" "$G_LIST $G_S"

# G4 진행 중 working 문서 Edit — Status 없음에서 끝난다(마커 판정 1회 — 사유를 고르려고 다시 읽지 않는다)
printf '# 진행 중\n' >"$GW/2026-11-18-infra-gwip.md"
e_json "$GW/2026-11-18-infra-gwip.md" | g_trace "$TMP/g4.trace"; g_count "$TMP/g4.trace"
check "G4 진행 중 문서 Edit — 외부 명령·서브셸 = 기준" "cat:1 grep:1 2" "$G_LIST $G_S"

# G5 Status: Done + h3 Self-Critique — 헤딩 레벨 경고 경로 (head = lifecycle 밖 공용 lib template-patterns 의 헤딩 감지)
printf 'Status: Done\n\n### Self-Critique\n- ok\n' >"$GW/2026-11-18-infra-gcrit.md"
e_json "$GW/2026-11-18-infra-gcrit.md" | g_trace "$TMP/g5.trace"; g_count "$TMP/g5.trace"
check "G5 Self-Critique 헤딩 레벨 오류 — 외부 명령·서브셸 = 기준" "cat:1 grep:3 head:1 5" "$G_LIST $G_S"

# G6 완료 마커 + 잔여 미체크 — 이동 차단 경고에서 끝나고 문서는 working 에 남는다
printf 'Status: Done\n\n## Self-Critique\n- ok\n\n## 잔여\n- [ ] x\n' >"$GW/2026-11-18-infra-gres.md"
e_json "$GW/2026-11-18-infra-gres.md" | g_trace "$TMP/g6.trace"; g_count "$TMP/g6.trace"
check "G6 잔여 미체크 — 이동 차단(문서 잔존) · 외부 명령·서브셸 = 기준" "yes cat:1 grep:2 awk:1 2" "$(exists "$GW/2026-11-18-infra-gres.md") $G_LIST $G_S"

# G7 자연어 done — 이동하지 않고 대상만 센다 (working 의 G4·G5·G6 문서 중 마커 충족 = G6 1건)
g_prompt "작업 완료 정리해줘" | g_trace "$TMP/g7.trace"; g_count "$TMP/g7.trace"
check "G7 자연어 done — 외부 명령·서브셸 = 기준" "cat:1 grep:5 1" "$G_LIST $G_S"

# G8 /taskflow:done — 미충족 2건(G4·G5) 스킵 사유 · G6 강제 이동 · dispatch 정리 · 본 세션 해제
#   (dirname 3 · date · tr = lifecycle 밖 공용 lib dispatch-utils — 소스 시점 dirname 2 · dispatch_init_if_missing · dispatch_purge_done ·
#   dispatch_tag_sanitize)
g_prompt "/taskflow:done" | g_trace "$TMP/g8.trace"; g_count "$TMP/g8.trace"
check "G8 /taskflow:done — G6 문서 이동 · 외부 명령·서브셸 = 기준" "yes cat:2 grep:7 mkdir:5 sort:1 mv:2 python3:1 awk:4 rm:1 dirname:3 date:1 rmdir:2 tr:1 18" "$(exists "$GT/20261118/gres/2026-11-18-gres-unified.md") $G_LIST $G_S"

# ═══ H. working-release.sh(Stop) 세션 해제 ═══════════════════════════
# Stop hook 은 세션 해제를 lib registry_release_session 에 맡긴다 — 함수의 의미는 F 가 고정하고, 여기서는 hook 이 같은 결과를 내는지와
#   행 정리(E2)와 같은 호출부 예산을 쓰는지를 본다. 자식 bash 로 부른다 — 격리 HOME·REGISTRY·lock·세션 폴더·DISPATCH lock, 행은 F 의 4행 그대로.
RELEASE="$(cd "$TESTS_DIR/../../custom-plugin/taskflow/hooks" && pwd)/working-release.sh"
REGISTRY_PATH="$TMP/h-REGISTRY.md"; REGISTRY_LOCK="$TMP/h-lock.d"; H_SESS="$TMP/h-sessions"
mkdir -p "$TMP/h-home/.claude/logs"
h_run() {  # h_run [추가 env...] [timeout <초>] — 본 세션 Stop 입력으로 hook 1회 (stdout → h-out · stderr → h-err). env 는 대입 뒤 첫 단어부터 명령
  printf '{"session_id":"%s","hook_event_name":"Stop","stop_hook_active":false}' "$A_SID" |
    env HOME="$TMP/h-home" REGISTRY_PATH="$REGISTRY_PATH" REGISTRY_LOCK="$REGISTRY_LOCK" SESSIONS_DIR="$H_SESS" DISPATCH_LOCK="$TMP/h-dlock.d" \
      "$@" bash "$RELEASE" >"$TMP/h-out" 2>"$TMP/h-err"
}

# H1 경합 없음 — 본 세션 active 2행만 paused · 이미 paused 인 행·남의 세션 행 그대로 · 본 세션 lock 만 삭제 · rc 0 · 출력 없음
f_rows; f_locks "$H_SESS"
h_run; h1_rc=$?
check "H1 Stop — 본 세션 active 행만 paused · rc 0" "fa=paused fb=paused fc=paused fd=active 0" "$(f_st) $h1_rc"
check "H1 session lock — 본 세션 행만 삭제" "no no yes" "$(exists "$H_SESS/fa") $(exists "$H_SESS/fb") $(exists "$H_SESS/fd/bbbbbbbb.lock")"
check "H1 출력 없음 (stdout · stderr)" "" "$(cat -- "$TMP/h-out" "$TMP/h-err")"

# H2 남이 lock 을 쥔 동안 — 행 정리(E2)와 같은 호출부 예산만 기다리고 남은 행은 시도하지 않은 채 끝난다(rc 0) · REGISTRY 그대로 · 못 바꾼 행의 session lock 유지(F2).
#   env 재시도 상한을 크게 줘도 호출부 예산이 우선한다. 행마다 env 상한을 기다리는 구현·예산 없는 구현은 상한(e_cap) timeout 에 잘리고(124),
#   다른 예산 값은 대기 횟수가 E2 와 달라 red 다 — hook timeout(5초)을 시간으로 재면 부하에 흔들려 횟수로 본다(F3 와 같은 이유).
f_rows; f_locks "$H_SESS"; cp -- "$REGISTRY_PATH" "$TMP/h2-before"
sleep 600 >/dev/null 2>&1 & h_live=$!
mkdir "$REGISTRY_LOCK"; h_tok="$h_live.$EPOCHSECONDS.1"; : >"$REGISTRY_LOCK/o.$h_tok"
tally_on "$TMP/h2-sleeps"
h_run REGISTRY_LOCK_RETRIES=100000 REGISTRY_LOCK_TTL_MIN=60 timeout "$e_cap"; h2_rc=$?
tally_off h2_sleeps
check "H2 Stop — 생존 소유자에도 상한 안에 끝남 (rc 0)" 0 "$h2_rc"
check "H2 대기 = 행 정리(E2)와 같은 호출부 예산 (첫 행 대기 초과 뒤 남은 행은 시도 안 함)" "$e2_sleeps" "$h2_sleeps"
check "H2 REGISTRY 그대로 · 못 바꾼 행의 session lock 유지" "yes yes yes" "$(cmp -s "$REGISTRY_PATH" "$TMP/h2-before" && echo yes || echo no) $(exists "$H_SESS/fa/aaaaaaaa.lock") $(exists "$H_SESS/fb/aaaaaaaa.lock")"
_registry_lock_drop "$REGISTRY_LOCK" "$h_tok"
kill "$h_live" 2>/dev/null; wait "$h_live" 2>/dev/null

# ═══════════════════════════════════════════════════════════════════
printf '\n────────────────────────────────────────\n'
if [ ${#fail_lines[@]} -gt 0 ]; then
  printf 'FAIL 상세:\n'
  for l in "${fail_lines[@]}"; do printf '  - %s\n' "$l"; done
fi
printf 'PASS=%d  FAIL=%d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
