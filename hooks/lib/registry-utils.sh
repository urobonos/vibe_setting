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
#   registry_find "slug"                # 다른 sid 점유 감지용
#   registry_list_active                  # status=active 전체
#   registry_mark_stale "slug" "session_id"
#
# Lock: mkdir lock (POSIX atomic, Git Bash on Windows 동작 검증 완료 — flock 부재 대안)

REGISTRY_PATH="${REGISTRY_PATH:-$HOME/.claude/docs/working/REGISTRY.md}"
REGISTRY_LOCK="${REGISTRY_LOCK:-/tmp/claude-registry.lock.d}"
REGISTRY_LOCK_RETRIES="${REGISTRY_LOCK_RETRIES:-50}"
REGISTRY_LOCK_SLEEP="${REGISTRY_LOCK_SLEEP:-0.1}"
# stale lock 회수 임계 (분): 정상 lock 은 ms~초 단위 보유 → TTL 초과 = 소유 프로세스 즉사 후 미해제 orphan.
REGISTRY_LOCK_TTL_MIN="${REGISTRY_LOCK_TTL_MIN:-2}"

registry_lock_acquire() {
  local i=0
  while ! mkdir "$REGISTRY_LOCK" 2>/dev/null; do
    # stale steal — acquire 후 rmdir 전 프로세스가 즉사하면 lock 이 영구 잔존해 모든 CRUD 가
    #   retry 소진 후 silent 실패(REGISTRY 동결)한다. mtime 기반으로 회수한다(Git Bash 는
    #   kill -0 PID liveness 가 불확실 → dispatch-utils 의 TTL 방식과 정합). mkdir atomic 으로
    #   회수 race 는 안전하다.
    if [ -d "$REGISTRY_LOCK" ] && find "$REGISTRY_LOCK" -maxdepth 0 -mmin "+$REGISTRY_LOCK_TTL_MIN" 2>/dev/null | grep -q .; then
      rmdir "$REGISTRY_LOCK" 2>/dev/null
      echo "[registry-utils] stale lock 회수 (>${REGISTRY_LOCK_TTL_MIN}min orphan): $REGISTRY_LOCK" >&2
      continue
    fi
    i=$((i + 1))
    if [ "$i" -ge "$REGISTRY_LOCK_RETRIES" ]; then
      echo "[registry-utils] lock timeout: $REGISTRY_LOCK" >&2
      return 1
    fi
    sleep "$REGISTRY_LOCK_SLEEP"
  done
  return 0
}

registry_lock_release() {
  rmdir "$REGISTRY_LOCK" 2>/dev/null || true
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

registry_remove() {
  local slug sid
  registry_sanitize_into slug "$1"
  registry_sanitize_into sid "$2"
  registry_init_if_missing
  registry_lock_acquire || return 1
  awk -v slug="$slug" -v sid="$sid" -F"$REGISTRY_FS" '
    /^\|/ && $2 != "slug" && !($2 ~ /^-+$/ && $3 ~ /^-+$/) && $2 == slug && $4 == sid { next }
    { print }
  ' "$REGISTRY_PATH" >"$REGISTRY_PATH.tmp" && mv "$REGISTRY_PATH.tmp" "$REGISTRY_PATH"
  registry_lock_release
  return 0
}

# registry_add <slug> <product> <sid> <cwd> <working_file> [배열_변수명]
#   같은 slug+sid 행이 있으면 started 를 보존해 갱신하고, 없으면 추가한다 (status=active, last_update=지금).
#   배열_변수명을 주면 갱신 직전의 같은 slug 행 전부(sid 무관)를 그 배열에 담는다 — 호출부가 타 세션 점유를 판정한다.
#   REGISTRY 는 awk 1회로 읽는다. 등록 hook(PreToolUse, timeout 5초) 경로라 fork 하나가 곧 지연이다.
registry_add() {
  local slug product sid cwd_val wfile started now scan line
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

  # 한 번 읽어 둘로 나눈다 — 같은 slug+sid 행을 뺀 표는 stdout(→ tmp), 같은 slug 행과 보존할 started 는 fd 3(→ scan).
  # 같은 slug+sid 행이 여럿이면 첫 행의 started 를 쓴다.
  scan="$(awk -v slug="$slug" -v sid="$sid" -F"$REGISTRY_FS" '
    /^\|/ && $2 != "slug" && !($2 ~ /^-+$/ && $3 ~ /^-+$/) && $2 == slug {
      print > "/dev/fd/3"
      if ($4 == sid) { if (!found) { found = 1; kept = $5 }; next }
    }
    { print }
    END { print "STARTED " kept > "/dev/fd/3" }
  ' "$REGISTRY_PATH" 3>&1 >"$REGISTRY_PATH.tmp" 2>/dev/null)"
  while IFS= read -r line; do
    case "$line" in
      'STARTED '*) [ -n "${line#STARTED }" ] && started="${line#STARTED }" ;;
      '|'*) _ra_rows+=("$line") ;;
    esac
  done <<<"$scan"

  printf '| %s | %s | %s | %s | %s | %s | %s | %s |\n' \
    "$slug" "$product" "$sid" "$started" "$now" "active" "$cwd_val" "$wfile" \
    >>"$REGISTRY_PATH.tmp"
  mv "$REGISTRY_PATH.tmp" "$REGISTRY_PATH"

  registry_lock_release
  return 0
}

# 원자 claim — lock 안에서 active 점유 확인 + add 를 한 번에 수행해
# registry_find(확인) → registry_add(점유) 분리로 인한 TOCTOU race 를 차단한다.
# 병렬 워커(tick-team)가 동시에 같은 slug 를 잡는 것을 원천 방지한다.
#   registry_claim <slug> <product> <sid> <cwd> <working_file>
#   stdout: CLAIMED:<slug> (신규 점유) / ALREADY:<sid> (본인 재claim) / TAKEN:<other_sid> (타 sid 점유 — 같은 slug 또는 부모 task·자식 step 관계) / ERR:<사유>
registry_claim() {
  local slug product sid cwd_val wfile now started other existing_started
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

  awk -v slug="$slug" -v sid="$sid" -F"$REGISTRY_FS" '
    /^\|/ && $2!="slug" && !($2~/^-+$/ && $3~/^-+$/) && $2==slug && $4==sid { next }
    { print }
  ' "$REGISTRY_PATH" >"$REGISTRY_PATH.tmp"
  printf '| %s | %s | %s | %s | %s | %s | %s | %s |\n' \
    "$slug" "$product" "$sid" "$started" "$now" "active" "$cwd_val" "$wfile" >>"$REGISTRY_PATH.tmp"
  mv "$REGISTRY_PATH.tmp" "$REGISTRY_PATH"

  registry_lock_release
  echo "CLAIMED:$slug"
  return 0
}

registry_update() {
  local slug sid status now
  registry_sanitize_into slug "$1"
  registry_sanitize_into sid "$2"
  status="${3:-active}"
  registry_sanitize_into status "$status"
  printf -v now '%(%Y-%m-%d %H:%M)T' -1

  registry_init_if_missing
  registry_lock_acquire || return 1

  # printf 명시 출력 — OFS+빈 $1/$NF 로 인한 라인 양끝 공백 회피
  awk -v slug="$slug" -v sid="$sid" -v status="$status" -v now="$now" -F"$REGISTRY_FS" '
    /^\|/ && $2 != "slug" && !($2 ~ /^-+$/ && $3 ~ /^-+$/) && $2 == slug && $4 == sid {
      printf "| %s | %s | %s | %s | %s | %s | %s | %s |\n", $2, $3, $4, $5, now, status, $8, $9
      next
    }
    { print }
  ' "$REGISTRY_PATH" >"$REGISTRY_PATH.tmp" && mv "$REGISTRY_PATH.tmp" "$REGISTRY_PATH"

  registry_lock_release
  return 0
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

session_lock_list_stale() {
  local stale_hours="${STALE_HOURS:-24}"
  local stale_minutes=$((stale_hours * 60))
  [ -d "$SESSIONS_DIR" ] || return 0
  find "$SESSIONS_DIR" -name '*.lock' -type f -mmin "+$stale_minutes" 2>/dev/null
}

# 본 세션 sid 의 모든 active entry 를 status(기본 paused) 로 변경 + session lock 제거.
# working-release.sh(Stop) 인라인 로직의 함수화 — save now·/taskflow:save 경로
# 에서도 본 세션 점유 entry/lock 을 일괄 release 하기 위한 재사용 진입점.
# 각 registry_update 가 자체 lock acquire/release (slug 추출은 lock 밖). stdout = 결과 1줄.
registry_release_session() {
  local sid status slugs slug released=0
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

  while IFS= read -r slug; do
    [ -n "$slug" ] || continue
    registry_update "$slug" "$sid" "$status" 2>/dev/null
    session_lock_remove "$slug" "$sid" 2>/dev/null
    released=$((released + 1))
  done <<< "$slugs"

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
