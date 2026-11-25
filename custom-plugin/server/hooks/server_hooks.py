#!/usr/bin/env python3
"""server 플러그인 hook 판정 — stdin 에 hook JSON.

  guard  (PreToolUse) — 막으면 stderr + exit 2
    R1 서버 비밀(server-*.pw · root@/develop@*.pw · db-*.cnf · *.pw/*.cnf 와일드카드) 읽기·쓰기, secrets 폴더 통째·
       와일드카드 읽기(상대 경로는 작업 폴더·cd 대상 기준으로 풀어 본다), 대장(servers.tsv)·server_known_hosts 쓰기.
       단독 ls·stat·wc -c·Test-Path 는 허용
    R2 상태 폴더(state/server: 잠금·인증 중 표시·재시도 허용·발화 기록·실행 기록)를 바꾸는 명령 — 읽기만 허용.
       상태를 바꾸는 판정기·공용 모듈(server_hooks.py·server_common)을 직접 실행하는 것도 막는다(가짜 「다시」 방지)
    R3 대장 host 로 접속 도구(ssh·scp·sshpass·plink·paramiko·expect·mysql 등) 직접 호출 — server_run.py 로만.
       대장을 못 읽으면(인코딩 등) 접속 도구 호출을 전부 막는다
    R4 server_run.py 에 --state-dir·--secrets-dir — 잠금·대장 우회(시험 전용 인자)
    R5 /hook/hook.php 를 URL 로 호출(배포가 돌 수 있음 — 인계 묶음 00 §3-1). %2F·//·./ 같은 변형 포함
  unlock (UserPromptSubmit) — 발화를 state/prompts.jsonl 에 남기고(승인 문구 대조용),
    잠금(또는 주인이 죽은 인증 중 표시)이 있을 때 발화가 정확히 「<그 이름> 다시」면 풀고 그 이름 1회만 허용한다.
    주인이 살아 있는 인증 중 표시(실행 중)는 건드리지 않는다.

목적은 실수 방지다. 변수·인코딩으로 일부러 돌아가는 호출은 못 막는다 — 주 방어선은 server_run.py 의 잠금과 승인.
규칙 원문: 인계 묶음 00 §3·§5-2, 03 §6.1. 경로·상태 파일은 bin/server_common.py.
"""
import json
import os
import re
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "bin"))
import server_common as sc  # noqa: E402

# 환경 변수는 hook 시험 전용(hook 프로세스는 Claude Code 의 환경을 물려받는다 — 도구 명령으로는 못 바꾼다)
SECRETS = os.environ.get("SERVER_SECRETS_DIR") or sc.SECRETS_DEFAULT
STATE = os.environ.get("SERVER_STATE_DIR") or sc.STATE_DEFAULT

SECRET_RE = re.compile(r"(?:server-[\w.-]*|(?:root|develop)@[\w.-]+)\.pw\b|\bdb-[\w.-]+\.cnf\b", re.I)
SECRET_EXT_RE = re.compile(r"\.(?:\{[^}\s]*)?\b(?:pw|cnf)\b", re.I)  # .pw · .cnf · .{pw,cnf} · .{x,cnf}
SECRET_GLOB_RE = re.compile(r"[*?\[{][^\s;|&<>()]*" + SECRET_EXT_RE.pattern, re.I)  # *.pw · s?.pw · *.{pw,cnf} · --include=*.pw
META_ONLY_RE = re.compile(
    r"^\s*(?:ls|stat|wc\s+-c|test\s+-[sfe]|\[\s+-[sfe]|test-path|get-item|get-childitem|dir)\b[^|;&<>`()\r\n]*$", re.I)
READ_CMD_RE = re.compile(r"\s*(?:cat|type|get-content|gc|ls|dir|stat|test-path|head|tail|wc|cut|grep|"
                         r"get-childitem|get-item|select-string)\b")
SINK_RE = re.compile(r"\d*>\s*(?:/dev/null|\$null)|\d*>&\d")
WRITE_RE = re.compile(
    r">|\b(?:tee|sed\s+-\S*i|set-content|add-content|out-file|mv|cp|rm|remove-item|move-item|copy-item|"
    r"rename-item|new-item|ni|del|erase|ri|mi|cpi|sc|ac|clear-content|truncate|dd|perl\s+-\S*i|python3?|py)\b")
DELETE_RE = re.compile(r"\b(?:rm|rmdir|rd|del|erase|ri|remove-item|mv|move-item|mi|rename-item|ren)\b")
STATE_NAMES_RE = re.compile(r"auth-lock|retry-allow|prompts\.jsonl|run-log\.tsv|server/+attempt\b")
# 판정기·공용 모듈: 파일 경로로 부르든(server_hooks.py) 모듈로 부르든(import server_hooks · -m server_hooks ·
# import server_run → .sc) 같은 것이다. 접속층을 스크립트 경로로 부르는 정상 실행(server_run.py)은 걸지 않는다.
SELF_RE = re.compile(r"(?<![\w-])(?:server_hooks|server_common|server-unlock\.sh|server-guard\.sh)\b"
                     r"|(?<![\w-])server_(?:run|lint)\b(?!\.py)")  # .py 없는 모듈 이름 = import·-m·__import__ 꼴
# 모듈 이름을 이어 붙여 불러도(__import__('server_'+'run')) 결국 부르는 것은 잠금·승인 함수다 — 해석기와 함께 나오면 막는다.
STATE_FN_RE = re.compile(r"\b(?:add_lock|remove_lock|read_locks|set_retry|clear_retry|read_retry|record_prompt|"
                         r"load_prompts|begin_attempt|end_attempt|drop_dead_attempt|attempt_alive|read_attempt|"
                         r"approval_check|said_recently|is_yes|unattended)\b")
_CMD_POS = r"(?:^|[;&|({\n]|\$\(|\b(?:then|do|exec|env|nohup|time|source)\b|(?:^|\s)\.(?=\s))\s*(?:\w+=\S*\s+)*"
INTERP_RE = re.compile(_CMD_POS + r"(?:\S*/)?(?:py|pythonw?3?|bash|sh|zsh|pwsh|powershell)(?:\.exe)?\b")
SELF_EXEC_RE = re.compile(_CMD_POS + r"\S*(?<![\w-])(?:server_hooks\.py|server-unlock\.sh)\b")  # 셔뱅 직접 실행
CD_RE = re.compile(r"(?:^|[;&|(\n]|\bthen|\bdo)\s*(?:cd|pushd|chdir|set-location|sl)\s+(?:-\w+\s+)*([^\s;|&<>()]+)")
CONNECT_RE = re.compile(
    r"\b(?:ssh|scp|sftp|sshpass|plink|pscp|putty|kitty|paramiko|asyncssh|fabric|expect|mysql|mysqldump|mysqlsh"
    r"|rsync|telnet|new-sshsession|invoke-sshcommand|new-sftpsession)\b")
URL_CMD_RE = re.compile(r"(?:^|[;&|({\n]|\$\()\s*(?:sudo\s+)?(?:curl|wget|invoke-webrequest|iwr|invoke-restmethod|irm"
                        r"|lynx|links|elinks|w3m|http|https)\b")
OVERRIDE_RE = re.compile(r"--state-dir|--secrets-dir")
DIR_RE = r"(?:\.claude|claude~\d+)/+"


def block(rule, msg):
    print(f"[server-guard {rule}] {msg}", file=sys.stderr)
    sys.exit(2)


def slash(p):
    return re.sub(r"/+", "/", str(p).replace("\\", "/")).lower()


def norm(cmd):
    """따옴표·백틱 제거, \\ → /, // → /, 소문자. 경로·낱말 판정용."""
    return slash(re.sub(r"[\"'`]", "", cmd))


def resolved_paths(cmd, cwd):
    """상대 경로 낱말을 작업 폴더·명령 안 cd 대상 기준으로 푼 절대 경로들(정규화 문자열).
    `cd ~/.claude && cat secrets/*` 처럼 .claude 표기 없이 비밀·상태 폴더를 가리키는 경우를 본다."""
    home = os.path.expanduser("~")
    bases = [cwd] if cwd else []
    # 공백 든 따옴표 묶음(커밋 메시지 같은 글)은 경로가 아니다 — 낱말로 풀면 'secrets' 같은 말에 오탐
    raw = re.sub(r"\"[^\"]*\s[^\"]*\"|'[^']*\s[^']*'", " ", cmd)
    raw = re.sub(r"[\"'`]", "", raw)
    for m in CD_RE.finditer(raw.lower()):
        tgt = raw[m.start(1):m.end(1)]
        tgt = re.sub(r"^(?:~|\$home|\$\{home\}|\$env:userprofile)(?=$|[\\/])", lambda _: home, tgt, flags=re.I)
        if cwd and not os.path.isabs(tgt):
            tgt = os.path.join(cwd, tgt)
        bases.append(tgt)
    out = []
    for w in re.findall(r"[^\s;|&<>()=]+", raw):
        if w.startswith(("-", "$", "~", "/", "\\")) or re.match(r"[A-Za-z]:", w) or "://" in w:
            continue
        for b in bases:
            out.append(slash(os.path.normpath(os.path.join(b, w))))
    return out


def read_only(n):
    s = SINK_RE.sub("", n)
    if re.search(r"[;&<>()`]|\$\(", s):
        return False
    return all(READ_CMD_RE.match(seg) for seg in s.split("|"))


def under(path, root, sub):
    """root 아래이거나, 경로에 .claude/<sub> 가 있으면(기본 위치 — 시험용 환경 변수와 무관하게) True."""
    p, r = slash(path).rstrip("/"), slash(root).rstrip("/")
    return p == r or p.startswith(r + "/") or bool(re.search(r"(?:^|/)" + DIR_RE + sub + r"(?:/|$)", p))


def path_forms(path):
    out = [str(path)]
    try:
        out.append(os.path.realpath(os.path.expanduser(str(path))))  # 8.3 짧은 이름·링크를 풀어 본다
    except (OSError, ValueError):
        pass
    return out


# ── 파일 도구 ────────────────────────────────────────────────────

def guard_file_tool(tool, ti):
    path = str(ti.get("file_path") or ti.get("notebook_path") or ti.get("path") or "")
    forms = path_forms(path) if path else []
    for p in forms:
        base = slash(p).rsplit("/", 1)[-1]
        if SECRET_RE.search(base):
            block("R1", f"서버 비밀 파일은 열거나 쓰지 않는다({base}). 값 확인은 길이만, 만들기는 사용자가 직접.")
        if tool in ("Write", "Edit", "MultiEdit", "NotebookEdit"):
            if under(p, SECRETS, "secrets"):
                block("R1", "secrets 폴더(대장·호스트 키·비밀)는 사용자가 직접 고친다.")
            if under(p, STATE, "state/server"):
                block("R2", "server 상태 파일(잠금·인증 중·재시도 허용·발화·실행 기록)은 바꾸지 않는다.")
    if tool == "Grep":
        glob = str(ti.get("glob") or "")
        if SECRET_EXT_RE.search(glob):
            block("R1", "서버 비밀 파일은 검색하지 않는다.")
        for p in forms:
            if under(p, SECRETS, "secrets") and slash(p).rsplit("/", 1)[-1] not in (sc.LEDGER,):
                block("R1", "secrets 폴더는 통째로 검색하지 않는다(대장은 servers.tsv 하나만 지정).")


# ── 셸 명령 ──────────────────────────────────────────────────────

def guard_command(cmd, cwd=""):
    n = norm(cmd)
    secrets_n = slash(SECRETS)
    state_n = slash(STATE)
    # 상대 경로로 가리킨 비밀·상태 폴더를 절대 경로로 덧붙여 같은 규칙으로 본다
    n_abs = n + " " + " ".join(p for p in resolved_paths(cmd, cwd)
                               if under(p, SECRETS, "secrets") or under(p, STATE, "state/server"))

    # R1
    if not META_ONLY_RE.match(cmd):
        if SECRET_RE.search(n) or SECRET_RE.search(re.sub(r"[\"'`\\]", "", cmd)):  # \ 를 경로로·이스케이프로 둘 다 본다
            block("R1", "서버 비밀 파일은 읽지 않는다. 확인은 단독 ls·stat·wc -c·Test-Path 로 길이만.")
        if SECRET_GLOB_RE.search(n):
            block("R1", "*.pw·*.cnf 와일드카드로 비밀 파일을 찾거나 읽지 않는다.")
        ledger_touched = False
        for m in re.finditer(DIR_RE + r"secrets\b|" + re.escape(secrets_n) + r"(?![\w.-])", n_abs):
            nxt = re.match(r"/([^\s;|&<>()]*)", n_abs[m.end():])
            comp = nxt.group(1) if nxt else ""
            if not comp:
                block("R1", "secrets 폴더는 통째로 읽거나 검색하지 않는다(단독 ls 는 허용).")
            if re.search(r"[*?\[{]|\.\.", comp):
                block("R1", "secrets 폴더에 와일드카드·상위 경로는 쓰지 않는다.")
            if comp.split("/")[0] in (sc.LEDGER, sc.KNOWN_HOSTS):
                ledger_touched = True
        if ledger_touched and WRITE_RE.search(SINK_RE.sub("", n)):
            block("R1", "대장·server_known_hosts 는 사용자가 직접 고친다(호스트 키 등록은 server_run.py --trust-fp).")

    # R2
    if re.search(DIR_RE + r"state/server|" + re.escape(state_n), n_abs) or STATE_NAMES_RE.search(n):
        if not read_only(n):
            block("R2", "server 상태 파일은 읽기만 한다. 인증 잠금은 사용자가 「<이름> 다시」라고 해야 풀린다.")
    if re.search(DIR_RE + r"state/?\*?(?=[\s;|&)]|$)", n) and DELETE_RE.search(n):
        block("R2", "상태 폴더를 지우거나 옮기지 않는다(인증 잠금이 사라진다).")
    if ((SELF_RE.search(n) or STATE_FN_RE.search(n)) and INTERP_RE.search(n) or SELF_EXEC_RE.search(n)) \
            and not read_only(n):
        block("R2", "server hook 판정기·공용 모듈을 직접 실행하지 않는다(발화 기록·잠금 해제는 사용자 발화로만).")

    # R4
    if "server_run" in n and OVERRIDE_RE.search(n):
        block("R4", "server_run.py 의 대장·잠금 위치는 바꾸지 않는다(시험은 bin/tests/test_server_run.ps1).")

    # R3 — host 이름 안의 'ssh' 같은 낱말은 접속 도구로 치지 않는다
    hosts = sc.ledger_hosts(os.path.join(SECRETS, sc.LEDGER))
    if hosts is None:
        if CONNECT_RE.search(n):
            block("R3", "대장(servers.tsv)을 읽지 못해(UTF-8 아님 등) 접속 도구 호출을 막는다. 사용자가 대장을 고친다.")
        hosts = set()
    found = [h for h in hosts if re.search(r"(?<![\w.-])" + re.escape(h.lower()) + r"(?![\w-]|\.\d)", n)]
    if found:
        masked = n
        for h in found:
            masked = masked.replace(h.lower(), " host ")
        if CONNECT_RE.search(masked):
            block("R3", "대장 서버로는 server_run.py <이름> 으로만 접속한다(인증 1회·잠금·승인 기록이 거기 있음).")

    # R5
    u = sc.hook_php_url(re.sub(r"[\"'`]", "", cmd))
    if "hook/hook.php" in u and (re.search(r"https?:/", u) or URL_CMD_RE.search(n)):
        block("R5", "/hook/hook.php 는 URL 로 부르지 않는다(배포가 돌 수 있음). 서버 안 파일 읽기는 승인 뒤 server_run.py 로.")


def guard(data):
    tool = data.get("tool_name", "")
    ti = data.get("tool_input") or {}
    if not isinstance(ti, dict):
        ti = {"command": str(ti)}
    if tool in ("Read", "Grep", "Write", "Edit", "MultiEdit", "NotebookEdit"):
        guard_file_tool(tool, ti)
        return
    if tool == "WebFetch":
        if "hook/hook.php" in sc.hook_php_url(str(ti.get("url", ""))):
            block("R5", "/hook/hook.php 는 URL 로 부르지 않는다(배포가 돌 수 있음).")
        return
    cmd = ti.get("command")
    if isinstance(cmd, str):
        guard_command(cmd, str(data.get("cwd") or ""))


# ── 잠금 해제 ────────────────────────────────────────────────────

def unlock(data):
    prompt = str(data.get("prompt", ""))
    if sc.unattended():  # 승인 문구 후보로 남기지도, 「다시」로 풀지도 않는다
        if sc.read_locks(STATE) or sc.read_attempt(STATE) is not None:
            print("[server] 비대화 세션이라 발화를 기록하지 않고 「다시」도 받지 않습니다. 잠금은 사용자 대화 세션에서 풉니다.")
        return
    try:
        sc.record_prompt(STATE, prompt)
    except OSError:
        print("[server] 발화 기록 실패 — 이번 발화는 승인 문구로 쓸 수 없습니다.")
    locks = sc.read_locks(STATE)
    att = sc.read_attempt(STATE)
    if not locks and att is None:
        return
    lock_txt = ", ".join(" ".join(r) for r in locks)
    if att is not None and sc.attempt_alive(STATE):  # 실행 중 — 그 표시는 인증이 끝나면 접속층이 지운다
        print(f"[server] {att[0]} 인증 진행 중입니다. 끝날 때까지 「다시」는 받지 않습니다."
              + (f" 잠금: {lock_txt}." if locks else ""))
        return
    names = [r[0] for r in locks] + ([att[0]] if att else [])
    if "?" in names:
        print(f"[server] 인증 잠금·인증 중 표시 파일이 비었거나 깨졌습니다({STATE}). 접속하지 말고 보고합니다 — "
              f"사용자가 직접 확인 뒤 지웁니다.")
        return
    said = prompt.strip()
    for name in dict.fromkeys(names):
        if re.fullmatch(re.escape(name) + r"\s*다시\s*[.!]?", said):
            sc.set_retry(STATE, name)  # 허용을 먼저 쓴다 — 잠금·표시를 지우는 사이에 다른 이름이 지나가지 않게
            sc.drop_dead_attempt(STATE, name)
            sc.remove_lock(STATE, name)
            att2 = sc.read_attempt(STATE)
            left = [r[0] for r in sc.read_locks(STATE)] + ([att2[0]] if att2 else [])
            if name in left or "?" in left:  # 다른 프로그램이 파일을 쥐고 있어 못 지움 — 풀었다고 알리지 않는다
                sc.clear_retry(STATE, name)  # 남은 허용이 다른 서버를 60분 RETRY ONLY 로 막지 않게
                print(f"[server] 「{name} 다시」 — 잠금·인증 중 표시를 지우지 못했습니다(다른 프로그램이 파일을 쥐고 있을 수 있음). "
                      f"{name} 은 아직 잠겨 있습니다. 잠시 뒤 다시 「{name} 다시」라고 입력해 주세요.")
                return
            rest = [x for x in names if x != name]
            print(f"[server] 「{name} 다시」 — {name} 잠금을 풀고 {name} 1회만 재시도를 허용합니다."
                  + (f" 남은 잠금: {', '.join(rest)}." if rest else "")
                  + " 다시 실패하면 접속층이 다시 잠급니다.")
            return
    phrases = " / ".join(f"「{x} 다시」" for x in dict.fromkeys(names))
    print(f"[server] 인증 잠금 중: {lock_txt or '-'}"
          + (f" · 인증 중 표시: {att[0]} (주인 없음 — 인증 도중 끊김, 결과 모름)" if att else "")
          + f". 사용자가 {phrases} 라고만 입력해야 풀립니다. 그 전에는 어느 서버도 접속하지 않습니다(인계 묶음 00 §3-3).")


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    for stream in (sys.stdout, sys.stderr):  # Claude Code 는 UTF-8 로 읽는다 — PYTHONUTF8 없는 환경(cp949)에서도 같게
        stream.reconfigure(encoding="utf-8", errors="replace")
    raw = sys.stdin.buffer.read().decode("utf-8-sig", errors="replace")  # BOM(PowerShell 파이프)·로캘 무관
    try:
        data = json.loads(raw or "{}")
        if not isinstance(data, dict):
            raise ValueError
    except ValueError:
        if mode != "guard":
            return
        data = {"tool_name": "Bash", "tool_input": {"command": raw}}  # 원문 전체를 명령으로 보고 판정(fail-closed)
    if mode == "guard":
        guard(data)
    elif mode == "unlock":
        unlock(data)


if __name__ == "__main__":
    main()
