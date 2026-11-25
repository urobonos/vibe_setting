#!/usr/bin/env python3
"""server_run.py — NCP 레거시 서버 1대에 읽기 전용 스크립트 실행 (develop 로그인 → su root, paramiko).

usage: server_run.py <이름> <script...> --approval "<사용자 발화 그대로>" [--trust-fp SHA256:...] [--timeout SEC]

인계 묶음 03 의 run_one_nt.sh + run_su3.exp + pw_get.sh 를 대체한다. 서버로 보내는 스크립트는 그대로 쓴다.
끝 코드 표와 대응은 skills/run/SKILL.md §6 하나에만 둔다.

순서: 인자 → 대장 → 잠금 → 스크립트 → 금지 패턴 → 승인 문구 → 크기 → 비밀 → 기록 → 인증 → 실행
- 대장 `servers.tsv`(secrets 폴더, 저장소 밖). 방식 su|dev 만 접속하고, 대장 형식 오류가 한 줄이라도 있으면 아무 데도 안 간다.
- 인증은 1회만. 인증 결과가 실패이거나 불확실하면 잠근다(state/auth-lock). 잠금은 사용자 발화 「<이름> 다시」만 푼다.
  인증 진행 중 표시(state/attempt, O_EXCL + 주인 OS 잠금)로 동시 인증을 막고, 인증이 끝나면 지운다.
  도중에 죽은 실행은 그 표시가 남아 잠긴 쪽으로 둔다. 비밀번호는 서버가 password 방식을 받을 때만 보낸다(auth_none 먼저).
- 승인 문구는 최근 60분 사용자 발화(state/prompts.jsonl, UserPromptSubmit hook 이 기록)이면서, 보낼 스크립트를 마지막으로
  고친 뒤의 발화이고, 발화 전체가 승인 대답(sc.is_yes)이어야 한다 — sc.approval_check.
- 비밀은 메모리로만 읽는다(argv·env·로그·화면 없음). 서버에 파일을 만들지 않는다(base64 → bash -c 인자, stdin=/dev/null).
- 호스트 키는 server_known_hosts 에 있는 것만. 처음 보는 키는 --trust-fp 가 같고, 사용자가 그 지문을 대화창에 붙여 넣었을 때만 등록.
- 옛 OpenSSH(이미지 서버 5.3)는 지원하지 않는다: paramiko 5.x 에 ssh-rsa 호스트 키·sha1 키 교환이 없다(대장 방식 legacy).
"""
import argparse
import base64
import hashlib
import os
import re
import socket
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import server_common as sc  # noqa: E402
import server_lint  # noqa: E402

try:
    import paramiko
except ImportError:
    paramiko = None

BEGIN = b"### SRVRUN BEGIN"
PROMPT_RE = re.compile("(?:password|암호)[ \t]*:[ \t]*$".encode(), re.I)  # 마지막 줄 끝만
CHANGE_RE = re.compile("current|new|expired|change|retype|re-enter|새 |현재 |만료".encode(), re.I)
SU_FAIL_RE = re.compile("Authentication failure|incorrect password|인증 실패".encode())
RC_RE = re.compile(rb"### RC (\d+)")
MAX_CMD = 120_000  # 리눅스 인자 1개 한도 MAX_ARG_STRLEN=128KB (sshd → 셸 -c 인자)
CONNECT_TIMEOUT = 30


class Parser(argparse.ArgumentParser):
    def error(self, message):
        self.print_usage(sys.stderr)
        die(14, f"### USAGE {message}")


def die(code, msg):
    print(msg, file=sys.stderr)
    sys.exit(code)


def fingerprint(key):
    return "SHA256:" + base64.b64encode(hashlib.sha256(key.asbytes()).digest()).decode().rstrip("=")


# ── 접속 전 검사 ──────────────────────────────────────────────────

def pick_server(sdir, name):
    path = os.path.join(sdir, sc.LEDGER)
    if not os.path.isfile(path):
        die(13, "### LEDGER MISSING servers.tsv (README 의 대장 형식대로 secrets 폴더에 둘 것)")
    rows, errors = sc.parse_ledger(path)
    if errors:
        die(13, "### LEDGER BAD " + ", ".join(f"line {ln} {why}" for ln, why in errors) + " (고치기 전에는 아무 데도 안 감)")
    srv = next((r for r in rows if r["name"] == name), None)
    if srv is None:
        die(13, f"### LEDGER UNKNOWN {name}")
    if srv["port"] in sc.DENY_PORTS or srv["mode"] == "deny":
        die(13, f"### LEDGER DENIED {name} (들어가지 않는 입구 — 보고만)")
    if srv["mode"] == "legacy":
        die(13, f"### LEDGER LEGACY UNSUPPORTED {name} (옛 OpenSSH — 이 접속층으로 못 붙음)")
    return srv


def gate(state, name):
    """→ 이 실행이 「다시」 허용으로 들어가는지."""
    locks = sc.read_locks(state)
    if locks:
        info = "; ".join(" ".join(r) for r in locks)
        die(10, f"### AUTH LOCKED {info} — 사용자가 「<이름> 다시」라고 하기 전에는 어느 서버도 접속하지 않는다")
    att = sc.read_attempt(state)
    if att is not None:
        if sc.attempt_alive(state):
            die(10, f"### AUTH IN PROGRESS {' '.join(att)} — 다른 실행이 인증 중이다. 그 실행이 끝난 뒤 다시")
        die(10, f"### AUTH INTERRUPTED {' '.join(att)} — 앞 실행이 인증 도중 끊겼다(결과 모름). "
                f"사용자가 「{att[0]} 다시」라고 해야 풀린다")
    allow = sc.read_retry(state)
    if allow is not None and allow != name:
        die(10, f"### RETRY ONLY {allow} — 「다시」는 {allow} 1회에만 준 허용이다")
    return allow == name


def read_scripts(paths):
    bodies = []
    for p in paths:
        try:
            with open(p, "rb") as f:
                raw = f.read()
        except OSError as e:
            die(14, f"### SCRIPT UNREADABLE {os.path.basename(p)} ({type(e).__name__})")
        try:
            text = raw.decode("utf-8-sig").replace("\r\n", "\n")
        except UnicodeDecodeError:
            die(14, f"### SCRIPT NOT UTF-8 {os.path.basename(p)}")
        if "\r" in text:  # bash 에선 낱말 글자, 금지 패턴 검사에선 공백 — 둘이 다르게 읽는다
            die(14, f"### SCRIPT LONE CR {os.path.basename(p)} (줄 끝을 LF 또는 CRLF 로)")
        bodies.append((p, text))
    return bodies


def read_secret(sdir, kind, srv):
    """서버별 → 묶음 → 공통 순. 값은 반환만, 파일 이름만 출력. BOM 없는(있어도 되는) UTF-8 한 줄."""
    for name in (f"{kind}@{srv['name']}.pw", f"server-{kind}-{srv['group']}.pw", f"server-{kind}.pw"):
        path = os.path.join(sdir, name)
        if not os.path.isfile(path):
            continue
        with open(path, "rb") as f:
            raw = f.read()
        try:
            val = raw.decode("utf-8-sig").rstrip("\r\n")
        except UnicodeDecodeError:
            die(9, f"### SECRET BAD {name} (UTF-8 한 줄이 아님 — 사용자가 bin/set_secret.ps1 로 다시 저장)")
        if not val:
            die(9, f"### SECRET EMPTY {name}")
        if any(ord(c) < 32 or ord(c) == 127 for c in val):
            die(9, f"### SECRET BAD {name} (한 줄이 아님·제어 문자 — 사용자가 bin/set_secret.ps1 로 다시 저장)")
        print(f"secret={name}", file=sys.stderr)
        return val
    die(9, f"### SECRET MISSING {kind} (looked: {kind}@{srv['name']}.pw, server-{kind}-{srv['group']}.pw, server-{kind}.pw)")


def build_command(text, use_su):
    """원격 명령 1줄: 시작 표시 → nice 19(+ionice) bash -c <스크립트> </dev/null → ### RC n."""
    b64 = base64.b64encode(text.encode("utf-8")).decode()
    inner = (
        f'echo "{BEGIN.decode()}"; '
        'if command -v ionice >/dev/null 2>&1; then IO="ionice -c3"; else IO=; fi; '
        f'nice -n 19 $IO bash -c "$(printf %s {b64} | base64 -d)" srvrun </dev/null; '
        'echo "### RC $?"'
    )
    if len(inner) > MAX_CMD:
        die(8, f"### PAYLOAD TOO LARGE {len(inner)} > {MAX_CMD} (스크립트를 나눌 것)")
    return f"LC_ALL=C su - -c '{inner}'" if use_su else f"LC_ALL=C bash -c '{inner}'"


# ── 인증·실행 ─────────────────────────────────────────────────────

class Session:
    def __init__(self, state, srv):
        self.state, self.srv = state, srv
        self.uncertain = False  # 비밀번호를 보냈고 결과를 아직 모름 — 이때 예상 못 한 오류(15)면 잠근다
        self.attempt = None     # 인증 중 표시 fd — 인증이 끝나면(성공·실패) 놓는다

    def release(self):
        if self.attempt is not None:
            fd, self.attempt = self.attempt, None
            sc.end_attempt(self.state, fd)

    def auth_fail(self, code, kind, msg):
        sc.add_lock(self.state, self.srv["name"], kind)  # 잠금을 쓴 뒤에만 '불확실'을 내린다(쓰기 실패 시 15 쪽에서 다시 잠금)
        self.uncertain = False
        die(code, msg + " (재시도 금지 — 잠금. 나머지 서버도 중단하고 보고)")

    def auth_done(self):
        self.uncertain = False
        sc.clear_retry(self.state, self.srv["name"])
        self.release()

    def connect(self, pw, kh_path, trust_fp, timeout):
        srv = self.srv
        try:
            sock = socket.create_connection((srv["host"], srv["port"]), timeout=timeout)
            t = paramiko.Transport(sock)
            t.banner_timeout = t.auth_timeout = timeout
            hk = paramiko.HostKeys()
            if os.path.isfile(kh_path):
                hk.load(kh_path)
            hname = srv["host"] if srv["port"] == 22 else f"[{srv['host']}]:{srv['port']}"
            known = hk.lookup(hname)
            if known:  # 아는 키 종류를 먼저 협상한다(SSHClient 와 같게) — 다른 종류로 와서 '바뀜'이 되지 않게
                opts = t.get_security_options()
                first = list(known.keys())[0]
                opts.key_types = [first] + [k for k in opts.key_types if k != first]
            t.start_client(timeout=timeout)
        except (paramiko.SSHException, OSError, EOFError) as e:
            die(5, f"### CONNECT FAIL {type(e).__name__}")
        key = t.get_remote_server_key()
        fp = fingerprint(key)
        if known:
            ours = known.get(key.get_name()) or list(known.values())[0]
            if ours != key:
                t.close()
                die(6, f"### HOSTKEY CHANGED {key.get_name()} {fp} (중간자 가능성 — 멈추고 보고)")
        elif trust_fp == fp:
            if sc.said_recently(self.state, fp) is None:
                t.close()
                die(12, f"### HOSTKEY TRUST NOT CONFIRMED {fp} (사용자가 승인자와 확인한 지문을 대화창에 붙여 넣어야 등록)")
            with open(kh_path, "a", encoding="ascii") as f:
                f.write(f"{hname} {key.get_name()} {key.get_base64()}\n")
            print(f"hostkey registered {fp}", file=sys.stderr)
        else:
            t.close()
            die(6, f"### HOSTKEY UNKNOWN {key.get_name()} {fp} (지문을 승인자와 확인 뒤 사용자가 붙여 넣고 --trust-fp 로 1회 등록)")
        # 허용 방식을 먼저 묻는다 — auth_password 는 방식이 틀려도 비밀번호를 실어 보낸 뒤에야 거절을 받는다.
        # OpenSSH 는 첫 none 요청을 실패 횟수에 세지 않는다.
        try:
            t.auth_none("develop")
            t.close()
            die(5, "### AUTH NONE ACCEPTED (비밀번호 없이 들어가지는 서버 — 멈추고 보고)")
        except paramiko.BadAuthenticationType as e:
            allowed = list(e.allowed_types or [])
        except (paramiko.SSHException, OSError, EOFError) as e:  # 비밀번호는 아직 안 보냄
            t.close()
            die(5, f"### CONNECT FAIL {type(e).__name__} (허용 방식 확인 중)")
        if "password" not in allowed:
            t.close()
            die(5, f"### AUTH METHOD {','.join(allowed) or '?'} (password 아님 — 비밀번호를 보내지 않음, 보고)")
        self.uncertain = True
        try:
            t.auth_password("develop", pw, fallback=False)
        except paramiko.BadAuthenticationType as e:  # 비밀번호는 이미 보냈다
            t.close()
            self.auth_fail(2, "SSH?", f"### SSH AUTH UNCERTAIN method {','.join(e.allowed_types or [])}")
        except paramiko.AuthenticationException as e:
            t.close()
            if "timeout" in str(e).lower():
                self.auth_fail(2, "SSH?", "### SSH AUTH UNCERTAIN (응답 없음 — 실패로 본다)")
            self.auth_fail(2, "SSH", "### SSH AUTH FAIL")
        except (paramiko.SSHException, OSError, EOFError) as e:
            t.close()
            self.auth_fail(2, "SSH?", f"### SSH AUTH UNCERTAIN {type(e).__name__} (인증 중 끊김 — 실패로 본다)")
        if not t.is_authenticated():
            t.close()
            self.auth_fail(2, "SSH?", "### SSH AUTH UNCERTAIN (인증 확인 안 됨)")
        return t

    def run(self, t, cmd, root_pw, use_su, deadline):
        chan = t.open_session()
        chan.get_pty(term="dumb", width=500)
        chan.exec_command(cmd)
        chan.settimeout(0.2)
        pre, tail, started, sent = b"", b"", False, False
        while True:
            if time.time() > deadline:
                chan.close()
                if use_su and sent and not started:
                    self.auth_fail(4, "SU?", "### TIMEOUT before BEGIN (su 결과 모름 — 실패로 본다)")
                die(4, "### TIMEOUT")
            try:
                data = chan.recv(65536)
            except socket.timeout:
                continue
            if not data:  # EOF — 남은 출력까지 다 읽은 뒤에만 끝낸다(exit-status 먼저 와도)
                break
            if started:
                sys.stdout.buffer.write(data)
                sys.stdout.flush()
                tail = (tail + data)[-200:]
                continue
            pre += data
            idx = pre.find(BEGIN + b"\r\n")
            if idx < 0:
                idx = pre.find(BEGIN + b"\n")
            head = pre if idx < 0 else pre[:idx]
            if sent and SU_FAIL_RE.search(head):
                chan.close()
                self.auth_fail(3, "SU", "### SU AUTH FAIL")
            if idx >= 0:  # 시작 표시 전(프롬프트 등)은 화면에 내지 않음
                started = True
                self.auth_done()
                sys.stdout.buffer.write(pre[idx:])
                sys.stdout.flush()
                tail = pre[idx:][-200:]
                continue
            last = pre.rsplit(b"\n", 1)[-1]
            if use_su and not sent and PROMPT_RE.search(last):
                if CHANGE_RE.search(last):
                    chan.close()
                    die(7, "### PASSWORD CHANGE PROMPT (만료·변경 요구로 보임 — root 비밀번호를 보내지 않음, 보고)")
                chan.sendall((root_pw + "\n").encode("utf-8"))
                sent, pre = True, b""  # 프롬프트 1회만 응답
        if not started:
            if use_su and sent:
                self.auth_fail(7, "SU?", "### NO BEGIN after su (su 결과 모름 — 실패로 본다)")
            die(7, "### NO BEGIN (실행 시작 표시 없음 — 재시도 말고 보고)")
        m = RC_RE.findall(tail)
        if not m:
            die(1, "### NO RC (출력이 끝까지 오지 않음)")
        return 0 if int(m[-1]) == 0 else 1


def write_log(state, rec, what):
    os.makedirs(state, exist_ok=True)
    with open(os.path.join(state, "run-log.tsv"), "a", encoding="utf-8") as f:
        f.write("\t".join([sc.now(), rec["name"], rec["env"], rec["scripts"], rec["approval"], str(what)]) + "\n")


def body(a, ctx):
    srv = pick_server(a.secrets_dir, a.name)
    ctx["retry"] = gate(a.state_dir, srv["name"])
    scripts = read_scripts(a.scripts)
    hits = server_lint.lint_files(scripts)
    if hits:
        die(11, "### FORBIDDEN (읽기 조회에서 금지 — 인계 묶음 03 §6.1)\n  " + "\n  ".join(hits))
    if sc.unattended():
        die(12, "### APPROVAL UNATTENDED (사람이 없는 세션(claude -p·SDK) — 이 세션에서 받은 승인이 아니다. 사용자 대화 세션에서 실행)")
    if not a.approval.strip():
        die(12, "### APPROVAL MISSING (--approval 에 사용자 승인 발화를 그대로)")
    said, why = sc.approval_check(a.state_dir, a.approval, max(os.path.getmtime(p) for p, _ in scripts))
    if said is None:
        die(12, {
            "NOT FOUND": "### APPROVAL NOT FOUND (최근 60분 사용자 발화와 같거나 그 안의 6자 이상이어야 함 — 지어내지 않는다)",
            "BEFORE SCRIPT": "### APPROVAL BEFORE SCRIPT (스크립트를 마지막으로 고치기 전 발화 — 요청 문장·옛 승인은 승인이 "
                             "아니다. 스크립트를 보여 주고 다시 묻는다)",
            "NOT A YES": "### APPROVAL NOT A YES (그 발화는 승인 대답이 아님 — 부정이 있거나 예·네·진행·승인 이 끝·머리에 "
                         "없음. 대화 글로 「예」·「진행」 답을 받는다)",
        }[why])
    use_su = srv["mode"] == "su"
    cmd = build_command("\n".join(t for _, t in scripts), use_su)
    dev_pw = read_secret(a.secrets_dir, "develop", srv)
    root_pw = read_secret(a.secrets_dir, "root", srv) if use_su else None
    if paramiko is None:
        die(15, "### PARAMIKO MISSING (py -3 -m pip install --user paramiko)")

    ctx["log"] = dict(name=srv["name"], env=srv["env"], approval=sc.clean(a.approval),
                      scripts=",".join(os.path.basename(p) for p, _ in scripts))
    write_log(a.state_dir, ctx["log"], "START said=" + time.strftime("%H:%M:%S", time.localtime(said)))
    sess = ctx["sess"] = Session(a.state_dir, srv)
    sess.attempt = sc.begin_attempt(a.state_dir, srv["name"])
    if sess.attempt is None:
        die(10, "### AUTH IN PROGRESS (다른 실행과 겹침 — 보고만)")
    if sc.read_locks(a.state_dir):  # 앞 검사와 표시 사이에 다른 실행이 잠갔을 수 있다(잠금을 쓴 뒤 표시를 지우므로 보인다)
        die(10, "### AUTH LOCKED (방금 다른 실행이 잠금 — 보고만)")

    print(f"== {srv['name']} ({srv['env']}, {srv['mode']})", file=sys.stderr)
    deadline = ctx["t0"] + a.timeout
    t = sess.connect(dev_pw, os.path.join(a.secrets_dir, sc.KNOWN_HOSTS), a.trust_fp,
                     max(5, min(CONNECT_TIMEOUT, deadline - time.time())))
    if not use_su:
        sess.auth_done()
    try:
        return sess.run(t, cmd, root_pw, use_su, deadline)
    except (paramiko.SSHException, OSError, EOFError) as e:
        die(5, f"### CHANNEL FAIL {type(e).__name__}")
    finally:
        t.close()


def main():
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")  # 안내문은 UTF-8 — 로캘(cp949) 무관
    ap = Parser(description="NCP 레거시 서버 1대 읽기 전용 실행 (대장 이름으로)", allow_abbrev=False)
    ap.add_argument("name", help="servers.tsv 의 이름")
    ap.add_argument("scripts", nargs="+")
    ap.add_argument("--approval", default="", help="사용자 승인 발화 그대로(최근 60분) — 없으면 12")
    ap.add_argument("--trust-fp", help="처음 보는 호스트 키를 이 지문일 때만 등록 (SHA256:...)")
    ap.add_argument("--timeout", type=int, default=540, help="전체 시간 한도(초). Bash 도구 한도 600초 안")
    ap.add_argument("--secrets-dir", default=sc.SECRETS_DEFAULT, help=argparse.SUPPRESS)  # 시험 전용
    ap.add_argument("--state-dir", default=sc.STATE_DEFAULT, help=argparse.SUPPRESS)  # 시험 전용
    ctx = {"t0": time.time(), "log": None, "retry": False, "sess": None}
    a = None
    try:
        a = ap.parse_args()
        rc = body(a, ctx)
    except SystemExit as e:
        rc = e.code if isinstance(e.code, int) else 14
    except Exception as e:  # 예상 못 한 로컬 오류 — 메시지에 host·비밀이 섞일 수 있어 종류만
        print(f"### LOCAL ERROR {type(e).__name__}", file=sys.stderr)
        rc = 15
        if ctx["sess"] is not None and ctx["sess"].uncertain:
            sc.add_lock(a.state_dir, a.name, "?")  # 여기서도 실패하면 예외로 끝나 attempt 표시가 남는다(잠긴 쪽)
            print("### AUTH UNCERTAIN — 잠금", file=sys.stderr)
    # Ctrl-C·강제 종료는 여기 오지 않는다 → attempt 표시가 남아 잠긴 쪽으로 둔다
    if ctx["sess"] is not None:
        ctx["sess"].release()
    if ctx["retry"]:  # 「다시」 1회는 이 실행으로 썼다(인증까지 못 갔어도) — 다른 서버를 계속 막지 않게
        sc.clear_retry(a.state_dir, a.name)
    if ctx["log"] is not None:
        write_log(a.state_dir, ctx["log"], rc)
    sys.exit(rc)


if __name__ == "__main__":
    main()
