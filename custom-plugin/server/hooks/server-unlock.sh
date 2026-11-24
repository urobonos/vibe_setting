#!/usr/bin/env bash
# server 플러그인 UserPromptSubmit — 발화 기록(승인 문구 대조용) + 인증 잠금 알림·해제. 판정은 server_hooks.py unlock.
# python 을 못 찾으면 아무것도 하지 않는다: 발화가 기록되지 않아 승인 대조가 실패하고(끝 코드 12), 잠금은 그대로 → 안전 쪽.
STDIN_DATA="$(cat)"
# shellcheck source=server-py.sh
. "$(dirname "$0")/server-py.sh"
[ -n "${HOOK_PY:-}" ] || exit 0
T=""; command -v timeout >/dev/null 2>&1 && T="timeout 4"
printf '%s' "$STDIN_DATA" | $T "$HOOK_PY" "$SERVER_HOOK_DIR/server_hooks.py" unlock
exit 0
