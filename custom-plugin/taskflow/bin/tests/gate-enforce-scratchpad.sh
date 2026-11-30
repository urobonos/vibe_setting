#!/usr/bin/env bash
# gate-enforce.sh plan-before 게이트의 세션 scratchpad 면제 검증.
# 핵심 질문 = "이 세션 scratchpad 만 열리는가" — 다른 세션 폴더 · 비슷한 이름 · 레포 파일은 막혀야 한다.
set -uo pipefail

HOOK="${1:-$(cd "$(dirname "$0")/../.." && pwd)/hooks/gate-enforce.sh}"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
check() {
  if [ "$2" = "$3" ]; then printf '   PASS %s (exit=%s)\n' "$1" "$3"; pass=$((pass+1))
  else printf '   FAIL %s — 기대 exit=%s 실제 exit=%s\n' "$1" "$2" "$3"; fail=$((fail+1)); fi
}
# REGISTRY 에 없을 SID — 계획 문서로 통과하지 않게. 파일은 만들지 않는다(훅은 경로만 본다)
SID="cccccccc-1111-2222-3333-444444444444"
run_hook() { # $1 대상
  : > "/tmp/claude_gate_$SID"
  printf '{"session_id":"%s","tool_name":"Write","cwd":"%s","tool_input":{"file_path":"%s"}}' "$SID" "$TMP" "$1" \
  | env -u THINK_ONESHOT_RUN_DIR bash "$HOOK" > "$TMP/o.txt" 2>&1
  local rc=$?
  rm -f "/tmp/claude_gate_$SID" "/tmp/claude_code_touched_$SID"
  echo $rc
}
SP="C:/Users/PV/AppData/Local/Temp/claude/db37eb9f4c5bcf19/$SID/scratchpad"

echo "== 1. 이 세션 scratchpad → 통과 =="
check "scratchpad .sql" 0 "$(run_hook "$SP/hermes_render/schema.sql")"
check "scratchpad .py" 0 "$(run_hook "$SP/scan.py")"
check "/c/ 꼴 · 대문자" 0 "$(run_hook "/C/USERS/PV/APPDATA/LOCAL/TEMP/CLAUDE/db37eb9f4c5bcf19/${SID^^}/SCRATCHPAD/a.sql")"

echo "== 2. 다른 경로 → 차단 =="
check "다른 세션 scratchpad" 2 "$(run_hook "C:/Users/PV/AppData/Local/Temp/claude/db37eb9f4c5bcf19/dddddddd-0000-0000-0000-000000000000/scratchpad/a.sql")"
check "세션 id 접두만 같음" 2 "$(run_hook "C:/Users/PV/AppData/Local/Temp/claude/db37eb9f4c5bcf19/${SID}x/scratchpad/a.sql")"
check "scratchpad 아닌 세션 폴더" 2 "$(run_hook "C:/Users/PV/AppData/Local/Temp/claude/db37eb9f4c5bcf19/$SID/tasks/a.sql")"
check "레포 코드" 2 "$(run_hook "C:/Works/hongcafe_local_athena/app/Foo.php")"
check "레포 안 같은 이름 꼴" 2 "$(run_hook "C:/Works/x/appdata/local/temp/claude/p/$SID/scratchpad-not/a.sql")"

echo
echo "===== PASS $pass / FAIL $fail ====="
[ "$fail" -eq 0 ]
