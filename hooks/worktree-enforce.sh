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

# target 경로의 git 판정 기준 디렉토리 = **존재하는 최근접 조상**.
# 신규 파일·신규 디렉토리는 dirname 이 아직 없을 수 있고, 그때 "repo 밖" 으로 오판하면
# 우회 구멍이 된다. #10 면제 판정과 아래 target repo 검증이 같은 기준을 쓰게 하는 SSOT.
_wt_nearest_dir() {
  local d; d=$(dirname "$1")
  while [ ! -d "$d" ] && [ "$d" != "/" ] && [ "$d" != "." ] && [ -n "$d" ]; do
    d=$(dirname "$d")
  done
  printf '%s' "$d"
}
# 같은 판정을 fork 없이 — 결과는 _WT_ND. 대상이 수십 개일 때 대상마다 subshell·dirname 을 띄우지 않으려고 둔다.
_wt_up() { case "$1" in */*) _WT_ND="${1%/*}"; [ -z "$_WT_ND" ] && _WT_ND=/ ;; *) _WT_ND=. ;; esac; }
_wt_nd() {
  _wt_up "${1%/}"
  while [ ! -d "$_WT_ND" ] && [ "$_WT_ND" != "/" ] && [ "$_WT_ND" != "." ]; do _wt_up "$_WT_ND"; done
}
# d 또는 그 조상에 .git 이 있는가 — 없으면 git 도 작업 트리로 보지 않는다(GIT_DIR · GIT_WORK_TREE 미설정 시).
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
  case "$P" in *..*) return 1 ;; esac   # traversal (docs/../skills 류) = 무조건 비면제 — Edit/Bash 양 모드 방어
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
# 대상이 수십 개여도 훅 timeout(15초)을 넘지 않게: 경로 계산은 fork 없이(_wt_nd), 조상에 .git 이 없으면 git 을 부르지 않고,
#   git 밖으로 판정된 디렉토리는 _WT_NOGIT 에 기억한다.
declare -A _WT_NOGIT=()
_wt_target_blocks() {
  local P="$1" d ig
  is_exempt_path "$P" && return 1
  if [ -d "$P" ]; then d="$P"; else _wt_nd "$P"; d="$_WT_ND"; fi
  [ -n "${_WT_NOGIT[$d]:-}" ] && return 1
  if [ -d "$d" ]; then
    if { [ -z "${GIT_DIR:-}${GIT_WORK_TREE:-}" ] && ! _wt_git_anc "$d"; }        || ! git -C "$d" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
      _WT_NOGIT[$d]=1
      return 1
    fi
  fi
  if [ -d "$P" ]; then _wt_nd "$P"; ig="$_WT_ND"; else ig="$d"; fi
  [ -d "$ig" ] && git -C "$ig" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
    && git -C "$ig" check-ignore -q -- "$P" 2>/dev/null && return 1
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
    # `..` 대상은 경로를 알 수 있다 — 면제는 안 주고(is_exempt_path) 실제 디렉토리로 풀어 판정한다.
    # 그 밖에 전부 면제 · git 작업 트리 밖이면 통과.
    _wt_unres=0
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
    [ -z "$FILE_PATH" ] && FILE_PATH="$CWD0"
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
