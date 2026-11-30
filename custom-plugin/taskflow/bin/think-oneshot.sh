#!/usr/bin/env bash
# think-oneshot.sh — THINK 의 요청 1건을 헤드리스 `claude -p` 1회로 처리한다 (최대 6레인 병렬)
#
# 범위:
#   doc 모드(기본) — 결정·결과 기록과 ISS 등재.
#   measure 모드   — 위에 더해 측정(phpunit·phpstan 등)과 요청서 발행.
#   재판정·결정 올리기는 대화형 THINK 가 그대로 맡는다.
#
# 왜 셸이 커밋하나:
#   모델은 문서만 고치고 커밋하지 않는다. 커밋 규칙(PII 가드·Docblock·iss-list·domain-map·
#   develop 조상 SHA·메시지 형식)과 요청서 발행 규칙은 프롬프트가 아니라 아래 게이트가 강제한다.
#
# 왜 run 과 settle 을 나누나:
#   정착 측정 창이 열려 있으면 develop 에 문서 커밋을 넣지 않는다. 창 상태는 메시지로만 오므로
#   run 은 레인 브랜치에 커밋까지만 하고, settle 은 창이 닫힌 걸 아는 쪽이 부른다. develop ff 자체는 OPS 가 한다.
#
# 레인 (최대 THINK_ONESHOT_LANES):
#   레인 1 = $WT (wip/think-oneshot), 레인 N = $WT-N (wip/think-oneshot-N). 레인마다 잠금 1개.
#   레인 선택 · 대상 겹침 검사 · ISS 번호 예약 · settle rebase 는 전역 잠금 하나 안에서 직렬로 한다.
#   대상 겹침은 실행 중인 레인과 develop 에 아직 안 들어간 레인 둘 다와 본다.
#
# 요청서 발행 (measure):
#   모델이 끝나자마자 이 run 이 바꾼 PUBLISH 파일과 그 파일이 인용한 ref/ 사본을 검사한다. 문제 있는 것은 격리하고
#   이전본을 되돌린다. 커밋하지 않고 끝나는 모든 경로(거부 · 반환 · 측정불일치 · 시간 초과 · TERM/INT/HUP)에서는
#   모델 프로세스 트리를 먼저 끝내고 남은 발행분을 회수한다. 이미 있던 근거 사본은 고치지 않는다(md5 로 고정된다).
#
# 사용:
#   think-oneshot.sh init [--lane N]              레인 worktree 준비 (레인마다 1회)
#   think-oneshot.sh run [--lane N] <요청파일>     요청 1건 처리 → 레인 브랜치 커밋 (develop 반영 안 함)
#   think-oneshot.sh settle [--lane N]            레인 커밋을 그때의 develop 위로 rebase · 재검사 → ff 대상 출력 (ff 는 OPS)
#                                                 N 생략 = ff 대기 레인, 없으면 첫 미정착 레인. 한 번에 레인 1개
#   think-oneshot.sh discard --yes [--lane N]     develop 에 안 간 커밋을 버린다 (패치는 run 폴더에 남김, 기본 레인 1)
#   think-oneshot.sh status                       레인별 상태와 최근 run
#   think-oneshot.sh restore <run 폴더>           커밋 안 한 run 의 회수본(withdrawn/)을 요청서 폴더로 되돌린다 (발행 게이트 재검사)
#
# 요청 파일 머리(첫 빈 줄 전까지, 모두 선택):
#   MODE: measure                  measure 모드. 없으면 doc 모드
#   MEASURE_DIR: <경로>            measure 모드 필수 — $VERIFY_ROOT/<한 단계>, 안에 setup.sh
#   TARGETS: ISS-1299, FEAT-003-04 실행 중이거나 develop 에 아직 안 들어간 레인과 겹치면 기다린다.
#                                  없으면 직렬(그런 레인이 하나라도 있으면 기다린다)
#   KIND: FEAT                     FEAT 문서 기록 — docs/wbs/feature/** (FEAT-LIST.md 포함)도 고칠 수 있다. 없으면 ISS
#                                  FEAT run 끼리는 FEAT-LIST.md 를 같이 고치므로 늘 겹친다(TARGETS 에 FEAT-LIST 를 더한다)
#   NEW_ISS: <개수>                새 ISS 등재 수 — 번호를 전역 예약해 프롬프트에 넣는다. 없으면 새 ISS 금지
#   PUBLISH: <이름>[, <이름>]      measure 모드에서 발행할 요청서 (docs/wbs/issue/request/ 아래).
#                                  본문의 ref/ 경로 · req<번호>…txt 이름은 request/ref/ 에 그대로 있어야 한다.
#                                  사본을 인용한 줄은 사본 1개 + md5 1~2개(CRLF · LF 값)이고, 그중 하나가 맞아야 한다.
#                                  이미 있는 사본은 고치지 않는다(고치면 거부). 인용 검사는 run 이 더한 줄만, 백슬래시 경로도 인용으로 본다
#
# 종료 코드: 0 성공 / 1 사용·준비 오류 / 3 모델이 범위 밖으로 반환 / 4 게이트 거부(커밋 안 함)
#           5 모델 실행 실패·시간 초과·레이트 리밋 / 6 측정불일치(커밋 안 함) / 7 settle 보류
#           8 빈 레인 없음(미반영 커밋 레인뿐이면 바로)·대상 겹침 대기 초과 / 9 restore 충돌(아무것도 안 씀)
#           129·130·143 HUP·INT·TERM
#
# 환경변수: THINK_ONESHOT_MODEL(기본 opus) · THINK_ONESHOT_EFFORT(기본 xhigh) · THINK_ONESHOT_TIMEOUT_MIN(기본 doc 60 · measure 180)
#           THINK_ONESHOT_PERM(기본 auto) · THINK_ONESHOT_LANES(기본 6) · THINK_ONESHOT_WAIT_MIN(기본 30)
#           THINK_ONESHOT_REPO · THINK_ONESHOT_WT · THINK_ONESHOT_STATE · THINK_ONESHOT_BASE
#           THINK_ONESHOT_VERIFY_ROOT · THINK_ONESHOT_MEASURE_ROOT
set -uo pipefail

CLAUDE_HOME="$HOME/.claude"
REPO="${THINK_ONESHOT_REPO:-/c/Works/hongcafe_local_athena}"
WT="${THINK_ONESHOT_WT:-$CLAUDE_HOME/worktrees/think-oneshot}"
STATE="${THINK_ONESHOT_STATE:-$CLAUDE_HOME/state/think-oneshot}"
BASE="${THINK_ONESHOT_BASE:-develop}"
MODEL="${THINK_ONESHOT_MODEL:-opus}"
EFFORT="${THINK_ONESHOT_EFFORT:-xhigh}"
PERM="${THINK_ONESHOT_PERM:-auto}"
LANES="${THINK_ONESHOT_LANES:-6}"
WAIT_MIN="${THINK_ONESHOT_WAIT_MIN:-30}"
VERIFY_ROOT="${THINK_ONESHOT_VERIFY_ROOT:-$CLAUDE_HOME/docs/hongcafe_local_athena/output/verification}"
MEASURE_ROOT="${THINK_ONESHOT_MEASURE_ROOT:-$CLAUDE_HOME/worktrees/think-measure}"
REQDIR="$REPO/docs/wbs/issue/request"
BIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCKLIB="$BIN_DIR/lib/regression-lock.sh"
. "$BIN_DIR/lib/claude-run.sh"

# 고칠 수 있는 경로 — 이 밖의 변경이 하나라도 있으면 커밋하지 않는다
DEC_FILE=docs/wbs/phases/2026-08-11-90-decisions-remaining.md   # 결정 등재 파일 — phases/ 에서 이 1개만 연다(결정 10)
ALLOW_RE='^(docs/wbs/issue/.+|docs/wbs/tools/iss-domain-map\.tsv|docs/wbs/phases/2026-08-11-90-decisions-remaining\.md)$'
ALLOW_FEAT_RE='^(docs/wbs/issue/.+|docs/wbs/tools/iss-domain-map\.tsv|docs/wbs/phases/2026-08-11-90-decisions-remaining\.md|docs/wbs/feature/.+)$'   # KIND: FEAT
ISS_README=docs/wbs/issue/README.md   # '**예외 도메인:**' 줄 = IssueDocsPiiGuardTest 예외 도메인 정본
ISS_LIST=docs/wbs/issue/ISS-LIST.md
DMAP=docs/wbs/tools/iss-domain-map.tsv
PUB_RE='^claude_iss[0-9]+(s[1-9][0-9]*)?_[a-z]{3}[0-9]{2}\.txt$'   # s<N> = 같은 날 보완판
PUB_FEAT_RE='^claude_feat[0-9]+(s[1-9][0-9]*)?_[a-z]{3}[0-9]{2}\.txt$'   # KIND: FEAT 에서만 (ISS 이름도 그대로 받는다)

PY=$(command -v python 2>/dev/null || command -v python3 2>/dev/null || true)
LANE="" LWT="" BR="" LST="" LOCKED="" GM="" run="" OWN="" PUB_ARMED="" PUB_KEEP="" PUB_BEFORE="" PUB_GATED="" PUB_TOLD="" PUB_STORED="" PUB_CHANGED="" CPID="" RUN_ID=""

# ── 레인 ─────────────────────────────────────────────────────────────────
lane_br() { if [ "$1" = 1 ]; then echo wip/think-oneshot; else echo "wip/think-oneshot-$1"; fi; }
lane_st() { if [ "$1" = 1 ]; then echo "$STATE"; else echo "$STATE/lane-$1"; fi; }
set_lane() { # $1 = 레인 번호
  LANE="$1"; BR=$(lane_br "$1"); LST=$(lane_st "$1")
  if [ "$1" = 1 ]; then LWT="$WT"; else LWT="$WT-$1"; fi
}
lane_ok() { case "$1" in [1-9]|[1-9][0-9]) [ "$1" -le "$LANES" ] ;; *) return 1 ;; esac; }

die() { echo "!!! $1" >&2; exit "${2:-1}"; }
g() { git -C "$LWT" "$@"; }

# 레인 잠금 — 잡는 쪽은 모두 전역 잠금 안에서 잡으므로 죽은 잠금 인수에 경합이 없다
try_lock() {
  mkdir -p "$LST"
  if mkdir "$LST/.lock" 2>/dev/null; then echo $$ > "$LST/.lock/pid"; LOCKED="$LST"; return 0; fi
  local h; h=$(cat "$LST/.lock/pid" 2>/dev/null)
  if [ -n "$h" ] && kill -0 "$h" 2>/dev/null; then return 1; fi
  echo "--- 레인 $LANE 죽은 잠금 인수 (PID ${h:-기록 없음})"
  rm -f "$LST/.lock/targets"; echo $$ > "$LST/.lock/pid"; LOCKED="$LST"
}
lock() { try_lock || die "레인 $LANE 이 실행 중이다 (PID $(cat "$LST/.lock/pid" 2>/dev/null))"; }
unlock() { [ -n "$LOCKED" ] || return 0; rm -f "$LOCKED/.lock/pid" "$LOCKED/.lock/targets"; rmdir "$LOCKED/.lock" 2>/dev/null; LOCKED=""; }

# 전역 잠금 — 레인 선택 · ISS 예약 · settle rebase 를 직렬로. 잠금과 죽은 잠금 회수(.reclaim)는 회귀 잠금 lib 를
# 자리만 $STATE/.gm 으로 바꿔 쓴다. 모델이 잡는 회귀 잠금 자리로 새지 않게 export 하지 않는다
REGRESSION_LOCK="$STATE/.gm" REGRESSION_LOCK_POLL_SEC=2
export -n REGRESSION_LOCK REGRESSION_LOCK_POLL_SEC
. "$LOCKLIB" || { echo "!!! 잠금 lib 없음: $LOCKLIB" >&2; exit 1; }
gm_lock() { regression_lock "think-oneshot 전역"; GM=1; }
gm_unlock() { [ -n "$GM" ] || return 0; regression_unlock; GM=""; }
trap 'trap "" TERM INT HUP; run_reap; pub_withdraw; unlock; gm_unlock' EXIT   # 회수 도중 신호로 회수 · 잠금 해제가 끊기지 않게
# run 이 띄우고 남긴 프로세스 회수 — 모델이 백그라운드로 띄운 측정 사슬은 claude 가 끝나도 남아 게이트 대기 · 자원을 쥔다
# (1412 run 1 실측: 사슬 bash 가 고아로 남고 PGID 는 네이티브 claude 경계에서 끊긴다). 그래서 모델 환경에 run 꼬리표
# THINK_ONESHOT_RUN_ID(run 폴더명 + 셸 PID)를 넣고, 그 꼬리표와 정확히 같은 프로세스만 끝낸다 — 다른 run 은 값이 다르고
# 다른 세션은 꼬리표가 없어 건드리지 않는다. 회수 시점은 모델이 끝난 직후(게이트 · 커밋 전 — 사슬이 검사 뒤에 쓰지 못하게)와
# EXIT(신호 경로 · 그 사이 새로 뜬 것). 트리 종료(taskkill //T)는 쓰지 않는다 — Windows 부모 PID 는 재사용돼 남의 프로세스가
# 자식으로 잡힐 수 있다. MSYS 가 보는 run 의 프로세스는 모두 꼬리표를 물려받으므로 하나씩 끝낸다(자기 winpid 만 //F).
# 공용 데몬(fsmonitor · gpg/ssh-agent)은 꼬리표를 물려받아도 run 의 것이 아니라 남긴다
REAP_KEEP_RE='fsmonitor--daemon|gpg-agent|ssh-agent'
run_reap() {
  [ -n "$RUN_ID" ] || return 0
  local p w n=0 i
  for i in 1 2; do   # 회수 도중 부모가 막 띄운 자식까지
    for p in $(grep -lzxF "THINK_ONESHOT_RUN_ID=$RUN_ID" /proc/[0-9]*/environ 2>/dev/null | sed 's#^/proc/##; s#/environ$##'); do
      [ "$p" = "$$" ] || [ "$p" = "$BASHPID" ] || ! kill -0 "$p" 2>/dev/null && continue
      tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | grep -qE "$REAP_KEEP_RE" && continue
      w=$(cat "/proc/$p/winpid" 2>/dev/null)
      kill -KILL "$p" 2>/dev/null; [ -n "$w" ] && taskkill //F //PID "$w" > /dev/null 2>&1; n=$((n + 1))
    done
  done
  [ "$n" = 0 ] || echo "--- 남은 프로세스 회수: run 꼬리표 $RUN_ID · ${n}개"
}
# 바깥 신호(호출 쪽 시간 초과 · Ctrl-C)로 끝날 때 — 모델 트리를 먼저 끝내야 회수 뒤에 다시 쓰지 않는다.
# CPID(서브셸)의 자식 = claude_with_timeout 의 timeout. 거기에 TERM 을 주면 lib 의 트리 회수를 그대로 탄다
# timeout 을 띄우기 전이면 자식이 없다 — 그때는 서브셸 자체를 끝낸다(아직 모델이 없다).
# 커밋 전이면 레인 worktree 를 기준으로 되돌린다(다음 run 이 미커밋 변경으로 레인을 건너뛰지 않게)
# 기동 직후 신호(timeout 이 자식을 기록하기 전)는 lib 의 .stop/.pid 로 잡는다 — claude_with_timeout 주석
on_sig() {
  trap '' TERM INT HUP
  if [ -n "$CPID" ]; then
    local k; : > "$run/claude.stop"; k=$(msys_tree "$CPID" 1)
    if [ -n "$k" ]; then kill -TERM $k 2>/dev/null; else kill -TERM "$CPID" 2>/dev/null; fi
    wait "$CPID" 2>/dev/null
    k=$(cat "$run/claude.pid" 2>/dev/null); [ -n "$k" ] && kill -0 "$k" 2>/dev/null && kill_tree "$k"
  fi
  PUB_GATED="" PUB_TOLD=""   # 게이트 결과는 믿지 않는다 — 그룹 신호면 검사 자식이 죽어 OWN · 판정이 비었을 수 있다
  if [ -n "$LOCKED" ] && [ -n "$run" ] && [ -n "${base:-}" ] && [ "$PUB_KEEP" != 1 ]; then
    restore "$run" "$base"; mark "$run" "signal $1"
  fi
  echo "!!! 신호로 중단 ($1)" >&2; exit "$1"
}
sig_arm() { trap 'on_sig 143' TERM; trap 'on_sig 130' INT; trap 'on_sig 129' HUP; }
sig_arm

ahead() { git -C "$REPO" rev-list --count "$BASE..$BR" 2>/dev/null || echo 0; }
mark() { [ -n "${1:-}" ] && [ -d "$1" ] && echo "$2" > "$1/STATE"; }

# ── 검사 (run 게이트와 settle 재검사가 같이 쓴다) ──────────────────────────
chk_isslist() { # $1 = 출력 파일. ISS-LIST 재생성 후 --check, [ERR] 0건이어야 통과
  [ -n "$PY" ] || { echo "python 없음" > "$1"; return 1; }
  ( cd "$LWT" && timeout 300 "$PY" docs/wbs/tools/iss-list.py && timeout 300 "$PY" docs/wbs/tools/iss-list.py --check ) > "$1" 2>&1 || return 1
  ! grep -q '\[ERR\]' "$1"
}
# stdin = 더한 줄. 원문 이메일 개수 — IssueDocsPiiGuardTest 와 같은 판정(로컬부가 * 로 끝나면 · 예외 도메인이면 통과).
# 예외 도메인은 $ISS_README 의 '**예외 도메인:**' 줄에서 읽는다. 줄이 없으면 예외 없이 센다(막는 쪽)
feat_emails() {
  local ex l d
  ex=$(sed -n 's/\r$//; /^\*\*예외 도메인:\*\*/{p;q}' "$LWT/$ISS_README" 2>/dev/null | grep -oE '`[^`]+`' | tr -d '`' | tr 'A-Z' 'a-z')
  grep -oE '[A-Za-z0-9._%+*-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' | while IFS=@ read -r l d; do
    case "$l" in *\*) continue ;; esac
    printf '%s\n' "$ex" | grep -qxF "$(printf '%s' "$d" | tr 'A-Z' 'a-z')" && continue
    echo x
  done | wc -l | tr -d ' '
}
chk_phpunit() { # $1 = 테스트 파일 / $2 = 출력 파일 / $3 = 상한 초(기본 600)
  [ -f "$LWT/vendor/bin/phpunit" ] || { echo "vendor/bin/phpunit 없음 — init 을 다시 돌린다" > "$2"; return 1; }
  ( cd "$LWT" && timeout "${3:-600}" php vendor/bin/phpunit --no-coverage "$1" ) > "$2" 2>&1
}

# stdin 텍스트의 SHA 꼴 토큰 중 이 레포 커밋으로 풀리는 것을 "anc <토큰>"(develop 조상) / "non <토큰>" 으로 낸다.
# 풀리지 않는 토큰(BE 등 다른 레포 SHA)은 내지 않는다 — CommitCitationAncestryGuardTest 도 docs 는 안 본다.
sha_class() {
  tr -c '0-9A-Za-z' '\n' | grep -xE '[0-9a-f]{7,40}' | grep '[a-f]' | grep '[0-9]' | sort -u \
    | while read -r t; do
        c=$(git -C "$REPO" rev-parse -q --verify "$t^{commit}" 2>/dev/null) || continue
        if git -C "$REPO" merge-base --is-ancestor "$c" "$BASE"; then echo "anc $t"; else echo "non $t"; fi
      done
}
# stdin 의 diff 에서 추가된 줄의 SHA 중 develop 조상이 아닌 것
bad_shas() { grep '^+' | grep -v '^+++' | sha_class | sed -n 's/^non //p'; }

commit_msg_problem() { # $1 = 메시지. 문제 없으면 빈 출력
  local m="$1" n
  [ -n "$m" ] || { echo "COMMIT 줄 없음"; return; }
  case "$m" in "docs(wbs): "*) ;; *) echo "제목 접두가 'docs(wbs): ' 가 아님"; return ;; esac
  n=$(printf '%s' "$m" | "$PY" -c 'import sys; print(len(sys.stdin.buffer.read().decode("utf-8")))' 2>/dev/null || printf '%s' "$m" | wc -m)
  [ "$n" -le 72 ] || { echo "제목 ${n}자 (72자 초과)"; return; }
  printf '%s' "$m" | grep -qE '[0-9]{8}-[0-9]{6}' && { echo "run ID 꼴(YYYYMMDD-HHMMSS) 포함"; return; }
  printf '%s' "$m" | grep -qiE 'co-authored-by|claude-session' && { echo "서명 줄 포함"; return; }
}

fm_iss() { # $1 = 이슈 문서. frontmatter `이슈:` 값 (frontmatter · 키가 없으면 빈 출력)
  awk 'NR == 1 { if ($0 !~ /^---/) exit; next } { sub(/\r$/, "") } /^---/ { exit } /^이슈:/ { sub(/^이슈:[ \t]*/, ""); print; exit }' "$1" 2>/dev/null
}

# 실값 비밀이 있으면 0 — AKIA · sk- · PEM 본문 · `키 = 값`.
#   PEM = `-----BEGIN … -----` 헤더 바로 뒤(같은 줄 `\n` 뒤 = JSON 한 줄 키, 또는 다음 줄 — 들여쓰기 · Proc-Type/DEK-Info ·
#   빈 줄 1개 허용)에 40자+ base64 본문. 헤더만 든 검사 스크립트 줄과, 헤더에서 떨어진 SHA 같은 줄은 본문이 아니다.
#   `키 = 값` 은 따옴표를 벗긴 값이 6자 이상이고 참조 · 패턴 꼴이 아닐 때 실값이다. 참조 · 패턴 꼴 = `$`(변수 · ${ · $( ) ·
#   문자 클래스 [..] · 반복 {n,} · \S \w \d \s(맨 앞 · ( [ | 뒤, 또는 뒤에 수량자) · .* .+ .? · 맨 앞 ^ · (..|..) 교대.
#   `?` `(` `|` `*` 하나 든 실제 비밀번호(S3cr3t?Pass1 · Xy7!(kq9Z))는 실값으로 잡는다 — 근거 사본 검사 스크립트 오탐만 걷는다
SECRET_PATTERN_RE='\$|\[[^]]*\]|\{[0-9]+,?[0-9]*\}|(^|[(|[])\\[SsWwDd]|\\[SsWwDd][*+?{]|\.[*+?]|^\^|\([^)]*\|[^)]*\)'
#   레포 합성 고정값 꼴(`zz` + 이슈번호 + 짧은 접미 · 예 zz1394-a · zz1354-hermes-pw)은 실값이 아니다.
#   따옴표 없는 값은 쿼리 꼴 `&이름=` 앞에서 끊고 끝 구두점(] ' " ; , ))을 뗀다 — 뒤따르는 `&이름=값` 은 따로 검사한다
pub_secret() { # $1 = 파일
  local v synth='^zz[0-9]{3,5}(-[a-z][a-z0-9]{0,7}){0,4}$' amp='^([^&]*)&[A-Za-z_][A-Za-z0-9_]*='
  grep -qE 'AKIA[0-9A-Z]{16}|sk-[A-Za-z0-9_-]{20,}' "$1" && return 0
  awk '{ sub(/\r$/, ""); l = $0; sub(/^[ \t]+/, "", l) }
    l ~ /-----BEGIN [A-Z0-9 ]+-----/ {
      if (match(l, /-----BEGIN [A-Z0-9 ]+-----(\\n|[ \t])+[A-Za-z0-9+\/=]+/)) {
        s = substr(l, RSTART, RLENGTH); sub(/^.*-----(\\n|[ \t])+/, "", s); if (length(s) >= 40) { f = 1; exit }
      }
      h = 1; b = 0; next }
    h && l ~ /^(Proc-Type|DEK-Info):/ { next }
    h && l == "" && !b { b = 1; next }
    h && l ~ /^[A-Za-z0-9+\/=]+$/ && length(l) >= 40 { f = 1; exit }
    { h = 0 }
    END { exit !f }' "$1" && return 0
  while IFS= read -r v; do
    v=${v#*=}; v=${v#"${v%%[![:space:]]*}"}
    case "$v" in
      \"*) v=${v#\"}; v=${v%%\"*} ;;
      \'*) v=${v#\'}; v=${v%%\'*} ;;
      *) [[ $v =~ $amp ]] && v=${BASH_REMATCH[1]}
         v=${v%"${v##*[!]\'\";,)]}"} ;;
    esac
    printf '%s' "$v" | grep -qE "$SECRET_PATTERN_RE" && continue
    [[ $v =~ $synth ]] && continue
    [ ${#v} -ge 6 ] && return 0
  done < <({ cat "$1"; sed -E 's/&([A-Za-z_][A-Za-z0-9_]*=)/ \1/g' "$1"; } \
           | grep -oiE "(password|passwd|secret|api[_-]?key|token)[[:space:]]*=[[:space:]]*(\"[^\"]*\"|'[^']*'|[^[:space:]]+)")
  return 1
}

# 발행 파일 내용 검사(이메일 · 키 · 호스트) — 요청서와 근거 사본 공통. 문제 없으면 빈 출력
pub_content() { # $1 = 파일
  local f="$1" h
  grep -qE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' "$f" && { echo "이메일(PII)"; return; }
  pub_secret "$f" && { echo "키 · 비밀값"; return; }
  h=$(grep -oE '(^|[^0-9.])([0-9]{1,3}\.){3}[0-9]{1,3}($|[^0-9.])' "$f" | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' \
      | grep -vxE '127\.0\.0\.1|0\.0\.0\.0' | head -1)
  [ -z "$h" ] || { echo "호스트 $h (127.0.0.1 밖)"; return; }
  grep -qiE 'amazonaws\.com|ncloud|ntruss' "$f" && { echo "외부 호스트(amazonaws · ncloud)"; return; }
}
# 요청서 변이 절의 red team 사전 점검 표식(THINK 합의) — 문제 없으면 빈 출력, 있으면 사유 1구.
#   변이 절 = `변이 —` 머리 줄 다음부터 `red team(adv)` 머리 줄 전까지. 그 안 어디든 표식 줄 하나와
#   바로 아래 들여쓴 항목 줄(`  - <대상> → <우회 꼴> · …`) 1개 이상. 절 안의 다른 줄(MUTATIONS · 변이 뜻 …)은 상관없다.
#   `red team(adv)` 머리 줄이 없으면 절 끝을 모르므로 변이 절 없음(fail-closed). 첫 항목보다 깊게 들여쓴 하위 글머리는 항목이 아니다
REDTEAM_MARK='red team 사전 점검:'
redteam_problem() { # $1 = 요청서
  awk -v mark="$REDTEAM_MARK" '
    { sub(/\r$/, "") }
    !sec { if ($0 ~ /^[ \t#]*변이 —/) sec = 1; next }
    /^[ \t#]*red team\(adv\)/ { end = 1; exit }
    st == 1 {
      if ($0 !~ /^[ \t]+- /) { st = 2; next }
      d = match($0, /[^ \t]/); if (!lvl) lvl = d; else if (d > lvl) next
      n++; s = $0; sub(/^[ \t]+- [ \t]*/, "", s)
      i = index(s, "→"); w = length("→"); if (i == 0) { i = index(s, "->"); w = 2 }
      l = substr(s, 1, i - 1); r = substr(s, i + w); gsub(/[ \t]/, "", l); gsub(/[ \t]/, "", r)
      if (!bad && (i == 0 || l == "" || r == "")) bad = n
      next
    }
    st == 0 { x = $0; sub(/^[ \t]*(- )?/, "", x); if (index(x, mark) == 1) st = 1 }
    END {
      if (!sec || !end) print "변이 절 없음"; else if (!st) print "표식 줄 없음"; else if (!n) print "항목 0"
      else if (bad) print "항목 꼴 불일치(" bad "번째 항목)"
    }' "$1" 2>/dev/null || echo "요청서를 못 읽었다"
}
ref_paths() { grep -oiE '(^|[^A-Za-z0-9_])ref/[A-Za-z0-9._/-]+' | sed -E 's#^[^A-Za-z0-9_]?[Rr][Ee][Ff]/#ref/#' | sort -u; }   # stdin 의 ref/ 경로(대소문자 무시)
# stdin 의 사본 이름 토큰(req<번호>…txt) → ref/<이름>. ref/ 접두 없이 써도 사본은 request/ref/ 에 그 이름으로 있어야 한다
# (경로의 일부로 붙은 것은 ref_paths 가 본다)
req_names() { grep -oiE '(^|[^A-Za-z0-9_./\\-])req[0-9]+[A-Za-z0-9._-]*\.txt' | grep -oiE 'req[0-9]+[A-Za-z0-9._-]*\.txt' | sed 's#^#ref/#' | sort -u; }
cite_paths() { local s; s=$(tr -s '\\/' '//'); { printf '%s\n' "$s" | ref_paths; printf '%s\n' "$s" | req_names; } | grep . | sort -u; }

# 요청서 1개 검사 — 내용 + 근거 사본 인용. 문제 없으면 빈 출력
#   인용된 사본(ref/ 경로 · req<번호>…txt 이름, 백슬래시 경로 포함)은 request/ref/ 에 있어야 한다.
#   사본을 인용한 줄(어느 꼴이든)은 사본 1개 + md5 1~2개(CRLF 값 · LF 환산 값)이고, 그중 하나가 실제 md5 와 같아야 한다.
#   인용 검사는 이 run 이 더한 줄만 본다 — 이미 있던 요청서를 PUBLISH 로 이어 쓸 때 옛 줄(md5 없던 시절)로 거부하지 않는다
pub_problem() { # $1 = 파일 / $2 = run 전 판(없으면 전체가 새 줄)
  local f="$1" old="${2:-}" ln p want got q oldn=""
  [ -f "$old" ] && oldn=$(tr -d '\r' < "$old")
  p=$(pub_content "$f"); [ -z "$p" ] || { echo "$p"; return; }
  local cue='[Rr][Ee][Ff][/\\]|[Rr][Ee][Qq][0-9]'   # 인용 후보가 아닌 줄은 fork 없이 건너뛴다(줄마다 fork 면 Cygwin 에서 파일당 수십 초)
  while IFS= read -r ln || [ -n "$ln" ]; do
    [[ "$ln" =~ $cue ]] || continue
    ln="${ln%$'\r'}"
    [ -n "$oldn" ] && grep -qxF -- "$ln" <<< "$oldn" && continue
    p=$(printf '%s\n' "$ln" | cite_paths); [ -n "$p" ] || continue
    for q in $p; do
      case "$q" in *..*) echo "근거 사본 경로에 .. : $q"; return ;; esac
      [ -f "$REQDIR/$q" ] || { echo "근거 사본 없음: $q"; return; }
    done
    want=$(printf '%s\n' "$ln" | grep -oE '(^|[^0-9a-fA-F])[0-9a-f]{32}($|[^0-9a-fA-F])' | grep -oE '[0-9a-f]{32}')
    [ "$(printf '%s\n' "$p" | wc -l)" = 1 ] && case "$(printf '%s\n' "$want" | grep -c .)" in 1|2) true ;; *) false ;; esac \
      || { echo "근거 사본 인용은 한 줄에 사본 1개 + md5 1~2개: $(echo $p)"; return; }
    got=$(md5sum "$REQDIR/$p" | cut -c1-32)
    printf '%s\n' "$want" | grep -qxF "$got" || { echo "근거 사본 md5 불일치: $p (인용 $(echo $want) · 실제 $got)"; return; }
  done < "$f"
}

# 요청서 폴더 스냅샷 — "md5  상대경로" 줄. md5sum 한 번으로 하위 폴더(ref/)까지 본다
snap_req() { ( cd "$REQDIR" 2>/dev/null || exit 0; shopt -s globstar nullglob; md5sum -- ** 2>/dev/null ) | sort; }

# 발행분 하나를 REQDIR 밖 run 폴더로 옮기고, run 전에 있던 판이 있으면 되돌린다. OWN 에서 뺀다
pub_pull() { # $1 = REQDIR 상대 경로 / $2 = 보관 폴더 이름(quarantine · withdrawn)
  # 0 = 보관하고 치움 · 2 = 보관 못 하고 이전본으로 덮어 치움 · 1 = 못 치움(그 자리에 남음 — OWN 에 둔다)
  local x o="" rc=0 b="$run/pub-before/$1"
  mkdir -p "$run/$2/$(dirname "$1")"
  if cp -p "$REQDIR/$1" "$run/$2/$1"; then
    if [ -f "$b" ]; then cp -p "$b" "$REQDIR/$1"; else rm -f "$REQDIR/$1"; fi || rc=1
  elif [ -f "$b" ] && cp -p "$b" "$REQDIR/$1"; then
    rc=2; echo "!!! 보관 실패 — 이전본으로 덮어써 이 run 판은 버렸다: $REQDIR/$1" | tee -a "$run/WARN.md" >&2
  elif [ ! -f "$b" ] && mv "$REQDIR/$1" "$run/$2/$1"; then :
  else rc=1
  fi
  [ "$rc" = 2 ] || [ "$rc" = 1 ] || PUB_STORED="$PUB_STORED $2"
  [ "$rc" = 1 ] && { echo "!!! 보관 실패 — $REQDIR/$1 이 그 자리에 남았다(직접 확인 필요)" | tee -a "$run/WARN.md" >&2; return 1; }
  for x in $OWN; do [ "$x" = "$1" ] || o="$o $x"; done; OWN="${o# }"
  return "$rc"
}

# 이 run 이 바꾼 발행분 — OWN = 바뀐 PUBLISH 파일 + 그 파일이 인용한 사본 중 바뀐 것. PUB_CHANGED = 바뀐 전부
pub_own() {
  local p q
  PUB_CHANGED=$(comm -13 <(printf '%s\n' "$PUB_BEFORE") <(snap_req) | cut -c35-)
  OWN=""
  for p in $PUBLISH; do printf '%s\n' "$PUB_CHANGED" | grep -qxF "$p" && OWN="$OWN $p"; done
  local f; local -a src=()
  for p in $OWN; do src+=("$REQDIR/$p"); done
  for p in $PUBLISH; do for f in "$run/quarantine/$p" "$run/withdrawn/$p"; do [ -f "$f" ] && src+=("$f"); done; done
  for f in "${src[@]}"; do
    for q in $(cite_paths < "$f"); do
      # 대소문자 무시 비교는 awk — MSYS grep 은 -i -F -x 조합에서 abort(134)한다
      q=$(printf '%s\n' "$PUB_CHANGED" | awk -v q="$q" 'tolower($0) == tolower(q) { print; exit }'); [ -n "$q" ] || continue
      case " $OWN " in *" $q "*) ;; *) OWN="$OWN $q" ;; esac
    done
  done
  OWN="${OWN# }"
}

# run 전에도 있었고 이전본 사본이 없는 파일 = 이미 있던 근거 사본. md5 로 인용되므로 고치지 않는다 — 되돌릴 판도 없다
pub_fixed() { printf '%s\n' "$PUB_BEFORE" | cut -c35- | grep -qxF "$1" && [ ! -f "$run/pub-before/$1" ]; }

# 요청서 발행 게이트 — 모델이 끝나자마자, 어떤 종료 경로보다 먼저 돈다.
# OWN 을 하나도 빼지 않고 검사해 문제 있는 것은 전부 격리한 뒤 거부한다. 이미 있던 근거 사본을 고쳤으면 거부하되,
# 되돌릴 판이 없으니 비밀값이 든 경우에만 격리하고 아니면 그 자리에 둔다
pub_gate() {
  local p q r bad="" PUB_Q=""
  pub_own; PUB_GATED=1
  while IFS= read -r q; do
    [ -n "$q" ] || continue
    case " $OWN " in *" $q "*) continue ;; esac
    r=$(pub_content "$REQDIR/$q" 2>/dev/null)
    echo "!!! 경고: PUBLISH 밖 요청서가 바뀌었다: $q${r:+ — 내용 검사: $r} (다른 세션 발행인지 확인 필요)" | tee -a "$run/WARN.md"
  done <<< "$PUB_CHANGED"
  for p in $OWN; do
    case "$p" in ref/*) r=$(pub_content "$REQDIR/$p") ;; *) r=$(pub_problem "$REQDIR/$p" "$run/pub-before/$p") ;; esac
    if pub_fixed "$p"; then
      bad="$bad${bad:+ · }$p: 이미 있던 근거 사본을 고쳤다 — $REQDIR/$p 에 고친 판이 남아 있다(이전본 없음)${r:+ · $r}"
      [ -z "$r" ] || { pub_pull "$p" quarantine; [ $? = 0 ] && PUB_Q=1; }
      continue
    fi
    [ -n "$r" ] || continue
    bad="$bad${bad:+ · }$p: $r"; pub_pull "$p" quarantine; [ $? = 0 ] && PUB_Q=1
  done
  PUB_TOLD=1   # 여기부터 기존 사본은 게이트가 격리했거나 거부 사유로 알린다
  [ -z "$bad" ] || { trap '' TERM INT HUP; info; reject "$run" "$base" "요청서 $bad${PUB_Q:+ (격리: $run/quarantine/)}"; }
}

# 커밋하지 않고 끝나면(EXIT 트랩) 이 run 의 남은 발행분을 회수한다. 게이트 전(신호)이면 여기서 OWN 을 구한다.
# 이미 있던 근거 사본은 그 자리에 두고 알린다(비밀값이 들었으면 격리)
pub_withdraw() {
  [ "$PUB_ARMED" = 1 ] && [ "$PUB_KEEP" != 1 ] || return 0
  local p
  [ -n "$PUB_GATED" ] || pub_own
  for p in $OWN; do
    [ -e "$REQDIR/$p" ] || continue
    if pub_fixed "$p"; then
      [ -n "$PUB_TOLD" ] && continue   # 게이트 검사가 끝났으면 게이트가 이미 격리하거나 알렸다
      if [ -n "$(pub_content "$REQDIR/$p")" ]; then pub_pull "$p" quarantine && echo "!!! 이미 있던 근거 사본을 고쳤고 비밀값이 있어 격리했다: $run/quarantine/$p"
      else echo "!!! 이미 있던 근거 사본을 고쳤다 — $REQDIR/$p 에 고친 판이 남아 있다(이전본 없음)"; fi
      continue
    fi
    if [ -n "$(pub_content "$REQDIR/$p")" ]; then pub_pull "$p" quarantine; else pub_pull "$p" withdrawn; fi
  done
  case " $PUB_STORED " in *" withdrawn "*) echo "--- 커밋하지 않아 이 run 의 발행분을 회수했다: $run/withdrawn/" ;; esac
  case " $PUB_STORED " in *" quarantine "*) echo "--- 격리분: $run/quarantine/" ;; esac
  return 0
}

# ── init ─────────────────────────────────────────────────────────────────
cmd_init() {
  [ -d "$REPO/.git" ] || die "레포 없음: $REPO"
  if [ -e "$LWT/.git" ]; then
    echo "worktree 있음: $LWT ($(g rev-parse --abbrev-ref HEAD))"
  elif git -C "$REPO" show-ref -q --verify "refs/heads/$BR"; then
    git -C "$REPO" worktree add -q "$LWT" "$BR" || die "worktree add 실패"
  else
    git -C "$REPO" worktree add -q -b "$BR" "$LWT" "$BASE" || die "worktree add 실패"
  fi
  # vendor 는 복사본으로 둔다 — junction 은 worktree remove 가 대상까지 지운다(athena 메모리)
  # 원본은 phpunit 이 있는 첫 vendor — athena 메인 트리 vendor 는 비어 있다(2026-09-30~, 메인 트리에서는 시험을 안 돌린다)
  if [ ! -f "$LWT/vendor/bin/phpunit" ]; then
    local src="" c
    for c in ${THINK_ONESHOT_VENDOR_FROM:-} "$REPO/vendor" "$WT/vendor" "$CLAUDE_HOME/worktrees/think-docs/vendor"; do
      [ -f "$c/bin/phpunit" ] && { src="$c"; break; }
    done
    [ -n "$src" ] || die "phpunit 이 있는 vendor 원본 없음 — THINK_ONESHOT_VENDOR_FROM 으로 지정"
    echo "--- vendor 복사 중 (수 분): $src"; mkdir -p "$LWT/vendor"
    if command -v robocopy >/dev/null 2>&1; then
      robocopy "$(cygpath -w "$src")" "$(cygpath -w "$LWT/vendor")" //E //MT:8 //NFL //NDL //NJH //NJS //NP >/dev/null
      [ $? -lt 8 ] || die "vendor 복사 실패"
    else
      cp -r "$src/." "$LWT/vendor/" || die "vendor 복사 실패"
    fi
  fi
  [ -f "$LWT/vendor/bin/phpunit" ] || die "vendor/bin/phpunit 없음"
  mkdir -p "$LST"
  echo "준비 완료: 레인 $LANE $LWT (브랜치 $BR, develop 대비 앞선 커밋 $(ahead))"
}

# ── 요청 머리 ────────────────────────────────────────────────────────────
hdr() { # $1 = 키. 첫 빈 줄 전까지에서 값
  sed -e 's/\r$//' -e '/^[[:space:]]*$/q' "$REQ" | sed -nE "s/^$1:[[:space:]]*//p" | head -1 | sed 's/[[:space:]]*$//'
}
normp() { # ~/ · C:/ · C:\ → /c/…
  local p="${1//\\//}"
  case "$p" in
    "~/"*) p="$HOME/${p#\~/}" ;;
    [A-Za-z]:/*) p="/$(printf '%s' "${p:0:1}" | tr 'A-Z' 'a-z')/${p:3}" ;;
  esac
  printf '%s' "${p%/}"
}
parse_header() {
  MODE=$(hdr MODE); MODE="${MODE:-doc}"
  case "$MODE" in doc|measure) ;; *) die "MODE 는 doc 또는 measure: '$MODE'" ;; esac
  KIND=$(hdr KIND); KIND="${KIND:-ISS}"
  case "$KIND" in ISS) ;; FEAT) ALLOW_RE="$ALLOW_FEAT_RE" ;; *) die "KIND 는 ISS 또는 FEAT: '$KIND'" ;; esac
  TARGETS=$(hdr TARGETS | grep -oE 'ISS-[0-9]+|FEAT-[0-9]+(-[0-9]+)?' | sort -u | tr '\n' ' ' | sed 's/ $//')
  [ "$KIND" = FEAT ] && [ -n "$TARGETS" ] && TARGETS="FEAT-LIST $TARGETS"   # FEAT run 은 모두 FEAT-LIST.md 를 고친다
  NEW_ISS=$(hdr NEW_ISS); NEW_ISS="${NEW_ISS:-0}"
  case "$NEW_ISS" in [0-9]) ;; *) die "NEW_ISS 는 0~9: '$NEW_ISS'" ;; esac
  PUBLISH=$(hdr PUBLISH | tr ',' ' ')
  MD=""
  if [ "$MODE" = measure ]; then
    MD=$(normp "$(hdr MEASURE_DIR)")
    local vr; vr=$(normp "$VERIFY_ROOT")
    case "$MD" in
      *..*|"$vr"/*/*|"") die "MEASURE_DIR 은 $VERIFY_ROOT/<한 단계> 여야 한다: '$MD'" ;;
      "$vr"/?*) ;;
      *) die "MEASURE_DIR 은 $VERIFY_ROOT/<한 단계> 여야 한다: '$MD'" ;;
    esac
    [ -f "$MD/setup.sh" ] || die "MEASURE_DIR 에 setup.sh 없음: $MD"
    local p; for p in $PUBLISH; do
      [[ "$p" =~ $PUB_RE ]] || { [ "$KIND" = FEAT ] && [[ "$p" =~ $PUB_FEAT_RE ]]; } \
        || die "PUBLISH 이름 꼴이 아니다: $p (claude_iss<N>[s<보완>]_<mon><dd>.txt$([ "$KIND" = FEAT ] && echo ' · claude_feat<N>[s<보완>]_<mon><dd>.txt' || echo ' — feat 이름은 KIND: FEAT'))"
    done
  else
    [ -z "$PUBLISH" ] || die "PUBLISH 는 measure 모드에서만"
  fi
}

# 다른 레인과 대상이 겹치면 그 레인을 출력한다. 빈 TARGETS = 직렬(모든 레인과 겹침)
# 실행 중인 레인은 잠금의 targets, develop 에 아직 안 들어간 레인은 커밋 때 남긴 pending-targets 와 본다
# (기록이 없으면 직렬로 본다) — 안 들어간 변경 위에서 같은 문서를 다시 고치면 settle 에서 충돌하거나 덮어쓴다
targets_conflict() {
  local k d h t mine="${TARGETS:-*}" x st
  for k in $(seq 1 "$LANES"); do
    [ "$k" = "$LANE" ] && continue
    d=$(lane_st "$k")
    h=$(cat "$d/.lock/pid" 2>/dev/null)
    if [ -n "$h" ] && kill -0 "$h" 2>/dev/null; then
      st=실행; t=$(cat "$d/.lock/targets" 2>/dev/null)
    elif [ "$(git -C "$REPO" rev-list --count "$BASE..$(lane_br "$k")" 2>/dev/null || echo 0)" != 0 ]; then
      st=미정착; t=$(cat "$d/pending-targets" 2>/dev/null)
    else
      continue
    fi
    t="${t:-*}"
    if [ "$mine" = "*" ] || [ "$t" = "*" ]; then echo "레인 $k($st · 직렬)"; return 0; fi
    for x in $mine; do case " $t " in *" $x "*) echo "레인 $k($st · $x)"; return 0 ;; esac; done
  done
  return 1
}

# 레인 하나를 잡는다 (전역 잠금 안). 0 = 잡음 / 2 = 기다리면 될 수 있음 / 3 = 미반영 커밋 레인뿐(settle · discard 가 먼저)
# 1 = 준비 오류
pick_lane() { # $1 = 지정 레인(선택)
  local k cand busy=0 inited=0 ahd=0 c
  WHY=""
  if [ -n "$1" ]; then cand="$1"; else cand=$(seq 1 "$LANES"); fi
  for k in $cand; do
    set_lane "$k"
    [ -e "$LWT/.git" ] || { [ -n "$1" ] && WHY="레인 $k worktree 없음 — init --lane $k 먼저"; continue; }
    inited=1
    try_lock || { busy=1; WHY="레인 $k 실행 중"; continue; }
    if [ "$(g rev-parse --abbrev-ref HEAD)" != "$BR" ]; then WHY="레인 $k worktree 브랜치가 $BR 이 아니다"; unlock; continue; fi
    if [ -n "$(g status --porcelain --untracked-files=all)" ]; then WHY="레인 $k worktree 에 미커밋 변경: $LWT"; unlock; continue; fi
    c=$(ahead); if [ "$c" != 0 ]; then ahd=1; WHY="레인 $k develop 에 안 간 커밋 ${c}개 — settle 또는 discard 먼저"; unlock; continue; fi
    if c=$(targets_conflict); then unlock; WHY="대상 겹침: $c"; return 2; fi
    printf '%s\n' "${TARGETS:-*}" > "$LST/.lock/targets"
    return 0
  done
  [ "$inited" = 1 ] || { WHY="${WHY:-준비된 레인 없음 — init 먼저}"; return 1; }
  [ "$busy" = 1 ] && return 2
  [ "$ahd" = 1 ] && return 3
  return 1
}

# ISS 번호 예약 (전역 잠금 안, 레인 worktree 가 develop 로 ff 된 뒤). RESV = "ISS-a ISS-b …"
reserve_iss() {
  RESV=""
  [ "$NEW_ISS" -gt 0 ] || return 0
  local nx cur s i
  nx=$(cd "$LWT" && "$PY" docs/wbs/tools/iss-list.py --next 2>/dev/null | grep -oE '[0-9]+' | head -1)
  [ -n "$nx" ] || die "iss-list.py --next 실패 — 번호를 예약하지 못했다"
  cur=$(cat "$STATE/iss-next" 2>/dev/null | grep -oE '^[0-9]+$' || echo 0)
  s=$nx; [ "${cur:-0}" -gt "$s" ] && s=$cur
  for i in $(seq "$s" $((s + NEW_ISS - 1))); do RESV="$RESV ISS-$i"; done
  RESV="${RESV# }"
  echo $((s + NEW_ISS)) > "$STATE/iss-next"
}

# ── run ──────────────────────────────────────────────────────────────────
build_prompt() { # $1 run 폴더
  local iss_rule files="docs/wbs/issue/** · docs/wbs/tools/iss-domain-map.tsv · 결정 등재 파일 $DEC_FILE" outs="MIG·FEAT 문서 · 그 밖의 docs/wbs/phases/ 파일" feat_rule=""
  if [ "$KIND" = FEAT ]; then
    files="docs/wbs/feature/** · docs/wbs/issue/** · docs/wbs/tools/iss-domain-map.tsv · 결정 등재 파일 $DEC_FILE" outs="MIG 문서 · 그 밖의 docs/wbs/phases/ 파일"
    feat_rule=$'\n'"- FEAT 기록: 기존 FEAT 문서의 상태 · 결과 · 이력 반영과 태스크 종결. 상태를 바꾸면 docs/wbs/feature/FEAT-LIST.md 표도 같이 고친다(형식은 docs/wbs/feature/README.md). 시트 FEAT 탭은 건드리지 않는다(run 뒤 따로 맞춘다)."
  fi
  if [ -n "$RESV" ]; then
    iss_rule="- ISS 등재: 새 번호는 예약된 $RESV 만 쓴다(다른 레인과 겹치지 않게 셸이 예약했다). iss-list.py --next 는 쓰지 않는다. docs/wbs/tools/iss-domain-map.tsv 에 \`ISS-NNNN<TAB>도메인\` 행(CRLF)을 같이 추가한다. 파생 이슈는 원 이슈와 같은 도메인이다."
  else
    iss_rule="- 새 ISS 를 등재하지 않는다(예약 번호 없음). 등재가 필요하면 '반환' 하고 이유에 NEW_ISS 가 필요하다고 적는다."
  fi
  cat <<EOF
너는 THINK 헤드리스 1회 실행이다(레인 $LANE). 아래 요청 1건만 처리하고 끝낸다.

작업 위치: $LWT (athena 레포의 전용 문서 worktree, 브랜치 $BR).
이 밖의 경로(메인 트리 $REPO 포함)는 읽기만 한다$([ "$MODE" = measure ] && echo " — measure 절에 적힌 곳만 예외다").

## 범위 — 이 밖이면 아무것도 고치지 말고 '반환'
- 결정·결과 기록: 기존 ISS 문서의 상태·§4·§5·§6·이력 행 반영, pending/progress/resolved 사이 git mv.
- ISS 등재: 새 ISS 문서 작성.$feat_rule
- 고칠 수 있는 파일은 $files 뿐이다.
- 범위 밖: 판정(UPHELD·회귀 수·순서·심각도 재판정), $outs, 사용자 결정이 필요한 일$([ "$MODE" = doc ] && echo ", 요청서·시험 정본 재발행, 측정").

## 규칙
- 커밋하지 않는다. git commit·reset·rebase·checkout·push 를 쓰지 않는다. 셸이 검사한 뒤 커밋한다.
- 문서 형식은 docs/wbs/issue/README.md 와 같은 폴더의 기존 문서를 따른다. 기존 파일의 줄바꿈(CRLF)을 유지하고, 새 파일도 CRLF 로 쓴다.
$iss_rule
- 이메일 등 PII 는 \`첫글자***@도메인\` 으로 가린다.
- SHA 는 develop 에 있는 커밋만 인용한다(\`git merge-base --is-ancestor <sha> develop\` 로 확인).
- docs/wbs/issue/ISS-LIST.md 는 셸이 재생성한다. 직접 고치지 않는다.
- 사용자에게 묻지 않는다. 정할 것이 생기면 결과 문서의 '결정 거리'에 적고, 정해지지 않은 부분은 고치지 않는다.
$([ "$MODE" = measure ] && build_measure)

## 끝나면 $1/RESULT.md 를 Write 로 쓴다 (이 파일이 없으면 실패로 처리된다)
\`\`\`
## 판정: 완료            ← 범위 밖이면 '## 판정: 반환' 과 이유 1~3줄, 파일은 고치지 않는다$([ "$MODE" = measure ] && printf '\n                         ← 측정이 red 이거나 기대 수와 다르면 '"'"'## 판정: 측정불일치'"'"' (문서는 고치지 않는다)')
COMMIT: docs(wbs): <72자 이내 제목 — run ID·서명 줄 금지>
## 변경 파일
- <경로> — <무엇을>$([ "$MODE" = measure ] && printf '\n## 측정값\n- setup develop SHA: <setup.sh 가 만든 측정 트리의 develop 커밋 — 필수>\n- 기대 수 · 교집합 · phpstan · md5 · 줄 수: <값>')
## 결정 거리
- 없음                   ← 있으면 정할 것 / 이유 / 추천안
## HUB 회신
<2~5줄>
\`\`\`

## 요청
$(cat "$1/request.md")
EOF
}

build_measure() {
  local mt="$MEASURE_ROOT/$(basename "$MD")"
  cat <<EOF

## measure 모드 (이 요청에만 허용)
- 측정 폴더: $MD — chain.log · canonical diff · 수치 · reg.txt 를 여기 쓴다. chain.log 는 필수다.
- 측정 트리: \`bash $MD/setup.sh\` 로 만든다(위치 $mt). 끝나면 status 가 깨끗한지 확인하고 그 worktree 하나만 \`git -C $REPO worktree remove $mt\` 로 지운다. 원복은 \`git apply -R\` · \`git checkout -- <경로>\` 만 쓴다.
- 허용 명령: phpunit(--list-tests 수 · --filter · 스위트 1개씩) · phpstan · php-cs-fixer --dry-run · git apply --check/-R · md5sum · 측정 폴더 안 python 스크립트.
- php 부하 게이트는 직접 구현하지 않고 lib 함수로만 건다: 회귀 잠금 밖의 무거운 명령(phpstan · --filter 등)은 \`. $LOCKLIB && php_gate_exec '<명령>'\` 로 돌린다(20초 사이 CPU 가 는 php 2개 이상이면 대기, 30분 상한 뒤 진행). \`--list-tests\` 수 대조와 regression_exec 로 감싼 회귀는 게이트를 거치지 않는다.
- phpunit DB 계열은 tests DBGroup(샌드박스 127.0.0.1)만 쓴다. 무거운 스위트 · 정착 회귀는 잠금 래퍼로 한 호출 안에서 돌린다: \`. $LOCKLIB && regression_exec "think-oneshot 레인 $LANE" '<명령>'\` — 단위 전용(\`--testsuite unit\` 만 · tests/unit/ 경로만)이 증명되면 단위 슬롯(동시 2), 그 밖은 공용 회귀 잠금(regression_lock 저우선)을 잡고 돌린 뒤 놓는다. 명령은 따옴표 1겹 문자열 하나로 넘기고, 파이프 · ; 를 붙이면 DB 잠금으로 간다
- 판정은 exit 코드로 한다. \`| tail\` · timeout 파이프로 exit 를 가리지 않는다.
- 요청서 발행: $REQDIR 아래 ${PUBLISH:-'(PUBLISH 없음 — 발행하지 않는다)'} 만 쓴다. 요청서 안 경로는 레포 상대 경로만 쓴다. 근거 사본은 request/ref/ 에 새 이름으로 두고, 인용(「ref/<파일>」이든 「req<번호>…txt」 이름만이든)은 한 줄에 사본 1개와 그 md5 를 쓴다 — md5 는 1개, CRLF · LF 값을 함께 적을 때만 2개. 본문에 나온 사본 이름은 모두 request/ref/ 에 그 이름으로 있어야 한다. md5 없는 인용 · 없는 사본 · 이미 있는 사본 수정은 거부된다(백슬래시 경로도 인용으로 본다). 근거 사본에도 이메일 · 키 · 127.0.0.1 밖 호스트를 넣지 않는다.
- 요청서 변이 절(\`변이 —\` 머리 줄 ~ \`red team(adv)\` 머리 줄 전) 안에 \`$REDTEAM_MARK\` 줄을 두고, 바로 아래 들여쓴 항목 \`  - <대상> → <우회 꼴> · …\` 을 1개 이상 쓴다 — 대상마다 정본 시험이 못 잡는 우회 꼴을 적는다. 없으면 발행 게이트가 반환한다(커밋 없음).
- 금지: git clean · rm -rf · push · reset · develop 직접 쓰기 · 메인 트리 소스 쓰기 · .env 읽기·복사·출력 · find · kill · DB 쓰기 · live/prd/NCP/hermes 접속.
- 문서 본문에 새로 쓰는 줄에는 백슬래시 · 탭을 넣지 않고, @ 는 위 PII 가림 꼴에만 쓴다(ISS-LIST 생성기 · PII 가드 오탐 방지). iss-domain-map.tsv 의 탭 구분자는 예외다.
EOF
}

# 실패 공통 복구 — 패치를 먼저 남기고(새 파일까지 = 스테이징 뒤 diff), 모델이 브랜치를 떠났어도 $BR 로
# 돌아와 $BR 자체를 기준으로 되돌린다. 분리 HEAD 만 되돌리면 $BR 에 모델 커밋이 남아 settle 로 샌다
restore() { # $1 run / $2 기준 — 신호 무시: 부르는 쪽은 모두 곧 끝난다. 끊기면 on_sig 가 다시 복구해 패치 · 사유를 잃는다
  trap '' TERM INT HUP
  g add -A 2>/dev/null; g diff --cached "$2" > "$1/rejected.patch" 2>/dev/null
  g rebase --abort >/dev/null 2>&1; g merge --abort >/dev/null 2>&1
  g checkout -q -f "$BR" 2>/dev/null
  g reset -q --hard "$2"; g clean -fdq
  rm -f "$LST/gated.sha"
}

# 거부 대신 반환 — 커밋하지 않고 STATE returned + 사유. THINK 가 요청서를 고쳐 다시 낸다(발행분은 EXIT 에서 회수)
give_back() { # $1 run / $2 기준 / $3 사유
  trap '' TERM INT HUP
  restore "$1" "$2"
  mark "$1" "returned: $3"
  echo "--- 반환 — 커밋하지 않았다: $3"
  echo "    변경분: $1/rejected.patch"
  exit 3
}

reject() { # $1 run / $2 기준 / $3 사유 — 신호 무시: 끊기면 on_sig 가 복구를 다시 해 패치 · 사유를 잃는다(종료 뒤 회수는 EXIT)
  trap '' TERM INT HUP
  restore "$1" "$2"
  mark "$1" "rejected: $3"
  echo "!!! 게이트 거부 — 커밋하지 않았다: $3"
  echo "    변경분: $1/rejected.patch"
  exit 4
}

# 실행 정보 — RESULT.md 끝(없으면 INFO.md)에 레인 · 비용 · ISS 예약을 남긴다
info() { # $1 = 쓴 ISS 번호들
  [ -n "$run" ] && [ -d "$run" ] || return 0
  local cost unused="" x f="$run/RESULT.md"
  cost=$("$PY" - "$run/claude.log" <<'PY' 2>/dev/null
import json, sys
c = None
for ln in open(sys.argv[1], encoding='utf-8', errors='replace'):
    ln = ln.strip()
    if ln.startswith('{'):
        try: c = json.loads(ln).get('total_cost_usd', c)
        except Exception: pass
print('%.4f' % c if c is not None else '?')
PY
)
  for x in $RESV; do case " ${1:-} " in *" $x "*) ;; *) unused="$unused $x" ;; esac; done
  [ -s "$f" ] || f="$run/INFO.md"
  printf '\n## 실행 정보\n- 레인: %s\n- 비용(USD): %s\n- ISS 예약: %s · 미사용: %s\n' \
    "$LANE" "${cost:-?}" "${RESV:-없음}" "${unused# }" >> "$f"
  [ -n "$unused" ] && echo "$(date '+%F %T') 레인 $LANE 미사용 예약:$unused ($run)" >> "$STATE/iss-unused.log"
  return 0
}

cmd_run() {
  local want="" rc verdict msg bad new n p dev0 dev1 slug wait_until before0 k used mt f a b old
  while [ $# -gt 0 ]; do
    case "$1" in
      --lane) [ $# -ge 2 ] || die "--lane 뒤에 레인 번호가 필요하다"
              lane_ok "$2" || die "레인은 1~$LANES: '$2'"; want="$2"; shift 2 ;;
      *) REQ="$1"; shift ;;
    esac
  done
  [ -n "${REQ:-}" ] && [ -s "$REQ" ] || die "요청 파일이 필요하다: think-oneshot.sh run [--lane N] <요청파일>"
  [ -n "$PY" ] || die "python 없음"
  parse_header
  TIMEOUT_MIN="${THINK_ONESHOT_TIMEOUT_MIN:-$([ "$MODE" = measure ] && echo 180 || echo 60)}"

  wait_until=$(( $(date +%s) + WAIT_MIN * 60 ))
  while :; do
    gm_lock
    pick_lane "$want"; rc=$?
    if [ "$rc" = 0 ]; then
      g merge -q --ff-only "$BASE" || { gm_unlock; die "$BASE 로 ff 실패 (레인 $LANE)"; }
      reserve_iss
      gm_unlock; break
    fi
    gm_unlock
    [ "$rc" = 3 ] && die "빈 레인 없음 — $WHY" 8
    [ "$rc" = 2 ] || die "$WHY"
    [ "$(date +%s)" -lt "$wait_until" ] || die "빈 레인 없음 — ${WAIT_MIN}분 대기 초과 ($WHY)" 8
    echo "--- 대기: $WHY"; sleep 20
  done

  slug=$(basename "${REQ%.*}" | tr -cd 'A-Za-z0-9_-' | cut -c1-40)
  run="$STATE/$(date '+%Y%m%d-%H%M%S')-L$LANE-${slug:-req}"
  mkdir -p "$run"; cp "$REQ" "$run/request.md"; echo "$run" > "$LST/last-run"; RUN_ID="${run##*/}-$$"
  base=$(g rev-parse HEAD); echo "$base" > "$run/base.sha"; dev0=$(git -C "$REPO" rev-parse "$BASE")
  build_prompt "$run" > "$run/prompt.md"
  mark "$run" "running (레인 $LANE)"
  local adds=(--add-dir "$run")
  if [ "$MODE" = measure ]; then
    mkdir -p "$MEASURE_ROOT"
    adds+=(--add-dir "$MD" --add-dir "$REQDIR" --add-dir "$MEASURE_ROOT")
    before0=$(git -C "$REPO" status --porcelain 2>/dev/null)
    PUB_BEFORE=$(snap_req); mkdir -p "$run/pub-before"
    for p in $PUBLISH; do [ -f "$REQDIR/$p" ] && cp -p "$REQDIR/$p" "$run/pub-before/"; done
    PUB_ARMED=1
  fi
  echo "--- $(date '+%T') 레인 $LANE run=$run mode=$MODE model=$MODEL effort=$EFFORT 상한=${TIMEOUT_MIN}분${RESV:+ 예약=$RESV}"

  # THINK_ONESHOT_RUN_DIR = gate-enforce 가 measure 측정 트리 쓰기를 계획 있음으로 볼 때 확인하러 가는 run 폴더 (hooks/lib/think-measure-gate.sh)
  ( cd "$LWT" && THINK_ONESHOT_RUN_ID="$RUN_ID" THINK_ONESHOT_RUN_DIR="$run" CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 CLAUDE_RUN_CTL="$run/claude" claude_with_timeout "$TIMEOUT_MIN" "$run/claude.log" \
      -p --model "$MODEL" --effort "$EFFORT" --strict-mcp-config --disable-slash-commands \
      --permission-mode "$PERM" --output-format json "${adds[@]}" \
      --allowed-tools Read,Glob,Grep,Edit,Write,Bash < "$run/prompt.md" ) &
  CPID=$!; wait "$CPID"; rc=$?; CPID=""   # 백그라운드 + wait — 앞(foreground)이면 신호 트랩이 모델이 끝날 때까지 밀린다
  run_reap   # 모델이 남긴 사슬을 게이트 · 커밋 전에 끝낸다 — 검사를 지난 뒤 요청서 · 레인을 다시 쓰지 못하게
  # 메인 트리 develop · 작업 트리 변화는 다른 세션의 정상 작업과 구분할 수 없다 — 거부하지 않고 경고로 남긴다
  dev1=$(git -C "$REPO" rev-parse "$BASE")
  [ "$dev1" = "$dev0" ] || echo "!!! 경고: 실행 중 $BASE 가 움직였다 (${dev0:0:10} → ${dev1:0:10}) — 다른 세션 커밋인지 확인 필요" | tee -a "$run/WARN.md"
  if [ "$MODE" = measure ]; then
    [ "$(git -C "$REPO" status --porcelain 2>/dev/null)" = "$before0" ] \
      || echo "!!! 경고: 실행 중 메인 트리 작업 상태가 바뀌었다 — 다른 세션 작업인지 확인 필요" | tee -a "$run/WARN.md"
    mt="$MEASURE_ROOT/$(basename "$MD")"
    [ -e "$mt/.git" ] && echo "!!! 경고: 측정 worktree 가 남아 있다: $mt" | tee -a "$run/WARN.md"
    pub_gate
  fi
  if [ "$rc" = 124 ] || [ "$rc" = 137 ]; then restore "$run" "$base"; mark "$run" "timeout"; info; die "${TIMEOUT_MIN}분 초과 — 변경 버림 (패치: $run/rejected.patch)" 5; fi
  if [ ! -s "$run/RESULT.md" ]; then
    restore "$run" "$base"
    if grep -qiE '(^|[^0-9])429([^0-9]|$)|rate[ _-]?limit' "$run/claude.log" 2>/dev/null; then
      mark "$run" "failed: 레이트 리밋"; info; die "레이트 리밋(429) — 재시도하지 않는다. 로그: $run/claude.log" 5
    fi
    mark "$run" "failed: RESULT.md 없음 (exit=$rc)"; info; die "RESULT.md 없음 (exit=$rc) — 로그: $run/claude.log" 5
  fi

  # 모델이 커밋·브랜치 이동을 했으면 그 자체로 거부한다
  [ "$(g rev-parse --abbrev-ref HEAD)" = "$BR" ] && [ "$(g rev-parse HEAD)" = "$base" ] \
    || { info; reject "$run" "$base" "모델이 HEAD 를 옮겼다(커밋·체크아웃 금지 위반)"; }

  verdict=$(sed -nE 's/\r$//; s/^## 판정:[[:space:]]*([^[:space:]]+).*/\1/p' "$run/RESULT.md" | head -1)
  if [ "$verdict" = 반환 ]; then
    [ -z "$(g status --porcelain --untracked-files=all)" ] || { info; reject "$run" "$base" "반환인데 파일을 고쳤다"; }
    mark "$run" "returned"; info
    echo "--- 범위 밖으로 반환 — 대화형 THINK 로 보낸다: $run/RESULT.md"; exit 3
  fi
  if [ "$verdict" = 측정불일치 ] && [ "$MODE" = measure ]; then
    restore "$run" "$base"; mark "$run" "measure-mismatch"; info
    echo "--- 측정불일치 — 커밋하지 않았다(문서 변경은 $run/rejected.patch): $run/RESULT.md"; exit 6
  fi
  [ "$verdict" = 완료 ] || { info; reject "$run" "$base" "판정 줄 없음 또는 알 수 없음: '${verdict:-}'"; }

  if [ "$MODE" = measure ]; then
    grep -q '^## 측정값' "$run/RESULT.md" || { info; reject "$run" "$base" "measure 완료인데 '## 측정값' 절 없음"; }
    [ -s "$MD/chain.log" ] || { info; reject "$run" "$base" "measure 완료인데 $MD/chain.log 없음"; }
    k=$(sed -n '/^## 측정값/,/^## [^측]/p' "$run/RESULT.md" | sha_class | sed -n 's/^anc //p' | head -1)
    [ -n "$k" ] || { info; reject "$run" "$base" "측정값에 develop 조상인 setup SHA 없음"; }
    for p in $PUBLISH; do [ -f "$REQDIR/$p" ] || { info; reject "$run" "$base" "PUBLISH 요청서가 없다: $p"; }; done
    for p in $PUBLISH; do
      q=$(redteam_problem "$REQDIR/$p"); [ -z "$q" ] || { info; give_back "$run" "$base" "red team 사전 점검 — $q ($p)"; }
    done
  fi

  g add -A
  [ -n "$(g diff --cached --name-only "$base")" ] || { info; reject "$run" "$base" "완료인데 변경 없음"; }
  bad=$(g diff --cached --name-only --no-renames "$base" | grep -vE "$ALLOW_RE")   # --no-renames: git mv 원 경로(삭제)도 본다
  [ -z "$bad" ] || { info; reject "$run" "$base" "허용 밖 경로: $(echo $bad)"; }
  # 새 ISS = 추가된 문서의 번호 중 기준 커밋에 없던 것 (git mv 로 옮긴 문서는 새 ISS 가 아니다).
  # 번호는 iss-list.py 와 같이 frontmatter `이슈:` 로 읽고, 없으면 파일 이름에서 읽는다. 둘이 다르면 거부한다
  old=$( { g ls-tree -r --name-only "$base" -- docs/wbs/issue; g grep -hE '^이슈:' "$base" -- docs/wbs/issue 2>/dev/null; } \
        | grep -oE 'ISS-[0-9]+' | sort -u)
  new=""
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    a=$(printf '%s\n' "$f" | grep -oE 'ISS-[0-9]+' | head -1)
    b=$(fm_iss "$LWT/$f" | grep -oE '^ISS-[0-9]+')
    [ -z "$a" ] || [ -z "$b" ] || [ "$a" = "$b" ] || { info; reject "$run" "$base" "$f: 파일 이름($a)과 frontmatter 이슈($b) 번호가 다르다"; }
    p="${b:-$a}"; [ -n "$p" ] || continue
    printf '%s\n' "$old" | grep -qxF "$p" || new="$new $p"
  done < <(g diff --cached --name-only --no-renames --diff-filter=A "$base" -- 'docs/wbs/issue/*.md')
  new=$(printf '%s\n' $new | sort -u)
  used=""
  for p in $new; do
    g ls-tree -r --name-only "$base" -- docs/wbs/issue | grep -qE "(^|[^0-9])$p([^0-9]|$)" && continue
    used="$used $p"
    case " $RESV " in *" $p "*) ;; *) info "$used"; reject "$run" "$base" "$p 는 예약 번호가 아니다 (예약: ${RESV:-없음 — 요청 머리 NEW_ISS})" ;; esac
    grep -qE "^$p	" "$LWT/$DMAP" || { info "$used"; reject "$run" "$base" "$p domain-map 행 없음"; }
  done
  chk_isslist "$run/iss-list.txt" || { info "$used"; reject "$run" "$base" "iss-list 검사 실패 ($run/iss-list.txt)"; }
  g add -A
  bad=$(g diff --cached "$base" -U0 -- docs/wbs | bad_shas)
  [ -z "$bad" ] || { info "$used"; reject "$run" "$base" "develop 조상이 아닌 SHA 인용: $(echo $bad)"; }
  # PII 가드(IssueDocsPiiGuardTest)는 docs/wbs/issue/ 만 본다 — feature 문서 · 결정 등재 파일의 더한 줄은 여기서 본다(값은 찍지 않는다)
  bad=$(g diff --cached "$base" -U0 -- docs/wbs/feature "$DEC_FILE" | grep '^+' | grep -v '^+++ [ab/]' | feat_emails)
  [ "$bad" = 0 ] || { info "$used"; reject "$run" "$base" "feature 문서에 이메일 원문 ${bad}건 (PII — 첫글자***@도메인 으로 가린다)"; }
  chk_phpunit tests/unit/IssueDocsPiiGuardTest.php "$run/pii.txt" || { info "$used"; reject "$run" "$base" "PII 가드 실패 ($run/pii.txt)"; }
  chk_phpunit tests/unit/DocblockCitationTest.php "$run/docblock.txt" 1200 ||   # 레인 10개 동시 부하에서 600초 초과 실측(1388 L7 · 1362 L10)
  { info "$used"; reject "$run" "$base" "Docblock 검사 실패 ($run/docblock.txt)"; }
  msg=$(sed -nE 's/\r$//; s/^COMMIT:[[:space:]]*//p' "$run/RESULT.md" | head -1)
  p=$(commit_msg_problem "$msg"); [ -z "$p" ] || { info "$used"; reject "$run" "$base" "커밋 메시지: $p"; }

  trap '' TERM INT HUP   # 커밋 ~ 기록은 끊기지 않게(무시 — 자식 git 도 지킨다. 이 뒤는 출력뿐이라 버려지는 신호의 몫이 없다) — 커밋 뒤 PUB_KEEP 전에 끊기면 커밋된 run 의 발행분을 회수하게 된다
  g commit -q -m "$msg" || { sig_arm; info "$used"; reject "$run" "$base" "git commit 실패"; }
  PUB_KEEP=1
  g rev-parse HEAD > "$LST/gated.sha"
  printf '%s\n' "${TARGETS:-*}" > "$LST/pending-targets"
  sig_arm
  mark "$run" "committed $(g rev-parse --short HEAD) (레인 $LANE)"
  info "$used"
  unlock
  echo "=== 커밋 $(g rev-parse --short HEAD) $msg (레인 $LANE · 브랜치 $BR, develop 반영 전)"
  g diff --stat "$base" HEAD | tail -1
  echo "--- 결정 거리:"; sed -n '/^## 결정 거리/,/^## /p' "$run/RESULT.md" | sed '1d;$d' | sed 's/^/    /'
  echo "--- 결과 문서: $run/RESULT.md"
  echo "--- 다음: 측정 창이 닫혀 있으면 think-oneshot.sh settle --lane $LANE"
}

# ── settle ───────────────────────────────────────────────────────────────
# rebase 충돌 해소: domain-map 은 양쪽 행을 합치고(union), ISS-LIST 는 재생성한다. 그 밖이면 실패
resolve_conflicts() { # $1 = 출력 폴더
  local f c=() t
  while IFS= read -r f; do [ -n "$f" ] && c+=("$f"); done < <(g diff --name-only --diff-filter=U)
  [ ${#c[@]} -gt 0 ] || return 1
  for f in "${c[@]}"; do [ "$f" = "$ISS_LIST" ] || [ "$f" = "$DMAP" ] || { echo "$f"; return 1; }; done
  for f in "${c[@]}"; do
    [ "$f" = "$DMAP" ] || continue
    t=$(mktemp -d)
    g show ":1:$f" > "$t/b" 2>/dev/null; g show ":2:$f" > "$t/o"; g show ":3:$f" > "$t/x"
    git merge-file --union -p "$t/o" "$t/b" "$t/x" > "$LWT/$f"; rm -rf "$t"
    g add "$f" || return 1
  done
  ( cd "$LWT" && "$PY" docs/wbs/tools/iss-list.py ) > "$1/settle-iss-list.txt" 2>&1 && g add "$ISS_LIST"
}

settle_one() { # 레인 1개 (전역 잠금 · 레인 잠금 안). 실패 시 7 반환
  local n out conflicts orig bad r dev
  run=$(cat "$LST/last-run" 2>/dev/null); out="${run:-$LST}"
  n=$(ahead)
  [ "$n" != 0 ] || { echo "레인 $LANE: 반영할 커밋 없음"; rm -f "$STATE/settle-pending"; return 0; }
  # 게이트가 만든 커밋만 넘긴다 — $BR 끝이 run 이 기록한 SHA 가 아니면(모델이 남긴 커밋 등) 손대지 않는다
  [ "$(g rev-parse --abbrev-ref HEAD)" = "$BR" ] || { echo "!!! 레인 $LANE: worktree 가 $BR 이 아니다 — 보류" >&2; return 7; }
  [ "$n" = 1 ] && [ -s "$LST/gated.sha" ] && [ "$(git -C "$REPO" rev-parse "$BR")" = "$(cat "$LST/gated.sha")" ] || { echo "!!! 레인 $LANE: $BR 끝이 게이트 통과 커밋이 아니다 (앞선 ${n}개) — 보류, discard 로 정리" >&2; return 7; }
  [ -z "$(g status --porcelain --untracked-files=all)" ] || { echo "!!! 레인 $LANE: worktree 에 미커밋 변경 — 보류" >&2; return 7; }
  orig=$(g rev-parse HEAD); dev=$(git -C "$REPO" rev-parse "$BASE")
  if [ "$(g rev-parse HEAD~1)" != "$dev" ]; then
    if ! g rebase -q "$BASE" >/dev/null 2>&1; then
      if conflicts=$(resolve_conflicts "$out"); then
        GIT_EDITOR=true g rebase --continue >/dev/null 2>&1 || { g rebase --abort; echo "!!! 레인 $LANE: 충돌 해소 뒤 rebase 계속 실패 — 보류" >&2; return 7; }
      else
        g rebase --abort; echo "!!! 레인 $LANE: rebase 충돌 (${conflicts:-해소 실패}) — 보류, 대화형 THINK 로" >&2; return 7
      fi
    fi
    # rebase 로 내용이 바뀌었으니 게이트를 다시 돈다.
    # 실패하면 rebase 전 커밋으로 되돌린다 — 되돌리지 않으면 검사 안 된 커밋이 ff 대상으로 나간다
    r=""
    # settle 은 요청 머리를 모른다 — 커밋 때 KIND 별 범위로 걸렀으니 여기서는 합집합으로 본다
    bad=$(g diff --name-only --no-renames "$BASE" HEAD | grep -vE "$ALLOW_FEAT_RE"); [ -z "$bad" ] || r="rebase 뒤 허용 밖 경로: $(echo $bad)"
    [ -n "$r" ] || { bad=$(g diff "$BASE" HEAD -U0 -- docs/wbs | bad_shas); [ -z "$bad" ] || r="rebase 뒤 develop 조상이 아닌 SHA: $(echo $bad)"; }
    [ -n "$r" ] || chk_isslist "$out/settle-check.txt" || r="rebase 뒤 iss-list 검사 실패"
    # 재생성 결과는 줄바꿈만 다를 수 있다(core.autocrlf) — 내용으로 비교하고 worktree 는 커밋 상태로 돌린다
    [ -n "$r" ] || cmp -s <(g show "HEAD:$ISS_LIST" | tr -d '\r') <(tr -d '\r' < "$LWT/$ISS_LIST") || r="rebase 뒤 ISS-LIST 가 다시 바뀌었다"
    g checkout -q -- "$ISS_LIST" 2>/dev/null
    [ -n "$r" ] || [ -z "$(g status --porcelain --untracked-files=all)" ] || r="rebase 뒤 worktree 에 남은 변경"
    [ -n "$r" ] || chk_phpunit tests/unit/IssueDocsPiiGuardTest.php "$out/settle-pii.txt" || r="rebase 뒤 PII 가드 실패"
    if [ -n "$r" ]; then
      g reset -q --hard "$orig"; g clean -fdq; echo "$orig" > "$LST/gated.sha"
      echo "!!! 레인 $LANE: $r — 보류 (rebase 전 상태로 되돌림)" >&2; return 7
    fi
    g rev-parse HEAD > "$LST/gated.sha"
  fi
  echo "$LANE $(g rev-parse HEAD)" > "$STATE/settle-pending"
  mark "$run" "settle-ready $(g rev-parse --short HEAD) (레인 $LANE, OPS ff 대기)"
  echo "=== 레인 $LANE ff 대상: $(g rev-parse HEAD) · 부모 = 현재 $BASE $dev"
  echo "    $(g log -1 --format=%s)"
  echo "--- OPS: git -C $REPO merge --ff-only $BR"
}

# develop ff 는 OPS 소관이다 — settle 은 레인 1개를 그때의 develop 위로 rebase · 재검사하고 ff 대상만 출력한다.
# 앞 레인의 ff 대상이 develop 조상이 되기 전에는 다른 레인을 rebase 하지 않는다(그 위로 다시 rebase 해야 하므로).
cmd_settle() {
  local want="" k pl="" ps=""
  if [ "${1:-}" = --lane ]; then want="${2:-}"; lane_ok "$want" || die "레인은 1~$LANES: '$want'"; fi
  gm_lock
  if [ -s "$STATE/settle-pending" ] && read -r pl ps < "$STATE/settle-pending"; then
    if git -C "$REPO" merge-base --is-ancestor "$ps" "$BASE" 2>/dev/null; then
      rm -f "$STATE/settle-pending"; pl=""
    else
      set_lane "$pl"
      if [ "$(git -C "$REPO" rev-parse -q --verify "$BR" 2>/dev/null)" != "$ps" ]; then
        rm -f "$STATE/settle-pending"; pl=""   # 그 레인을 discard 했거나 다시 돌렸다
      elif [ "$(git -C "$REPO" rev-parse -q --verify "$ps~1" 2>/dev/null)" != "$(git -C "$REPO" rev-parse "$BASE")" ]; then
        # 그 사이 develop 이 움직여 OPS 가 ff 할 수 없게 된 대상 — 대기를 풀고, 레인을 지정하지 않았으면 그 레인부터 다시 settle 한다
        rm -f "$STATE/settle-pending"
        echo "--- 레인 $pl 의 ff 대상(${ps:0:10})은 $BASE 가 움직여 ff 할 수 없다 — 대기를 풀었다"
      elif [ -n "$want" ] && [ "$want" != "$pl" ]; then
        die "레인 $pl 의 ff 대상(${ps:0:10})이 아직 $BASE 에 없다 — OPS ff 뒤 다시 settle" 7
      fi
    fi
  fi
  if [ -z "$want" ]; then
    want="$pl"
    if [ -z "$want" ]; then
      for k in $(seq 1 "$LANES"); do set_lane "$k"; [ -e "$LWT/.git" ] && [ "$(ahead)" != 0 ] && { want=$k; break; }; done
    fi
    [ -n "$want" ] || { echo "반영할 레인 없음"; return 0; }
  fi
  set_lane "$want"
  [ -e "$LWT/.git" ] || die "레인 $want worktree 없음"
  try_lock || die "레인 $want 실행 중 — 보류" 7
  settle_one; k=$?
  unlock; gm_unlock
  return "$k"
}

cmd_discard() {
  local want=1 n
  [ "${1:-}" = --yes ] || die "버리려면 think-oneshot.sh discard --yes [--lane N]"
  [ "${2:-}" = --lane ] && want="${3:-}"
  lane_ok "$want" || die "레인은 1~$LANES: '$want'"
  set_lane "$want"
  [ -e "$LWT/.git" ] || die "레인 $want worktree 없음: $LWT"
  gm_lock; lock; gm_unlock
  run=$(cat "$LST/last-run" 2>/dev/null); n=$(ahead)
  if [ "$n" != 0 ]; then
    g format-patch -q -o "${run:-$LST}/discarded" "$BASE..$BR"
    echo "--- 패치 보존: ${run:-$LST}/discarded"
  fi
  g rebase --abort >/dev/null 2>&1; g checkout -q -f "$BR" 2>/dev/null
  g reset -q --hard "$BASE"; g clean -fdq
  rm -f "$LST/gated.sha" "$LST/pending-targets"; mark "$run" "discarded"
  unlock
  echo "=== 레인 $LANE: $BR 를 $BASE 로 되돌렸다 (버린 커밋 ${n}개)"
}

# ── restore ──────────────────────────────────────────────────────────────
# 커밋하지 않은 run 의 회수본(withdrawn/)을 요청서 폴더로 되돌린다 — 형식 반려 뒤 재측정 없이 다시 발행할 때.
# 모델이 cp 로 하던 기계적 단계다(도구 · 훅 판정이 끼면 반려 하나가 재측정 run 이 된다 — 결정 9-H H-3).
#   격리분(quarantine/)은 되돌리지 않는다.
#   자리: 비었거나 회수 때 되돌린 이전본 그대로면 쓴다 · 회수본과 같으면 건너뛴다 · 그 밖(회수 뒤 누가 고쳤다)이면 하나도 쓰지 않는다.
#   쓴 뒤 발행 게이트(요청서 = pub_problem · 사본 = pub_content)를 다시 돌리고, 하나라도 걸리면 쓴 것을 전부 되돌린다.
#   실행 중인 run 이 같은 PUBLISH 이름을 쥐고 있으면 쓰지 않는다(그 run 의 발행분으로 잡혀 회수된다).
cmd_restore() {
  local d st p r w b x bad="" list="" wrote="" busy="" nw=0 ns=0
  [ -n "${1:-}" ] || die "복원할 run 폴더가 필요하다: think-oneshot.sh restore <run 폴더>"
  d=$(cd "$1" 2>/dev/null && pwd) || die "run 폴더 없음: $1"
  case "$d" in "$(cd "$STATE" 2>/dev/null && pwd)"/2?*) ;; *) die "run 폴더는 $STATE 아래 run 이어야 한다: $d" ;; esac
  st=$(head -1 "$d/STATE" 2>/dev/null | tr -d '\r')
  case "$st" in running*|committed*|settle-ready*|discarded*|"") die "이 run 은 복원 대상이 아니다(STATE: ${st:-없음})" ;; esac
  [ -d "$d/withdrawn" ] && list=$(cd "$d/withdrawn" && shopt -s globstar nullglob dotglob \
    && for p in **; do [ -f "$p" ] && printf '%s\n' "$p"; done)
  [ -n "$list" ] || die "회수본 없음: $d/withdrawn"
  gm_lock   # 다른 run 의 발행 스냅샷 · 회수와 겹치지 않게
  for x in "$STATE"/2*/; do
    x="${x%/}"; [ "$x" = "$d" ] && continue
    case "$(head -1 "$x/STATE" 2>/dev/null)" in running*) ;; *) continue ;; esac
    for p in $(REQ="$x/request.md" hdr PUBLISH | tr ',' ' '); do
      printf '%s\n' "$list" | grep -qxF -- "$p" && busy="$busy${busy:+ · }$p(${x##*/})"
    done
  done
  [ -z "$busy" ] || die "실행 중인 run 이 같은 요청서를 발행 중이다 — 아무것도 쓰지 않았다: $busy" 9
  while IFS= read -r p; do
    w="$d/withdrawn/$p"; b="$d/pub-before/$p"
    case "/$p/" in */../*) bad="$bad${bad:+ · }$p(..)"; continue ;; esac
    [ ! -e "$REQDIR/$p" ] || cmp -s "$w" "$REQDIR/$p" || { [ -f "$b" ] && cmp -s "$b" "$REQDIR/$p"; } \
      || bad="$bad${bad:+ · }$p"
  done <<< "$list"
  [ -z "$bad" ] || die "요청서 폴더의 판이 회수 뒤 바뀌었다 — 아무것도 쓰지 않았다: $bad" 9
  trap '' TERM INT HUP   # 쓰기 ~ 재검사 ~ 되돌리기는 끊기지 않게
  while IFS= read -r p; do
    w="$d/withdrawn/$p"
    [ -e "$REQDIR/$p" ] && cmp -s "$w" "$REQDIR/$p" && { ns=$((ns+1)); continue; }
    x=n; [ -e "$REQDIR/$p" ] && x=o
    mkdir -p "$REQDIR/$(dirname "$p")" && cp -p "$w" "$REQDIR/$p" || { bad="복사 실패: $p"; break; }
    wrote="$wrote$x $p"$'\n'; nw=$((nw+1))
  done <<< "$list"
  if [ -z "$bad" ]; then   # 인용 사본이 자리에 있어야 md5 를 본다 — 다 쓴 뒤 검사한다
    while IFS= read -r p; do
      case "$p" in ref/*) r=$(pub_content "$REQDIR/$p") ;; *) r=$(pub_problem "$REQDIR/$p" "$d/pub-before/$p") ;; esac
      [ -z "$r" ] || bad="$bad${bad:+ · }$p: $r"
    done <<< "$list"
  fi
  if [ -n "$bad" ]; then
    while read -r x p; do
      [ -n "$p" ] || continue
      if [ "$x" = o ]; then cp -p "$d/pub-before/$p" "$REQDIR/$p"; else rm -f "$REQDIR/$p"; fi \
        || echo "!!! 되돌리기 실패 — $REQDIR/$p 확인 필요" | tee -a "$d/WARN.md" >&2
    done <<< "$wrote"
    die "복원본이 발행 게이트에 걸려 쓴 것을 되돌렸다: $bad" 4
  fi
  printf '%s 복원 %s개 · 같아서 건너뜀 %s개\n%s' "$(date '+%F %T')" "$nw" "$ns" "$wrote" >> "$d/restored.log"
  echo "=== 회수본 복원: 씀 ${nw}개 · 같아서 건너뜀 ${ns}개 → $REQDIR (기록: $d/restored.log)"
}

cmd_status() {
  local k h
  for k in $(seq 1 "$LANES"); do
    set_lane "$k"
    [ -e "$LWT/.git" ] || continue
    h=$(cat "$LST/.lock/pid" 2>/dev/null)
    printf '레인 %s: %s · 미반영 커밋 %s · %s\n' "$k" "$LWT" "$(ahead)" \
      "$( { [ -n "$h" ] && kill -0 "$h" 2>/dev/null && echo "실행 중(PID $h · 대상 $(cat "$LST/.lock/targets" 2>/dev/null))"; } || echo 대기)"
  done
  ls -1d "$STATE"/2* 2>/dev/null | tail -10 | while read -r d; do
    printf '%s  %s\n' "$(basename "$d")" "$(cat "$d/STATE" 2>/dev/null)"
  done
  return 0   # run 폴더가 없으면 ls 실패가 pipefail 로 올라온다 — 상태 조회 자체는 성공
}

case "${1:-}" in
  init)    n=1; if [ "${2:-}" = --lane ]; then n="${3:-}"; lane_ok "$n" || die "레인은 1~$LANES: '$n'"; fi
           set_lane "$n"; cmd_init ;;
  run)     shift; cmd_run "$@" ;;
  settle)  shift; cmd_settle "$@" ;;
  discard) shift; cmd_discard "$@" ;;
  status)  cmd_status ;;
  restore) shift; cmd_restore "$@" ;;
  *)       sed -n '2,/^set -uo pipefail/p' "$0" | sed '$d' | sed 's/^# \?//' ;;
esac
