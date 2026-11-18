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

# ═══════════════════════════════════════════════════════════════════
printf '\n────────────────────────────────────────\n'
if [ ${#fail_lines[@]} -gt 0 ]; then
  printf 'FAIL 상세:\n'
  for l in "${fail_lines[@]}"; do printf '  - %s\n' "$l"; done
fi
printf 'PASS=%d  FAIL=%d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
