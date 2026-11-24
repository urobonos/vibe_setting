# server 플러그인 hook 공용 — 두 hook 이 STDIN_DATA 를 읽은 뒤 source 한다. HOOK_PY 를 정한다.
# 전역 lib(hook-input.sh)이 있으면 그 resolve_python(Store 별칭 회피 포함)을 쓰고, 없으면 자체로 찾는다
# — 플러그인만 옮겨 써도 hook 이 열리지 않게. 못 찾으면 HOOK_PY 는 빈 값.
LIB="$HOME/.claude/hooks/lib/hook-input.sh"
if [ -f "$LIB" ]; then
  # shellcheck source=/dev/null
  . "$LIB"
  hook_init
fi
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
SERVER_HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
