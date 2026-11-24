#!/usr/bin/env bash
# server 플러그인 hook 시험 — 가짜 대장(문서용 IP 203.0.113.10)·가짜 상태 폴더. 실제 secrets·state 는 건드리지 않는다.
# usage: bash test_server_hooks.sh
HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export SERVER_SECRETS_DIR="$WORK/secrets" SERVER_STATE_DIR="$WORK/state"
mkdir -p "$SERVER_SECRETS_DIR" "$SERVER_STATE_DIR"
printf '# name\tgroup\thost\tport\tmode\tenv\nkr_web001\thc3\t203.0.113.10\t10010\tsu\tprod\nkr_stage\thc3\tssh.example.test\t60001\tsu\tdev\n' \
  > "$SERVER_SECRETS_DIR/servers.tsv"
PASS=0; FAIL=0

json() {  # json <tool> <field> <value>
  py -3 -c 'import json,sys; print(json.dumps({"tool_name":sys.argv[1],"tool_input":{sys.argv[2]:sys.argv[3]}}))' "$1" "$2" "$3"
}
G() {  # G <expect_rc> <label> <tool> <field> <value>
  local got
  json "$3" "$4" "$5" | bash "$HERE/server-guard.sh" >/dev/null 2>"$WORK/err"; got=$?
  if [ "$got" = "$1" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL guard [$2] expect=$1 got=$got $(head -1 "$WORK/err")"; fi
}
U() {  # U <label> <prompt> <expect_lock 1|0> <expect_out_regex>
  local out has=0
  out=$(py -3 -c 'import json,sys; print(json.dumps({"prompt":sys.argv[1]}))' "$2" 2>/dev/null | bash "$HERE/server-unlock.sh")
  [ -f "$SERVER_STATE_DIR/auth-lock" ] && has=1
  if [ "$has" = "$3" ] && { [ "$4" = EMPTY ] && [ -z "$out" ] || printf '%s' "$out" | grep -qE "$4"; }; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL unlock [$1] lock=$has out=$out"; fi
}
SEC='C:\Users\PV\.claude\secrets'

# --- R1 비밀 파일
G 2 r1-cat         Bash       command "cat ~/.claude/secrets/server-root.pw"
G 2 r1-gc          PowerShell command "Get-Content \$HOME\\.claude\\secrets\\server-develop.pw"
G 2 r1-perserver   Bash       command "type $SEC\\root@kr_web001.pw"
G 2 r1-dbcnf       Bash       command "mysql --defaults-extra-file=db-kr-prod.cnf -e 'select 1'"
G 2 r1-glob        Bash       command "cat ~/.claude/secrets/*"
G 2 r1-dir-grep    Bash       command "grep -r pass ~/.claude/secrets"
G 2 r1-chain       Bash       command "ls ~/.claude/secrets/server-root.pw && cat ~/.claude/secrets/server-root.pw"
G 2 r1-read-tool   Read       file_path "$SEC\\root@kr_web001.pw"
G 2 r1-write-tool  Write      file_path "$SEC\\server-root.pw"
G 0 r1-ls          Bash       command "ls -la ~/.claude/secrets"
G 0 r1-wc          Bash       command "wc -c ~/.claude/secrets/server-root.pw"
G 0 r1-testpath    PowerShell command "Test-Path \$HOME\\.claude\\secrets\\server-root.pw"
G 0 r1-other-key   Bash       command "cat ~/.claude/secrets/notion.key"
G 0 r1-ledger-read Read       file_path "$SEC\\servers.tsv"
# --- R2 잠금
G 2 r2-rm          Bash       command "rm ~/.claude/state/server/auth-lock"
G 2 r2-remove      PowerShell command "Remove-Item \$HOME\\.claude\\state\\server\\auth-lock"
G 2 r2-py          Bash       command "py -3 -c \"import os; os.remove('auth-lock')\""
G 2 r2-write-tool  Write      file_path "C:\\Users\\PV\\.claude\\state\\server\\auth-lock"
G 0 r2-cat         Bash       command "cat ~/.claude/state/server/auth-lock"
G 0 r2-read-tool   Read       file_path "C:\\Users\\PV\\.claude\\state\\server\\auth-lock"
# --- R3 우회 접속
G 2 r3-ssh         Bash       command "ssh -p 10010 develop@203.0.113.10"
G 2 r3-sshpass     Bash       command "sshpass -f x ssh -p 60001 develop@ssh.example.test"
G 2 r3-paramiko    PowerShell command "py -3 -c \"import paramiko; c.connect('203.0.113.10', 10010)\""
G 2 r3-mysql       Bash       command "mysql -h 203.0.113.10 -u x"
G 0 r3-other-host  Bash       command "ssh develop@203.0.113.100"
G 0 r3-reach       PowerShell command "Test-NetConnection 203.0.113.10 -Port 10010"
G 0 r3-ssh-ver     Bash       command "ssh -V"
# --- R4 대장·잠금 위치 바꾸기
G 2 r4-flag        Bash       command "py -3 server_run.py kr_web001 s.sh --state-dir /tmp/x --approval y"
G 2 r4-env         Bash       command "SERVER_STATE_DIR=/tmp/x py -3 server_run.py kr_web001 s.sh --approval y"
G 2 r4-secrets     Bash       command "py -3 server_run.py kr_web001 s.sh --secrets-dir /tmp/s --approval y"
G 0 r4-normal      Bash       command "py -3 server_run.py kr_web001 s.sh --approval \"승인자 예\""
# --- R5 hook.php
G 2 r5-curl        Bash       command "curl -s https://stage.example.test/hook/hook.php"
G 2 r5-iwr         PowerShell command "Invoke-WebRequest http://x/hook/hook.php"
G 2 r5-webfetch    WebFetch   url     "https://stage.example.test/hook/hook.php"
G 0 r5-grep        Bash       command "grep -n hook/hook.php notes.md"
# --- 빠른 길·깨진 입력
G 0 fast-path      Bash       command "git status"
G 0 read-normal    Read       file_path "C:\\Users\\PV\\notes.md"
if printf 'not json cat server-root.pw' | bash "$HERE/server-guard.sh" 2>/dev/null; then FAIL=$((FAIL+1)); echo "FAIL guard [bad-json]"; else PASS=$((PASS+1)); fi
# --- python 판정기 고장 → 백스톱
if json Bash command "cat x/server-root.pw" | HOOK_PY=false bash "$HERE/server-guard.sh" 2>/dev/null; then FAIL=$((FAIL+1)); echo "FAIL backstop-block"; else PASS=$((PASS+1)); fi
if json Bash command "ssh -V" | HOOK_PY=false bash "$HERE/server-guard.sh" 2>/dev/null; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL backstop-pass"; fi

# --- 잠금 해제
U no-lock          "아무 말"            0 EMPTY
printf 'kr_web001\tSSH\t2026-11-24 10:00:00+0900\n' > "$SERVER_STATE_DIR/auth-lock"
U reminder         "왜 실패했어?"        1 '인증 잠금 중: kr_web001'
U no-name          "다시 해"            1 '인증 잠금 중'
U name-boundary    "kr_web0012 다시"    1 '인증 잠금 중'
U name-no-again    "kr_web001 상태는?"  1 '인증 잠금 중'
U unlock           "kr_web001 다시"     0 '잠금 해제'

echo "PASS $PASS / FAIL $FAIL"
[ "$FAIL" -eq 0 ]
