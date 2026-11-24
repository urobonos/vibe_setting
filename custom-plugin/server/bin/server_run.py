#!/usr/bin/env python3
"""server_run.py — NCP 레거시 서버 1대에 읽기 전용 스크립트 실행 (develop 로그인 → su root, paramiko).

usage: server_run.py <이름> <script...> --approval "<승인 문구>" [--trust-fp SHA256:...] [--timeout SEC]

인계 묶음 03 의 run_one_nt.sh + run_su3.exp + pw_get.sh 를 대체한다. 서버로 보내는 스크립트는 그대로 쓴다.

순서: 대장 → 잠금 → 금지 패턴 검사 → 승인 문구 → 크기 → 비밀 → 접속 → 실행
- 대장 `servers.tsv`(secrets 폴더, 저장소 밖): 이름 묶음 host port 방식 환경 [메모]. 방식 su|dev 만 접속,
  deny·legacy·미등재·포트 30003 은 접속 전 거부. 명령줄·대화에는 이름만 오간다(IP 비노출).
- 비밀: <kind>@<이름>.pw → server-<kind>-<묶음>.pw → server-<kind>.pw. 메모리로만 읽는다(argv·env·로그·화면 없음).
- 인증은 1회만. SSH·SU 인증 실패면 잠금 파일(state/auth-lock)을 쓰고, 잠금이 있는 동안 어느 서버도 접속하지 않는다.
  잠금은 사용자 발화 「<이름> 다시」를 받은 UserPromptSubmit hook 만 지운다(hooks/server_hooks.py).
- 읽기 조회 전용: 서버에 흔적을 남기는 명령(here-doc·mktemp·파일 리다이렉트·nginx -T 등)이 있으면 거부.
- 서버에 파일을 만들지 않는다: 스크립트는 base64 로 exec 명령에 실려 bash -c 인자로 들어간다(stdin=/dev/null).
- 호스트 키는 server_known_hosts 에 있는 것만. 처음 보는 키는 지문을 보여 주고 거부, --trust-fp 가 같을 때만 등록.
- 승인 이후의 시도는 state/run-log.tsv 에 남긴다(시각·이름·환경·스크립트 이름·승인 문구·끝 코드, IP 없음).
- 옛 OpenSSH(이미지 서버 5.3)는 지원하지 않는다: paramiko 5.x 에 ssh-rsa 호스트 키·sha1 키 교환이 없다(대장 방식 legacy).

끝 코드: 0 원격 0 / 1 원격 0 아님·RC 없음 / 2 SSH AUTH FAIL / 3 SU AUTH FAIL / 4 시간 초과 / 5 연결·채널 실패
         6 호스트 키 모름·바뀜 / 7 su 뒤 시작 표시 없음(비밀번호 문제 아님) / 8 스크립트 너무 큼 / 9 비밀 없음
         10 인증 잠김 / 11 금지 패턴 / 12 승인 문구 없음 / 13 대장 거부(미등재·deny·legacy·30003·형식 오류)
"""
import argparse
import base64
import datetime
import hashlib
import os
import re
import socket
import sys
import time

try:
    import paramiko
except ImportError:
    print("### PARAMIKO MISSING (py -3 -m pip install --user paramiko)", file=sys.stderr)
    sys.exit(5)

BEGIN = b"### SRVRUN BEGIN"
PROMPT_RE = re.compile("(?:password|암호)[ \t]*:[ \t]*$".encode(), re.I)  # 마지막 줄 끝만
SU_FAIL_RE = re.compile("Authentication failure|incorrect password|인증 실패".encode())
RC_RE = re.compile(rb"### RC (\d+)")
MAX_CMD = 120_000  # 리눅스 인자 1개 한도 MAX_ARG_STRLEN=128KB (sshd → 셸 -c 인자)
DENY_PORTS = {30003}  # 00 §3-3 — 어느 서버로 넘어가는지 확인 전에는 들어가지 않는다
HOME = os.path.expanduser("~")
DEFAULT_SECRETS = os.environ.get("SERVER_SECRETS_DIR") or os.path.join(HOME, ".claude", "secrets")
DEFAULT_STATE = os.environ.get("SERVER_STATE_DIR") or os.path.join(HOME, ".claude", "state", "server")

CTX = {"state": DEFAULT_STATE, "name": None, "log": None}


class HostKeyRefused(Exception):
    pass


def die(code, msg):
    print(msg, file=sys.stderr)
    sys.exit(code)


def now():
    return datetime.datetime.now().astimezone().strftime("%Y-%m-%d %H:%M:%S%z")


# ── 대장·잠금·기록 ────────────────────────────────────────────────

def load_ledger(sdir, name):
    path = os.path.join(sdir, "servers.tsv")
    if not os.path.isfile(path):
        die(13, "### LEDGER MISSING servers.tsv (README 의 대장 형식대로 secrets 폴더에 둘 것)")
    with open(path, encoding="utf-8-sig") as f:
        for ln, line in enumerate(f, 1):
            line = line.rstrip("\r\n")
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            col = line.split("\t")
            if len(col) < 6:
                die(13, f"### LEDGER BAD line {ln} (탭 구분 6칸 이상)")
            if col[0] != name:
                continue
            try:
                port = int(col[3])
            except ValueError:
                die(13, f"### LEDGER BAD line {ln} port")
            srv = dict(name=col[0], group=col[1], host=col[2], port=port, mode=col[4], env=col[5])
            if port in DENY_PORTS or srv["mode"] == "deny":
                die(13, f"### LEDGER DENIED {name} (들어가지 않는 입구 — 보고만)")
            if srv["mode"] == "legacy":
                die(13, f"### LEDGER LEGACY UNSUPPORTED {name} (옛 OpenSSH — 이 접속층으로 못 붙음)")
            if srv["mode"] not in ("su", "dev"):
                die(13, f"### LEDGER BAD mode {srv['mode']!r} line {ln}")
            return srv
    die(13, f"### LEDGER UNKNOWN {name}")


def lock_path():
    return os.path.join(CTX["state"], "auth-lock")


def check_lock():
    p = lock_path()
    if os.path.exists(p):
        with open(p, encoding="utf-8") as f:
            info = f.read().strip().replace("\t", " ")
        die(10, f"### AUTH LOCKED {info} — 사용자가 「<이름> 다시」라고 하기 전에는 어느 서버도 재시도하지 않는다")


def write_lock(kind):
    os.makedirs(CTX["state"], exist_ok=True)
    with open(lock_path(), "w", encoding="utf-8") as f:
        f.write(f"{CTX['name']}\t{kind}\t{now()}\n")


def clean(s):
    return re.sub(r"[\t\r\n]+", " ", s).strip()


def write_log(rc):
    rec = CTX["log"]
    if rec is None:
        return
    os.makedirs(CTX["state"], exist_ok=True)
    with open(os.path.join(CTX["state"], "run-log.tsv"), "a", encoding="utf-8") as f:
        f.write("\t".join([now(), rec["name"], rec["env"], rec["scripts"], rec["approval"], str(rc)]) + "\n")


# ── 읽기 조회 금지 패턴 (인계 묶음 03 §6.1) ───────────────────────

def strip_shell(text):
    """따옴표 안 내용·주석을 지운다(줄 수는 유지). 닫힌 따옴표 자리에는 '' 또는 "" 를 남긴다."""
    out, i, n, q = [], 0, len(text), None
    while i < n:
        c = text[i]
        if q == "'":
            if c == "'":
                q = None
                out.append("''")
            elif c == "\n":
                out.append("\n")
            i += 1
            continue
        if q == '"':
            if c == "\\" and i + 1 < n:
                i += 2
                continue
            if c == '"':
                q = None
                out.append('""')
            elif c == "\n":
                out.append("\n")
            i += 1
            continue
        if c == "\\" and i + 1 < n:
            out.append(text[i:i + 2])
            i += 2
            continue
        if c in "'\"":
            q = c
            i += 1
            continue
        if c == "#" and (i == 0 or text[i - 1] in " \t\n;|&("):
            j = text.find("\n", i)
            i = n if j < 0 else j
            continue
        out.append(c)
        i += 1
    return re.sub(r"\$?\(\([^()]*\)\)", "", "".join(out))  # 산술 (( )) 안의 < > 는 리다이렉트가 아님


CMD = r"(?:^|[;|&(`]|\b(?:then|do|else|xargs)\b)\s*(?:(?:sudo|nice|ionice|timeout|env|command|exec)\b(?:\s+-\S+)*(?:\s+\d\S*)?\s+)*(?:\S*/)?"
FORBIDDEN = [
    (re.compile(r"(?<!<)<<(?!<)-?\s*(?:''|\"\"|\\?[A-Za-z_])"), "here-document"),
    (re.compile(r"<<<"), "here-string"),
    (re.compile(CMD + r"(?:mktemp|tee|rm|mv|cp|touch|mkdir|rmdir|chmod|chown|chgrp|ln|truncate|dd|install|shred)\b", re.M),
     "파일 쓰기 명령"),
    (re.compile(CMD + r"(?:reboot|shutdown|halt|poweroff|kill|pkill|killall)\b", re.M), "프로세스·전원 제어"),
    (re.compile(CMD + r"(?:yum|dnf|apt|apt-get|pip|pip3|certbot|letsencrypt-auto|letsencrypt)\b", re.M),
     "패키지·인증서 도구"),
    (re.compile(r"\bnginx\b[^\n;|&]*\s-[a-zA-Z]*[tT]\b"), "nginx -t/-T"),
    (re.compile(r"\bphp-fpm[\w.-]*\b[^\n;|&]*\s-t"), "php-fpm -t"),
    (re.compile(r"\b(?:httpd|apachectl|apache2ctl)\b[^\n;|&]*\s-[MtVS]\b"), "httpd -M/-t/-V/-S"),
    (re.compile(r"\bgit\b[^\n;|&]*\b(?:status|add|commit|checkout|reset|pull|fetch|stash|gc)\b"), "git 쓰기·index 명령"),
    (re.compile(r"\bsed\b[^\n;|&]*\s(?:-[a-zA-Z]*i|--in-place)"), "sed -i"),
    (re.compile(r"\bsort\b[^\n;|&]*\s-o\b"), "sort -o"),
    (re.compile(r"\bsystemctl\b[^\n;|&]*\b(?:start|stop|restart|reload|enable|disable|kill|mask)\b"), "서비스 제어"),
    (re.compile(r"\bservice\s+\S+\s+(?:start|stop|restart|reload)\b"), "서비스 제어"),
    (re.compile(r"\bcrontab\b(?![^\n;|&]*\s-l\b)"), "crontab 변경"),
    (re.compile(r"\brpm\b[^\n;|&]*\s-[a-zA-Z]*[iUeF]"), "rpm 설치·삭제"),
]
REDIRECT_RE = re.compile(r"(?<![<>=!\-])(?:\d|&)?>>?(?!&)\s*([^\s;|&)]+)")
REDIRECT_OK = {"/dev/null", "/dev/stderr", "/dev/stdout"}
PHP_RE = re.compile(CMD + r"php[0-9.]*(?=[ \t]|$)", re.M)  # 명령 자리의 php 만(rpm -q php 는 인자)


def lint(path, text):
    s = strip_shell(text)
    hits = []
    for rx, label in FORBIDDEN:
        for m in rx.finditer(s):
            hits.append((s.count("\n", 0, m.start()) + 1, label))
    for m in REDIRECT_RE.finditer(s):
        if m.group(1) not in REDIRECT_OK:
            hits.append((s.count("\n", 0, m.start()) + 1, f"파일 리다이렉트({m.group(1)})"))
    orig = text.split("\n")
    for m in PHP_RE.finditer(s):
        ln = s.count("\n", 0, m.start()) + 1
        if "error_log=" not in orig[ln - 1]:
            hits.append((ln, "PHP 실행에 -d error_log= 없음"))
    return [f"{os.path.basename(path)}:{ln} {label}" for ln, label in sorted(set(hits))]


# ── 접속·실행 ─────────────────────────────────────────────────────

def fingerprint(key):
    return "SHA256:" + base64.b64encode(hashlib.sha256(key.asbytes()).digest()).decode().rstrip("=")


class PinPolicy(paramiko.MissingHostKeyPolicy):
    """처음 보는 키: --trust-fp 와 지문이 같을 때만 한 줄 덧붙여 등록, 아니면 지문을 보여 주고 거부."""

    def __init__(self, kh_path, trust_fp):
        self.kh_path, self.trust_fp = kh_path, trust_fp

    def missing_host_key(self, client, hostname, key):
        fp = fingerprint(key)
        if self.trust_fp != fp:
            raise HostKeyRefused(f"{key.get_name()} {fp}")
        with open(self.kh_path, "a", encoding="ascii") as f:
            f.write(f"{hostname} {key.get_name()} {key.get_base64()}\n")
        print(f"hostkey registered {fp}", file=sys.stderr)


def read_secret(sdir, kind, srv):
    """서버별 → 묶음 → 공통 순. 값은 반환만, 파일 이름만 출력."""
    for name in (f"{kind}@{srv['name']}.pw", f"server-{kind}-{srv['group']}.pw", f"server-{kind}.pw"):
        path = os.path.join(sdir, name)
        if os.path.isfile(path):
            with open(path, "rb") as f:
                val = f.read().rstrip(b"\r\n")
            if not val:
                die(9, f"### SECRET EMPTY {name}")
            print(f"secret={name}", file=sys.stderr)
            return val.decode("utf-8")
    die(9, f"### SECRET MISSING {kind} (looked: {kind}@{srv['name']}.pw, server-{kind}-{srv['group']}.pw, server-{kind}.pw)")


def build_command(bodies, use_su):
    """원격 명령 1줄: 시작 표시 → nice 19(+ionice) bash -c <스크립트> </dev/null → ### RC n."""
    b64 = base64.b64encode(b"\n".join(bodies)).decode()
    inner = (
        f'echo "{BEGIN.decode()}"; '
        'if command -v ionice >/dev/null 2>&1; then IO="ionice -c3"; else IO=; fi; '
        f'nice -n 19 $IO bash -c "$(printf %s {b64} | base64 -d)" srvrun </dev/null; '
        'echo "### RC $?"'
    )
    if len(inner) > MAX_CMD:
        die(8, f"### PAYLOAD TOO LARGE {len(inner)} > {MAX_CMD} (스크립트를 나눌 것)")
    return f"LC_ALL=C su - -c '{inner}'" if use_su else f"LC_ALL=C bash -c '{inner}'"


def connect(srv, pw, kh_path, trust_fp, timeout):
    cli = paramiko.SSHClient()
    if os.path.isfile(kh_path):
        cli.load_host_keys(kh_path)
    cli.set_missing_host_key_policy(PinPolicy(kh_path, trust_fp))
    try:
        cli.connect(hostname=srv["host"], port=srv["port"], username="develop", password=pw,
                    allow_agent=False, look_for_keys=False,
                    timeout=timeout, auth_timeout=timeout, banner_timeout=timeout)
    except HostKeyRefused as e:
        die(6, f"### HOSTKEY UNKNOWN {e} (지문을 승인자와 확인 뒤 --trust-fp 로 1회 등록)")
    except paramiko.BadHostKeyException as e:
        die(6, f"### HOSTKEY CHANGED {fingerprint(e.key)} (중간자 가능성 — 멈추고 보고)")
    except paramiko.AuthenticationException:
        write_lock("SSH")
        die(2, "### SSH AUTH FAIL (재시도 금지 — 잠금. 나머지 서버도 중단하고 보고)")
    except (paramiko.SSHException, socket.error, OSError) as e:
        die(5, f"### CONNECT FAIL {type(e).__name__}")
    return cli


def run(cli, cmd, root_pw, use_su, timeout):
    chan = cli.get_transport().open_session()
    chan.get_pty(term="dumb", width=500)
    chan.exec_command(cmd)
    chan.settimeout(0.2)
    pre, tail, started, answered = b"", b"", False, not use_su
    deadline = time.time() + timeout
    while True:
        if time.time() > deadline:
            chan.close()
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
        if answered and use_su and SU_FAIL_RE.search(pre):
            chan.close()
            write_lock("SU")
            die(3, "### SU AUTH FAIL (재시도 금지 — 잠금. 나머지 서버도 중단하고 보고)")
        if not answered and PROMPT_RE.search(pre.rsplit(b"\n", 1)[-1]):
            chan.sendall((root_pw + "\n").encode("utf-8"))
            answered, pre = True, b""  # 프롬프트 1회만 응답
            continue
        idx = pre.find(BEGIN + b"\r\n")
        if idx < 0:
            idx = pre.find(BEGIN + b"\n")
        if idx >= 0:  # 시작 표시 전(프롬프트 등)은 화면에 내지 않음
            started = True
            sys.stdout.buffer.write(pre[idx:])
            sys.stdout.flush()
            tail = pre[idx:][-200:]
    if not started:
        die(7, "### NO BEGIN (su 뒤 실행 안 됨 — 비밀번호 문제 아님, 재시도 말고 보고)" if use_su
            else "### NO BEGIN")
    m = RC_RE.findall(tail)
    if not m:
        die(1, "### NO RC (출력이 끝까지 오지 않음)")
    return 0 if int(m[-1]) == 0 else 1


def main():
    ap = argparse.ArgumentParser(description="NCP 레거시 서버 1대 읽기 전용 실행 (대장 이름으로)")
    ap.add_argument("name", help="servers.tsv 의 이름")
    ap.add_argument("scripts", nargs="+")
    ap.add_argument("--approval", default="", help="승인 문구(승인자·문구 그대로) — 없으면 12")
    ap.add_argument("--trust-fp", help="처음 보는 호스트 키를 이 지문일 때만 등록 (SHA256:...)")
    ap.add_argument("--timeout", type=int, default=3000)
    ap.add_argument("--secrets-dir", default=DEFAULT_SECRETS)
    ap.add_argument("--state-dir", default=DEFAULT_STATE)
    a = ap.parse_args()
    CTX["state"], CTX["name"] = a.state_dir, a.name

    srv = load_ledger(a.secrets_dir, a.name)
    check_lock()
    bodies, hits = [], []
    for s in a.scripts:
        with open(s, "rb") as f:
            body = f.read().replace(b"\r\n", b"\n")
        bodies.append(body)
        hits += lint(s, body.decode("utf-8", "replace"))
    if hits:
        die(11, "### FORBIDDEN (읽기 조회에서 금지 — 인계 묶음 03 §6.1)\n  " + "\n  ".join(hits))
    if not a.approval.strip():
        die(12, "### APPROVAL MISSING (--approval 에 승인자·승인 문구를 그대로)")
    CTX["log"] = dict(name=srv["name"], env=srv["env"], approval=clean(a.approval),
                      scripts=",".join(os.path.basename(s) for s in a.scripts))
    try:
        use_su = srv["mode"] == "su"
        cmd = build_command(bodies, use_su)
        dev_pw = read_secret(a.secrets_dir, "develop", srv)
        root_pw = read_secret(a.secrets_dir, "root", srv) if use_su else None
        print(f"== {srv['name']} ({srv['env']}, {srv['mode']})", file=sys.stderr)
        cli = connect(srv, dev_pw, os.path.join(a.secrets_dir, "server_known_hosts"), a.trust_fp, 30)
        try:
            rc = run(cli, cmd, root_pw, use_su, a.timeout)
        except (paramiko.SSHException, socket.error, OSError) as e:
            die(5, f"### CHANNEL FAIL {type(e).__name__}")
        finally:
            cli.close()
    except SystemExit as e:
        write_log(e.code)
        raise
    write_log(rc)
    sys.exit(rc)


if __name__ == "__main__":
    main()
