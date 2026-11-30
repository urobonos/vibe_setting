#!/usr/bin/env bash
# think-oneshot measure run 의 측정 트리 쓰기 인정 판정 — gate-enforce.sh plan-before 가 쓴다
#
# measure run 은 요청서가 계획이고, 측정 트리(worktrees/think-measure/<MEASURE_DIR 이름>/)는 run 마다 새로 만드는 시험장이다.
# 러너가 넘기는 THINK_ONESHOT_RUN_DIR 은 "어디를 보라" 는 포인터일 뿐이다 — 아래 4조건을 파일로 확인한다.
#   1. run 폴더가 ~/.claude/state/think-oneshot/ 아래 (`..` 세그먼트 없음)
#   2. run 폴더 STATE 첫 줄이 running (끝난 run · 반려된 run 은 인정하지 않는다)
#   3. run 폴더 request.md 머리(첫 빈 줄 전)가 MODE: measure 이고 MEASURE_DIR 이 있다
#   4. 대상 파일이 ~/.claude/worktrees/think-measure/<MEASURE_DIR 이름>/ 안
# 경로 비교는 소문자 · `/c/` 꼴로 맞춘다(Windows 는 대소문자를 가리지 않고, 도구는 C:/ 와 /c/ 를 섞어 넘긴다).

_tm_norm() {
  local p="${1//\\//}"
  case "$p" in [A-Za-z]:/*) p="/${p:0:1}${p:2}" ;; esac
  printf '%s' "${p,,}"
}

# $1 = run 폴더 · $2 = 대상 파일 → 0 = 인정
think_measure_target() {
  local run f st mode md name root_s root_m
  [ -n "${1:-}" ] && [ -n "${2:-}" ] || return 1
  run=$(_tm_norm "$1"); f=$(_tm_norm "$2")
  case "/$run/" in */../*) return 1 ;; esac
  case "/$f/" in */../*) return 1 ;; esac
  root_s=$(_tm_norm "$HOME/.claude/state/think-oneshot")
  root_m=$(_tm_norm "$HOME/.claude/worktrees/think-measure")
  case "${run%/}" in "$root_s"/?*) ;; *) return 1 ;; esac
  [ -f "$1/STATE" ] && [ -f "$1/request.md" ] || return 1
  st=$(head -1 "$1/STATE" 2>/dev/null | tr -d '\r')
  case "$st" in running*) ;; *) return 1 ;; esac
  mode=$(awk '{ sub(/\r$/, "") } /^[[:space:]]*$/ { exit } /^MODE:/ { sub(/^MODE:[ \t]*/, ""); sub(/[ \t]+$/, ""); print; exit }' "$1/request.md" 2>/dev/null)
  md=$(awk '{ sub(/\r$/, "") } /^[[:space:]]*$/ { exit } /^MEASURE_DIR:/ { sub(/^MEASURE_DIR:[ \t]*/, ""); sub(/[ \t]+$/, ""); print; exit }' "$1/request.md" 2>/dev/null)
  [ "$mode" = measure ] && [ -n "$md" ] || return 1
  md="${md//\\//}"; md="${md%/}"; name="${md##*/}"
  case "$name" in ""|.|..) return 1 ;; esac
  case "$f" in "$root_m/${name,,}"/?*) return 0 ;; esac
  return 1
}
