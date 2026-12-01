#!/usr/bin/env bash
# code-loop.sh — 분리 개발↔리뷰 루프를 "스텝 1개 = 프로세스 1개" 로 돌린다
#
# 왜 스텝마다 프로세스인가:
#   메인에서 루프를 돌리면 루프가 태우는 도구 호출이 전부 메인 컨텍스트에 영구
#   누적되고 매 턴 cache_read 로 다시 읽힌다. 누적의 대부분은 본체 Bash·Read 호출이고,
#   subagent 반환은 이미 짧게 절단돼 들어오므로 줄일 여지가 없다 — 남는 경로는
#   프로세스를 끊는 것뿐이다.
#
#   루프 전체를 headless 1개로 빼는 것으로는 부족하다 — 그 러너가 라운드를 warm 하게
#   들고 있으면 누적이 메인에서 러너로 옮겨갈 뿐이다. 그래서 라운드가 아니라 스텝을
#   프로세스 경계로 삼는다. 어느 프로세스도 2스텝을 보지 않으므로 누적이 구조적으로 0이다.
#   대가는 스텝마다 cache_write 다 (read 의 20배 단가) — 그래서 스텝 수를 늘리지 않는다.
#
# 상태는 어디 있나:
#   전부 결과문서다. 프로세스 간에 넘어가는 것은 파일뿐이고, 셸은 VERDICT 줄만 읽어
#   분기한다. 판단(C·H·M 집계·반박 근거 3종 확인)은 여전히 모델이 하되 그 모델도 단발이다.
#
# 사용:
#   code-loop.sh "{구현 요청}"      루프 1회, RESULT.md 를 stdout 으로
#   code-loop.sh --resume {run}     중단된 run 을 마지막 스텝 다음부터
#   code-loop.sh status             run 목록
#
# 환경변수: CODE_LOOP_PERM(기본 auto) / CODE_LOOP_MODEL_{SPEC,SUM,DEV,REV,ADV} / CODE_LOOP_EFFORT_{DEV,REV,ADV}
#           CODE_LOOP_TIER(기본 auto — 지정 안 한 역할은 spec 판정·라운드로 등급 결정, off = frontmatter 고정)
#           CODE_LOOP_BASE_ROOT(요청 상대경로 기준 강제) / CODE_LOOP_WORKS_DIR(기준 탐색 위치, 기본 /c/Works)
# SSOT: custom-plugin/taskflow/commands/code-loop.md
set -uo pipefail

CLAUDE_HOME="$HOME/.claude"
STATE_DIR="$CLAUDE_HOME/state/code-loop"
CMD_DIR="$CLAUDE_HOME/custom-plugin/taskflow/commands"
# 크기 게이트 판정 줄 읽기 — hook(gate-enforce.sh)과 같은 함수를 쓴다. 러너 위치 기준으로
# 찾으므로 worktree 의 러너는 같은 worktree 의 lib 를 읽는다 (SSOT = custom-plugin/taskflow/hooks/lib/code-loop-gate.sh)
GATE_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/hooks/lib/code-loop-gate.sh"   # taskflow/bin → taskflow/hooks/lib
ISSUE_SH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/code-loop-issue.sh"   # 이슈 문서 기록(읽기만) + 시트 동기화
. "$GATE_LIB" 2>/dev/null
AGENT_DIR="$CLAUDE_HOME/custom-plugin/taskflow/agents"
PERM="${CODE_LOOP_PERM:-auto}"

# 스텝별 모델 — 개발자·리뷰어는 에이전트 정의 frontmatter 의 model: 을 그대로 읽는다.
# 사본을 두면 Agent spawn 과 code-loop 가 다른 모델로 갈라진다. 전환 = 에이전트 정의의 model: 을 직접 고친다
agent_model() {
  sed -n '1,/^---$/{/^model:[[:space:]]*/{s///;s/[[:space:]]*$//;p;q;}}' "$AGENT_DIR/$1" 2>/dev/null
}
# spec 은 opus:medium — spec 이 모집단을 못 닫으면 adv 가 매 회차 같은 구멍으로 깬다 (701·850 BROKEN 반복, 10-01).
# merge·RESULT 는 요약 스텝이라 sonnet 그대로 (M_SUM)
M_SPEC="${CODE_LOOP_MODEL_SPEC:-opus:medium}"
M_SUM="${CODE_LOOP_MODEL_SUM:-sonnet}"
M_DEV="${CODE_LOOP_MODEL_DEV:-$(agent_model step-developer.md)}"
M_DEV="${M_DEV:-sonnet}"
M_REV="${CODE_LOOP_MODEL_REV:-$(agent_model reviewer-correctness.md)}"
M_REV="${M_REV:-sonnet}"
# adversary 는 opus 고정이다. 이 역할만 "리뷰어가 통과시킨 것을 깨는" 일이고,
# 클린을 못 깨면 루프가 거기서 끝나므로 마지막 방어선의 판단력은 내리지 않는다
M_ADV="${CODE_LOOP_MODEL_ADV:-opus}"

# ── 등급(모델:effort) 자동 결정 ────────────────────────────────────────────
# M_* 는 "모델" 또는 "모델:effort" 다. run_step 이 둘로 나눠 --model / --effort 로 넘긴다.
# 환경변수로 지정한 역할은 사람 지정이라 자동 결정·승격 모두 건드리지 않는다.
TIER_MODE="${CODE_LOOP_TIER:-auto}"
F_DEV="${CODE_LOOP_MODEL_DEV:+1}${CODE_LOOP_EFFORT_DEV:+1}"
F_REV="${CODE_LOOP_MODEL_REV:+1}${CODE_LOOP_EFFORT_REV:+1}"
F_ADV="${CODE_LOOP_MODEL_ADV:+1}${CODE_LOOP_EFFORT_ADV:+1}"
[ -n "${CODE_LOOP_EFFORT_DEV:-}" ] && M_DEV="$M_DEV:$CODE_LOOP_EFFORT_DEV"
[ -n "${CODE_LOOP_EFFORT_REV:-}" ] && M_REV="$M_REV:$CODE_LOOP_EFFORT_REV"
[ -n "${CODE_LOOP_EFFORT_ADV:-}" ] && M_ADV="$M_ADV:$CODE_LOOP_EFFORT_ADV"
# haiku 는 effort 를 안 주면 high — 미지정이면 --effort 가 안 넘어가 CLI 기본값에 맡겨지고 run.log 에도
# 안 남는다(10-12 ISS-1088·1030). 명시한 effort(`haiku:low`·CODE_LOOP_EFFORT_*)는 그대로 둔다
haiku_effort() { case "$1" in *:*) echo "$1" ;; *haiku*) echo "$1:high" ;; *) echo "$1" ;; esac; }
M_SPEC=$(haiku_effort "$M_SPEC"); M_SUM=$(haiku_effort "$M_SUM")
M_DEV=$(haiku_effort "$M_DEV"); M_REV=$(haiku_effort "$M_REV"); M_ADV=$(haiku_effort "$M_ADV")

model_rank()  { case "$1" in opus) echo 2 ;; *) echo 1 ;; esac; }
effort_rank() { case "$1" in xhigh) echo 3 ;; high) echo 2 ;; *) echo 1 ;; esac; }

# effort 는 medium 이 바닥이자 시작값이다 — dev 가 테스트·호출부 확인을 건너뛰면 리뷰 1라운드가 더 돌고,
# 그 비용이 low 로 아낀 것보다 크다. 위로는 승격으로만 오르고 sonnet=high · opus=xhigh 까지, max 는 쓰지 않는다.
tier_clamp() {
  local m="${1%%:*}" e="${1#*:}"
  [ "$e" = "$1" ] && e=medium
  case "$e" in medium|high|xhigh) ;; max) e=xhigh ;; *) e=medium ;; esac
  [ "$m" = opus ] || [ "$e" != xhigh ] || e=high
  printf '%s:%s' "$m" "$e"
}

# 둘 중 높은 등급 — 모델·effort 를 각각 올린다
tier_max() {
  local a b m e
  a=$(tier_clamp "$1"); b=$(tier_clamp "$2")
  m=${a%%:*}; [ "$(model_rank "${b%%:*}")" -gt "$(model_rank "$m")" ] && m=${b%%:*}
  e=${a#*:};  [ "$(effort_rank "${b#*:}")" -gt "$(effort_rank "$e")" ] && e=${b#*:}
  tier_clamp "$m:$e"
}

# 기계 최소치 — spec 제목·SCOPE_FILES 에 위험 영역이 보이면 LLM 이 낮게 봐도 opus.
# 성공 기준 개수는 게이트가 이미 3개 이하로 걸러 난이도를 가르지 못한다.
TIER_RISK_RE='migrat|\.sql|/database/|auth|login|password|payment|coin|pii|security|crypt|token|session|cookie|permission'
tier_floor() {
  local spec="$1"
  if { head -1 "$spec"; grep -m1 '^SCOPE_FILES:' "$spec"; } | grep -qiE "$TIER_RISK_RE"; then
    echo "opus:medium 위험영역"
  else
    echo "sonnet:medium 기본"
  fi
}

TIER_LOG=""
tier_note() { echo "=== 등급: $1"; [ -n "$TIER_LOG" ] && echo "- $1" >> "$TIER_LOG"; }

# spec 직후 시작 등급 = 모델은 max(기계 최소치, spec 의 TIER), effort 는 전원 medium. 판정 줄이 없거나 이상하면 opus.
tier_init() {
  local spec="$1" floor why llm m start
  TIER_LOG="$(dirname "$spec")/TIER.md"
  read -r floor why <<<"$(tier_floor "$spec")"
  m=$(sed -n 's/^TIER:[[:space:]]*\([a-z]*\).*/\1/p' "$spec" | head -1)
  case "$m" in sonnet|opus) ;; *) m=opus ;; esac
  llm="$m:medium"
  start=$(tier_max "$floor" "$llm")
  [ -s "$TIER_LOG" ] || echo "# 등급 이력" > "$TIER_LOG"
  [ -z "$F_DEV" ] && M_DEV="$start"
  [ -z "$F_REV" ] && M_REV="$start"
  [ -z "$F_ADV" ] && M_ADV=$(tier_max "$M_ADV" "opus:medium")
  tier_note "시작 dev=$M_DEV rev=$M_REV adv=$M_ADV — 최소치=$floor($why) · spec=$llm"
}

# adversary 가 깬 횟수 — resume 해도 같은 값이 나오게 파일에서 센다
adv_broken_count() {
  local f c=0
  for f in "$1"/adv-*.md; do
    [ -s "$f" ] || continue
    case "$(verdict_of "$f")" in BROKEN-UNDECIDED*) ;; BROKEN*) c=$((c + 1)) ;; esac
  done
  echo "$c"
}

# 승격 — 올라가기만 한다. 리뷰 3라운드째·adv 가 1번 깨면 dev·rev 를 opus 로, adv 가 2번 이상 깨면
# 리뷰어가 클린을 거듭 잘못 낸 것이라 adv 까지 — 앞은 opus:high, 뒤는 opus:xhigh.
tier_escalate() {
  local round="$1" broken="$2" target="" why="" before="$M_DEV/$M_REV/$M_ADV"
  [ "$TIER_MODE" = auto ] || return 0
  if [ "$broken" -ge 2 ]; then target="opus:xhigh"; why="adv $broken회 깸"
  elif [ "$broken" -ge 1 ]; then target="opus:high"; why="adv $broken회 깸"
  elif [ "$round" -ge 3 ]; then target="opus:high"; why="리뷰 ${round}라운드째"
  else return 0; fi
  [ -z "$F_DEV" ] && M_DEV=$(tier_max "$M_DEV" "$target")
  [ -z "$F_REV" ] && M_REV=$(tier_max "$M_REV" "$target")
  [ -z "$F_ADV" ] && [ "$broken" -ge 2 ] && M_ADV=$(tier_max "$M_ADV" "$target")
  [ "$before" = "$M_DEV/$M_REV/$M_ADV" ] || tier_note "승격 dev=$M_DEV rev=$M_REV adv=$M_ADV — $why"
}

# dev 캡은 기본 5, adv 캡은 기본 2. 바꾸려면 환경변수로 (0 = 무제한):
#   CODE_LOOP_DEV_CAP=0 CODE_LOOP_ADV_CAP=3 code-loop.sh "요청"
# dev 5 = 클린 도달 run 의 99.8% 가 5라운드 이내였다(1R 293 · 2R 175 · 3R 24 · 4R 7 · 5R 3 · 6R 1).
# 판정이 매 라운드 바뀌는 폭주(21라운드 미수렴)는 정체 정지가 못 잡아 캡이 막는다.
# 루프의 정상 종료는 캡이 아니라 판정이다 — dev 는 리뷰 CLEAN, adv 는 UPHELD.
# adv 는 캡이 있다 — 깰 때마다 dev 재진입·리뷰가 한 벌씩 붙어 무제한이면 비용이 끝없이 쌓인다.
DEV_CAP="${CODE_LOOP_DEV_CAP:-5}"   # 정규 라운드 캡 · 0 = 무제한
ADV_CAP="${CODE_LOOP_ADV_CAP:-2}"   # 적대적 게이트 캡 · 0 = 무제한
ADV_CAP_EXIT=4                      # adv 캡에서 BROKEN 으로 멈춘 run 의 종료 코드 — RESULT 는 있지만 수렴 못 했다
ADV_UNDECIDED_CAP=3                 # BROKEN-UNDECIDED 재스폰 상한 — 회차·캡과 별도로 센다
# 크기 게이트 — 성공 기준이 이 수를 넘으면 spec 이 TOO-LARGE 를 쓴다 · 0 = 상한 없음.
# 판정은 spec 이 쓴 GATE 줄이라 셸은 이 값을 프롬프트·안내 문구에만 쓴다.
CRITERIA_CAP="${CODE_LOOP_CRITERIA_CAP:-3}"
cap_label() { if [ "${1:-0}" -gt 0 ]; then printf '%s' "$1"; else printf '무제한'; fi; }

mkdir -p "$STATE_DIR"

# 개행을 먼저 지운다 — `sed` 는 줄 단위라 개행이 `[^a-z0-9]` 에 걸리지 않고,
# `cut -c1-40` 도 줄마다 따로 40자를 남긴다. 여러 줄 요청을 그대로 넘기면
# 각 줄이 디렉토리명 조각이 되어 `File name too long` 으로 죽는다.
make_slug() {
  local s
  s=$(printf '%s' "$1" | tr '[:space:]' ' ' | tr '[:upper:]' '[:lower:]' \
      | sed 's/[^a-z0-9]\+/-/g; s/^-\+//; s/-\+$//' | cut -c1-40)
  [ -n "$s" ] || s="run"
  printf '%s' "$s"
}

usage() { sed -n '2,30p' "$0" | sed 's/^# \?//'; }

cmd_status() {
  # 토큰·비용은 스텝이 남긴 세션 jsonl 에서 읽는다 — 러너는 `claude -p` 를 띄우고
  # 끝나므로 자기가 쓴 양을 모른다. 집계는 헬퍼에 맡기고, 헬퍼가 없거나 python 이
  # 없으면 목록만 내고 계속한다 (조회가 집계에 종속되면 안 된다).
  local helper py
  helper="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/code-loop-usage.py"
  py=$(command -v python 2>/dev/null || command -v python3 2>/dev/null || true)
  if [ -n "$py" ] && [ -f "$helper" ]; then
    if CLAUDE_HOME="$CLAUDE_HOME" "$py" "$helper"; then return 0; fi
    echo "--- 사용량 집계 실패 — 목록만 낸다" >&2
  fi

  local found=0 d run rounds state
  for d in "$STATE_DIR"/*/; do
    [ -d "$d" ] || continue
    found=1; run=$(basename "$d")
    rounds=$(find "$d" -maxdepth 1 -name 'rev-*.md' 2>/dev/null | wc -l | tr -d ' ')
    if [ ! -f "$d/00-spec.md" ] && spec_declined "$d"; then state="반환"
    elif grep -q '^> \[미수렴\].*adv 캡 도달' "$d/RESULT.md" 2>/dev/null; then state="adv 캡 도달"
    elif [ -f "$d/RESULT.md" ]; then state="완료"; else state="미완"; fi
    printf '%-46s %s  리뷰라운드 %s\n' "$run" "$state" "$rounds"
  done
  if [ "$found" = 1 ]; then
    # 진행 중인 run 을 눈으로 따라갈 방법을 여기서 알려준다 — 백그라운드로 띄우면
    # stdout 이 호출한 쪽으로 가버려서 터미널에는 아무것도 안 뜬다
    printf '\n진행 상황: tail -f %s/{run}/run.log\n' "$STATE_DIR"
  else
    echo "run 없음"
  fi
}

# 스텝 1회 시간 상한(분). 성공 run 들의 스텝 소요(claude 기동 ~ 세션 마지막 기록) 실측 최대치의
# 약 2~2.5배로 잡는다: dev 180 · dev(adv) 100 · spec/adv/rev 100 · merge/result 40.
# 전 스텝 일괄 재정의 = CODE_LOOP_STEP_TIMEOUT_MIN
step_timeout_min() {
  if [ -n "${CODE_LOOP_STEP_TIMEOUT_MIN:-}" ]; then echo "$CODE_LOOP_STEP_TIMEOUT_MIN"; return; fi
  case "$1" in
    *"(adv)")        echo 100 ;;
    dev-*)           echo 180 ;;
    merge-*|result)  echo 40 ;;
    *)               echo 100 ;;
  esac
}

# claude_with_timeout <분> <출력파일> <claude 인자…> — 정의는 lib 1곳 (think-oneshot.sh 와 공유)
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/claude-run.sh"

# 사용량 한도로 멈춘 run 의 종료 코드 (EX_TEMPFAIL) — 백그라운드 스텝의 exit 는 review_round 가 이 값으로 전파한다
LIMIT_EXIT=75
# dev 가 권한 거부를 받고 멈춘 run 의 종료 코드 (EX_NOPERM)
BLOCKED_EXIT=77

# dev 반환에 `BLOCKED:` 줄이 있는가 = 권한 분류기·hook 거부를 받고 멈췄다.
# 재보고·다음 라운드로 넘기면 dev 가 다른 도구로 같은 변경을 우회 적용한다 — 거부는 사람이 판단할 일이라 run 을 멈춘다.
# 반환은 blocked-dev-NN.md 로 옮긴다: dev-NN.md 가 남으면 --resume 이 dev 를 건너뛰고 리뷰로 간다.
dev_blocked() {
  local dir="$1" nn="$2" reason
  reason=$(grep -m1 -E '^BLOCKED:' "$dir/dev-$nn.md" 2>/dev/null) || return 1
  mv -f "$dir/dev-$nn.md" "$dir/blocked-dev-$nn.md"
  printf '# 권한 거부 — 중단\n\n%s\n\n원문: blocked-dev-%s.md\n재개: 권한을 판단한 뒤 code-loop.sh --resume %s\n' \
    "$reason" "$nn" "$(basename "$dir")" > "$dir/BLOCKED.md"
  echo "!!! [dev-$nn] $reason — 우회하지 않고 멈춘다: $dir/BLOCKED.md"
}

# 스텝 1개 = claude -p 1회. 출력 파일이 생겼는지로 성공을 판정한다 — exit 0 은
# 모델이 "못 하겠다"고 말하고 끝난 경우에도 나오므로 성공 신호가 못 된다
# $1 라벨 / $2 모델 / $3 허용 도구(비면 제한 없음) / $4 산출 파일 / $5 프롬프트
run_step() {
  local label="$1" model="${2%%:*}" tools="$3" out="$4" prompt="$5" rc try=0 limit log effort=() deny=()
  [ "$2" = "$model" ] || effort=(--effort "${2#*:}")
  # --allowed-tools 는 자동 허용 목록이지 제한이 아니다 — 금지는 --disallowed-tools 로만 선다.
  # Write 는 남긴다: 리뷰어·adversary 가 결과 파일을 Write 로 쓴다.
  case ",$tools," in
    ,,|*,Edit,*) ;;
    *) deny=(--disallowed-tools Edit,NotebookEdit) ;;
  esac
  limit=$(step_timeout_min "$label")
  while [ "$try" -lt 2 ]; do
    try=$((try + 1))
    echo "--- $(date '+%T') [$label] model=$model${effort[1]:+ effort=${effort[1]}} tools=${tools:-*} try=$try"
    log=$(mktemp)
    cd "$CLAUDE_HOME" || return 1
    # 프롬프트는 stdin 으로 준다. 인자로 주면 두 군데서 깨진다:
    #   (a) 에이전트 정의가 --- 로 시작해서 CLI 가 옵션으로 파싱한다
    #       → error: unknown option '---
    #   (b) --allowed-tools 가 variadic 이라 뒤따르는 프롬프트까지 도구로 먹는다
    #       → Error: Input must be provided ...
    # MCP 서버는 띄우지 않는다 (--strict-mcp-config, --mcp-config 없이 = 서버 0개) — 스텝은
    # --allowed-tools 로 MCP 도구를 못 쓰는데도 MCP 서버 기동 자체가 세션 시작을 지연시킨다.
    # 스킬 목록·자동 메모리도 싣지 않는다 — 스텝은 Skill 호출·메모리 의존이 거의 없고,
    # 메모리 파일은 꺼도 필요하면 경로로 직접 읽힌다. 싣지 않으면 첫 호출 토큰이 크게 준다.
    if [ -n "$tools" ]; then
      printf '%s' "$prompt" | CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 claude_with_timeout "$limit" "$log" -p --model "$model" \
        "${effort[@]}" --strict-mcp-config --disable-slash-commands \
        --allowed-tools "$tools" "${deny[@]}" --permission-mode "$PERM"
    else
      printf '%s' "$prompt" | CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 claude_with_timeout "$limit" "$log" -p --model "$model" \
        "${effort[@]}" --strict-mcp-config --disable-slash-commands \
        --permission-mode "$PERM"
    fi
    rc=${PIPESTATUS[1]}
    # 사용량 한도는 재시도해도 같은 답이고 해제까지 몇 시간이다 — 기다리지 않고 run 을 멈춰 --resume 에 맡긴다.
    # 줄 머리에서만 본다: 모델 답변이 이 문구를 인용한 것(이 러너를 리뷰하는 run)까지 한도로 읽지 않게.
    # 산출 파일은 지운다 — 한도로 끊긴 스텝의 파일은 완결을 보장 못 하는데, 남기면 resume 이 완료로 읽고 건너뛴다
    if grep -qiE "^[^[:alnum:]]*(you'?ve )?hit your (session|weekly|usage) limit" "$log"; then
      local resets
      resets=$(grep -iE 'hit your (session|weekly|usage) limit' "$log" | tail -1 | sed -nE 's/.*[Rr]esets?[[:space:]]+//p')
      sed 's/^/    /' "$log"; rm -f "$log" "$out"
      echo "!!! LIMIT resets=${resets:-미상} — [$label] 재시도하지 않고 멈춘다. 해제 뒤: code-loop.sh --resume $(basename "$(dirname "$out")")"
      exit "$LIMIT_EXIT"
    fi
    sed 's/^/    /' "$log"; rm -f "$log"
    # 124 = 상한 도달(137 = TERM 뒤 60초 안에도 안 끝나 KILL). 결과문서에 TIMEOUT 으로 남긴다.
    # 멈춘 스텝은 다시 돌려도 같은 자리에서 멈출 공산이 커서 재시도하지 않는다
    if [ "$rc" = 124 ] || [ "$rc" = 137 ]; then
      echo "TIMEOUT: [$label] try=$try ${limit}분 초과 (exit=$rc, $(date '+%F %T'))" >> "$(dirname "$out")/TIMEOUT.md"
      if [ -s "$out" ]; then
        echo "--- [$label] TIMEOUT(${limit}분) — 산출 파일은 있어 그대로 쓴다 ($(wc -c < "$out") bytes)"
        return 0
      fi
      echo "!!! [$label] TIMEOUT(${limit}분) — 산출 파일 없음, 재시도하지 않는다"
      return 1
    fi
    if [ -s "$out" ]; then
      echo "--- [$label] ok ($(wc -c < "$out") bytes)"
      return 0
    fi
    if [ "$label" = spec ] && [ "$rc" = 0 ] && spec_declined "$(dirname "$out")"; then
      echo "--- [$label] 반환(착수 불가) — RESULT.md 판정: 미착수"
      return 3
    fi
    echo "--- [$label] 산출 파일 없음: $out (exit=$rc)"
  done
  return 1
}

# spec 이 구현 대신 착수 불가를 반환했는가 — 00-spec.md 없이 RESULT.md 의 판정 줄이 `## 판정: 미착수`.
# 이걸 산출 없음으로 읽으면 spec 을 한 번 더 태우고 "1단계 실패" 로 끝나 정상 반환과 크래시를
# 가를 수 없게 된다.
spec_declined() {
  grep -qE '^[[:space:]#]*판정:[[:space:]]*미착수' "$1/RESULT.md" 2>/dev/null
}

# 결과문서 끝의 기계 판독용 한 줄. 없으면 계약 위반이므로 빈 값을 돌려 fail-closed.
# 표기 인정 범위는 GATE 줄(custom-plugin/taskflow/hooks/lib/code-loop-gate.sh)과 같다 — 앞의 공백·`#`·`>`·`*`, 값 뒤의
# 공백·`*` 허용(`## VERDICT: CLEAN` · `**VERDICT: UPHELD**`). 본문 언급(`- … VERDICT: …`)은 불인정.
verdict_of() {
  grep -hE '^[[:space:]#>*]*VERDICT:' "$1" 2>/dev/null | tail -1 \
    | sed -E 's/^[[:space:]#>*]*VERDICT:[[:space:]*]*//; s/[[:space:]*]+$//'
}

# adversary UPHELD 의 "재현된 이탈:" 값이 "없음" 이 아닌가. 재현까지 한 결함을 성공 기준 밖이라며
# 잔여 의심으로 내리는 강등을 셸이 되돌리는 fail-safe다. 줄이 없으면(구 양식) 손대지 않는다.
has_reproduced_deviation() {
  local value
  value=$(grep -hE '^[[:space:]#>*-]*재현된 이탈:' "$1" 2>/dev/null | tail -1     | sed -E 's/^[[:space:]#>*-]*재현된 이탈:[[:space:]*]*//; s/[[:space:]*.]+$//')
  [ -n "$value" ] && [ "${value#없음}" = "$value" ]
}

# 00-spec.md 의 WORKTREE: 한 줄 — 기계검사가 FILES 상대경로를 풀 기준점
worktree_of() {
  grep -h '^WORKTREE:' "$1" 2>/dev/null | tail -1 | sed 's/^WORKTREE:[[:space:]]*//'
}

# 경로 비교용 정규화 — 요청은 C:/…, spec 은 /c/… 로 적을 수 있다
norm_path() {
  local p="${1%/}"
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$p" 2>/dev/null || printf '%s' "$p"; else printf '%s' "$p"; fi
}

# spec 동안 백그라운드로 돈 vendor ensure 를 기다리고 그 출력을 run.log 에 붙인다.
# ensure 실패 문구는 직렬 경로와 같다
vendor_bg_join() {
  [ -n "${VENDOR_BG_PID:-}" ] || return 0
  local rc=0
  wait "$VENDOR_BG_PID" || rc=$?
  sed 's/^/    /' "$VENDOR_BG_LOG" 2>/dev/null; rm -f "$VENDOR_BG_LOG"
  echo "--- $(date '+%T') [vendor] ensure (bg) 종료 (exit=$rc): $VENDOR_BG_WT"
  [ "$rc" = 0 ] || echo "!!! [vendor] ensure 실패 — vendor 없이 진행한다 (기계검사는 도구가 없으면 skip)"
  VENDOR_BG_PID=""
  return 0
}

# dev-NN.md 의 FILES: 섹션에서 "- {path} — ..." 줄의 경로만 뽑는다
files_of() {
  awk '
    /^FILES:/ { f=1; next }
    f && /^[A-Z][A-Z-]*:/ { exit }
    f && /^- / { line=$0; sub(/^- /,"",line)
                 # 삭제한 파일은 검사할 게 없다 — "(삭제) 경로" 를 경로로 읽으면 "파일 없음" 오류가 난다.
                 if (line ~ /^\((삭제|deleted)\)/) next
                 sub(/ — .*/,"",line); sub(/[[:space:]]*$/,"",line); print line }
  ' "$1"
}

# 에이전트 정의 본문을 프롬프트 앞에 붙인다. 이 프로세스가 곧 그 에이전트다
# (Agent 도구로 spawn 하는 게 아니라 프로세스 자체가 역할을 수행한다)
#
# frontmatter 는 뺀다 — 메타데이터라 역할 수행에 필요 없고, 프롬프트가 --- 로
# 시작하면 CLI 가 옵션으로 파싱한다. 대신 그 안의 tools 는 agent_tools 가 뽑아
# --allowed-tools 로 넘긴다.
step_prompt() {
  printf '%s\n\n===\n\n%s\n' "$(agent_body "$1")" "$2"
}

# 정의 frontmatter 의 tools 줄 → --allowed-tools 인자 (콤마 구분, 공백 제거)
#
# 정의의 도구 목록은 Agent 도구로 spawn 할 때만 자동 적용된다. claude -p 에서 이 인자는
# 자동 허용 목록일 뿐 제한이 아니다 — 리뷰어가 Write 를 쓴 실측이 있다(FEAT-009-03 rev-03).
# 리뷰어·adversary 의 코드 수정 금지는 run_step 의 --disallowed-tools 가 세운다.
agent_tools() {
  awk '/^---$/{n++; next} n==1 && /^tools:/{
         sub(/^tools:[[:space:]]*/, ""); gsub(/[[:space:]]/, ""); print; exit }' "$1"
}

# frontmatter 를 뺀 본문
agent_body() {
  awk '/^---$/{n++; next} n>=2' "$1"
}

# 개발자 반환의 한 절(REBUTTED·DEFERRED)에 주어진 등급의 항목(- [등급] …)이 있는가.
# 필드 자체는 매 라운드 "REBUTTED: 없음" 으로 들어오므로 단어만 보면 전 라운드가 걸린다.
dev_section_has() {
  awk -v section="$2" -v grades="$3" '
    $0 ~ "^[#*[:space:]]*" section "([[:space:]:*]|$)" { in_section = 1; next }
    /^[#*[:space:]]*(FIXED|REBUTTED|DEFERRED|NOTES|FILES|TESTS|BASELINE|WHY|CRITERIA)([[:space:]:*]|$)/ { in_section = 0 }
    in_section && $0 ~ "^[[:space:]]*[-*][[:space:]]*[*]*[[](" grades ")[]]" { found = 1 }
    END { exit !found }' "$1" 2>/dev/null
}

# 두 리뷰어 판정을 셸이 결정적으로 합쳐 rev-NN.md 를 쓴다. 판단이 필요한 라운드면 1 을
# 돌려 LLM 합본으로 넘긴다 — ① 개발자가 REBUTTED 로 반박했다(수용·기각 판정 필요)
# ①' 개발자가 Critical~Medium 을 DEFERRED 로 넘겼다(리뷰어가 CLEAN 이어도 미해결)
# ② 리뷰어 문서가 반환 양식을 벗어났다(VERDICT 가 CLEAN/FINDINGS 가 아니거나, CLEAN 인데
# Critical~Medium 지적이 있거나, FINDINGS 인데 지적 줄이 하나도 안 읽힌다).
# 중복 지적은 합치지 않는다 — 원문 그대로 두 목록을 싣고 개발자가 한 번에 고친다.
merge_reviews_shell() {
  local dir="$1" nn="$2" role f v lines blockers body="" c=0 h=0 m=0
  dev_section_has "$dir/dev-$nn.md" REBUTTED 'Critical|High|Medium|Low' && return 1
  dev_section_has "$dir/dev-$nn.md" DEFERRED 'Critical|High|Medium' && return 1
  for role in correctness design; do
    f="$dir/rev-$nn-$role.md"
    v=$(verdict_of "$f"); v="${v%% *}"
    lines=$(grep -E '^[[:space:]]*[-*][[:space:]]*\**\[(Critical|High|Medium|Low)\]' "$f")
    blockers=$(printf '%s\n' "$lines" | grep -cE '\[(Critical|High|Medium)\]')
    case "$v" in
      CLEAN) [ "$blockers" -eq 0 ] || return 1 ;;
      FINDINGS) [ -n "$lines" ] || return 1 ;;
      *) return 1 ;;
    esac
    c=$((c + $(printf '%s\n' "$lines" | grep -c '\[Critical\]')))
    h=$((h + $(printf '%s\n' "$lines" | grep -c '\[High\]')))
    m=$((m + $(printf '%s\n' "$lines" | grep -c '\[Medium\]')))
    body+="
## $role — $v
${lines:-지적 없음}
"
  done
  {
    echo "# rev-$nn 합본 (셸)"
    echo
    echo "> 반박·양식 이탈이 없어 셸이 합쳤다. 근거·재현은 원문: rev-$nn-correctness.md · rev-$nn-design.md"
    echo "$body"
    if [ $((c + h + m)) -eq 0 ]; then echo "VERDICT: CLEAN"; else echo "VERDICT: FINDINGS C=$c H=$h M=$m"; fi
  } > "$dir/rev-$nn.md"
}

# 리뷰 1라운드 = 콜드 리뷰어 2인 병렬 + 합본. rev-NN.md 와 그 안의 VERDICT 줄을 남긴다.
#
# **dev-loop 와 adv-loop(BROKEN 재진입) 양쪽이 이 함수를 쓴다.** adversary 는 깨는
# 역할이지 판정 역할이 아니라서, 그것이 BROKEN 을 내고 개발자가 고친 변경도 반드시
# 이 라운드를 거쳐야 한다 — 안 거치면 무검증 변경이 클린을 달 수 있는 통로가 열린다
# (code-loop.md 는 "뺄 수 없다" 고 명시한다).
#
# $1 결과문서 디렉토리 / $2 라운드 번호(2자리) / $3 라운드 번호(정수) / $4 공통 프롬프트
# $5 adv — adversary BROKEN 수정분 라운드 (무변경 리뷰 생략을 하지 않는다)
review_round() {
  local dir="$1" nn="$2" n="$3" common="$4" origin="${5:-}"
  [ -s "$dir/rev-$nn.md" ] && return 0

  # 직전 라운드가 CLEAN 이고 이번 dev 가 worktree 를 한 줄도 바꾸지 않았으면 리뷰어 2인을 다시 부르지 않는다 —
  # 같은 코드에 같은 판정이 나온다. 직전 CLEAN 뒤에 라운드가 열리는 건 셸 회귀 red 때뿐이라, 그 red 는
  # 이번 라운드 regression_gate 가 다시 잡는다. 직전이 FINDINGS 면 무변경 반박을 판정해야 하므로 생략하지 않는다
  if [ "$n" -gt 1 ] && [ "$origin" != adv ]; then
    local pn psha csha
    pn=$(printf '%02d' $((n - 1)))
    psha=$(cat "$dir/wt-$pn.sha" 2>/dev/null); csha=$(cat "$dir/wt-$nn.sha" 2>/dev/null)
    case "$(verdict_of "$dir/rev-$pn.md")" in
      CLEAN*)
        if [ -n "$psha" ] && [ "$psha" = "$csha" ]; then
          { echo "# 라운드 $nn 리뷰 — 셸 재사용"; echo
            echo "worktree 지문이 라운드 $pn 과 같고(wt-$pn.sha = wt-$nn.sha) 라운드 $pn 판정이 CLEAN 이다."
            echo "같은 코드라 리뷰어를 다시 부르지 않았다. 근거 판정: $dir/rev-$pn.md"; echo
            echo "VERDICT: CLEAN"; } > "$dir/rev-$nn.md"
          echo "--- [rev-$nn] worktree 무변경·직전 CLEAN — 리뷰 생략 (rev-$pn 재사용)"
          return 0
        fi ;;
    esac
  fi

  local hist=""
  [ "$n" -gt 1 ] && hist="라운드 이력: $dir/rev-*.md — 이미 닫힌 판정을 다시 열지 않는다."
  local scope_note="" outside
  outside=$(scope_violations "$dir")
  if [ -n "$outside" ]; then
    { echo "# spec SCOPE_FILES 밖 변경 (라운드 $nn)"; echo; printf '%s\n' "$outside" | sed 's/^/- /'; } > "$dir/scope-$nn.md"
    echo "--- [scope-$nn] SCOPE_FILES 밖 변경 $(printf '%s\n' "$outside" | grep -c .)건"
    scope_note="spec SCOPE_FILES 밖에서 바뀐 파일이 있다: $dir/scope-$nn.md — 비목표를 넘었는지 판정한다."
  fi
  local rev_body="$common

너는 이 라운드의 콜드 리뷰어다. $dir/00-spec.md (대조 기준) 와 $dir/dev-$nn.md
(이번 변경 + BASELINE) 를 읽고, worktree 의 diff 를 실제로 돌려 판정한다.
셸 변이 검증 결과가 있으면 $dir/mut-$nn.md 도 읽는다 — GREEN 으로 남은 변이는 판별력 없는 테스트다.
「판정 무효」 변이는 판별력 미검증이다 — 통과 근거로 세지 않는다.
$scope_note
$hist"

  run_step "rev-$nn-correctness" "$M_REV" "$(agent_tools "$AGENT_DIR/reviewer-correctness.md")" \
    "$dir/rev-$nn-correctness.md" \
    "$(step_prompt "$AGENT_DIR/reviewer-correctness.md" \
       "$rev_body
판정 결과를 $dir/rev-$nn-correctness.md 에 쓴다.")" &
  local p1=$!
  run_step "rev-$nn-design" "$M_REV" "$(agent_tools "$AGENT_DIR/reviewer-design.md")" \
    "$dir/rev-$nn-design.md" \
    "$(step_prompt "$AGENT_DIR/reviewer-design.md" \
       "$rev_body
판정 결과를 $dir/rev-$nn-design.md 에 쓴다.")" &
  local p2=$!
  wait $p1; local r1=$?
  wait $p2; local r2=$?
  if [ $r1 -eq "$LIMIT_EXIT" ] || [ $r2 -eq "$LIMIT_EXIT" ]; then exit "$LIMIT_EXIT"; fi
  if [ $r1 -ne 0 ] || [ $r2 -ne 0 ]; then
    echo "!!! 리뷰어 실패 (correctness=$r1 design=$r2) — 중단"
    return 1
  fi

  # 리뷰어가 인용한 테스트 수치를 셸이 직접 재실행해 대조 — dev측 verify_gate 와 대칭
  verify_rev_gate "$dir" "$nn" "$common" || return 1

  # 판단이 필요 없는 라운드는 셸이 합친다 — 합본 스텝(LLM)은 run 시간의 7% 였다
  if merge_reviews_shell "$dir" "$nn"; then
    echo "--- [merge-$nn] 셸 합본 ($(verdict_of "$dir/rev-$nn.md"))"
    return 0
  fi

  # 합본 + 반박 판정 — code.md 가 "본체" 에 맡긴 일이고, 그 본체도 여기선 단발이다
  local merge_body="$common

두 리뷰어 판정을 합쳐 $dir/rev-$nn.md 를 쓴다.
  입력: $dir/rev-$nn-correctness.md · $dir/rev-$nn-design.md · $dir/dev-$nn.md · $dir/00-spec.md
  합본 규칙 SSOT = $CLAUDE_HOME/custom-plugin/taskflow/references/review-contract.md 의 코드 축 절
  REBUTTED 가 있으면 $CLAUDE_HOME/custom-plugin/taskflow/references/review-contract.md 의 반박 판정 절에 있는 근거 3종을 직접 확인해
  수용·기각을 판정하고, 수용분은 REBUTTED-ACCEPTED 로 표시한다 (다음 라운드 재개봉 차단).
  BASELINE 전·후 명령이 다르거나 없으면 그 사실을 적는다 (관측 실패 — 라운드로 세지 않는다).
마지막 줄에 기계 판독용으로 정확히 한 줄:
  VERDICT: CLEAN                      (Critical·High·Medium 모두 0)
  VERDICT: FINDINGS C=n H=n M=n       (하나라도 잔존)"
  if ! run_step "merge-$nn" "$M_SUM" "" "$dir/rev-$nn.md" "$merge_body"; then
    echo "!!! 합본 실패 — 중단"
    return 1
  fi
  return 0
}

# phpstan 에러 중 이번 diff 가 건드린 줄에 있는 것만 낸다 (raw 형식 `경로:줄:메시지`).
# 파일 전체를 판정하면 HEAD 에 이미 있던 에러까지 dev 탓이 된다 — 무관한 기존 에러 1건이
# 매 라운드 불일치를 내 재보고 한도를 다 쓰고, dev 가 그걸 없애려 범위 밖 코드를 고치는
# 사고로 이어질 수 있다. 추적 안 된 새 파일은 전 줄이 변경이다.
# 변경 줄이 아닌 곳에 생긴 파급 에러는 놓친다 — 그건 리뷰어가 diff 를 돌려 잡는 몫이다.
phpstan_new_errors() {
  local root="$1" rel="$2" out="$3" changed
  if ! git -C "$root" ls-files --error-unmatch -- "$rel" >/dev/null 2>&1; then
    printf '%s\n' "$out" | grep -E '\.php:[0-9]+:'
    return 0
  fi
  changed=$(git -C "$root" diff -U0 HEAD -- "$rel" | sed -nE 's/^@@ -[0-9,]+ \+([0-9]+)(,([0-9]+))? @@.*/\1 \3/p')
  printf '%s\n' "$out" | grep -E '\.php:[0-9]+:' | while IFS= read -r line; do
    local n start len
    n=$(printf '%s' "$line" | sed -nE 's/^.*\.php:([0-9]+):.*$/\1/p')
    [ -n "$n" ] || continue
    while read -r start len; do
      [ -n "$start" ] || continue
      len="${len:-1}"; [ "$len" -eq 0 ] && len=1
      if [ "$n" -ge "$start" ] && [ "$n" -lt $((start + len)) ]; then printf '%s\n' "$line"; break; fi
    done <<< "$changed"
  done
}

# phpstan.neon(.dist) 의 parameters.paths 목록 (worktree 루트 상대). 파일을 인자로 넘기면 phpstan 은 paths 밖
# 파일도 분석해 부트스트랩이 닿지 않는 클래스까지 에러로 낸다 — paths 밖은 이 레포가 phpstan 을 적용하는 범위가 아니다.
# excludePaths 는 여기서 읽지 않는다(phpstan 의 'No files found' 로 판정 — verify_mechanical).
# 레포의 phpstan 설정 파일 이름(루트 상대) — phpstan 이 자동으로 찾는 순서 그대로. 없으면 빈 출력·rc 1.
# 설정 유무 판정은 이 함수 하나로 한다(paths 읽기·CI4 임시 설정·정착 전 점검이 같은 목록을 쓴다)
phpstan_repo_neon() {
  local n
  for n in phpstan.neon phpstan.neon.dist phpstan.dist.neon; do
    [ -f "$1/$n" ] && { printf '%s
' "$n"; return 0; }
  done
  return 1
}

phpstan_paths() {
  local neon
  neon=$(phpstan_repo_neon "$1") || return 0
  neon="$1/$neon"
  awk '
    /^[[:space:]]*paths:[[:space:]]*$/ { match($0, /^[[:space:]]*/); indent = RLENGTH; on = 1; next }
    on && /^[[:space:]]*(#.*)?$/ { next }
    on {
      match($0, /^[[:space:]]*/)
      if (RLENGTH <= indent || $0 !~ /^[[:space:]]*- /) exit
      p = $0; sub(/^[[:space:]]*-[[:space:]]*/, "", p); sub(/[[:space:]]+#.*$/, "", p); gsub(/["\047]/, "", p)
      sub(/^%currentWorkingDirectory%\//, "", p); sub(/^\.\//, "", p); sub(/\/+$/, "", p)
      print p
    }' "$neon"
}

# paths 를 못 읽으면(neon 없음·목록 없음) 제한하지 않는다 — 제한은 설정이 있을 때만
in_phpstan_paths() {
  local p paths
  paths=$(phpstan_paths "$1")
  [ -n "$paths" ] || return 0
  while IFS= read -r p; do
    case "$2" in "$p"|"$p"/*) return 0 ;; esac
    [ "$p" = . ] && return 0
  done <<< "$paths"
  return 1
}

# 레포에 phpstan 설정이 없는 CI4 레포용 임시 설정. 설정 없이 돌리면 CI4 전역 함수(lang·config·service…)가
# function.notFound 로 잡혀 dev 반환과 늘 어긋난다. 레포 설정이 있으면(athena) 아무것도 하지 않는다 — 그 설정이 정본이다.
# system/Common.php 만 실행(bootstrapFiles)하고, 헬퍼·app/Common.php 는 실행 없이 정의만 읽는다(scan*) — app/Common.php 는
# timezone assert·define 같은 부작용이 있다. level 은 설정 없이 돌 때와 같은 0 이다(설정 파일이 있으면 level 이 필수).
# $1 worktree 루트 / $2 neon 을 쓸 디렉토리. 쓸 게 없으면 아무것도 출력하지 않는다. 출력 = neon 경로(-c 인자).
phpstan_ci4_neon() {
  local root="$1" out="$2/phpstan-ci4.neon" rootm d
  phpstan_repo_neon "$root" >/dev/null && return 0
  [ -f "$root/vendor/codeigniter4/framework/system/Common.php" ] || return 0
  rootm="$root"; command -v cygpath >/dev/null 2>&1 && rootm=$(cygpath -m "$root")
  {
    printf 'parameters:\n\tlevel: 0\n\tbootstrapFiles:\n\t\t- "%s/vendor/codeigniter4/framework/system/Common.php"\n' "$rootm"
    printf '\tscanDirectories:\n\t\t- "%s/vendor/codeigniter4/framework/system/Helpers"\n' "$rootm"
    for d in app/Helpers; do if [ -d "$root/$d" ]; then printf '\t\t- "%s/%s"\n' "$rootm" "$d"; fi; done
    if [ -f "$root/app/Common.php" ]; then printf '\tscanFiles:\n\t\t- "%s/app/Common.php"\n' "$rootm"; fi
  } > "$out" || return 0
  command -v cygpath >/dev/null 2>&1 && out=$(cygpath -m "$out")
  printf '%s\n' "$out"
}

# dev-$nn.md 의 FILES: 목록에 php -l/php-cs-fixer/phpstan 을 셸이 직접 재실행한다.
# step-developer.md §"반환 전 기계 검사"와 같은 3종 — 자기신고가 아니라 셸이 판정한다.
# WORKTREE: 줄이 없거나(구버전 spec) 도구가 레포에 없으면 조용히 건너뛴다.
verify_mechanical() {
  local dir="$1" nn="$2" root fail=0 f abspath out
  root=$(worktree_of "$dir/00-spec.md")
  if [ -z "$root" ]; then
    echo "--- [dev-$nn] WORKTREE: 줄 없음 — 기계검사 skip"
    return 0
  fi
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    case "$f" in *.php) ;; *) continue ;; esac
    abspath="$root/$f"
    [ -f "$abspath" ] || abspath="$f"
    if [ ! -f "$abspath" ]; then
      echo "!!! [dev-$nn] 기계검사: 파일 없음 — $f"
      fail=1
      continue
    fi
    if command -v php >/dev/null 2>&1; then
      if ! out=$(php -l "$abspath" 2>&1); then
        echo "!!! [dev-$nn] 기계검사 불일치 — php -l 실패: $f"
        printf '%s\n' "$out" | sed 's/^/    /'
        fail=1
      fi
    fi
    local csfixer_bin=""
    if [ -x "$root/vendor/bin/php-cs-fixer" ]; then
      csfixer_bin="$root/vendor/bin/php-cs-fixer"
    elif command -v php-cs-fixer >/dev/null 2>&1; then
      csfixer_bin="php-cs-fixer"
    fi
    if [ -n "$csfixer_bin" ]; then
      if ! out=$(cd "$root" && "$csfixer_bin" fix --dry-run --diff "$abspath" 2>&1); then
        echo "!!! [dev-$nn] 기계검사 불일치 — php-cs-fixer: $f"
        printf '%s\n' "$out" | sed 's/^/    /'
        fail=1
      fi
    fi
    local phpstan_bin=""
    if [ -x "$root/vendor/bin/phpstan" ]; then
      phpstan_bin="$root/vendor/bin/phpstan"
    elif command -v phpstan >/dev/null 2>&1; then
      phpstan_bin="phpstan"
    fi
    # 테스트 파일은 phpstan 에서 뺀다 — 같은 파일에 정의한 스텁 클래스를 못 찾아
    # class.notFound 가 쏟아질 수 있다. 도구 적용 범위 문제지 코드 결함이 아니다.
    # php -l·php-cs-fixer 는 그대로 돈다.
    case "$f" in tests/*|*/tests/*) phpstan_bin="" ;; esac
    if [ -n "$phpstan_bin" ] && ! in_phpstan_paths "$root" "${abspath#"$root"/}"; then
      echo "--- [dev-$nn] phpstan skip(phpstan.neon paths 밖): $f"
      phpstan_bin=""
    fi
    if [ -n "$phpstan_bin" ]; then
      # worktree 밖(러너 cwd)에서 돌리면 그 자리의 config(또는 config 없음)를 주워 무관한
      # 클래스까지 "unknown class" 로 뜬다 — 반드시 worktree 루트에서, 그 worktree 자신의
      # phpstan 로 돈다.
      local ci4neon; local -a cfg=()
      ci4neon=$(phpstan_ci4_neon "$root" "$dir"); [ -n "$ci4neon" ] && cfg=(-c "$ci4neon")
      if ! out=$(cd "$root" && "$phpstan_bin" analyse "${cfg[@]}" --no-progress --error-format=raw "$abspath" 2>&1); then
        local fresh
        if printf '%s\n' "$out" | grep -q 'No files found to analyse' \
           && ! printf '%s\n' "$out" | grep -qE '\.php:[0-9]+:'; then
          # 넘긴 파일이 phpstan.neon 의 excludePaths 안이다(app/Views 등). 제외 판정은 phpstan 자신에게
          # 맡긴다 — 러너가 neon 을 따로 읽으면 설정 해석이 두 벌이 되어 어긋날 때 반대로 오판한다.
          # 불일치로 치면 view 만 바꾼 run 도 재보고 횟수를 헛되이 소진한다.
          echo "--- [dev-$nn] phpstan skip(excludePaths): $f"
        elif ! printf '%s\n' "$out" | grep -qE '\.php:[0-9]+:'; then
          # 에러 줄이 없는 실패 = 도구 자체 오류(설정·메모리). 걸러낼 기준이 없으니 그대로 불일치다
          echo "!!! [dev-$nn] 기계검사 불일치 — phpstan 실행 실패: $f"
          printf '%s\n' "$out" | sed 's/^/    /'
          fail=1
        elif fresh=$(phpstan_new_errors "$root" "$f" "$out") && [ -n "$fresh" ]; then
          echo "!!! [dev-$nn] 기계검사 불일치 — phpstan (변경 줄): $f"
          printf '%s\n' "$fresh" | sed 's/^/    /'
          fail=1
        else
          echo "--- [dev-$nn] phpstan: $f — 에러는 전부 변경 밖 줄(기존 코드), 불일치 아님"
        fi
      fi
    fi
  done < <(files_of "$dir/dev-$nn.md")
  return "$fail"
}

# 재실행 대상은 phpunit·pytest 실행 명령뿐이다. 리뷰어가 백틱에 경로만 적거나(`tests/unit/Filters/` →
# OK (387 tests…)) 옵션 조각을 적으면 그 토큰을 eval 해 "매치 없음" 불일치가 날 수 있다.
# 임의 토큰 eval 의 부작용면도 여기서 닫는다.
# 생략 표기(`…`·`...`)가 든 명령도 거른다 — 리뷰어가 줄여 쓴 `--filter '...'` 를 그대로 돌리면 필터가 전 테스트에
# 매치해 스위트 전체(17분)가 돈다.
# 작은따옴표 구간 안은 셸이 아무것도 해석하지 않으므로 메타문자 검사에서 뺀다 (`--filter 'A|B'`).
# 큰따옴표 구간 안의 `;&|<>` 도 셸에겐 글자라 뺀다 (`--filter "A|B"`) — `$(`·백틱은 살아 있어 계속 검사한다.
# 따옴표 판정은 셸과 같은 상태기계로 한다 —
# 정규식으로 '...' 만 지우면 `\'`·`"'"` 처럼 셸은 따옴표로 안 보는 자리를 구간으로 오인해 `;` 를 숨긴다.
# 닫히지 않은 따옴표와 `$'…'`(ANSI-C — 안의 `\'` 가 이스케이프라 이 상태기계가 구간을 오인한다)는 거부한다.
# 라운드마다 백틱 토큰 수십 개가 여기를 지나므로 프로세스를 아낀다 —
# 따옴표·백슬래시가 없으면 셸 패턴으로 끝내고, 그 외에만 awk 상태기계 1회.
PHPUNIT_PREFIX_RE='^([^ ]*php(\.exe)? +)?[^ ]*vendor/bin/phpunit( |$)'
PYTEST_PREFIX_RE='^[^ ]*python[0-9.]*(\.exe)?( +-[A-Za-z]+)* +-m +pytest( |$)'
safe_cmd_with_prefix() {
  local cmd="$1" re="$2"
  case "$cmd" in *'…'*|*'...'*) return 1 ;; esac
  case "$cmd" in
    *[\'\"\\]*) ;;
    *) case "$cmd" in *[\;\&\|\>\<\`]*|*'$('*) return 1 ;; esac
       printf '%s' "$cmd" | grep -qE "$re"
       return ;;
  esac
  printf '%s' "$cmd" | PREFIX_RE="$re" awk '
    { s = s (NR > 1 ? "\n" : "") $0 }
    END {
      n = length(s); bare = ""; sq = 0; dq = 0
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (sq) { if (c == "\047") sq = 0; continue }
        if (c == "\\") { bare = bare substr(s, i, 2); i++; continue }
        if (c == "$" && !dq && substr(s, i + 1, 1) == "\047") exit 1
        if (c == "\047" && !dq) { sq = 1; continue }
        if (c == "\"") dq = !dq
        if (dq && c ~ /[;&|<>]/) continue
        bare = bare c
      }
      if (sq || dq || bare ~ /[;&|><`]/ || index(bare, "$(")) exit 1
      if (s !~ ENVIRON["PREFIX_RE"]) exit 1
    }'
}
# phpunit 이 아니면 fork 없이 거른다
is_phpunit_cmd() {
  case "$1" in *'vendor/bin/phpunit'*) ;; *) return 1 ;; esac
  safe_cmd_with_prefix "$1" "$PHPUNIT_PREFIX_RE"
}
# 변이 검증 전용 — 수치 재검증(verify_baseline_counts·리뷰어 인용)은 phpunit 요약 형식만 읽는다
is_pytest_cmd() {
  case "$1" in *pytest*) ;; *) return 1 ;; esac
  safe_cmd_with_prefix "$1" "$PYTEST_PREFIX_RE"
}

# phpunit 요약에서 테스트·assertion 수를 뽑아 "N tests, M assertions" 한 형식으로 낸다. OK 요약은
# `OK (N tests, M assertions)`, 실패·skip 요약은 `Tests: N, Assertions: M, …` 라 둘 다 읽어야 한다 —
# 뒤쪽을 못 읽으면 기존 fail 이 있는 테스트를 BASELINE 으로 쓴 run 이 "매치 없음" 불일치로 재보고를 소진한다.
phpunit_counts() {
  printf '%s' "$1" | grep -oE '[0-9]+ tests?, *[0-9]+ assertions?|Tests: *[0-9]+, *Assertions: *[0-9]+' | head -1 \
    | sed -E 's/^([0-9]+) tests?, *([0-9]+) assertions?$/\1 tests, \2 assertions/;
              s/^Tests: *([0-9]+), *Assertions: *([0-9]+)$/\1 tests, \2 assertions/'
}

# BASELINE 의 "$ {명령}" 을 재실행해 "N tests, M assertions" 주장과 대조한다.
# phpunit 표준 형식일 때만 자동판정한다 — BASELINE 이 diff/git status 같은 산문형도 흔해,
# 그 형태까지 일반화하면 오탐이 는다. 그 외 형태는 이 함수가 손대지 않고 재실행도 하지
# 않는다 (일반 명령 eval 은 phpunit 형식이 잡힐 때만 — 범위를 넓히면 임의 명령 재실행의
# 부작용면이 같이 넓어진다).
verify_baseline_counts() {
  local dir="$1" nn="$2" root fail=0 cmd claim actual claim_n actual_n
  root=$(worktree_of "$dir/00-spec.md")
  while IFS= read -r cmd; do
    [ -n "$cmd" ] || continue
    # 명령 뒤 "  (주석)" 은 bash 에선 구문 오류라 떼도 의미가 같다 — 떼고 돌린다
    cmd=$(printf '%s' "$cmd" | sed -E 's/[[:space:]]{2,}\(.*\)$//')
    claim=$(awk -v c="$cmd" '
      index($0, "$ " c) { found=1; next }
      found && /후[[:space:]]*[(:]/ { print; exit }
    ' "$dir/dev-$nn.md")
    case "$claim" in
      *tests*assertions*|*Tests:*Assertions:*) ;;
      *) continue ;;
    esac
    claim_n=$(phpunit_counts "$claim")
    [ -n "$claim_n" ] || continue
    # 자리표시는 재실행하지 않고 바로 불일치 — 셸이 글자 그대로 eval 하면 "매치 없음" 재보고만 반복된다
    # (ISS-1155 R1). `…`·`...` 도 is_phpunit_cmd 거부로 조용히 통과하던 것을 여기로 모은다.
    # 정규식 수량자 {2}·{1,3} 은 공백·비ASCII 가 없어 걸리지 않는다.
    if printf '%s' "$cmd" | LC_ALL=C grep -qE '…|\.\.\.|\{[^}]*([[:space:]]|[^ -~])[^}]*\}|<[^>]*([[:space:]]|[^ -~])[^>]*>'; then
      echo "!!! [dev-$nn] 기계검사 불일치 — BASELINE \`\$ \` 줄이 실행 가능한 명령이 아니다(자리표시)"
      echo "    명령: $cmd"
      echo "    셸은 이 줄을 글자 그대로 재실행한다. 명령 전문을 적는다(spec REGRESSION 과 같으면 그 줄을 복사)."
      fail=1
      continue
    fi
    is_phpunit_cmd "$cmd" || continue
    if [ -n "$root" ]; then
      actual=$(cd "$root" 2>/dev/null && eval "$cmd" 2>&1)
    else
      actual=$(eval "$cmd" 2>&1)
    fi
    actual_n=$(phpunit_counts "$actual")
    if [ "$claim_n" != "$actual_n" ]; then
      echo "!!! [dev-$nn] 기계검사 불일치 — BASELINE 주장 vs 재실행 다름"
      echo "    명령: $cmd"
      echo "    주장(후): $claim_n"
      echo "    실측: ${actual_n:-매치 없음}"
      fail=1
    fi
  done < <(awk '/^BASELINE:/{b=1; next} b && /^[A-Z][A-Z-]*:/{exit} b && /^[[:space:]]*\$ /{sub(/^[[:space:]]*\$ /,""); print}' "$dir/dev-$nn.md")
  return "$fail"
}

# 00-spec.md 성공 기준마다 dev-$nn.md CRITERIA 에 증거 줄이 있는지 본다.
# "성공 기준을 실행하지 않은 채 반환"(Skipped 를 통과로 읽음 · 변이 판별력 미시도 · spec 이
# 지정한 대조 생략)은 개발자가 NOTES 에 스스로 "실행하지 못했다" 고 적어도 그대로 리뷰
# 라운드를 태울 수 있다. 증거가 참인지는 리뷰어가 재실행해 판정한다 — 여기선 기준마다
# 줄이 있고 안 했다고 자백하지 않았는지만 본다. CRITERIA: 줄이 없는 spec(구버전)은 건너뛴다.
CRITERIA_UNDONE_RE='미실행|실행하지 (못|않)|실행 못|못 돌|돌리지 (못|않)|진행하지 (못|않)|미시도|시도하지 않|미확인|확인 못|못했|포기|넘어갔|빼먹|생략|TODO'
# 자백 판정은 인용 밖 글자에만 한다 — 증거 줄이 단언 실패 메시지(「…찾지 못했다」)나 명령·출력
# 조각을 인용하면 그 안의 「못했」 이 자백으로 오탐된다. 백틱·큰따옴표·「」『』“”‘’ 짝 안을 지운다.
# ASCII 작은따옴표는 영숫자 바로 뒤가 아닐 때만 여는 따옴표로 본다 — 영문 축약(didn't)의 ' 가
# 짝을 열어 뒤따르는 자백까지 지우지 않게 한다.
# 「」 같은 멀티바이트 괄호는 UTF-8 로캘이어야 문자 단위로 잡힌다(기본 C 로캘이면 바이트 단위라 안 지워진다).
criteria_unquoted() {
  printf '%s' "$1" | LC_ALL=C.UTF-8 sed -E 's/`[^`]*`//g; s/"[^"]*"//g; s/「[^」]*」//g; s/『[^』]*』//g; s/“[^”]*”//g; s/‘[^’]*’//g'"; s/(^|[^A-Za-z0-9])'[^']*'/\\1/g"
}
verify_criteria() {
  local dir="$1" nn="$2" want i line fail=0 section
  want=$(sed -nE 's/^[[:space:]#>*]*CRITERIA:[[:space:]*]*([0-9]+)[[:space:]*]*$/\1/p' "$dir/00-spec.md" 2>/dev/null | tail -1)
  [ -n "$want" ] || return 0
  # 섹션 제목은 `CRITERIA:` 와 `## CRITERIA` 가 섞여 온다 — 둘 다 받고, 다음 필드 제목
  # (어느 형식이든)에서 끊는다.
  section=$(awk '/^[[:space:]#>*]*CRITERIA[[:space:]*]*:?[[:space:]*]*$/{b=1; next}
                 b && (/^[A-Z][A-Z-]*:/ || /^#+[[:space:]]/){exit} b' "$dir/dev-$nn.md")
  for i in $(seq 1 "$want"); do
    line=$(printf '%s\n' "$section" | grep -E "^[[:space:]*-]*\(?$i[).:][[:space:]]*[^[:space:]]" | head -1)
    if [ -z "$line" ]; then
      echo "!!! [dev-$nn] 성공 기준 $i/$want — CRITERIA 에 증거 줄 없음"
      fail=1
    elif criteria_unquoted "$line" | grep -qE "$CRITERIA_UNDONE_RE"; then
      echo "!!! [dev-$nn] 성공 기준 $i/$want — 실행하지 않았다고 적혀 있음"
      echo "    $line"
      fail=1
    fi
  done
  return "$fail"
}

# 성공 기준의 "변이 시 red" 를 셸이 실 소스 변이로 직접 확인한다 — 변이를 흉내 내는
# 테스트(항상 참)로 red 요구를 자기신고만으로 "충족"하는 경로를 막는다.
#
# 변이는 dev worktree 가 아니라 일회용 스크래치 worktree 에 가한다. 원복 실패가 구조적으로
# 없다(통째로 지운다). 스크래치 = HEAD + dev 의 diff(add -N 포함) + untracked 파일 + vendor-pool
# 하드링크 — junction 이 아니라서 --force 제거가 원본 vendor 를 지우지 않는다(vendor-pool.sh 머리말).
#
# 판정은 대조군이 있을 때만 한다: 변이 없이 같은 명령이 green 이어야 한다. green 이 아니면
# (환경 누락 등) red 가 변이 때문인지 가를 수 없어 판정 무효로 적고 dev 를 탓하지 않는다.
#
#   MUTATIONS: {n}                                          (00-spec.md — 변이 기준 개수)
#   MUTATION: {파일} | {원문 조각} ==> {변이 조각} | {phpunit·pytest 명령}   (spec 또는 dev-NN.md)
# MUTATION 줄 분리 → file · from · to · cmd. 명령은 첫 "| {phpunit·pytest 접두}" 부터 끝까지다 — 마지막 `|` 로
# 자르면 `--filter 'A|B'` 가 `B'` 로 잘린다. file·from·to 는 그 앞부분에서만 읽어 조각 안의 `|` 도 견딘다.
# 접두가 안 보이면 cmd 는 비어 "해석 불가" 로 간다.
mutation_split() {
  local sep=$'\x01' split head
  split=$(printf '%s' "$1" | sed -E "s#[[:space:]]*\|[[:space:]]*(([^ ]*php(\.exe)? +)?[^ ]*vendor/bin/phpunit( |\$)|[^ ]*python[0-9.]*(\.exe)?( +-[A-Za-z]+)* +-m +pytest( |\$))#${sep}\1#")
  case "$split" in
    *"$sep"*) head="${split%%"$sep"*}"; cmd="${split#*"$sep"}" ;;
    *) head="$1"; cmd="" ;;
  esac
  file=$(printf '%s' "$head" | sed -E 's/[[:space:]]*\|.*$//')
  from=$(printf '%s' "$head" | sed -E 's/^[^|]*\|[[:space:]]*//; s/[[:space:]]*==>.*$//')
  to=$(printf '%s' "$head" | sed -E 's/^[^|]*\|[[:space:]]*//; s/^.*==>[[:space:]]*//')
}

# 변이 조각이 코드가 아니라 괄호 설명문인가 — `==> (삭제)` 를 리터럴로 치환하면 문법이 깨져 crash(판정 무효)로
# 재보고 1왕복을 쓴다(run ISS-1067). 실행 전에 해석 불가로 돌린다. 삭제는 `==>` 뒤를 비운다.
# 목록으로만 거른다 — (int)·($a) 같은 코드 조각을 설명문으로 오인하지 않게
mutation_placeholder() {
  printf '%s' "$1" | tr -d ' ' \
    | grep -qiE '^\((삭제|제거|삭제됨|빈문자열|빈값|빈줄|없음|비움|공백|delete|deleted|remove|removed|empty|blank|none|nothing)\)$'
}

MUTATION_RED_RE='FAILURES!|ERRORS!|Tests: [0-9]+.*(Failures|Errors): [1-9]'
# 대조군이 exit 0 이어도 assertion 이 0 이면(전건 skip·테스트 0개) 변이도 당연히 통과한다 —
# 그걸 GREEN(약한 테스트)으로 적으면 dev 가 고칠 수 없는 걸로 재보고만 소진한다.
MUTATION_VACUOUS_RE='Assertions: 0([^0-9]|$)|No tests executed|OK \(0 tests'

# 변이 명령 종류 — phpunit · pytest. 그 밖은 빈 값(해석 불가)
mutation_runner() {
  if is_phpunit_cmd "$1"; then echo phpunit
  elif is_pytest_cmd "$1"; then echo pytest
  fi
}

# 대조군(무변이) 판정 — ok · red(green 이 아님) · vacuous(돌 테스트가 없음)
# pytest: rc 5 = 수집 0건, rc 1 = 실패, rc 2·3·4 = 수집 오류·중단. skip 만 있고 passed 가 없으면 vacuous.
mutation_control_verdict() {
  local kind="$1" rc="$2" out="$3"
  if [ "$kind" = pytest ]; then
    if [ "$rc" -eq 5 ] || printf '%s' "$out" | grep -qE 'no tests ran'; then echo vacuous; return; fi
    [ "$rc" -eq 0 ] || { echo red; return; }
    if ! printf '%s' "$out" | grep -qE '[0-9]+ passed'; then echo vacuous; return; fi
    echo ok; return
  fi
  if [ "$rc" -ne 0 ] || printf '%s' "$out" | grep -qE "$MUTATION_RED_RE"; then echo red; return; fi
  if printf '%s' "$out" | grep -qE "$MUTATION_VACUOUS_RE"; then echo vacuous; return; fi
  echo ok
}

# 변이 후 판정 — red(테스트가 잡았다) · crash(실행이 깨졌다 = 판정 무효) · green(못 잡았다)
# pytest: red 는 rc 1 + "N failed" 뿐이다. rc 2(수집 오류 — 변이가 import 를 깸)·5 는 crash.
mutation_mutant_verdict() {
  local kind="$1" rc="$2" out="$3"
  if [ "$kind" = pytest ]; then
    if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -qE '[0-9]+ failed'; then echo red
    elif [ "$rc" -ne 0 ]; then echo crash
    else echo green; fi
    return
  fi
  if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -qE "$MUTATION_RED_RE"; then echo red
  elif [ "$rc" -ne 0 ]; then echo crash
  else echo green; fi
}

mutation_lines() {
  grep -hE '^[[:space:]#>*-]*MUTATION:' "$@" 2>/dev/null \
    | sed -E 's/^[[:space:]#>*-]*MUTATION:[[:space:]]*//; s/[[:space:]]+$//'
}

# 스크래치 worktree 에 dev worktree 의 현재 상태를 옮긴다. 옮긴 뒤 두 쪽의 변경 파일 집합이
# 다르면 1 — add -N 을 안 한 새 파일이 diff 에서 빠지는 함정을 여기서 잡는다.
# $3 = 진단 로그. 실패하면 어느 단계인지 stdout 에 한 줄로 내고, 그 단계의 stderr(대조 실패면 양쪽
# 경로 목록 차이)를 $3 에 남긴다 — 네 단계를 return 1 하나로 뭉치면 간헐 실패의 원인을 가릴 수 없다.
# 변이 명령이 경로로 가리키는 gitignore 파일을 스크래치로 옮긴다 (2026-11-19 ISS-1365).
# 위 복사는 ignore 되지 않은 untracked 만 옮기므로 `--bootstrap tests/_worktree_bootstrap.php` 같은 로컬 전용
# 보조 파일이 빠져 대조군이 죽고 판정이 전량 무효가 됐다. ignore 전체를 옮기지 않는 이유 — vendor·build 같은
# 거대 디렉토리가 딸려 온다. 명령 토큰(그리고 `--opt=경로` 의 값) 중 상대경로이고 root 에 파일로 있고 ignore
# 대상인 것만 옮긴다. 추적·untracked 파일은 이미 스크래치에 있어 건드리지 않는다.
mutation_scratch_copy_ignored() {
  # cmd·file·from·to 는 mutation_split 이 쓰는 이름 — 지역으로 막아 호출자 값을 덮지 않는다
  local root="$1" scratch="$2" err="$3" lines="$4" line tok cmd file from to toks
  [ -n "$lines" ] || return 0
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    mutation_split "$line"
    read -ra toks <<< "$cmd"   # glob 전개 없이 단어로 — `for tok in $cmd` 는 `*` 를 파일 목록으로 푼다
    for tok in "${toks[@]}"; do
      tok="${tok#--*=}"; tok="${tok%\"}"; tok="${tok#\"}"; tok="${tok%\'}"; tok="${tok#\'}"
      case "$tok" in ''|-*|/*|*..*|*[!A-Za-z0-9_./-]*) continue ;; esac
      [ -f "$root/$tok" ] && [ ! -e "$scratch/$tok" ] || continue
      git -C "$root" check-ignore -q -- "$tok" 2>/dev/null || continue
      mkdir -p "$scratch/$(dirname "$tok")"
      cp -p "$root/$tok" "$scratch/$tok" 2>>"$err"
      # 무시 규칙이 스크래치에 없는 경우(자기 자신까지 ignore 하는 하위 .gitignore 등) 복사본이 `??` 로 보여
      # 아래 변경 집합 비교가 step 전체를 실패시킨다 — 스크래치에서도 ignore 될 때만 남긴다
      git -C "$scratch" check-ignore -q -- "$tok" 2>/dev/null || rm -f "$scratch/$tok"
    done
  done <<< "$lines"
}

mutation_scratch_prepare() {
  local root="$1" scratch="$2" err="$3" lines="${4:-}" patch stale owner a b
  # 이전 검증이 도중에 죽어(kill·low-memory reap — SIGKILL 은 trap 이 못 잡는다) 남긴 스크래치를
  # 먼저 쓸어낸다. prune 은 디렉토리가 사라진 등록만 지우므로 살아 있는 고아는 직접 제거한다.
  # 단 소유 러너가 살아 있는 것은 건너뛴다 — 같은 레포에서 run 이 겹치면 남의 진행 중 스크래치를
  # 지워 그쪽 이식이 깨진다. owner.pid 가 없는 것은 고아로 본다.
  git -C "$root" worktree list --porcelain | sed -n 's/^worktree //p' | grep -E '/code-loop-mut$' \
    | while IFS= read -r stale; do
        owner=$(cat "$(dirname "$stale")/owner.pid" 2>/dev/null)
        if [ -n "$owner" ] && kill -0 "$owner" 2>/dev/null; then continue; fi
        mutation_scratch_remove "$root" "$stale"
      done
  if ! git -C "$root" worktree add --detach -q "$scratch" HEAD 2>>"$err"; then
    echo "worktree add 실패"; return 1
  fi
  patch=$(mktemp)
  git -C "$root" diff HEAD --binary > "$patch" 2>>"$err"
  if [ -s "$patch" ] && ! git -C "$scratch" apply --whitespace=nowarn "$patch" 2>>"$err"; then
    rm -f "$patch"; echo "diff apply 실패"; return 1
  fi
  rm -f "$patch"
  git -C "$root" ls-files --others --exclude-standard -z | while IFS= read -r -d '' f; do
    mkdir -p "$scratch/$(dirname "$f")"
    cp -p "$root/$f" "$scratch/$f" 2>>"$err"
  done
  if [ -f "$scratch/composer.lock" ]; then
    if ! bash "$HOME/.claude/bin/vendor-pool.sh" ensure "$scratch" >>"$err" 2>&1; then
      echo "vendor-pool ensure 실패"; return 1
    fi
  fi
  # vendor 준비 뒤 — 앞이면 명령의 `vendor/bin/phpunit`(ignore 대상)이 먼저 복사돼 ensure 가 vendor 가 있다고 보고
  # pool clone·composer install 대신 convert 로 빠진다(pool 없으면 실패). 뒤면 이미 있는 vendor 파일은 건너뛴다
  mutation_scratch_copy_ignored "$root" "$scratch" "$err" "$lines"
  # --untracked-files=all — 기본값은 새 디렉토리 속 untracked 를 디렉토리 한 줄로 접는다. dev 쪽은 add -N
  # 이라 파일 단위, 스크래치 쪽은 untracked 라 디렉토리 한 줄이 되어 새 디렉토리를 만드는 step 은
  # 기본값으로는 항상 불일치가 난다.
  a=$(git -C "$root" status --porcelain --untracked-files=all | cut -c4- | sort)
  b=$(git -C "$scratch" status --porcelain --untracked-files=all | cut -c4- | sort)
  if [ "$a" != "$b" ]; then
    { echo "root 에만:";    comm -23 <(printf '%s\n' "$a") <(printf '%s\n' "$b") | sed 's/^/  /'
      echo "scratch 에만:"; comm -13 <(printf '%s\n' "$a") <(printf '%s\n' "$b") | sed 's/^/  /'; } >> "$err"
    echo "변경 파일 집합 불일치"; return 1
  fi
}

mutation_scratch_remove() {
  local root="$1" scratch="$2"
  git -C "$root" worktree remove --force "$scratch" 2>/dev/null
  git -C "$root" worktree prune 2>/dev/null
  rm -f "$(dirname "$scratch")/owner.pid"
  rmdir "$(dirname "$scratch")" 2>/dev/null
}

verify_mutations() {
  local dir="$1" nn="$2" want root lines count scratch report fail=0 line file from to cmd out rc before_sha kind verdict
  local judged=0 invalid=0
  report="$dir/mut-$nn.md"
  want=$(sed -nE 's/^[[:space:]#>*]*MUTATIONS:[[:space:]*]*([0-9]+)[[:space:]*]*$/\1/p' "$dir/00-spec.md" 2>/dev/null | tail -1)
  lines=$(mutation_lines "$dir/00-spec.md" "$dir/dev-$nn.md")
  count=$(printf '%s' "$lines" | grep -c .)
  [ "${want:-0}" -gt 0 ] || [ "$count" -gt 0 ] || return 0
  if [ "$count" -lt "${want:-0}" ]; then
    echo "!!! [dev-$nn] 변이 기준 ${want}건인데 MUTATION 줄은 ${count}건 — 변이 red 는 자기증명하지 말고 MUTATION 줄로 넘긴다"
    fail=1
  fi
  [ "$count" -gt 0 ] || return "$fail"
  root=$(worktree_of "$dir/00-spec.md")
  if [ -z "$root" ] || [ ! -d "$root" ]; then
    echo "!!! [dev-$nn] 변이 검증 불가 — WORKTREE 없음"
    [ "${want:-0}" -gt 0 ] && fail=1
    return "$fail"
  fi
  scratch="$(mktemp -d)/code-loop-mut"
  # 소유 표시 — 다른 run 의 고아 청소가 이 러너가 살아 있는 동안은 이 스크래치를 건너뛴다.
  # $$ 가 아니라 $BASHPID — 루프는 서브셸이라 $$(호출 셸)가 먼저 죽으면 남이 살아 있는 스크래치를 지운다
  echo "$BASHPID" > "$(dirname "$scratch")/owner.pid"
  { echo "# 셸 변이 검증 (dev-$nn)"; echo; } > "$report"
  local why errlog
  errlog=$(mktemp)
  if ! why=$(mutation_scratch_prepare "$root" "$scratch" "$errlog" "$lines"); then
    echo "--- [mut-$nn] 스크래치 준비 실패(${why:-원인 미상}) — 판정 무효" | tee -a "$report"
    { echo; echo '진단 (stderr · 경로 목록 차이):'; echo '```'; cat "$errlog"; echo '```'; } >> "$report"
    rm -f "$errlog"
    mutation_scratch_remove "$root" "$scratch"
    echo "MUTATION_RESULT: judged=0 invalid=$count total=$count" >> "$report"
    if [ "${want:-0}" -gt 0 ]; then
      echo "!!! [dev-$nn] 스크래치 준비 실패로 변이를 판정하지 못했다 — 판별력 미검증. 진단: $report"
      fail=1
    fi
    return "$fail"
  fi
  rm -f "$errlog"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    mutation_split "$line"
    kind=$(mutation_runner "$cmd")
    if [ -z "$kind" ] || [ -z "$from" ] || [ ! -f "$scratch/$file" ]; then
      echo "!!! [dev-$nn] MUTATION 줄 해석 불가 — $line" | tee -a "$report"
      invalid=$((invalid + 1)); fail=1; continue
    fi
    if mutation_placeholder "$to"; then
      echo "!!! [dev-$nn] MUTATION 줄 해석 불가 — 변이 조각 '$to' 는 설명문이다. 삭제는 \`==>\` 뒤를 비운다 — $line" | tee -a "$report"
      invalid=$((invalid + 1)); fail=1; continue
    fi
    before_sha=$(sha256sum "$root/$file" 2>/dev/null | cut -d' ' -f1)
    out=$(cd "$scratch" && eval "$cmd" 2>&1); rc=$?
    case "$(mutation_control_verdict "$kind" "$rc" "$out")" in
      red)
        echo "--- [mut-$nn] 대조군이 green 이 아니다 — 판정 무효: $cmd" | tee -a "$report"
        printf '%s\n' "$out" | tail -5 | sed 's/^/    /' >> "$report"
        invalid=$((invalid + 1))
        continue ;;
      vacuous)
        echo "--- [mut-$nn] 대조군 assertion 0(전건 skip·테스트 없음) — 실행 환경이 없어 판정 무효: $cmd" | tee -a "$report"
        printf '%s\n' "$out" | tail -5 | sed 's/^/    /' >> "$report"
        invalid=$((invalid + 1))
        continue ;;
    esac
    cp -p "$scratch/$file" "$scratch/$file.mutation-orig"
    # 조각은 한 줄·파일 안 유일이어야 한다. 이스케이프(\n·\t)는 풀지 않는다 — PHP 소스엔 FQCN
    # (\App\Libraries\notify…)·정규식('\d')·"\n" 처럼 리터럴 백슬래시가 흔해, 풀면 지금 맞는 조각이
    # 틀어진다. 여러 곳에 있는데 첫 위치만 바꾸면 의도와 다른 곳을 변이해 red/green 을 조용히 오판한다.
    # 조각은 파일로 넘긴다 — Git Bash 는 네이티브 python 의 argv·환경변수에서 `/` 로 시작하는 값을
    # Windows 경로로 바꾼다 ("/api/x" → "C:/Program Files/Git/api/x", "// a" → "/ a").
    local mrc=0 frag_dir
    frag_dir=$(dirname "$scratch")
    printf '%s' "$from" > "$frag_dir/mut-from"; printf '%s' "$to" > "$frag_dir/mut-to"
    python - "$scratch/$file" "$frag_dir/mut-from" "$frag_dir/mut-to" <<'PY' || mrc=$?
import sys
path, before_f, after_f = sys.argv[1:]
before = open(before_f, encoding="utf-8", newline="").read()
after = open(after_f, encoding="utf-8", newline="").read()
text = open(path, encoding="utf-8", newline="").read()
n = text.count(before)
if n == 0:
    sys.exit(1)
if n > 1:
    print(n)
    sys.exit(2)
open(path, "w", encoding="utf-8", newline="").write(text.replace(before, after, 1))
PY
    rm -f "$frag_dir/mut-from" "$frag_dir/mut-to"
    if [ "$mrc" = 1 ]; then
      case "$from" in
        *'\n'*|*'\t'*) echo "!!! [dev-$nn] 변이 원문 조각이 $file 에 없다 — 여러 줄 조각은 지원하지 않는다(\\n·\\t 를 풀지 않는다), 파일 안에서 유일한 한 줄로 — $from" | tee -a "$report" ;;
        *)          echo "!!! [dev-$nn] 변이 원문 조각이 $file 에 없다 — $from" | tee -a "$report" ;;
      esac
      mv -f "$scratch/$file.mutation-orig" "$scratch/$file"
      invalid=$((invalid + 1)); fail=1; continue
    elif [ "$mrc" != 0 ]; then
      echo "!!! [dev-$nn] MUTATION 줄 해석 불가 — 모호: 조각이 $file 안 여러 곳에 있다(유일한 한 줄로) — $from" | tee -a "$report"
      mv -f "$scratch/$file.mutation-orig" "$scratch/$file"
      invalid=$((invalid + 1)); fail=1; continue
    fi
    out=$(cd "$scratch" && eval "$cmd" 2>&1); rc=$?
    mv -f "$scratch/$file.mutation-orig" "$scratch/$file"
    verdict=$(mutation_mutant_verdict "$kind" "$rc" "$out")
    if [ "$verdict" = red ]; then
      echo "- red ✓ $file: \`$from\` ==> \`$to\`" >> "$report"
      judged=$((judged + 1))
    elif [ "$verdict" = crash ]; then
      # 실패 집계 없이 죽었다(Parse error·Fatal) — 테스트가 판별한 게 아니라 변이가 실행을 깼다
      echo "!!! [dev-$nn] 판정 무효(변이 후 실행 오류) — 실행 가능한 변이로 바꾼다: $file \`$from\` ==> \`$to\`" | tee -a "$report"
      printf '%s\n' "$out" | tail -3 | sed 's/^/    /' >> "$report"
      invalid=$((invalid + 1))
      fail=1
    else
      echo "!!! [dev-$nn] 변이가 GREEN — 테스트가 이 변이를 판별하지 못한다: $file \`$from\` ==> \`$to\`" | tee -a "$report"
      judged=$((judged + 1))
      fail=1
    fi
    if [ "$(sha256sum "$root/$file" 2>/dev/null | cut -d' ' -f1)" != "$before_sha" ]; then
      echo "!!! [dev-$nn] dev worktree 의 $file 이 변이 검증 중 바뀌었다 — 중단"
      mutation_scratch_remove "$root" "$scratch"
      return 2
    fi
  done <<< "$lines"
  mutation_scratch_remove "$root" "$scratch"
  echo "MUTATION_RESULT: judged=$judged invalid=$invalid total=$count" >> "$report"
  # 대조군 무효는 dev 탓이 아닐 수 있어도 판별력이 검증되지 않은 것은 같다 — 통과시키지 않는다
  if [ "$judged" -eq 0 ] || [ "$judged" -lt "${want:-0}" ]; then
    echo "!!! [dev-$nn] 판정된 변이 ${judged}건(기준 ${want:-0}건 · 전체 ${count}건 · 무효 ${invalid}건) — 판별력 미검증. 대조군 출력: $report" | tee -a "$report"
    fail=1
  fi
  return "$fail"
}

# spec 의 SCOPE_FILES 밖에서 바뀐 파일을 한 줄씩 낸다. 막지 않고 드러내기만 한다 —
# 필요한 범위 확장까지 막으면 run 이 교착된다. 리뷰어 2축은 수정 자체의 옳음만 보고 범위
# 이탈을 결함으로 세지 않을 수 있어, 이 함수가 별도로 드러낸다. SCOPE_FILES 줄이 없으면
# (구 spec) 아무것도 안 낸다.
#   SCOPE_FILES: {glob}, {glob} ...   (worktree 루트 기준, * 는 / 도 넘는다)
scope_violations() {
  local dir="$1" root scope changed glob inside
  scope=$(sed -nE 's/^[[:space:]#>*-]*SCOPE_FILES:[[:space:]]*//p' "$dir/00-spec.md" 2>/dev/null | tail -1 | tr ',' ' ')
  [ -n "$scope" ] || return 0
  root=$(worktree_of "$dir/00-spec.md")
  [ -n "$root" ] && [ -d "$root" ] || return 0
  git -C "$root" -c core.quotepath=off status --porcelain --untracked-files=all | cut -c4- | sed 's/^.* -> //; s/^"//; s/"$//' \
    | while IFS= read -r changed; do
        inside=0
        set -f
        for glob in $scope; do
          # shellcheck disable=SC2053 — glob 매칭이 의도다
          [[ "$changed" == $glob ]] && { inside=1; break; }
        done
        set +f
        [ "$inside" -eq 1 ] || printf '%s\n' "$changed"
      done
}

# dev-$nn.md 를 리뷰어에게 넘기기 전에 셸 독립 재실행으로 자기신고를 대체한다.
# 불일치는 코드 결함이 아니라 보고 오류이므로 정규 DEV_CAP 을 소비하지 않고,
# 별도의 작은 재시도만 소진한다.
#
# 재시도를 다 써도 불일치가 안 풀리면 런을 중단하지 않는다 — 이 게이트는 리뷰어를
# 대신하는 판정자가 아니라 리뷰어 토큰을 아끼는 값싼 전처리다. 못 푼 불일치는 그대로
# 리뷰어에게 넘긴다 — 리뷰어는 어차피 diff·BASELINE 을 자체 재실행해 판정하므로
# (review_round 프롬프트 "worktree 의 diff 를 실제로 돌려 판정한다") 자기신고를 안
# 믿는 건 똑같고, 못 고친 결함이면 FINDINGS 로 정규 캡을 쓰는 게 맞는 경로다.
# 셸이 죽어야 하는 건 재보고 스텝 자체가 실패(에이전트 프로세스 오류)할 때뿐이다.
VERIFY_RETRY_CAP=2
verify_gate() {
  local dir="$1" nn="$2" common="$3" try=0
  while :; do
    # 변이는 앞 단계와 독립으로 돈다 — 앞이 막히면 변이를 한 번도 안 보고 재보고 한도를 다 쓸 수
    # 있다. 변이는 자체 대조군(무변이 green)이 판정 가능 여부를 스스로 가르므로 앞 결과에 기대지
    # 않아도 된다.
    local mutation_rc=0 pre_ok=0 pre_out mut_out mut_log
    # !!! 줄은 재보고 프롬프트에 원문으로 싣는다 — "run.log 의 위 !!! 줄" 참조만으로는 dev 가 사유를 오독했다(ISS-1155)
    pre_out=$(verify_criteria "$dir" "$nn" && verify_mechanical "$dir" "$nn" && verify_baseline_counts "$dir" "$nn") || pre_ok=1
    [ -n "$pre_out" ] && printf '%s\n' "$pre_out"
    mut_log=$(mktemp)
    verify_mutations "$dir" "$nn" | tee "$mut_log"; mutation_rc=${PIPESTATUS[0]}
    mut_out=$(grep -a '^!!!' "$mut_log"); rm -f "$mut_log"
    [ "$mutation_rc" -eq 2 ] && return 1
    [ "$pre_ok" -eq 0 ] && [ "$mutation_rc" -eq 0 ] && return 0
    if [ "$try" -ge "$VERIFY_RETRY_CAP" ]; then
      break
    fi
    try=$((try + 1))
    echo "=== [dev-$nn] 셸 재검증 불일치 — 재보고 요청 $try/$VERIFY_RETRY_CAP"
    local fix_body="$common

방금 반환한 $dir/dev-$nn.md 가 셸 재검증(CRITERIA → 기계검사 → BASELINE 순, 앞이 실패하면 뒤는
안 돌았다. 변이는 이와 따로 매번 돈다)을 통과하지 못했다. 걸린 내용(원문):
$pre_out
$mut_out
실제 상태를 다시 확인해 같은 파일을 갱신 반환한다 —
새 라운드가 아니라 같은 dev-$nn.md 의 재보고다. 주장을 실측에 맞게 고치거나,
실측이 틀렸다면 그 근거를 NOTES 에 남긴다.
CRITERIA 에 빠졌거나 안 했다고 적힌 성공 기준은 실제로 실행해 증거를 붙인다. 환경 탓에
정말 못 돌리면 시도한 명령과 그 출력을 그 줄에 적는다 — 안 한 것을 한 것으로 적지 않는다.
편집이 권한 분류기·hook 에 거부돼 못 고쳤다면 다른 도구로 같은 변경을 시도하지 않는다 —
반환 첫 줄에 \`BLOCKED: 권한 거부 — {도구} · {거부 사유 원문}\` 을 적고 멈춘다.
변이가 GREEN 으로 걸렸으면 보고가 아니라 테스트를 고친다 — 그 테스트는 약속한 동작을 판별하지
못한다. 결과는 $dir/mut-$nn.md 에 있다.
판정된 변이가 모자라면 위 !!! 줄을 먼저 보고, $dir/mut-$nn.md 가 있으면 대조군 출력도 본다.
코드·테스트 문제면 고치고, 환경 문제면 그 근거를 NOTES 에 남긴다.
갱신한 반환은 같은 경로 $dir/dev-$nn.md 에 다시 쓴다."
    rm -f "$dir/dev-$nn.md"
    if ! run_step "dev-$nn" "$M_DEV" "$(agent_tools "$AGENT_DIR/step-developer.md")" "$dir/dev-$nn.md" \
         "$(step_prompt "$AGENT_DIR/step-developer.md" "$fix_body")"; then
      echo "!!! [dev-$nn] 재보고 실패 — 중단"
      return 1
    fi
    dev_blocked "$dir" "$nn" && return "$BLOCKED_EXIT"
  done
  echo "=== [dev-$nn] 셸 재검증 재시도 소진($VERIFY_RETRY_CAP) — 중단하지 않고 리뷰어에게 넘긴다"
  return 0
}

# ── 셸 회귀 게이트 ── spec 의 `REGRESSION: {phpunit·pytest 명령}` 줄을 리뷰 CLEAN 뒤·adv 앞에 셸이 직접 돌린다.
# 전체 회귀를 dev 자기신고에 맡기면 dev Bash 600s 상한에 걸려 분할·생략되고, 그 자백이 재보고 왕복이 됐다
# (10-12 ISS-1074·1090·1088·1030). 셸엔 그 상한이 없다 — 명령마다 CODE_LOOP_REGRESSION_TIMEOUT_MIN(기본 60분).
# 동시 run 8~9개가 전체 스위트를 같이 돌리면 메모리가 모자라 전 run 공통 잠금으로 직렬화한다
# (Git Bash 엔 flock 이 없어 mkdir 잠금 — 잡은 러너가 죽었으면 넘겨받는다).
# 결과 reg-NN.md 의 `REGRESSION_RESULT: GREEN|RED` 줄이 있으면 재개 때 다시 돌리지 않는다 — RED 였던 라운드를
# 고친 코드로 다시 돌리면 green 이 나와 다음 라운드의 리뷰를 건너뛴다. BROKEN 은 재사용하지 않는다 —
# 00-spec 을 고친 뒤 재개하므로 줄을 다시 해석해야 한다.
REGRESSION_TIMEOUT_MIN="${CODE_LOOP_REGRESSION_TIMEOUT_MIN:-60}"
REGRESSION_LOCK="$STATE_DIR/.regression.lock"
REGRESSION_RUN_DIR_TOKEN='<run 디렉토리>'

# 요청서 관례 `--log-junit <run 디렉토리>/…` 의 자리표시는 셸이 이 run 의 디렉토리(C:/… 형식)로 바꾼다 —
# 그대로 두면 `<` `>` 가 리다이렉션이라 명령이 해석 불가가 된다.
regression_lines() {
  local run_dir
  run_dir=$(dirname "$1")
  command -v cygpath >/dev/null 2>&1 && run_dir=$(cygpath -m "$run_dir")
  grep -hE '^[[:space:]#>*-]*REGRESSION:' "$1" 2>/dev/null \
    | sed -E 's/^[[:space:]#>*-]*REGRESSION:[[:space:]]*//; s/[[:space:]]+$//' \
    | TOKEN="$REGRESSION_RUN_DIR_TOKEN" RUN_DIR="$run_dir" awk '
        { t = ENVIRON["TOKEN"]
          while ((i = index($0, t)) > 0) $0 = substr($0, 1, i - 1) ENVIRON["RUN_DIR"] substr($0, i + length(t))
          print }'
}

# phpunit·pytest 접두로 시작하는데 safe_cmd_with_prefix 가 거부한 줄의 사유
regression_unparsed_reason() {
  case "$1" in
    *'<'*'>'*)     echo "꺾쇠 자리표시(<…>)가 남아 있다 — 셸은 리다이렉션으로 읽는다" ;;
    *'…'*|*'...'*) echo "생략 부호(… · ...)가 있다 — 명령 전문이 아니다" ;;
    *)             echo "따옴표 밖에 셸 메타문자(; & | < > \` \$( )가 있거나, 따옴표가 닫히지 않았거나, \$'…' 를 썼다" ;;
  esac
}

# 잠금은 THINK 측정 스크립트와 같은 공용 lib — 같은 샌드박스 DB 를 쓰는 회귀·측정을 하나로 직렬화한다
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/regression-lock.sh" \
  || { echo "!!! lib/regression-lock.sh 를 못 읽었다 — 잠금 없이 회귀를 돌리지 않는다" >&2; exit 1; }

# $1 worktree / $2 명령 / $3 출력 파일 / $4 상한(분, 생략 시 REGRESSION_TIMEOUT_MIN).
# 상한을 넘기면 124 — claude_with_timeout 과 같은 트리 종료(lib kill_tree)
regression_run() {
  /usr/bin/timeout --foreground --kill-after=60 "${4:-$REGRESSION_TIMEOUT_MIN}m" bash -c "$(declare -f msys_tree kill_tree)"'
    cd "$1" || exit 1
    bash -c "$2" < /dev/null > "$3" 2>&1 &
    c=$!
    trap '\''kill_tree "$c"; exit 124'\'' TERM
    wait "$c"' _ "$1" "$2" "$3" < /dev/null
}

# 0 = 통과(줄 없음·GREEN·판정 무효) / 1 = red / BLOCKED_EXIT = BROKEN(해석 불가·실행 0 — BLOCKED.md 남기고 멈춤)
regression_gate() {
  local dir="$1" nn="$2" report="$dir/reg-$2.md" cmds root cmd kind log rc verdict red=0 i=0 runnable=0 problems=""
  local held t0 t1
  cmds=$(regression_lines "$dir/00-spec.md")
  [ -n "$cmds" ] || return 0
  case "$(sed -nE 's/^REGRESSION_RESULT: ([A-Z]+).*/\1/p' "$report" 2>/dev/null | tail -1)" in
    GREEN) echo "--- [reg-$nn] 기존 결과 재사용 — GREEN"; return 0 ;;
    RED)   echo "--- [reg-$nn] 기존 결과 재사용 — RED"; return 1 ;;
  esac
  # 돌리기 전에 줄을 가른다. 접두가 phpunit·pytest 인데 해석 못 한 줄이 있거나 돌릴 명령이 0 개면 GREEN 이 아니라
  # BROKEN 으로 멈춘다 — 00-spec 결함이라 dev 에게 돌려도 고칠 수 없고, 건너뛰고 GREEN 을 쓰면 회귀가 0 회 돈다.
  # 접두가 없는 줄(`OK (N tests…)` 같은 설명문)은 건너뛴다.
  while IFS= read -r cmd; do
    [ -n "$cmd" ] || continue
    if [ -n "$(mutation_runner "$cmd")" ]; then
      runnable=$((runnable + 1))
    elif printf '%s' "$cmd" | grep -qE "$PHPUNIT_PREFIX_RE|$PYTEST_PREFIX_RE"; then
      problems="$problems- \`$cmd\` — $(regression_unparsed_reason "$cmd")"$'\n'
    fi
  done <<< "$cmds"
  [ "$runnable" -gt 0 ] || problems="${problems}- 돌릴 phpunit·pytest 명령이 0 개다 — REGRESSION 줄이 전부 설명문이다"$'\n'
  if [ -n "$problems" ]; then
    { echo "# 셸 회귀 게이트 (라운드 $nn)"; echo
      echo "REGRESSION 줄을 해석하지 못해 아무 명령도 돌리지 않았다:"; echo
      printf '%s' "$problems"; echo
      echo "REGRESSION_RESULT: BROKEN"; } > "$report"
    printf '# 회귀 게이트 BROKEN — 중단\n\n00-spec.md 의 REGRESSION 줄을 셸이 해석하지 못했다:\n\n%s\n결과: reg-%s.md\n재개: 00-spec.md 의 REGRESSION 줄을 고친 뒤 code-loop.sh --resume %s\n' \
      "$problems" "$nn" "$(basename "$dir")" > "$dir/BLOCKED.md"
    echo "!!! [reg-$nn] 셸 회귀 BROKEN — REGRESSION 줄 해석 불가, 멈춘다: $dir/BLOCKED.md"
    return "$BLOCKED_EXIT"
  fi
  root=$(worktree_of "$dir/00-spec.md")
  if [ -z "$root" ] || [ ! -d "$root" ]; then
    echo "!!! [reg-$nn] 회귀 검증 불가 — WORKTREE 없음 (막지 않고 넘긴다)"
    return 0
  fi
  { echo "# 셸 회귀 게이트 (라운드 $nn)"; echo; } > "$report"
  while IFS= read -r cmd; do
    [ -n "$cmd" ] || continue
    i=$((i + 1)); log="$dir/reg-$nn-$i.log"
    kind=$(mutation_runner "$cmd")
    if [ -z "$kind" ]; then
      echo "--- [reg-$nn] REGRESSION 설명문 줄(phpunit·pytest 접두 없음) — 건너뜀: $cmd" | tee -a "$report"
      continue
    fi
    # 명령마다 잠금을 고른다 — 단위 전용이 증명되면 단위 슬롯, 아니면 전 run 공통 DB 잠금(lib/regression-lock.sh, fail-closed).
    # 단위 줄과 DB 줄이 섞인 spec 에서 단위 줄까지 DB 잠금에 묶이지 않게 한다. 재실행(flaky)도 같은 잠금 안에서 돈다
    t0=$(date +%s)
    if regression_unit_only "$cmd" "$root"; then
      held="단위 슬롯"
      echo "=== [reg-$nn] $i: 단위 전용 — 단위 슬롯 대기(동시 $REGRESSION_UNIT_SLOTS)"
      regression_unit_slot_acquire "code-loop $(basename "$dir") reg-$nn-$i"
    else
      held="DB 잠금"
      echo "=== [reg-$nn] $i: 전 run 공통 잠금 대기"
      regression_lock_high
    fi
    t1=$(date +%s)
    echo "=== [reg-$nn] $i: $cmd"
    regression_run "$root" "$cmd" "$log"; rc=$?
    verdict=$(mutation_control_verdict "$kind" "$rc" "$(cat "$log")")
    if [ "$verdict" = red ] && [ "$rc" -ne 124 ]; then
      mv -f "$log" "$log.first"
      regression_run "$root" "$cmd" "$log"; rc=$?
      verdict=$(mutation_control_verdict "$kind" "$rc" "$(cat "$log")")
      if [ "$verdict" = red ]; then rm -f "$log.first"
      else echo "--- [reg-$nn] flaky — 첫 실행 red, 재실행 $verdict (첫 출력 $log.first)" | tee -a "$report"; fi
    fi
    if [ "$held" = "단위 슬롯" ]; then regression_unit_slot_release; else regression_unlock; fi
    # 잠금 전후 비교용 — 명령마다 잠금 종류 · 대기 · 실행 초
    echo "- 잠금: $held · 대기 $((t1 - t0))s · 실행 $(( $(date +%s) - t1 ))s" >> "$report"
    case "$verdict" in
      ok)      echo "- \`$cmd\` → GREEN" >> "$report" ;;
      vacuous) echo "--- [reg-$nn] 판정 무효(assertion 0·테스트 없음 — 실행 환경 확인): $cmd" | tee -a "$report" ;;
      *)
        red=1
        { [ "$rc" -eq 124 ] && echo "- \`$cmd\` → RED (시간 상한 ${REGRESSION_TIMEOUT_MIN}분 초과)" || echo "- \`$cmd\` → RED (rc=$rc, 재실행도 red)"
          echo "  전체 출력: $log"; echo '```'
          grep -E '^[0-9]+\) |^FAILED |^ERROR ' "$log" | head -50
          echo '...'; tail -n 15 "$log"; echo '```'; } >> "$report" ;;
    esac
  done <<< "$cmds"
  if [ "$red" -eq 1 ]; then
    echo "REGRESSION_RESULT: RED" >> "$report"
    echo "!!! [reg-$nn] 셸 회귀 red — $report"
    return 1
  fi
  echo "REGRESSION_RESULT: GREEN" >> "$report"
  echo "=== [reg-$nn] 셸 회귀 GREEN"
  return 0
}

# rev-$nn-{correctness,design}.md 안의 "`cmd` → OK (N tests, M assertions)" idiom(또는 `Tests: N, Assertions: M`)을
# 셸이 직접 재실행해 대조한다. dev측(BASELINE:/FILES:)과 달리 리뷰어 반환 양식엔
# 구조화 필드가 없어 이 1종 idiom만 취급한다 — 그 외 "무변경"·"바이트 일치" 서술은
# 자유서술에 흩어져 있고 명령의 실제 측정 범위와 주장의 범위가 어긋날 수 있어 자동
# 대조 대상에서 제외한다. 새 필드를 리뷰어 계약에 추가하지 않는다 — 자유서술과
# 중복 기재되거나 뉘앙스가 손실된다.
verify_rev_baseline_counts_file() {
  local f="$1" root="$2" fail=0 line cmd claim_n actual actual_n
  [ -f "$f" ] || return 0
  while IFS= read -r line; do
    cmd=$(printf '%s' "$line" | sed -n 's/^[^`]*`\([^`]*\)`.*/\1/p')
    [ -n "$cmd" ] || continue
    claim_n=$(phpunit_counts "$line")
    [ -n "$claim_n" ] || continue
    is_phpunit_cmd "$cmd" || continue
    if [ -n "$root" ]; then
      actual=$(cd "$root" 2>/dev/null && eval "$cmd" 2>&1)
    else
      actual=$(eval "$cmd" 2>&1)
    fi
    actual_n=$(phpunit_counts "$actual")
    if [ -z "$actual_n" ]; then
      # 재실행 요약을 못 읽은 것은 리뷰어의 오류 증거가 아니다(환경·명령 조각 문제) — 재검토를 태우면 같은
      # 명령으로 같은 결과가 나와 재시도만 소진한다. 판정은 보류로 남기고 RESULT.md 배너로만 드러낸다
      echo "--- [$(basename "$f")] 판정 보류 — 재실행 요약을 못 읽었다(재검토 요청 안 함): $cmd"
      echo "- [$(basename "$f")] \`$cmd\` — 주장 $claim_n · 재실행 요약 없음" >> "$(dirname "$f")/HOLD.md"
    elif [ "$claim_n" != "$actual_n" ]; then
      echo "!!! [$(basename "$f")] 리뷰 주장 재검증 불일치"
      echo "    명령: $cmd"
      echo "    주장: $claim_n"
      echo "    실측: $actual_n"
      fail=1
    fi
  done < <(grep -E '`[^`]+`.*(→|->).*(OK.*\([0-9]+ tests?,? *[0-9]+ assertions?\)|Tests: *[0-9]+, *Assertions: *[0-9]+)' "$f")
  return "$fail"
}

VERIFY_REV_RETRY_CAP=2
verify_rev_gate() {
  local dir="$1" nn="$2" common="$3" root try=0 bad_c bad_d
  root=$(worktree_of "$dir/00-spec.md")
  while :; do
    verify_rev_baseline_counts_file "$dir/rev-$nn-correctness.md" "$root"; bad_c=$?
    verify_rev_baseline_counts_file "$dir/rev-$nn-design.md" "$root"; bad_d=$?
    if [ "$bad_c" -eq 0 ] && [ "$bad_d" -eq 0 ]; then
      return 0
    fi
    if [ "$try" -ge "$VERIFY_REV_RETRY_CAP" ]; then
      break
    fi
    try=$((try + 1))
    echo "=== [rev-$nn] 셸 재검증 불일치 — 리뷰어 재검토 요청 $try/$VERIFY_REV_RETRY_CAP"
    local fix_body="$common

방금 반환한 판정 파일의 테스트 수치 주장이 셸의 독립 재실행과 다르다(run.log 의
위 로그 참조). 실제 수치를 다시 확인해 같은 판정 파일을 갱신 반환한다 — 새
라운드가 아니라 같은 rev-$nn 의 재검토다."
    if [ "$bad_c" -ne 0 ]; then
      rm -f "$dir/rev-$nn-correctness.md"
      if ! run_step "rev-$nn-correctness" "$M_REV" "$(agent_tools "$AGENT_DIR/reviewer-correctness.md")" \
           "$dir/rev-$nn-correctness.md" \
           "$(step_prompt "$AGENT_DIR/reviewer-correctness.md" \
              "$fix_body
판정 결과를 $dir/rev-$nn-correctness.md 에 쓴다.")"; then
        echo "!!! [rev-$nn] correctness 재검토 실패 — 중단"
        return 1
      fi
    fi
    if [ "$bad_d" -ne 0 ]; then
      rm -f "$dir/rev-$nn-design.md"
      if ! run_step "rev-$nn-design" "$M_REV" "$(agent_tools "$AGENT_DIR/reviewer-design.md")" \
           "$dir/rev-$nn-design.md" \
           "$(step_prompt "$AGENT_DIR/reviewer-design.md" \
              "$fix_body
판정 결과를 $dir/rev-$nn-design.md 에 쓴다.")"; then
        echo "!!! [rev-$nn] design 재검토 실패 — 중단"
        return 1
      fi
    fi
  done
  echo "=== [rev-$nn] 셸 재검증 재시도 소진($VERIFY_REV_RETRY_CAP) — 중단하지 않고 합본 단계로 넘긴다"
  return 0
}

# worktree 상태 지문 — HEAD 대비 diff + untracked 파일 내용. 라운드 사이 코드가 안 바뀌었는지 가를 때 쓴다.
# git worktree 가 아니면 빈 값이라 diff 조건은 판정하지 않는다
wt_fingerprint() {
  local root
  root=$(worktree_of "$1/00-spec.md")
  [ -n "$root" ] && git -C "$root" rev-parse --git-dir >/dev/null 2>&1 || return 0
  { git -C "$root" diff HEAD --binary
    git -C "$root" ls-files --others --exclude-standard -z | (cd "$root" && xargs -0 -r sha256sum)
  } 2>/dev/null | sha256sum | cut -d' ' -f1
}

# 이 프로세스에서 dev 스텝을 실제로 돌린 라운드만 남긴다 — resume 때 지난 라운드 지문을 지금 상태로 채우면
# 전 라운드가 같은 값이 되어 거짓 정체가 난다
wt_mark() { [ -s "$1/wt-$2.sha" ] || wt_fingerprint "$1" > "$1/wt-$2.sha"; }

# 정체 판정 — 캡이 무제한이어도 같은 자리를 도는 run 을 끊는다. 파일에서 세므로 resume 해도 같은 라운드에서 멈춘다.
#   dev 코드 diff 0 이 STALL_ZERO_DIFF 라운드 연속 (지적은 남았는데 코드를 안 바꾼다 — 반박·사용자 결정 대기 교착)
#   같은 FINDINGS 문자열이 STALL_SAME_FINDINGS 라운드 연속 (고쳐도 같은 지적이 다시 선다)
STALL_ZERO_DIFF=2
STALL_SAME_FINDINGS=4
stall_reason() {
  local dir="$1" n="$2" i last same=0 zero=0 cur prev
  last=$(verdict_of "$dir/rev-$(printf '%02d' "$n").md")
  for ((i = n; i >= 1; i--)); do
    [ "$(verdict_of "$dir/rev-$(printf '%02d' "$i").md")" = "$last" ] || break
    same=$((same + 1))
  done
  if [ "$same" -ge "$STALL_SAME_FINDINGS" ]; then
    echo "같은 판정 '$last' ${same}라운드 연속"; return 0
  fi
  for ((i = n; i >= 1; i--)); do
    cur="$dir/wt-$(printf '%02d' "$i").sha"; prev="$dir/wt-$(printf '%02d' $((i - 1))).sha"
    [ -s "$cur" ] && [ -s "$prev" ] && [ "$(cat "$cur")" = "$(cat "$prev")" ] || break
    zero=$((zero + 1))
  done
  if [ "$zero" -ge "$STALL_ZERO_DIFF" ]; then
    echo "dev 코드 diff 0줄 ${zero}라운드 연속"; return 0
  fi
  return 1
}

# phpstan 표시 — 수만 보여 주고 판정하지 않는다(프로젝트별 기준은 러너 밖). 메모리·시간 상한은 환경변수로 덮는다.
# 값이 형식에 안 맞으면 명령줄에 들어가지 않도록 기본값으로 되돌린다
PHPSTAN_MEMORY="${CODE_LOOP_PHPSTAN_MEMORY:-4G}"
PHPSTAN_TIMEOUT_MIN="${CODE_LOOP_PHPSTAN_TIMEOUT_MIN:-$REGRESSION_TIMEOUT_MIN}"
PHPSTAN_CHANGED_RE='(^|/)[^/]*\.php$|(^|/)phpstan[^/]*\.neon[^/]*$|(^|/)composer\.lock$'

# $1 = phpstan 전체 출력 파일. "오류줄수 id=개수, …" 한 줄.
# 오류 줄 = `[identifier=…]` 가 붙은 줄 — `파일:줄:` · `파일:?:` · `트레이트 (in context of class …):줄:` 세 꼴 모두 잡는다
phpstan_counts() {
  local n ids
  n=$(grep -cE '\[identifier=[^]]+\]' "$1" 2>/dev/null); n=${n:-0}
  ids=$(grep -oE '\[identifier=[^]]+\]' "$1" 2>/dev/null | sed -E 's/^\[identifier=//; s/\]$//' \
        | sort | uniq -c | sort -k1,1nr -k2 | awk '{printf "%s%s=%s", s, $2, $1; s=", "}')
  echo "$n|$ids"
}

# $1 run 디렉토리 / $2 worktree. 조건(phpstan·neon 존재, 변경 파일에 php·phpstan neon·composer.lock)이 안 맞으면 줄을 내지 않는다.
# 변경 파일은 이슈 항목과 같은 방식(worktree 의 git status)으로 구한다. phpstan.neon 에 tmpDir 이 없어
# 레포 neon 은 건드리지 않고 run 디렉토리의 래퍼 neon 이 include 하며 tmpDir 만 얹는다.
# 동시 run 이 전체 분석을 같이 돌리면 메모리가 모자라 회귀 게이트와 같은 전 run 공통 잠금으로 직렬화한다
phpstan_presettle_line() {
  local dir="$1" root="$2" neon out wrap tmp mem min rc counts n ids rootm dirm cmd
  [ -f "$root/vendor/bin/phpstan" ] || return 0
  neon=$(phpstan_repo_neon "$root") || return 0
  git -C "$root" -c core.quotepath=off status --porcelain --untracked-files=all 2>/dev/null | cut -c4- \
    | sed 's/^.* -> //; s/^"//; s/"$//' | grep -qE "$PHPSTAN_CHANGED_RE" || return 0

  mem="$PHPSTAN_MEMORY";          printf '%s' "$mem" | grep -qE '^[0-9]+[KMGkmg]?$' || mem=4G
  min="$PHPSTAN_TIMEOUT_MIN";     printf '%s' "$min" | grep -qE '^[0-9]+$' || min=60
  out="$dir/phpstan-presettle.txt"; wrap="$dir/phpstan-presettle.neon"; tmp="$dir/phpstan-tmp"
  rootm="$root"; dirm="$dir"
  if command -v cygpath >/dev/null 2>&1; then rootm=$(cygpath -m "$root"); dirm=$(cygpath -m "$dir"); fi
  mkdir -p "$tmp"
  printf 'includes:\n\t- "%s/%s"\nparameters:\n\ttmpDir: "%s/phpstan-tmp"\n' "$rootm" "$neon" "$dirm" > "$wrap"
  printf -v cmd 'php vendor/bin/phpstan analyse -c %q --error-format=raw --no-progress --no-interaction --memory-limit=%q' "$dirm/phpstan-presettle.neon" "$mem"

  regression_lock_high
  regression_run "$root" "$cmd" "$out" "$min"; rc=$?
  regression_unlock

  counts=$(phpstan_counts "$out"); n=${counts%%|*}; ids=${counts#*|}
  if [ "$rc" -eq 124 ]; then
    echo "phpstan: 시간 초과(${min}분) — 중단, 오류 ${n}줄까지 부분 출력 (${ids:-식별자 없음}) — 전체 출력: $out"
  elif [ "$rc" -ne 0 ] && [ "$rc" -ne 1 ]; then
    echo "phpstan: 비정상 종료 rc=$rc — 분석 실패 가능, 오류 ${n}줄 (${ids:-식별자 없음}) — 전체 출력: $out"
  else
    echo "phpstan: rc=$rc 오류 ${n}줄 (${ids:-식별자 없음}) — 전체 출력: $out"
  fi
}

# CLEAN+UPHELD 뒤 정착 전에 보던 것 4종을 셸이 보고 한 줄씩 낸다. 표시만 한다 — 모두 spec 성공 기준 밖이라
# 막으면 run 이 교착된다. 해당 없는 항목(테스트·도구·이슈 변경 없음)은 줄을 내지 않는다. WORKTREE 가 없으면 빈 값.
presettle_checks() {
  local root host tests out rc counts issues py
  root=$(worktree_of "$1/00-spec.md")
  [ -n "$root" ] && [ -d "$root" ] || return 0

  # 접속 정보라 값은 출력하지 않는다 — loopback 여부만
  if [ ! -f "$root/.env" ]; then
    echo ".env DB 호스트: .env 없음"
  else
    host=$(sed -nE 's/\r$//; s/^[[:space:]]*database\.default\.hostname[[:space:]]*=[[:space:]]*//p' "$root/.env" | tail -1 \
           | sed -E "s/[[:space:]]+#.*$//; s/[[:space:]]+$//; s/^[\"']//; s/[\"']$//")
    case "$host" in
      "") echo ".env DB 호스트: database.default.hostname 없음" ;;
      localhost|127.*|::1|'[::1]') echo ".env DB 호스트: loopback" ;;
      *) echo ".env DB 호스트: loopback 아님(값 비표시) — 정착 전 확인" ;;
    esac
  fi

  tests=$(git -C "$root" ls-files -co --exclude-standard -- '*DocblockCitationTest.php' '*EnvParityTest.php' 2>/dev/null)
  if [ -n "$tests" ] && [ -f "$root/vendor/bin/phpunit" ]; then
    out=$(cd "$root" && timeout 600 vendor/bin/phpunit --no-coverage --filter 'DocblockCitationTest|EnvParityTest' 2>&1); rc=$?
    counts=$(phpunit_counts "$out")
    if [ "$rc" -eq 0 ]; then echo "phpunit DocblockCitation·EnvParity: OK (${counts:-수치 없음})"
    else echo "phpunit DocblockCitation·EnvParity: 실패 exit=$rc (${counts:-수치 없음})"; fi
  elif [ -n "$tests" ]; then
    echo "phpunit DocblockCitation·EnvParity: vendor/bin/phpunit 없음 — 못 돌림"
  fi

  # --check 는 읽기 전용이다 — 인자 없이 돌리면 ISS-LIST.md 를 재생성해 worktree 를 바꾼다
  issues=$(git -C "$root" -c core.quotepath=off status --porcelain --untracked-files=all 2>/dev/null | cut -c4- \
           | sed 's/^.* -> //; s/^"//; s/"$//' | grep -c '^docs/wbs/issue/')
  if [ "$issues" -gt 0 ] && [ -f "$root/docs/wbs/tools/iss-list.py" ]; then
    py=$(command -v python 2>/dev/null || command -v python3 2>/dev/null || true)
    if [ -z "$py" ]; then
      echo "iss-list.py --check: python 없음 — 못 돌림 (이슈 파일 변경 ${issues}건)"
    else
      out=$(cd "$root" && timeout 300 "$py" docs/wbs/tools/iss-list.py --check 2>&1)
      echo "iss-list.py --check: [ERR] $(printf '%s\n' "$out" | grep -c '\[ERR\]')건 (이슈 파일 변경 ${issues}건)"
    fi
  fi

  phpstan_presettle_line "$1" "$root"
}

# 요청서·참조문서(docs/wbs/issue/request/)는 커밋하지 않는 로컬 폴더라 메인 트리에만 있고, 요청서는 그 경로를
# 레포 루트 기준 상대경로로 적는다. 러너 cwd 는 ~/.claude 라 그대로 두면 엉뚱한 곳으로 풀려 find 로 샌다(ISS-694).
# 요청이 그 경로를 가리키면 폴더와 .git 디렉토리(= 메인 트리, worktree 는 .git 파일)를 가진 레포 루트를 찾는다.
REQUEST_REL_RE='docs[\/]wbs[\/]issue[\/]request'
request_base_root() {
  local d root=""
  if [ -n "${CODE_LOOP_BASE_ROOT:-}" ]; then
    root="$CODE_LOOP_BASE_ROOT"
  else
    printf '%s' "$1" | grep -qE "$REQUEST_REL_RE" || return 0
    for d in "${CODE_LOOP_WORKS_DIR:-/c/Works}"/*/; do
      if [ -d "${d}docs/wbs/issue/request" ] && [ -d "${d}.git" ]; then
        root="${d%/}"
        break
      fi
    done
  fi
  [ -n "$root" ] || return 0
  # Read 도구가 읽는 형식(C:/…)으로 넘긴다
  command -v cygpath >/dev/null 2>&1 && root=$(cygpath -m "$root")
  printf '%s' "$root"
}

# 이슈 종료 로그·시트 동기화 — run_loop 의 EXIT trap 이 부른다. 정상 종료는 ISSUE_OUTCOME 이 판정을 갖고 오고,
# 나머지는 종료 코드로 가른다 (0 완료 · 1 실패 · 2 크기 게이트 · 3 반환, run_loop 주석과 같은 표)
issue_end() {
  local rc="$1" outcome="${ISSUE_OUTCOME:-}"
  [ -n "${ISSUE_DIR:-}" ] && [ -s "$ISSUE_DIR/ISSUE" ] || return 0
  if [ -z "$outcome" ]; then
    case "$rc" in
      2) outcome="크기 게이트 초과(TOO-LARGE) — 받지 않음, /taskflow:plan 경로" ;;
      3) outcome="반환(착수 불가) — 코드 변경 없음" ;;
      *) outcome="중단 (rc=$rc) — 재개: code-loop.sh --resume $ISSUE_RUN" ;;
    esac
  fi
  bash "$ISSUE_SH" end "$ISSUE_DIR" "$outcome"
}

run_loop() {
  local request="$1" run="$2" resume="${3:-}" dir="$STATE_DIR/$2"
  mkdir -p "$dir"
  # 중단(return·한도 exit·TERM)도 run.log 에 끝을 남긴다 — 없으면 tail -f 로 보는 쪽이 멈춤과 진행을 못 가른다.
  # run_loop 는 tee_run 이 띄운 백그라운드 서브셸에서 돌아 trap 이 러너 본체로 새지 않는다
  loop_finished=""
  # 이슈 종료 로그는 어떤 경로로 끝나든 남긴다 — trap 은 run_loop 가 돌아간 뒤 돌아 지역변수가 없으므로 전역으로 넘긴다
  ISSUE_DIR="$dir" ISSUE_RUN="$run" ISSUE_OUTCOME=""
  trap 'rc=$?; [ -n "$loop_finished" ] || echo "=== $(date "+%F %T") code-loop 종료 (abort=$rc)"; issue_end "$rc"' EXIT
  trap 'exit 143' TERM
  echo "=== $(date '+%F %T') code-loop 시작 (run=$run perm=$PERM)"
  echo "=== 결과문서: $dir"
  # 재개 = 사람이 권한 거부를 판단했다. 남겨 두면 status 가 진행 중인 run 을 거부 상태로 읽는다
  rm -f "$dir/BLOCKED.md"
  # 판정 lib 가 없으면 크기 게이트를 읽을 수 없다 — spec 스텝을 태우기 전에 멈춘다
  if ! declare -F code_loop_gate >/dev/null; then
    echo "!!! GATE 판정 lib 를 못 읽었다: $GATE_LIB — 중단"
    return 1
  fi

  local common="결과문서 디렉토리: $dir
루프 계약 SSOT = $CLAUDE_HOME/custom-plugin/taskflow/references/review-contract.md (루프 계약 절) · 흐름 = $CMD_DIR/code.md · 결과문서 규약 SSOT = $CMD_DIR/code-loop.md
필요한 문서는 직접 Read 한다. 머지·push 하지 않는다."
  # 요청서 상대경로의 기준 — resume 은 요청 원문이 없으므로 첫 기동 때 찾은 값을 run 에 남겨 읽는다
  local base_root=""
  [ -n "$request" ] && base_root=$(request_base_root "$request")
  if [ -n "$base_root" ]; then
    printf '%s\n' "$base_root" > "$dir/BASE_ROOT"
  else
    base_root=$(cat "$dir/BASE_ROOT" 2>/dev/null)
  fi
  if [ -n "$base_root" ]; then
    echo "=== 요청 상대경로 기준: $base_root"
    common="$common
요청에 나오는 상대경로(docs\\wbs\\issue\\request\\…)는 메인 트리 $base_root 기준이다 — worktree 에는 없는 로컬 폴더다. find 로 찾지 말고 $base_root/ 에 붙여 Read 한다."
  fi
  # 이슈 문서 기록은 spec 보다 먼저 한다(메인 트리는 쓰지 않는다). resume 은 첫 기동 때 이미 했다 (요청 원문도 없다)
  if [ -n "$request" ] && [ ! -e "$dir/ISSUE_STARTED" ]; then
    bash "$ISSUE_SH" start "$dir" "$request"
    : > "$dir/ISSUE_STARTED"
  fi

  # ── 1단계: 범위 확정 + worktree ───────────────────────────────────────
  VENDOR_BG_PID="" VENDOR_BG_WT="" VENDOR_BG_LOG=""
  if [ ! -s "$dir/00-spec.md" ]; then
    local gate_rule
    if [ "$CRITERIA_CAP" = 0 ]; then
      gate_rule="  GATE: OK          (성공 기준 상한 없음 — CODE_LOOP_CRITERIA_CAP=0. TOO-LARGE 를 쓰지 않는다)"
    else
      gate_rule="  GATE: OK          (성공 기준 ${CRITERIA_CAP}개 이하 — 진행)
  GATE: TOO-LARGE   ($((CRITERIA_CAP + 1))개 이상 — /taskflow:plan 으로 넘길 것)"
    fi
    local spec_body="$common

루프 계약의 1단계(범위 확인)와 크기 게이트를 그대로 수행해 $dir/00-spec.md 를 쓴다.
담을 것: 요청 · 성공 기준(검증 가능하게) · 테스트 범위(케이스 단위) · 비목표 ·
커밋 type·scope · worktree 경로 · 형식 변경이면 파급면·결함면.
worktree 는 여기서 실제로 만들고 그 절대 경로를 문서에 박는다. 그와 별개로
기계 판독용으로 정확히 한 줄 추가한다 (dev 반환분을 셸이 재검증할 때 쓴다):
  WORKTREE: {절대경로}
성공 기준에는 1부터 번호를 매기고, 그 개수를 기계 판독용 한 줄로 따로 쓴다 (dev 반환의
기준별 증거를 셸이 대조할 때 쓴다):
  CRITERIA: {성공 기준 개수}
성공 기준 중 '이 변이에서 red' 를 요구하는 것의 개수를 한 줄로 쓴다 (없으면 0). 변이는 셸이
실 소스에 직접 가해 확인한다 — 테스트 안에서 변이를 흉내 내는 방식은 판별력이 0 이 된다(ISS-694):
  MUTATIONS: {변이 기준 개수}
대상 코드가 이미 있어 원문을 지금 확정할 수 있으면 변이마다 한 줄씩 완성형으로 쓴다 — 그러면 dev 는 이 줄을
다시 쓰지 않는다(셸이 spec·dev 양쪽 줄을 다 읽는다). 새로 짤 코드면 MUTATIONS 개수만큼 dev 가 쓴다:
  MUTATION: {파일 상대경로} | {원문 조각} ==> {변이 조각} | {vendor/bin/phpunit 명령 또는 python -m pytest 명령}
원문 조각은 한 줄이고 그 파일 안에서 유일해야 한다 — 여러 곳에 있으면 셸이 '모호' 로 해석 불가 처리하고,
줄바꿈을 넣은 조각은 찾지 못한다. 여러 줄 변경이면 그 변경을 대표하는 고유한 한 줄을 고른다.
변이 조각은 실제로 넣을 코드 그대로다. 삭제는 \`==>\` 뒤를 비운다 — \`(삭제)\` 같은 괄호 설명문은 해석 불가로 돌려보낸다.
전체 회귀(전체 unit 등 오래 걸리는 명령)는 성공 기준에 넣지 않는다. 기계 판독 줄로 쓰면 셸이 리뷰 CLEAN 뒤·적대적
검증 전에 worktree 에서 분할 없이 1회 직접 돌린다 (명령마다 한 줄, 없으면 쓰지 않는다):
  REGRESSION: {vendor/bin/phpunit 명령 또는 python -m pytest 명령}
수정을 허용하는 경로를 기계 판독용 한 줄로 쓴다 (worktree 루트 기준 glob, 쉼표 구분, * 는 / 도 넘는다 —
테스트 파일 경로도 넣는다). 셸이 이 밖의 변경을 리뷰어와 결과문서에 드러낸다:
  SCOPE_FILES: {glob}, {glob}
vendor 는 러너가 채운다(vendor-pool.sh ensure) — vendor 를 junction·symlink 로 링크하지 않는다.
개발자·리뷰어의 모델을 기계 판독용 한 줄로 쓴다 (위험 영역은 러너가 따로 올린다):
  TIER: sonnet | opus   — sonnet 은 로직 변경이 없거나 이미 검증된 처방을 그대로 반복하는 국소 수정만
판단이 서지 않으면 TIER: opus 를 쓴다.
구현할 것이 없으면(코드 작업이 남지 않았거나 사용자 결정·§3 판단이 미결) worktree·00-spec.md 를 만들지 않고
$dir/RESULT.md 에만 남긴다. 판정 줄은 정확히 한 줄 \`## 판정: 미착수\` 이고 그 아래에 이유와 재진입 조건을 적는다 —
러너는 이것을 실패가 아니라 반환으로 기록한다.
마지막 줄에 기계 판독용으로 정확히 한 줄을 쓴다:
$gate_rule

구현 요청:
$request"
    # 요청이 기존 worktree 를 WORKTREE: 줄로 이미 정해 왔으면 vendor 하드링크(4.6만 파일 · ~72초)를
    # spec 과 겹쳐 돌린다 — 직렬로 돌리면 매 run spec 구간에 그대로 더해진다. 그동안 spec 이
    # 반쯤 링크된 vendor 를 보지 않게 vendor 명령을 막는다.
    VENDOR_BG_PID="" VENDOR_BG_WT="" VENDOR_BG_LOG=""
    local req_wt
    req_wt=$(printf '%s\n' "$request" | grep -E '^[[:space:]]*WORKTREE:' | tail -1 | sed -E 's/^[[:space:]]*WORKTREE:[[:space:]]*//; s/[[:space:]]+$//')
    if [ -n "$req_wt" ] && [ -f "$req_wt/composer.lock" ] && [ -f "$CLAUDE_HOME/bin/vendor-pool.sh" ]; then
      VENDOR_BG_WT="$req_wt"; VENDOR_BG_LOG=$(mktemp)
      bash "$CLAUDE_HOME/bin/vendor-pool.sh" ensure "$req_wt" > "$VENDOR_BG_LOG" 2>&1 &
      VENDOR_BG_PID=$!
      echo "--- $(date '+%T') [vendor] ensure (bg): $req_wt"
      spec_body="$spec_body

(러너 공지) 이 worktree 의 vendor 는 지금 러너가 채우는 중이다. 이 단계에서는 vendor 를 쓰는
명령(phpunit · spark · phpstan · composer)을 실행하지 않는다 — 범위 확정에는 필요 없다."
    fi
    # 종료 코드: 0 완료 · 1 실패 · 2 크기 게이트(TOO-LARGE) · 3 반환(착수 불가, 코드 변경 없음)
    local spec_rc=0
    run_step spec "$M_SPEC" "" "$dir/00-spec.md" "$spec_body" || spec_rc=$?
    vendor_bg_join
    if [ "$spec_rc" = 3 ]; then
      echo "=== $(date '+%F %T') 반환(착수 불가) — 코드 변경 없이 종료. 판정·재진입 조건: $dir/RESULT.md"
      return 3
    elif [ "$spec_rc" != 0 ]; then
      echo "!!! 1단계 실패 — 중단"
      return 1
    fi
  fi

  # 세 갈래다. 판정 줄이 없으면 진행하지 않는다 (fail-closed, code-loop.md §VERDICT 계약).
  case "$(code_loop_gate "$dir/00-spec.md")" in
    OK) ;;
    TOO-LARGE)
      echo "=== 크기 게이트: 성공 기준 $((CRITERIA_CAP + 1))개 이상 — 이 커맨드로 받지 않는다. (상한 CODE_LOOP_CRITERIA_CAP=$CRITERIA_CAP)"
      echo "=== /taskflow:plan 경로를 쓴다. spec: $dir/00-spec.md"
      return 2 ;;
    *)
      echo "!!! 00-spec.md 에 GATE 판정 줄이 없다 — 크기 게이트를 못 받았다. 중단 (spec: $dir/00-spec.md)"
      return 1 ;;
  esac

  # 이 아래 스텝들이 코드를 쓸 수 있게 한다. gate-enforce.sh 의 plan-before 게이트는
  # 세션 SID8 로 REGISTRY 를 찾는데, 스텝마다 새 프로세스라 매번 새 SID8 이 나와
  # 원천적으로 닿지 못한다. 그 대신 이 경로의 00-spec.md 를 §계획으로 인정한다.
  # 변수는 포인터일 뿐이고 통과 판정은 hook 이 파일 실재와 GATE: OK 로 한다
  # (SSOT = custom-plugin/taskflow/hooks/gate-enforce.sh plan-before 절)
  export CODE_LOOP_SPEC="$dir/00-spec.md"

  if [ "$TIER_MODE" = auto ]; then
    tier_init "$dir/00-spec.md"
  else
    echo "=== 등급: 자동 결정 꺼짐(CODE_LOOP_TIER=$TIER_MODE) — dev=$M_DEV rev=$M_REV adv=$M_ADV"
  fi

  # vendor 는 에이전트 재량에 두지 않고 러너가 채운다. 에이전트가 원본
  # vendor 로 junction 을 걸면 `git worktree remove --force` 가 그걸 따라가 원본을 지운다.
  local spec_worktree
  spec_worktree=$(worktree_of "$dir/00-spec.md")
  if [ -n "$VENDOR_BG_WT" ] && [ -n "$spec_worktree" ] \
     && [ "$(norm_path "$VENDOR_BG_WT")" = "$(norm_path "$spec_worktree")" ]; then
    echo "--- [vendor] spec 과 겹쳐 이미 채웠다: $spec_worktree"
  elif [ -n "$spec_worktree" ] && [ -f "$spec_worktree/composer.lock" ]; then
    [ -n "$VENDOR_BG_WT" ] && echo "--- [vendor] spec 이 요청과 다른 worktree 를 골랐다 — 직렬 ensure 로 폴백"
    if [ -f "$CLAUDE_HOME/bin/vendor-pool.sh" ]; then
      echo "--- [vendor] ensure: $spec_worktree"
      bash "$CLAUDE_HOME/bin/vendor-pool.sh" ensure "$spec_worktree" \
        || echo "!!! [vendor] ensure 실패 — vendor 없이 진행한다 (기계검사는 도구가 없으면 skip)"
    else
      echo "!!! [vendor] vendor-pool.sh 없음 — ensure skip"
    fi
  fi

  # ── dev-loop ──────────────────────────────────────────────────────────
  local n nn verdict="" stall=""
  n=0
  [ -s "$dir/dev-01.md" ] || wt_mark "$dir" 00
  while :; do
    n=$((n + 1))
    if [ "$DEV_CAP" -gt 0 ] && [ "$n" -gt "$DEV_CAP" ]; then break; fi
    nn=$(printf '%02d' "$n")
    echo "=== dev-loop 라운드 $n/$(cap_label "$DEV_CAP")"
    tier_escalate "$n" 0

    if [ ! -s "$dir/dev-$nn.md" ]; then
      local prev_rev="" whys=""
      if [ "$n" -gt 1 ]; then
        local pn; pn=$(printf '%02d' $((n - 1)))
        if grep -q '^REGRESSION_RESULT: RED' "$dir/reg-$pn.md" 2>/dev/null; then
          prev_rev="직전 지적: 리뷰는 CLEAN 이었으나 셸이 돌린 회귀 명령이 red 다 — $dir/reg-$pn.md 의 실패 목록(전체 출력은 거기 적힌 .log)을 읽고 고친다. 회귀 명령은 셸이 리뷰 뒤에 다시 돌린다."
        else
          prev_rev="직전 지적: $dir/rev-$pn.md 를 읽고 전건 처리한다."
        fi
        whys=$(ls "$dir"/dev-*.md 2>/dev/null | tr '\n' ' ')
      fi
      local dev_body="$common

너는 이 라운드의 개발자다. 앞 라운드를 기억하지 못하므로 문서로만 이어받는다.
먼저 $dir/00-spec.md 를 읽어 범위·성공 기준·비목표·worktree 경로를 확인한다.
${whys:+앞 라운드 기록: $whys — 각 파일의 WHY 섹션만 읽는다. 전문은 읽지 않는다.}
$prev_rev

구현 후 $dir/dev-$nn.md 를 쓴다. 섹션:
  FILES / TESTS / NOTES / BASELINE(착수 전·반환 전 같은 명령) / CRITERIA / WHY
CRITERIA 에는 00-spec.md 성공 기준마다 한 줄씩 \`{번호}: {실행한 명령·확인 방법} → {실제 결과}\`
를 적는다. 셸이 기준마다 줄이 있는지 대조하고, 없거나 안 했다고 적힌 기준은 리뷰 전에 되돌린다.
WHY 에는 무엇을 왜 그렇게 했는지 + 남겨둔 선택지와 이유 + 반박(REBUTTED)이면 근거
3종(도달 불가 / 상위 처리 / 비목표 매칭) 중 무엇인지를 적는다. 다음 라운드의 나는
이 WHY 만 보므로 여기 없으면 없는 것이다.
코드만 쓴다 — 커밋하지 않는다."
      if ! run_step "dev-$nn" "$M_DEV" "$(agent_tools "$AGENT_DIR/step-developer.md")" "$dir/dev-$nn.md" \
           "$(step_prompt "$AGENT_DIR/step-developer.md" "$dev_body")"; then
        echo "!!! dev-$nn 실패 — 중단"
        return 1
      fi
      dev_blocked "$dir" "$nn" && return "$BLOCKED_EXIT"
      # 셸 독립 재검증 — 이번에 새로 반환된 dev-$nn.md 만 검증한다. resume 으로
      # 기존 파일을 다시 만난 경우는 이전 프로세스에서 이미 통과했다고 간주한다
      local gate_rc=0
      verify_gate "$dir" "$nn" "$common" || gate_rc=$?
      [ "$gate_rc" = "$BLOCKED_EXIT" ] && return "$BLOCKED_EXIT"
      [ "$gate_rc" = 0 ] || return 1
      wt_mark "$dir" "$nn"
    fi

    # 리뷰어 2인 병렬 + 합본 — adv-loop 의 BROKEN 재진입도 같은 함수를 쓴다
    review_round "$dir" "$nn" "$n" "$common" || return 1

    verdict=$(verdict_of "$dir/rev-$nn.md")
    echo "=== 라운드 $n 판정: ${verdict:-(VERDICT 줄 없음)}"
    case "$verdict" in
      CLEAN*)
        # 리뷰 CLEAN 이어도 셸 회귀가 red 면 dev 로 되돌린다 (정규 캡 계상). BROKEN 은 dev 가 못 고치니 멈춘다
        local reg_rc=0
        regression_gate "$dir" "$nn" || reg_rc=$?
        [ "$reg_rc" = 0 ] && break
        [ "$reg_rc" = "$BLOCKED_EXIT" ] && return "$BLOCKED_EXIT"
        verdict="FINDINGS (셸 회귀 red — reg-$nn.md)"
        if [ "$DEV_CAP" -gt 0 ] && [ "$n" -eq "$DEV_CAP" ]; then
          echo "=== 캡 $DEV_CAP 소진 — 회귀 red 를 잔여로 넘긴다"
        fi ;;
      FINDINGS*)
        if [ "$DEV_CAP" -gt 0 ] && [ "$n" -eq "$DEV_CAP" ]; then
          echo "=== 캡 $DEV_CAP 소진 — 적대적 게이트를 돌리지 않는다 (깰 것이 없다)"
        elif stall=$(stall_reason "$dir" "$n"); then
          echo "=== 정체 정지 — $stall. 라운드를 더 열지 않는다"
          break
        fi ;;
      *)
        echo "!!! VERDICT 줄이 없다 — 계약 위반. 중단"
        return 1 ;;
    esac
  done

  # ── adv-loop ──────────────────────────────────────────────────────────
  local adv_verdict="(skipped)" adv_capped=""
  case "$verdict" in
    CLEAN*)
      local m mm nn2 undecided=0
      m=0
      while :; do
        m=$((m + 1))
        if [ "$ADV_CAP" -gt 0 ] && [ "$m" -gt "$ADV_CAP" ]; then break; fi
        mm=$(printf '%02d' "$m")
        echo "=== adv-loop $m/$(cap_label "$ADV_CAP")"
        tier_escalate "$n" "$(adv_broken_count "$dir")"
        if [ ! -s "$dir/adv-$mm.md" ]; then
          local adv_body="$common

리뷰어들이 통과시킨 클린을 깬다. 입력:
  대조 기준      $dir/00-spec.md
  클린 판정 근거  $dir/rev-*.md 전문 (REBUTTED-ACCEPTED 포함)
  변경·BASELINE  $dir/dev-*.md + worktree diff
재현 없이 지적하지 않는다. 재현한 것은 성공 기준 밖이어도 잔여 의심으로 내리지 않는다
(adversary.md §\"재현된 이탈은 기준 밖이어도 BROKEN\"). UPHELD 면 \`재현된 이탈: 없음\` 줄을 쓴다.
결과를 $dir/adv-$mm.md 에 쓰고 마지막 줄에 정확히 한 줄:
  VERDICT: UPHELD           (못 깼다 — 시도 나열 필수)
  VERDICT: BROKEN           (깼다 — 재현 명령·출력 필수)
  VERDICT: BROKEN-UNDECIDED (입력이 부족해 판정 못 함)"
          if ! run_step "adv-$mm" "$M_ADV" "$(agent_tools "$AGENT_DIR/adversary.md")" "$dir/adv-$mm.md" \
               "$(step_prompt "$AGENT_DIR/adversary.md" "$adv_body")"; then
            echo "!!! adv-$mm 실패 — 중단"
            return 1
          fi
        fi
        adv_verdict=$(verdict_of "$dir/adv-$mm.md")
        echo "=== adv 판정: ${adv_verdict:-(없음)}"
        if [ "${adv_verdict%% *}" = UPHELD ] && has_reproduced_deviation "$dir/adv-$mm.md"; then
          adv_verdict="BROKEN (재현된 이탈 — 셸 승격)"
          echo "=== UPHELD 인데 재현된 이탈이 적혀 있다 — BROKEN 으로 승격"
        fi
        case "$adv_verdict" in
          UPHELD*)
            break ;;
          BROKEN-UNDECIDED*)
            # 입력 조립이 틀린 것이지 코드 문제가 아니다 — 회차(m)·캡에 넣지 않고 같은 회차로 재스폰한다.
            # 조립이 계속 틀리면 무한 재스폰이 되므로 별도 카운터로 ADV_UNDECIDED_CAP 번까지만
            undecided=$((undecided + 1))
            if [ "$undecided" -gt "$ADV_UNDECIDED_CAP" ]; then
              echo "=== BROKEN-UNDECIDED 재스폰 ${ADV_UNDECIDED_CAP}회 소진 — 게이트를 닫는다 (adv-$mm.md 보존)"
              break
            fi
            rm -f "$dir/adv-$mm.md"
            echo "=== 입력 조립 오류 — 회차·캡에 넣지 않고 재스폰 ($undecided/$ADV_UNDECIDED_CAP)"
            m=$((m - 1))
            continue ;;
          BROKEN*)
            # 캡 회차에서 깨면 고칠 기회를 더 주지 않는다 — 재진입하면 수정분을 확인할 adv 회차가 없어
            # 아무도 반증하지 않은 수정이 남는다. worktree 는 손대지 않고 그대로 둔다
            if [ "$ADV_CAP" -gt 0 ] && [ "$m" -ge "$ADV_CAP" ]; then
              adv_capped="$m/$ADV_CAP"
              echo "=== adv 캡 도달 ($adv_capped) — dev 재진입 없이 종료"
              break
            fi
            # code.md: BROKEN 수정분은 반드시 리뷰 1라운드를 거친다. 그 라운드는 정규 캡에
            # 계상한다 — 게이트 캡이 정규 캡을 늘리는 통로가 되면 클린 직전에 라운드가 무한히 열린다
            n=$((n + 1))
            if [ "$DEV_CAP" -gt 0 ] && [ "$n" -gt "$DEV_CAP" ]; then
              echo "=== 정규 캡 소진 — 재현물을 잔여로 넘긴다"
              break
            fi
            echo "=== BROKEN — dev-loop 재진입 (라운드 $n, 정규 캡 계상)"
            tier_escalate "$n" "$(adv_broken_count "$dir")"
            nn2=$(printf '%02d' "$n")
            local fix_body="$common
적대적 검증이 깼다: $dir/adv-$mm.md 의 재현 명령·출력을 읽고 고친다.
범위는 $dir/00-spec.md 그대로다. $dir/dev-$nn2.md 를 쓴다 (FILES/TESTS/NOTES/BASELINE/CRITERIA/WHY).
CRITERIA 는 정규 라운드와 같다 — 셸이 같은 재검증(CRITERIA·BASELINE·변이)을 돌린다."
            # dev-loop 의 dev 스텝과 같은 재개 가드. 없으면 --resume 이 끝난 수정을
            # 다시 태우고, 그때 덮이는 것은 코드가 아니라 **판정**이다 — adv 수정분이
            # "FILES: 없음"(고칠 코드가 없다)으로 끝나는 경우가 있고, 그 판정이 사라지면
            # 왜 안 고쳤는지가 함께 사라진다.
            if [ ! -s "$dir/dev-$nn2.md" ]; then
              if ! run_step "dev-$nn2(adv)" "$M_DEV" "$(agent_tools "$AGENT_DIR/step-developer.md")" "$dir/dev-$nn2.md" \
                   "$(step_prompt "$AGENT_DIR/step-developer.md" "$fix_body")"; then
                echo "!!! adv 수정 실패 — 중단"
                return 1
              fi
              dev_blocked "$dir" "$nn2" && return "$BLOCKED_EXIT"
              local gate_rc=0
              verify_gate "$dir" "$nn2" "$common" || gate_rc=$?
              [ "$gate_rc" = "$BLOCKED_EXIT" ] && return "$BLOCKED_EXIT"
              [ "$gate_rc" = 0 ] || return 1
              wt_mark "$dir" "$nn2"
            else
              echo "--- [dev-$nn2(adv)] 기존 산출물 재사용 ($(wc -c < "$dir/dev-$nn2.md") bytes)"
            fi
            # adversary 수정분도 반드시 리뷰를 거친다 — 안 그러면 아무도 안 본 변경이
            # 클린을 달고 남는다 (adversary 는 깨는 역할이지 판정 역할이 아니다)
            review_round "$dir" "$nn2" "$n" "$common" adv || return 1
            verdict=$(verdict_of "$dir/rev-$nn2.md")
            echo "=== adv 수정분 리뷰 판정: ${verdict:-(VERDICT 줄 없음)}"
            case "$verdict" in
              CLEAN*)
                # 수정분도 셸 회귀를 거친다. red 면 정규 루프로 되돌리지 않고 잔여로 닫는다 (아래 * 와 같은 이유)
                local reg_rc=0
                regression_gate "$dir" "$nn2" || reg_rc=$?
                [ "$reg_rc" = "$BLOCKED_EXIT" ] && return "$BLOCKED_EXIT"
                if [ "$reg_rc" -ne 0 ]; then
                  verdict="FINDINGS (셸 회귀 red — reg-$nn2.md)"
                  echo "=== adv 수정분 회귀 red — 잔여로 넘기고 게이트를 닫는다"
                  break
                fi ;;   # 통과 — 다음 adv 회차로
              *)
                # 정규 루프로 되돌리지 않는다. 게이트 캡이 정규 캡을 늘리는 통로가 되면
                # 클린 직전에 라운드가 무한히 열린다 (code.md 와 같은 이유)
                echo "=== adv 수정분에 지적 잔존 — 잔여로 넘기고 게이트를 닫는다"
                break ;;
            esac
            ;;
          *)
            echo "!!! adv VERDICT 줄이 없다 — 계약 위반. 중단"
            return 1 ;;
        esac
      done ;;
  esac

  # ── 반환 ──────────────────────────────────────────────────────────────
  local result_body="$common

$dir 의 결과문서 전부를 읽고 메인 세션에 돌려줄 $dir/RESULT.md 를 쓴다.
담을 것: 변경 요약(파일·무엇을) · 라운드 로그(dev 라운드 수 · adv 회차 · 각 VERDICT · $dir/TIER.md 의 등급 이력) ·
잔여 핸드오프(범위밖·Low·재현물) · worktree 경로와 커밋 여부.
이것만 메인이 읽는다 — 여기 없는 것은 메인에 존재하지 않는다. 간결하게 쓴다."
  if ! run_step result "$M_SUM" "" "$dir/RESULT.md" "$result_body"; then
    echo "!!! RESULT.md 생성 실패"
  fi

  local final_outside
  final_outside=$(scope_violations "$dir")
  if [ -n "$final_outside" ] && [ -s "$dir/RESULT.md" ] && ! grep -q '^> \[§3 범위 변경\]' "$dir/RESULT.md"; then
    { echo "> [§3 범위 변경] spec SCOPE_FILES 밖 수정 — 정착 전에 범위 확장 여부를 결정해야 한다:"
      printf '%s\n' "$final_outside" | sed 's/^/>   - /'
      echo
      cat "$dir/RESULT.md"; } > "$dir/RESULT.md.tmp" && mv -f "$dir/RESULT.md.tmp" "$dir/RESULT.md"
    echo "=== [§3 범위 변경] SCOPE_FILES 밖 수정 $(printf '%s\n' "$final_outside" | grep -c .)건 — RESULT.md 맨 위에 올림"
  fi

  # 마지막 dev 의 BASELINE 이 assertion 0 이면 이 CLEAN 은 실행 증거가 없다. 판정은 막지 않고
  # 정착 전에 반드시 보이게 맨 위에 올린다.
  local last_dev
  last_dev=$(ls "$dir"/dev-*.md 2>/dev/null | sort | tail -1)
  if [ -n "$last_dev" ] && [ -s "$dir/RESULT.md" ] && ! grep -q '^> \[미검증\]' "$dir/RESULT.md" \
     && awk '/^BASELINE:/{f=1} f&&/^[A-Z][A-Z-]*:/&&!/^BASELINE:/{exit} f' "$last_dev" \
          | grep -vE '(Errors|Failures): [1-9]' | grep -qE "$MUTATION_VACUOUS_RE"; then
    { echo "> [미검증] 마지막 dev 의 BASELINE 이 assertion 0건(전건 skip 등) — 이 판정은 실행 증거 없이 났다. 정착 전에 실행 환경을 갖춰 다시 돌린다."
      echo
      cat "$dir/RESULT.md"; } > "$dir/RESULT.md.tmp" && mv -f "$dir/RESULT.md.tmp" "$dir/RESULT.md"
    echo "=== [미검증] BASELINE assertion 0 — RESULT.md 맨 위에 올림"
  fi

  # 리뷰 인용 수치를 재실행으로 확인 못 한 건은 재검토를 태우지 않았다 — 정착 전에 보이게만 한다
  if [ -s "$dir/HOLD.md" ] && [ -s "$dir/RESULT.md" ] && ! grep -q '^> \[판정 보류\]' "$dir/RESULT.md"; then
    { echo "> [판정 보류] 리뷰가 인용한 테스트 수치를 셸 재실행으로 확인하지 못했다 $(sort -u "$dir/HOLD.md" | grep -c .)건 — $dir/HOLD.md"
      echo
      cat "$dir/RESULT.md"; } > "$dir/RESULT.md.tmp" && mv -f "$dir/RESULT.md.tmp" "$dir/RESULT.md"
    echo "=== [판정 보류] 리뷰 인용 수치 재실행 요약 없음 — RESULT.md 맨 위에 올림"
  fi

  case "$verdict/$adv_verdict" in
    CLEAN*/UPHELD*)
      if [ -s "$dir/RESULT.md" ] && ! grep -q '^> \[정착 전 점검\]' "$dir/RESULT.md"; then
        local checks
        checks=$(presettle_checks "$dir")
        if [ -n "$checks" ]; then
          { echo "> [정착 전 점검] 표시만 한다 — 판정·정착을 막지 않는다"
            printf '%s\n' "$checks" | sed 's/^/>   - /'
            echo
            cat "$dir/RESULT.md"; } > "$dir/RESULT.md.tmp" && mv -f "$dir/RESULT.md.tmp" "$dir/RESULT.md"
          echo "=== [정착 전 점검] $(printf '%s\n' "$checks" | grep -c .)항목 — RESULT.md 맨 위에 올림"
        fi
      fi ;;
  esac

  # CLEAN+UPHELD 가 아니면 첫 줄에서 드러낸다 — 본문만 읽고 정착하면 남은 지적이 클린처럼 넘어간다.
  # 다른 배너보다 뒤에 올려 항상 첫 줄이 되게 한다
  case "$verdict/$adv_verdict" in
    CLEAN*/UPHELD*) ;;
    *)
      if [ -s "$dir/RESULT.md" ] && ! grep -q '^> \[미수렴\]' "$dir/RESULT.md"; then
        { echo "> [미수렴] dev=$verdict adv=$adv_verdict${adv_capped:+ (adv 캡 도달 $adv_capped)}${stall:+ — 정체 정지: $stall. 더 돌려도 수렴하지 않는다, 남은 지적·반박은 사람이 판정한다}"
          echo
          cat "$dir/RESULT.md"; } > "$dir/RESULT.md.tmp" && mv -f "$dir/RESULT.md.tmp" "$dir/RESULT.md"
        echo "=== [미수렴] dev=$verdict adv=$adv_verdict${adv_capped:+ (adv 캡 도달 $adv_capped)} — RESULT.md 맨 위에 올림"
      fi ;;
  esac

  echo "=== $(date '+%F %T') code-loop 종료 (dev=$verdict adv=$adv_verdict)"
  case "$verdict/$adv_verdict" in
    CLEAN*/UPHELD*) ISSUE_OUTCOME="완료 (dev=$verdict adv=$adv_verdict) — 정착 대기" ;;
    *)              ISSUE_OUTCOME="미수렴 (dev=$verdict adv=$adv_verdict${adv_capped:+, adv 캡 도달})" ;;
  esac
  loop_finished=1
  if [ -s "$dir/RESULT.md" ]; then
    echo
    echo "───────── RESULT.md ─────────"
    cat "$dir/RESULT.md"
    [ -z "$adv_capped" ] || return "$ADV_CAP_EXIT"
    return 0
  fi
  echo
  echo "!!! RESULT.md 없음 — 이어서: code-loop.sh --resume $run"
  ls -1 "$dir" 2>/dev/null | sed 's/^/    /'
  return 1
}

# 루프 출력을 run.log 에 남기고 stdout 으로 미러링한다.
#
# 왜 tee 가 아니라 파일 우선인가:
#   `code-loop.sh … | head` 처럼 호출자가 stdout 을 일찍 닫으면 tee 가 SIGPIPE 로
#   죽고 그 다음 루프까지 죽는다. 수십 분짜리 루프가 조용히 중단되는 것이 최악이므로
#   루프는 파일에만 쓰고, stdout 은 tail 이 미러링한다. tail 이 죽어도 루프는 산다.
#
# 백그라운드로 띄우면 stdout 은 호출한 쪽으로 가버려 터미널에 아무것도 안 뜬다 —
# 그때 진행을 볼 창구가 이 파일이다 (tail -f).
tee_run() {
  local run="$1"; shift
  local dir="$STATE_DIR/$run" log="$STATE_DIR/$run/run.log"
  mkdir -p "$dir"
  acquire_run_lock "$dir" || return 1
  echo "로그: $log"
  : >> "$log"
  run_loop "$@" >> "$log" 2>&1 &
  local pid=$! rc
  # 잠금은 이 셸이 아니라 루프 프로세스를 가리킨다 — 호출한 셸이 먼저 죽어도 루프는 살아
  # 있으므로, 그때 잠금이 죽은 것으로 읽히면 같은 run 에 두 번째 루프가 붙는다
  echo "$pid" > "$dir/.lock/pid"
  # --pid 는 GNU coreutils 기능이다. 없으면 미러링을 포기하고 루프만 돌린다 —
  # 진행은 tail -f 로 따로 볼 수 있으므로 미러링 실패가 루프를 막아선 안 된다
  tail -n +1 -f --pid="$pid" "$log" 2>/dev/null || true
  wait "$pid"; rc=$?
  rm -f "$dir/.lock/pid"
  rmdir "$dir/.lock" 2>/dev/null
  return "$rc"
}

# 한 run 에는 루프 프로세스 하나만 붙는다 — 진행 중인 run 에 --resume 이 한 번 더 들어오면
# dev 스텝 두 개가 같은 worktree 를 동시에 고쳐 클래스 중복선언 등으로 둘 다 죽을 수 있다.
# mkdir 은 원자적이라 동시 기동 경합에서도 하나만 이긴다. 잠금을 쥔 PID 가 이미 죽었으면
# (강제 종료 잔재) 넘겨받는다.
acquire_run_lock() {
  local lock="$1/.lock" holder
  if mkdir "$lock" 2>/dev/null; then
    echo "$$" > "$lock/pid"
    return 0
  fi
  holder=$(cat "$lock/pid" 2>/dev/null)
  if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then
    echo "!!! 이미 실행 중인 run 이다 (PID $holder) — 중복 기동 거부: $1"
    echo "    진행 상황: tail -f $1/run.log"
    return 1
  fi
  echo "--- 죽은 잠금 인수 (PID ${holder:-기록 없음})"
  echo "$$" > "$lock/pid"
}

case "${1:-}" in
  ""|-h|--help)
    usage ;;
  status)
    cmd_status ;;
  --resume)
    if [ -z "${2:-}" ]; then
      echo "run 이름이 필요하다. 목록 = code-loop.sh status"; exit 1
    fi
    if [ ! -s "$STATE_DIR/$2/00-spec.md" ]; then
      echo "재개 불가 (00-spec.md 없음): $2"; exit 1
    fi
    tee_run "$2" "" "$2" resume ;;
  *)
    RUN="$(date '+%Y%m%d-%H%M%S')-$(make_slug "$1")"
    tee_run "$RUN" "$1" "$RUN" ;;
esac
