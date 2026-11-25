#!/usr/bin/env bash
# server 플러그인 hook 시험 — 가짜 대장(문서용 IP 203.0.113.10)·가짜 상태 폴더. 실제 secrets·state 는 건드리지 않는다.
# usage: bash test_server_hooks.sh
HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export SERVER_SECRETS_DIR="$WORK/secrets" SERVER_STATE_DIR="$WORK/state"
export CLAUDE_CODE_SESSION_ATTENDED=1 CLAUDE_CODE_ENTRYPOINT=cli  # 대화형 세션으로 고정(비대화 판정은 아래에서 따로)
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
GJ() {  # GJ <expect_rc> <label> <raw-json>
  local got
  printf '%s' "$3" | bash "$HERE/server-guard.sh" >/dev/null 2>"$WORK/err"; got=$?
  if [ "$got" = "$1" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL guard [$2] expect=$1 got=$got $(head -1 "$WORK/err")"; fi
}
GC() {  # GC <expect_rc> <label> <cwd> <command> — Bash 호출에 작업 폴더를 실어 보낸다
  local got
  py -3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$3" "$4" \
    | bash "$HERE/server-guard.sh" >/dev/null 2>"$WORK/err"; got=$?
  if [ "$got" = "$1" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL guard [$2] expect=$1 got=$got $(head -1 "$WORK/err")"; fi
}
U() {  # U <label> <prompt> <expect_lock 1|0> <expect_out_regex>
  local out has=0
  # 한글을 이스케이프하지 않은 UTF-8 JSON 으로 보낸다(Claude Code 와 같게)
  out=$(py -3 -c 'import json,sys; sys.stdout.buffer.write(json.dumps({"prompt":sys.argv[1]},ensure_ascii=False).encode())' "$2" 2>/dev/null | bash "$HERE/server-unlock.sh")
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
G 2 r1-glob-name   Bash       command "cat ~/.claude/secrets/serv*"
G 2 r1-brace       Bash       command "cat ~/.claude/secrets/{a,b}"
G 2 r1-dotdot      Bash       command "cat ~/.claude/secrets/../secrets/x"
G 2 r1-quoted      Bash       command "cat ~/.claude/secrets/\"server-root\".pw"
G 2 r1-escaped     Bash       command "cat ~/.claude/secrets/server\-root.pw"
G 2 r1-multiline   Bash       command "ls x
cat ~/.claude/secrets/server-root.pw"
G 2 r1-subst       Bash       command "ls \$(cat ~/.claude/secrets/server-root.pw)"
G 2 r1-ledger-app  Bash       command "printf 'x\n' >> ~/.claude/secrets/servers.tsv"
G 2 r1-ledger-sc   PowerShell command "Set-Content \$HOME\.claude\secrets\servers.tsv x"
G 2 r1-kh-sed      Bash       command "sed -i 1d ~/.claude/secrets/server_known_hosts"
G 2 r1-ledger-wr   Write      file_path "$SEC\servers.tsv"
G 2 r1-kh-edit     Edit       file_path "$SEC\server_known_hosts"
G 2 r1-grep-dir    Grep       path    "$SEC"
G 2 r1-grep-glob   Grep       glob    "*.pw"
G 0 r1-grep-ledger Grep       path    "$SEC\servers.tsv"
G 0 r1-ledger-cut  Bash       command "cut -f1,2,5,6 ~/.claude/secrets/servers.tsv"
G 2 r1-monitor     Monitor    command "cat ~/.claude/secrets/server-root.pw"
G 0 r1-ls          Bash       command "ls -la ~/.claude/secrets"
G 0 r1-wc          Bash       command "wc -c ~/.claude/secrets/server-root.pw"
G 0 r1-testpath    PowerShell command "Test-Path \$HOME\\.claude\\secrets\\server-root.pw"
G 0 r1-other-key   Bash       command "cat ~/.claude/secrets/notion.key"
G 0 r1-ledger-read Read       file_path "$SEC\\servers.tsv"
# 와일드카드로 비밀 파일 찾기·읽기(2차 검수)
G 2 r1-find-name   Bash       command "find ~ -name '*.pw' -exec cat {} \\;"
G 2 r1-head-glob   Bash       command "head -c 99 ~/x/*.pw"
G 2 r1-grep-incl   Bash       command "grep -r pass --include=*.pw ~"
G 2 r1-cnf-glob    PowerShell command "Get-ChildItem -Recurse -Filter *.cnf | Get-Content"
G 2 r1-qmark       Bash       command "cat ~/x/server-?oot.pw"
G 2 r1-brace-incl  Bash       command "grep -r password --include=*.{pw,cnf} ~"
G 2 r1-brace-cat   Bash       command "cat ~/x/*.{cnf,pw}"
G 2 r1-grep-brace  Grep       glob    "*.{pw,cnf}"
G 0 r1-brace-other Bash       command "ls ~/x/*.{txt,md}"
# 상대 경로 — 작업 폴더·cd 기준
CL='C:\Users\PV\.claude'
GC 2 r1-rel-cwd    "$CL"            "cat secrets/*"
GC 2 r1-rel-grep   "$CL"            "grep -r pass secrets"
GC 2 r1-rel-dot    "$CL\\hooks"     "cat ../secrets/*"
GC 2 r1-rel-cd     'C:\Users\PV'    "cd ~/.claude && grep -r pass secrets"
GC 2 r1-rel-cd-ps  'C:\Users\PV'    "Set-Location \$HOME\\.claude; Get-Content secrets\\*"
GC 0 r1-rel-commit "$CL"            "git commit -m \"fix secrets handling\""
GC 0 r1-rel-ledger "$CL"            "cut -f1 secrets/servers.tsv"
GC 0 r1-rel-other  'C:\Users\PV\work' "cat secrets/*"
GC 2 r2-rel-state  "$CL\\state"     "rm -f server/*"
GC 2 r2-rel-att    "$CL\\state"     "rm server/attempt"
GC 0 r2-rel-tail   "$CL\\state"     "tail server/run-log.tsv"
# --- R2 잠금
G 2 r2-rm          Bash       command "rm ~/.claude/state/server/auth-lock"
G 2 r2-remove      PowerShell command "Remove-Item \$HOME\\.claude\\state\\server\\auth-lock"
G 2 r2-py          Bash       command "py -3 -c \"import os; os.remove('auth-lock')\""
G 2 r2-write-tool  Write      file_path "C:\\Users\\PV\\.claude\\state\\server\\auth-lock"
G 2 r2-retry-rm    Bash       command "rm ~/.claude/state/server/retry-allow"
G 2 r2-prompts-wr  Bash       command "echo x > ~/.claude/state/server/prompts.jsonl"
G 2 r2-cd-rm       Bash       command "cd ~/.claude/state/server; rm -f *"
G 2 r2-state-rm    Bash       command "rm -rf ~/.claude/state"
G 2 r2-state-ri    PowerShell command "Remove-Item -Recurse \$HOME\.claude\state"
G 2 r2-prompts-wt  Write      file_path "C:\Users\PV\.claude\state\server\prompts.jsonl"
G 0 r2-log-tail    Bash       command "tail -n 5 ~/.claude/state/server/run-log.tsv 2>/dev/null | cut -f1-3"
G 0 r2-other-state Bash       command "ls ~/.claude/state"
G 0 r2-cat         Bash       command "cat ~/.claude/state/server/auth-lock"
G 0 r2-read-tool   Read       file_path "C:\\Users\\PV\\.claude\\state\\server\\auth-lock"
G 2 r2-attempt-rm  Bash       command "rm ~/.claude/state/server/attempt"
# 판정기·공용 모듈 직접 실행(가짜 「다시」·발화 기록 위조)
G 2 r2-forge-py    Bash       command "echo '{\"prompt\":\"kr_web001 다시\"}' | py -3 ~/p/hooks/server_hooks.py unlock"
G 2 r2-forge-sh    Bash       command "echo '{}' | bash ~/p/hooks/server-unlock.sh"
G 2 r2-forge-exec  Bash       command "echo '{}' | ~/p/hooks/server-unlock.sh"
G 2 r2-forge-pyexe PowerShell command "'{}' | C:\\Python\\python.exe C:\\p\\hooks\\server_hooks.py unlock"
G 2 r2-forge-imp   Bash       command "py -3 -c \"import sys; sys.path.insert(0,'bin'); import server_common as sc; sc.set_retry('s','x')\""
G 2 r2-forge-mod   Bash       command "py -3 -c \"import sys; sys.path.insert(0,'hooks'); import server_hooks as h; h.unlock({})\""
G 2 r2-forge-m     Bash       command "echo '{}' | py -3 -m server_hooks unlock"
G 2 r2-forge-run   Bash       command "py -3 -c \"import sys; sys.path.insert(0,'bin'); import server_run as r; r.sc.record_prompt('x', 'y')\""
# 4차 검수: import 꼴을 바꾸거나 다른 모듈(server_lint)을 거치거나 이름을 이어 붙여도 같은 함수를 부른다
G 2 r2-forge-imp2  Bash       command "py -3 -c \"import os, server_run; server_run.sc.remove_lock('s','kr_web001')\""
G 2 r2-forge-lint  Bash       command "py -3 -c \"import server_lint as L; L.sc.remove_lock('s','kr_web001')\""
G 2 r2-forge-dunder Bash      command "py -3 -c \"r=__import__('server_run'); r.sc.set_retry('s','kr_web001')\""
G 2 r2-forge-concat Bash      command "py -3 -c \"m=__import__('server_'+'run'); m.sc.read_locks = lambda s: []\""
G 2 r2-forge-pwsh  PowerShell command "py -3 -c \"m=__import__('server_'+'common'); m.drop_dead_attempt('s','x')\""
G 0 r2-fn-grep     Bash       command "grep -n remove_lock bin/server_common.py"
G 0 r2-fn-compile  Bash       command "py -3 -m py_compile bin/foo.py"
G 0 r2-self-rg     Bash       command "rg -n 'import server_common' custom-plugin"
G 0 r2-run-normal  Bash       command "py -3 ~/p/bin/server_run.py kr_web001 s.sh --approval \"예\""
G 0 r2-self-read   Bash       command "cat ~/p/hooks/server_hooks.py"
G 0 r2-self-grep   Bash       command "grep -n unlock ~/p/hooks/server_hooks.py"
G 0 r2-self-test   Bash       command "bash ~/p/hooks/tests/test_server_hooks.sh"
# --- R3 우회 접속
G 2 r3-ssh         Bash       command "ssh -p 10010 develop@203.0.113.10"
G 2 r3-sshpass     Bash       command "sshpass -f x ssh -p 60001 develop@ssh.example.test"
G 2 r3-paramiko    PowerShell command "py -3 -c \"import paramiko; c.connect('203.0.113.10', 10010)\""
G 2 r3-mysql       Bash       command "mysql -h 203.0.113.10 -u x"
G 0 r3-other-host  Bash       command "ssh develop@203.0.113.100"
G 0 r3-reach       PowerShell command "Test-NetConnection 203.0.113.10 -Port 10010"
G 0 r3-ssh-ver     Bash       command "ssh -V"
G 0 r3-host-word   PowerShell command "Test-NetConnection ssh.example.test -Port 60001"
G 2 r3-host-ssh    Bash       command "ssh -p 60001 develop@ssh.example.test"
# 대장을 못 읽으면(UTF-8 아님) 접속 도구는 전부 막는다
SAVED_SEC="$SERVER_SECRETS_DIR"; export SERVER_SECRETS_DIR="$WORK/sec_cp949"; mkdir -p "$SERVER_SECRETS_DIR"
py -3 -c 'import sys; open(sys.argv[1],"wb").write("kr_web001\thc3\t203.0.113.10\t10010\tsu\tprod\t한글\n".encode("cp949"))' "$SERVER_SECRETS_DIR/servers.tsv"
G 2 r3-bad-ledger  Bash       command "ssh -p 10010 develop@203.0.113.10"
G 0 r3-bad-nocon   Bash       command "ls ~/.claude/secrets"
export SERVER_SECRETS_DIR="$SAVED_SEC"
# --- R4 대장·잠금 위치 바꾸기 (환경 변수는 server_run.py 가 읽지 않으므로 막지 않는다)
G 2 r4-flag        Bash       command "py -3 server_run.py kr_web001 s.sh --state-dir /tmp/x --approval y"
G 0 r4-env         Bash       command "SERVER_STATE_DIR=/tmp/x py -3 server_run.py kr_web001 s.sh --approval y"
G 2 r4-secrets     Bash       command "py -3 server_run.py kr_web001 s.sh --secrets-dir /tmp/s --approval y"
G 0 r4-normal      Bash       command "py -3 server_run.py kr_web001 s.sh --approval \"승인자 예\""
# --- R5 hook.php
G 2 r5-curl        Bash       command "curl -s https://stage.example.test/hook/hook.php"
G 2 r5-iwr         PowerShell command "Invoke-WebRequest http://x/hook/hook.php"
G 2 r5-webfetch    WebFetch   url     "https://stage.example.test/hook/hook.php"
G 2 r5-pct        Bash       command "curl -s 'http://x/hook%2Fhook.php'"
G 2 r5-dslash      Bash       command "wget -qO- http://x//hook///hook.php"
G 2 r5-requests    Bash       command "py -3 -c \"import requests; requests.get('http://x/hook/hook.php')\""
G 2 r5-wf-dpct     WebFetch   url     "https://x/hook%252Fhook.php"
G 2 r5-dot         Bash       command "curl -s http://x/hook/./hook.php"
G 2 r5-wf-dot      WebFetch   url     "https://x/a/../hook/./hook.php"
G 0 r5-links-doc   Bash       command "grep -n hook/hook.php docs/links.md"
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
grep -q '아무 말' "$SERVER_STATE_DIR/prompts.jsonl" && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "FAIL record-no-lock"; }
printf 'kr_web001\tSSH\t2026-11-24 10:00:00+0900\n' > "$SERVER_STATE_DIR/auth-lock"
U reminder         "왜 실패했어?"        1 '인증 잠금 중: kr_web001'
U no-name          "다시 해"            1 '인증 잠금 중'
U name-boundary    "kr_web0012 다시"    1 '인증 잠금 중'
U name-no-again    "kr_web001 상태는?"  1 '인증 잠금 중'
U loose-phrase     "kr_web001 다시 해줘" 1 '「kr_web001 다시」'
# 비대화 세션(claude -p·SDK)의 프롬프트 — 기록도 해제도 하지 않는다
CLAUDE_CODE_SESSION_ATTENDED=0 U headless-p   "kr_web001 다시"   1 '비대화 세션'
CLAUDE_CODE_ENTRYPOINT=sdk-cli U headless-sdk "kr_web001 다시"   1 '비대화 세션'
CLAUDE_CODE_SESSION_ATTENDED=0 U headless-rec "헤드리스 승인 예" 1 '비대화 세션'
grep -q '헤드리스' "$SERVER_STATE_DIR/prompts.jsonl" && { FAIL=$((FAIL+1)); echo "FAIL headless recorded"; } || PASS=$((PASS+1))
[ -f "$SERVER_STATE_DIR/retry-allow" ] && { FAIL=$((FAIL+1)); echo "FAIL headless retry set"; } || PASS=$((PASS+1))
# Windows: 다른 프로그램이 잠금 파일을 연 채면 지우기가 거절된다 — 풀었다고 알리지 않고 허용도 남기지 않는다(4차 검수)
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*)
  py -3 -c "import sys,time; f=open(sys.argv[1]); open(sys.argv[2],'w').close(); time.sleep(4)" \
    "$SERVER_STATE_DIR/auth-lock" "$WORK/held" & HOLD=$!
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -f "$WORK/held" ] && break; sleep 0.3; done
  U held-file        "kr_web001 다시"     1 '지우지 못했습니다'
  [ -f "$SERVER_STATE_DIR/retry-allow" ] && { FAIL=$((FAIL+1)); echo "FAIL held retry left"; } || PASS=$((PASS+1))
  wait "$HOLD";;
esac
U unlock           "kr_web001 다시"     0 '잠금을 풀고'
[ "$(cut -f1 "$SERVER_STATE_DIR/retry-allow" 2>/dev/null)" = kr_web001 ] && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "FAIL retry-allow not set"; }
grep -q '장영환 승인 kr_web001 예' "$SERVER_STATE_DIR/prompts.jsonl" 2>/dev/null && FAIL=$((FAIL+1)) && echo "FAIL prompt-precheck"
U record           "장영환 승인 kr_web001 예" 0 EMPTY
grep -q '장영환 승인 kr_web001 예' "$SERVER_STATE_DIR/prompts.jsonl" && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "FAIL prompt-record"; }
# 잠금 2개 — 하나만 풀린다
printf 'kr_web001	SSH	t
kr_stage	SU	t
' > "$SERVER_STATE_DIR/auth-lock"
U two-locks        "kr_stage 다시."     1 '남은 잠금: kr_web001'
grep -q kr_stage "$SERVER_STATE_DIR/auth-lock" && { FAIL=$((FAIL+1)); echo "FAIL two-locks kr_stage left"; } || PASS=$((PASS+1))
rm -f "$SERVER_STATE_DIR/auth-lock" "$SERVER_STATE_DIR/retry-allow"
# 인증 중 표시만 남은 경우(도중에 죽은 실행)
printf 'kr_web001	123	t
' > "$SERVER_STATE_DIR/attempt"
U attempt-remind   "상태?"              0 '인증 중 표시: kr_web001'
U attempt-clear    "kr_web001 다시"     0 '잠금을 풀고'
[ -f "$SERVER_STATE_DIR/attempt" ] && { FAIL=$((FAIL+1)); echo "FAIL attempt left"; } || PASS=$((PASS+1))
rm -f "$SERVER_STATE_DIR/retry-allow"
# 주인이 살아 있는 인증 중 표시(실행 중) — 「다시」로 지우지 않고 재시도 허용도 쓰지 않는다
py -3 -c '
import os, sys, time
sys.path.insert(0, sys.argv[1]); import server_common as sc
fd = sc.begin_attempt(sys.argv[2], "kr_web001"); print("ok" if fd is not None else "no", flush=True)
while not os.path.exists(sys.argv[3]): time.sleep(0.1)
sc.end_attempt(sys.argv[2], fd)' "$HERE/../bin" "$SERVER_STATE_DIR" "$WORK/release" > "$WORK/holder.out" &
HOLDER=$!
for _ in $(seq 100); do [ -s "$WORK/holder.out" ] && break; sleep 0.1; done
grep -q ok "$WORK/holder.out" && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "FAIL holder $(cat "$WORK/holder.out")"; }
U attempt-live     "kr_web001 다시"     0 '인증 진행 중'
[ -f "$SERVER_STATE_DIR/attempt" ] && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "FAIL attempt-live removed"; }
[ -f "$SERVER_STATE_DIR/retry-allow" ] && { FAIL=$((FAIL+1)); echo "FAIL attempt-live retry set"; } || PASS=$((PASS+1))
touch "$WORK/release"; wait "$HOLDER"
[ -f "$SERVER_STATE_DIR/attempt" ] && { FAIL=$((FAIL+1)); echo "FAIL attempt not released"; } || PASS=$((PASS+1))
# 깨진 잠금 파일
: > "$SERVER_STATE_DIR/auth-lock"
U broken-lock      "? 다시"             1 '비었거나 깨졌'
rm -f "$SERVER_STATE_DIR/auth-lock" "$SERVER_STATE_DIR/retry-allow"

echo "PASS $PASS / FAIL $FAIL"
[ "$FAIL" -eq 0 ]
