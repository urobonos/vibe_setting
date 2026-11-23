#!/usr/bin/env bash
# registry-utils.sh — Active Task Registry CRUD lib
# SSOT: ~/.claude/docs/claude-harness/tasks/20260515/active-task-registry/2026-05-15-active-task-registry-unified.md
#
# 사용:
#   source "$(dirname "$0")/lib/registry-utils.sh"
#   registry_init_if_missing
#   registry_add "slug" "product" "session_id" "cwd" "working_file"
#   registry_update "slug" "session_id" [status]
#   registry_remove "slug" "session_id"
#   registry_remove_slug "slug"           # sid 무관 같은 slug 전부 (작업 완료 이동)
#   registry_find "slug"                # 다른 sid 점유 감지용
#   registry_list_active                  # status=active 전체
#   registry_mark_stale "slug" "session_id"
#
# Lock: mkdir lock (POSIX atomic, Git Bash on Windows 동작 검증 완료 — flock 부재 대안) + lock 디렉토리 안 소유자 기록
#
#   o.<pid>.<epoch>.<nonce>  소유자. pid = $BASHPID (MSYS PID — 서브셸에서 잡으면 그 서브셸), epoch = 잡은 시각, 내용 = 호출 스크립트명
#   s.<epoch>.<pid>.<nonce>  소유자 파일이 없는 lock 을 처음 본 대기자의 관측 시각
#
#   회수 판정은 셸 내장만 쓴다 (글롭·파라미터 확장·kill -0·$EPOCHSECONDS·리다이렉션) — 이 PC 는 부하 시 fork 1회가 1초를 넘어
#   대기 루프에 프로세스를 하나 넣을 때마다 hook timeout(5초) 안의 재시도가 그만큼 준다.
#     소유자가 모두 죽었거나(kill -0 실패) TTL 을 넘었다 → 즉시 회수. 판정은 한 곳 — 하나라도 살아 있으면 대기, 아니면 본 소유자 전부가 회수 대상
#     소유자 파일이 없다(mkdir 직후 기록 전에 죽음) → 가장 오래된 s.* 가 OWNERLESS_SEC 를 넘으면 회수.
#       디렉토리 mtime 은 stat/find fork 가 필요해 관측 시각으로 잰다 — 시계는 생성이 아니라 첫 관측부터 간다.
#   단독 소유 = 쓰고-확인: 내 소유자 파일을 새로 쓴 뒤 o.* 가 내 것 하나뿐일 때만 성공, 아니면 내 파일을 지우고 양보한다 (획득·회수 공통).
#     확인을 통과한 산 소유자 파일은 누구도 이름을 바꾸거나 지우지 않으므로(TTL 회수 제외) 둘이 함께 통과하지 못한다.
#   회수 = 내 소유자 파일 먼저 → 판정한 비생존 소유자 파일 전부(죽은 소유자의 임시 파일 포함)나 가장 오래된 표식을 rm 1회로 삭제 → 확인.
#     rename 하지 않는다 — Windows rename 은 핸들 기반이라, 늦게 실행된 남의 rename 이 확인을 끝낸 산 소유자 파일의 이름을 바꿀 수 있다
#     (같은 파일의 mv 가 두 번 성공한 실측). 늦게 실행된 남의 rm 은 이미 지운 파일 객체에만 닿는다.
#     내 파일이 비생존 파일보다 먼저 생겨 소유자 0개 구간이 없다 — 회수자가 바로 죽어도(hook timeout) "소유자 없음" 30초가 아니라
#     죽은 소유자로 즉시 다시 회수된다. 디렉토리는 지우지 않고 이어받는다. 동시 회수자는 서로의 파일을 보고 함께 양보할 수 있다 —
#     다음 재시도에서 수렴한다. 회수 기록은 확인을 통과한 쪽만 남긴다.
#   해제 = o.<내 토큰> 이 있을 때만 rm -d (내 파일 → 표식 → 디렉토리, 빈 디렉토리만 지운다). 남의 o.* 는 건드리지 않는다.
#
# 전제와 한계 — "소유자 bash 가 죽으면 임계 구역도 끝났다"는 MSYS 에서 성립하지 않는다.
#   소유자만 종료돼도, Claude Code 처럼 트리째(taskkill /T /F) 종료돼도 자식(awk·mv)이 살아남을 수 있다 (custom-plugin/taskflow/bin/lib/claude-run.sh 주석과 같은 현상).
#   그래서 REGISTRY 임시 파일은 소유자별(REGISTRY.md.tmp.<토큰>)이다 — 살아남은 자식이 다음 소유자가 쓰는 중인 파일을 게시하지 못한다.
#   죽은 소유자(dead)를 회수하면 그 토큰의 임시 파일이 남아 있을 때만 같은 rm 으로 지운다. ttl(소유자 생존)·malformed(토큰 불명)는 건드리지 않는다.
#   남는 창 = TTL 회수(설계 — 살아 있어도 TTL 을 넘긴 소유자는 회수한다) · 이미 떠 있던 고아 자식 mv 가 완결된 옛 스냅샷을 게시해
#     그 사이 갱신 1건이 사라지는 것 (표가 잘리지는 않는다).

REGISTRY_PATH="${REGISTRY_PATH:-$HOME/.claude/docs/working/REGISTRY.md}"
REGISTRY_LOCK="${REGISTRY_LOCK:-/tmp/claude-registry.lock.d}"
REGISTRY_LOCK_RETRIES="${REGISTRY_LOCK_RETRIES:-50}"
REGISTRY_LOCK_SLEEP="${REGISTRY_LOCK_SLEEP:-0.1}"
# 소유자가 살아 있어도 회수하는 상한 (분) — PID 재사용 대비 마지막 안전망. 정상 보유는 ms~초 단위다.
REGISTRY_LOCK_TTL_MIN="${REGISTRY_LOCK_TTL_MIN:-2}"
# 소유자 기록이 없는 lock 을 회수하기까지 (초) — 최대 hook timeout(10초)의 3배.
REGISTRY_LOCK_OWNERLESS_SEC="${REGISTRY_LOCK_OWNERLESS_SEC:-30}"
_REGISTRY_LOCK_TOKEN="${_REGISTRY_LOCK_TOKEN:-}"

# _registry_lock_drop <lock_dir> <token> — 내 소유자 파일을 지우고, 남은 소유자가 없으면 표식까지 치워 디렉토리를 지운다.
#   내 파일을 지운 순간 대기자가 "소유자 없음"으로 보고 표식을 쓰면 디렉토리가 남아 다음 대기자들이 30초 막힌다 →
#   남의 o.* 가 없을 때만 표식을 치우고 다시 지운다 (2회 상한 — 이 드문 경로에서만 fork 가 는다).
_registry_lock_drop() {
  local n=0
  local -a own mk
  mk=("$1"/s.*); [ -e "${mk[0]-}" ] || mk=()
  rm -d -- "$1/o.$2" "${mk[@]}" "$1" 2>/dev/null && return 0
  while [ "$n" -lt 2 ] && [ -d "$1" ]; do
    own=("$1"/o.*); [ -e "${own[0]-}" ] && return 0
    mk=("$1"/s.*); [ -e "${mk[0]-}" ] || mk=()
    rm -d -- "${mk[@]}" "$1" 2>/dev/null && return 0
    n=$((n + 1))
  done
  return 0
}

# _registry_lock_claim <lock_dir> <token> [지울 파일...] — 소유자 파일을 새로 쓰고, 회수면 그 뒤에 판정한 비생존 파일·표식을 rm 1회로
#   지운 다음, o.* 가 내 것 하나뿐이면 0 (쓰고-확인). 아니면(동시 회수·늦은 기록으로 남의 소유자 파일이 같이 있음)
#   내 파일을 지우고 1 — 둘이 동시에 쥐지 않는다.
_registry_lock_claim() {
  local -a own
  printf '%s\n' "${0##*/}" 2>/dev/null >"$1/o.$2" || return 1
  [ "$#" -gt 2 ] && rm -f -- "${@:3}" 2>/dev/null
  own=("$1"/o.*)
  if [ "${#own[@]}" -eq 1 ] && [ "${own[0]}" = "$1/o.$2" ]; then
    _REGISTRY_LOCK_TOKEN="$2"
    return 0
  fi
  _registry_lock_drop "$1" "$2"
  return 1
}

# _registry_lock_note <lock_dir> <사유> <log_event 필드> — 회수 기록(stderr + log_event) 형식을 한 곳에 둔다. 확인을 통과한 회수자만 부른다.
_registry_lock_note() {
  echo "[registry-utils] lock 회수 ($2): $1" >&2
  declare -F log_event >/dev/null && log_event "registry-lock" "reclaim" "$3 by_pid=$BASHPID by_script=${0##*/}"
  return 0
}

registry_lock_acquire() {
  local L="$REGISTRY_LOCK" i=0 nonce f n pid ep w live scr oldep k age
  local ttl=$((REGISTRY_LOCK_TTL_MIN * 60))
  local -a own mk vic vmsg vlog
  # 토큰 = <pid>.<잡은 시각>.<nonce> — 시각은 claim 순간에 붙인다 (대기 시간이 TTL 에 들어가지 않게)
  printf -v nonce '%s%s' "${EPOCHREALTIME#*[.,]}" "$RANDOM"
  while :; do
    if mkdir "$L" 2>/dev/null; then
      _registry_lock_claim "$L" "$BASHPID.$EPOCHSECONDS.$nonce" && return 0
    else
      own=("$L"/o.*); [ -e "${own[0]-}" ] || own=()
      if [ "${#own[@]}" -gt 0 ]; then
        # 생존 판정은 여기 한 곳 — 하나라도 살아 있으면 대기. 모두 비생존이면 본 소유자 전부를 사유와 함께 회수 대상(vic)에 담는다
        live=0; vic=(); vmsg=(); vlog=()
        for f in "${own[@]}"; do
          n=${f##*/o.}; pid=${n%%.*}; n=${n#*.}; ep=${n%%.*}
          if ! [[ $pid =~ ^[0-9]+$ && $ep =~ ^[0-9]+$ ]]; then w=malformed; ep=$EPOCHSECONDS   # 형식 밖 이름
          elif ! kill -0 "$pid" 2>/dev/null; then w=dead
          elif [ $((EPOCHSECONDS - ep)) -ge "$ttl" ]; then w=ttl
          else live=1; break; fi
          scr=""; read -r scr 2>/dev/null <"$f"   # 2> 를 먼저 — 경쟁자가 먼저 지웠을 때 오류 메시지를 막는다
          age=$((EPOCHSECONDS - ep)); vic+=("$f")
          vmsg+=("$w: pid=$pid script=${scr:-?} 보유 ${age}s"); vlog+=("why=$w owner_pid=$pid owner_script=${scr:-?} held=${age}s")
          # 죽은 소유자의 임시 파일 — 살아남은 자식 mv 가 나중에 옛 스냅샷을 게시하지 못하게 같은 rm 으로 지운다 (있을 때만)
          [ "$w" = dead ] && [ -e "$REGISTRY_PATH.tmp.${f##*/o.}" ] && vic+=("$REGISTRY_PATH.tmp.${f##*/o.}")
        done
        if [ "$live" -eq 0 ] && _registry_lock_claim "$L" "$BASHPID.$EPOCHSECONDS.$nonce" "${vic[@]}"; then
          for k in "${!vmsg[@]}"; do _registry_lock_note "$L" "${vmsg[k]}" "${vlog[k]}"; done   # 회수 기록은 확인을 통과했을 때만 — 양보한 쪽은 남기지 않는다
          return 0
        fi
      elif [ -d "$L" ]; then
        mk=("$L"/s.*); [ -e "${mk[0]-}" ] || mk=()
        if [ "${#mk[@]}" -eq 0 ]; then
          : 2>/dev/null >"$L/s.$EPOCHSECONDS.$BASHPID.$nonce"
        else
          oldep=""
          for n in "${mk[@]}"; do
            ep=${n##*/s.}; ep=${ep%%.*}; [[ $ep =~ ^[0-9]+$ ]] || ep=0
            if [ -z "$oldep" ] || [ "$ep" -lt "$oldep" ]; then oldep=$ep; f=$n; fi
          done
          if [ $((EPOCHSECONDS - oldep)) -ge "$REGISTRY_LOCK_OWNERLESS_SEC" ] &&
            _registry_lock_claim "$L" "$BASHPID.$EPOCHSECONDS.$nonce" "$f"; then
            age=$((EPOCHSECONDS - oldep))
            _registry_lock_note "$L" "ownerless: 소유자 기록 없음 ${age}s" "why=ownerless seen=${age}s"
            return 0
          fi
        fi
      fi
    fi
    i=$((i + 1))
    if [ "$i" -ge "$REGISTRY_LOCK_RETRIES" ]; then
      echo "[registry-utils] lock timeout: $L" >&2
      return 1
    fi
    sleep "$REGISTRY_LOCK_SLEEP"
  done
}

# 내 토큰의 소유자 파일이 있을 때만 해제한다 — 내가 회수당한 뒤 남이 다시 잡은 lock 은 건드리지 않는다.
registry_lock_release() {
  local tok="${_REGISTRY_LOCK_TOKEN:-}"
  _REGISTRY_LOCK_TOKEN=""
  [ -n "$tok" ] && [ -e "$REGISTRY_LOCK/o.$tok" ] || return 0
  _registry_lock_drop "$REGISTRY_LOCK" "$tok"
}

# registry_sanitize_into <변수명> <값> — 허용 밖 ASCII 를 지운 값을 변수에 담는다.
#   허용 = ASCII 영숫자 · / _ : . - 와 모든 비ASCII(UTF-8 한글 작업명 등). `LC_ALL=C tr -cd '[:alnum:]/_:.\200-\377-'` 와 바이트 동치.
#   셸 내장만 쓴다 — Git Bash 는 fork 1회가 0.1~0.3초라 tr 파이프를 필드마다 띄우면 5초 hook timeout 을 넘는다.
#   동치 회귀 = hooks/tests/registry-hook-test.sh
registry_sanitize_into() {
  local _rs_in="$2" _rs_out="" _rs_ch _rs_i
  if [[ "$_rs_in" == *[![:alnum:]/_:.-]* ]]; then
    for ((_rs_i = 0; _rs_i < ${#_rs_in}; _rs_i++)); do
      _rs_ch="${_rs_in:_rs_i:1}"
      case "$_rs_ch" in
        [[:alnum:]/_:.-]) _rs_out+="$_rs_ch" ;;
        [[:ascii:]]) ;;
        *) _rs_out+="$_rs_ch" ;;
      esac
    done
  else
    _rs_out="$_rs_in"
  fi
  printf -v "$1" '%s' "$_rs_out"
}

registry_init_if_missing() {
  if [ ! -f "$REGISTRY_PATH" ]; then
    mkdir -p "$(dirname "$REGISTRY_PATH")"
    cat >"$REGISTRY_PATH" <<'EOF'
# Active Work Registry

> SSOT: working/ 진행 중 작업의 글로벌 인덱스. hook 자동 갱신.
> 갱신 주체: working-{register,heartbeat,release,stale-cleanup}.sh + working-lifecycle.sh
> 형식: 마크다운 표 1개. 직접 편집 금지 (race 보호 — registry-utils.sh 경유).

| slug | product | session_id | started | last_update | status | cwd | working_file |
|------|---------|-----------|---------|-------------|--------|-----|-------------|
EOF
  fi
}

# 데이터 라인 식별: `|` 시작 + 첫 컬럼이 slug 헤더 / 구분자 아닌 것
# 마크다운 표 컬럼 = ` | ` 구분 (pipe + space)
# awk -F ' \\| ' 시 라인 = `| s | p | sid | ... |`
#   → $1 = "|", $2 = "s", $3 = "p", $4 = "sid", ...

# awk FS = `[[:space:]]*\|[[:space:]]*` — 마크다운 표 ` | ` 분리 + 라인 시작/끝 pipe 처리
# 결과 인덱스: $1 = "" (라인 시작 |), $2 = slug, $3 = product, $4 = sid, $5 = started,
#              $6 = last_update, $7 = status, $8 = cwd, $9 = working_file, $10 = "" (라인 끝 |)
REGISTRY_FS='[[:space:]]*\\|[[:space:]]*'
# 데이터 행 판정: 구분자 행(`|------|-----|`)만 제외한다 — slug·product 두 칸이 모두 대시일 때.
#   slug 하나만 보면 slug `-` 인 실제 행이 add dedup·release 에서 통째로 빠져 누적·미정리된다.

registry_find() {
  local slug
  registry_sanitize_into slug "$1"
  registry_init_if_missing
  awk -v slug="$slug" -F"$REGISTRY_FS" '
    /^\|/ && $2 != "slug" && !($2 ~ /^-+$/ && $3 ~ /^-+$/) && $2 == slug { print }
  ' "$REGISTRY_PATH" 2>/dev/null
}

registry_list_active() {
  registry_init_if_missing
  awk -F"$REGISTRY_FS" '
    /^\|/ && $2 != "slug" && !($2 ~ /^-+$/ && $3 ~ /^-+$/) && $7 == "active" { print }
  ' "$REGISTRY_PATH" 2>/dev/null
}

# 쓰기 = lock 을 쥔 채 내 토큰 이름의 임시 파일(REGISTRY.md.tmp.<토큰>)에 쓰고 mv 로 게시한다.
#   고정 이름이면 죽은 소유자의 살아남은 자식(mv)이 다음 소유자가 쓰는 중인 파일을 게시해 표가 잘린다 (lock 절 "전제와 한계").
# _registry_tmp_drop <tmp> — 게시하지 못하고 남은 내 임시 파일을 지운다 (소유자별 이름이라 남기면 쌓인다). 정상 경로는 fork 0.
_registry_tmp_drop() {
  [ -e "$1" ] || return 0
  rm -- "$1" 2>/dev/null
  return 0
}

registry_remove() {
  local slug sid tmp
  registry_sanitize_into slug "$1"
  registry_sanitize_into sid "$2"
  registry_init_if_missing
  registry_lock_acquire || return 1
  tmp="$REGISTRY_PATH.tmp.$_REGISTRY_LOCK_TOKEN"
  awk -v slug="$slug" -v sid="$sid" -F"$REGISTRY_FS" '
    /^\|/ && $2 != "slug" && !($2 ~ /^-+$/ && $3 ~ /^-+$/) && $2 == slug && $4 == sid { next }
    { print }
  ' "$REGISTRY_PATH" >"$tmp" && mv "$tmp" "$REGISTRY_PATH"
  _registry_tmp_drop "$tmp"
  registry_lock_release
  return 0
}

# registry_remove_slug <slug> — slug 가 같은 행을 sid 무관하게 모두 지운다 (작업 완료 = working-lifecycle 이동 신호).
#   registry_remove(slug+sid) 는 그대로 두고 함수를 나눈다 — sid 를 비워 부르면 남의 세션 행까지 지우는 식의 의미 확장을 만들지 않는다.
#   REGISTRY 가 없으면 만들지 않는다(지울 것이 없다). 빈 slug·대시뿐인 slug 는 지우지 않는다 (구분자 행과 구별 불가 — add 도 거부).
registry_remove_slug() {
  local slug tmp
  registry_sanitize_into slug "$1"
  [ -n "$slug" ] && [[ ! "$slug" =~ ^-+$ ]] && [ -f "$REGISTRY_PATH" ] || return 0
  registry_lock_acquire || return 1
  tmp="$REGISTRY_PATH.tmp.$_REGISTRY_LOCK_TOKEN"
  awk -v slug="$slug" -F"$REGISTRY_FS" '
    /^\|/ && $2 != "slug" && !($2 ~ /^-+$/ && $3 ~ /^-+$/) && $2 == slug { next }
    { print }
  ' "$REGISTRY_PATH" >"$tmp" && mv "$tmp" "$REGISTRY_PATH"
  _registry_tmp_drop "$tmp"
  registry_lock_release
  return 0
}

# registry_add <slug> <product> <sid> <cwd> <working_file> [배열_변수명]
#   같은 slug+sid 행이 있으면 started 를 보존해 갱신하고, 없으면 추가한다 (status=active, last_update=지금).
#   배열_변수명을 주면 갱신 직전의 같은 slug 행 전부(sid 무관)를 그 배열에 담는다 — 호출부가 타 세션 점유를 판정한다.
#   REGISTRY 는 awk 1회로 읽는다. 등록 hook(PreToolUse, timeout 5초) 경로라 fork 하나가 곧 지연이다.
registry_add() {
  local slug product sid cwd_val wfile started now scan line _ra_tmp
  if [ -n "${6:-}" ]; then local -n _ra_rows="$6"; else local -a _ra_rows; fi
  _ra_rows=()
  registry_sanitize_into slug "$1"
  registry_sanitize_into product "$2"
  registry_sanitize_into sid "$3"
  registry_sanitize_into cwd_val "$4"
  registry_sanitize_into wfile "$5"
  printf -v now '%(%Y-%m-%d %H:%M)T' -1
  started="$now"

  [ -z "$slug" ] && { echo "[registry-utils] slug empty" >&2; return 1; }
  [[ "$slug" =~ ^-+$ ]] && { echo "[registry-utils] slug 가 대시뿐 — 구분자 행과 구별 불가: $slug" >&2; return 1; }
  [ -z "$sid" ] && { echo "[registry-utils] sid empty" >&2; return 1; }

  registry_init_if_missing
  registry_lock_acquire || return 1
  _ra_tmp="$REGISTRY_PATH.tmp.$_REGISTRY_LOCK_TOKEN"

  # 한 번 읽어 둘로 나눈다 — 같은 slug+sid 행을 뺀 표는 stdout(→ tmp), 같은 slug 행과 보존할 started 는 fd 3(→ scan).
  # 같은 slug+sid 행이 여럿이면 첫 행의 started 를 쓴다.
  scan="$(awk -v slug="$slug" -v sid="$sid" -F"$REGISTRY_FS" '
    /^\|/ && $2 != "slug" && !($2 ~ /^-+$/ && $3 ~ /^-+$/) && $2 == slug {
      print > "/dev/fd/3"
      if ($4 == sid) { if (!found) { found = 1; kept = $5 }; next }
    }
    { print }
    END { print "STARTED " kept > "/dev/fd/3" }
  ' "$REGISTRY_PATH" 3>&1 >"$_ra_tmp" 2>/dev/null)"
  while IFS= read -r line; do
    case "$line" in
      'STARTED '*) [ -n "${line#STARTED }" ] && started="${line#STARTED }" ;;
      '|'*) _ra_rows+=("$line") ;;
    esac
  done <<<"$scan"

  printf '| %s | %s | %s | %s | %s | %s | %s | %s |\n' \
    "$slug" "$product" "$sid" "$started" "$now" "active" "$cwd_val" "$wfile" \
    >>"$_ra_tmp"
  mv "$_ra_tmp" "$REGISTRY_PATH"
  _registry_tmp_drop "$_ra_tmp"

  registry_lock_release
  return 0
}

# 원자 claim — lock 안에서 active 점유 확인 + add 를 한 번에 수행해
# registry_find(확인) → registry_add(점유) 분리로 인한 TOCTOU race 를 차단한다.
# 병렬 워커(tick-team)가 동시에 같은 slug 를 잡는 것을 원천 방지한다.
#   registry_claim <slug> <product> <sid> <cwd> <working_file>
#   stdout: CLAIMED:<slug> (신규 점유) / ALREADY:<sid> (본인 재claim) / TAKEN:<other_sid> (타 sid 점유 — 같은 slug 또는 부모 task·자식 step 관계) / ERR:<사유>
registry_claim() {
  local slug product sid cwd_val wfile now started other existing_started tmp
  registry_sanitize_into slug "$1"
  registry_sanitize_into product "$2"
  registry_sanitize_into sid "$3"
  registry_sanitize_into cwd_val "$4"
  registry_sanitize_into wfile "$5"
  printf -v now '%(%Y-%m-%d %H:%M)T' -1
  [ -z "$slug" ] && { echo "ERR:slug-empty"; return 1; }
  [[ "$slug" =~ ^-+$ ]] && { echo "ERR:slug-dash-only"; return 1; }
  [ -z "$sid" ]  && { echo "ERR:sid-empty"; return 1; }

  registry_init_if_missing
  registry_lock_acquire || { echo "ERR:lock-timeout"; return 1; }

  # ── lock 구간: 확인 + add 원자 ──
  other=$(awk -v slug="$slug" -F"$REGISTRY_FS" '
    /^\|/ && $2!="slug" && !($2~/^-+$/ && $3~/^-+$/) && $2==slug && $7=="active" { print $4; exit }
  ' "$REGISTRY_PATH" 2>/dev/null)

  if [ -n "$other" ]; then
    registry_lock_release
    [ "$other" = "$sid" ] && { echo "ALREADY:$sid"; return 0; }
    echo "TAKEN:$other"; return 3
  fi

  # 입도가 다른 점유 — step slug(`{작업명}-step-NN`) 와 task slug(`{작업명}`) 는 같은 작업의 두 입도다.
  #   문자열 일치만 보면 task 를 점유한 세션과 그 step 을 잡는 세션이 서로를 못 봐 중복 착수한다.
  #   부모/자식 관계(어느 쪽이든)에 타 sid 의 active 점유가 있으면 막는다. 본인 점유는 막지 않는다.
  other=$(awk -v slug="$slug" -v sid="$sid" -F"$REGISTRY_FS" '
    function parent(s) { return match(s, /-step-[0-9]+(-|$)/) ? substr(s, 1, RSTART - 1) : "" }
    /^\|/ && $2!="slug" && !($2~/^-+$/ && $3~/^-+$/) && $7=="active" && $4!=sid {
      if ((parent(slug) != "" && parent(slug) == $2) || (parent($2) != "" && parent($2) == slug)) { print $4; exit }
    }
  ' "$REGISTRY_PATH" 2>/dev/null)
  if [ -n "$other" ]; then
    registry_lock_release
    echo "TAKEN:$other"; return 3
  fi

  # started 보존 (동일 slug+sid 기존 entry 있으면)
  started="$now"
  existing_started=$(awk -v slug="$slug" -v sid="$sid" -F"$REGISTRY_FS" '
    /^\|/ && $2==slug && $4==sid { print $5; exit }
  ' "$REGISTRY_PATH" 2>/dev/null)
  [ -n "$existing_started" ] && started="$existing_started"

  tmp="$REGISTRY_PATH.tmp.$_REGISTRY_LOCK_TOKEN"
  awk -v slug="$slug" -v sid="$sid" -F"$REGISTRY_FS" '
    /^\|/ && $2!="slug" && !($2~/^-+$/ && $3~/^-+$/) && $2==slug && $4==sid { next }
    { print }
  ' "$REGISTRY_PATH" >"$tmp"
  printf '| %s | %s | %s | %s | %s | %s | %s | %s |\n' \
    "$slug" "$product" "$sid" "$started" "$now" "active" "$cwd_val" "$wfile" >>"$tmp"
  mv "$tmp" "$REGISTRY_PATH"
  _registry_tmp_drop "$tmp"

  registry_lock_release
  echo "CLAIMED:$slug"
  return 0
}

# rc 0 = 고친 표를 게시함 · 1 = lock 획득 실패 · 2 = 쓰기(awk·게시 mv) 실패 — 1·2 는 REGISTRY 그대로다.
registry_update() {
  local slug sid status now tmp rc=0
  registry_sanitize_into slug "$1"
  registry_sanitize_into sid "$2"
  status="${3:-active}"
  registry_sanitize_into status "$status"
  printf -v now '%(%Y-%m-%d %H:%M)T' -1

  registry_init_if_missing
  registry_lock_acquire || return 1
  tmp="$REGISTRY_PATH.tmp.$_REGISTRY_LOCK_TOKEN"

  # printf 명시 출력 — OFS+빈 $1/$NF 로 인한 라인 양끝 공백 회피
  awk -v slug="$slug" -v sid="$sid" -v status="$status" -v now="$now" -F"$REGISTRY_FS" '
    /^\|/ && $2 != "slug" && !($2 ~ /^-+$/ && $3 ~ /^-+$/) && $2 == slug && $4 == sid {
      printf "| %s | %s | %s | %s | %s | %s | %s | %s |\n", $2, $3, $4, $5, now, status, $8, $9
      next
    }
    { print }
  ' "$REGISTRY_PATH" >"$tmp" && mv "$tmp" "$REGISTRY_PATH" || rc=2
  _registry_tmp_drop "$tmp"

  registry_lock_release
  return "$rc"
}

registry_mark_stale() {
  registry_update "$1" "$2" "stale"
}

# Lock 파일 (state/sessions/{slug}/{sid}.lock) lifecycle
SESSIONS_DIR="${SESSIONS_DIR:-$HOME/.claude/state/sessions}"

session_lock_create() {
  local slug sid lock_dir lock_file
  registry_sanitize_into slug "$1"
  registry_sanitize_into sid "$2"
  lock_dir="$SESSIONS_DIR/$slug"
  lock_file="$lock_dir/$sid.lock"
  [ -d "$lock_dir" ] || mkdir -p "$lock_dir"
  : >"$lock_file"
}

session_lock_touch() {
  local slug sid lock_file
  registry_sanitize_into slug "$1"
  registry_sanitize_into sid "$2"
  lock_file="$SESSIONS_DIR/$slug/$sid.lock"
  [ -f "$lock_file" ] && touch "$lock_file" 2>/dev/null
  return 0
}

session_lock_remove() {
  local slug sid lock_file lock_dir
  registry_sanitize_into slug "$1"
  registry_sanitize_into sid "$2"
  lock_dir="$SESSIONS_DIR/$slug"
  lock_file="$lock_dir/$sid.lock"
  [ -f "$lock_file" ] && rm -f "$lock_file" 2>/dev/null
  rmdir "$lock_dir" 2>/dev/null || true
  return 0
}

# 작업(slug)의 session lock 을 세션 무관하게 모두 지운다 (완료 이동). 폴더는 session_lock_create 와 같은 정제 키로 찾는다 —
#   원문으로 찾으면 `#`·공백·괄호가 든 작업명은 lock 이 남는다. 키는 $SESSIONS_DIR 바로 아래 폴더 이름 하나여야 한다 — 정제는 `.`·`/` 를
#   남기므로 빈 키·`.`(= $SESSIONS_DIR 자체)·`..`·`/` 가 든 키(= 그 밖)는 아무것도 하지 않는다 (`..` 면 부모 폴더의 *.lock 을 지운다).
session_lock_remove_slug() {
  local slug
  registry_sanitize_into slug "$1"
  case "$slug" in "" | . | .. | */*) return 0 ;; esac
  [ -d "$SESSIONS_DIR/$slug" ] || return 0
  rm -f "$SESSIONS_DIR/$slug"/*.lock 2>/dev/null
  rmdir "$SESSIONS_DIR/$slug" 2>/dev/null || true
  return 0
}

session_lock_list_stale() {
  local stale_hours="${STALE_HOURS:-24}"
  local stale_minutes=$((stale_hours * 60))
  [ -d "$SESSIONS_DIR" ] || return 0
  find "$SESSIONS_DIR" -name '*.lock' -type f -mmin "+$stale_minutes" 2>/dev/null
}

# 본 세션 sid 의 모든 active entry 를 status(기본 paused) 로 변경 + 바꾼 entry 의 session lock 제거.
# 세션 일괄 해제의 단일 구현 — hook·커맨드가 본 세션 점유 entry/lock 을 일괄 release 할 때 부르는 진입점.
# 각 registry_update 가 자체 lock acquire/release (slug 추출은 lock 밖). stdout = 결과 1줄.
# rc 1 = sid 가 비었거나, lock 대기 초과·쓰기 실패로 못 바꾼 행이 있음 (그 행은 active · session lock 그대로 — 다음 호출이 다시 시도한다).
registry_release_session() {
  local sid status slugs slug released=0 failed=0
  registry_sanitize_into sid "$1"
  status="${2:-paused}"
  registry_sanitize_into status "$status"
  [ -z "$sid" ] && { echo "[registry-utils] release_session: sid empty"; return 1; }

  registry_init_if_missing

  # 본 sid 의 active entry slug 목록 (sid = $4, status = $7)
  slugs="$(awk -F"$REGISTRY_FS" -v sid="$sid" '
    /^\|/ && $2!="slug" && !($2~/^-+$/ && $3~/^-+$/) && $4==sid && $7=="active" { print $2 }
  ' "$REGISTRY_PATH" 2>/dev/null)"

  if [ -z "$slugs" ]; then
    echo "[registry-utils] release_session: 본 세션($sid) active entry 0건"
    return 0
  fi

  # registry_update 의 실패 = lock 획득 실패(rc 1) 또는 쓰기 실패(rc 2). 어느 쪽이든 첫 실패 뒤 남은 행은 시도하지 않는다 —
  #   lock 은 같은 보유자가 쥐고 있어 행마다 대기 예산을 다시 쓰면 전체 대기가 행 수에 비례해 hook timeout 을 넘고
  #   (대기 = 호출 1회 예산), 쓰기 실패는 원인을 모르니 같은 규칙으로 멈춘다.
  #   session lock 은 바꾼 행만 지운다 — 못 바꾼 행은 active 로 남는데 lock 까지 지우면, 세션이 그대로 끝났을 때
  #   lock 파일로 행을 찾는 SessionStart stale-cleanup(24시간 뒤)이 그 행을 stale 로 돌리지 못한다 (다른 세션 claim 이 계속 TAKEN).
  while IFS= read -r slug; do
    [ -n "$slug" ] || continue
    if [ "$failed" -eq 0 ] && registry_update "$slug" "$sid" "$status" 2>/dev/null; then
      released=$((released + 1))
      session_lock_remove "$slug" "$sid" 2>/dev/null
    else
      failed=$((failed + 1))
    fi
  done <<< "$slugs"

  if [ "$failed" -gt 0 ]; then
    echo "[registry-utils] release_session: 본 세션($sid) entry ${released}건 → $status · ${failed}건 lock 대기 초과·쓰기 실패로 그대로(active)"
    return 1
  fi
  echo "[registry-utils] release_session: 본 세션($sid) entry ${released}건 → $status"
  return 0
}

# orphan lock — REGISTRY 에 매칭 entry 가 없는 session lock 파일 경로를 나열한다.
#   registry_orphan_locks   → "slug<TAB>sid<TAB>경로" 0줄 이상
#
# 세션이 비정상 종료하면 lock 만 남아 `/taskflow:ps` 가 orphan-lock 으로 세던 것을 함수화했다.
#   판정식이 ps.md 와 watch.md 두 곳에 복붙되면 갈라지므로 여기가 SSOT.
#   소비처: custom-plugin/taskflow/commands/{ps,watch}.md
registry_orphan_locks() {
  local lk sid slug
  [ -d "$SESSIONS_DIR" ] || return 0
  find "$SESSIONS_DIR" -name '*.lock' -type f 2>/dev/null | while IFS= read -r lk; do
    sid=$(basename "$lk" .lock)
    slug=$(basename "$(dirname "$lk")")
    registry_find "$slug" 2>/dev/null | grep -q "$sid" || printf '%s\t%s\t%s\n' "$slug" "$sid" "$lk"
  done
}
