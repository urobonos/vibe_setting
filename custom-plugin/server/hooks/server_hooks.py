#!/usr/bin/env python3
"""server 플러그인 hook 판정 — stdin 에 hook JSON.

  guard  (PreToolUse: Bash·PowerShell·WebFetch·Read·Write·Edit·MultiEdit) — 막으면 stderr + exit 2
    R1 비밀 파일(server-*.pw · root@/develop@*.pw · db-*.cnf) 읽기·쓰기. 단독 ls·stat·wc -c·Test-Path 는 허용
    R2 auth-lock 을 바꾸는 명령(읽기만 허용). 잠금은 unlock 모드만 지운다
    R3 대장 host 로 접속 도구(ssh·scp·sshpass·plink·paramiko·expect·mysql 등) 직접 호출 — server_run.py 로만
    R4 server_run.py 에 --state-dir·--secrets-dir·SERVER_STATE_DIR·SERVER_SECRETS_DIR — 잠금·대장 우회
    R5 /hook/hook.php 를 URL 로 호출(배포가 돌 수 있음 — 인계 묶음 00 §3-1)
  unlock (UserPromptSubmit) — 잠금이 있으면 알림, 발화에 「다시」+ 잠긴 이름이 같이 있으면 잠금을 지운다(1회)

규칙 원문: 인계 묶음 00 §3·§5-2, 03 §6.1. 대장·잠금 위치는 bin/server_run.py 와 같다.
"""
import json
import os
import re
import sys

HOME = os.path.expanduser("~")
SECRETS = os.environ.get("SERVER_SECRETS_DIR") or os.path.join(HOME, ".claude", "secrets")
STATE = os.environ.get("SERVER_STATE_DIR") or os.path.join(HOME, ".claude", "state", "server")
LOCK = os.path.join(STATE, "auth-lock")

SECRET_RE = re.compile(r"(?:server-[\w.-]*|(?:root|develop)@[\w.-]+)\.pw\b|\bdb-[\w.-]+\.cnf\b", re.I)
SECRETS_DIR_RE = re.compile(r"secrets[\\/]+(?:\*|\[)|secrets[\\/]*(?=[\s\"';|)]|$)", re.I)
META_ONLY_RE = re.compile(
    r"^\s*\(?\s*(?:ls|stat|wc\s+-c|test\s+-[sfe]|\[\s+-[sfe]|Test-Path|Get-Item|Get-ChildItem|dir)\b[^|;&<>`]*$", re.I)
LOCK_READ_RE = re.compile(r"^\s*(?:cat|type|Get-Content|gc|ls|dir|stat|Test-Path)\b[^|;&<>`]*$", re.I)
CONNECT_RE = re.compile(
    r"\b(?:ssh|scp|sftp|sshpass|plink|pscp|putty|kitty|paramiko|asyncssh|fabric|expect|mysql|mysqldump|mysqlsh"
    r"|rsync|telnet|New-SSHSession|Invoke-SSHCommand)\b", re.I)
URL_TOOL_RE = re.compile(r"\b(?:curl|wget|Invoke-WebRequest|iwr|Invoke-RestMethod|irm|http)\b|https?://", re.I)
OVERRIDE_RE = re.compile(r"--state-dir|--secrets-dir|SERVER_STATE_DIR|SERVER_SECRETS_DIR")


def block(rule, msg):
    print(f"[server-guard {rule}] {msg}", file=sys.stderr)
    sys.exit(2)


def ledger_hosts():
    path = os.path.join(SECRETS, "servers.tsv")
    hosts = set()
    try:
        with open(path, encoding="utf-8-sig") as f:
            for line in f:
                col = line.rstrip("\r\n").split("\t")
                if len(col) >= 3 and not line.lstrip().startswith("#") and col[2].strip():
                    hosts.add(col[2].strip())
    except OSError:
        pass
    return hosts


def guard(data):
    tool = data.get("tool_name", "")
    ti = data.get("tool_input") or {}
    if tool in ("Read", "Write", "Edit", "MultiEdit", "NotebookEdit"):
        path = str(ti.get("file_path") or ti.get("notebook_path") or "")
        base = re.split(r"[\\/]", path)[-1]
        if SECRET_RE.search(base):
            block("R1", f"서버 비밀 파일은 열거나 쓰지 않는다({base}). 값 확인은 길이만, 만들기는 사용자가 직접.")
        if tool != "Read" and base == "auth-lock":
            block("R2", "인증 잠금은 사용자 「<이름> 다시」로만 풀린다. 재시도하지 말고 보고.")
        return
    if tool == "WebFetch":
        if "hook/hook.php" in str(ti.get("url", "")).lower():
            block("R5", "/hook/hook.php 는 URL 로 부르지 않는다(배포가 돌 수 있음). 서버 안 파일 읽기는 승인 뒤 server_run.py 로.")
        return
    if tool not in ("Bash", "PowerShell"):
        return
    cmd = str(ti.get("command", ""))

    if (SECRET_RE.search(cmd) or SECRETS_DIR_RE.search(cmd)) and not META_ONLY_RE.match(cmd):
        block("R1", "서버 비밀 파일·secrets 폴더 통째 읽기는 막는다. 확인은 단독 ls·stat·wc -c·Test-Path 로 길이만.")
    if "auth-lock" in cmd and not LOCK_READ_RE.match(cmd):
        block("R2", "인증 잠금 파일은 바꾸지 않는다. 사용자가 「<이름> 다시」라고 해야 풀린다.")
    if "server_run" in cmd and OVERRIDE_RE.search(cmd):
        block("R4", "server_run.py 의 대장·잠금 위치는 바꾸지 않는다(시험은 bin/tests/test_server_run.ps1).")
    if CONNECT_RE.search(cmd):
        for h in ledger_hosts():
            if re.search(r"(?<![\w.-])" + re.escape(h) + r"(?![\w-]|\.\d)", cmd):
                block("R3", "대장 서버로는 server_run.py <이름> 으로만 접속한다(인증 1회·잠금·승인 기록이 거기 있음).")
    if "hook/hook.php" in cmd.lower() and URL_TOOL_RE.search(cmd):
        block("R5", "/hook/hook.php 는 URL 로 부르지 않는다(배포가 돌 수 있음).")


def unlock(data):
    if not os.path.exists(LOCK):
        return
    try:
        with open(LOCK, encoding="utf-8") as f:
            name, kind, when = (f.read().strip().split("\t") + ["", "", ""])[:3]
    except OSError:
        return
    prompt = str(data.get("prompt", ""))
    if name and "다시" in prompt and re.search(r"(?<![\w-])" + re.escape(name) + r"(?![\w-])", prompt):
        os.remove(LOCK)
        print(f"[server] 인증 잠금 해제 — 사용자 발화에 「{name}」「다시」. 1회만 재시도한다. "
              f"다시 실패하면 접속층이 다시 잠근다.")
        return
    print(f"[server] 인증 잠금 중: {name} {kind} 실패 ({when}). 사용자가 「{name} 다시」라고 하기 전에는 "
          f"어느 서버도 접속하지 않는다(계정 잠김 방지 — 인계 묶음 00 §3-3).")


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    raw = sys.stdin.read()
    try:
        data = json.loads(raw or "{}")
    except ValueError:  # 가드는 원문 전체를 명령으로 보고 판정한다(fail-closed 쪽)
        data = {"tool_name": "Bash", "tool_input": {"command": raw}}
    if mode == "guard":
        guard(data)
    elif mode == "unlock":
        unlock(data)


if __name__ == "__main__":
    main()
