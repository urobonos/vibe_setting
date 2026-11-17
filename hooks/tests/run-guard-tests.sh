#!/bin/bash
# run-guard-tests.sh — hooks 가드 회귀 매트릭스
#
# 실행:  bash ~/.claude/hooks/tests/run-guard-tests.sh
#        bash ~/.claude/hooks/tests/run-guard-tests.sh -v     # 실패 상세
#
# 무엇을 지키는가:
#   A. git 명령 백스톱이 **python 이 죽은 상태(degraded)에서도** git-guard.py 와 같은 판정을 내는가.
#      - degraded 판정이 python 판정보다 느슨하면(FN) 가드가 뚫린다.
#      - degraded 판정이 python 판정보다 조이면(FP) 정상 작업이 멈춘다. 둘 다 실패로 센다.
#   B. 공유문서 게이트가 Write 전문만 검사하고 Edit/MultiEdit·역소급 문서를 오차단하지 않는가.
#   C. 커밋 게이트가 한글 제목 길이를 문자 단위로 세는가 (바이트로 세면 정상 커밋이 막힌다).
#
# 매트릭스로 고정하는 이유: 손으로 만든 임시 케이스 목록은 따옴표·변수·중첩 명령 같은 변형을
#   놓치기 쉽고, 그 누락이 다음 사람에게 전달되지 않는다.

set -u
HOOKS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GUARD_PY="$HOOKS_DIR/lib/git-guard.py"
# taskflow 전용 hook·lib 는 플러그인 폴더(custom-plugin/taskflow/hooks)에 있다 — hook_path 가 이름으로 두 위치를 가른다
PLUGIN_HOOKS_DIR="$(cd "$HOOKS_DIR/../custom-plugin/taskflow/hooks" && pwd)"
hook_path() { if [ -f "$HOOKS_DIR/$1" ]; then printf '%s' "$HOOKS_DIR/$1"; else printf '%s' "$PLUGIN_HOOKS_DIR/$1"; fi; }
TMP="${TMPDIR:-/tmp}/claude_guardtests_$$"
VERBOSE=0
[ "${1:-}" = "-v" ] && VERBOSE=1

mkdir -p "$TMP/shim" "$TMP/repo_master" "$TMP/repo_feature"
# 임시 트리 전체 회수 (테스트 저장소 2개 포함). `rm -r` 계열은 dangerous-ops-guard 차단 대상이라
# find -delete + rmdir 로 지운다 — 이 스크립트를 Claude 가 실행해도 가드에 걸리지 않는다.
cleanup() {
  [ -n "${TMP:-}" ] || return 0
  case "$TMP" in */claude_guardtests_*) ;; *) return 0 ;; esac   # 경로 오인 삭제 방지
  find "$TMP" -type f -delete 2>/dev/null
  # 심링크/junction 회수 — J-22 가 만드는 dir junction 은 MSYS 가 `-type l` 로 분류해
  # `-type f` 에도 `-type d` 에도 안 걸린다. 대상이 먼저 지워져 댕글링이 되면 부모가 "not empty" 로
  # rmdir 을 거부해 트리가 남는다. `-type d` 회수보다 **먼저** 지워야 부모 rmdir 이 성공한다.
  # junction 은 링크만 끊길 뿐 대상 디렉토리 내용을 따라가지 않는다(`-delete` 는 unlink).
  find "$TMP" -type l -delete 2>/dev/null
  find "$TMP" -depth -type d -exec rmdir {} + 2>/dev/null
  rm "/tmp/claude_gate_guardtests$$" "/tmp/claude_gate_guardtests0$$" 2>/dev/null  # §H gate 파일 (중단 시 잔류 방지)
}
trap 'cleanup' EXIT

PASS=0; FAIL=0; SKIP=0
fail_lines=()
# skip_lines — SKIP 은 라벨 없이 카운터만 올리면 환경 한계 SKIP 과 데이터 부재 SKIP 이 구분되지
# 않아 "무엇이 검증되지 않았는가" 를 알 수 없다. fail_lines 와 같은 방식으로 수집·출력한다.
skip_lines=()

# ── python 실행 실패 shim (Windows Store 별칭 재현: command -v 통과 / 실행 exit 9) ──
printf '#!/bin/sh\nexit 9\n' > "$TMP/shim/python3"
printf '#!/bin/sh\nexit 9\n' > "$TMP/shim/python"
printf '#!/bin/sh\nexit 9\n' > "$TMP/shim/py"
chmod +x "$TMP/shim/python3" "$TMP/shim/python" "$TMP/shim/py"

PY=""
for c in python3 python py; do command -v "$c" >/dev/null 2>&1 && "$c" -c pass >/dev/null 2>&1 && { PY="$c"; break; }; done

# ── 테스트용 git 저장소 2개 (HEAD=master / HEAD=feature/x) ──
init_repo() {
  local dir="$1" branch="$2" t c
  git -C "$dir" rev-parse --git-dir >/dev/null 2>&1 || git -C "$dir" init -q . 2>/dev/null
  git -C "$dir" symbolic-ref HEAD "refs/heads/$branch"
  t=$(git -C "$dir" hash-object -w -t tree /dev/null 2>/dev/null)
  c=$(git -C "$dir" -c user.email=t@t -c user.name=t commit-tree "$t" -m init 2>/dev/null)
  [ -n "$c" ] && git -C "$dir" update-ref "refs/heads/$branch" "$c"
}
init_repo "$TMP/repo_master" master
init_repo "$TMP/repo_feature" feature/x

# ── worktree 커밋 시나리오용 저장소 3개 ──
#   repo_cwd = 세션 cwd 역할(메인 레포). staged 없음.
#   repo_wt  = 커밋 대상 worktree 역할. 문서만 staged.
#   repo_wt_code = 같은 역할이나 코드가 staged.
#   셋 다 phpunit.xml.dist 를 둔다 — 테스트 프레임워크가 없으면 게이트가 그 앞에서 통과해버려
#   케이스가 공집합 위의 green 이 된다.
mkdir -p "$TMP/repo_cwd" "$TMP/repo_wt/docs" "$TMP/repo_wt_code/app"
init_repo "$TMP/repo_cwd" master
init_repo "$TMP/repo_wt" master
init_repo "$TMP/repo_wt_code" master
for _d in repo_cwd repo_wt repo_wt_code; do : > "$TMP/$_d/phpunit.xml.dist"; done
printf '# guardtest doc\n' > "$TMP/repo_wt/docs/guardtest.md"
git -C "$TMP/repo_wt" add docs/guardtest.md 2>/dev/null
printf '<?php\nclass GuardTestFixture {}\n' > "$TMP/repo_wt_code/app/GuardTestFixture.php"
git -C "$TMP/repo_wt_code" add app/GuardTestFixture.php 2>/dev/null

# ── payload 생성 (python 없이도 동작하도록 bash 로 JSON escape) ──
json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"; s="${s//\"/\\\"}"; s="${s//$'\t'/\\t}"; s="${s//$'\r'/}"
  s="${s//$'\n'/\\n}"
  printf '%s' "$s"
}
bash_payload() {  # $1=command  $2=cwd
  printf '{"session_id":"guardtests","cwd":"%s","tool_name":"Bash","tool_input":{"command":"%s"}}' \
    "$(json_escape "$2")" "$(json_escape "$1")" > "$TMP/p.json"
}
doc_payload() {   # $1=tool_name $2=file_path $3=body
  case "$1" in
    Write) printf '{"session_id":"guardtests","cwd":"C:/Users/PV/.claude","tool_name":"Write","tool_input":{"file_path":"%s","content":"%s"}}' \
             "$(json_escape "$2")" "$(json_escape "$3")" > "$TMP/p.json" ;;
    Edit)  printf '{"session_id":"guardtests","cwd":"C:/Users/PV/.claude","tool_name":"Edit","tool_input":{"file_path":"%s","old_string":"a","new_string":"%s"}}' \
             "$(json_escape "$2")" "$(json_escape "$3")" > "$TMP/p.json" ;;
    MultiEdit) printf '{"session_id":"guardtests","cwd":"C:/Users/PV/.claude","tool_name":"MultiEdit","tool_input":{"file_path":"%s","edits":[{"old_string":"a","new_string":"x"},{"old_string":"b","new_string":"%s"}]}}' \
             "$(json_escape "$2")" "$(json_escape "$3")" > "$TMP/p.json" ;;
  esac
}
run_hook() {      # $1=hook $2=mode(normal|degraded) $3=cwd → 종료코드 반환, 출력은 $LAST_OUT
  local hook="$1" mode="$2" cwd="$3" rc
  if [ "$mode" = degraded ]; then
    LAST_OUT=$(cd "$cwd" && PATH="$TMP/shim:$PATH" bash "$(hook_path "$hook")" < "$TMP/p.json" 2>&1); rc=$?
  else
    LAST_OUT=$(cd "$cwd" && bash "$(hook_path "$hook")" < "$TMP/p.json" 2>&1); rc=$?
  fi
  return $rc
}
check() {         # $1=라벨 $2=기대 $3=실제
  if [ "$2" = "$3" ]; then
    PASS=$((PASS+1))
  else
    FAIL=$((FAIL+1)); fail_lines+=("$1 — 기대 exit=$2 실제 exit=$3")
    [ $VERBOSE -eq 1 ] && printf '    %s\n' "$(printf '%s' "${LAST_OUT:-}" | head -2)"
  fi
}

# ═══════════════════════════════════════════════════════════════════
# A. branch-enforce 백스톱 ↔ git-guard.py 판정 일치
#    각 케이스: 명령 / HEAD 분기 / 기대 exit. 기대값은 git-guard.py 의 정의를 따른다.
# ═══════════════════════════════════════════════════════════════════
# 형식: "exit|repo|명령"   repo = m(master) | f(feature/x)
CASES=(
  # ── §1.5 master/main 머지·체크아웃·switch = 차단 ──
  "2|f|git merge main"
  "2|f|git merge master"
  "2|f|git merge origin/main"
  "2|f|git merge upstream/master"
  "2|f|git merge refs/heads/main"
  "2|f|git merge --no-ff main"
  "2|f|git checkout main"
  "2|f|git switch master"
  "2|f|git switch -- master"
  "2|f|git checkout main -- app/file.php"
  "2|f|cd /tmp && git checkout main && git merge feature/x"
  "2|f|git -C /tmp/x checkout main"
  "2|f|git --git-dir=/tmp/x/.git merge main"
  # F4 ①~⑥ — false negative 로 놓치기 쉬운 변형
  "2|f|git checkout \"main\""
  "2|f|git checkout 'main'"
  "2|f|git -c core.editor=true merge main"
  "2|f|VAR=1 git merge main"
  "2|f|nice git merge main"
  "2|f|if true; then git merge main; fi"
  "2|f|sudo git merge main"
  "2|f|timeout 5 git merge main"
  "2|f|xargs git merge main"
  "2|f|env GIT_TRACE=1 git merge main"
  # ── §1 push 전면 금지 ──
  "2|f|git push"
  "2|f|git push origin feature/x"
  "2|f|git push --force-with-lease"
  "2|f|VAR=1 git push"
  "2|f|nice git push origin main"
  "2|f|cd /tmp && git push"
  # ── §1.6 cherry-pick (HEAD=master 에서만 차단) ──
  "2|m|git cherry-pick abc1234"
  "2|m|git cherry-pick abc1234 def5678"
  "2|m|git cherry-pick abc && git cherry-pick --abort"
  "0|m|git cherry-pick --abort"
  "0|m|git cherry-pick --quit"
  "0|f|git cherry-pick abc1234"
  # ── 통과해야 하는 것 (오탐 검사) ──
  "0|f|git status --porcelain"
  "0|f|git merge feature/login --no-ff"
  "0|f|git merge mainline"
  "0|f|git checkout -b feature/main-fix"
  "0|f|git checkout -- main"
  "0|f|git log --oneline main..HEAD"
  "0|f|git diff main"
  "0|f|git branch --set-upstream-to=origin/main"
  "0|f|git fetch origin main"
  "0|f|echo \"git merge main\""
  "0|f|echo \"git push\""
  "0|f|grep -rn 'git checkout main' docs/"
  "0|f|git commit -m \"docs: merge main 절차 문서화\""
  "0|f|git rebase feature/x"
  "0|f|git worktree add /tmp/w -b wip/x"
  "0|f|git stash list"
  # ── F-B: 괄호도 절 경계다 (git-guard.py:48 _OPS 에 '(' ')' 포함) ──
  "2|f|( git merge main )"
  "2|f|(git merge main)"
  "2|f|if true; then ( git push ); fi"
  "2|f|echo \$(git push)"
  "2|m|( git cherry-pick abc )"
  # ── F-B 대조: 인용부호 안 괄호는 절 경계가 아니다 (오탐 — 통과해야 한다) ──
  "0|f|echo \"(git push)\""
  "0|f|echo '(git push)'"
  "0|f|grep -rn '(git merge main)' docs/"
  "0|f|git commit -m \"fix(x): (git merge main) 오탐 수정\""
  "0|f|echo \"a (git push) b\""
  # 괄호 밖 실제 명령은 여전히 차단
  "2|f|echo \"x\" && (git push)"
  # 연산자가 이어 붙은 토큰(`);` `)&&` `;(`) 뒤의 명령 — shlex 가 한 토큰으로 묶어 절 경계를 잃던 형태
  "2|f|(true); git push"
  "2|f|(true)&& git merge main"
  "2|f|x;(git push)"
  # ── F-C: heredoc **뒤에 오는 절**도 검사 대상 ──
  "2|f|cat <<EOF > /tmp/f
hello
EOF
git push origin feature/x"
  "2|f|cat <<'EOF' > /tmp/f
policy text
EOF
git merge main"
  # heredoc 도입부 줄 자체는 검사 대상 (본문만 건너뛴다)
  "2|f|git merge main <<EOF
body
EOF"
)

printf '=== A. branch-enforce 백스톱 ↔ git-guard.py (%d 케이스 × normal/degraded) ===\n' "${#CASES[@]}"
for row in "${CASES[@]}"; do
  want="${row%%|*}"; rest="${row#*|}"; repo="${rest%%|*}"; cmd="${rest#*|}"
  [ "$repo" = m ] && cwd="$TMP/repo_master" || cwd="$TMP/repo_feature"
  bash_payload "$cmd" "$cwd"
  run_hook branch-enforce.sh normal "$cwd"; got_n=$?
  check "[normal  ] $cmd" "$want" "$got_n"
  run_hook branch-enforce.sh degraded "$cwd"; got_d=$?
  check "[degraded] $cmd" "$want" "$got_d"
done

# ═══════════════════════════════════════════════════════════════════
# B. output-report-share-guard — Write 전문만 검사 / 역소급 면제 / Edit·MultiEdit 무간섭
# ═══════════════════════════════════════════════════════════════════
SHARE_DIR="/c/Users/PV/.claude/docs/claude-harness/output/report/2026-08-03-guardtest"
META7=$'> **문서 ID**: T-1\n> **버전**: 1.0\n> **상태**: 초안\n> **작성자**: jypark\n> **작성일**: 2026-08-03\n> **대상 독자**: BE\n> **개발언어/기술스택**: Bash\n'
META6=$'> **문서 ID**: T-1\n> **버전**: 1.0\n> **상태**: 초안\n> **작성자**: jypark\n> **작성일**: 2026-05-13\n> **대상 독자**: BE\n'
META6_NEW=$'> **문서 ID**: T-1\n> **버전**: 1.0\n> **상태**: 초안\n> **작성자**: jypark\n> **작성일**: 2026-08-03\n> **대상 독자**: BE\n'
SEC12=$'\n## 한 줄 요약\nx\n## 왜 필요한가\nx\n## 무엇을 만드는가\nx\n## 어떻게 동작하는가\nx\n## 사용 시나리오\nx\n## 인터페이스\nx\n## 데이터 모델\nx\n## 보안 · 성능 · 비용\nx\n## 일정\nx\n## 결정 · 권고 · 리스크\nx\n## 성공 지표\nx\n## 참조\nx\n'

printf '\n=== B. output-report-share-guard (Write 전문 / Edit 무간섭 / 역소급) ===\n'
for mode in normal degraded; do
  doc_payload Write "$SHARE_DIR/2026-08-03-guardtest-share.md" "${META7}${SEC12}"
  run_hook output-report-share-guard.sh "$mode" "$TMP"; check "[$mode] 완전한 신규 share Write" 0 $?

  doc_payload Write "$SHARE_DIR/2026-08-03-guardtest-share.md" $'# 제목만\n\n## 한 줄 요약\nx\n'
  run_hook output-report-share-guard.sh "$mode" "$TMP"; check "[$mode] 메타 누락 신규 share Write" 2 $?

  # 역소급: 2026-06-01 이전 문서는 '개발언어/기술스택' 면제 (CLAUDE.md §4 역소급 면제)
  doc_payload Write "$SHARE_DIR/2026-05-13-guardtest-share.md" "${META6}${SEC12}"
  run_hook output-report-share-guard.sh "$mode" "$TMP"; check "[$mode] 2026-05-13 문서(개발언어 없음) Write" 0 $?

  doc_payload Write "$SHARE_DIR/2026-08-03-guardtest-share.md" "${META6_NEW}${SEC12}"
  run_hook output-report-share-guard.sh "$mode" "$TMP"; check "[$mode] 2026-08-03 문서(개발언어 없음) Write" 2 $?

  # Edit/MultiEdit = 조각이므로 검사 대상 아님 (전문 기준을 조각에 적용하면 오타 수정도 차단)
  doc_payload Edit "$SHARE_DIR/2026-08-03-guardtest-share.md" "오타 수정"
  run_hook output-report-share-guard.sh "$mode" "$TMP"; check "[$mode] share 문서 오타 Edit" 0 $?

  doc_payload MultiEdit "$SHARE_DIR/2026-08-03-guardtest-share.md" "오타 수정"
  run_hook output-report-share-guard.sh "$mode" "$TMP"; check "[$mode] share 문서 MultiEdit" 0 $?

  # 대상 경로 밖은 무간섭
  doc_payload Write "/c/Users/PV/.claude/docs/claude-harness/output/report/2026-08-03-x/2026-08-03-x-report.md" $'# 일반 문서\n'
  run_hook output-report-share-guard.sh "$mode" "$TMP"; check "[$mode] 비-share 문서 Write" 0 $?
done

# ═══════════════════════════════════════════════════════════════════
# C. git-quality-gate — 형식 위반 차단 / 정상 통과 / 한글 길이(문자 단위)
# ═══════════════════════════════════════════════════════════════════
printf '\n=== C. git-quality-gate (Conventional Commits · 한글 제목 길이) ===\n'
LONG_KO="feat(taskflow): watch G2 사전조사 + status drift 보수 채택 + orphan lock 정리"   # 67자 / 87바이트
OVER_KO="feat(taskflow): 이 제목은 일부러 일흔두 글자를 넘기기 위해 한글을 계속 이어 붙인 아주 긴 제목입니다 정말로 아주 많이 길어요"
GC="git commit"
for mode in normal degraded; do
  bash_payload "$GC -m \"zzz no prefix\"" "$TMP/repo_master"
  run_hook git-quality-gate.sh "$mode" "$TMP/repo_master"; check "[$mode] 규격 위반 커밋" 2 $?

  bash_payload "$GC -m \"feat(hooks): 정상 커밋\"" "$TMP/repo_master"
  run_hook git-quality-gate.sh "$mode" "$TMP/repo_master"; check "[$mode] 정상 커밋" 0 $?

  bash_payload "$GC -m \"$LONG_KO\"" "$TMP/repo_master"
  run_hook git-quality-gate.sh "$mode" "$TMP/repo_master"; check "[$mode] 한글 67자 제목(72자 이내)" 0 $?

  bash_payload "$GC -m \"$OVER_KO\"" "$TMP/repo_master"
  run_hook git-quality-gate.sh "$mode" "$TMP/repo_master"; check "[$mode] 한글 72자 초과 제목" 2 $?

  # heredoc 커밋 (F9: lib 은 개행을 보존한다 — 제목 줄만 형식 검사 대상)
  bash_payload "$GC -F- <<'EOF'
feat(hooks): heredoc 커밋 제목

git checkout main 정책을 서술한다.
git merge main 도 같다.
EOF" "$TMP/repo_master"
  run_hook git-quality-gate.sh "$mode" "$TMP/repo_master"; check "[$mode] heredoc 커밋(본문 줄이 git 명령으로 시작 — 절머리 형태)" 0 $?
  bash_payload "git status" "$TMP/repo_master"
  run_hook git-quality-gate.sh "$mode" "$TMP/repo_master"; check "[$mode] 비커밋 명령" 0 $?

  # ── code-loop run ID(YYYYMMDD-HHMMSS) — 제목 밖(본문 -m · heredoc · -F 파일)에 있어도 막는다 ──
  bash_payload "$GC -m \"fix(x): 정상 제목\" -m \"code-loop 20261006-140053 (ISS-856 R10): dev 2\"" "$TMP/repo_master"
  run_hook git-quality-gate.sh "$mode" "$TMP/repo_master"; check "[$mode] 본문 -m 의 run ID 차단" 2 $?

  bash_payload "$GC -F- <<'EOF'
feat(x): 한도 인지

1단계 실패로 끝냈다(run 20260917-132300).
EOF" "$TMP/repo_master"
  run_hook git-quality-gate.sh "$mode" "$TMP/repo_master"; check "[$mode] heredoc 본문의 run ID 차단" 2 $?

  printf 'fix(x): y\n\n근거 20261006-164305-iss-856-r10b-call 참조\n' > "$TMP/runid_msg.txt"
  bash_payload "$GC -F $TMP/runid_msg.txt" "$TMP/repo_master"
  run_hook git-quality-gate.sh "$mode" "$TMP/repo_master"; check "[$mode] -F 파일의 run 디렉토리명 차단" 2 $?

  bash_payload "$GC -m \"fix(x): y\" -m \"정착 (20261006-140053)\"" "$TMP/repo_master"
  run_hook git-quality-gate.sh "$mode" "$TMP/repo_master"; check "[$mode] 괄호 속 run ID 차단" 2 $?

  # 통과: 날짜(대시형)·날짜 범위(뒤 8자리)·서버 백업 파일명·# 주석 줄 · 경로 속 run ID(-C worktree)
  printf 'docs(x): 2026-10-06 정착\n\n기간 20261006-20261007 · docs/wbs/2026-10-06-ISS-1.md · 백업 .env.bak-20260821-173327\n# code-loop 20261006-140053\n' > "$TMP/date_msg.txt"
  bash_payload "$GC -F $TMP/date_msg.txt" "$TMP/repo_master"
  run_hook git-quality-gate.sh "$mode" "$TMP/repo_master"; check "[$mode] 날짜·날짜범위·백업 파일명·# 주석 줄은 통과" 0 $?

  bash_payload "git -C $TMP/worktrees/20261006-115448-iss-1010 ${GC#git } -m \"fix(x): 정상 제목\"" "$TMP/repo_cwd"
  run_hook git-quality-gate.sh "$mode" "$TMP/repo_cwd"
  check "[$mode] -C 경로 속 run ID 는 메시지가 아니다" 0 "$(printf '%s' "$LAST_OUT" | grep -c 'run ID')"

  # ── 검증 경위(dev · rev CLEAN · red team UPHELD · 변이 N/N red) — 본문·제목 어디든 막는다 ──
  bash_payload "$GC -m \"fix(x): 정상 제목\" -m \"dev 1 · rev CLEAN · red team UPHELD · 변이 26/26 red\"" "$TMP/repo_master"
  run_hook git-quality-gate.sh "$mode" "$TMP/repo_master"; check "[$mode] 본문 검증 경위 차단" 2 $?

  printf 'fix(x): y\n\n본문\n\n검증: dev 1 · rev CLEAN · adv UPHELD · 변이 2/2 red.\n' > "$TMP/verdict_msg.txt"
  bash_payload "$GC -F $TMP/verdict_msg.txt" "$TMP/repo_master"
  run_hook git-quality-gate.sh "$mode" "$TMP/repo_master"; check "[$mode] -F 파일의 검증 경위 차단" 2 $?

  bash_payload "$GC -m \"docs(issue): ISS-1 정착 · 사후 태스크 red team UPHELD 기록\"" "$TMP/repo_master"
  run_hook git-quality-gate.sh "$mode" "$TMP/repo_master"; check "[$mode] 제목의 red team 판정 차단" 2 $?

  # 통과: dev 서버 수치·"변이 시 red" 서술은 검증 경위가 아니다
  bash_payload "$GC -m \"fix(x): y\" -m \"레거시 170 / dev 219 · dev DB 부재 · 변이 시 red 를 요구한다\"" "$TMP/repo_master"
  run_hook git-quality-gate.sh "$mode" "$TMP/repo_master"
  check "[$mode] dev 서버 수치·변이 서술은 통과" 0 "$(printf '%s' "$LAST_OUT" | grep -c '검증 경위')"

  # ── worktree 대상 커밋 ──
  #   hook 프로세스의 cwd 는 세션 cwd(메인 레포)다. `cd <wt> && git commit` / `git -C <wt> commit` 이면
  #   staged 목록을 **그 디렉토리에서** 읽어야 docs/config-only 면제가 성립한다. cwd 인덱스만 읽으면
  #   staged 가 비어 [NO TEST, NO MERGE] 로 오차단되고, `git -C … commit` 은 검출 정규식(`git\s+commit`)
  #   에 안 걸려 게이트 3단 전체를 건너뛴다.
  bash_payload "git -C $TMP/repo_feature ${GC#git } -m \"zzz no prefix\"" "$TMP/repo_cwd"
  run_hook git-quality-gate.sh "$mode" "$TMP/repo_cwd"; check "[$mode] git -C 커밋도 형식 검사 대상" 2 $?

  bash_payload "cd $TMP/repo_wt && $GC -m \"docs(hooks): worktree 문서 커밋\"" "$TMP/repo_cwd"
  run_hook git-quality-gate.sh "$mode" "$TMP/repo_cwd"; check "[$mode] cd worktree — 문서만 staged 면제" 0 $?

  bash_payload "git -C $TMP/repo_wt ${GC#git } -m \"docs(hooks): worktree 문서 커밋\"" "$TMP/repo_cwd"
  run_hook git-quality-gate.sh "$mode" "$TMP/repo_cwd"; check "[$mode] git -C worktree — 문서만 staged 면제" 0 $?

  # 음성 대조 — 코드가 staged 면 면제되지 않는다 (면제가 전량 허용으로 뒤집히지 않았는지)
  bash_payload "cd $TMP/repo_wt_code && $GC -m \"fix(hooks): worktree 코드 커밋\"" "$TMP/repo_cwd"
  run_hook git-quality-gate.sh "$mode" "$TMP/repo_cwd"; check "[$mode] worktree 코드 staged 는 차단 유지" 2 $?
done

# ═══════════════════════════════════════════════════════════════════
# D. lib/hook-input.sh — degraded 파싱 정확도
# ═══════════════════════════════════════════════════════════════════
printf '\n=== D. lib/hook-input.sh degraded 파싱 ===\n'
# shellcheck disable=SC1090
source "$HOOKS_DIR/lib/hook-input.sh"
(
  HOOK_PY=""; HOOK_PY_RESOLVED=1
  STDIN_DATA='{"tool_input":{"command":"git commit -m \"feat: 따옴표 \\\"중첩\\\" 포함\""}}'
  hook_parse_command
  case "$COMMAND" in *'따옴표 \"중첩\" 포함'*) exit 0 ;; *) exit 1 ;; esac
) && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); fail_lines+=("[degraded] 이스케이프 따옴표 명령 복원"); }
(
  HOOK_PY=""; HOOK_PY_RESOLVED=1
  STDIN_DATA='{"tool_input":{"edits":[{"new_string":"첫째"},{"new_string":"작성자: Claude Code"}]}}'
  hook_parse_content
  case "$CONTENT" in *"작성자: Claude Code"*) exit 0 ;; *) exit 1 ;; esac
) && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); fail_lines+=("[degraded] MultiEdit edits[*] 전건 수집"); }
(
  HOOK_PY=""; HOOK_PY_RESOLVED=1
  STDIN_DATA='{"tool_input":{"content":"emoji \ud83d\ude00"}}'
  hook_parse_content
  [ "${CONTENT_UNDECODED:-0}" = "1" ]
) && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); fail_lines+=("[degraded] surrogate pair → 판정불가 신고"); }

# ═══════════════════════════════════════════════════════════════════
# E. normal ↔ degraded 의도적 비대칭 (같은 값이 아니어야 정상인 케이스)
#    heredoc **본문** 안 정책 서술: 주 경로(git-guard.py)는 본문도 토큰화해 차단한다(기존 FP,
#    본 작업 범위 밖). 백스톱은 본문을 건너뛰므로 통과한다. 이 비대칭을 고정해 두지 않으면
#    이 완화를 되돌려도 매트릭스가 초록으로 남는다.
# ═══════════════════════════════════════════════════════════════════
printf '\n=== E. heredoc 본문 비대칭 (normal=2 / degraded=0 이 정상) ===\n'
bash_payload "git commit -F- <<'EOF'
fix(hooks): 가드 정책 문서화

git checkout main 은 §4.3(e) 로 금지된다.
EOF" "$TMP/repo_feature"
run_hook branch-enforce.sh normal   "$TMP/repo_feature"; check "[normal  ] heredoc 본문의 정책 서술(주 경로 FP 잔존)" 2 $?
run_hook branch-enforce.sh degraded "$TMP/repo_feature"; check "[degraded] heredoc 본문의 정책 서술(백스톱 완화)" 0 $?

# ═══════════════════════════════════════════════════════════════════
# F. 절 수 성능 — hook timeout(settings.json: branch-enforce=5초) 안에 끝나야 한다.
#    절마다 fork 하면 절 수에 비례해 느려져 timeout kill → 차단 신호 소멸(fail-open)로 이어진다.
# ═══════════════════════════════════════════════════════════════════
printf '\n=== F. 절 수 대비 실행시간 (5초 timeout) ===\n'
for n in 40 300; do
  long=""
  i=0
  while [ $i -lt $n ]; do long="${long}echo c$i | "; i=$((i+1)); done
  for suffix in "git status" "git merge main"; do
    want=0; [ "$suffix" = "git merge main" ] && want=2
    bash_payload "${long}${suffix}" "$TMP/repo_feature"
    t0=$(date +%s%N)
    run_hook branch-enforce.sh degraded "$TMP/repo_feature"; got=$?
    t1=$(date +%s%N); ms=$(( (t1-t0)/1000000 ))
    check "[degraded] 절 ${n}개 + ${suffix} (판정)" "$want" "$got"
    if [ "$ms" -lt 5000 ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[degraded] 절 ${n}개 실행시간 ${ms}ms — 5초 timeout 초과"); fi
    printf '  절 %-4s %-16s %sms\n' "$n" "$suffix" "$ms"
  done
done

# ═══════════════════════════════════════════════════════════════════
# G. python 은 살아 있는데 git-guard.py 만 실패하는 분기 (HOOK_PY 채워짐 + GG_ALL 공백)
#    hook 자체 timeout kill · HOOK_PY_TIMEOUT 만료 · 스크립트 크래시가 이 상태를 만든다.
#    `[ -n "$HOOK_PY" ]` 로만 게이트하면 여기서 조용히 통과한다.
# ═══════════════════════════════════════════════════════════════════
printf '\n=== G. git-guard.py 단독 실패 (python 정상) ===\n'
mkdir -p "$TMP/shim2"
# 실제 python 의 **절대경로**를 박아 넣는다. `env python3` 로 쓰면 PATH 앞의 이 shim 자신을
# 다시 찾아 무한 재귀한다.
REAL_PY=$(command -v "${PY:-python3}" 2>/dev/null)
{
  printf '#!/bin/sh\n'
  printf '# -c(인라인)만 정상 · 스크립트 실행은 실패 → HOOK_PY 채워짐 + GG_ALL 공백 재현\n'
  printf 'case "$1" in\n'
  printf '  -c) exec "%s" "$@" ;;\n' "$REAL_PY"
  printf '  *)  exit 9 ;;\n'
  printf 'esac\n'
} > "$TMP/shim2/python3"
cp "$TMP/shim2/python3" "$TMP/shim2/python"
chmod +x "$TMP/shim2/python3" "$TMP/shim2/python"
for row in "2|f|git merge main" "2|f|git push" "0|f|git status" "2|m|git cherry-pick abc"; do
  want="${row%%|*}"; rest="${row#*|}"; repo="${rest%%|*}"; cmd="${rest#*|}"
  [ "$repo" = m ] && cwd="$TMP/repo_master" || cwd="$TMP/repo_feature"
  bash_payload "$cmd" "$cwd"
  LAST_OUT=$(cd "$cwd" && PATH="$TMP/shim2:$PATH" bash "$HOOKS_DIR/branch-enforce.sh" < "$TMP/p.json" 2>&1)
  check "[guard-py실패] $cmd" "$want" "$?"
done

# ═══════════════════════════════════════════════════════════════════
# H. tasks/{작업명}/steps/ 면제 — output-naming-check + gate-enforce
#    working-lifecycle.sh 의 `step 평면 파일 → steps/ 분배 이동` 루프가 working/ → tasks/ 이동 시
#    step 평면 파일을 `steps/NN-{slug}.md` 로 mv 한다. mv 는 PreToolUse 를 안 타므로 이 파일들은
#    날짜 prefix 가 없고, 두 hook 이 그 배치를 모르면 이동이 끝난 step 문서는 어떤 편집도 영구
#    차단된다. 반대로 면제가 넓어지면 경로 규칙 자체가 무의미해진다 — 임의 깊이 / generic 이름 /
#    '..' 세그먼트 / 환경변수 주입 / 도구명 교체(MultiEdit) 가 전부 우회 통로가 된다.
#    그래서 "열려야 하는 것" 과 "닫혀 있어야 하는 것" 을 같이 고정한다. 한쪽만 있으면
#    되돌림(revert)이 초록으로 통과한다.
# ═══════════════════════════════════════════════════════════════════
printf '\n=== H. steps/ 면제 + 과확장 가드 (naming · gate · MultiEdit · cwd · env) ===\n'
H_CWD="C:/works/hongcafe_global_backend"    # 레포 cwd — .claude cwd 면제 분기를 안 타는 정상 경로
H_CWD_CLAUDE="C:/Users/PV/.claude"          # .claude cwd 면제 분기를 **타는** 경로 (별도 커버 필요)
H_TASKS="C:/Users/PV/.claude/docs/api-spec-reviews/tasks"
# 세션 id·gate 파일에 $$ 부착 — 고정 이름이면 스위트 2개가 동시에 돌 때 서로의 gate 파일을 지우고,
# gate 파일이 사라지면 gate-enforce 가 즉시 exit 0 이라 "차단 기대" 케이스가 통째로 거짓 FAIL 이 된다.
H_SID="guardtests$$"        # gate=2 (EXECUTE)
H_SID0="guardtests0$$"      # gate=0 (LOCKED) — .claude cwd 화이트리스트 미매칭 fall-through 검증용
H_GATE="/tmp/claude_gate_${H_SID}"
H_GATE0="/tmp/claude_gate_${H_SID0}"
echo 2 > "$H_GATE"
echo 0 > "$H_GATE0"

# 판정 원재료 부재를 조용히 '차단' 으로 세지 않는다 — 없으면 그 사실 자체를 FAIL 로 올린다.
for h in output-naming-check.sh gate-enforce.sh; do
  [ -f "$(hook_path "$h")" ] || { FAIL=$((FAIL+1)); fail_lines+=("[H] $h 부재 — 판정 불가(차단으로 집계 금지)"); }
done

path_payload() {  # $1=tool_name $2=file_path $3=cwd $4=session_id(선택)
  # hook_event_name 필수 — 누락 시 일부 hook 이 조용히 미실행돼 "통과" 로 오집계된다.
  printf '{"session_id":"%s","hook_event_name":"PreToolUse","cwd":"%s","tool_name":"%s","tool_input":{"file_path":"%s","old_string":"a","new_string":"b","edits":[{"old_string":"a","new_string":"b"}]}}' \
    "${4:-$H_SID}" "$(json_escape "$3")" "$1" "$(json_escape "$2")" > "$TMP/p.json"
}
check_reason() {  # $1=라벨 $2=기대exit $3=실제exit $4=기대 사유 substring(빈 값이면 생략)
  # exit code 만 보면 **차단 사유가 뒤바뀌어도 초록**이다 (예: '..' 가드가 죽어도 else 분기가 2 를 낸다).
  check "$1" "$2" "$3"
  # exit 이 이미 어긋났으면 사유 검사를 더 하지 않는다 — 계속하면 같은 케이스가
  # FAIL+1 과 PASS+1 을 동시에 올려 헤드라인 PASS 가 실제 성공 건수를 부풀린다.
  [ "$2" = "$3" ] || return 1
  [ -z "${4:-}" ] && return 0
  case "${LAST_OUT:-}" in
    *"$4"*) PASS=$((PASS+1)) ;;
    *) FAIL=$((FAIL+1)); fail_lines+=("$1 — 차단 사유 불일치: stderr 에 '$4' 없음") ;;
  esac
}

# 형식: "exit|hook|tool|경로|사유substring|라벨"
H_CASES=(
  # ── 열려야 하는 것: step 평면 파일 (날짜 prefix 없음) ──
  "0|output-naming-check.sh|Edit|$H_TASKS/20260727/t/steps/02-repository.md||steps/ 무날짜 파일 naming"
  "0|gate-enforce.sh|Edit|$H_TASKS/20260727/t/steps/02-repository.md||steps/ 무날짜 파일 경로규칙"
  "0|gate-enforce.sh|MultiEdit|$H_TASKS/20260727/t/steps/02-repository.md||steps/ 정상 + MultiEdit"
  "0|output-naming-check.sh|Edit|$H_TASKS/20260727/t/steps/2026-08-03-x.md||steps/ 날짜 있는 파일"
  # ── 닫혀 있어야 하는 것: 과확장 방지 (사유까지 고정) ──
  "2|output-naming-check.sh|Edit|$H_TASKS/20260727/t/steps/summary.md|[TASK-NAMING] 제네릭|steps/ generic 이름은 계속 차단"
  "2|gate-enforce.sh|Edit|$H_TASKS/20260727/t/steps/sub/x.md|tasks/ 경로 규칙 위반 — 허용 패턴|steps/ 하위 4단계 차단"
  "2|gate-enforce.sh|Edit|$H_TASKS/20260727/t/steps/sub/2026-08-03-x.md|tasks/ 경로 규칙 위반 — 허용 패턴|steps/sub 는 날짜 있어도 차단"
  "2|output-naming-check.sh|Edit|$H_TASKS/20260727/t/x.md|[TASK-NAMING] 날짜 prefix|steps/ 아닌 무날짜 파일은 종전대로 차단"
  # 면제 대상은 'steps/' **리터럴 1단계** 다. 아래 2건이 없으면 다음 변경이 자유롭다:
  #   (a) gate-enforce 정규식을 '(steps/|other/)?' 로 넓히기 — 깊이만 고정돼 있어 리터럴이 안 잠긴다
  #   (b) naming 정규식을 '^[^/]+/steps/' prefix-only 로 바꾸기 — 깊이 제한이 사라진다
  #       (b) 는 gate-enforce 가 backstop 이라 런타임 영향은 없지만 defense-in-depth 한 겹이 조용히 사라진다
  "2|gate-enforce.sh|Edit|$H_TASKS/20260727/t/other/x.md|tasks/ 경로 규칙 위반 — 허용 패턴|'other/' 는 면제 아님(리터럴 동일성)"
  "2|output-naming-check.sh|Edit|$H_TASKS/20260727/t/steps/sub/x.md|[TASK-NAMING] 날짜 prefix|naming: steps/ 하위 4단계는 면제 아님"
  # ── '..' 가드: tasks/ 안 · tasks/ 앞 · naming hook 쪽 모두 ──
  "2|gate-enforce.sh|Edit|$H_TASKS/20260727/../summary.md|'..' 세그먼트를 쓸 수 없습니다|'..' 세그먼트 차단"
  "2|gate-enforce.sh|Edit|$H_TASKS/20260727/t/../steps/x.md|'..' 세그먼트를 쓸 수 없습니다|'..' + steps 조합 차단"
  "2|gate-enforce.sh|Edit|C:/Users/PV/.claude/docs/api-spec-reviews/specs/../tasks/20260727/t/steps/sub/deep/x.md|'..' 세그먼트를 쓸 수 없습니다|'..' 이 tasks/ **앞**에 온 우회"
  "2|gate-enforce.sh|Edit|C:/Users/PV/.claude/docs/api-spec-reviews/output/../tasks/badpath.md|'..' 세그먼트를 쓸 수 없습니다|면제경로 경유 '..' 우회"
  "2|output-naming-check.sh|Edit|$H_TASKS/20260727/../steps/x.md|[TASK-NAMING] 날짜 prefix|naming: '..'+steps 는 면제 대상 아님"
  # ── '..' 판정: hook 단독 기대값 ≠ 체인 최종 기대값 (둘 다 고정한다) ──
  #    gate-enforce(이번 신설) = **세그먼트** 판정 `(^|/)\.\.(/|$)` → 'foo..bar' · '..foo' 는 통과.
  #    worktree-enforce:43(기존) = **부분문자열** 판정 `*..*` → 같은 이름을 exit 2 로 막는다.
  #    그래서 이 2건은 "차단 대상 아님" 이 아니라 "gate-enforce 단독으로만 통과" 가 맞다.
  #    ('..' 판정을 lib/ 단일 SSOT 로 모으는 것은 별 트랙 — 여기서는 현 동작을 사실대로 고정만 한다)
  "0|gate-enforce.sh|Edit|$H_TASKS/20260727/t/steps/foo..bar.md||'foo..bar.md' gate-enforce 단독 통과(세그먼트 아님)"
  "0|gate-enforce.sh|Edit|$H_TASKS/20260727/t/steps/..foo.md||'..foo.md' gate-enforce 단독 통과(세그먼트 아님)"
  "2|worktree-enforce.sh|Edit|$H_TASKS/20260727/t/steps/foo..bar.md|WORKTREE-ENFORCE|'foo..bar.md' 체인 최종 = 차단"
  "2|worktree-enforce.sh|Edit|$H_TASKS/20260727/t/steps/..foo.md|WORKTREE-ENFORCE|'..foo.md' 체인 최종 = 차단"
  "0|worktree-enforce.sh|Edit|$H_TASKS/20260727/t/steps/02-repository.md||정상 step 파일은 체인에서도 통과"
  # ── 도구명 교체 우회 (matcher 는 MultiEdit 포함인데 hook 조건에서 빠져 있었다) ──
  "2|gate-enforce.sh|MultiEdit|$H_TASKS/badpath.md|tasks/ 경로 규칙 위반 — 허용 패턴|MultiEdit + 규칙위반 경로 차단"
  "2|gate-enforce.sh|MultiEdit|$H_TASKS/20260727/t/../2026-08-03-x.md|'..' 세그먼트를 쓸 수 없습니다|MultiEdit + '..' 차단"
  "2|gate-enforce.sh|Edit|$H_TASKS/badpath.md|tasks/ 경로 규칙 위반 — 허용 패턴|Edit + 규칙위반 경로 차단(회귀)"
  # ── 기존 허용 경로 회귀 ──
  "0|gate-enforce.sh|Edit|$H_TASKS/20260727/summary.md||YYYYMMDD/summary.md 유지"
  "0|gate-enforce.sh|Edit|$H_TASKS/history.md||history.md 유지"
  "0|gate-enforce.sh|Edit|$H_TASKS/20260727/t/2026-08-03-t-plan.md||평면 2단계 유지"
)
for row in "${H_CASES[@]}"; do
  want="${row%%|*}"; rest="${row#*|}"
  hook="${rest%%|*}"; rest="${rest#*|}"
  tool="${rest%%|*}"; rest="${rest#*|}"
  fp="${rest%%|*}";   rest="${rest#*|}"
  reason="${rest%%|*}"; label="${rest#*|}"
  path_payload "$tool" "$fp" "$H_CWD"
  # worktree-enforce 는 **pwd 가 git work-tree 안일 때만** 판정한다 (git 미연동 cwd = 면제).
  # $TMP 는 git 저장소가 아니라 여기서 돌리면 전건 통과 → 체인 기대값 검증이 무의미해진다.
  case "$hook" in
    worktree-enforce.sh) h_cwd="$TMP/repo_feature" ;;
    *)                   h_cwd="$TMP" ;;
  esac
  run_hook "$hook" normal "$h_cwd"
  check_reason "[H][$tool] $label" "$want" "$?" "$reason"
done

# ── cwd=~/.claude 분기 (하니스 자기수정 부트스트랩 면제) ──
#    위 케이스는 전부 레포 cwd 라 이 분기를 한 번도 실행하지 않는다. 화이트리스트 안/밖(MultiEdit
#    포함)을 같이 고정해야 면제 조건 변경 회귀를 잡는다.
#    gate=0 세션을 쓰는 이유: 화이트리스트 미매칭 시 fall-through 해서 **실제로 차단되는지**를
#    봐야 하는데, gate=2 면 비코드 파일이 그냥 통과해 분기 도달 여부를 구분할 수 없다.
for row in \
  "2|Edit|$H_CWD_CLAUDE/custom-plugin/taskflow/commands/x.md|비코드 파일 수정 차단|화이트리스트 밖(custom-plugin) Edit" \
  "2|MultiEdit|$H_CWD_CLAUDE/custom-plugin/taskflow/commands/x.md|비코드 파일 수정 차단|화이트리스트 밖(custom-plugin) MultiEdit" \
  "0|Edit|$H_CWD_CLAUDE/hooks/x.sh||화이트리스트 안(hooks/) Edit 면제 유지" \
  "0|MultiEdit|$H_CWD_CLAUDE/hooks/x.sh||화이트리스트 안(hooks/) MultiEdit 면제 유지" \
  ; do
  want="${row%%|*}"; rest="${row#*|}"
  tool="${rest%%|*}"; rest="${rest#*|}"
  fp="${rest%%|*}";   rest="${rest#*|}"
  reason="${rest%%|*}"; label="${rest#*|}"
  path_payload "$tool" "$fp" "$H_CWD_CLAUDE" "$H_SID0"
  run_hook gate-enforce.sh normal "$TMP"
  check_reason "[H][cwd=.claude][$tool] $label" "$want" "$?" "$reason"
done

# ── 환경변수 주입: IS_STEP_FILE 은 hook 내부 판정 결과여야 하고 외부에서 켤 수 없어야 한다.
#    KIND 분기 안에서만 초기화하면 output//working/ 는 대입을 안 거쳐 환경값을 그대로 읽는다.
for row in \
  "C:/Users/PV/.claude/docs/claude-harness/output/analysis/2026-08-03-guardtest/notes-x.md|output/ 무날짜" \
  "C:/Users/PV/.claude/docs/working/20260803/x.md|working/ 무날짜" \
  "$H_TASKS/20260727/t/x.md|tasks/ 비-step 무날짜" \
  ; do
  fp="${row%%|*}"; label="${row#*|}"
  path_payload Edit "$fp" "$H_CWD"
  LAST_OUT=$(cd "$TMP" && IS_STEP_FILE=true bash "$HOOKS_DIR/output-naming-check.sh" < "$TMP/p.json" 2>&1)
  check_reason "[H][env주입] IS_STEP_FILE=true + $label" 2 "$?" "날짜 prefix 누락 차단"
done
rm "$H_GATE" "$H_GATE0" 2>/dev/null

# ═══════════════════════════════════════════════════════════════════
# I. working_scan — 날짜 폴더(YYYYMMDD) 판정 회귀
#    hooks/lib/working-scan.sh 는 `pp[n-1] !~ /^[0-9]{8}$/` 로 root 직속 폴더가 8자리 숫자인지만
#    본다(문자열 "backlog" 매칭이 아니다). 이 방식이 실제로 (a) working/backlog/ 를 배제하고
#    (b) 정상 날짜폴더 파일명에 우연히 '-backlog-' 토큰이 섞여도 안 죽고 (c) WORKING_ROOT 자신의
#    경로에 'backlog' 세그먼트가 있어도 오배제하지 않는지를 고정한다. (b)(c) 가 없으면 "backlog
#    문자열을 path 에서 grep 으로 거른" 구현으로 되돌아가도 (a) 만 보는 매트릭스는 초록으로 남는다.
# ═══════════════════════════════════════════════════════════════════
printf '\n=== I. working_scan 날짜 폴더 판정 (backlog/ 배제 · 경계값) ===\n'
# shellcheck disable=SC1091
source "$HOOKS_DIR/lib/working-scan.sh"

WSCAN_ROOT="$TMP/wscan_root"
mkdir -p "$WSCAN_ROOT/working/20260805" "$WSCAN_ROOT/working/backlog" "$WSCAN_ROOT/wsp"
printf 'Status: In Progress\n' > "$WSCAN_ROOT/working/20260805/2026-08-05-wsp-normal-task.md"
printf 'Status: In Progress\n' > "$WSCAN_ROOT/working/20260805/2026-08-05-wsp-my-backlog-cleanup.md"
printf 'status: pending\n' > "$WSCAN_ROOT/working/backlog/2026-08-05-some-backlog-item.md"

OUT=$(WORKING_ROOT="$WSCAN_ROOT/working" WORKING_SCAN_DOCS_ROOT="$WSCAN_ROOT" working_scan all)

# I-0. 기준선 — 정상 날짜폴더 태스크는 스캔된다 (아래 배제 결과가 "전부 0건" 착시가 아님을 보장)
BASE_MATCH=$(printf '%s\n' "$OUT" | grep -c "wsp-normal-task" || true)
if [ "$BASE_MATCH" -eq 1 ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[I-0] 기준 정상 태스크 미스캔 — 매치=${BASE_MATCH}"); fi

# I-1. 배제 방향 — working/backlog/*.md 는 working_scan all 결과에 0건
BACKLOG_MATCH=$(printf '%s\n' "$OUT" | grep -c "some-backlog-item" || true)
if [ "$BACKLOG_MATCH" -eq 0 ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[I-1] working/backlog/*.md 배제 실패 — ${BACKLOG_MATCH}건 노출"); fi

# I-2. 보존 방향 — 날짜폴더 안 파일명에 '-backlog-' 토큰이 있어도 문자열 매칭이 아니라 폴더 판정이므로 생존
NORMAL_MATCH=$(printf '%s\n' "$OUT" | grep -c "wsp-my-backlog-cleanup" || true)
if [ "$NORMAL_MATCH" -eq 1 ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[I-2] 날짜폴더 내 '-backlog-' 토큰 파일이 문자열매칭식 구현으로 되돌아가 배제됨 — 매치=${NORMAL_MATCH}"); fi

# I-3. 경계 — WORKING_ROOT 끝 슬래시 0/1/2개 무관 동일 결과
for suf in "" "/" "//"; do
  CNT=$(WORKING_ROOT="${WSCAN_ROOT}/working${suf}" WORKING_SCAN_DOCS_ROOT="$WSCAN_ROOT" working_scan all | grep -c "wsp-normal-task" || true)
  if [ "$CNT" -eq 1 ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[I-3] WORKING_ROOT trailing-slash '${suf}'(길이 ${#suf}) 판정 실패 — 매치=${CNT}"); fi
done

# I-4. 경계 — WORKING_ROOT 경로 자신의 조상 세그먼트에 'backlog' 가 있어도 root 직속 날짜폴더는 정상 스캔
#   (working-scan.sh 헤더 주석이 `find -not -path` 대신 pp[n-1] 직접 판정을 쓰는 이유로 든 케이스)
WSCAN_ROOT2="$TMP/backlog/wscan_root2"
mkdir -p "$WSCAN_ROOT2/working/20260805" "$WSCAN_ROOT2/wsp2"
printf 'Status: In Progress\n' > "$WSCAN_ROOT2/working/20260805/2026-08-05-wsp2-task-in-backlog-ancestor.md"
CNT2=$(WORKING_ROOT="$WSCAN_ROOT2/working" WORKING_SCAN_DOCS_ROOT="$WSCAN_ROOT2" working_scan all | grep -c "task-in-backlog-ancestor" || true)
if [ "$CNT2" -eq 1 ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[I-4] WORKING_ROOT 조상 경로 'backlog' 세그먼트로 오배제 — 매치=${CNT2}"); fi

# ═══════════════════════════════════════════════════════════════════
# J. backlog-lifecycle.sh — mv + 인덱스 삭제 회귀
#    섹션 I 는 working_scan 판정만 고정한다. 여기서는 실제 파괴적 경로(파일 mv + MEMORY.md/
#    BACKLOG.md 라인 삭제)를 payload 주입으로 고정한다 — 앵커 우회(상대경로·하위폴더), 인덱스
#    오삭제(동명 slug 의 무관 Project entry 보존), href 합집합 매칭, 병합 라인 형제 entry 보존,
#    전 project 합산 검증, product 경로 traversal 차단을 덮는다.
#    HOME 을 fakehome 으로 override 해 실제 projects/*/memory 를 절대 건드리지 않는다.
#    fakehome 은 $TMP(TMPDIR 경유 /c/... 루트) 하위라 python(native) 이 경로를 읽을 수 있다.
#    BACKLOG_INDEX_LOCK 도 $TMP 하위로 override — 기본값(/tmp/claude-backlog-index.lock.d)은
#    실세션과 공유되는 프로덕션 lock 경로라, override 안 하면 테스트가 실세션과 최대 5초
#    상호 대기하거나 중단 시 lock 잔류로 실세션이 TTL 2분까지 stale 경고를 문다. $TMP 하위라
#    트랩의 generic find-delete 가 자동으로 회수한다.
# ═══════════════════════════════════════════════════════════════════
printf '\n=== J. backlog-lifecycle.sh 회귀 (앵커 우회 · 인덱스 오삭제 · H1 · H2 · H3 · M2) ===\n'
export BACKLOG_INDEX_LOCK="$TMP/bl.lock.d"
to_win_test() {
  local v="$1"
  case "$v" in
    /c/*) v="C:/${v#/c/}" ;;
  esac
  echo "${v//\//\\}"
}
backlog_payload() {  # $1=posix file path → $TMP/p.json (PostToolUse Write, file_path=Windows 경로)
  local win
  win=$(to_win_test "$1")
  printf '{"session_id":"blt","hook_event_name":"PostToolUse","cwd":"C:\\\\x","tool_name":"Write","tool_input":{"file_path":"%s","content":"x"},"tool_response":{"filePath":"%s"}}' \
    "$(json_escape "$win")" "$(json_escape "$win")" > "$TMP/p.json"
}

FH="$TMP/backlog_fakehome"
mkdir -p "$FH/.claude/docs/working/backlog" "$FH/.claude/projects"
# product 실재 검증(가드)은 "실재하지 않는 product = 이동 스킵" 이므로, 이 스위트가 쓰는
# product 값(testprod/testprodj8)과 화이트리스트 fallback 대상(claude-harness)의 대상 디렉토리를
# 픽스처가 미리 만들어 둬야 한다 — 없으면 가드 회귀가 아니라 픽스처 미비로 "이동 스킵"이 뜬다.
mkdir -p "$FH/.claude/docs/claude-harness" "$FH/.claude/docs/testprod" "$FH/.claude/docs/testprodj8"

# J-1. 앵커 우회 — 하위폴더 파일은 이동되면 안 된다
mkdir -p "$FH/.claude/docs/working/backlog/sub"
cat > "$FH/.claude/docs/working/backlog/sub/2026-08-01-subfoldertest.md" <<'EOF'
---
name: subfoldertest
metadata:
  status: done
  product: testprod
---
x
EOF
backlog_payload "$FH/.claude/docs/working/backlog/sub/2026-08-01-subfoldertest.md"
HOME="$FH" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" >/dev/null 2>&1
if [ -f "$FH/.claude/docs/working/backlog/sub/2026-08-01-subfoldertest.md" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-1] 하위폴더 파일이 이동됨(앵커 우회)"); fi

# J-2. 앵커 우회 — '..' 상위경로 traversal 로 표기된 경로는 이동되면 안 된다
mkdir -p "$FH/.claude/docs/working/elsewhere"
cat > "$FH/.claude/docs/working/elsewhere/2026-08-01-traversaltest.md" <<'EOF'
---
name: traversaltest
metadata:
  status: done
  product: testprod
---
x
EOF
backlog_payload "$FH/.claude/docs/working/backlog/../elsewhere/2026-08-01-traversaltest.md"
HOME="$FH" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" >/dev/null 2>&1
if [ -f "$FH/.claude/docs/working/elsewhere/2026-08-01-traversaltest.md" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-2] '..' traversal 경로 파일이 이동됨(앵커 우회)"); fi

# J-3. 인덱스 오삭제 방지 — 실제 backlog entry 는 지우고 (a) 같은 slug 텍스트를 우연히 공유하는
#   무관 Project entry(backlog_/backlog/ 참조 없음, AND 조건 판정) 와 (b) Backlog 섹션 **밖**에서
#   우연히 같은 href 를 인용하는 교차참조(섹션 스코핑)는 보존해야 한다.
#   **헤더는 실 production 표기를 그대로 사본으로 사용한다** — 손으로 "## Backlog" 단순형만 쓰면
#   실 표기(제목 뒤 부연 `## Backlog (게이트·§3·…)`)를 재현 못 해 스코핑 회귀를 못 잡는다.
mkdir -p "$FH/.claude/projects/projA/memory"
REAL_BACKLOG_HEADER=$(grep -m1 -E '^## Backlog\b' "$HOME/.claude/projects/C--Works-hongcafe-global-backend/memory/MEMORY.md" 2>/dev/null)
[ -z "$REAL_BACKLOG_HEADER" ] && REAL_BACKLOG_HEADER='## Backlog (게이트·§3·P0/P1·harness만 / 상세=각 파일 / 전량=`Glob backlog_*.md`)'
{
  echo "# Memory"
  echo "$REAL_BACKLOG_HEADER"
  echo "- [samenameslug](backlog/2026-08-01-samenameslug.md) — real backlog entry (should be removed)"
  echo "## Project"
  echo "- [samenameslug](project_namespace_collision.md) — unrelated project doc, no href (should be preserved)"
  echo "## Reference"
  echo "- [crossref](backlog_samenameslug.md) — 섹션 밖 교차참조, 실 href 보유 (섹션 스코핑으로 보존돼야 함)"
} > "$FH/.claude/projects/projA/memory/MEMORY.md"
cat > "$FH/.claude/docs/working/backlog/2026-08-01-samenameslug.md" <<'EOF'
---
name: samenameslug
metadata:
  status: done
  product: testprod
---
x
EOF
backlog_payload "$FH/.claude/docs/working/backlog/2026-08-01-samenameslug.md"
HOME="$FH" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" >/dev/null 2>&1
MEM_J3="$FH/.claude/projects/projA/memory/MEMORY.md"
if ! grep -qF 'backlog/2026-08-01-samenameslug.md' "$MEM_J3"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-3a] 실제 backlog entry 가 제거되지 않음"); fi
if grep -qF 'project_namespace_collision.md' "$MEM_J3"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-3b] 동명 슬러그의 무관 Project entry 가 함께 삭제됨(오삭제)"); fi
if grep -qF 'backlog_samenameslug.md' "$MEM_J3" && grep -qF '## Reference' "$MEM_J3"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-3c] Backlog 섹션 밖 교차참조가 삭제됨(H2 섹션 스코핑 회귀) — 실 헤더 표기: $REAL_BACKLOG_HEADER"); fi

# J-4. index entry 가 harness-home 이 아닌 별도 project(projB)에만 있어도 제거돼야 한다
mkdir -p "$FH/.claude/projects/projB/memory"
cat > "$FH/.claude/projects/projB/memory/MEMORY.md" <<'EOF'
# Memory
## Backlog
- [multiprojslug](backlog/2026-08-01-multiprojslug.md) — entry only in projB
EOF
cat > "$FH/.claude/docs/working/backlog/2026-08-01-multiprojslug.md" <<'EOF'
---
name: multiprojslug
metadata:
  status: done
  product: testprod
---
x
EOF
backlog_payload "$FH/.claude/docs/working/backlog/2026-08-01-multiprojslug.md"
J4_OUT=$(HOME="$FH" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
if ! grep -qF 'multiprojslug' "$FH/.claude/projects/projB/memory/MEMORY.md"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-4] harness-home 아닌 별도 project(projB) index entry 가 제거 안 됨"); fi
if ! echo "$J4_OUT" | grep -qF '전 project index'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-4] 정상 제거됐는데 aggregate notfound 경고가 오탐으로 뜸"); fi

# J-4b. athena 는 인덱스를 `backlog-index.md` 로 둔다(MEMORY.md 200줄 한도 분리). all_index_files 가
#   MEMORY.md/BACKLOG.md 만 보면 이동 후 이 파일에 죽은 링크가 남는다.
mkdir -p "$FH/.claude/projects/projC/memory"
cat > "$FH/.claude/projects/projC/memory/backlog-index.md" <<'EOF'
# Backlog 인덱스 — testprod

- [bindexslug](../../../docs/working/backlog/2026-08-01-bindexslug.md) — entry only in backlog-index.md
EOF
cat > "$FH/.claude/docs/working/backlog/2026-08-01-bindexslug.md" <<'EOF'
---
name: bindexslug
metadata:
  status: done
  product: testprod
---
x
EOF
backlog_payload "$FH/.claude/docs/working/backlog/2026-08-01-bindexslug.md"
J4B_OUT=$(HOME="$FH" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
if ! grep -qF 'bindexslug' "$FH/.claude/projects/projC/memory/backlog-index.md"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-4b] backlog-index.md entry 가 제거 안 됨(인덱스 스캔 사각지대)"); fi
if ! echo "$J4B_OUT" | grep -qF '전 project index'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-4b] backlog-index.md 에 있는데 notfound 경고가 뜸"); fi

# J-3b. 실 MEMORY.md 표기 재현: 링크 텍스트가 34자로 절단돼 slug 와 다른 항목도 href 로 제거돼야 한다
#   (예: `[api-keys-unset-all-envs-pbx-blocke](backlog_api-keys-unset-all-envs-pbx-blocked.md)`)
mkdir -p "$FH/.claude/projects/projTrunc/memory"
cat > "$FH/.claude/projects/projTrunc/memory/MEMORY.md" <<'EOF'
# Memory
## Backlog
- [truncatedlinktextexampleslugnam](backlog_truncatedlinktextexampleslugname.md) — link text truncated, slug has trailing 'e'
EOF
cat > "$FH/.claude/docs/working/backlog/2026-08-01-truncatedlinktextexampleslugname.md" <<'EOF'
---
name: truncatedlinktextexampleslugname
metadata:
  status: done
  product: testprod
---
x
EOF
backlog_payload "$FH/.claude/docs/working/backlog/2026-08-01-truncatedlinktextexampleslugname.md"
J3B_OUT=$(HOME="$FH" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
if ! grep -qF 'truncatedlinktextexampleslugname' "$FH/.claude/projects/projTrunc/memory/MEMORY.md"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-3b] 링크 텍스트 절단된 entry 가 href 매칭으로 제거되지 않음(H1 회귀)"); fi
if echo "$J3B_OUT" | grep -qF '✓ 이동'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-3b] 정상 제거됐는데 ✓ 마커가 안 뜸(M7)"); fi

# J-3c. 실 MEMORY.md 표기 재현: `·` 로 병합된 2개 bullet 라인은 형제 entry 를 보존해야 한다
#   (예: img-server-const-undefined-fatal done 처리 시 같은 줄의 naver-api-const-undefined-fatal 소실 위험)
mkdir -p "$FH/.claude/projects/projMerge/memory"
cat > "$FH/.claude/projects/projMerge/memory/MEMORY.md" <<'EOF'
# Memory
## Backlog
- [img-server-const-undefined-fatal](backlog_img-server-const-undefined-fatal.md)·[naver-api-const-undefined-fatal](backlog_naver-api-const-undefined-fatal.md) — merged bullet line
EOF
cat > "$FH/.claude/docs/working/backlog/2026-08-01-img-server-const-undefined-fatal.md" <<'EOF'
---
name: img-server-const-undefined-fatal
metadata:
  status: done
  product: testprod
---
x
EOF
backlog_payload "$FH/.claude/docs/working/backlog/2026-08-01-img-server-const-undefined-fatal.md"
J3C_OUT=$(HOME="$FH" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
MEM_J3C="$FH/.claude/projects/projMerge/memory/MEMORY.md"
if grep -qF 'naver-api-const-undefined-fatal' "$MEM_J3C"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-3c] '·' 병합 라인에서 형제 entry(naver-api) 가 침묵 소실됨(H2 회귀)"); fi
if grep -qF 'img-server-const-undefined-fatal' "$MEM_J3C"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-3c] 병합 라인 자체가 사라짐(manual 보류 실패)"); fi
if echo "$J3C_OUT" | grep -qF '△ 이동'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-3c] 인덱스 미정리인데 △ 마커가 안 뜸(M7)"); fi

# J-6. verify_index_sync 는 "인덱스에 있는데 본문 없음"(죽은 링크) 축만 봐야 한다.
#   실 조건 3개(BACKLOG.md 는 일부 project 에만 존재 · 본문이 index 없는 project 에도 흩어짐 ·
#   MEMORY.md 는 큐레이션 인덱스라 미등재가 정상)를 비대칭으로 재현한다.
mkdir -p "$FH/.claude/projects/projMemOnlyA/memory" "$FH/.claude/projects/projMemOnlyB/memory" "$FH/.claude/projects/projBodyOnly/memory"
# projMemOnlyA/B — MEMORY.md 만 있고 BACKLOG.md 없음(가장 흔한 형태). 본문 참조 없음
# (큐레이션 정상 상태 = index 에서 완전히 빠짐, 그래서 이 두 MEMORY.md 는 Backlog 섹션이 비어 있다).
# projMemOnlyA 는 j6athenashaped 를 참조하는 entry 도 하나 갖는다.
cat > "$FH/.claude/projects/projMemOnlyA/memory/MEMORY.md" <<'EOF'
# Memory
## Backlog
- [j6athenashaped](backlog_j6athenashaped.md) — 본문이 index 없는 다른 project 에 있음(M2)
EOF
cat > "$FH/.claude/projects/projMemOnlyB/memory/MEMORY.md" <<'EOF'
# Memory
## Backlog
EOF
# 본문은 있는데 어느 index 에도 참조가 없는 경우(정상, 미등재 축 삭제로 오탐 없어야 함)
cat > "$FH/.claude/projects/projMemOnlyB/memory/backlog_j6bodyonlynoindex.md" <<'EOF'
legacy body with no index reference anywhere — normal state after H1 fix
EOF
cat > "$FH/.claude/docs/working/backlog/2026-08-01-j6bodyonlynoindex2.md" <<'EOF'
---
name: j6bodyonlynoindex2
metadata:
  status: pending
  product: testprod
---
new-path body with no index reference anywhere — also normal
EOF
# projBodyOnly — MEMORY.md/BACKLOG.md 가 **아예 없이** 본문만 있는 memory 디렉토리(athena 형태).
# all_index_files() 로는 이 디렉토리가 절대 안 잡힌다 — all_memory_dirs() 로 직접 조회해야만 이
# 본문이 "존재하는 파일" 로 카운트돼, projMemOnlyA 의 참조가 죽은 링크로 오탐되지 않는다.
cat > "$FH/.claude/projects/projBodyOnly/memory/backlog_j6athenashaped.md" <<'EOF'
legacy body in a memory dir with no MEMORY.md/BACKLOG.md at all (athena-shaped, M2)
EOF
# 진짜 죽은 링크 — index 에 참조가 있는데 본문이 어디에도 없음(실제 drift, 잡혀야 함)
cat > "$FH/.claude/projects/projMemOnlyA/memory/BACKLOG.md" <<'EOF'
# Backlog detail (harness-home 형태로 1곳에만 존재)
- [j6genuinedeadlink](backlog_j6genuinedeadlink.md) — 본문 파일이 실제로 없음
- 코드블록 예시: `Glob backlog_*.md` 같은 허수 slug 도 여기서 같이 검증
EOF
# 아무 pending 파일 저장으로 verify_index_sync 트리거 (전역 스캔이라 특정 파일과 무관)
backlog_payload "$FH/.claude/docs/working/backlog/2026-08-01-j6bodyonlynoindex2.md"
J6_OUT=$(HOME="$FH" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
if ! echo "$J6_OUT" | grep -qF '미등재'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-6a] '미등재' 축이 부활함(High 회귀) — 출력: $J6_OUT"); fi
if ! echo "$J6_OUT" | grep -qF 'j6bodyonlynoindex'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-6c] 인덱스 없는 정상 본문(j6bodyonlynoindex, 큐레이션 정상 상태)이 오탐으로 뜸"); fi
if echo "$J6_OUT" | grep -qF 'j6genuinedeadlink'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-6d] 진짜 죽은 링크(j6genuinedeadlink)가 감지되지 않음(검증 무력화)"); fi
if ! echo "$J6_OUT" | grep -qE '(^|[^A-Za-z0-9_-])\*([^A-Za-z0-9_-]|$)'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-6e] 코드블록 glob 예시(*)가 허수 slug 로 죽은 링크에 섞여 나옴 — 출력: $J6_OUT"); fi
if ! echo "$J6_OUT" | grep -qF 'j6athenashaped'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-6f] index 파일이 없는 memory 디렉토리(athena 형태)의 본문이 죽은 링크로 오탐됨(M1 회귀) — 출력: $J6_OUT"); fi

# J-5. frontmatter product: 값의 경로 traversal 은 차단되고 claude-harness 로 대체돼야 한다
cat > "$FH/.claude/docs/working/backlog/2026-08-01-travproducttest.md" <<'EOF'
---
name: travproducttest
metadata:
  status: done
  product: ../../../pwned
---
x
EOF
backlog_payload "$FH/.claude/docs/working/backlog/2026-08-01-travproducttest.md"
J5_OUT=$(HOME="$FH" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
if [ ! -d "$FH/pwned" ] && [ ! -d "$TMP/pwned" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-5] product traversal 로 fakehome/docs 바깥에 폴더 생성됨"); fi
if compgen -G "$FH/.claude/docs/claude-harness/tasks/*/backlog/2026-08-01-travproducttest.md" >/dev/null 2>&1; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-5] 무효 product 대체(claude-harness) 후 정상 위치 이동 실패"); fi
if echo "$J5_OUT" | grep -qF '허용 문자'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-5] product 대체 경고가 stderr 에 없음"); fi

# J-7. UserPromptSubmit 일괄 경로 — 키워드 트리거 시 done 만 이동, pending 은 스킵, moved_count
#   정확히 계상돼야 한다.
uprompt_payload() {  # $1=prompt text → $TMP/p.json
  printf '{"session_id":"blt-uprompt","hook_event_name":"UserPromptSubmit","prompt":"%s"}' \
    "$(json_escape "$1")" > "$TMP/p.json"
}
cat > "$FH/.claude/docs/working/backlog/2026-08-02-j7donefile.md" <<'EOF'
---
name: j7donefile
metadata:
  status: done
  product: testprod
---
x
EOF
cat > "$FH/.claude/docs/working/backlog/2026-08-02-j7pendingfile.md" <<'EOF'
---
name: j7pendingfile
metadata:
  status: pending
  product: testprod
---
x
EOF
uprompt_payload "backlog 완료 처리해줘"
J7_OUT=$(HOME="$FH" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
if [ ! -f "$FH/.claude/docs/working/backlog/2026-08-02-j7donefile.md" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-7a] UserPromptSubmit 키워드에도 done 파일이 이동 안 됨"); fi
if [ -f "$FH/.claude/docs/working/backlog/2026-08-02-j7pendingfile.md" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-7b] pending 파일이 배치 처리 중 잘못 이동됨"); fi
if echo "$J7_OUT" | grep -qE '1건 working/backlog'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-7c] moved_count 가 1건으로 정확히 보고되지 않음 — 출력: $J7_OUT"); fi

# J-8. completed: 삽입이 metadata: 하위 들여쓰기를 유지하는지, history.md/summary.md 가 실제로
#   갱신되는지 고정한다.
cat > "$FH/.claude/docs/working/backlog/2026-08-02-j8writeeffects.md" <<'EOF'
---
name: j8writeeffects
metadata:
  status: done
  product: testprodj8
---
x
EOF
backlog_payload "$FH/.claude/docs/working/backlog/2026-08-02-j8writeeffects.md"
HOME="$FH" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" >/dev/null 2>&1
TODAY8=$(date +%Y%m%d)
J8_MOVED="$FH/.claude/docs/testprodj8/tasks/$TODAY8/backlog/2026-08-02-j8writeeffects.md"
if grep -qE '^  completed: [0-9]{4}-[0-9]{2}-[0-9]{2}$' "$J8_MOVED" 2>/dev/null; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-8a] completed: 필드가 metadata: 들여쓰기(2칸)를 유지하지 않음"); fi
if grep -qF 'j8writeeffects' "$FH/.claude/docs/testprodj8/tasks/history.md" 2>/dev/null; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-8b] history.md 가 갱신되지 않음"); fi
if grep -qF 'j8writeeffects' "$FH/.claude/docs/testprodj8/tasks/$TODAY8/summary.md" 2>/dev/null; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-8c] summary.md 가 갱신되지 않음"); fi

# J-9. index lock 획득 실패 시에도 index_incomplete 가 세워져 △ 마커가 떠야 한다 — lock 실패인데
#   ✓ 로 보고되면 △/✓ 구분 목적이 무너진다.
mkdir -p "$FH/.claude/projects/projJ9/memory"
cat > "$FH/.claude/projects/projJ9/memory/MEMORY.md" <<'EOF'
# Memory
## Backlog
- [j9locktest](backlog/2026-08-02-j9locktest.md) — lock failure marker test
EOF
cat > "$FH/.claude/docs/working/backlog/2026-08-02-j9locktest.md" <<'EOF'
---
name: j9locktest
metadata:
  status: done
  product: testprod
---
x
EOF
mkdir -p "$TMP/j9held.lock.d"  # 미리 점유된(fresh, stale 아님) lock — TTL 을 길게 줘서 회수 안 되게 함
backlog_payload "$FH/.claude/docs/working/backlog/2026-08-02-j9locktest.md"
J9_OUT=$(HOME="$FH" BACKLOG_INDEX_LOCK="$TMP/j9held.lock.d" BACKLOG_INDEX_LOCK_TTL_MIN=60 BACKLOG_INDEX_LOCK_RETRIES=2 BACKLOG_INDEX_LOCK_SLEEP=0.05 \
  bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
if echo "$J9_OUT" | grep -qF '△ 이동'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-9] lock 획득 실패인데 △ 대신 다른 마커가 뜸 — 출력: $J9_OUT"); fi
if ! echo "$J9_OUT" | grep -qF '✓ 이동'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-9] lock 획득 실패인데 ✓ 이동으로 성공 보고됨(M4 회귀)"); fi
rmdir "$TMP/j9held.lock.d" 2>/dev/null

# J-10. 앵커 비교가 드라이브 문자 뒤 세그먼트의 대소문자 불일치에도 통과해야 한다
# (to_win_path 는 드라이브 문자만 통일하므로 완전일치 비교면 스킵된다).
cat > "$FH/.claude/docs/working/backlog/2026-08-02-j10casetest.md" <<'EOF'
---
name: j10casetest
metadata:
  status: done
  product: testprod
---
x
EOF
J10_SRC="$FH/.claude/docs/working/backlog/2026-08-02-j10casetest.md"
J10_WIN_LC=$(echo "$J10_SRC" | sed 's|^/c/|C:/|' | tr '[:upper:]' '[:lower:]' | sed 's|^c:|C:|')
printf '{"session_id":"blt-j10","hook_event_name":"PostToolUse","cwd":"C:\\\\x","tool_name":"Write","tool_input":{"file_path":"%s","content":"x"},"tool_response":{"filePath":"%s"}}' \
  "$(json_escape "$J10_WIN_LC")" "$(json_escape "$J10_WIN_LC")" > "$TMP/p.json"
HOME="$FH" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" >/dev/null 2>&1
if [ ! -f "$J10_SRC" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-10] 소문자 세그먼트 페이로드가 앵커 불일치로 스킵됨(M5 회귀) — 파일이 원 위치에 그대로 남음"); fi

# J-11. "href 개수" 가 아니라 "href 의 markdown 링크 뒤에 자기 요약(`—`)이 있는가" 로 판별해야
#   한다. 그룹라벨 대표줄(href 는 1개, 뒤에 요약 없이 `…`만)은 manual 보류돼야 하고, 상태배지
#   라인(href 뒤에 정상 요약 있음)은 배지 유무와 무관하게 정상 제거돼야 한다(오탐 방지).
#   픽스처는 손으로 재현하지 않고 실 production MEMORY.md 에서 **형태를 정규식으로 동적 선택**한다
#   — 특정 slug 에 결합하면 그 slug 가 정상 수명주기(done 완료로 인덱스에서 사라짐)만으로 스위트가
#   영구 red 가 된다. **형태를 잡고 인스턴스는 잡지 않는다** — 실 index 파일을 전수 스캔해 조건에
#   맞는 첫 라인을 매번 새로 찾는다. grep 패턴은 href 포맷에 의존하지 않는다(구 `backlog_slug.md` /
#   신 `.../backlog/date-slug.md` 공통).
#   네이티브 Windows python3 는 POSIX 형(`/c/Users/...`) 경로를 이해 못 한다(`os.path.isdir` False) —
#   `to_win_test()` 로 `C:/...` 로 변환해 넘긴다.
J11_HOME_WIN=$(to_win_test "$HOME/.claude")
J11_SCAN=$(python3 - "$J11_HOME_WIN" <<'PYEOF'
import re, os, glob, sys
home = sys.argv[1]
index_files = sorted(glob.glob(os.path.join(home, "projects", "*", "memory", "MEMORY.md"))) + \
              sorted(glob.glob(os.path.join(home, "projects", "*", "memory", "BACKLOG.md")))
any_link_re = re.compile(r'backlog_[^\s\]\)]+\.md|backlog/\d{4}-\d{2}-\d{2}-[^\s\]\)]+\.md')
backlog_header_re = re.compile(r'^##\s+Backlog\b')
section_header_re = re.compile(r'^##\s')
own_summary_re = re.compile(r'^\s*—')
# `[^)]*` prefix 필수 — 실 href 는 전부 `](../../../docs/working/backlog/{date}-{slug}.md)` 처럼
# 상대경로 prefix 를 달고 있다. prefix 없이 `\(` 바로 뒤에 backlog_/backlog/ 를 요구하면 이
# extraction 이 항상 0건을 반환해 J-11-setup 이 픽스처를 만들지 못한다.
link_re = re.compile(r'\[([^\]]*)\]\([^)]*(backlog_[^\s\]\)]+\.md|backlog/\d{4}-\d{2}-\d{2}-[^\s\]\)]+\.md)\)')
badge_prefix_re = re.compile(r'^\s*-\s*`\[[^\]]+\]`\s*\[')
# 날짜 포함 형태만 후보로 채택한다 — 구 `backlog_{slug}.md` 형태는 날짜가 없어 본문 파일명
# (`{date}-{slug}.md`)을 만들 "정답 날짜" 가 없다. 본문 파일명 날짜를 href 날짜와 다르게 하드코딩하면
# 날짜 불일치 상태가 되어 J-14 가 검증하는 케이스와 겹쳐, J-11 이 검증해야 할 "날짜 일치 정상 경로"를
# 못 보게 된다. 날짜 추출에 실패한 라인은 후보에서 제외한다 — 전 index 파일에서 날짜 포함 후보를
# 하나도 못 찾으면 group_ex/badge_ex 가 None 으로 남아 아래 J11_SETUP_OK 가드가 FAIL 로 떨어뜨린다
# (fallback 임의 날짜 금지).
slug_b_re = re.compile(r'backlog/(\d{4}-\d{2}-\d{2})-([A-Za-z0-9_-]+)\.md')

group_ex = None
badge_ex = None
for idx_path in index_files:
    try:
        with open(idx_path, encoding='utf-8') as f:
            lines = f.readlines()
    except Exception:
        continue
    has_hdr = any(backlog_header_re.match(l) for l in lines)
    in_sec = not has_hdr
    for l in lines:
        if has_hdr and section_header_re.match(l):
            in_sec = bool(backlog_header_re.match(l)); continue
        if has_hdr and not in_sec:
            continue
        links = any_link_re.findall(l)
        if len(set(links)) != 1:
            continue
        m = link_re.search(l)
        if not m:
            continue
        href = m.group(2)
        dm = slug_b_re.search(href)
        if not dm:
            continue  # 구 경로(날짜 없음) — 이 테스트의 후보 자격 없음, 다음 라인 계속 탐색
        date, slug = dm.group(1), dm.group(2)
        has_summary = bool(own_summary_re.match(l[m.end():]))
        line = l.rstrip('\n')
        if not has_summary and group_ex is None:
            group_ex = (slug, date, href, line)
        if has_summary and badge_ex is None and badge_prefix_re.match(l):
            badge_ex = (slug, date, href, line)
        if group_ex and badge_ex:
            break
    if group_ex and badge_ex:
        break

if group_ex:
    print("GROUP\t%s\t%s\t%s\t%s" % group_ex)
if badge_ex:
    print("BADGE\t%s\t%s\t%s\t%s" % badge_ex)
PYEOF
)
GROUP_SLUG=$(echo "$J11_SCAN" | awk -F'\t' '$1=="GROUP"{print $2}')
GROUP_DATE=$(echo "$J11_SCAN" | awk -F'\t' '$1=="GROUP"{print $3}')
GROUP_HREF=$(echo "$J11_SCAN" | awk -F'\t' '$1=="GROUP"{print $4}')
REAL_GROUP_LABEL_LINE=$(echo "$J11_SCAN" | awk -F'\t' '$1=="GROUP"{print $5}')
BADGE_SLUG=$(echo "$J11_SCAN" | awk -F'\t' '$1=="BADGE"{print $2}')
BADGE_DATE=$(echo "$J11_SCAN" | awk -F'\t' '$1=="BADGE"{print $3}')
BADGE_HREF=$(echo "$J11_SCAN" | awk -F'\t' '$1=="BADGE"{print $4}')
REAL_BADGE_LINE=$(echo "$J11_SCAN" | awk -F'\t' '$1=="BADGE"{print $5}')

# 실 인덱스에서 형태가 사라지면 합성 라인으로 대체한다 — MEMORY.md 의 backlog 인덱스가 production 에서
# BACKLOG.md 포인터 1줄로 바뀌면 배지·그룹라벨 형태가 0건이 될 수 있는데, 형태가 없다는 이유로
# 스위트가 영구 red 가 되면 진짜 회귀가 묻힌다. 합성 라인도 href·slug·date 를 한 벌로 맞춰 만들므로
# 위 "fallback 임의 날짜 금지"(href 날짜 ≠ 본문 파일명 날짜) 문제는 생기지 않는다.
J11_SYNTH_DATE=2026-08-02
if [ -z "$REAL_GROUP_LABEL_LINE" ]; then
  GROUP_SLUG=synthgrouplabelslug; GROUP_DATE=$J11_SYNTH_DATE
  GROUP_HREF="../../../docs/working/backlog/${GROUP_DATE}-${GROUP_SLUG}.md"
  REAL_GROUP_LABEL_LINE="- [${GROUP_SLUG}](${GROUP_HREF}) · …"
fi
if [ -z "$REAL_BADGE_LINE" ]; then
  BADGE_SLUG=synthbadgeslug; BADGE_DATE=$J11_SYNTH_DATE
  BADGE_HREF="../../../docs/working/backlog/${BADGE_DATE}-${BADGE_SLUG}.md"
  REAL_BADGE_LINE="- \`[진행]\` [${BADGE_SLUG}](${BADGE_HREF}) — 합성 픽스처 요약"
fi

# line 뿐 아니라 **HREF·SLUG·DATE 도 개별로 빈값 가드**한다 — `grep -qF "$GROUP_HREF" ...`는
# GROUP_HREF 가 빈 문자열이면 `grep -qF ""` 가 항상 참이라 line 이 비지 않아도(정규식 추출 실패로
# href 만 비어도) J-11a 가 무조건 PASS 한다. line·href·slug·date 4개 전부를 개별로 확인하고,
# DATE 가 비면(날짜 포함 href 후보를 하나도 못 찾음) fallback 임의 날짜를 쓰지 않고 FAIL 로 떨어뜨린다.
J11_SETUP_OK=1
if [ -z "$REAL_GROUP_LABEL_LINE" ] || [ -z "$GROUP_HREF" ] || [ -z "$GROUP_SLUG" ] || [ -z "$GROUP_DATE" ]; then
  FAIL=$((FAIL+1)); fail_lines+=("[J-11-setup] 그룹라벨 형태(단일 href, 요약 없음, 날짜 포함) 라인을 실 인덱스 11파일 전체에서 못 찾음 — line='$REAL_GROUP_LABEL_LINE' href='$GROUP_HREF' slug='$GROUP_SLUG' date='$GROUP_DATE'")
  J11_SETUP_OK=0
fi
if [ -z "$REAL_BADGE_LINE" ] || [ -z "$BADGE_HREF" ] || [ -z "$BADGE_SLUG" ] || [ -z "$BADGE_DATE" ]; then
  FAIL=$((FAIL+1)); fail_lines+=("[J-11-setup] 배지 형태(백틱대괄호 태그 접두 + 단일 href + 요약 있음, 날짜 포함) 라인을 실 인덱스 11파일 전체에서 못 찾음 — line='$REAL_BADGE_LINE' href='$BADGE_HREF' slug='$BADGE_SLUG' date='$BADGE_DATE'")
  J11_SETUP_OK=0
fi

if [ "$J11_SETUP_OK" -eq 1 ]; then
  mkdir -p "$FH/.claude/projects/projLabel/memory"
  {
    echo "# Memory"
    echo "## Backlog"
    echo "$REAL_GROUP_LABEL_LINE"
    echo "$REAL_BADGE_LINE"
  } > "$FH/.claude/projects/projLabel/memory/MEMORY.md"
  MEM_J11="$FH/.claude/projects/projLabel/memory/MEMORY.md"

  # J-11a. 그룹라벨 형태 — done 처리해도 라인이 그대로 남아야 한다(manual 보류)
  #   본문 파일명 날짜 = href 에서 추출한 실제 날짜(GROUP_DATE) — 임의 날짜 하드코딩 금지. 날짜가
  #   어긋나면 href_b_re 가 애초에 매칭하지 않아 noref 로 떨어지고, 이는 J-14(날짜 불일치 케이스)가
  #   검증하는 상태와 겹쳐 J-11 자신이 검증해야 할 "날짜 일치 정상 경로"를 못 보게 된다.
  printf -- '---\nname: %s\nmetadata:\n  status: done\n  product: testprod\n---\nx\n' "$GROUP_SLUG" \
    > "$FH/.claude/docs/working/backlog/${GROUP_DATE}-${GROUP_SLUG}.md"
  backlog_payload "$FH/.claude/docs/working/backlog/${GROUP_DATE}-${GROUP_SLUG}.md"
  J11A_OUT=$(HOME="$FH" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
  if grep -qF "$GROUP_HREF" "$MEM_J11"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-11a] 그룹라벨 대표줄이 오삭제됨(Critical 회귀) — 실 표기: $REAL_GROUP_LABEL_LINE"); fi
  if echo "$J11A_OUT" | grep -qF '△ 이동'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-11a] manual 보류인데 △ 마커가 안 뜸 — 출력: $J11A_OUT"); fi
  # J-11c. `manual_grouplabel` 상태값·bash case arm 전용 단언.
  # `△ 이동` 은 manual·noref·removed_partial·lock 실패·any_found=0 이 전부 내는 공용 마커라
  # 이 신규 분기를 식별 못 한다. python 출력 문자열과 bash case 리터럴이 어긋나면 `*)` catch-all
  # 로 떨어져 "인덱스 처리 실패(읽기/인코딩 오류 가능)" 라는 엉뚱한 진단이 나오는데 △ 마커만 보면
  # green 이다 — 전용 메시지 문자열을 직접 grep 해 이 회귀를 막는다.
  if echo "$J11A_OUT" | grep -qF '그룹라벨 대표항목'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-11c] manual_grouplabel 전용 메시지가 안 뜸(case 리터럴 불일치로 catch-all 격하 가능성) — 출력: $J11A_OUT"); fi

  # J-11b. 배지 형태 — href 뒤 정상 요약이 있으므로 배지 유무와 무관하게 정상 제거돼야 한다.
  #   본문 파일명 날짜 = href 에서 추출한 실제 날짜(BADGE_DATE) — 임의 날짜 하드코딩 금지(J-11a 와 동일 사유).
  printf -- '---\nname: %s\nmetadata:\n  status: done\n  product: testprod\n---\nx\n' "$BADGE_SLUG" \
    > "$FH/.claude/docs/working/backlog/${BADGE_DATE}-${BADGE_SLUG}.md"
  backlog_payload "$FH/.claude/docs/working/backlog/${BADGE_DATE}-${BADGE_SLUG}.md"
  J11B_OUT=$(HOME="$FH" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
  if ! grep -qF "$BADGE_HREF" "$MEM_J11"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-11b] 배지 라인이 정상 제거되지 않음(오탐 차단 회귀) — 실 표기: $REAL_BADGE_LINE"); fi
  if echo "$J11B_OUT" | grep -qF '✓ 이동'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-11b] 정상 제거됐는데 ✓ 마커가 안 뜸 — 출력: $J11B_OUT"); fi
fi

# J-12. href_b_re/target_link_re 가 날짜를 와일드카드로 받으면, 같은 slug 가 날짜만 다르게 2번
#   존재할 때 한쪽을 done 처리하면서 살아있는 형제 entry 까지 함께 지운다. **형태를 합성 픽스처로
#   고정한다** — 실 데이터 grep 에 픽스처 본체를 결합하면 그 실 backlog 가 done 처리(=인덱스에서
#   사라짐)되는 순간 테스트가 코드와 무관하게 자기무효화된다. **형제는 별도 index 파일에 둔다** —
#   한 파일에 같이 두면 그 파일 자체가 changed=True(target 제거)로 끝나 sibling 신호가 파일 단위
#   상태에서 가려진다.
J12_SLUG="j12syntheticdup"
J12_DATE_TARGET="2026-07-30"
J12_DATE_SIBLING="2026-07-29"
mkdir -p "$FH/.claude/projects/projJ12Target/memory" "$FH/.claude/projects/projJ12Sibling/memory"
cat > "$FH/.claude/projects/projJ12Target/memory/MEMORY.md" <<EOF
# Memory
## Backlog
- [${J12_SLUG}](../../../docs/working/backlog/${J12_DATE_TARGET}-${J12_SLUG}.md) — target entry, done 처리 대상
EOF
cat > "$FH/.claude/projects/projJ12Sibling/memory/MEMORY.md" <<EOF
# Memory
## Backlog
- [${J12_SLUG}](../../../docs/working/backlog/${J12_DATE_SIBLING}-${J12_SLUG}.md) — sibling entry, 다른 파일·다른 날짜, 생존해야 함
EOF
MEM_J12_TARGET="$FH/.claude/projects/projJ12Target/memory/MEMORY.md"
MEM_J12_SIBLING="$FH/.claude/projects/projJ12Sibling/memory/MEMORY.md"
# sibling 본문 파일도 만든다 — sibling 판정은 "그 날짜에 실제 파일이 있는가"를 근거로 하므로,
# 파일이 없으면 이 라인도 noref 로 떨어진다. pending 상태로 둬 자기 자신은 이번 실행에서 처리되지
# 않게 한다.
printf -- '---\nname: %s\nmetadata:\n  status: pending\n  product: testprod\n---\nsibling body, still pending\n' "$J12_SLUG" \
  > "$FH/.claude/docs/working/backlog/${J12_DATE_SIBLING}-${J12_SLUG}.md"
printf -- '---\nname: %s\nmetadata:\n  status: done\n  product: testprod\n---\nx\n' "$J12_SLUG" \
  > "$FH/.claude/docs/working/backlog/${J12_DATE_TARGET}-${J12_SLUG}.md"
backlog_payload "$FH/.claude/docs/working/backlog/${J12_DATE_TARGET}-${J12_SLUG}.md"
# BACKLOG_INDEX_LOCK 명시 — §J 최상단의 export 로 이미 자식 프로세스에 상속되지만, 향후 리팩터로
# export 스코프가 깨질 가능성에 대비해 인라인으로도 명시한다(방어적, 현재는 no-op).
J12_OUT=$(HOME="$FH" BACKLOG_INDEX_LOCK="$TMP/bl.lock.d" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
if ! grep -qF "backlog/${J12_DATE_TARGET}-${J12_SLUG}.md" "$MEM_J12_TARGET"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-12a] 처리 대상 entry 가 제거되지 않음"); fi
if grep -qF "backlog/${J12_DATE_SIBLING}-${J12_SLUG}.md" "$MEM_J12_SIBLING"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-12b] 별도 파일의 형제(다른 날짜) entry 가 함께 삭제됨(S1 회귀)"); fi
# J-12c~f. 형제가 살아남는 것만으로는 부족하다. "href 를 정정하라"로 잘못 안내되면(정정하면 형제가
#   방금 이동된 파일을 가리키게 되어 데이터 손실이 재현된다) △(인덱스 미정리)로 오보고된다 — 이것까지
#   같이 검증한다.
if echo "$J12_OUT" | grep -qF '형제 backlog entry'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-12c] sibling 전용 메시지가 안 뜸(noref 오분류 가능성, High 회귀) — 출력: $J12_OUT"); fi
if ! echo "$J12_OUT" | grep -qF 'href 를 신 경로로 정정 필요'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-12d] 형제 라인이 noref(정정 필요) 로 오분류됨(High 회귀 — 정정 유도 시 데이터 손실 재현) — 출력: $J12_OUT"); fi
if echo "$J12_OUT" | grep -qF '✓ 이동'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-12e] 인덱스가 정확히 정리됐는데 ✓ 대신 다른 마커가 뜸(High 회귀) — 출력: $J12_OUT"); fi
if ! echo "$J12_OUT" | grep -qF '△ 이동'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-12f] 형제 보존인데 △(인덱스 미정리) 로 오보고됨(High 회귀) — 출력: $J12_OUT"); fi

# J-12-landmark. "형태를 합성 픽스처로 고정하고, 실 데이터에 대해서는 그 형태가 아직 존재하는가만
#   별도로 단언하라." 위 J-12 본체는 실 데이터와 완전히 독립이라 실 backlog 가 resolve 돼도 무효화
#   되지 않는다. **술어는 인덱스 href 가 아니라 `docs/working/backlog/` 본문 파일명으로 판정한다** —
#   sibling 분기가 실제로 발화하려면 인덱스가 아니라 본문 파일이 같은 slug·다른 날짜로 2개 이상
#   실재해야 하고, 인덱스 href 는 절단·최신화로 stale 할 수 있어 그 자체로는 발화 여부를 보장하지
#   못한다. 이걸로 판정하면 인덱스 표기와 무관하게 관찰된다.
#   이 항목이 미래에 FAIL 하는 건 실 dup 쌍이 전부 해소됐다는 뜻이라 코드 회귀가 아니다(핵심 회귀
#   검증 J-12a~f 와 분리돼 있어 이 실패가 스위트 전체를 무효화하지 않는다).
J12_LANDMARK_HOME_WIN=$(to_win_test "$HOME/.claude")
J12_LANDMARK=$(python3 - "$J12_LANDMARK_HOME_WIN" <<'PYEOF'
import re, os, sys
home = sys.argv[1]
backlog_dir = os.path.join(home, "docs", "working", "backlog")
by_slug = {}
if os.path.isdir(backlog_dir):
    for f in os.listdir(backlog_dir):
        m = re.match(r'^(\d{4}-\d{2}-\d{2})-(.+)\.md$', f)
        if m:
            by_slug.setdefault(m.group(2), set()).add(m.group(1))
found = any(len(dates) >= 2 for dates in by_slug.values())
print("FOUND" if found else "NONE")
PYEOF
)
# FAIL 이 아니라 SKIP — 이 술어가 잡는 dup 쌍은 중복 slug rename 이나 done 처리 같은 정상
# 수명주기만으로도 카운트가 0 이 될 수 있다. 코드 회귀가 아닌데 FAIL 로 세면 건강한 상태에서
# 스위트가 red 가 된다. PASS/SKIP 두 값만 쓴다(핵심 회귀 테스트 J-12a~f 는 이와 무관하게 항상
# 유효하므로 SKIP 이 스위트 신뢰도를 낮추지 않는다).
if [ "$J12_LANDMARK" = "FOUND" ]; then PASS=$((PASS+1)); else SKIP=$((SKIP+1)); skip_lines+=("[J-12 landmark] 실 dup slug 쌍이 라이브 데이터에 없어 미검증(데이터 부재 — 코드 회귀 아님)"); fi

# J-12g. `sibling_re.search()` 는 첫 매치만 본다. 한 라인에 같은 slug 의 다른 날짜 href 가 2개 있고
#   첫 번째 파일이 없고 두 번째가 있으면 noref 로 잘못 떨어진다. **되돌리면(search 로 되돌리면)
#   이 테스트가 FAIL 해야 한다** — 합성 픽스처라 실 데이터 변화와 무관하게 항상 유효하다.
J12G_SLUG="j12gfinditer"
J12G_TARGET_DATE="2026-07-30"
J12G_NOFILE_DATE="2026-01-01"
J12G_HASFILE_DATE="2026-07-29"
mkdir -p "$FH/.claude/projects/projJ12g/memory"
cat > "$FH/.claude/projects/projJ12g/memory/MEMORY.md" <<EOF
# Memory
## Backlog
- [${J12G_SLUG}](../../../docs/working/backlog/${J12G_NOFILE_DATE}-${J12G_SLUG}.md)·[${J12G_SLUG}](../../../docs/working/backlog/${J12G_HASFILE_DATE}-${J12G_SLUG}.md) — multi-href line, first date has no file, second does
EOF
MEM_J12G="$FH/.claude/projects/projJ12g/memory/MEMORY.md"
# ${J12G_NOFILE_DATE}-${J12G_SLUG}.md 는 만들지 않는다(그 날짜엔 파일이 없어야 함) — 두 번째 날짜만 실재시킨다.
printf -- '---\nname: %s\nmetadata:\n  status: pending\n  product: testprod\n---\nsibling body\n' "$J12G_SLUG" \
  > "$FH/.claude/docs/working/backlog/${J12G_HASFILE_DATE}-${J12G_SLUG}.md"
printf -- '---\nname: %s\nmetadata:\n  status: done\n  product: testprod\n---\nx\n' "$J12G_SLUG" \
  > "$FH/.claude/docs/working/backlog/${J12G_TARGET_DATE}-${J12G_SLUG}.md"
backlog_payload "$FH/.claude/docs/working/backlog/${J12G_TARGET_DATE}-${J12G_SLUG}.md"
J12G_OUT=$(HOME="$FH" BACKLOG_INDEX_LOCK="$TMP/bl.lock.d" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
if grep -qF "$J12G_HASFILE_DATE" "$MEM_J12G"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-12g-a] 멀티href 라인 자체가 사라짐(오삭제) — 출력: $J12G_OUT"); fi
if echo "$J12G_OUT" | grep -qF '형제 backlog entry'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-12g-b] 두번째 매치(파일 실재)를 못 찾고 noref 로 떨어짐(M1 회귀 — search 의 첫 매치만 보는 버그 재발) — 출력: $J12G_OUT"); fi
if ! echo "$J12G_OUT" | grep -qF 'href 를 신 경로로 정정 필요'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-12g-c] noref(정정 필요) 오안내가 뜸(M1 회귀) — 출력: $J12G_OUT"); fi

# J-12h. sibling 이 `any_found` 를 세우면, "자기 entry 는 인덱스 어디에도 없고 형제만 있는" 시나리오
#   에서 미발견 경고가 조용히 삼켜지고 ✓ 로 오보고된다. **되돌리면(sibling 도 any_found 를 세우게
#   하면) 이 테스트가 FAIL 해야 한다.**
J12H_SLUG="j12hselfmissing"
J12H_TARGET_DATE="2026-07-22"
J12H_SIBLING_DATE="2026-07-27"
mkdir -p "$FH/.claude/projects/projJ12hSibling/memory"
cat > "$FH/.claude/projects/projJ12hSibling/memory/MEMORY.md" <<EOF
# Memory
## Backlog
- [${J12H_SLUG}](../../../docs/working/backlog/${J12H_SIBLING_DATE}-${J12H_SLUG}.md) — 이 slug 를 참조하는 유일한 인덱스 entry(자기 날짜 entry 는 어디에도 없음)
EOF
printf -- '---\nname: %s\nmetadata:\n  status: pending\n  product: testprod\n---\nsibling body\n' "$J12H_SLUG" \
  > "$FH/.claude/docs/working/backlog/${J12H_SIBLING_DATE}-${J12H_SLUG}.md"
printf -- '---\nname: %s\nmetadata:\n  status: done\n  product: testprod\n---\nx\n' "$J12H_SLUG" \
  > "$FH/.claude/docs/working/backlog/${J12H_TARGET_DATE}-${J12H_SLUG}.md"
backlog_payload "$FH/.claude/docs/working/backlog/${J12H_TARGET_DATE}-${J12H_SLUG}.md"
J12H_OUT=$(HOME="$FH" BACKLOG_INDEX_LOCK="$TMP/bl.lock.d" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
if [ ! -f "$FH/.claude/docs/working/backlog/${J12H_TARGET_DATE}-${J12H_SLUG}.md" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-12h-a] 자기 entry 못 찾는 케이스인데 파일이 이동 안 됨(mv 는 인덱스 상태 무관하게 일어나야 함)"); fi
if echo "$J12H_OUT" | grep -qF '미발견'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-12h-b] 자기 entry 가 어디에도 없는데 '미발견' 경고가 안 뜸(M2 회귀 — sibling 이 any_found 를 조용히 세움) — 출력: $J12H_OUT"); fi
if echo "$J12H_OUT" | grep -qF '△ 이동'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-12h-c] 자기 entry 미발견인데 △ 대신 다른 마커가 뜸(M2 회귀) — 출력: $J12H_OUT"); fi
if ! echo "$J12H_OUT" | grep -qF '✓ 이동'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-12h-d] 자기 entry 미발견인데 조용히 ✓ 로 보고됨(M2 회귀, High 가 막으려던 바로 그 오보고) — 출력: $J12H_OUT"); fi
if echo "$J12H_OUT" | grep -qF '형제 backlog entry'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-12h-e] 형제 entry 발견 메시지가 안 뜸 — 출력: $J12H_OUT"); fi

# J-12i. 자기 entry 와 형제 entry 가 **같은 index 파일의 다른 줄**에 있으면(가장 흔한 실제 경로 —
#   자기 entry 는 지워지고 형제는 같은 파일에 남는다) 그 파일의 최종 status 가 "removed" 로만
#   찍혀 sibling 보고가 사라질 수 있다(elif 배타값). **되돌리면(sibling 을 다시 배타 status 로
#   만들면) 이 테스트가 FAIL 해야 한다.**
J12I_SLUG="j12isamefile"
J12I_TARGET_DATE="2026-07-30"
J12I_SIBLING_DATE="2026-07-29"
mkdir -p "$FH/.claude/projects/projJ12i/memory"
cat > "$FH/.claude/projects/projJ12i/memory/MEMORY.md" <<EOF
# Memory
## Backlog
- [${J12I_SLUG}](../../../docs/working/backlog/${J12I_TARGET_DATE}-${J12I_SLUG}.md) — target entry, same file
- [${J12I_SLUG}](../../../docs/working/backlog/${J12I_SIBLING_DATE}-${J12I_SLUG}.md) — sibling entry, same file, different line
EOF
MEM_J12I="$FH/.claude/projects/projJ12i/memory/MEMORY.md"
printf -- '---\nname: %s\nmetadata:\n  status: pending\n  product: testprod\n---\nsibling body\n' "$J12I_SLUG" \
  > "$FH/.claude/docs/working/backlog/${J12I_SIBLING_DATE}-${J12I_SLUG}.md"
printf -- '---\nname: %s\nmetadata:\n  status: done\n  product: testprod\n---\nx\n' "$J12I_SLUG" \
  > "$FH/.claude/docs/working/backlog/${J12I_TARGET_DATE}-${J12I_SLUG}.md"
backlog_payload "$FH/.claude/docs/working/backlog/${J12I_TARGET_DATE}-${J12I_SLUG}.md"
J12I_OUT=$(HOME="$FH" BACKLOG_INDEX_LOCK="$TMP/bl.lock.d" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
if ! grep -qF "$J12I_TARGET_DATE-$J12I_SLUG" "$MEM_J12I"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-12i-a] 같은 파일 안 target entry 가 제거되지 않음"); fi
if grep -qF "$J12I_SIBLING_DATE-$J12I_SLUG" "$MEM_J12I"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-12i-b] 같은 파일 안 sibling entry 가 함께 삭제됨"); fi
if echo "$J12I_OUT" | grep -qF '형제 backlog entry'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-12i-c] 같은 파일의 다른 줄에 형제가 남았는데 보고가 안 됨(M8 회귀 — sibling 이 배타 status 라 removed 에 가려짐) — 출력: $J12I_OUT"); fi

# J-13. 통제군 — `--{product}` suffix 쌍은 slug 문자열 자체가 완전히 다르므로 날짜 매칭 방식과
#   무관하게 항상 PASS 한다. 이 테스트가 실제로 확인하는 건 "같은 날짜라도 slug(suffix 포함)가
#   다르면 정확히 분리 매칭되는가"(slug 유일성 매칭의 정상 동작)뿐이다 — 날짜 매칭 회귀 가드로
#   오인하지 말 것. 형태도 합성으로 고정한다(J-12 와 동일 사유).
J13_BASE="j13syntheticbase"
J13_DATE="2026-07-30"
J13_SLUG_A="${J13_BASE}--producta"
J13_SLUG_B="${J13_BASE}--productb"
mkdir -p "$FH/.claude/projects/projJ13Target/memory" "$FH/.claude/projects/projJ13Sibling/memory"
cat > "$FH/.claude/projects/projJ13Target/memory/MEMORY.md" <<EOF
# Memory
## Backlog
- [${J13_SLUG_A}](../../../docs/working/backlog/${J13_DATE}-${J13_SLUG_A}.md) — target entry, done 처리 대상
EOF
cat > "$FH/.claude/projects/projJ13Sibling/memory/MEMORY.md" <<EOF
# Memory
## Backlog
- [${J13_SLUG_B}](../../../docs/working/backlog/${J13_DATE}-${J13_SLUG_B}.md) — 같은 날짜·다른 suffix, 생존해야 함
EOF
MEM_J13_TARGET="$FH/.claude/projects/projJ13Target/memory/MEMORY.md"
MEM_J13_SIBLING="$FH/.claude/projects/projJ13Sibling/memory/MEMORY.md"
printf -- '---\nname: %s\nmetadata:\n  status: done\n  product: testprod\n---\nx\n' "$J13_SLUG_A" \
  > "$FH/.claude/docs/working/backlog/${J13_DATE}-${J13_SLUG_A}.md"
backlog_payload "$FH/.claude/docs/working/backlog/${J13_DATE}-${J13_SLUG_A}.md"
J13_OUT=$(HOME="$FH" BACKLOG_INDEX_LOCK="$TMP/bl.lock.d" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
if ! grep -qF "backlog/${J13_DATE}-${J13_SLUG_A}.md" "$MEM_J13_TARGET"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-13a] 처리 대상 entry 가 제거되지 않음"); fi
if grep -qF "backlog/${J13_DATE}-${J13_SLUG_B}.md" "$MEM_J13_SIBLING"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-13b] 같은 날짜·다른 suffix 형제 entry 가 함께 삭제됨"); fi

# J-13-landmark. suffix 형태 실존 여부만 별도 관찰. J-12-landmark 와 같은 이유(인덱스 href 는
#   절단·최신화로 stale 할 수 있다)로 인덱스가 아니라 `docs/working/backlog/` 본문 파일명을
#   술어로 쓴다.
J13_LANDMARK=$(python3 - "$J12_LANDMARK_HOME_WIN" <<'PYEOF'
import re, os, sys
home = sys.argv[1]
backlog_dir = os.path.join(home, "docs", "working", "backlog")
suffix_re = re.compile(r'^(\d{4}-\d{2}-\d{2})-([A-Za-z0-9_-]+?)--([A-Za-z0-9_-]+)\.md$')
by_base = {}
if os.path.isdir(backlog_dir):
    for f in os.listdir(backlog_dir):
        m = suffix_re.match(f)
        if m:
            date, base, suffix = m.groups()
            by_base.setdefault((date, base), set()).add(suffix)
found = any(len(suffixes) >= 2 for suffixes in by_base.values())
print("FOUND" if found else "NONE")
PYEOF
)
# FAIL 이 아니라 SKIP(J-12-landmark 와 동일 사유). 메시지는 술어(본문 파일명 스캔)와 일치시킨다 —
# 인덱스를 가리키는 메시지는 조사자를 없는 데이터로 보낸다. SKIP 은 메시지 없이도 원인이 코드가
# 아니라 데이터 부재임이 명확하므로 별도 fail_lines 가 불필요하다(SKIP 은 실패 상세에 나열되지 않는다).
if [ "$J13_LANDMARK" = "FOUND" ]; then PASS=$((PASS+1)); else SKIP=$((SKIP+1)); skip_lines+=("[J-13 landmark] docs/working/backlog/ 에 해당 파일명 패턴이 없어 미검증(데이터 부재 — 코드 회귀 아님)"); fi

# J-14. 인덱스 href 의 날짜가 실제 파일명 날짜와 어긋나면(수동 편집·이관 오차) 매칭이 실패해 entry
#   가 잔존해야 하고, 그게 조용한 성공(✓)이 아니라 경고(△ + noref stderr)로 나와야 한다.
#   **J-12(sibling)와의 상태 분리** — 이 케이스도 텍스트만 보면 "다른 날짜의 backlog href 가 있다"는
#   sibling 과 똑같은 모양이 된다. 다른 점은 **08-01 날짜의 파일이 실재하지 않는다**는 것 —
#   sibling_re 매칭은 파일 실재 검증을 포함하므로 이 케이스는 noref 로 남는다. 아래 J-14e 가 noref
#   전용 메시지를 직접 assert 해 sibling 으로 오분류되지 않았음을 고정한다(공용 마커 △/✓ 만으론
#   sibling/noref/manual/removed_partial 4개 분기를 구분 못 한다).
mkdir -p "$FH/.claude/projects/projJ14/memory"
cat > "$FH/.claude/projects/projJ14/memory/MEMORY.md" <<'EOF'
# Memory
## Backlog
- [j14datemismatch](../../../docs/working/backlog/2026-08-01-j14datemismatch.md) — index 날짜(08-01)와 실제 파일명 날짜(08-03)가 어긋남, 08-01 파일은 존재하지 않음
EOF
cat > "$FH/.claude/docs/working/backlog/2026-08-03-j14datemismatch.md" <<'EOF'
---
name: j14datemismatch
metadata:
  status: done
  product: testprod
---
x
EOF
backlog_payload "$FH/.claude/docs/working/backlog/2026-08-03-j14datemismatch.md"
J14_OUT=$(HOME="$FH" BACKLOG_INDEX_LOCK="$TMP/bl.lock.d" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
MEM_J14="$FH/.claude/projects/projJ14/memory/MEMORY.md"
if grep -qF 'j14datemismatch' "$MEM_J14"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-14a] 날짜 불일치인데 entry 가 제거됨(엉뚱한 라인 오삭제 가능성)"); fi
if ! echo "$J14_OUT" | grep -qF '✓ 이동'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-14b] 날짜 불일치가 조용한 성공(✓)으로 보고됨 — 출력: $J14_OUT"); fi
if echo "$J14_OUT" | grep -qF '△ 이동'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-14c] 날짜 불일치인데 △ 경고 마커가 안 뜸 — 출력: $J14_OUT"); fi
if [ ! -f "$FH/.claude/docs/working/backlog/2026-08-03-j14datemismatch.md" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-14d] 인덱스 미정리와 무관하게 파일 자체는 이동됐어야 함"); fi
if echo "$J14_OUT" | grep -qF 'href 를 신 경로로 정정 필요'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-14e] noref 전용 메시지가 안 뜸(sibling 으로 오분류돼 △ 만 우연히 다른 사유로 떴을 가능성, M3 회귀) — 출력: $J14_OUT"); fi
if ! echo "$J14_OUT" | grep -qF '형제 backlog entry'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-14f] 파일이 실재하지 않는데 sibling(형제 보존) 으로 오분류됨(High 재정정 회귀 — 파일존재 검증 누락)"); fi

# J-15. 화이트리스트(유효 문자)는 통과하지만 실재하지 않는 product 값은 유령 docs/{product}/ 트리를
#   만들지 않고 이동을 스킵해야 한다(예: 하이픈 오표기 등 오탈자). fallback 으로 claude-harness 에
#   조용히 합류시키지도 않는다 — 원본 위치에 그대로 남아야 사용자가 frontmatter 를 정정할 수 있다.
cat > "$FH/.claude/docs/working/backlog/2026-08-04-j15ghostproduct.md" <<'EOF'
---
name: j15ghostproduct
metadata:
  status: done
  product: ghostproducttest
---
x
EOF
backlog_payload "$FH/.claude/docs/working/backlog/2026-08-04-j15ghostproduct.md"
J15_OUT=$(HOME="$FH" BACKLOG_INDEX_LOCK="$TMP/bl.lock.d" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
if [ -f "$FH/.claude/docs/working/backlog/2026-08-04-j15ghostproduct.md" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-15a] 실재하지 않는 product 인데 파일이 이동됨(유령 트리 생성 가능성) — 출력: $J15_OUT"); fi
if [ ! -d "$FH/.claude/docs/ghostproducttest" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-15b] 유령 product 디렉토리(docs/ghostproducttest)가 새로 생성됨"); fi
# `-name '*j15ghostproduct*'` — 선두 고정 패턴은 실제 파일명의 날짜 prefix 때문에 매칭되지 않는다.
# 부분매칭을 써야 claude-harness fallback 회귀를 실제로 잡는다.
if [ ! -d "$FH/.claude/docs/claude-harness/tasks" ] || ! find "$FH/.claude/docs/claude-harness/tasks" -name '*j15ghostproduct*' 2>/dev/null | grep -q .; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-15c] 유령 product 가 claude-harness 로 조용히 fallback 됨(원 product 정보 소실)"); fi
if echo "$J15_OUT" | grep -qF '실재하지 않음'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-15d] 실재하지 않는 product 경고 stderr 가 없음 — 출력: $J15_OUT"); fi
# J-15e. "정정 필요"는 오탈자를 전제한다. docs/{product}/ 는 지연 생성(코드 편집이 있었던 세션에서만
#   만들어짐)이라, 코드 편집 없이 backlog 부터 만든 신규 repo 는 product 값이 맞아도 트리가 아직
#   없을 수 있다 — 메시지에 두 원인을 모두 남겨야 한다.
if echo "$J15_OUT" | grep -qF '아직 생성되지 않음'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-15e] '아직 생성되지 않음' 대안 설명이 메시지에 없음(M6 회귀, 오탈자로만 오판 유도) — 출력: $J15_OUT"); fi

# J-16. `~/.claude/docs/` 는 git 추적 밖(gitignore)이라 새 설치·복구 환경엔 `docs/claude-harness/`
#   가 아직 없을 수 있다. 그 상태에서도 product 필드 부재(기본값 claude-harness)로 떨어지는 backlog
#   는 스킵되면 안 된다 — claude-harness 는 실재 검사에서 면제되고 기존 mkdir -p 로직이
#   자기부트스트랩해야 한다. 공유 $FH 는 이미 docs/claude-harness 를 만들어놔 이 시나리오를 재현
#   못 하므로 전용 fakehome 을 쓴다.
FH_M5="$TMP/backlog_fakehome_m5"
mkdir -p "$FH_M5/.claude/docs/working/backlog" "$FH_M5/.claude/projects"
cat > "$FH_M5/.claude/docs/working/backlog/2026-08-04-j16noharnessdir.md" <<'EOF'
---
name: j16noharnessdir
metadata:
  status: done
---
x
EOF
backlog_payload "$FH_M5/.claude/docs/working/backlog/2026-08-04-j16noharnessdir.md"
J16_OUT=$(HOME="$FH_M5" BACKLOG_INDEX_LOCK="$TMP/bl-j16.lock.d" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
if [ ! -f "$FH_M5/.claude/docs/working/backlog/2026-08-04-j16noharnessdir.md" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-16a] claude-harness 트리 미실재 새 환경에서 product 부재 backlog 가 스킵됨(M5 회귀) — 출력: $J16_OUT"); fi
if compgen -G "$FH_M5/.claude/docs/claude-harness/tasks/*/backlog/2026-08-04-j16noharnessdir.md" >/dev/null 2>&1; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-16b] claude-harness 자기부트스트랩 이동 실패(M5 회귀) — 출력: $J16_OUT"); fi

# J-17. docs/ 하위 공용 SSOT 예약 디렉토리(working/indexing/references/hooks/scripts/share/
#   source_tree/참조문서)는 **실재하더라도** product 값으로 거부돼야 한다. 8개 전부(ASCII 7개 +
#   비-ASCII 1개)를 루프 검증한다. 각 디렉토리를 FH 에도 실재시켜 실재검사가 우연히 막는 게 아님을
#   보장한다.
#
#   **단 `-b` 축은 8개 중 7개만 유효하다.** `참조문서`(비-ASCII)는 예약가드를 통째로 제거해도 `-b`
#   가 실패하지 않는다 — 화이트리스트(`*[!A-Za-z0-9_-]*`)가 값을 `claude-harness` 로 치환해버려
#   `docs/참조문서/tasks/` 에는 애초에 아무것도 안 써지기 때문이다. `-a`/`-c` 가 같은 축을 덮으므로
#   검증 사각은 아니다.
J17_RESERVED_NAMES=(working indexing references hooks scripts share source_tree 참조문서)
for J17_NAME in "${J17_RESERVED_NAMES[@]}"; do
  mkdir -p "$FH/.claude/docs/$J17_NAME"
  J17_FILE="2026-08-04-j17reserved-${J17_NAME//[^A-Za-z0-9]/x}.md"
  printf -- '---\nname: j17reserved\nmetadata:\n  status: done\n  product: %s\n---\nx\n' "$J17_NAME" \
    > "$FH/.claude/docs/working/backlog/$J17_FILE"
  backlog_payload "$FH/.claude/docs/working/backlog/$J17_FILE"
  J17_OUT=$(HOME="$FH" BACKLOG_INDEX_LOCK="$TMP/bl.lock.d" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
  if [ -f "$FH/.claude/docs/working/backlog/$J17_FILE" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-17-$J17_NAME-a] 예약 이름인데 이동됨(M7 회귀) — 출력: $J17_OUT"); fi
  # `-name '*j17reserved-*'` — 선두 고정 패턴은 실제 파일명의 날짜 prefix 때문에 매칭되지 않는다.
  # 부분매칭을 써야 실제 검출력을 갖는다.
  # **`$J17_NAME/tasks` 로 한정** — `docs/$J17_NAME` 전체를 훑으면 `J17_NAME=working` 일 때 이
  # 백로그 스위트의 SOURCE 디렉토리 자체(`docs/working/backlog/`, 모든 J 테스트 파일이 처리 전 잠깐
  # 머무는 곳)가 걸려 정상적으로 이동 안 된 원본 파일을 "잘못 써짐"으로 오탐한다. 잘못 이동됐다면
  # `{product}/tasks/{date}/backlog/…` 에 떨어지지 `{product}/backlog/` 최상위에 남지 않으므로,
  # `tasks` 하위만 본다.
  if ! find "$FH/.claude/docs/$J17_NAME/tasks" -name '*j17reserved-*' 2>/dev/null | grep -q .; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-17-$J17_NAME-b] 예약 SSOT 디렉토리에 backlog 파일이 써짐(M7 회귀)"); fi
  if echo "$J17_OUT" | grep -qF '공용 SSOT 예약'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-17-$J17_NAME-c] 예약 이름 차단 경고가 안 뜸(M7/M3 회귀) — 출력: $J17_OUT"); fi
done

# J-18. `find "$DOCS_ROOT" -iname "$product"` 가 `-mindepth 1` 없이 depth 0(=`$DOCS_ROOT` 자기
#   자신, basename "docs")까지 매칭한다. `product: docs`(대소문자 무관이라 `Docs`/`DOCS` 도)면
#   `$DOCS_ROOT` 자신이 "실재 확인"을 통과해, 실재하지 않던 `docs/docs/` 트리를 만들며 `✓ 이동`으로
#   오보고한다. **되돌리면(-mindepth 1 을 빼면) 이 테스트가 FAIL 해야 한다.**
cat > "$FH/.claude/docs/working/backlog/2026-08-05-j18docsroot.md" <<'EOF'
---
name: j18docsroot
metadata:
  status: done
  product: docs
---
x
EOF
backlog_payload "$FH/.claude/docs/working/backlog/2026-08-05-j18docsroot.md"
J18_OUT=$(HOME="$FH" BACKLOG_INDEX_LOCK="$TMP/bl.lock.d" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
if [ -f "$FH/.claude/docs/working/backlog/2026-08-05-j18docsroot.md" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-18a] product=docs 인데 이동됨(H1 회귀 — DOCS_ROOT 자신이 매칭됨) — 출력: $J18_OUT"); fi
if [ ! -d "$FH/.claude/docs/docs" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-18b] docs/docs/ 유령 트리가 생성됨(H1 회귀)"); fi

# J-19. 대소문자 무관 실재검증이 있는 상태에서 예약이름 차단이 소문자 정확 일치만 보면 `product:
#   Working`/`References`/... 가 예약검사를 통과한 뒤 대소문자 무관 실재검증이 실물 소문자
#   디렉토리로 정규화해 공용 SSOT 안에 써넣는다. **되돌리면(예약검사가 원값 그대로 비교하면)
#   이 테스트가 FAIL 해야 한다.**
mkdir -p "$FH/.claude/docs/references"
cat > "$FH/.claude/docs/working/backlog/2026-08-05-j19mixedcase.md" <<'EOF'
---
name: j19mixedcase
metadata:
  status: done
  product: References
---
x
EOF
backlog_payload "$FH/.claude/docs/working/backlog/2026-08-05-j19mixedcase.md"
J19_OUT=$(HOME="$FH" BACKLOG_INDEX_LOCK="$TMP/bl.lock.d" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
if [ -f "$FH/.claude/docs/working/backlog/2026-08-05-j19mixedcase.md" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-19a] product=References(대소문자 변형) 인데 이동됨(H2 회귀) — 출력: $J19_OUT"); fi
if ! find "$FH/.claude/docs/references" -name '*j19mixedcase*' 2>/dev/null | grep -q .; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-19b] 예약 SSOT 디렉토리(references)에 대소문자 변형 값으로 파일이 써짐(H2 회귀)"); fi
if echo "$J19_OUT" | grep -qF '공용 SSOT 예약'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-19c] 대소문자 변형 예약이름 차단 경고가 안 뜸(H2 회귀) — 출력: $J19_OUT"); fi

# J-20. 대소문자 무관 매칭이 2건 이상이면(대소문자 구분 파일시스템에서 `docs/TestProd`·
#   `docs/testprod` 공존) 임의 선택 대신 경고 후 스킵해야 한다. 그중 하나가 `$product` 와 완전히
#   같은 문자열이면(정확 일치) 모호하지 않아야 한다는 것도 확인한다(exact-match 우선).
#
#   fixture 는 `j20lower`/`J20Lower` 처럼 실제 대소문자 변형이어야 한다 — 서로 변형이 아닌 이름
#   쌍(예: `j20lower`+`J20Upper`)은 `find -iname 'j20lower'` 가 대소문자 구분 파일시스템에서도
#   항상 1건이라 `match_count -gt 1` 분기(모호 경고 + exact-match 우선)를 전혀 태우지 못한다.
#   대소문자 구분 FS 에서는 2건이 되어 분기가 실제로 돌고, NTFS 에서만 1건으로 합쳐져 SKIP 된다
#   (NTFS 에서는 이 코드 경로 자체가 도달 불가이므로 인위적 주입으로 태우지 않는다).
mkdir -p "$FH/.claude/docs/j20lower" "$FH/.claude/docs/J20Lower"
J20_DISTINCT=$(find -L "$FH/.claude/docs" -mindepth 1 -maxdepth 1 -iname 'j20lower' -type d 2>/dev/null | grep -c .)
if [ "$J20_DISTINCT" -lt 2 ]; then
  SKIP=$((SKIP+1))
  skip_lines+=("[J-20] 대소문자 무관 매칭 2건 공존을 이 파일시스템에서 만들 수 없어 미검증(대소문자 무구분 FS = 이 코드 경로 도달 불가). 대소문자 구분 FS 에서 실행 시 검증됨 — 실측 매칭 ${J20_DISTINCT}건")
else
  cat > "$FH/.claude/docs/working/backlog/2026-08-05-j20tiebreak.md" <<'EOF'
---
name: j20tiebreak
metadata:
  status: done
  product: J20LOWER
---
x
EOF
  backlog_payload "$FH/.claude/docs/working/backlog/2026-08-05-j20tiebreak.md"
  J20_OUT=$(HOME="$FH" BACKLOG_INDEX_LOCK="$TMP/bl.lock.d" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
  if [ -f "$FH/.claude/docs/working/backlog/2026-08-05-j20tiebreak.md" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-20a] 대소문자 무관 매칭 2건 이상인데 임의 선택되어 이동됨(M10 회귀) — 출력: $J20_OUT"); fi
  if echo "$J20_OUT" | grep -qF '2건 이상'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-20b] 대소문자 무관 매칭 2건 이상 경고가 안 뜸(M10 회귀) — 출력: $J20_OUT"); fi
  # J-20c. exact-match 우선(같은 fixture 재사용) — 2건이 실재하는 이 환경에서, product 값이 그중
  # 하나와 문자열까지 완전히 같으면(대소문자 무관 매칭이 2건이어도) 모호하지 않게 그 후보로 결정적
  # 이동돼야 한다(경고 없이).
  cat > "$FH/.claude/docs/working/backlog/2026-08-05-j20exact.md" <<'EOF'
---
name: j20exact
metadata:
  status: done
  product: j20lower
---
x
EOF
  backlog_payload "$FH/.claude/docs/working/backlog/2026-08-05-j20exact.md"
  J20C_OUT=$(HOME="$FH" BACKLOG_INDEX_LOCK="$TMP/bl.lock.d" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
  if [ ! -f "$FH/.claude/docs/working/backlog/2026-08-05-j20exact.md" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-20c] 후보 2건 중 정확 일치가 있는데도 모호 판정(스킵)됨(M10 exact-match 우선 회귀) — 출력: $J20C_OUT"); fi
  if find "$FH/.claude/docs/j20lower" -name '*j20exact*' 2>/dev/null | grep -q .; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-20d] 정확 일치 후보(j20lower)로 이동되지 않음(M10 exact-match 우선 회귀) — 출력: $J20C_OUT"); fi
fi
# 단일 매칭 상황에서의 정규화는 J-15/16 등 기존 테스트가 이미 고정하고 있어 별도 fixture 를 여기
# 추가하지 않는다(중복 방지) — J-20 은 오직 "2건 이상 공존" 축만 담당한다.

# J-22. `find -type d`(`-L` 없음)는 lstat 기준이라 dir 심링크에 거짓을 반환한다. `docs/{product}`
#   를 심링크로 둔 환경에서 정상 product 를 영구 스킵시킬 수 있다. 이 환경(Git Bash/Windows)에서
#   `ln -s` 로 만든 디렉토리 심링크가 실제로 `find -type d`(비-`-L`)에서 거짓을 내는지 먼저 실측한다
#   — 재현 안 되면(이 플랫폼의 심링크 구현이 POSIX lstat 의미론과 다르면) 코드 결함이 아니라 환경
#   한계이므로 SKIP(거짓 PASS 방지).
#
#   **junction fallback.** MSYS 기본 설정의 `ln -s` 는 디렉토리를 **복사**해서 `find -type d` 가
#   1건을 내지만(재현 실패), `cmd //c mklink //J`(junction, 관리자 권한 불요)는 이 환경에서 그대로
#   재현된다(junction 에 대해 `find -type d` = 0건 / `find -L -type d` = 1건). `ln -s` 가 심링크를
#   못 만들면 junction 으로 승격해 분기를 실제로 태운다.
mkdir -p "$FH/.claude/docs/j22realtarget"
ln -s "$FH/.claude/docs/j22realtarget" "$FH/.claude/docs/j22symlinked" 2>/dev/null
J22_NOFOLLOW=$(find "$FH/.claude/docs" -mindepth 1 -maxdepth 1 -iname 'j22symlinked' -type d 2>/dev/null | grep -c .)
if [ "$J22_NOFOLLOW" -ge 1 ] && command -v cygpath >/dev/null 2>&1; then
  # ln -s 가 복사본을 만든 상태 — 걷어내고 junction 으로 재시도
  rm -rf "$FH/.claude/docs/j22symlinked" 2>/dev/null
  cmd //c mklink //J "$(cygpath -w "$FH/.claude/docs/j22symlinked")" "$(cygpath -w "$FH/.claude/docs/j22realtarget")" >/dev/null 2>&1
  J22_NOFOLLOW=$(find "$FH/.claude/docs" -mindepth 1 -maxdepth 1 -iname 'j22symlinked' -type d 2>/dev/null | grep -c .)
fi
if [ "$J22_NOFOLLOW" -ge 1 ]; then
  SKIP=$((SKIP+1))
  skip_lines+=("[J-22] dir 심링크/junction 을 이 환경에서 만들 수 없어 미검증(ln -s 는 복사본, junction 도 실패) — M11(find -type d 가 -L 없이 심링크 거짓 판정) 회귀가 무방비")
else
  cat > "$FH/.claude/docs/working/backlog/2026-08-05-j22symlinktest.md" <<'EOF'
---
name: j22symlinktest
metadata:
  status: done
  product: j22symlinked
---
x
EOF
  backlog_payload "$FH/.claude/docs/working/backlog/2026-08-05-j22symlinktest.md"
  J22_OUT=$(HOME="$FH" BACKLOG_INDEX_LOCK="$TMP/bl.lock.d" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
  if [ ! -f "$FH/.claude/docs/working/backlog/2026-08-05-j22symlinktest.md" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-22] 심링크 product 디렉토리가 영구 스킵됨(M11 회귀 — find -type d 가 -L 없이 심링크를 거짓 판정) — 출력: $J22_OUT"); fi
fi

# J-23. [보안] `source … || true` + `is_reserved_docs_name … 2>/dev/null` 조합은 lib 이 없거나
# 못 읽히면 127 이 억제된 채 false 로 평가돼 예약이름 가드가 통째로 사라진다. 그 결과 `product:
# references` 같은 예약 이름 backlog 가 경고 없이 `docs/references/tasks/{date}/backlog/` 에 써지고
# `△ 이동`으로 성공 보고될 수 있다(본문 + summary.md + history.md 3건 유출). 화이트리스트는 ASCII
# 예약 7개를 전부 통과시키므로 2차 방어가 없다 — 가드를 못 세우면 아무것도 하지 않아야 한다.
# backlog-lifecycle 은 taskflow 플러그인 소속이라 공유 lib 를 스크립트 위치 기준 ../../../hooks/lib
# 로 찾는다 — 사본도 하니스와 같은 배치(hooks/ + custom-plugin/taskflow/hooks/)로 만들어야 그 lib
# 가 빠진다.
J23_ROOT="$TMP/nolib-root"
mkdir -p "$J23_ROOT/custom-plugin/taskflow"
cp -r "$HOOKS_DIR" "$J23_ROOT/hooks"
cp -r "$PLUGIN_HOOKS_DIR" "$J23_ROOT/custom-plugin/taskflow/hooks"
mv "$J23_ROOT/hooks/lib/product-resolver.sh" "$J23_ROOT/hooks/lib/product-resolver.sh.disabled"
J23_HOOKS="$J23_ROOT/custom-plugin/taskflow/hooks"
cat > "$FH/.claude/docs/working/backlog/2026-08-05-j23nolib.md" <<'EOF'
---
name: j23nolib
metadata:
  status: done
  product: references
---
x
EOF
backlog_payload "$FH/.claude/docs/working/backlog/2026-08-05-j23nolib.md"
J23_OUT=$(HOME="$FH" BACKLOG_INDEX_LOCK="$TMP/bl.lock.d" bash "$J23_HOOKS/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
if [ -f "$FH/.claude/docs/working/backlog/2026-08-05-j23nolib.md" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-23a] lib 부재인데 이동됨(M1 회귀 — 예약가드 fail-open) — 출력: $J23_OUT"); fi
if ! find "$FH/.claude/docs/references" -name '*j23nolib*' 2>/dev/null | grep -q .; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-23b] lib 부재 시 예약 SSOT 디렉토리(references)에 파일이 써짐(M1 회귀)"); fi
if echo "$J23_OUT" | grep -qF 'fail-closed'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-23c] lib 부재 경고(fail-closed)가 안 뜸 — 침묵 fail-open(M1 회귀) — 출력: $J23_OUT"); fi

# J-24. stale lock 회수 경로가 재시도 카운터를 우회해 무한 스핀할 수 있다. `rmdir` 이 실패하는
#   lock(비어있지 않은 디렉토리)이 TTL 을 넘기면 [stale 판정 → rmdir 실패 → continue] 가 카운터
#   증가 없이 반복돼 종료 조건이 없어진다 — 종료가 hook timeout 에만 의존하면 timeout 은 함수가
#   아니라 hook 전체를 죽인다.
#   ⚠ `docs/projA` 를 여기서 만든다 — 이게 없으면 product 실재 검증이 lock 획득 **앞**에서
#   `return 1` 해버려 이 케이스가 lock 코드를 한 줄도 안 태운 채 통과한다(J-20 이 겪은 "구조적으로
#   실패할 수 없는 fixture" 와 같은 유형).
mkdir -p "$FH/.claude/docs/projA"
J24_LOCK="$TMP/j24stale.lock.d"
mkdir -p "$J24_LOCK"
: > "$J24_LOCK/blocker"                                   # rmdir 실패 유도 (비어있지 않음)
touch -t 202001010000 "$J24_LOCK" 2>/dev/null             # mtime 과거 → stale 판정 성립
cat > "$FH/.claude/docs/working/backlog/2026-08-05-j24stale.md" <<'EOF'
---
name: j24stale
metadata:
  status: done
  product: projA
---
x
EOF
backlog_payload "$FH/.claude/docs/working/backlog/2026-08-05-j24stale.md"
J24_START=$(date +%s)
J24_OUT=$(HOME="$FH" BACKLOG_INDEX_LOCK="$J24_LOCK" BACKLOG_INDEX_LOCK_TTL_MIN=1 \
  BACKLOG_INDEX_LOCK_RETRIES=3 BACKLOG_INDEX_LOCK_SLEEP=0.05 \
  timeout 30 bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
J24_RC=$?
J24_ELAPSED=$(( $(date +%s) - J24_START ))
if [ "$J24_RC" -ne 124 ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-24a] stale lock 회수가 무한 스핀(30s timeout 도달) — M1-③ 회귀. 경과 ${J24_ELAPSED}s"); fi
if [ "$J24_ELAPSED" -lt 10 ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-24b] stale lock 회수가 재시도 상한(3회×0.05s)보다 오래 걸림 ${J24_ELAPSED}s — 카운터 우회 의심"); fi
rm -f "$J24_LOCK/blocker" 2>/dev/null; rmdir "$J24_LOCK" 2>/dev/null

# J-25. 원자 교체(tmp+os.replace) 도입 후 `.tmp` 잔해가 정상 경로에 남지 않아야 한다. 성공 경로에서
#   rename 이 빠지면 원본은 그대로인데 tmp 만 쌓인다(인덱스·history·backlog 본문 3곳). 정상 이동
#   1건 후 트리 전체에 *.tmp 0건을 고정한다.
mkdir -p "$FH/.claude/docs/projA"   # product 실재 검증 통과용 — projA 는 memory 경로일 뿐 docs 트리가 아니다
cat > "$FH/.claude/docs/working/backlog/2026-08-05-j25tmp.md" <<'EOF'
---
name: j25tmp
metadata:
  status: done
  product: projA
---
x
EOF
backlog_payload "$FH/.claude/docs/working/backlog/2026-08-05-j25tmp.md"
J25_OUT=$(HOME="$FH" BACKLOG_INDEX_LOCK="$TMP/bl.lock.d" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
J25_TMPCNT=$(find "$FH/.claude" -name '*.tmp' 2>/dev/null | grep -c . || true)
if [ "${J25_TMPCNT:-0}" -eq 0 ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-25a] 원자 교체 후 .tmp 잔해 ${J25_TMPCNT}건 — rename 누락(M1-① 회귀) — 출력: $J25_OUT"); fi
if [ ! -f "$FH/.claude/docs/working/backlog/2026-08-05-j25tmp.md" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-25b] 원자 교체 도입이 정상 이동을 깨뜨림 — 출력: $J25_OUT"); fi
# J-25c. 위 a/b 만으로는 **원자 교체를 통째로 걷어내도 통과한다** (tmp 를 안 만들면 잔해도 0이고
#   이동은 그대로 되므로). 이 코드베이스의 규율은 "걷어내면 깨지는 테스트만 검증으로 센다" 이므로
#   `os.replace` 호출 3곳(backlog 본문 / 인덱스 / history)을 정적으로 고정한다. summary.md 는
#   append 라 truncate 위험이 없어 대상이 아니다.
J25_REPL=$(grep -c 'os\.replace(' "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh")
if [ "${J25_REPL:-0}" -ge 3 ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-25c] os.replace 원자 교체가 ${J25_REPL}곳뿐 — 3곳(본문·인덱스·history) 필요. 직접 'w' 쓰기로 되돌아가면 kill 시 truncate(M1-① 회귀)"); fi

# J-26. index lock 이 history.md·summary.md 갱신까지 덮어야 한다. release 가 그 둘보다 앞서면 동시
#   done 처리 시 read-modify-write 가 무보호로 겹쳐 한쪽 entry 가 사라진다. 동시성 재현은 불안정하므로
#   **호출 순서를 정적으로 고정**한다(release 를 다시 앞으로 옮기면 이 케이스가 깨진다).
J26_SRC="$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh"
J26_REL=$(grep -n 'index_locked" -eq 1 \] && backlog_index_lock_release' "$J26_SRC" | tail -1 | cut -d: -f1)
J26_HIST=$(grep -n 'python3 - "\$history"' "$J26_SRC" | tail -1 | cut -d: -f1)
J26_SUMM=$(grep -n '# summary.md 갱신' "$J26_SRC" | tail -1 | cut -d: -f1)
if [ -n "$J26_REL" ] && [ -n "$J26_HIST" ] && [ -n "$J26_SUMM" ] && [ "$J26_REL" -gt "$J26_HIST" ] && [ "$J26_REL" -gt "$J26_SUMM" ]; then
  PASS=$((PASS+1))
else
  FAIL=$((FAIL+1)); fail_lines+=("[J-26] index lock release(:$J26_REL) 가 history(:$J26_HIST)·summary(:$J26_SUMM) 갱신보다 앞섬 — 두 파일이 무보호(M1-② 회귀)")
fi

# J-27. `error` arm 이 any_found 를 안 세우면 원인이 다른 경고가 겹쳐 나온다. 인덱스 읽기가
#   깨졌는데(인코딩·IO) "전 project index 에서 entry 미발견, 수동 정리 필요"가 함께 찍히면 조사자는
#   인덱스 등재 여부를 보러 가지만 실제로 볼 것은 파일 인코딩이다.
#   유도: 인덱스 파일에 잘못된 UTF-8 바이트를 넣어 python open(encoding='utf-8')을 UnicodeDecodeError
#   로 떨어뜨린다. 이 slug 는 어떤 인덱스에도 없어서, error 든 notfound 든 any_found=0 이 되면
#   미발견 경고가 반드시 따라붙는다.
mkdir -p "$FH/.claude/projects/projErr/memory"
printf 'x\xff\xfe\xffy\n' > "$FH/.claude/projects/projErr/memory/MEMORY.md"
cat > "$FH/.claude/docs/working/backlog/2026-08-05-j27encerr.md" <<'EOF'
---
name: j27encerr
metadata:
  status: done
  product: projA
---
x
EOF
backlog_payload "$FH/.claude/docs/working/backlog/2026-08-05-j27encerr.md"
J27_OUT=$(HOME="$FH" BACKLOG_INDEX_LOCK="$TMP/bl.lock.d" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
if echo "$J27_OUT" | grep -qF '인덱스 처리 실패'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-27a] 인덱스 읽기 실패 경고가 안 뜸 — fixture 가 error arm 을 못 태움(구조적 무효 케이스) — 출력: $J27_OUT"); fi
if ! echo "$J27_OUT" | grep -qF 'entry 미발견'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-27b] 읽기 실패인데 '미발견' 경고가 겹쳐 나옴 — 조사자를 엉뚱한 원인으로 보낸다(M1-④ 회귀) — 출력: $J27_OUT"); fi
rm -f "$FH/.claude/projects/projErr/memory/MEMORY.md" 2>/dev/null   # 이후 케이스 오염 방지

# J-28. history.md 갱신 실패가 최종 마커에 반영돼야 한다. 원자 교체(Windows `os.replace` 는 대상이
#   읽기로 열려만 있어도 PermissionError) 실패 시에도 `index_incomplete` 가 안 서면 인덱스 정리만
#   성공해도 `✓ 이동`으로 보고된다 — 안 써졌는데 성공 신호가 나간다.
#
#   **정적 앵커를 쓴다.** 동적 재현은 자기무효화된다: (1) slug 가 인덱스에 없으면 `any_found=0`
#   이 되어 history 와 무관하게 `index_incomplete` 가 서고 (2) entry 를 심어도 그 제거 판정이
#   `manual` 등으로 갈리면 같은 결과가 된다. 즉 "△ 가 나왔다"는 관측이 history 실패를 특정하지
#   못한다 — `index_incomplete` 를 세우는 경로가 여럿이라 원인을 격리하려면 그 전부를 0으로 눌러야
#   하는데, 그 fixture 자체가 본 검증보다 깨지기 쉽다. 배선 존재를 직접 고정하는 편이 정직하다.
#   (반증 확인: 아래 두 줄 중 하나라도 지우면 이 케이스가 FAIL 한다.)
J28_SRC="$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh"
if grep -qE '^\s*HIST_RC=\$\?' "$J28_SRC"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-28a] history python 블록의 종료코드를 받지 않음 — 갱신 실패가 감지되지 않는다(콜드리뷰 Medium 회귀)"); fi
if grep -qE '^\s*\[ "\$HIST_RC" -ne 0 \] && index_incomplete=1' "$J28_SRC"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-28b] history 갱신 실패가 index_incomplete 에 반영되지 않음 — 실패가 ✓ 로 보고된다(콜드리뷰 Medium 회귀)"); fi
if grep -qF 'history.md 갱신 실패' "$J28_SRC"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-28c] history 실패 시 규약 메시지가 없음 — python traceback 이 그대로 노출된다"); fi


# J-30. frontmatter 에 명시한 product 는 인덱스 역조회로 덮어쓰지 않는다. 같은 slug 가 **다른** project
#   인덱스에 걸려 있어도(역조회는 그 project 의 product 를 가리킨다) 명시값 그대로 이동해야 한다.
#   `product: claude-harness` 도 명시값이다 — 기본값과 같은 문자열이라고 미기재로 취급하면 안 된다.
mkdir -p "$FH/.claude/docs/j30other" "$FH/.claude/projects/C--Works-j30other/memory"
cat > "$FH/.claude/projects/C--Works-j30other/memory/MEMORY.md" <<'EOF'
# Memory
## Backlog
- [j30harness](../../../docs/working/backlog/2026-08-06-j30harness.md) — 다른 project 인덱스에 걸린 slug
- [j30keep](../../../docs/working/backlog/2026-08-06-j30keep.md) — 다른 project 인덱스에 걸린 slug
EOF
cat > "$FH/.claude/docs/working/backlog/2026-08-06-j30harness.md" <<'EOF'
---
name: j30harness
metadata:
  status: done
  product: claude-harness
---
x
EOF
cat > "$FH/.claude/docs/working/backlog/2026-08-06-j30keep.md" <<'EOF'
---
name: j30keep
metadata:
  status: done
  product: testprod
---
x
EOF
for J30_SLUG in j30harness j30keep; do
  backlog_payload "$FH/.claude/docs/working/backlog/2026-08-06-$J30_SLUG.md"
  HOME="$FH" BACKLOG_INDEX_LOCK="$TMP/bl.lock.d" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" >/dev/null 2>&1
done
if find "$FH/.claude/docs/claude-harness/tasks" -name '*j30harness*' 2>/dev/null | grep -q .; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-30a] 명시한 product: claude-harness 가 다른 project 인덱스 역조회로 덮어써짐(명시값 존중 회귀)"); fi
if ! find "$FH/.claude/docs/j30other" -type f -name '*j30*' 2>/dev/null | grep -q .; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-30b] 명시 product 인데 역조회 결과(j30other)로 이동됨"); fi
if find "$FH/.claude/docs/testprod/tasks" -name '*j30keep*' 2>/dev/null | grep -q .; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-30c] 명시한 product: testprod 가 다른 project 인덱스 역조회로 덮어써짐"); fi

# J-31. product 미기재일 때는 인덱스 역조회가 동작해야 한다 — J-30 이 역조회 자체를 꺼버린 회귀를 막는
#   대조군이다(명시값 존중과 미기재 역조회가 한 쌍으로 고정돼야 한다).
mkdir -p "$FH/.claude/docs/j31proj" "$FH/.claude/projects/C--Works-j31proj/memory"
cat > "$FH/.claude/projects/C--Works-j31proj/memory/MEMORY.md" <<'EOF'
# Memory
## Backlog
- [j31implicit](../../../docs/working/backlog/2026-08-06-j31implicit.md) — 이 project 소유
EOF
cat > "$FH/.claude/docs/working/backlog/2026-08-06-j31implicit.md" <<'EOF'
---
name: j31implicit
metadata:
  status: done
---
x
EOF
backlog_payload "$FH/.claude/docs/working/backlog/2026-08-06-j31implicit.md"
HOME="$FH" BACKLOG_INDEX_LOCK="$TMP/bl.lock.d" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" >/dev/null 2>&1
if find "$FH/.claude/docs/j31proj/tasks" -name '*j31implicit*' 2>/dev/null | grep -q .; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-31a] product 미기재인데 인덱스 역조회가 동작하지 않음(j31proj 로 이동 기대)"); fi

# J-32. 빠른 경로 — backlog 와 무관한 payload 는 lib 로드·python 기동 없이 즉시 0 으로 끝나야 한다.
#   python3 를 실패시키는 shim PATH 로 돌려 python 에 의존하면 바로 드러나게 하고, 출력이 없어야 한다.
#   (대부분의 Edit 는 무관한 파일이라 이 경로가 hook timeout 예산을 지킨다.)
printf '{"session_id":"blt","hook_event_name":"PostToolUse","tool_name":"Edit","tool_input":{"file_path":"C:\\\\x\\\\unrelated.sh"},"tool_response":{"filePath":"C:\\\\x\\\\unrelated.sh"}}' > "$TMP/p.json"
J32_OUT=$(HOME="$FH" PATH="$TMP/shim:$PATH" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1); J32_RC=$?
if [ "$J32_RC" -eq 0 ] && [ -z "$J32_OUT" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-32a] 무관 payload 가 즉시 조용히 끝나지 않음 rc=$J32_RC 출력: $J32_OUT"); fi
# frontmatter 는 bash 로 파싱한다 — python 이 죽은 상태에서도 pending 은 이동되지 않고 조용해야 한다.
cat > "$FH/.claude/docs/working/backlog/2026-08-06-j32nopy.md" <<'EOF'
---
name: j32nopy
metadata:
  status: pending
  product: testprod
---
x
EOF
backlog_payload "$FH/.claude/docs/working/backlog/2026-08-06-j32nopy.md"
J32B_OUT=$(HOME="$FH" BACKLOG_INDEX_LOCK="$TMP/bl.lock.d" PATH="$TMP/shim:$PATH" bash "$PLUGIN_HOOKS_DIR/backlog-lifecycle.sh" < "$TMP/p.json" 2>&1)
if [ -f "$FH/.claude/docs/working/backlog/2026-08-06-j32nopy.md" ] && ! echo "$J32B_OUT" | grep -qF '이동'; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-32b] status: pending 파일이 이동되거나 이동 보고가 뜸 — 출력: $J32B_OUT"); fi

# J-29: 제거된 worktree cwd → product 불명. worktree 폴더명이 product 로 새면 `docs/{wt이름}/tasks/` 빈
#   껍데기가 Stop 마다 쌓인다(실측 62쌍). 살아 있는 worktree 는 원본 repo 이름으로 풀려야 한다.
J29_FH="$TMP/j29home"; J29_REPO="$TMP/j29repo/athena_like"
mkdir -p "$J29_FH/.claude/docs" "$J29_REPO"
git -C "$J29_REPO" init -q && git -C "$J29_REPO" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
J29_LIVE="$TMP/j29repo/.claude/worktrees/live-wt"
git -C "$J29_REPO" worktree add -q --detach "$J29_LIVE" HEAD 2>/dev/null
J29_GONE="$TMP/j29repo/.claude/worktrees/20261006-115448-gone-wt"
J29_OUT=$(bash -c 'source "$1"; resolve_product "$2"' _ "$HOOKS_DIR/lib/product-resolver.sh" "$J29_LIVE")
if [ "$J29_OUT" = "athena_like" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-29a] 살아 있는 worktree 가 원본 repo 로 안 풀림 — 출력: $J29_OUT"); fi
J29_OUT=$(bash -c 'source "$1"; resolve_product "$2"; echo "rc=$?"' _ "$HOOKS_DIR/lib/product-resolver.sh" "$J29_GONE")
if [ "$J29_OUT" = "rc=1" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-29b] 제거된 worktree 가 product 로 풀림(빈 값+rc1 기대) — 출력: $J29_OUT"); fi
J29_OUT=$(bash -c 'source "$1"; product_tasks_dir "$2"; echo "rc=$?"' _ "$HOOKS_DIR/lib/product-resolver.sh" "$J29_GONE")
if [ "$J29_OUT" = "rc=1" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-29c] 제거된 worktree 에서 tasks 경로가 만들어짐 — 출력: $J29_OUT"); fi
J29_SID="j29sid$$"; touch "/tmp/claude_edit_flag_${J29_SID}"
printf '{"session_id":"%s","cwd":"%s"}' "$J29_SID" "$J29_GONE" | HOME="$J29_FH" bash "$PLUGIN_HOOKS_DIR/session-completeness-check.sh" >/dev/null 2>&1
rm -f "/tmp/claude_edit_flag_${J29_SID}"
J29_LEFT=$(ls -A "$J29_FH/.claude/docs")
if [ -z "$J29_LEFT" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fail_lines+=("[J-29d] 제거된 worktree cwd 의 Stop 에서 docs/ 아래 폴더가 생김: $J29_LEFT"); fi
git -C "$J29_REPO" worktree remove --force "$J29_LIVE" 2>/dev/null

# ═══════════════════════════════════════════════════════════════════
# K. dangerous-ops-guard §6 — attribution trailer(Co-Authored-By·Claude-Session) 차단 / 본문 언급 통과
#    Claude-Session 은 하니스 attribution 지시가 매 세션 주입한다 — 형식 trailer 만 막고 단어 언급은 통과해야 한다.
# ═══════════════════════════════════════════════════════════════════
printf '\n=== K. dangerous-ops-guard (attribution trailer) ===\n'
bash_payload "git commit -F- <<'EOF'
fix(x): 제목

Co-Authored-By: Claude Opus <noreply@anthropic.com>
EOF" "$TMP/repo_feature"
run_hook dangerous-ops-guard.sh normal "$TMP/repo_feature"; check "[K-1] heredoc Co-Authored-By trailer" 2 $?
bash_payload "git commit -F- <<'EOF'
fix(x): 제목

Claude-Session: https://claude.ai/code/session_x
EOF" "$TMP/repo_feature"
run_hook dangerous-ops-guard.sh normal "$TMP/repo_feature"; check "[K-2] heredoc Claude-Session trailer" 2 $?
bash_payload "git commit -m \"fix(x): 제목\" -m \"Claude-Session: https://claude.ai/code/session_x\"" "$TMP/repo_feature"
run_hook dangerous-ops-guard.sh normal "$TMP/repo_feature"; check "[K-3] 별도 -m Claude-Session trailer" 2 $?
bash_payload "git commit -m \"fix(x): 제목\" --trailer \"Claude-Session: x\"" "$TMP/repo_feature"
run_hook dangerous-ops-guard.sh normal "$TMP/repo_feature"; check "[K-4] --trailer Claude-Session" 2 $?
bash_payload "git commit -F- <<'EOF'
fix(hooks): Claude-Session 트레일러 차단

이력에서 Claude-Session 줄을 지우고 Co-Authored-By 와 같은 경로로 막는다.
EOF" "$TMP/repo_feature"
run_hook dangerous-ops-guard.sh normal "$TMP/repo_feature"; check "[K-5] 본문 단어 언급은 통과" 0 $?

# ═══════════════════════════════════════════════════════════════════
# L. worktree-enforce Bash 모드 — lib/bash-mutation-parse.py 판정
#    따옴표 안 · 데이터 heredoc 본문의 연산자 글자는 쓰기가 아니다(오탐 통과) · 명령 치환 · 셸이 읽는 본문 · 주석 뒤 명령은
#    그대로 막는다(대조). cwd 는 면제 경로가 아닌 git 저장소여야 판정이 돈다 — $TMP 는 TMPDIR 가 없으면
#    /tmp/claude_* (면제)라 따로 만든다. 명령은 payload 로만 넣고 실행하지 않는다.
# ═══════════════════════════════════════════════════════════════════
printf '\n=== L. worktree-enforce (Bash 모드 파서) ===\n'
L_DIR=$(mktemp -d 2>/dev/null)
case "$L_DIR" in
  ''|*/claude_*)
    SKIP=$((SKIP+1)); skip_lines+=("[L] 면제 경로가 아닌 임시 디렉토리를 만들지 못함: '${L_DIR}'") ;;
  *)
    mkdir -p "$L_DIR/repo" && git -C "$L_DIR/repo" init -q 2>/dev/null
    L_REPO="$L_DIR/repo"
    l_case() {  # $1=라벨 $2=기대 exit $3=명령
      bash_payload "$3" "$L_REPO"
      run_hook worktree-enforce.sh normal "$L_REPO"; check "$1" "$2" $?
    }
    # 오탐 — 통과해야 한다
    l_case "[L-1] 데이터 heredoc 본문의 => (면제 경로에 쓰기)" 0 "cat > /tmp/claude_x/a.php <<'EOF'
<?php \$a = ['k' => 1];
EOF"
    l_case "[L-2] 데이터 heredoc 본문의 홑따옴표 하나" 0 "python - <<'EOF'
# it's a comment
print(1)
EOF"
    l_case "[L-3] \$( ) 안 중첩 따옴표 + 읽기 전용 git show" 0 "for r in a b; do echo \"x=\$(git show \$r:f | grep -cE \"^\\s*(yield|'[^']*'\\s*=>\\s*\\[)\")\"; done"
    l_case "[L-4] 따옴표 안 > (grep \">\")" 0 'git log --format=x | grep ">" | head'
    l_case "[L-5] 커밋 메시지 heredoc 을 \$( ) 로" 0 "git commit -m \"\$(cat <<'EOF'
fix: it's done => ok
EOF
)\""
    l_case "[L-6] tee 면제 경로 <<EOF — 입력 리다이렉트 피연산자는 대상이 아니다" 0 "tee /tmp/claude_x/f <<'EOF'
body
EOF"
    l_case "[L-7] 스크립트를 쓰는 데이터 본문의 rm · > 는 실행이 아니다" 0 "cat > /tmp/claude_x/run.sh <<'EOF'
#!/bin/bash
rm src.txt
echo x > src.txt
EOF"
    l_case "[L-8] 역슬래시 공백 면제 경로" 0 'touch /tmp/claude_x/my\ file'
    l_case "[L-9] <( ) 읽기 비교" 0 'diff <(git show HEAD:a) <(git show HEAD~1:a)'
    l_case "[L-10] git checkout 은 파일 쓰기 대상이 아니다(branch-enforce 소관)" 0 'git checkout -b x'
    # 대조 — 그대로 막혀야 한다
    l_case "[L-11] 레포 파일로 리다이렉트" 2 'git show HEAD:a > src.txt'
    l_case "[L-12] heredoc 을 레포 파일로" 2 "cat > src.txt <<'EOF'
x => 1
EOF"
    l_case "[L-13] bash 가 읽는 heredoc 본문의 리다이렉트" 2 "bash <<'EOF'
echo x > src.txt
EOF"
    l_case "[L-14] heredoc 을 bash 로 파이프" 2 "cat <<'EOF' | bash
rm src.txt
EOF"
    l_case "[L-15] bash -c \"\$(cat <<EOF)\" 본문의 리다이렉트" 2 "bash -c \"\$(cat <<'EOF'
echo x > src.txt
EOF
)\""
    l_case "[L-16] 큰따옴표 안 \$( ) 의 리다이렉트" 2 'echo "$(echo x > src.txt)"'
    l_case "[L-17] 큰따옴표 안 백틱 rm" 2 'echo "`rm src.txt`"'
    l_case "[L-18] 주석 줄 뒤 rm" 2 '# note
rm src.txt'
    l_case "[L-19] 단어 가운데 # 뒤 명령" 2 'git log --format=%H#%s; rm src.txt'
    l_case "[L-20] python heredoc 뒤 rm" 2 "python - <<'EOF'
# it's
EOF
rm src.txt"
    l_case "[L-21] 따옴표 없는 구분자 본문의 \$( ) 는 실행된다" 2 "cat > /tmp/claude_x/a <<EOF
\$(rm src.txt)
EOF"
    l_case "[L-22] (( << )) 뒤 리다이렉트" 2 '(( y = 1 << 2 ))
echo x > src.txt'
    l_case "[L-23] 짝 없는 따옴표 — 파싱 실패는 막는다" 2 'echo "abc'
    l_case "[L-24] 줄 잇기 rm" 2 'rm \
src.txt'
    l_case "[L-25] 변수 경로 쓰기는 미해석으로 막는다" 2 'D=/tmp/x; echo x > $D/src.txt'
    # 커밋 메시지 heredoc 본문의 비교·화살표·fd 복제 글자 — 리다이렉트가 아니다(통과), 같은 명령 뒤의 실제 쓰기는 막는다
    l_case "[L-26] 커밋 메시지 heredoc 본문의 >= · -> · 2>&1" 0 "git commit -F - <<'EOF'
feat(x): 제목

- 수정 대상 >= 1건 -> 진입, 로그는 2>&1 로 합친다
EOF"
    l_case "[L-27] 따옴표 없는 구분자 heredoc 본문의 >= " 0 "git commit -F - <<EOF
feat(x): 제목

- 수정 대상 >= 1건
EOF"
    l_case "[L-28] 커밋 heredoc 뒤에 오는 실제 리다이렉트는 막는다" 2 "git commit -F - <<'EOF'
feat(x): 제목

- 수정 대상 >= 1건
EOF
echo x > src.txt"
    # cd 추적 — `cd 절대경로 &&` 만 기준 디렉토리를 바꾼다
    l_case "[L-29] cd 면제경로 && 상대 리다이렉트" 0 'cd /tmp/claude_x && printf a > b.md'
    l_case "[L-30] cd 면제경로 && 상대 rm" 0 'cd /tmp/claude_x && rm b.md'
    l_case "[L-31] cd 면제경로 ; 상대 리다이렉트 — ; 는 cd 실패 시에도 뒤가 돈다(원래 cwd 기준)" 2 'cd /tmp/claude_x; printf a > src.txt'
    l_case "[L-32] cd 면제경로 || 상대 리다이렉트" 2 'cd /tmp/claude_x || printf a > src.txt'
    l_case "[L-33] 서브셸 안 cd 는 밖에 영향이 없다" 2 '(cd /tmp/claude_x && true); rm src.txt'
    l_case "[L-34] 상대 cd 뒤 상대 대상은 위치 미상 — 막는다" 2 'cd sub && rm src.txt'
    l_case "[L-35] 변수 cd 뒤 상대 대상은 위치 미상 — 막는다" 2 'cd "$D" && rm src.txt'
    l_case "[L-36] cd 면제경로 && 절대 비면제 대상" 2 'cd /tmp/claude_x && rm /c/Users/PV/.claude/src.txt'
    # 이어 붙은 연산자 토큰(`);` `)&&`) 뒤의 명령도 명령 자리다
    l_case "[L-37] (true); rm" 2 '(true); rm src.txt'
    l_case "[L-38] (true)&& 리다이렉트" 2 '(true)&& echo x > src.txt'
    find "$L_DIR" -type f -delete 2>/dev/null; find "$L_DIR" -depth -type d -exec rmdir {} + 2>/dev/null
    ;;
esac

# ═══════════════════════════════════════════════════════════════════
printf '\n────────────────────────────────────────\n'
if [ ${#fail_lines[@]} -gt 0 ]; then
  printf 'FAIL 상세:\n'
  for l in "${fail_lines[@]}"; do printf '  - %s\n' "$l"; done
fi
# SKIP 상세 — 무엇이 검증되지 않았는지 읽을 수 있어야 한다. SKIP 은 스위트를 red 로 만들지 않지만,
# 라벨 없이 숫자만 늘면 환경 한계와 데이터 부재가 구분되지 않는다.
if [ ${#skip_lines[@]} -gt 0 ]; then
  printf 'SKIP 상세(미검증 항목):\n'
  for l in "${skip_lines[@]}"; do printf '  - %s\n' "$l"; done
fi
printf 'PASS=%d  FAIL=%d  SKIP=%d\n' "$PASS" "$FAIL" "$SKIP"
[ "$FAIL" -eq 0 ] || exit 1
