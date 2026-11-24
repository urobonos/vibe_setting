#!/usr/bin/env bash
# server 플러그인 PreToolUse 가드 — 판정은 server_hooks.py guard (규칙 R1~R5 는 그 파일 머리).
# 빠른 길: 입력에 관련 낱말이 하나도 없으면 python 을 띄우지 않고 통과한다.
# python 을 못 찾으면 grep 백스톱으로 비밀 파일·잠금·hook.php 세 가지만 막는다(fail-closed).
# shellcheck source=/dev/null
. "$HOME/.claude/hooks/lib/hook-input.sh"
hook_init
hook_read_stdin

TRIGGER='\.pw|\.cnf|secrets|auth-lock|hook\.php|server_run|ssh|scp|sftp|plink|putty|paramiko|expect|mysql|rsync|telnet|kitty|fabric'
printf '%s' "$STDIN_DATA" | grep -qiE "$TRIGGER" || exit 0

resolve_python
HERE="$(cd "$(dirname "$0")" && pwd)"
if [ -n "${HOOK_PY:-}" ]; then
  printf '%s' "$STDIN_DATA" | "$HOOK_PY" "$HERE/server_hooks.py" guard
  rc=$?
  [ "$rc" -eq 0 ] || [ "$rc" -eq 2 ] && exit "$rc"
  echo "[server-guard] 판정기 오류(rc=$rc) — 백스톱으로 판정합니다." >&2
fi
if printf '%s' "$STDIN_DATA" | grep -qiE '(server-[A-Za-z0-9_.-]*|(root|develop)@[A-Za-z0-9_.-]+)\.pw|db-[A-Za-z0-9_.-]+\.cnf|auth-lock|hook/hook\.php'; then
  echo "[server-guard] python 판정 불가 — 비밀 파일·인증 잠금·hook.php 를 언급하는 호출은 막습니다(백스톱)." >&2
  exit 2
fi
exit 0
