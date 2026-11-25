"""server 플러그인 공용 — 경로·대장·잠금·발화 기록. bin/server_run.py 와 hooks/server_hooks.py 가 같이 쓴다.

상태 폴더(state/server) 파일:
  auth-lock     인증 실패 기록 `이름\t종류\t시각` (줄마다 1건). 있으면 어느 서버도 접속하지 않는다.
  attempt       인증 진행 중 표시 `이름\tpid\t시각` — O_EXCL 로 만들고 인증이 끝나면 지운다. 만든 프로세스는 살아 있는 동안
                파일 밖 1바이트에 OS 잠금을 쥔다(주인 생존 확인 — pid 재사용과 무관, 죽으면 OS 가 푼다).
                동시에 두 실행이 인증하지 못하게 하고, 인증 도중 죽은 실행은 표시가 남아 잠긴 쪽으로 둔다(fail-closed).
  retry-allow   사용자 「<이름> 다시」 뒤 그 이름 1회만 허용 `이름\t시각\tepoch`. 그 이름 실행이 끝나면(결과 무관) 지운다.
                60분 지나면 무시한다(재시도하지 않기로 했을 때 다른 서버가 계속 막히지 않게).
  prompts.jsonl 최근 사용자 발화(승인 문구 대조용) — 최근 20건·6시간만 둔다.
  run-log.tsv   승인 뒤 시도 기록(시작 줄 + 끝 줄). IP·비밀 없음.
"""
import datetime
import json
import os
import posixpath
import re
import time
import urllib.parse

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
    try:
        with open(path, encoding="utf-8-sig") as f:
            lines = f.read().split("\n")
    except UnicodeDecodeError:
        return [], [(0, "UTF-8 아님")]
    for ln, line in enumerate(lines, 1):
        line = line.rstrip("\r")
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
        if not 1 <= port <= 65535:  # Windows 는 65536 으로 나눈 나머지로 붙는다 — 95539 가 30003 이 된다
            errors.append((ln, f"port 범위 {port}"))
            continue
        if not col[0] or not col[2]:  # 빈 host 는 로컬 PC 로 풀린다
            errors.append((ln, "이름·host 빈 칸"))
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
    """가드용 — 형식 오류 줄도 host 칸이 있으면 넣는다(막는 쪽으로). 대장이 없으면 빈 집합, 있는데 못 읽으면 None."""
    hosts = set()
    try:
        with open(path, encoding="utf-8-sig") as f:
            for line in f:
                if line.lstrip().startswith("#"):
                    continue
                col = line.rstrip("\r\n").split("\t")
                if len(col) >= 3 and col[2].strip():
                    hosts.add(col[2].strip())
    except FileNotFoundError:
        pass
    except (OSError, ValueError):  # UTF-8 아님(UnicodeDecodeError)·권한 — host 를 모른다
        return None
    return hosts


# ── 잠금·시도 중·재시도 허용 ──────────────────────────────────────

def _p(state, name):
    return os.path.join(state, name)


def _retry_os(fn, *args):
    """Windows 는 다른 프로세스가 잠깐 연 파일의 열기·지우기를 PermissionError 로 거절한다(3차 검수 실측 1/9855).
    최대 1초 다시 해 본다 — 그래도 안 되면 그 예외를 그대로 올린다."""
    for i in range(20):
        try:
            return fn(*args)
        except PermissionError:
            if i == 19:
                raise
            time.sleep(0.05)


def _remove(path):
    """지운다(없으면 그만). 끝내 못 지우면 False — 표시가 남아 잠긴 쪽으로 보인다."""
    try:
        _retry_os(os.remove, path)
    except FileNotFoundError:
        pass
    except OSError:
        return False
    return True


def _read_lines(path):
    def rd():
        with open(path, encoding="utf-8") as f:
            return [ln.rstrip("\r\n").split("\t") for ln in f if ln.strip()]
    try:
        return _retry_os(rd)
    except FileNotFoundError:
        return []
    except (OSError, UnicodeDecodeError):
        return [["?", "?", "?"]]  # 읽을 수 없으면 깨진 것 — 잠긴 쪽으로 본다


def read_locks(state):
    """잠금 줄 목록. 파일이 있는데 비었거나 못 읽으면 [['?','?','?']] — 있는 것만으로 잠긴 것으로 본다."""
    path = _p(state, "auth-lock")
    if not os.path.exists(path):
        return []
    return _read_lines(path) or [["?", "?", "?"]]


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
        _remove(path)
    return len(rows) - len(keep)


def read_attempt(state):
    rows = _read_lines(_p(state, "attempt"))
    if rows:
        return rows[0]
    return ["?", "?", "?"] if os.path.exists(_p(state, "attempt")) else None


_OWNER_BYTE = 1 << 20  # 내용 밖 바이트 — 잠가도 읽기는 막히지 않는다


def _try_lock(fd):
    """attempt 파일의 주인 바이트를 비차단 배타 잠금. 성공 True(= 쥔 주인이 없음)."""
    try:
        if os.name == "nt":
            import msvcrt
            os.lseek(fd, _OWNER_BYTE, os.SEEK_SET)
            msvcrt.locking(fd, msvcrt.LK_NBLCK, 1)
        else:
            import fcntl
            fcntl.lockf(fd, fcntl.LOCK_EX | fcntl.LOCK_NB, 1, _OWNER_BYTE)
        return True
    except OSError:
        return False


def _unlock(fd):
    try:
        if os.name == "nt":
            import msvcrt
            os.lseek(fd, _OWNER_BYTE, os.SEEK_SET)
            msvcrt.locking(fd, msvcrt.LK_UNLCK, 1)
        else:
            import fcntl
            fcntl.lockf(fd, fcntl.LOCK_UN, 1, _OWNER_BYTE)
    except OSError:
        pass


def begin_attempt(state, name):
    """인증 시작 표시를 O_EXCL 로 만들고 주인 잠금을 쥔다 → fd. 이미 있으면 None(다른 실행이 인증 중이거나 중단됨).
    주인 잠금을 끝내 못 쥐면 만든 표시를 거두고 None — 잠금 없이 인증하면 살아 있어도 「끊긴 표시」로 보여 지워질 수 있다."""
    os.makedirs(state, exist_ok=True)
    try:
        fd = os.open(_p(state, "attempt"), os.O_RDWR | os.O_CREAT | os.O_EXCL, 0o600)
    except FileExistsError:
        return None
    for _ in range(20):  # 다른 실행·hook 의 주인 확인(attempt_alive)이 그 바이트를 잠깐 쥘 수 있다 — 최대 1초 (4차 검수 1/780)
        if _try_lock(fd):
            break
        time.sleep(0.05)
    else:
        os.close(fd)
        _remove(_p(state, "attempt"))  # 아직 빈 표시라 다른 쪽은 「?」로 보고 지우지 않는다 — 우리 것만 거둔다
        return None
    os.lseek(fd, 0, os.SEEK_SET)
    os.write(fd, f"{name}\t{os.getpid()}\t{now()}\n".encode("utf-8"))
    return fd


def attempt_alive(state):
    """attempt 표시의 주인 프로세스가 살아 있으면 True. 표시가 없거나 주인이 죽었으면 False."""
    try:
        fd = os.open(_p(state, "attempt"), os.O_RDWR)
    except FileNotFoundError:
        return False
    except OSError:
        return True  # 열 수 없음 — 판정 못 함, 살아 있는 쪽(지우지 않는 쪽)으로
    try:
        if _try_lock(fd):
            _unlock(fd)
            return False
        return True
    finally:
        os.close(fd)


def end_attempt(state, fd):
    """begin_attempt 가 준 fd 의 표시를 지운다 — 파일의 pid 가 이 프로세스일 때만(남의 표시는 건드리지 않는다)."""
    _unlock(fd)
    os.close(fd)
    row = read_attempt(state)
    if row is not None and len(row) > 1 and row[1] == str(os.getpid()):
        _remove(_p(state, "attempt"))


def drop_dead_attempt(state, name):
    """주인이 죽은 name 표시만 지운다(사용자 「<이름> 다시」). 살아 있으면 False."""
    row = read_attempt(state)
    if row is None or row[0] != name or attempt_alive(state):
        return False
    return _remove(_p(state, "attempt"))


RETRY_TTL = 3600


def read_retry(state):
    rows = _read_lines(_p(state, "retry-allow"))
    if not rows:
        return None
    try:
        if time.time() - float(rows[0][2]) > RETRY_TTL:
            return None
    except (IndexError, ValueError):
        pass  # 시각을 못 읽으면 유효한 것으로(막는 쪽)
    return rows[0][0]


def set_retry(state, name):
    os.makedirs(state, exist_ok=True)
    with open(_p(state, "retry-allow"), "w", encoding="utf-8") as f:
        f.write(f"{name}\t{now()}\t{time.time():.0f}\n")


def clear_retry(state, name=None):
    """name 을 주면 그 이름의 허용일 때만 지운다."""
    rows = _read_lines(_p(state, "retry-allow"))
    if name is not None and rows and rows[0][0] != name:
        return
    _remove(_p(state, "retry-allow"))


# ── 사용자 발화 기록(승인 문구 대조) ──────────────────────────────

def unattended():
    """사람이 없는 세션(claude -p·SDK) — 그 프롬프트는 다른 Claude 가 쓴 글이고, 그 세션에는 물어볼 사용자가 없다
    (실측: ATTENDED=0 · ENTRYPOINT=sdk-cli, 대화형은 1 · cli). 값이 없는 옛 판은 사람 있음으로 본다.
    hook(발화 기록·해제 안 함)과 접속층(승인 대조 안 함, 12)이 같은 정의를 쓴다."""
    return (os.environ.get("CLAUDE_CODE_SESSION_ATTENDED") == "0"
            or os.environ.get("CLAUDE_CODE_ENTRYPOINT", "").startswith("sdk"))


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


def said_recently(state, text, minutes=60):
    """text 가 최근 minutes 분 안의 사용자 발화와 같거나(공백만 정규화), 6자 이상이면서 발화 안에 그대로
    들어 있으면 그 발화 시각(epoch). 아니면 None — Claude 가 지어낸 문구·지문을 막는다."""
    want = _norm_text(text)
    if not want:
        return None
    t = time.time()
    for r in reversed(load_prompts(state)):
        said = _norm_text(r["p"])
        if t - r["t"] <= minutes * 60 and (want == said or (len(want) >= APPROVAL_MIN_PART and want in said)):
            return r["t"]
    return None


# 인계 묶음 00 §5-1: 승인 문구 「예」「시작」「실행」「진행」. 낱말 단위로 본다(「예시」·「실행 중인」은 승인 아님).
_YES_RE = re.compile(r"(?:예|네|넵|ㅇㅇ|ㅇㅋ|ok|okay|yes|승인|진행|시작|실행)"
                     r"(?:요|해|해요|해줘|해주세요|하세요|하십시오|합니다|하겠습니다|합시다|하자|함|됨|ㄱ)?")
_INTERJ = {"예", "네", "넵", "ㅇㅇ", "ㅇㅋ", "ok", "okay", "yes"}  # 대답 머리에 오는 말
_TAIL_FILLER = {"주세요", "주십시오", "줘", "요", "바랍니다", "부탁해요", "부탁합니다", "부탁드립니다", "please"}
_NEG_RE = re.compile(r"않|아니|아뇨|말고|말아|하지\s*마|중단|중지|보류|멈춰|기다려|잠깐|취소|그만|"
                     r"(?:^|\s)(?:안|못)(?=\s|$|해|돼|됨|함|할)|\b(?:no|nope|not|stop|wait|don'?t|cancel|abort)\b|"
                     r"never\s*mind|[?？]\s*$")  # 끝의 물음표 = 되묻는 말
_SOLO = ("실행", "시작")  # 「테스트 먼저 실행」처럼 다른 일을 시키는 말과 갈리지 않는다 — 단독이거나 대답 머리 뒤일 때만


def is_yes(text):
    """발화 전체가 승인 대답인가 — 부정이 없고, 승인 낱말이 끝(「…진행해 주세요」)이나 대답 머리(「네 …」)에 있다.
    「진행 상황 확인해줘」·「승인 대기 건수」·「네 개만 봐줘」처럼 낱말이 문장 가운데 쓰인 요청은 승인이 아니다."""
    low = text.lower()
    if _NEG_RE.search(low):
        return False
    toks = re.findall(r"[0-9a-z가-힣ㄱ-ㅎ]+", low)
    while toks and toks[-1] in _TAIL_FILLER:
        toks.pop()
    if not toks:
        return False
    if toks[0] in _INTERJ:
        return True
    if not _YES_RE.fullmatch(toks[-1]):
        return False
    return len(toks) == 1 or not toks[-1].startswith(_SOLO)


def approval_check(state, approval, not_before=0.0, minutes=60):
    """--approval 문구를 사용자 발화와 대조 → (발화 시각, "") 또는 (None, 사유).
    문구는 최근 발화와 같거나 그 안의 6자 이상 조각이어야 하고, 그 발화가 not_before(보낼 스크립트를 마지막으로
    고친 시각) 뒤여야 하며, 발화 전체가 승인 대답이어야 한다(is_yes — 잘라 낸 조각이 아니라 원 발화로 본다).
    사유: NOT FOUND · BEFORE SCRIPT(스크립트를 쓰기 전 발화 — 요청 문장·옛 승인) · NOT A YES."""
    want = _norm_text(approval)
    why = "NOT FOUND"
    if not want:
        return None, why
    t = time.time()
    for r in reversed(load_prompts(state)):
        said = _norm_text(r["p"])
        if t - r["t"] > minutes * 60 or not (want == said or (len(want) >= APPROVAL_MIN_PART and want in said)):
            continue
        if r["t"] < not_before:
            why = "BEFORE SCRIPT" if why == "NOT FOUND" else why
            continue
        if not is_yes(r["p"]):
            why = "NOT A YES"
            continue
        return r["t"], ""
    return None, why


def hook_php_url(s):
    """hook.php URL 판정용 정규화 — 퍼센트 3회 해제, \\ → /, // 접기, 소문자, ./·../ 접기. 둘 다 돌려준다."""
    for _ in range(3):
        s = urllib.parse.unquote(s)
    s = re.sub(r"/+", "/", s.replace("\\", "/")).lower()
    return s + " " + posixpath.normpath(s)
