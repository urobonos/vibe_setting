#!/usr/bin/env bash
# worktree-enforce.sh — PreToolUse hook
#
# 정책: 모든 소스 mutation 작업은 worktree 안에서 수행되어야 한다.
#   cwd 또는 FILE_PATH 가 worktree (`*/worktrees/*`) 가 아니고
#   functional exemption 16건 매칭 안 됨 → exit 2 차단.
#   단, cwd 가 git work-tree 가 아니면 (git 미연동 프로젝트) 면제 — worktree 생성 자체가
#   불가능하므로 강제 차단이 작업을 막는다 (path-pattern 면제와 별개인 state-condition 면제).
#
# Why: worktree 격리가 사고를 원천 차단한다 — protected 분기 자동 강제 대신
#   모든 소스 작업을 worktree 안에 두고, feature 분기는 요청 시에만 만든다.
#
# Functional exemption 16건:
#   1. */worktrees/*                  (worktree 자체)
#   2. */state/sessions/*.lock        (session lock)
#   3. */projects/*/memory/*          (auto memory)
#   4. /tmp/claude_*                  (gate / stop / echo marker)
#   5. */.claude/docs/*               (산출물 - Gate-0 직행 정합, working/REGISTRY.md 포함)
#   6. */.claude/settings.json        (git untracked, worktree 동기화 불가능)
#   7. */.claude/settings.local.json  (git untracked)
#   8. C:/Works/infra/*               (hongcafe:dev-team 인프라 영역, git 미추적)
#   9. */.claude/hooks/*             (프로젝트 로컬 hook, git 미추적)
#   10. git check-ignore 매칭         (untracked+ignored 로컬 전용 파일)
#   11. */.claude/CLAUDE.md          (루트/프로젝트 글로벌 지침 — 추적 파일이나 정책 변경마다 라이브 발효 필요 = 명시 path 면제)
#   12. */.claude/commands/*         (슬래시 커맨드 정의 — 추적 파일이나 슬래시 호출 시 라이브 발효 필요 = hooks(#9)/CLAUDE.md(#11) 동질 path 면제)
#   13. */.claude/skills/*           (스킬 정의 — commands(#12) 동질 path 면제)
#   14. */.claude/README.md          (하니스 카탈로그 문서 — CLAUDE.md(#11) 동질, 라이브/문서 성격)
#   15. */.claude/custom-plugin/*    (플러그인 commands/skills — hooks(#9)/commands(#12)/skills(#13) 동질 라이브 발효, git 추적 대상이라 명시 path 면제)
#
# SSOT: CLAUDE.md §4.3 "worktree 항상 강제" + 본 hook
# 짝 hook: worktree-prompt-detect.sh (UserPromptSubmit 안내) + custom-plugin/git/commands/{create,merge}.md

set -uo pipefail

PAYLOAD=$(cat)
source "$(dirname "${BASH_SOURCE[0]}")/lib/log-helper.sh" 2>/dev/null && log_event "worktree-enforce" "enter" "pid=$$"

# target 경로의 git 판정 기준 디렉토리 = **존재하는 최근접 조상** (결과는 _WT_ND).
# 신규 파일·신규 디렉토리는 dirname 이 아직 없을 수 있고, 그때 "repo 밖" 으로 오판하면 우회 구멍이 된다.
# fork 없이 계산한다 — 대상이 수십 개일 때 대상마다 subshell·dirname 을 띄우면 훅 timeout 을 넘는다.
_wt_up() { case "$1" in */*) _WT_ND="${1%/*}"; [ -z "$_WT_ND" ] && _WT_ND=/ ;; *) _WT_ND=. ;; esac; }
_wt_nd() {
  _wt_up "${1%/}"
  while [ ! -d "$_WT_ND" ] && [ "$_WT_ND" != "/" ] && [ "$_WT_ND" != "." ]; do _wt_up "$_WT_ND"; done
}
# 디렉토리의 실제 경로 (결과는 _WT_REAL) — 링크(심볼릭 · 정션 · 링크 체인)를 푼다. 못 풀면 1 (호출부가 차단).
# git 판정은 전부 이 경로로 한다: 링크 체인을 논리 경로로 `git -C` 하면 git 이 chdir 에 실패해 "레포 밖" 으로 보인다.
# cd -P 는 내장이라 fork 가 없다. 판정 뒤 원래 위치로 돌아온다.
_wt_real() {
  local o="$PWD"
  cd -P -- "$1" 2>/dev/null || return 1
  _WT_REAL="$PWD"; cd -- "$o" 2>/dev/null
}
# 실제 경로 d 또는 그 조상에 .git 이 있는가 — 없으면 git 도 작업 트리로 보지 않는다(GIT_DIR 미설정 시).
_wt_git_anc() {
  local d="$1"
  while :; do
    [ -e "$d/.git" ] && return 0
    case "$d" in */*) d="${d%/*}" ;; *) return 1 ;; esac
    [ -z "$d" ] && { [ -e "/.git" ]; return; }
  done
}

# --- 경로 면제 판정 (path-pattern) — #10 check-ignore 는 git 이 필요해 _wt_target_blocks 가 묻는다 ---
is_exempt_path() {
  local P="$1"
  case "$P" in
    */worktrees/*)                   return 0 ;;
    */state/sessions/*.lock)         return 0 ;;
    */projects/*/memory/*)           return 0 ;;
    /tmp/claude_*)                   return 0 ;;
    */.claude/docs/*)                return 0 ;;
    */.claude/settings.json)         return 0 ;;
    */.claude/settings.local.json)   return 0 ;;
    */.claude/hooks/*)               return 0 ;;  # #9
    */.claude/CLAUDE.md)             return 0 ;;  # #11
    */.claude/commands/*)            return 0 ;;  # #12
    */.claude/skills/*)              return 0 ;;  # #13
    */.claude/README.md)             return 0 ;;  # #14
    */.claude/custom-plugin/*)       return 0 ;;  # #15
    C:/Works/infra/*|/c/Works/infra/*) return 0 ;;  # #8
  esac
  return 1
}

# 대상 1개 차단 판정 (0 = 차단) — Edit 모드와 Bash 모드 전 대상이 같은 판정을 쓴다.
# 통과: 경로 면제 · git 작업 트리 밖 · #10 untracked+ignored(worktree 에 없어 격리 불가). 판정 디렉토리가 없으면 차단(fail-closed).
# 대상이 디렉토리면 그 자체로 판정한다: Bash 모드는 대상 미해석 시 cwd(디렉토리)를 넘기는데,
#   dirname 부터 벗기면 cwd=레포 루트에서 부모(레포 밖)를 보고 통과한다.
# #10 은 target 의 레포에서 dirname 기준으로 묻는다 — cwd 레포로 물으면 다른 레포 target 은 "outside repository" 로 실패하고,
#   ignored 중첩 레포 디렉토리를 그 레포 안에서 질의하면 비면제로 뒤집힌다 (CLAUDE.md §4.3(c-2)).
# 조상에 .git 이 없으면 git 을 부르지 않는다 — 대상이 수십 개여도 훅 timeout(15초) 안에 끝나게.
_wt_target_blocks() {
  local P="$1" d r ig rp ex=1
  # `..` (docs/../skills 류 traversal) 는 면제(경로 패턴 · #10)를 하나도 주지 않는다 — Edit/Bash 양 모드 방어
  case "$P" in *..*) ex=0 ;; esac
  [ "$ex" = 1 ] && is_exempt_path "$P" && return 1
  if [ -d "$P" ]; then d="$P"; else _wt_nd "$P"; d="$_WT_ND"; fi
  [ -d "$d" ] || return 0
  # 실제 경로를 못 풀거나(권한 · ACL) git 이 판정을 못 하면 차단한다(fail-closed).
  #   rev-parse 실패는 "레포 밖" 이 아니라 판정 불능이다 — 레포 밖은 .git 조상 선판정이 이미 걸러 냈다.
  #   false 출력(.git 디렉토리 안 등)은 exit 0 이라 아래 #10 판정으로 넘어가 차단된다
  _wt_real "$d" || return 0; r="$_WT_REAL"
  [ -z "${GIT_DIR:-}" ] && { _wt_git_anc "$r" || return 1; }   # GIT_WORK_TREE 단독은 레포 탐색을 바꾸지 않는다
  git -C "$r" rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0
  [ "$ex" = 1 ] || return 0
  # #10: 대상의 실제 경로를 그 부모 디렉토리에서 묻는다 (디렉토리 대상은 자신이 아니라 부모 레포에서)
  if [ -d "$P" ]; then _wt_up "$r"; ig="$_WT_ND"; rp="$r"
  else ig="$r"; case "$P" in "$d"/*) rp="$r/${P#"$d"/}" ;; *) rp="$r/${P##*/}" ;; esac; fi
  # MSYS 는 glob 문자(* ? [)가 든 인자를 Windows 경로로 바꾸지 않는다 — `/c/…` 그대로 받은 git 은 rc 128 로 끝나
  #   ignored 대상이 비면제로 떨어진다. 실제 디렉토리 부분만 바꾼다(cygpath 는 경로 속 * 를 지운다)
  case "$rp" in *[*?[]*) command -v cygpath >/dev/null 2>&1 && rp="$(cygpath -m "$r")${rp#"$r"}" ;; esac
  [ -d "$ig" ] && git -C "$ig" check-ignore -q -- "$rp" 2>/dev/null && return 1
  return 0
}
# tool_name 추출 — python3→python fallback + grep 백스톱 (fail-open 차단).
#   python3 부재·JSON 파싱 실패 시 TOOL_NAME="" → case *) exit 0 으로 모든 mutation 이 무검사 통과하는 구멍을 막는다.
_WT_PY=""
command -v python3 >/dev/null 2>&1 && _WT_PY=python3
[ -z "$_WT_PY" ] && command -v python >/dev/null 2>&1 && _WT_PY=python
# python 호출 timeout prefix — hook 자체 timeout(3초)으로 kill 될 때 파이프 안 python 손자가
#   Windows 에서 고아로 남는 것을 막는다. Why = hooks/lib/hook-input.sh §HOOK_PY_TIMEOUT SSOT.
#   본 hook 의 python 호출 4곳 전부에 적용한다 — 1곳만 감싸면 나머지가 고아를 만든다.
#   unquoted 전개 필수 ("timeout 2" 두 토큰).
_WT_TO=""
command -v timeout >/dev/null 2>&1 && _WT_TO="timeout 2"
TOOL_NAME=""
# bash 정규식 primary — tool_name 은 escape 없는 식별자라 python 기동이 불필요하다.
#   페이로드에서 tool_name 이 tool_input 보다 앞에 오므로 첫 매칭 = 최상위 키 (아래 grep 백스톱과 같은 가정).
[[ "$PAYLOAD" =~ \"tool_name\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]] && TOOL_NAME="${BASH_REMATCH[1]}"
# shellcheck disable=SC2086  # _WT_TO 는 "timeout 2" 두 토큰으로 분리돼야 한다
[ -z "$TOOL_NAME" ] && [ -n "$_WT_PY" ] && TOOL_NAME=$(printf '%s' "$PAYLOAD" | $_WT_TO "$_WT_PY" -c "import json,sys; d=json.load(sys.stdin); print(d.get('tool_name',''))" 2>/dev/null)
[ -z "$TOOL_NAME" ] && TOOL_NAME=$(printf '%s' "$PAYLOAD" | grep -o '"tool_name"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*:[[:space:]]*"\([^"]*\)"/\1/')

case "$TOOL_NAME" in
  Edit|Write|MultiEdit)
    FILE_PATH=""
    # shellcheck disable=SC2086
    [ -n "$_WT_PY" ] && FILE_PATH=$(printf '%s' "$PAYLOAD" | $_WT_TO "$_WT_PY" -c "import json,sys; d=json.load(sys.stdin); ti=d.get('tool_input',{}); print(ti.get('file_path') or ti.get('notebook_path') or '')" 2>/dev/null)
    # python 파싱 실패 시 grep 백스톱 (fail-open 차단)
    if [ -z "$FILE_PATH" ]; then
      FILE_PATH=$(printf '%s' "$PAYLOAD" | grep -oE '"(file_path|notebook_path)"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*:[[:space:]]*"\([^"]*\)"/\1/')
    fi
    if [ -z "$FILE_PATH" ]; then exit 0; fi
    FILE_PATH=$(echo "$FILE_PATH" | sed 's|\\|/|g')
    ;;
  Bash)
    # 파일 시스템 mutation 만 검사 (git 명령은 branch-enforce 잔존 영역).
    # 판정 = lib/bash-mutation-parse.py (SSOT — 규칙 · 잔여 누수는 그 파일 머리 docstring).
    #   - bash 문법을 먼저 펼친 뒤 shlex 토큰화: 따옴표 안 · 데이터 heredoc 본문의 연산자 글자는 리다이렉트 · 절 분리가 아니다
    #     (`grep ">"` · heredoc 본문 `=>` · 본문 `it's` 오탐). 명령 치환 · 백틱 · 셸이 읽는 heredoc 본문은 명령으로 검사한다.
    #   - 명령 자리 MUT 명령 · 쓰기 redirect(>/>>/&>/&>>/>|) 대상 수집, /dev · fd(&) 대상은 무해 skip
    #   - 읽기 전용 명령(git show · log · diff …)은 MUT 도 쓰기 redirect 도 없으면 통과 — git 허용 목록은 두지 않는다
    #   - python 실패 시 IS_MUTATION 빈값 != "0" → 보수적 차단 (false negative 회피)
    #   - 출력 양식: 1행 = '1'/'0' (mutation 여부), 2행~ = 대상 경로와 __UNRESOLVED__ 표시(대상 미추출 · 파서 실패)
    # command 추출도 그 파서 안에서 한다 (JSON 파싱 실패 · 파서 파일 부재 = 출력 공백 = 아래 IS_MUTATION != "0" → 차단, fail-closed 불변).
    # shellcheck disable=SC2086
    PARSE=$(printf '%s' "$PAYLOAD" | $_WT_TO "${_WT_PY:-python3}" "$(dirname "${BASH_SOURCE[0]}")/lib/bash-mutation-parse.py" 2>/dev/null)
    IS_MUTATION=$(printf '%s\n' "$PARSE" | sed -n '1p')
    if [ "$IS_MUTATION" = "0" ]; then exit 0; fi
    TARGETS=$(printf '%s\n' "$PARSE" | sed -n '2,$p')
    FILE_PATH=""
    CWD0=$(pwd | sed 's|\\|/|g')
    # 대상을 전부 확인한다 — 하나라도 차단 대상이면 그 경로로 차단한다.
    # 경로를 알 수 없는 대상(__UNRESOLVED__ · $VAR · 명령 치환)이나 대상 0개면 남은 대상 확인을 마친 뒤 cwd 로 판정한다.
    # `..` 대상은 경로를 알 수 있다 — 면제(경로 패턴 · #10)는 안 주고 실제 디렉토리로 풀어 판정한다.
    # 그 밖에 전부 면제 · git 작업 트리 밖이면 통과.
    _wt_unres=0; _wt_fallback=0; _wt_why=""
    _wt_why=$(printf '%s\n' "$TARGETS" | sed -n 's/^__WHY__ //p')
    TARGETS=$(printf '%s\n' "$TARGETS" | grep -v '^__WHY__ ')
    [ -z "$TARGETS" ] && _wt_unres=1
    while IFS= read -r T; do
      [ -z "$T" ] && continue
      case "$T" in
        __UNRESOLVED__|*'$'*|*'`'*) _wt_unres=1; continue ;;
      esac
      case "$T" in "~") T="$HOME" ;; "~/"*) T="$HOME/${T#\~/}" ;; esac
      T="${T//\\//}"
      case "$T" in
        /*|[A-Za-z]:/*) : ;;
        *) T="$CWD0/$T" ;;
      esac
      if _wt_target_blocks "$T"; then FILE_PATH="$T"; break; fi
    done <<< "$TARGETS"
    if [ -z "$FILE_PATH" ] && [ "$_wt_unres" = "0" ]; then
      command -v log_event >/dev/null 2>&1 && log_event "worktree-enforce" "pass" "reason=bash-targets-exempt-or-outside-git"
      exit 0
    fi
    [ -z "$FILE_PATH" ] && { FILE_PATH="$CWD0"; _wt_fallback=1; }
    ;;
  *)
    exit 0
    ;;
esac

# target repo 검증: 면제 매칭 또는 FILE_PATH 가 git 작업 트리 밖이면 통과 — cwd-only 과잉차단을 피한다.
#   신규 디렉토리는 **존재하는 최근접 조상**으로 판정해 dirname 미존재 → repo 밖 오판 통과를 막는다 (_wt_target_blocks).
_wt_target_blocks "$FILE_PATH" || exit 0

# cwd 기준 면제는 두지 않는다 — target 이 cwd 와 다른 repo 안에 있으면 그 repo 에
# worktree 를 만들 수 있으므로 "cwd 가 git 밖이면 면제" 논리가 성립하지 않는다. 판정은 target 기준 하나로 충분하다.
# 결과: target ∉ git work-tree → 위 검증이 면제(git 미연동 프로젝트 작업은 그대로 통과).
#       target ∈ git work-tree → 차단(worktree 강제) — cwd 위치와 무관.
# SSOT: CLAUDE.md §4.3 (c-2)

# Bash 모드: FILE_PATH = 차단 대상 또는(경로 미상 시) cwd 이므로 위 판정이 둘 다 처리한다.
# (별도 cwd 보조 검사를 추가하면 Edit 모드 우회 통로가 된다 — 추가 금지)

CWD=$(pwd 2>/dev/null | sed 's|\\|/|g')
if [ "${_wt_fallback:-0}" = 1 ]; then
  # 대상 경로를 못 풀어 cwd 로 판정한 차단 — worktree 를 만들 일이 아니라 쓰기 목적지를 다시 적을 일이다
  echo "[WORKTREE-ENFORCE] 차단: 쓰기 대상 경로를 풀지 못해 cwd 로 판정했다" >&2
  echo "              cwd: $FILE_PATH" >&2
  echo "              조치: 쓰기 목적지(> · >> · tee · cp/mv/rm 인자 · sed -i 파일)를 리터럴 절대경로로 적는다" >&2
  echo "                못 푸는 꼴: \$VAR · \$(…) · 백틱 · 같은 명령에 작은따옴표 · heredoc · { } · glob · read 가 있을 때의 변수 ·" >&2
  echo "                           위치를 모르는 cd(변수 · 없는 디렉토리 · 조건부) 뒤 상대경로 · 파일 인자 없는 sed -i" >&2
  if [ -n "${_wt_why:-}" ]; then
    echo "              이번 명령에서 걸린 것:" >&2
    printf '%s\n' "$_wt_why" | head -6 | sed 's/^/                - /' >&2
  fi
  echo "                목적지가 정말 추적 레포 안이면 아래 worktree 절차를 따른다" >&2
  echo "              worktree 절차:" >&2
  echo "                신규 작업 = git worktree add ~/.claude/worktrees/{sid}-{slug} -b wip/{sid}-{slug}" >&2
  echo "              SSOT: CLAUDE.md §4.3 \"worktree 항상 강제\" · 판정 = hooks/lib/bash-mutation-parse.py" >&2
  command -v log_event >/dev/null 2>&1 && log_event "worktree-enforce" "block" "reason=target-unresolved"
  exit 2
fi
echo "[WORKTREE-ENFORCE] 차단: worktree 진입 필수 (정책 2026-05-20)" >&2
echo "              파일: $FILE_PATH" >&2
echo "              cwd: $CWD" >&2
echo "              조치:" >&2
echo "                신규 작업 = git worktree add ~/.claude/worktrees/{sid}-{slug} -b wip/{sid}-{slug}" >&2
echo "                기존 feature 수정 = git worktree add ~/.claude/worktrees/{sid}-{slug} feature/X" >&2
echo "                이어서 (PHP 레포) = bash ~/.claude/bin/vendor-pool.sh ensure ~/.claude/worktrees/{sid}-{slug}  — vendor 링크 금지" >&2
echo "              면제 14건: worktrees/* / state/sessions/*.lock / projects/*/memory/* /" >&2
echo "                       /tmp/claude_* / .claude/docs/* / .claude/settings.json / .claude/settings.local.json /" >&2
echo "                       C:/Works/infra/* (dev-team) / .claude/hooks/* / git check-ignore 매칭(untracked+ignored) / .claude/CLAUDE.md / .claude/commands/* / .claude/skills/* / .claude/README.md" >&2
echo "              SSOT: CLAUDE.md §4.3 \"worktree 항상 강제\"" >&2
command -v log_event >/dev/null 2>&1 && log_event "worktree-enforce" "block" "reason=worktree-required"
exit 2
