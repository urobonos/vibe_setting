#!/usr/bin/env bash
# think-oneshot.sh — THINK 의 문서 기록 요청 1건을 헤드리스 `claude -p` 1회로 처리한다 (1단계 시범)
#
# 범위: 결정·결과 기록과 ISS 등재만 (2026-11-18 사용자 결정, HUB 전달).
#   재발행·판정·회귀 수 불일치·결정 올리기는 대화형 THINK 가 그대로 맡는다.
#
# 왜 셸이 커밋하나:
#   모델은 문서만 고치고 커밋하지 않는다. 커밋 규칙(PII 가드·Docblock·iss-list·domain-map·
#   develop 조상 SHA·메시지 형식)은 프롬프트가 아니라 아래 게이트가 강제한다 — 모델이 규칙을
#   놓쳐도 커밋되지 않는다. 대화형 THINK 의 finish.sh(2026-11-13) 절차를 셸로 옮긴 것이다.
#
# 왜 run 과 settle 을 나누나:
#   정착 측정 창이 열려 있으면 develop 에 문서 커밋을 넣지 않는다. 창 상태는 메시지로만 오므로
#   이 스크립트는 알 수 없다 — run 은 wip/think-oneshot 에 커밋까지만 하고, develop 반영(settle)은
#   창이 닫힌 걸 아는 쪽(HUB)이 부른다.
#
# 사용:
#   think-oneshot.sh init                   전용 worktree 준비 (1회)
#   think-oneshot.sh run <요청파일>          요청 1건 처리 → wip/think-oneshot 커밋 (develop 반영 안 함)
#   think-oneshot.sh settle                 wip/think-oneshot 커밋을 develop 에 ff (측정 창이 닫힌 뒤)
#   think-oneshot.sh discard --yes          develop 에 안 간 커밋을 버린다 (패치는 run 폴더에 남김)
#   think-oneshot.sh status                 최근 run 과 미반영 커밋 수
#
# 종료 코드: 0 성공 / 1 사용·준비 오류 / 3 모델이 범위 밖으로 반환 / 4 게이트 거부(커밋 안 함)
#           5 모델 실행 실패·시간 초과 / 7 settle 보류(rebase 충돌·검사 실패)
#
# 환경변수: THINK_ONESHOT_MODEL(기본 opus) · THINK_ONESHOT_EFFORT(기본 xhigh) · THINK_ONESHOT_TIMEOUT_MIN(기본 60)
#           THINK_ONESHOT_PERM(기본 auto) · THINK_ONESHOT_REPO · THINK_ONESHOT_WT · THINK_ONESHOT_STATE · THINK_ONESHOT_BASE
set -uo pipefail

CLAUDE_HOME="$HOME/.claude"
REPO="${THINK_ONESHOT_REPO:-/c/Works/hongcafe_local_athena}"
WT="${THINK_ONESHOT_WT:-$CLAUDE_HOME/worktrees/think-oneshot}"
STATE="${THINK_ONESHOT_STATE:-$CLAUDE_HOME/state/think-oneshot}"
BASE="${THINK_ONESHOT_BASE:-develop}"
BR="wip/think-oneshot"
MODEL="${THINK_ONESHOT_MODEL:-opus}"
EFFORT="${THINK_ONESHOT_EFFORT:-xhigh}"
TIMEOUT_MIN="${THINK_ONESHOT_TIMEOUT_MIN:-60}"
PERM="${THINK_ONESHOT_PERM:-auto}"
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/claude-run.sh"

# 고칠 수 있는 경로 — 이 밖의 변경이 하나라도 있으면 커밋하지 않는다
ALLOW_RE='^(docs/wbs/issue/.+|docs/wbs/tools/iss-domain-map\.tsv)$'
ISS_LIST=docs/wbs/issue/ISS-LIST.md

die() { echo "!!! $*" >&2; exit "${2:-1}"; }
g() { git -C "$WT" "$@"; }
PY=$(command -v python 2>/dev/null || command -v python3 2>/dev/null || true)

lock() {
  mkdir -p "$STATE"
  if mkdir "$STATE/.lock" 2>/dev/null; then echo $$ > "$STATE/.lock/pid"; return 0; fi
  local h; h=$(cat "$STATE/.lock/pid" 2>/dev/null)
  if [ -n "$h" ] && kill -0 "$h" 2>/dev/null; then die "다른 think-oneshot 이 실행 중이다 (PID $h)"; fi
  echo "--- 죽은 잠금 인수 (PID ${h:-기록 없음})"; echo $$ > "$STATE/.lock/pid"
}
unlock() { rm -f "$STATE/.lock/pid"; rmdir "$STATE/.lock" 2>/dev/null; }

ahead() { git -C "$REPO" rev-list --count "$BASE..$BR" 2>/dev/null || echo 0; }
mark() { [ -n "${1:-}" ] && [ -d "$1" ] && echo "$2" > "$1/STATE"; }
last_run() { cat "$STATE/last-run" 2>/dev/null; }

# ── 검사 (run 게이트와 settle 재검사가 같이 쓴다) ──────────────────────────
chk_isslist() { # $1 = 출력 파일. ISS-LIST 재생성 후 --check, [ERR] 0건이어야 통과
  [ -n "$PY" ] || { echo "python 없음" > "$1"; return 1; }
  ( cd "$WT" && timeout 300 "$PY" docs/wbs/tools/iss-list.py && timeout 300 "$PY" docs/wbs/tools/iss-list.py --check ) > "$1" 2>&1 || return 1
  ! grep -q '\[ERR\]' "$1"
}
chk_phpunit() { # $1 = 테스트 파일 / $2 = 출력 파일
  [ -f "$WT/vendor/bin/phpunit" ] || { echo "vendor/bin/phpunit 없음 — init 을 다시 돌린다" > "$2"; return 1; }
  ( cd "$WT" && timeout 600 php vendor/bin/phpunit --no-coverage "$1" ) > "$2" 2>&1
}

# 추가된 줄의 SHA 중 이 레포 커밋으로 풀리는 것은 develop 조상이어야 한다.
# 풀리지 않는 토큰(BE 등 다른 레포 SHA)은 문제 삼지 않는다 — CommitCitationAncestryGuardTest 도 docs 는 안 본다.
bad_shas() { # $1 = 기준 커밋
  g diff --cached "$1" -U0 -- docs/wbs | grep '^+' | grep -v '^+++' \
    | tr -c '0-9A-Za-z' '\n' | grep -xE '[0-9a-f]{7,40}' | grep '[a-f]' | grep '[0-9]' | sort -u \
    | while read -r t; do
        c=$(git -C "$REPO" rev-parse -q --verify "$t^{commit}" 2>/dev/null) || continue
        git -C "$REPO" merge-base --is-ancestor "$c" "$BASE" || echo "$t"
      done
}

commit_msg_problem() { # $1 = 메시지. 문제 없으면 빈 출력
  local m="$1" n
  [ -n "$m" ] || { echo "COMMIT 줄 없음"; return; }
  case "$m" in "docs(wbs): "*) ;; *) echo "제목 접두가 'docs(wbs): ' 가 아님"; return ;; esac
  n=$(printf '%s' "$m" | "$PY" -c 'import sys; print(len(sys.stdin.buffer.read().decode("utf-8")))' 2>/dev/null || printf '%s' "$m" | wc -m)
  [ "$n" -le 72 ] || { echo "제목 ${n}자 (72자 초과)"; return; }
  printf '%s' "$m" | grep -qE '[0-9]{8}-[0-9]{6}' && { echo "run ID 꼴(YYYYMMDD-HHMMSS) 포함"; return; }
  printf '%s' "$m" | grep -qiE 'co-authored-by|claude-session' && { echo "서명 줄 포함"; return; }
}

# ── init ─────────────────────────────────────────────────────────────────
cmd_init() {
  [ -d "$REPO/.git" ] || die "레포 없음: $REPO"
  if [ -e "$WT/.git" ]; then
    echo "worktree 있음: $WT ($(g rev-parse --abbrev-ref HEAD))"
  elif git -C "$REPO" show-ref -q --verify "refs/heads/$BR"; then
    git -C "$REPO" worktree add -q "$WT" "$BR" || die "worktree add 실패"
  else
    git -C "$REPO" worktree add -q -b "$BR" "$WT" "$BASE" || die "worktree add 실패"
  fi
  # vendor 는 복사본으로 둔다 — junction 은 worktree remove 가 대상까지 지운다(athena 메모리)
  # 원본은 phpunit 이 있는 첫 vendor — athena 메인 트리 vendor 는 비어 있다(2026-09-30~, 메인 트리에서는 시험을 안 돌린다)
  if [ ! -f "$WT/vendor/bin/phpunit" ]; then
    local src="" c
    for c in ${THINK_ONESHOT_VENDOR_FROM:-} "$REPO/vendor" "$CLAUDE_HOME/worktrees/think-docs/vendor"; do
      [ -f "$c/bin/phpunit" ] && { src="$c"; break; }
    done
    [ -n "$src" ] || die "phpunit 이 있는 vendor 원본 없음 — THINK_ONESHOT_VENDOR_FROM 으로 지정"
    echo "--- vendor 복사 중 (수 분): $src"; mkdir -p "$WT/vendor"
    if command -v robocopy >/dev/null 2>&1; then
      robocopy "$(cygpath -w "$src")" "$(cygpath -w "$WT/vendor")" //E //MT:8 //NFL //NDL //NJH //NJS //NP >/dev/null
      [ $? -lt 8 ] || die "vendor 복사 실패"
    else
      cp -r "$src/." "$WT/vendor/" || die "vendor 복사 실패"
    fi
  fi
  [ -f "$WT/vendor/bin/phpunit" ] || die "vendor/bin/phpunit 없음"
  mkdir -p "$STATE"
  echo "준비 완료: $WT (브랜치 $BR, develop 대비 앞선 커밋 $(ahead))"
}

# ── run ──────────────────────────────────────────────────────────────────
build_prompt() { # $1 run 폴더
  cat <<EOF
너는 THINK 헤드리스 1회 실행이다. 아래 요청 1건만 처리하고 끝낸다.

작업 위치: $WT (athena 레포의 전용 문서 worktree, 브랜치 $BR).
이 밖의 경로(메인 트리 $REPO 포함)는 읽기만 한다.

## 범위 — 이 밖이면 아무것도 고치지 말고 '반환'
- 결정·결과 기록: 기존 ISS 문서의 상태·§5·§6·이력 행 반영, pending/progress/resolved 사이 git mv.
- ISS 등재: 새 ISS 문서 작성.
- 고칠 수 있는 파일은 docs/wbs/issue/** 와 docs/wbs/tools/iss-domain-map.tsv 뿐이다.
- 범위 밖: 판정(UPHELD·회귀 수·순서·심각도 재판정), 요청서·시험 정본 재발행, MIG·FEAT 문서, 사용자 결정이 필요한 일.

## 규칙
- 커밋하지 않는다. git commit·reset·rebase·checkout·push 를 쓰지 않는다. 셸이 검사한 뒤 커밋한다.
- 문서 형식은 docs/wbs/issue/README.md 와 같은 폴더의 기존 문서를 따른다. 기존 파일의 줄바꿈(CRLF)을 유지하고, 새 파일도 CRLF 로 쓴다.
- ISS 등재: 번호는 \`python docs/wbs/tools/iss-list.py --next\` 로 받는다. docs/wbs/tools/iss-domain-map.tsv 에 \`ISS-NNNN<TAB>도메인\` 행(CRLF)을 같이 추가한다. 파생 이슈는 원 이슈와 같은 도메인이다.
- 이메일 등 PII 는 \`첫글자***@도메인\` 으로 가린다.
- SHA 는 develop 에 있는 커밋만 인용한다(\`git merge-base --is-ancestor <sha> develop\` 로 확인).
- docs/wbs/issue/ISS-LIST.md 는 셸이 재생성한다. 직접 고치지 않는다.
- 사용자에게 묻지 않는다. 정할 것이 생기면 결과 문서의 '결정 거리'에 적고, 정해지지 않은 부분은 고치지 않는다.

## 끝나면 $1/RESULT.md 를 Write 로 쓴다 (이 파일이 없으면 실패로 처리된다)
\`\`\`
## 판정: 완료            ← 범위 밖이면 '## 판정: 반환' 과 이유 1~3줄, 파일은 고치지 않는다
COMMIT: docs(wbs): <72자 이내 제목 — run ID·서명 줄 금지>
## 변경 파일
- <경로> — <무엇을>
## 결정 거리
- 없음                   ← 있으면 정할 것 / 이유 / 추천안
## HUB 회신
<2~5줄>
\`\`\`

## 요청
$(cat "$1/request.md")
EOF
}

# 실패 공통 복구 — 패치를 먼저 남기고(새 파일까지 = 스테이징 뒤 diff), 모델이 브랜치를 떠났어도 $BR 로
# 돌아와 $BR 자체를 기준으로 되돌린다. 분리 HEAD 만 되돌리면 $BR 에 모델 커밋이 남아 settle 로 샌다
restore() { # $1 run / $2 기준
  g add -A 2>/dev/null; g diff --cached "$2" > "$1/rejected.patch" 2>/dev/null
  g rebase --abort >/dev/null 2>&1; g merge --abort >/dev/null 2>&1
  g checkout -q -f "$BR" 2>/dev/null
  g reset -q --hard "$2"; g clean -fdq
  rm -f "$STATE/gated.sha"
}

reject() { # $1 run / $2 기준 / $3 사유
  restore "$1" "$2"
  mark "$1" "rejected: $3"
  echo "!!! 게이트 거부 — 커밋하지 않았다: $3"
  echo "    변경분: $1/rejected.patch"
  unlock; exit 4
}

cmd_run() {
  local req="${1:-}" run base rc verdict msg bad new n p dev0 dev1 slug
  [ -n "$req" ] && [ -s "$req" ] || die "요청 파일이 필요하다: think-oneshot.sh run <요청파일>"
  [ -e "$WT/.git" ] || die "worktree 없음 — think-oneshot.sh init 먼저"
  [ -n "$PY" ] || die "python 없음"
  lock
  [ "$(g rev-parse --abbrev-ref HEAD)" = "$BR" ] || { unlock; die "worktree 브랜치가 $BR 이 아니다"; }
  [ -z "$(g status --porcelain --untracked-files=all)" ] || { unlock; die "worktree 에 미커밋 변경이 있다: $WT"; }
  n=$(ahead); [ "$n" = 0 ] || { unlock; die "develop 에 안 간 커밋 ${n}개 — settle 또는 discard 먼저"; }
  g merge -q --ff-only "$BASE" || { unlock; die "$BASE 로 ff 실패"; }

  slug=$(basename "${req%.*}" | tr -cd 'A-Za-z0-9_-' | cut -c1-40)
  run="$STATE/$(date '+%Y%m%d-%H%M%S')-${slug:-req}"
  mkdir -p "$run"; cp "$req" "$run/request.md"; echo "$run" > "$STATE/last-run"
  base=$(g rev-parse HEAD); echo "$base" > "$run/base.sha"; dev0=$(git -C "$REPO" rev-parse "$BASE")
  build_prompt "$run" > "$run/prompt.md"
  mark "$run" "running"
  echo "--- $(date '+%T') run=$run model=$MODEL effort=$EFFORT 상한=${TIMEOUT_MIN}분"

  ( cd "$WT" && CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 claude_with_timeout "$TIMEOUT_MIN" "$run/claude.log" \
      -p --model "$MODEL" --effort "$EFFORT" --strict-mcp-config --disable-slash-commands \
      --permission-mode "$PERM" --add-dir "$run" \
      --allowed-tools Read,Glob,Grep,Edit,Write,Bash < "$run/prompt.md" )
  rc=$?
  # 모델이 메인 트리 develop 을 직접 움직였는지는 다른 세션의 정상 커밋과 구분할 수 없다 — 거부하지 않고 경고로 남긴다
  dev1=$(git -C "$REPO" rev-parse "$BASE")
  [ "$dev1" = "$dev0" ] || echo "!!! 경고: 실행 중 $BASE 가 움직였다 (${dev0:0:10} → ${dev1:0:10}) — 다른 세션 커밋인지 확인 필요" | tee "$run/WARN.md"
  if [ "$rc" = 124 ] || [ "$rc" = 137 ]; then restore "$run" "$base"; mark "$run" "timeout"; unlock; die "${TIMEOUT_MIN}분 초과 — 변경 버림 (패치: $run/rejected.patch)" 5; fi
  [ -s "$run/RESULT.md" ] || { restore "$run" "$base"; mark "$run" "failed: RESULT.md 없음 (exit=$rc)"; unlock; die "RESULT.md 없음 (exit=$rc) — 로그: $run/claude.log" 5; }

  # 모델이 커밋·브랜치 이동을 했으면 그 자체로 거부한다
  [ "$(g rev-parse --abbrev-ref HEAD)" = "$BR" ] && [ "$(g rev-parse HEAD)" = "$base" ] \
    || { reject "$run" "$base" "모델이 HEAD 를 옮겼다(커밋·체크아웃 금지 위반)"; }

  verdict=$(sed -nE 's/^## 판정:[[:space:]]*([^[:space:]]+).*/\1/p' "$run/RESULT.md" | head -1)
  if [ "$verdict" = 반환 ]; then
    [ -z "$(g status --porcelain --untracked-files=all)" ] || reject "$run" "$base" "반환인데 파일을 고쳤다"
    mark "$run" "returned"; unlock
    echo "--- 범위 밖으로 반환 — 대화형 THINK 로 보낸다: $run/RESULT.md"; exit 3
  fi
  [ "$verdict" = 완료 ] || reject "$run" "$base" "판정 줄 없음 또는 알 수 없음: '${verdict:-}'"

  g add -A
  [ -n "$(g diff --cached --name-only "$base")" ] || reject "$run" "$base" "완료인데 변경 없음"
  bad=$(g diff --cached --name-only --no-renames "$base" | grep -vE "$ALLOW_RE")   # --no-renames: git mv 원 경로(삭제)도 본다
  [ -z "$bad" ] || reject "$run" "$base" "허용 밖 경로: $(echo $bad)"
  # 새 ISS 문서는 domain-map 행이 있어야 한다 (iss-list 는 미배정이어도 [OK] 로 끝나는 경로가 있다)
  new=$(g diff --cached --name-status --no-renames --diff-filter=A "$base" -- docs/wbs/issue \
        | cut -f2 | grep -oE 'ISS-[0-9]+' | sort -u)
  for p in $new; do
    grep -qE "^$p	" "$WT/docs/wbs/tools/iss-domain-map.tsv" || reject "$run" "$base" "$p domain-map 행 없음"
  done
  chk_isslist "$run/iss-list.txt" || reject "$run" "$base" "iss-list 검사 실패 ($run/iss-list.txt)"
  g add -A
  bad=$(bad_shas "$base")
  [ -z "$bad" ] || reject "$run" "$base" "develop 조상이 아닌 SHA 인용: $(echo $bad)"
  chk_phpunit tests/unit/IssueDocsPiiGuardTest.php "$run/pii.txt" || reject "$run" "$base" "PII 가드 실패 ($run/pii.txt)"
  chk_phpunit tests/unit/DocblockCitationTest.php "$run/docblock.txt" || reject "$run" "$base" "Docblock 검사 실패 ($run/docblock.txt)"
  msg=$(sed -nE 's/\r$//; s/^COMMIT:[[:space:]]*//p' "$run/RESULT.md" | head -1)
  p=$(commit_msg_problem "$msg"); [ -z "$p" ] || reject "$run" "$base" "커밋 메시지: $p"

  g commit -q -m "$msg" || reject "$run" "$base" "git commit 실패"
  g rev-parse HEAD > "$STATE/gated.sha"
  mark "$run" "committed $(g rev-parse --short HEAD)"
  unlock
  echo "=== 커밋 $(g rev-parse --short HEAD) $msg (브랜치 $BR, develop 반영 전)"
  g diff --stat "$base" HEAD | tail -1
  echo "--- 결정 거리:"; sed -n '/^## 결정 거리/,/^## /p' "$run/RESULT.md" | sed '1d;$d' | sed 's/^/    /'
  echo "--- 결과 문서: $run/RESULT.md"
  echo "--- 다음: 측정 창이 닫혀 있으면 think-oneshot.sh settle"
}

# ── settle ───────────────────────────────────────────────────────────────
cmd_settle() {
  local n run conflicts out orig
  lock
  run=$(last_run)
  n=$(ahead)
  [ "$n" != 0 ] || { unlock; echo "반영할 커밋 없음"; return 0; }
  # 게이트가 만든 커밋만 반영한다 — $BR 끝이 run 이 기록한 SHA 가 아니면(모델이 남긴 커밋 등) 손대지 않는다
  [ "$(g rev-parse --abbrev-ref HEAD)" = "$BR" ] || { unlock; die "worktree 가 $BR 이 아니다 — 반영 보류" 7; }
  [ "$n" = 1 ] && [ -s "$STATE/gated.sha" ] && [ "$(git -C "$REPO" rev-parse "$BR")" = "$(cat "$STATE/gated.sha")" ] \
    || { unlock; die "$BR 끝이 게이트 통과 커밋이 아니다 (앞선 ${n}개) — 반영 보류, discard 로 정리" 7; }
  [ -z "$(g status --porcelain --untracked-files=all)" ] || { unlock; die "worktree 에 미커밋 변경 — 반영 보류" 7; }
  orig=$(g rev-parse HEAD)
  [ "$(git -C "$REPO" rev-parse --abbrev-ref HEAD)" = "$BASE" ] \
    || { unlock; die "메인 트리가 $BASE 가 아니다 — 반영 보류 (커밋은 $BR 에 남는다)" 7; }
  if ! git -C "$REPO" merge -q --ff-only "$BR" 2>/dev/null; then
    if ! g rebase -q "$BASE" >/dev/null 2>&1; then
      conflicts=$(g diff --name-only --diff-filter=U)
      if [ "$conflicts" = "$ISS_LIST" ]; then
        out="${run:-$STATE}/settle-iss-list.txt"
        ( cd "$WT" && "$PY" docs/wbs/tools/iss-list.py ) > "$out" 2>&1 && g add "$ISS_LIST" \
          && GIT_EDITOR=true g rebase --continue >/dev/null 2>&1 \
          || { g rebase --abort; unlock; die "ISS-LIST 재생성 뒤 rebase 계속 실패 — 보류" 7; }
      else
        g rebase --abort; unlock; die "rebase 충돌 ($(echo $conflicts)) — 보류, 대화형 THINK 로" 7
      fi
    fi
    # rebase 로 내용이 바뀌었으니 빠른 검사 둘을 다시 돈다
    # 실패하면 rebase 전 커밋으로 되돌린다 — 되돌리지 않으면 다음 settle 의 첫 ff 가 검사 없이 통과한다
    back() { g reset -q --hard "$orig"; g clean -fdq; echo "$orig" > "$STATE/gated.sha"; unlock; die "$1 — 보류 (rebase 전 상태로 되돌림)" 7; }
    chk_isslist "${run:-$STATE}/settle-check.txt" || back "rebase 뒤 iss-list 검사 실패"
    [ -z "$(g status --porcelain --untracked-files=all)" ] || back "rebase 뒤 ISS-LIST 가 다시 바뀌었다"
    chk_phpunit tests/unit/IssueDocsPiiGuardTest.php "${run:-$STATE}/settle-pii.txt" || back "rebase 뒤 PII 가드 실패"
    git -C "$REPO" merge -q --ff-only "$BR" || back "rebase 뒤 ff 실패"
    echo "--- develop 이 앞서 있어 rebase 뒤 ff 했다"
  fi
  rm -f "$STATE/gated.sha"
  mark "$run" "settled $(git -C "$REPO" rev-parse --short "$BASE")"
  unlock
  echo "=== develop $(git -C "$REPO" log --oneline -1 "$BASE")"
}

cmd_discard() {
  local run n
  [ "${1:-}" = --yes ] || die "버리려면 think-oneshot.sh discard --yes"
  lock
  run=$(last_run); n=$(ahead)
  if [ "$n" != 0 ]; then
    g format-patch -q -o "${run:-$STATE}/discarded" "$BASE..$BR"
    echo "--- 패치 보존: ${run:-$STATE}/discarded"
  fi
  g rebase --abort >/dev/null 2>&1; g checkout -q -f "$BR" 2>/dev/null
  g reset -q --hard "$BASE"; g clean -fdq
  rm -f "$STATE/gated.sha"; mark "$run" "discarded"
  unlock
  echo "=== $BR 를 $BASE 로 되돌렸다 (버린 커밋 ${n}개)"
}

cmd_status() {
  echo "worktree: $WT ($([ -e "$WT/.git" ] && g rev-parse --abbrev-ref HEAD || echo 없음)) · develop 대비 미반영 커밋 $(ahead)"
  ls -1d "$STATE"/2* 2>/dev/null | tail -10 | while read -r d; do
    printf '%s  %s\n' "$(basename "$d")" "$(cat "$d/STATE" 2>/dev/null)"
  done
}

case "${1:-}" in
  init)    cmd_init ;;
  run)     shift; cmd_run "$@" ;;
  settle)  cmd_settle ;;
  discard) shift; cmd_discard "$@" ;;
  status)  cmd_status ;;
  *)       sed -n '2,29p' "$0" | sed 's/^# \?//' ;;
esac
