#!/usr/bin/env bash
# server 플러그인 PreToolUse 가드 — 판정은 server_hooks.py guard (규칙 R1~R5 는 그 파일 머리).
# 빠른 길: 입력에 관련 낱말이 하나도 없으면 python 을 띄우지 않고 통과한다.
# python 을 못 찾거나 판정기가 죽으면 grep 백스톱으로 비밀 파일·secrets·상태 폴더·hook.php 를 막는다(fail-closed).
STDIN_DATA="$(cat)"

TRIGGER='\.pw|\.cnf|[{,](pw|cnf)[,}]|secrets|auth-lock|retry-allow|attempt|prompts\.jsonl|state[\/]+server|\.claude[\/]+state|server_hooks|server_common|server-unlock|server-guard|hook.*php|php.*hook|%[0-9a-fA-F]{2}|server_run|server_lint|_locks?\b|_retry\b|_prompts?\b|approval_check|said_recently|is_yes|unattended|ssh|scp|sftp|plink|putty|paramiko|expect|mysql|rsync|telnet|kitty|fabric|"Grep"'
printf '%s' "$STDIN_DATA" | grep -qiE "$TRIGGER" || exit 0

# shellcheck source=server-py.sh
. "$(dirname "$0")/server-py.sh"
if [ -n "${HOOK_PY:-}" ]; then
  # timeout 으로 감싼다 — hook 이 죽어도 python 손자가 남지 않게(hook-input.sh HOOK_PY_TIMEOUT 설명)
  T=""; command -v timeout >/dev/null 2>&1 && T="timeout 8"
  printf '%s' "$STDIN_DATA" | $T "$HOOK_PY" "$SERVER_HOOK_DIR/server_hooks.py" guard
  rc=$?
  if [ "$rc" -eq 0 ] || [ "$rc" -eq 2 ]; then exit "$rc"; fi
  echo "[server-guard] 판정기 오류(rc=$rc) — 백스톱으로 판정합니다." >&2
fi
if printf '%s' "$STDIN_DATA" | grep -qiE '\.pw|\.cnf|[{,](pw|cnf)[,}]|secrets[\/]|state[\/]+server|server[\/]+attempt|auth-lock|retry-allow|server_hooks|server_common|hook.*hook\.php'; then
  echo "[server-guard] python 판정 불가 — 비밀 파일·secrets·상태 폴더·판정기·hook.php 를 언급하는 호출은 막습니다(백스톱)." >&2
  exit 2
fi
exit 0
