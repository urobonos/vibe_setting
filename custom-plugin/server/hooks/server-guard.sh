#!/usr/bin/env bash
# server 플러그인 PreToolUse 가드 — 판정은 server_hooks.py guard (규칙 R1~R5 는 그 파일 머리).
# 빠른 길: 입력에 관련 낱말이 하나도 없으면 python 을 띄우지 않고 통과한다.
# python 을 못 찾거나 판정기가 죽으면 grep 백스톱으로 비밀 파일·secrets·상태 폴더·hook.php 를 막는다(fail-closed).
# 글로벌 lib 가 없어도 돈다(플러그인만 옮겨 써도 가드가 열리지 않게).
STDIN_DATA="$(cat)"
LIB="$HOME/.claude/hooks/lib/hook-input.sh"
if [ -f "$LIB" ]; then
  # shellcheck source=/dev/null
  . "$LIB"
  hook_init
fi

TRIGGER='\.pw|\.cnf|secrets|auth-lock|retry-allow|prompts\.jsonl|state[\/]+server|\.claude[\/]+state|hook.*php|php.*hook|%[0-9a-fA-F]{2}|server_run|ssh|scp|sftp|plink|putty|paramiko|expect|mysql|rsync|telnet|kitty|fabric|"Grep"'
printf '%s' "$STDIN_DATA" | grep -qiE "$TRIGGER" || exit 0

if command -v resolve_python >/dev/null 2>&1; then
  resolve_python
else
  HOOK_PY="${HOOK_PY:-}"
  if [ -z "$HOOK_PY" ]; then
    for _c in py python3 python; do
      command -v "$_c" >/dev/null 2>&1 && "$_c" -c pass >/dev/null 2>&1 && { HOOK_PY="$_c"; break; }
    done
  fi
fi
HERE="$(cd "$(dirname "$0")" && pwd)"
if [ -n "${HOOK_PY:-}" ]; then
  # timeout 으로 감싼다 — hook 이 죽어도 python 손자가 남지 않게(hook-input.sh HOOK_PY_TIMEOUT 설명)
  T=""; command -v timeout >/dev/null 2>&1 && T="timeout 8"
  printf '%s' "$STDIN_DATA" | $T "$HOOK_PY" "$HERE/server_hooks.py" guard
  rc=$?
  if [ "$rc" -eq 0 ] || [ "$rc" -eq 2 ]; then exit "$rc"; fi
  echo "[server-guard] 판정기 오류(rc=$rc) — 백스톱으로 판정합니다." >&2
fi
if printf '%s' "$STDIN_DATA" | grep -qiE '(server-[A-Za-z0-9_.-]*|(root|develop)@[A-Za-z0-9_.-]+)\.pw|db-[A-Za-z0-9_.-]+\.cnf|secrets[\/]|state[\/]+server|auth-lock|retry-allow|hook.*hook\.php'; then
  echo "[server-guard] python 판정 불가 — 비밀 파일·secrets·상태 폴더·hook.php 를 언급하는 호출은 막습니다(백스톱)." >&2
  exit 2
fi
exit 0
