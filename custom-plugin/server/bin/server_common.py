"""server 플러그인 공용 — 경로·대장·잠금·발화 기록. bin/server_run.py 와 hooks/server_hooks.py 가 같이 쓴다.

상태 폴더(state/server) 파일:
  auth-lock     인증 실패 기록 `이름\t종류\t시각` (줄마다 1건). 있으면 어느 서버도 접속하지 않는다.
  attempt       인증 진행 중 표시 `이름\tpid\t시각` — O_EXCL 로 만든다. 동시에 두 실행이 인증하지 못하게 하고,
                인증 도중 프로세스가 죽으면 남아서 잠긴 쪽으로 둔다(fail-closed).
  retry-allow   사용자 「<이름> 다시」 뒤 그 이름 1회만 허용 `이름\t시각`. 그 실행의 인증이 끝나면 지운다.
  prompts.jsonl 최근 사용자 발화(승인 문구 대조용) — 최근 20건·6시간만 둔다.
  run-log.tsv   승인 뒤 시도 기록(시작 줄 + 끝 줄). IP·비밀 없음.
"""
import datetime
import json
import os
import re
import time

HOME = os.path.expanduser("~")
SECRETS_DEFAULT = os.path.join(HOME, ".claude", "secrets")
STATE_DEFAULT = os.path.join(HOME, ".claude", "state", "server")
LEDGER = "servers.tsv"
KNOWN_HOSTS = "server_known_hosts"
DENY_PORTS = {30003}  # 인계 묶음 00 §3-3 — 어느 서버로 넘어가는지 확인 전에는 들어가지 않는다
MODES = {"su", "dev", "deny", "legacy"}
PROMPT_KEEP, PROMPT_TTL = 20, 6 * 3600


def now():
    return datetime.datetime.now().astimezone().strftime("%Y-%m-%d %H:%M:%S%z")


def clean(s):
    return re.sub(r"[\t\r\n]+", " ", s).strip()


# ── 대장 ──────────────────────────────────────────────────────────

def parse_ledger(path):
    """→ (rows, errors). 탭 6칸 이상: 이름 묶음 host port 방식 환경 [메모]. errors = [(줄, 사유)]."""
    rows, errors, seen = [], [], set()
    with open(path, encoding="utf-8-sig") as f:
        for ln, line in enumerate(f, 1):
            line = line.rstrip("\r\n")
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            col = [c.strip() for c in line.split("\t")]
            if len(col) < 6:
                errors.append((ln, "탭 구분 6칸 이상"))
                continue
            try:
                port = int(col[3])
            except ValueError:
                errors.append((ln, "port"))
                continue
            if col[4] not in MODES:
                errors.append((ln, f"mode {col[4]!r}"))
                continue
            if col[0] in seen:
                errors.append((ln, f"이름 중복 {col[0]}"))
                continue
            seen.add(col[0])
            rows.append(dict(name=col[0], group=col[1], host=col[2], port=port, mode=col[4], env=col[5], line=ln))
    return rows, errors


def ledger_hosts(path):
    """가드용 — 형식 오류 줄도 host 칸이 있으면 넣는다(막는 쪽으로)."""
    hosts = set()
    try:
        with open(path, encoding="utf-8-sig") as f:
            for line in f:
                if line.lstrip().startswith("#"):
                    continue
                col = line.rstrip("\r\n").split("\t")
                if len(col) >= 3 and col[2].strip():
                    hosts.add(col[2].strip())
    except OSError:
        pass
    return hosts


# ── 잠금·시도 중·재시도 허용 ──────────────────────────────────────

def _p(state, name):
    return os.path.join(state, name)


def _read_lines(path):
    try:
        with open(path, encoding="utf-8") as f:
            return [ln.rstrip("\r\n").split("\t") for ln in f if ln.strip()]
    except FileNotFoundError:
        return []


def read_locks(state):
    """잠금 줄 목록. 파일이 있는데 비었거나 못 읽으면 [['?','?','?']] — 있는 것만으로 잠긴 것으로 본다."""
    path = _p(state, "auth-lock")
    if not os.path.exists(path):
        return []
    try:
        rows = _read_lines(path)
    except OSError:
        rows = []
    return rows or [["?", "?", "?"]]


def add_lock(state, name, kind):
    os.makedirs(state, exist_ok=True)
    with open(_p(state, "auth-lock"), "a", encoding="utf-8") as f:
        f.write(f"{name}\t{kind}\t{now()}\n")


def remove_lock(state, name):
    """name 줄만 지운다. 남은 줄이 없으면 파일을 지운다. 지운 줄 수를 돌려준다."""
    path = _p(state, "auth-lock")
    rows = _read_lines(path)
    keep = [r for r in rows if r[0] != name]
    if len(keep) == len(rows):
        return 0
    if keep:
        with open(path, "w", encoding="utf-8") as f:
            f.writelines("\t".join(r) + "\n" for r in keep)
    else:
        os.remove(path)
    return len(rows) - len(keep)


def read_attempt(state):
    rows = _read_lines(_p(state, "attempt"))
    if rows:
        return rows[0]
    return ["?", "?", "?"] if os.path.exists(_p(state, "attempt")) else None


def begin_attempt(state, name):
    """인증 시작 표시를 O_EXCL 로 만든다. 이미 있으면 False(다른 실행이 인증 중이거나 중단됨)."""
    os.makedirs(state, exist_ok=True)
    try:
        fd = os.open(_p(state, "attempt"), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    except FileExistsError:
        return False
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(f"{name}\t{os.getpid()}\t{now()}\n")
    return True


def end_attempt(state, name=None):
    """name 을 주면 그 이름의 표시일 때만 지운다."""
    row = read_attempt(state)
    if row is None or (name is not None and row[0] != name):
        return False
    try:
        os.remove(_p(state, "attempt"))
    except FileNotFoundError:
        pass
    return True


def read_retry(state):
    rows = _read_lines(_p(state, "retry-allow"))
    return rows[0][0] if rows else None


def set_retry(state, name):
    os.makedirs(state, exist_ok=True)
    with open(_p(state, "retry-allow"), "w", encoding="utf-8") as f:
        f.write(f"{name}\t{now()}\n")


def clear_retry(state):
    try:
        os.remove(_p(state, "retry-allow"))
    except FileNotFoundError:
        pass


# ── 사용자 발화 기록(승인 문구 대조) ──────────────────────────────

def _norm_text(s):
    return re.sub(r"\s+", " ", s).strip()


def record_prompt(state, text):
    os.makedirs(state, exist_ok=True)
    path = _p(state, "prompts.jsonl")
    t = time.time()
    rows = [r for r in load_prompts(state) if t - r["t"] < PROMPT_TTL][-(PROMPT_KEEP - 1):]
    rows.append({"t": t, "p": text[:4000]})
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.writelines(json.dumps(r, ensure_ascii=False) + "\n" for r in rows)
    os.replace(tmp, path)


def load_prompts(state):
    out = []
    try:
        with open(_p(state, "prompts.jsonl"), encoding="utf-8") as f:
            for line in f:
                try:
                    r = json.loads(line)
                    out.append({"t": float(r["t"]), "p": str(r["p"])})
                except (ValueError, KeyError, TypeError):
                    continue
    except OSError:
        pass
    return out


APPROVAL_MIN_PART = 6  # 발화 일부를 옮길 때 최소 글자 수 — 「예」·「진행」 같은 짧은 말이 아무 발화에나 걸리지 않게


def approval_seen(state, approval, minutes=60):
    """승인 문구가 최근 minutes 분 안의 사용자 발화와 같거나(공백만 정규화), 6자 이상이면서 발화 안에 그대로
    들어 있으면 그 발화 시각(epoch). 아니면 None — Claude 가 지어낸 문구를 막는다."""
    want = _norm_text(approval)
    if not want:
        return None
    t = time.time()
    for r in reversed(load_prompts(state)):
        said = _norm_text(r["p"])
        if t - r["t"] <= minutes * 60 and (want == said or (len(want) >= APPROVAL_MIN_PART and want in said)):
            return r["t"]
    return None
