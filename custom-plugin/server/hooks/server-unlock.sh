#!/usr/bin/env bash
# server 플러그인 UserPromptSubmit — 인증 잠금 알림·해제. 판정은 server_hooks.py unlock.
# 잠금이 없으면 python 을 띄우지 않는다. python 을 못 찾으면 아무것도 하지 않는다(잠금은 그대로 → 안전 쪽).
# shellcheck source=/dev/null
. "$HOME/.claude/hooks/lib/hook-input.sh"
hook_init
STATE="${SERVER_STATE_DIR:-$HOME/.claude/state/server}"
[ -f "$STATE/auth-lock" ] || exit 0
hook_read_stdin
resolve_python
[ -n "${HOOK_PY:-}" ] || exit 0
printf '%s' "$STDIN_DATA" | "$HOOK_PY" "$(cd "$(dirname "$0")" && pwd)/server_hooks.py" unlock
exit 0
