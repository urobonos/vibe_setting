"""server_lint.py — 읽기 조회 스크립트 금지 패턴 검사 (인계 묶음 03 §1.4·§6.1).

서버로 보내기 전에, 서버에 흔적을 남기거나 상태를 바꾸는 명령을 찾는다. 셸을 낱말·연산자로 나눠 '명령 자리'의
이름과 인자를 표 규칙으로 본다. $( )·백틱·<( )·bash -c·su -c·eval·trap·find -exec·xargs·awk 의 명령 문자열은
안으로 들어가 다시 본다. 여러 파일은 서버에서처럼 이어 붙인 본문으로 본다(따옴표가 파일 경계를 넘는 경우).

한계(반박 검수 몫): 변수로 만든 명령 이름($X …), perl·python·php -r 코드 안, 함수·alias 를 거친 호출,
here-document 본문은 보지 않는다. 목적은 실수 방지이고, 주 방어선은 반박 검수와 승인이다.
"""
import os
import re

import server_common as sc

OK_TARGETS = {"/dev/null", "/dev/stdout", "/dev/stderr", "/dev/fd/1", "/dev/fd/2"}
RESERVED = {"!", "{", "}", "if", "then", "else", "elif", "fi", "do", "done", "while", "until", "esac", "time",
            "coproc"}
SKIP_WHOLE = {"for", "select", "case"}
# sed 쓰기: `w 파일` 명령(주소·; 뒤) · `s///w 파일` 플래그
SED_W_RE = re.compile(r"(?:(?:^|[;\n{}$!\d])\s*|/[gpiImMe0-9]*\s*)[wW]\s+(\S+)")
REDIR_OPS = ["&>>", "<<<", "<<-", "&>", "<<", "<>", ">>", ">|", ">&", "<&", ">", "<"]
CTRL_OPS = [";;&", ";;", ";&", "&&", "||", "|&", "|", ";", "&", "(", ")"]
ASSIGN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*(?:\[[^]]*\])?\+?=")

_GROUPS = {
    "파일 쓰기 명령": "mktemp tee rm mv cp touch mkdir rmdir chmod chown chgrp ln truncate install shred unlink patch "
                "split csplit mkfifo mknod setfacl chattr zip htpasswd useradd userdel usermod groupadd groupdel "
                "visudo chpasswd umount swapoff setenforce iptables-restore ip6tables-restore",
    "프로세스·전원 제어": "pkill killall reboot shutdown halt poweroff init telinit",
    "패키지·인증서 도구": "yum dnf apt apt-get npm composer gem pecl pear certbot certbot-auto letsencrypt "
                  "letsencrypt-auto acme.sh",
    "메일 명령(메일함 읽음 처리)": "mail mailx Mail mutt s-nail sendmail",
    "흔적을 남기는 명령": "logger nohup script at batch flock wall",
    "편집기·페이저(tty 에서 멈춤·기록 파일)": "vi vim nano emacs ed ex less more most watch",
    "DB 클라이언트(DB 는 2단계 DB 실행기로)": "mysql mysqldump mysqladmin mongo mongosh redis-cli psql",
    "서버에서 다른 서버로 접속": "ssh sshpass scp sftp rsync",
}
ALWAYS = {name: label for label, names in _GROUPS.items() for name in names.split()}
SHELLS = {"bash", "sh", "dash", "ksh", "zsh", "ash"}
URL_TOOLS = {"curl", "wget", "lynx", "links", "elinks", "w3m", "http", "https"}
GZIP_LIKE = {"gzip", "gunzip", "bzip2", "bunzip2", "xz", "unxz", "lzma", "unlzma", "zstd", "unzstd", "lz4",
             "compress", "uncompress", "pigz"}
AWKS = {"awk", "gawk", "mawk", "nawk"}
SYSTEMCTL_OK = {"status", "show", "cat", "is-active", "is-enabled", "is-failed", "list-units", "list-unit-files",
                "list-timers", "list-sockets", "list-dependencies", "list-jobs", "help"}
GIT_OK = {"ls-tree", "rev-parse", "log", "config", "hash-object", "remote", "version", "help"}
GIT_GLOBAL_ARG = {"-C", "-c", "--git-dir", "--work-tree", "--namespace"}
PHP_NEED = {"error_log": "", "session.auto_start": "0", "opcache.enable": "0", "opcache.enable_cli": "0"}
WRAP = {  # 이름: (인자를 받는 옵션, 옵션 뒤 건너뛸 위치 인자 수)
    "sudo": ({"-u", "-g", "-C", "-p", "-r", "-t", "-U", "-h", "-D", "-R", "-T", "--user", "--group", "--prompt",
              "--chdir"}, 0),
    "timeout": ({"-s", "-k", "--signal", "--kill-after"}, 1),
    "nice": ({"-n", "--adjustment"}, 0),
    "ionice": ({"-c", "-n", "-p", "-P", "-u", "--class", "--classdata"}, 0),
    "xargs": ({"-I", "-n", "-P", "-d", "-L", "-s", "-E", "-a", "--max-args", "--max-procs", "--delimiter",
               "--max-lines", "--max-chars", "--eof", "--arg-file", "--replace"}, 0),
    "exec": ({"-a"}, 0),
    "stdbuf": ({"-i", "-o", "-e"}, 0),
    "setsid": (set(), 0),
    "chrt": (set(), 1),
    "taskset": (set(), 1),
    "runuser": ({"-u", "-g", "-G", "--user", "--group"}, 0),
}


class Tok:
    __slots__ = ("kind", "text", "line")

    def __init__(self, kind, text, line):
        self.kind, self.text, self.line = kind, text, line


def _base(word):
    return word.rsplit("/", 1)[-1]


def _short(a):
    """'-abc' 꼴 짧은 옵션 묶음이면 글자들, 아니면 ''."""
    return a[1:] if len(a) > 1 and a[0] == "-" and a[1] != "-" else ""


class Linter:
    def __init__(self):
        self.hits = set()

    def hit(self, line, label):
        self.hits.add((line, label))

    # ── 낱말 나누기 ──────────────────────────────────────────────

    def scan(self, text, line=1, depth=0):
        if depth > 8:
            self.hit(line, "중첩이 너무 깊음")
            return
        self._depth = depth
        toks = self.tokenize(text, line, depth)
        cur = []
        for t in toks:
            if t.kind == "op":
                self.simple(cur, depth)
                cur = []
            else:
                cur.append(t)
        self.simple(cur, depth)

    def match_paren(self, text, k, line):
        """text[k] == '(' — 짝 ')' 다음 위치."""
        depth, i, n = 0, k, len(text)
        while i < n:
            c = text[i]
            if c == "\\":
                i += 2
                continue
            if c == "'":
                j = text.find("'", i + 1)
                i = n if j < 0 else j + 1
                continue
            if c == '"':
                j = i + 1
                while j < n and text[j] != '"':
                    j += 2 if text[j] == "\\" else 1
                i = j + 1
                continue
            if c == "#" and (i == 0 or text[i - 1] in " \t\n;"):
                j = text.find("\n", i)
                i = n if j < 0 else j
                continue
            if c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
                if depth == 0:
                    return i + 1
            i += 1
        self.hit(line, "괄호가 닫히지 않음")
        return n

    def match_backtick(self, text, k, line):
        i, n = k, len(text)
        while i < n:
            if text[i] == "\\":
                i += 2
                continue
            if text[i] == "`":
                return i + 1
            i += 1
        self.hit(line, "백틱이 닫히지 않음")
        return n

    def subst(self, text, i, line, depth, buf):
        """i 에서 $(( / $( / ` / <( 로 시작하면 처리하고 (새 i, 새 line), 아니면 None."""
        if text.startswith("$((", i):
            j = self.match_paren(text, i + 1, line)
            self.arith(text, i + 3, j - 2, line, depth)
            buf.append("$((…))")
            return j, line + text.count("\n", i, j)
        if text.startswith("$(", i) or (text[i] in "<>" and text.startswith("(", i + 1)):
            j = self.match_paren(text, i + 1, line)
            self.scan(text[i + 2:j - 1], line, depth + 1)
            buf.append("$(…)")
            return j, line + text.count("\n", i, j)
        if text[i] == "`":
            j = self.match_backtick(text, i + 1, line)
            self.scan(text[i + 1:j - 1].replace("\\`", "`"), line, depth + 1)
            buf.append("`…`")
            return j, line + text.count("\n", i, j)
        return None

    def arith(self, text, start, end, line, depth):
        """산술 본문은 명령이 아니지만(> 는 비교) 그 안의 $( )·백틱은 bash 가 실행한다 — 그것만 들어가 본다."""
        k = start
        while k < end:
            if text.startswith("$(", k) or text[k] == "`":
                r = self.subst(text, k, line, depth, [])
                if r:
                    k, line = r
                    continue
            if text[k] == "\n":
                line += 1
            k += 1

    def dquote(self, text, i, line, depth, buf):
        n = len(text)
        while i < n:
            c = text[i]
            if c == "\\" and i + 1 < n:
                nxt = text[i + 1]
                if nxt == "\n":
                    line += 1
                else:
                    buf.append(nxt if nxt in '$`"\\' else c + nxt)
                i += 2
                continue
            if c == '"':
                return i + 1, line
            if c in "$`":
                r = self.subst(text, i, line, depth, buf) if (c == "`" or text.startswith("$(", i)) else None
                if r:
                    i, line = r
                    continue
            if c == "\n":
                line += 1
            buf.append(c)
            i += 1
        self.hit(line, "큰따옴표가 닫히지 않음")
        return n, line

    def tokenize(self, text, line, depth):
        toks, buf, start = [], None, line
        i, n = 0, len(text)

        def flush():
            nonlocal buf
            if buf is not None:
                toks.append(Tok("w", "".join(buf), start))
                buf = None

        def word():
            nonlocal buf, start
            if buf is None:
                buf, start = [], line
            return buf

        while i < n:
            c = text[i]
            if c == "\\":
                if i + 1 < n and text[i + 1] == "\n":
                    i, line = i + 2, line + 1
                    continue
                word().append(text[i + 1] if i + 1 < n else "")
                i += 2
                continue
            if c == "'":
                j = text.find("'", i + 1)
                if j < 0:
                    self.hit(line, "작은따옴표가 닫히지 않음")
                    j = n
                word().append(text[i + 1:j])
                line += text.count("\n", i, j)
                i = j + 1
                continue
            if text.startswith("$'", i):
                j = i + 2
                while j < n and text[j] != "'":
                    j += 2 if text[j] == "\\" else 1
                if j >= n:
                    self.hit(line, "따옴표가 닫히지 않음")
                word().append(text[i + 2:j])
                line += text.count("\n", i, j)
                i = j + 1
                continue
            if c == '"':
                i, line = self.dquote(text, i + 1, line, depth, word())
                continue
            if c in "$`<>":
                r = self.subst(text, i, line, depth, word()) if (
                    c == "`" or text.startswith("$(", i) or (c in "<>" and text.startswith("(", i + 1))) else None
                if r:
                    i, line = r
                    continue
            if c == "#" and buf is None:
                j = text.find("\n", i)
                i = n if j < 0 else j
                continue
            if c == "\n":
                flush()
                toks.append(Tok("op", "\n", line))
                i, line = i + 1, line + 1
                continue
            if c in " \t\r":
                flush()
                i += 1
                continue
            if c == "(" and buf is None and text.startswith("((", i):  # 산술 (( )) — 명령 아님(안의 $( ) 만 본다)
                j = self.match_paren(text, i, line)
                self.arith(text, i + 2, j - 2, line, depth)
                line += text.count("\n", i, j)
                i = j
                continue
            op = next((o for o in REDIR_OPS if text.startswith(o, i)), None)
            if op:
                w = "".join(buf) if buf is not None else None
                if w is not None and (w.isdigit() or re.fullmatch(r"\{\w+\}", w)):
                    buf = None  # 2> · {fd}> 의 fd
                else:
                    flush()
                toks.append(Tok("r", op, line))
                i += len(op)
                continue
            op = next((o for o in CTRL_OPS if text.startswith(o, i)), None)
            if op:
                flush()
                toks.append(Tok("op", op, line))
                i += len(op)
                continue
            word().append(c)
            i += 1
        flush()
        return toks

    # ── 명령 판정 ────────────────────────────────────────────────

    def simple(self, toks, depth):
        if not toks:
            return
        words, redirs, i = [], [], 0
        while i < len(toks):
            t = toks[i]
            if t.kind == "r":
                tgt = toks[i + 1] if i + 1 < len(toks) and toks[i + 1].kind == "w" else None
                redirs.append((t, tgt))
                i += 2 if tgt else 1
                continue
            words.append(t)
            i += 1
        first = next((w.text for w in words if w.text not in RESERVED), "")
        for op, tgt in redirs:
            if first == "[[" and op.text in (">", "<"):
                continue  # [[ a > b ]] 는 문자열 비교
            self.redirect(op, tgt)
        w = [t.text for t in words]
        k = 0
        while k < len(w):
            if w[k] in SKIP_WHOLE:
                return
            if w[k] == "function":  # `function f { cmd; }` — 키워드·이름만 건너뛰고 본문 첫 명령은 본다
                k += 2
                continue
            if w[k] in RESERVED or ASSIGN_RE.match(w[k]):
                k += 1
                continue
            break
        if k < len(w) and w[k] not in ("[[", "[", "test", "]]"):
            self.command(w[k:], words[k].line, depth)

    def redirect(self, op, tgt):
        o, tt = op.text, (tgt.text if tgt else "")
        if o in ("<<", "<<-"):
            self.hit(op.line, "here-document(서버에 임시 파일)")
        elif o == "<<<":
            self.hit(op.line, "here-string(서버에 임시 파일)")
        elif o in ("<", "<&") or (o == ">&" and (tt.isdigit() or tt == "-")) or tt in OK_TARGETS:
            return
        else:
            self.hit(op.line, f"파일 리다이렉트({o} {tt or '?'})")

    @staticmethod
    def strip_opts(args, with_arg):
        i = 0
        while i < len(args):
            a = args[i]
            if a == "--":
                return args[i + 1:]
            if not a.startswith("-") or a == "-":
                break
            if a.startswith("--"):
                i += 2 if ("=" not in a and a in with_arg) else 1
            elif a[:2] in with_arg:
                i += 1 if len(a) > 2 else 2
            else:
                i += 1
        return args[i:]

    def command(self, w, line, depth):
        while w:  # 감싸는 명령을 벗긴다
            b = _base(w[0])
            if b == "env":
                rest = self.strip_opts(w[1:], {"-u", "-C", "-S", "--unset", "--chdir", "--split-string"})
                while rest and ASSIGN_RE.match(rest[0]):
                    rest = rest[1:]
                w = rest
            elif b in ("command", "builtin"):
                if len(w) > 1 and w[1] in ("-v", "-V"):
                    return  # 찾기만 함
                w = self.strip_opts(w[1:], set())
            elif b == "time":
                if any(a == "-o" or a.startswith("--output") for a in w[1:]):
                    self.hit(line, "time -o(파일 쓰기)")
                w = self.strip_opts(w[1:], {"-f", "-o", "--format", "--output"})
            elif b in WRAP:
                opts, npos = WRAP[b]
                w = self.strip_opts(w[1:], opts)[npos:]
            else:
                break
        if not w:
            return
        head, args = w[0], w[1:]
        b = _base(head)
        if "/init.d/" in head or "/rc.d/" in head:
            if not (args and args[0] == "status"):
                self.hit(line, f"서비스 제어({b} {' '.join(args[:1])})")
            return
        self.rules(b, args, line, depth)

    def rules(self, b, args, line, depth):
        h = lambda label: self.hit(line, label)
        shorts = "".join(_short(a) for a in args)
        if b in ALWAYS:
            h(f"{ALWAYS[b]}({b})")
        elif b == "kill":
            if not (args and (args[0] in ("-0", "-l", "-L") or args[0].startswith("-l"))):
                h("프로세스 제어(kill)")
        elif b == "systemctl":
            sub = next((a for a in args if not a.startswith("-")), None)
            if sub is not None and sub not in SYSTEMCTL_OK:
                h(f"서비스 제어(systemctl {sub})")
        elif b == "service":
            if not (args == ["--status-all"] or (len(args) >= 2 and args[1] == "status")):
                h(f"서비스 제어(service {' '.join(args[:2])})")
        elif b == "chkconfig":
            if args and args[0] != "--list":
                h("서비스 설정(chkconfig)")
        elif b == "nginx":
            if not args or not all(a in ("-v", "-V", "-h", "-?") for a in args):
                h(f"nginx 실행·제어·설정 검사({' '.join(args) or '인자 없음'} — -v·-V 만)")
        elif re.fullmatch(r"php[\d.]*-fpm[\w.-]*|php-fpm[\w.-]*", b):
            if any(a.startswith("-t") or a.startswith("--test") for a in args):
                h(f"{b} -t(오류 로그에 덧붙임)")
            elif not any(a in ("-v", "-i", "-m", "-V", "--version", "--info", "--modules") for a in args):
                h(f"{b} 실행(데몬 시작)")
            else:
                self.php_opts(b, args, line)
        elif re.fullmatch(r"php[\d.]*(?:-cgi[\d.]*)?", b):
            self.php_opts(b, args, line)
        elif b in ("httpd", "apachectl", "apache2ctl", "apache2"):
            if not args or not all(a in ("-v", "-h", "-l", "status", "fullstatus") for a in args):
                h(f"{b} 실행·설정 검사({' '.join(args) or '인자 없음'} — -v 만)")
        elif b == "rpm":
            longw = ("--install", "--upgrade", "--erase", "--freshen", "--import", "--rebuilddb", "--initdb",
                     "--setperms", "--setugids", "--restore", "--reinstall", "--addsign", "--resign", "--delsign")
            if any(a.split("=")[0] in longw for a in args) or any(_short(a)[:1] in ("i", "U", "e", "F") for a in args):
                h("rpm 설치·삭제")
        elif b == "dpkg":
            if not args or args[0] not in ("-l", "-L", "-s", "-S", "-p", "--list", "--listfiles", "--status",
                                           "--search", "--print-avail", "--get-selections"):
                h("dpkg 변경")
        elif b in ("pip", "pip3"):
            if not args or args[0] not in ("list", "show", "freeze", "--version", "-V"):
                h(f"패키지 도구({b})")
        elif b == "git":
            self.git(args, line)
        elif b == "crontab":
            if "-l" not in args:
                h("crontab 변경")
        elif b == "sed":
            if any(a.startswith("--in-place") for a in args) or any(
                    "i" in _short(a) for a in args if not a.startswith(("-e", "-f", "-l"))):
                h("sed -i(파일 수정)")
            for prog in self.sed_scripts(args):
                if any(m.group(1) not in OK_TARGETS for m in SED_W_RE.finditer(prog)):
                    h("sed w(파일 쓰기)")
                    break
        elif b == "perl":
            for a in args:
                s = _short(a)
                if s and s[0] not in "MmIeExX" and "i" in re.split("[eE]", s)[0]:
                    h("perl -i(파일 수정)")
        elif b == "sort":
            if any(a.startswith("--output") or "o" in _short(a) for a in args):  # -o · -uo · -no/tmp/x
                h("sort -o(파일 쓰기)")
        elif b == "uniq":
            if len([a for a in args if not a.startswith("-")]) >= 2:
                h("uniq 출력 파일(파일 쓰기)")
        elif b == "dd":
            if any(a.startswith("of=") and a[3:] not in OK_TARGETS for a in args):
                h("dd of=(파일 쓰기)")
        elif b == "tar":
            first = args[0] if args and not args[0].startswith("-") else ""
            letters = shorts + first
            longs = [a.split("=")[0] for a in args if a.startswith("--")]
            writes = set("cruA") & set(letters) or set(longs) & {"--create", "--append", "--update", "--delete",
                                                                  "--catenate", "--concatenate"}
            extract = "x" in letters or set(longs) & {"--extract", "--get"}
            if writes or (extract and not ("O" in letters or "--to-stdout" in longs)):
                h("tar 만들기·풀기(파일 쓰기)")
        elif b in GZIP_LIKE:
            if not (set(args) & {"-c", "--stdout", "--to-stdout", "-l", "--list", "-t", "--test"} or set(shorts) & set("clt")):
                h(f"{b}(파일을 바꿈 — -c·-l·-t 만)")
        elif b == "unzip":
            if not set(args) & {"-l", "-p", "-t", "-v", "-Z", "-z"}:
                h("unzip(파일 풀기)")
        elif b == "find":
            self.find(args, line, depth)
        elif b in AWKS:
            self.awk(args, line, depth)
        elif b == "eval":
            self.scan(" ".join(args), line, depth + 1)
        elif b == "trap":
            if args and not args[0].startswith("-"):
                self.scan(args[0], line, depth + 1)
        elif b in SHELLS:
            for i, a in enumerate(args):
                if "c" in _short(a):
                    self.scan(args[i + 1] if i + 1 < len(args) else "", line, depth + 1)
                    break
        elif b in ("su", "sudo", "runuser"):
            for i, a in enumerate(args):
                if a in ("-c", "--command"):
                    self.scan(args[i + 1] if i + 1 < len(args) else "", line, depth + 1)
                elif a.startswith("--command="):
                    self.scan(a.split("=", 1)[1], line, depth + 1)
        elif b in ("iptables", "ip6tables"):
            write = {"-A", "-I", "-D", "-F", "-X", "-N", "-P", "-R", "-Z", "-E", "--append", "--insert", "--delete",
                     "--flush", "--zero", "--policy", "--new-chain", "--delete-chain", "--replace", "--rename-chain"}
            if set(args) & write or set(shorts) & set("AIDFXNPRZE") or not (set(shorts) & set("LS") or
                                                                           set(args) & {"--list", "--list-rules"}):
                h(f"{b} 변경(-L·-S 만)")
        elif b == "firewall-cmd":
            if any(a.startswith(("--add", "--remove", "--reload", "--complete-reload", "--runtime-to-permanent",
                                 "--set", "--new", "--delete", "--panic", "--change", "--load")) for a in args):
                h("firewall-cmd 변경")
        elif b == "sysctl":
            if any(a in ("-w", "--write", "--load", "--system") or a.startswith("-p") or
                   ("=" in a and not a.startswith("-")) for a in args):
                h("sysctl 변경")
        elif b == "ip":
            if set(args) & {"add", "del", "delete", "set", "flush", "change", "replace", "append", "prepend",
                            "save", "restore"}:
                h("ip 변경")
        elif b == "mount":
            if args and args != ["-l"]:
                h("mount 변경")
        elif b == "swapon":
            if not set(args) & {"-s", "--show", "--summary"}:
                h("swapon 변경")
        elif b == "passwd":
            if not set(args) & {"-S", "--status"}:
                h("passwd 변경")
        elif b == "chage":
            if "-l" not in args:
                h("chage 변경")
        elif b in ("hostnamectl", "timedatectl", "localectl"):
            if args and args[0] not in ("status", "show", "list-timezones"):
                h(f"{b} 변경")
        elif b == "journalctl":
            if any(a.startswith(("--rotate", "--vacuum", "--flush", "--sync", "--setup-keys", "--update-catalog",
                                 "--follow")) or a == "-f" for a in args):
                h("journalctl 변경·따라가기")
        elif b == "logrotate":
            if not set(args) & {"-d", "--debug"}:
                h("logrotate 실행")
        elif b == "tail":
            if any(a in ("-f", "-F", "--follow") or a.startswith("--follow") or
                   (_short(a) and not _short(a)[0].isdigit() and set(_short(a)) & set("fF")) for a in args):
                h("tail -f(끝나지 않음)")
        elif b == "top":
            if "b" not in shorts:
                h("top(-b 없이 — tty 에서 멈춤)")
        elif b == "openssl":
            for i, a in enumerate(args):
                if a in ("-out", "-keyout", "-writerand") and (args[i + 1] if i + 1 < len(args) else "") not in OK_TARGETS:
                    h(f"openssl {a}(파일 쓰기)")
        elif b == "ssh-keygen":
            if not set(shorts) & set("lF"):
                h("ssh-keygen(키·known_hosts 변경)")
        elif b == "docker":
            if args and args[0] not in ("ps", "images", "inspect", "logs", "version", "info", "top", "stats"):
                h(f"docker {args[0]}")
        if b == "curl":
            self.curl(args, line)
        elif b == "wget":
            j = " ".join(args)
            if not ("--spider" in args or re.search(r"(?:^|\s)-\w*O\s*-(?:\s|$)|--output-document[= ]-(?:\s|$)", j)) \
                    or "b" in shorts:
                h("wget 파일 저장(-O - 또는 --spider 만)")
        if b in URL_TOOLS:
            self.hook_url(args, line)

    def php_opts(self, b, args, line):
        d, i = {}, 0
        while i < len(args):
            a = args[i]
            if a == "-d" and i + 1 < len(args):
                kv, i = args[i + 1], i + 2
            elif a.startswith("-d") and len(a) > 2:
                kv, i = a[2:], i + 1
            else:
                i += 1
                continue
            k, _, v = kv.partition("=")
            d[k.strip()] = v.strip()
        bad = [f"{k}={v}" for k, v in PHP_NEED.items() if d.get(k) != v]
        if bad:
            self.hit(line, f"PHP 실행에 -d {' -d '.join(bad)} 필요({b})")

    def git(self, args, line):
        i = 0
        while i < len(args):
            a = args[i]
            if a in GIT_GLOBAL_ARG:
                i += 2
            elif a.startswith("-"):
                i += 1
            else:
                break
        if i >= len(args):
            return
        sub, rest = args[i], args[i + 1:]
        bad = sub not in GIT_OK
        if sub == "config":
            bad = not set(rest) & {"--get", "--get-all", "--get-regexp", "--get-urlmatch", "-l", "--list"} or bool(
                set(rest) & {"--add", "--unset", "--unset-all", "--replace-all", "--rename-section",
                             "--remove-section", "-e", "--edit"})
        elif sub == "hash-object":
            bad = "-w" in rest
        elif sub == "remote":
            bad = bool(rest) and rest[0] not in ("-v", "--verbose", "get-url")
        if bad or any(a.startswith("--output") for a in rest):
            self.hit(line, f"git {sub}(허용: ls-tree·rev-parse·log·config 읽기·hash-object(-w 없음)·remote -v)")

    def find(self, args, line, depth):
        i = 0
        while i < len(args):
            a = args[i]
            if a in ("-delete", "-fprint", "-fprint0", "-fprintf", "-fls"):
                self.hit(line, f"find {a}(파일 쓰기·지우기)")
            if a in ("-exec", "-execdir", "-ok", "-okdir"):
                j = i + 1
                while j < len(args) and args[j] not in (";", "+"):
                    j += 1
                if j > i + 1:
                    self.command(args[i + 1:j], line, depth + 1)
                i = j + 1
                continue
            i += 1

    def awk(self, args, line, depth):
        prog, i = None, 0
        while i < len(args):
            a = args[i]
            if a in ("-i", "--include") and i + 1 < len(args) and args[i + 1].startswith("inplace"):
                self.hit(line, "awk -i inplace(파일 수정)")
            if a.startswith("-i") and "inplace" in a:
                self.hit(line, "awk -i inplace(파일 수정)")
            if a in ("-F", "-v", "-f", "-E", "-i", "-l", "--field-separator", "--assign", "--file", "--include",
                     "--load"):
                if a in ("-f", "-E", "--file"):
                    return  # 프로그램이 서버 파일 — 못 본다
                i += 2
                continue
            if a.startswith("-") and a != "-":
                i += 1
                continue
            prog = a
            break
        if prog:
            self.awk_prog(prog, line, depth)

    def awk_prog(self, prog, line, depth):
        if re.search(r"\bsystem\s*\(", prog):
            self.hit(line, "awk system()")
        n = len(prog)
        for m in re.finditer(r"\bprintf?\b", prog):
            j, par = m.end(), 0
            while j < n:
                c = prog[j]
                if c == '"':
                    k = j + 1
                    while k < n and prog[k] != '"':
                        k += 2 if prog[k] == "\\" else 1
                    j = k + 1
                    continue
                if c in "([":
                    par += 1
                elif c in ")]":
                    par -= 1
                elif c in ";}\n" and par <= 0:
                    break
                elif c == ">" and par <= 0:
                    tgt = prog[j + 1:].lstrip(">").lstrip()
                    mt = re.match(r'"((?:[^"\\]|\\.)*)"', tgt)
                    if not (mt and mt.group(1) in OK_TARGETS):
                        self.hit(line, "awk 파일 출력(print >)")
                    break
                elif c == "|" and par <= 0:
                    if prog[j + 1:j + 2] == "|":
                        j += 2
                        continue
                    mt = re.match(r'&?\s*"((?:[^"\\]|\\.)*)"', prog[j + 1:].lstrip())
                    if mt:
                        self.scan(mt.group(1).replace('\\"', '"'), line, depth + 1)
                    else:
                        self.hit(line, "awk 명령 파이프(문자열이 아닌 명령)")
                    break
                j += 1
        for mt in re.finditer(r'"((?:[^"\\]|\\.)*)"\s*\|\s*getline', prog):
            self.scan(mt.group(1).replace('\\"', '"'), line, depth + 1)

    def curl(self, args, line):
        bad_long = {"--output", "--remote-name", "--remote-name-all", "--upload-file", "--cookie-jar", "--create-dirs",
                    "--dump-header", "--output-dir", "--trace", "--trace-ascii", "--libcurl", "--etag-save", "--hsts",
                    "--alt-svc", "--stderr"}
        takes = set("HdXuAeEFKmrwxyYzbCtQUoDTc")
        for i, a in enumerate(args):
            nxt = args[i + 1] if i + 1 < len(args) else ""
            if a.startswith("--"):
                k, _, v = a.partition("=")
                if k in bad_long:
                    val = v if "=" in a else nxt
                    if not (k in ("--output", "--dump-header", "--stderr") and (val == "-" or val in OK_TARGETS)):
                        self.hit(line, f"curl {k}(파일 쓰기)")
                continue
            s = _short(a)
            for li, ch in enumerate(s):
                if ch in "oOTcD":
                    val = s[li + 1:] or nxt
                    if not (ch in "oD" and (val == "-" or val in OK_TARGETS)):
                        self.hit(line, f"curl -{ch}(파일 쓰기)")
                    break
                if ch in takes:
                    break

    @staticmethod
    def sed_scripts(args):
        """sed 스크립트 인자: -e/--expression 값들, 없으면 첫 비옵션 인자."""
        out, it, explicit = [], iter(range(len(args))), False
        for k in it:
            a = args[k]
            if a in ("-e", "--expression") or (_short(a).endswith("e") and not a.startswith("--")):
                explicit = True
                if k + 1 < len(args):
                    out.append(args[k + 1])
                    next(it, None)
            elif a.startswith("--expression="):
                explicit = True
                out.append(a.split("=", 1)[1])
            elif a in ("-f", "--file", "-l", "--line-length"):
                next(it, None)
            elif not a.startswith("-") and not explicit and not out:
                out.append(a)
        return out

    def hook_url(self, args, line):
        for a in args:
            if "hook/hook.php" in sc.hook_php_url(a):
                self.hit(line, "hook.php URL 호출(배포가 돌 수 있음 — 00 §3-1)")


def lint_files(pairs):
    """pairs = [(이름, 본문)] — 서버에서처럼 '\\n' 으로 이어 붙여 검사. → ['이름:줄 사유', ...]"""
    starts, pos = [], 1
    for _, text in pairs:
        starts.append(pos)
        pos += text.count("\n") + 1
    lt = Linter()
    lt.scan("\n".join(t for _, t in pairs), 1)
    out = []
    for ln, label in sorted(lt.hits):
        k = max(i for i, s in enumerate(starts) if s <= ln) if starts else 0
        name = os.path.basename(pairs[k][0]) if pairs else "?"
        out.append(f"{name}:{ln - starts[k] + 1} {label}")
    return out


def lint_text(text, name="script"):
    return lint_files([(name, text)])
