#!/usr/bin/env bash
# worktree-enforce.sh Bash 모드 — 같은 명령 안 단독 리터럴 대입 변수 치환(bash-mutation-parse.py literal_vars) 검증.
#
# 통과 케이스가 대조군이다. 차단 케이스는 값을 면제 경로 D 로 고정하고 형태만 바꾼다 —
# 차단 사유가 경로가 아니라 "믿을 수 없는 형태" 임을 가른다. 통과 케이스가 2 면 파서가 안 붙은 것이다.
set -uo pipefail

HOOK="${1:-$(cd "$(dirname "$0")/.." && pwd)/worktree-enforce.sh}"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
check() {
  if [ "$2" = "$3" ]; then printf '   PASS %s (exit=%s)\n' "$1" "$3"; pass=$((pass+1))
  else printf '   FAIL %s — 기대 exit=%s 실제 exit=%s\n' "$1" "$2" "$3"; fail=$((fail+1)); fi
}

# cwd = 비면제 git 레포. 미해석이면 cwd 기준으로 떨어져 차단된다
A="$TMP/repo-a"; mkdir -p "$A/src"
git -C "$A" init -q 2>/dev/null
printf 'x\n' > "$A/src/f.txt"
git -C "$A" add src/f.txt 2>/dev/null
git -C "$A" -c user.email=t@t -c user.name=t commit -qm init 2>/dev/null
D="$TMP/h/.claude/docs/x"          # */.claude/docs/* 면제 매칭

run_bash() { # $1 명령
  local cmd; cmd=$(python -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$1")
  printf '{"session_id":"wtvl-1","tool_name":"Bash","cwd":"%s","tool_input":{"command":%s}}' "$A" "$cmd" \
  | (cd "$A" && bash "$HOOK") > "$TMP/o.txt" 2>&1
  echo $?
}

echo "== 통과 — 단독 리터럴 대입 (대조군) =="
check "① N=D; mkdir -p \$N/lib"            0 "$(run_bash "N=$D; mkdir -p \$N/lib")"
check "② \"\${N}/lib\""                     0 "$(run_bash "N=$D; mkdir -p \"\${N}/lib\"")"
check "③ N=D && touch \"\$N/a\""            0 "$(run_bash "N=$D && touch \"\$N/a\"")"
check "⑯ 리다이렉트 > \$D/run.log"           0 "$(run_bash "D=/c/Users/PV/.claude/docs/x; echo hi > \$D/run.log")"

echo "== 차단 — 치환 후 레포 경로 =="
check "④ N=레포 경로"                        2 "$(run_bash "N=$A/src; mkdir \$N/x")"

echo "== 차단 — 믿을 수 없는 형태 (값은 면제 경로 D) =="
check "⑤ false || N=D"                       2 "$(run_bash "false || N=$D; mkdir \$N/a")"
check "⑥ read N"                             2 "$(run_bash "N=$D; read N; mkdir \$N/a")"
check "⑦ for N in"                           2 "$(run_bash "N=$D; for N in a; do :; done; mkdir \$N/a")"
check "⑧ 재대입"                             2 "$(run_bash "N=$D; N=$A; mkdir \$N/a")"
check "⑨ 사용이 대입보다 먼저"               2 "$(run_bash "mkdir \$N/a; N=$D")"
check "⑩ 서브셸 (N=D)"                       2 "$(run_bash "(N=$D); mkdir \$N/a")"
check "⑪ source"                             2 "$(run_bash "N=$D; source x.sh; mkdir \$N/a")"
check "⑫ 값에 .."                            2 "$(run_bash "N=$D/../../../repo-a; mkdir \$N/a")"
check "⑬ env-prefix N=D mkdir"               2 "$(run_bash "N=$D mkdir \$N/a")"
check "⑭ 값에 \$HOME"                        2 "$(run_bash "N=\$HOME/.claude/docs/x; mkdir \$N/a")"
check "⑮ S=\$(pwd) 자리표"                   2 "$(run_bash "S=\$(pwd); mkdir \$S/a")"
check "⑰ 작은따옴표 '\$N/b'"                 2 "$(run_bash "N=$D; echo x > '\$N/b'")"
check "⑱ 이스케이프 \\\$N/b"                 2 "$(run_bash "N=$D; echo x > \\\$N/b")"
check "⑲ if/then 안 대입"                    2 "$(run_bash "if true; then
N=$D
fi; mkdir \$N/a")"
check "⑳ \$(N=D) 안쪽 대입"                  2 "$(run_bash "echo \$(N=$D); mkdir \$N/a")"
check "㉑ \$N_x · \${N:-x}"                  2 "$(run_bash "N=$D; mkdir \$N_x/a \${N:-x}/b")"

echo
echo "===== PASS $pass / FAIL $fail ====="
[ "$fail" -eq 0 ]
