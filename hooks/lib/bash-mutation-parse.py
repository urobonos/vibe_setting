"""worktree-enforce.sh Bash 모드 판정 — 명령에서 파일 쓰기(MUT 명령 · 쓰기 리다이렉트)와 그 대상을 뽑는다.

입력: PreToolUse payload(JSON)를 stdin 으로 받는다.
출력: 1행 = '1'/'0'(mutation 여부), 2행~ = 대상 경로(미해석이 있으면 '__UNRESOLVED__').
파싱 실패 · 예외 = '1' + '__UNRESOLVED__' — 호출부가 cwd 기준으로 막는다(fail-closed).

판정은 두 단계다.
1. flatten() — shlex 가 모르는 bash 문법을 먼저 푼다. 명령으로 실행되는 글자는 그대로 두고, 데이터인 글자만 가린다.
   - 따옴표 안 · 데이터 heredoc 본문의 연산자 · 따옴표 · 역슬래시 글자는 사설 영역 문자로 가린다
     → 리다이렉트 · 절 분리 · 따옴표 짝으로 읽히지 않는다(`grep ">"` · 본문의 `=>` · `it's`).
   - 명령 치환 `$( )` · 백틱 · 프로세스 치환 `<( )` `>( )` 은 자리에 `$S` 를 두고 안쪽을 따로 펼쳐 절로 붙인다
     → 따옴표 안에 있어도 안쪽 명령을 검사하고, 안쪽의 중첩 따옴표가 바깥 따옴표를 깨지 않는다.
     `$S` 가 대상 자리에 남으면 호출부의 `$` 규칙이 미해석으로 막는다.
   - heredoc 본문은 그 줄에 셸(bash · sh · zsh · dash · ksh, 명령 자리의 source · . · eval)이 있으면 명령으로 펼친다.
     치환을 셸이 다시 읽는 줄(bash -c "$(cat <<EOF …)" · eval)이면 치환 안의 heredoc 본문도 명령이다.
     아니면 데이터다 — 본문은 검사하지 않는다(cat > x.sh <<EOF 로 스크립트를 쓰는 본문의 rm · cp · > 는 실행이 아니다).
     구분자에 따옴표가 없으면 명령 치환은 실행되므로 그 안쪽만 절로 뽑는다.
   - `(( ))` 산술 명령은 안쪽을 따로 펼친다 — 안의 `<<`(비트 이동)를 heredoc 으로 읽어 뒤 줄을 본문으로 삼키지 않는다.
   - 주석(단어 첫 글자 `#`)은 줄 끝까지 지운다. shlex 주석 처리는 줄바꿈을 절 구분으로 바꾼 뒤라 뒤 명령 전체를 삼키고,
     단어 가운데 `#` 도 주석으로 읽는다 — 그래서 shlex 주석은 끈다.
2. shlex 토큰화 → 명령 자리의 MUT 명령 · 쓰기 리다이렉트 대상을 모은다.
   - 연산자(| || && ; & ( ) |&) 뒤 · 줄 머리 = 명령 자리. env-prefix(VAR=val)는 건너뛴다.
   - wrapper {sudo, xargs, command, exec, nohup, env} 뒤도 명령 자리다(xargs rm · command rm 은 잡고, command -v rm · which rm 은 통과).
   - 쓰기 리다이렉트 대상이 /dev/ · fd(&) 면 무해, 실제 파일이면 대상이다. 입력 리다이렉트(< << <<<)의 피연산자는 읽는 쪽이라 대상이 아니다.
   - git 은 MUT 가 아니다 — git show · log · diff 같은 읽기 명령은 쓰기 리다이렉트가 없으면 통과한다(git 은 branch-enforce 소관).
   - sed 는 -i · --in-place 일 때만 편집이다 — 스크립트 인자(-e · -f 가 없으면 첫 비옵션 인자)를 뺀 파일 인자가 대상이다(sed_inplace).
     파일 인자가 없으면(xargs sed -i 등) 대상 미상으로 막는다. perl -i 등 다른 제자리 편집기는 보지 않는다.

3. cd 추적 — 셸 의미대로 따라간다. cd 는 같은 셸에서 `;` · 줄바꿈 · `&&` 뒤에도 남는다.
   기준으로 삼는 cd = 대상이 리터럴 절대경로(또는 확정된 기준 아래 상대경로). `&&` 목록 안에서는 그대로 기준이고(실패하면 뒤가 안 돈다),
   목록 밖(; · 줄바꿈 뒤)까지는 판정 시점에 실재하는 디렉토리일 때만 남긴다 — 실패할 cd 가 아니다(확인 못 하는 MSYS 마운트 꼴은 목록 안에서만).
   그 밖의 cd(변수 · 없는 디렉토리 · cd - · 인자 없음 · pushd · popd)는 위치 미상(cd_lost)으로 두고 그 뒤 상대 대상은 미해석으로 막는다.
   위치 미상이 되는 곳: 조건부 cd(`a && cd X` · `a || cd X`) 뒤의 `;` · cd 가 든 목록의 `||` · `&` 뒤 · cd 가 든 파이프 원소의 `|` 뒤.
   `( … )` 는 들어갈 때 위치를 저장하고 나올 때 되돌린다. 명령 치환 · 셸이 읽는 heredoc 본문은 표지(SUB_OPEN · BODY_OPEN · GRP_CLOSE)로
   감싼다 — 치환은 끝에 모여 붙으므로 앞선 cd 가 하나라도 있으면 위치 미상에서 시작하고, 본문 안에 cd 가 있으면 끝난 뒤 위치 미상이다.
   잔여 누수: 같은 명령 안에서 cd 앞에 그 디렉토리를 지우거나 바꾸는 꼴(`rm -r X; cd X; > a` — rm 자체는 판정을 받는다).

잔여 누수(추적 안 함 — Claude 가 쓰지 않는 꼴 + 다층 방어): `>& file` · 옵션이 끼인 xargs(-0 · -I) rm · timeout ·
  셸이 읽는 문자열 인자(bash -c '…' · eval '…') · 예약어 뒤 명령(do · then · else · if · while · { · ! · time 뒤의 rm —
  예약어가 명령 자리를 먹는다).
변수는 같은 명령 안 단독 리터럴 절대경로 대입(조건 = literal_vars)만 그 뒤 대상에서 값으로 바꾼다.
  그 밖의 `$VAR` 대상은 미해석으로 막는다(read · 조건부 대입 · 서브셸 · builtin · 산술로 값이 달라질 수 있어 정적으로 믿지 않는다).
  잔여 누수: 환경에서 들여온 함수(BASH_FUNC_*)가 mkdir 같은 명령 이름을 덮어 변수를 바꾸는 꼴은 보지 않는다.
잔여 오탐: cp · mv 의 원본 인자도 대상으로 센다. 변수 치환은 보수적이라 같은 명령에 작은따옴표 · 중괄호 · glob(* ? [) ·
  명령 이름 자리의 SAFE 밖 builtin(export · read · [ · test …) · 다른 `$` 전개가 하나라도 있으면 리터럴로 쓴 경로와 달리 막힌다.
"""
import json
import os
import re
import shlex
import sys

MUT = {'rm', 'mv', 'cp', 'mkdir', 'touch', 'tee', 'dd', 'truncate'}
OPS = {'|', '||', '&&', ';', '&', '(', ')', '|&'}   # |& = 결합 파이프(2>&1|), punctuation_chars 가 한 토큰으로 묶는다
WRAP = {'sudo', 'xargs', 'command', 'exec', 'nohup', 'env'}   # 다음 토큰도 명령 자리
REDIR = ('>', '>>', '&>', '&>>', '>|')       # 파일 쓰기 리다이렉트(>& 는 fd 모호라 뺀다)
FDDUP = ('>&', '<&')                         # fd 복제(2>&1) — 대상도 fd
INREDIR = ('<', '<<', '<<<')                 # 입력 리다이렉트 — 피연산자는 읽는 쪽이다
SHELLS = {'bash', 'sh', 'zsh', 'dash', 'ksh', 'bash.exe', 'sh.exe'}
SHELL_CMDS = {'source', '.', 'eval'}         # 인자로는 흔한 글자라 명령 자리일 때만 셸로 본다

MASK_CHARS = '><|&;()\'"\\`'
MASK = {c: chr(0xE000 + k) for k, c in enumerate(MASK_CHARS)}
UNMASK = {v: c for c, v in MASK.items()}
PLACE = '$S'
SUB_OPEN, BODY_OPEN, GRP_CLOSE = '\ue0f3', '\ue0f1', '\ue0f2'   # cd 위치 표지 — 명령 치환 · 셸 heredoc 본문 앞뒤


class Unbalanced(ValueError):
    pass


PUNCT_RE = re.compile(r'&>>|&>|>>|>\||>&|<&|<<<|<<|&&|\|\||\|&|[;()|&<>]')


def split_ops(toks):
    """punctuation_chars 는 이어 붙은 연산자 글자를 한 토큰으로 묶는다(`);` · `)&&` · `;(`).
    그대로 두면 OPS 에 없어 다음 명령이 명령 자리로 읽히지 않는다 — 연산자 단위로 쪼갠다."""
    res = []
    for t in toks:
        if t and not t.strip(';()|&<>'):
            res.extend(PUNCT_RE.findall(t))
        else:
            res.append(t)
    return res


def real_dir(p):
    """판정 시점에 실재하는 디렉토리인가 — `~` · MSYS `/c/` 꼴을 풀어 본다. 못 풀면 아니다."""
    p = p.replace('\\', '/')
    if p == '~' or p.startswith('~/'):
        p = (os.environ.get('HOME') or os.path.expanduser('~')).replace('\\', '/') + p[1:]
    m = re.match(r'^/([A-Za-z])(/|$)', p)
    if m and os.name == 'nt':
        p = m.group(1) + ':/' + p[3:]
    try:
        return os.path.isdir(p)
    except (OSError, ValueError):
        return False


def is_abs(t):
    return t.startswith(('/', '~')) or re.match(r'^[A-Za-z]:[\\/]', t) is not None


def out(hit, targets, unres):
    print('1' if hit else '0')
    if unres:
        print('__UNRESOLVED__')
    has_var = any('$' in x for x in targets)
    for w in WHY:
        if w.startswith('변수 불신') and not has_var:
            continue                    # 변수 대상이 없으면 불신 사유는 이번 차단과 무관하다
        print('__WHY__ ' + ''.join(UNMASK.get(ch, ch) for ch in w).replace('\n', ' '))
    for x in targets:
        print(''.join(UNMASK.get(ch, ch) for ch in x))
    sys.exit(0)


def masked(text, newline=' '):
    return ''.join(newline if ch == '\n' else MASK.get(ch, ch) for ch in text)


def heredoc_word(s, j):
    """s[j] 부터 heredoc 구분자 단어 — (구분자, 따옴표 여부, 끝 인덱스)."""
    n = len(s)
    while j < n and s[j] in ' \t':
        j += 1
    word, quoted = '', False
    while j < n and s[j] not in ' \t\n;|&<>()':
        ch = s[j]
        if ch in '\'"':
            e = s.find(ch, j + 1)
            if e < 0:
                raise Unbalanced
            word += s[j + 1:e]
            quoted = True
            j = e + 1
        elif ch == '\\' and j + 1 < n:
            word += s[j + 1]
            quoted = True
            j += 2
        else:
            word += ch
            j += 1
    if not word:
        raise Unbalanced
    return word, quoted, j


def take_body(s, i, delim, strip):
    """s[i] 가 본문 첫 줄 머리 — (본문, 구분자 줄 다음 인덱스). 구분자가 없으면 끝까지가 본문이다(bash 와 같다)."""
    n = len(s)
    lines = []
    while i < n:
        e = s.find('\n', i)
        ln = s[i:] if e < 0 else s[i:e]
        i = n if e < 0 else e + 1
        if (ln.lstrip('\t') if strip else ln) == delim:
            break
        lines.append(ln)
    return '\n'.join(lines), i


def skip_backtick(s, i):
    n = len(s)
    while i < n:
        if s[i] == '\\':
            i += 2
            continue
        if s[i] == '`':
            return i + 1
        i += 1
    raise Unbalanced


def skip_dquote(s, i):
    n = len(s)
    while i < n:
        c = s[i]
        if c == '\\':
            i += 2
            continue
        if c == '"':
            return i + 1
        if c == '`':
            i = skip_backtick(s, i + 1)
            continue
        if s.startswith('$(', i):
            i = close_paren(s, i + 2) + 1
            continue
        i += 1
    raise Unbalanced


def close_paren(s, i):
    """s[i] 가 여는 괄호 다음 — 짝 닫는 괄호의 인덱스. 따옴표 · 백틱 · 중첩 · heredoc 본문을 건너뛴다."""
    n = len(s)
    depth = 1
    pending = []
    while i < n:
        c = s[i]
        if c == '\\':
            i += 2
            continue
        if c == "'":
            e = s.find("'", i + 1)
            if e < 0:
                raise Unbalanced
            i = e + 1
            continue
        if c == '"':
            i = skip_dquote(s, i + 1)
            continue
        if c == '`':
            i = skip_backtick(s, i + 1)
            continue
        if s.startswith('<<<', i):
            i += 3
            continue
        if s.startswith('<<', i):
            strip = s.startswith('<<-', i)
            word, _, i = heredoc_word(s, i + (3 if strip else 2))
            pending.append((word, strip))
            continue
        if c == '\n' and pending:
            i += 1
            for word, strip in pending:
                _, i = take_body(s, i, word, strip)
            pending = []
            continue
        if c == '(':
            depth += 1
        elif c == ')':
            depth -= 1
            if depth == 0:
                return i
        i += 1
    raise Unbalanced


def expand(text, extra, esc, newline, shell):
    """데이터 문맥(큰따옴표 안 · 따옴표 없는 구분자의 heredoc 본문) — 치환은 절로 뽑고 나머지 글자는 가린다.
    esc = 역슬래시가 글자 그대로로 만드는 글자들. shell = 치환 결과를 셸이 다시 읽는가(bash -c "$(…)" · eval)."""
    buf = []
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c == '\\' and i + 1 < n and text[i + 1] == '\n':
            i += 2
            continue
        if c == '\\' and i + 1 < n and text[i + 1] in esc:
            buf.append(MASK.get(text[i + 1], text[i + 1]))
            i += 2
            continue
        if c == '`':
            j = skip_backtick(text, i + 1)
            extra.append(flatten(re.sub(r'\\([`\\$])', r'\1', text[i + 1:j - 1]), shell))
            buf.append(PLACE)
            i = j
            continue
        if text.startswith('$((', i):
            buf.append(PLACE)
            i = close_paren(text, i + 2) + 1
            continue
        if text.startswith('$(', i):
            j = close_paren(text, i + 2)
            extra.append(flatten(text[i + 2:j], shell))
            buf.append(PLACE)
            i = j + 1
            continue
        buf.append(newline if c == '\n' else MASK.get(c, c))
        i += 1
    return ''.join(buf)


def runs_shell(line):
    """heredoc 을 연 줄에 셸이 있는가 — 있으면 본문은 명령이다. 판정 불가면 셸로 본다(본문을 검사하는 쪽)."""
    try:
        lx = shlex.shlex(line, posix=True, punctuation_chars=True)
        lx.whitespace_split = True
        lx.commenters = ''
        toks = split_ops(list(lx))
    except ValueError:
        return True
    at_cmd = True
    for t in toks:
        base = t.replace('\\', '/').rsplit('/', 1)[-1]
        if base in SHELLS:
            return True
        if t in OPS:
            at_cmd = True
            continue
        if at_cmd:
            if base in SHELL_CMDS:
                return True
            if re.match(r'^\w+=', t) or t in WRAP:
                continue
            at_cmd = False
    return False


def flatten(s, shell=False):
    """명령 문맥 — 반환 문자열의 줄바꿈은 절 구분이다.
    shell = 이 글자들의 출력을 셸이 다시 읽는가 — 그러면 안의 heredoc 본문도 모두 명령이다."""
    parts = []
    extra = []
    pending = []
    line_mark = 0
    word_start = True
    i, n = 0, len(s)

    def sub_shell():
        return shell or runs_shell(''.join(parts[line_mark:]))

    while i < n:
        c = s[i]
        if c == '\\':
            if i + 1 < n and s[i + 1] == '\n':
                i += 2
                continue
            if i + 1 < n:
                parts.append(MASK[s[i + 1]] if s[i + 1] in MASK else '\\' + s[i + 1])
            i += 2
            word_start = False
            continue
        if c == '#' and word_start:
            e = s.find('\n', i)
            i = n if e < 0 else e
            continue
        if c == "'":
            e = s.find("'", i + 1)
            if e < 0:
                raise Unbalanced
            parts.append("'" + masked(s[i + 1:e]) + "'")
            i = e + 1
            word_start = False
            continue
        if s.startswith("$'", i):
            j = i + 2
            while j < n and s[j] != "'":
                j += 2 if s[j] == '\\' else 1
            if j >= n:
                raise Unbalanced
            parts.append("'" + masked(s[i + 2:j]) + "'")
            i = j + 1
            word_start = False
            continue
        if c == '"' or s.startswith('$"', i):
            k = i + (2 if c == '$' else 1)
            j = skip_dquote(s, k)
            parts.append('"' + expand(s[k:j - 1], extra, '$`"\\', ' ', sub_shell()) + '"')
            i = j
            word_start = False
            continue
        if c == '`':
            j = skip_backtick(s, i + 1)
            extra.append(flatten(re.sub(r'\\([`\\$])', r'\1', s[i + 1:j - 1]), sub_shell()))
            parts.append(PLACE)
            i = j
            word_start = False
            continue
        if s.startswith('$((', i):
            parts.append(PLACE)
            i = close_paren(s, i + 2) + 1
            word_start = False
            continue
        if s.startswith('((', i) and word_start:
            j = close_paren(s, i + 1)
            extra.append(flatten(s[i + 1:j], shell))   # (( )) 산술 명령 — 안의 << 는 heredoc 이 아니다
            parts.append(PLACE)
            i = j + 1
            word_start = False
            continue
        if s.startswith('$(', i) or s.startswith('<(', i) or s.startswith('>(', i):
            j = close_paren(s, i + 2)
            extra.append(flatten(s[i + 2:j], sub_shell()))
            parts.append(PLACE)
            i = j + 1
            word_start = False
            continue
        if s.startswith('<<<', i):
            parts.append(' <<< ')
            i += 3
            word_start = True
            continue
        if s.startswith('<<', i):
            strip = s.startswith('<<-', i)
            word, quoted, i = heredoc_word(s, i + (3 if strip else 2))
            pending.append((word, strip, quoted))
            parts.append(' << ' + masked(word) + ' ')
            word_start = True
            continue
        if c == '\n':
            line = ''.join(parts[line_mark:])
            parts.append('\n')
            i += 1
            if pending:
                code = shell or runs_shell(line)
                for word, strip, quoted in pending:
                    body, i = take_body(s, i, word, strip)
                    if code:
                        parts.append(BODY_OPEN + '\n' + flatten(body, shell) + '\n' + GRP_CLOSE + '\n')
                    elif not quoted:
                        expand(body, extra, '$`\\', '\n', shell)   # 데이터 본문 — 치환 안쪽만 절로 남는다
                pending = []
            line_mark = len(parts)
            word_start = True
            continue
        parts.append(c)
        word_start = c in ' \t;|&()<>'
        i += 1
    return ''.join(parts) + ''.join('\n' + SUB_OPEN + '\n' + x + '\n' + GRP_CLOSE for x in extra)


RESERVED = {'if', 'then', 'else', 'elif', 'fi', 'case', 'esac', 'while', 'until', 'for', 'select',
            'do', 'done', 'function', '{', '}', '!', '[[', ']]'}
# bash 5.2 builtin 전체(compgen -b). 부모 셸 변수를 바꿀 수 있는 것이 섞여 있어, 명령 이름 자리에 아래 SAFE 밖의 이름이
# 오면 변수를 믿지 않는다(인자 자리 낱말은 보지 않는다) — 막을 것을 열거하면 `wait -p` 처럼 빠진 하나로 샌다. 허용 쪽을 열거한다.
BUILTINS = {'.', ':', '[', 'alias', 'bg', 'bind', 'break', 'builtin', 'caller', 'cd', 'command', 'compgen', 'complete',
            'compopt', 'continue', 'declare', 'dirs', 'disown', 'echo', 'enable', 'eval', 'exec', 'exit', 'export',
            'false', 'fc', 'fg', 'getopts', 'hash', 'help', 'history', 'jobs', 'kill', 'let', 'local', 'logout',
            'mapfile', 'popd', 'printf', 'pushd', 'pwd', 'read', 'readarray', 'readonly', 'return', 'set', 'shift',
            'shopt', 'source', 'suspend', 'test', 'times', 'trap', 'true', 'type', 'typeset', 'ulimit', 'umask',
            'unalias', 'unset', 'wait'}
SAFE_BUILTINS = {':', 'true', 'false', 'echo', 'printf', 'pwd', 'cd', 'pushd', 'popd', 'dirs', 'exit', 'kill', 'umask',
                 'type', 'times', 'ulimit'}   # 셸 변수는 SPECIAL_VARS 만 건드린다(printf 는 -v 없을 때만)
# 셸이 스스로 다시 쓰거나(대입이 무시되거나) 하는 변수 — 대입 이름으로 믿지 않는다. BASH* 는 접두로 거른다
SPECIAL_VARS = {'_', 'PWD', 'OLDPWD', 'DIRSTACK', 'SECONDS', 'RANDOM', 'SRANDOM', 'LINENO', 'HISTCMD', 'PIPESTATUS',
                'EPOCHSECONDS', 'EPOCHREALTIME', 'PPID', 'UID', 'EUID', 'GROUPS', 'FUNCNAME', 'SHELLOPTS',
                'REPLY', 'MAPFILE', 'OPTARG', 'OPTIND'}   # 뒤 넷 = 이름 없는 read · mapfile · getopts 가 쓴다(builtin 판정과 이중 방어)
ASSIGN_RE = re.compile(r'^([A-Za-z_][A-Za-z0-9_]*)=(.*)$', re.S)
PREFIX_RE = re.compile(r'^[A-Za-z_][A-Za-z0-9_]*\+=', re.S)
VARREF_RE = re.compile(r'\$\{([A-Za-z_][A-Za-z0-9_]*)\}|\$([A-Za-z_][A-Za-z0-9_]*)(?![A-Za-z0-9_])')
MASKED_RE = '[' + ''.join(MASK.values()) + ']'
# 원문에 있으면 전부 불신: 작은따옴표 · \$(셸에선 리터럴인데 토큰은 $N 과 같아진다) · 백틱 · 프로세스 치환 · heredoc ·
# 산술 명령 · 복합 대입 =( · 중괄호 전개 · glob * ? [ (명령 이름을 펼쳐 만들거나 이름을 이어 붙이고, [ 는 첨자 산술) · IFS(단어 분리)
DISTRUST_RE = re.compile(r"'|\\\$|`|<\(|>\(|<<|\(\(|=\(|(?<!\$)\{|[*?\[]|(?<![\w$])IFS(?!\w)")
PUNCT_ONLY = re.compile(r'^[<>&|;()]+$')
WHY = []                                # 미해석 사유 — 차단 문구에 찍는다(출력 '__WHY__ 사유' 줄)
DISTRUST_NAME = [("'", '작은따옴표'), ('\\$', '\\$'), ('`', '백틱'), ('<(', '프로세스 치환'), ('>(', '프로세스 치환'),
                 ('<<', 'heredoc'), ('((', '산술 명령'), ('=(', '배열 대입'), ('{', '중괄호'), ('IFS', 'IFS')]


def why(text):
    if text not in WHY:
        WHY.append(text)


def distrust(text):
    why('변수 불신 — ' + text)
    return {}


def literal_vars(cmd, toks):
    """같은 명령 안에서 값이 하나로 확정되는 변수만 고른다 — {이름: (값, 대입 토큰 위치)}. 어긋나면 그 이름(또는 전부)을 믿지 않는다.
    전부 불신: DISTRUST_RE · 명령 이름 자리의 제어 예약어 · SAFE_BUILTINS 밖 builtin(printf 는 -v*) · 모르는 연산자 토큰 ·
      믿는 이름의 $N · ${N} 을 지운 뒤에도 원문에 `$` 가 남음(빈 전개 끼우기 N${e}1 · 간접 $x · $_ 를 한 규칙으로 거른다).
      명령 이름은 DISTRUST_RE 가 전개 · glob 을 막아 토큰 그대로가 bash 가 실행할 이름이다. 인자 자리 낱말(npm test)은 보지 않는다.
    이름별: 줄 머리 또는 `;` 바로 뒤(그 `;` 앞이 연산자면 제외 — 연산자 뒤 줄바꿈은 이어진 줄) · 괄호 밖 · 다음 토큰이 `;` `&&` 끝인 단독 대입이고(env-prefix 제외),
      값이 절대경로(~ 제외)이며 공백 · .. · 가림 글자가 없고, SPECIAL_VARS · BASH* 가 아니며,
      원문과 역슬래시 · 큰따옴표를 지운 원문 양쪽에서 그 이름이 단어로 나오는 곳이 대입 1곳뿐이다
      (read N · x=N · R=N nameref · 재대입 · N+= · 역슬래시 · 빈 따옴표 이어 붙이기를 거른다)."""
    try:
        m = DISTRUST_RE.search(cmd)
        if m:
            g = m.group(0)
            return distrust('명령에 ' + next((n for k, n in DISTRUST_NAME if g.startswith(k)), 'glob 글자(* ? [)') + ' 포함')
        cand = {}
        depth = 0
        at_cmd = True
        skip = False
        for i, t in enumerate(toks):
            if skip:
                skip = False
                continue
            if t in OPS:
                depth += (t == '(') - (t == ')')
                at_cmd = True
                continue
            if t in REDIR or t in FDDUP or t in INREDIR:
                skip = True              # 리다이렉트와 그 피연산자는 명령 자리를 바꾸지 않는다(>x read)
                continue
            if t.isdigit() and i + 1 < len(toks) and (toks[i + 1] in REDIR or toks[i + 1] in FDDUP
                                                      or toks[i + 1] in INREDIR):
                continue                 # fd 지정자(0< 3> 2>&1)
            if PUNCT_ONLY.match(t):
                return distrust('모르는 연산자 ' + t)   # <> 등 — 명령 자리 추적을 믿을 수 없다
            if t.startswith('-v') and 'printf' in toks:
                return distrust('printf -v')
            m = ASSIGN_RE.match(t)
            if at_cmd and not m and PREFIX_RE.match(t):
                continue                 # X+=1 도 env-prefix — 다음 토큰이 명령 이름이다
            if at_cmd and m:
                name, val = m.group(1), m.group(2)
                nxt = toks[i + 1] if i + 1 < len(toks) else ';'
                j = i - 1
                while j >= 0 and toks[j] == ';':
                    j -= 1               # 줄바꿈도 ';' 로 들어온다 — `&&⏎N=` 는 bash 에선 이어진 줄(조건부 · 파이프 서브셸)
                if ((i == 0 or (toks[i - 1] == ';' and (j < 0 or toks[j] not in OPS)))
                        and depth == 0 and nxt in (';', '&&')
                        and is_abs(val) and not val.startswith('~')
                        and name not in SPECIAL_VARS and not name.startswith('BASH')
                        and not re.search(r'\s|\.\.|' + MASKED_RE, val)):
                    cand[name] = (val, i)
                continue                 # 대입 뒤도 명령 자리(env-prefix)
            if at_cmd and (t in RESERVED or t in ('time', 'coproc') or (t in BUILTINS and t not in SAFE_BUILTINS)):
                return distrust('명령 자리에 ' + t + ' (예약어 · 변수를 바꿀 수 있는 builtin)')
            at_cmd = False
        bare = re.sub(r'[\\"]', '', cmd)     # N\1 · N""1 은 셸이 N1 로 읽는다(eval 재해석 · 이어 붙이기)
        lv = {k: v for k, v in cand.items()
              if all(len(re.findall(r'(?<![\w$])(?<!\$\{)' + k + r'(?!\w)', s)) == 1 for s in (cmd, bare))}
        rest = VARREF_RE.sub(lambda m: '' if (m.group(1) or m.group(2)) in lv else m.group(0), cmd)
        if '$' in rest:
            left = sorted({m.group(1) or m.group(2) for m in VARREF_RE.finditer(rest)})
            return distrust(('변수 ' + ' · '.join(left) if left else '$ 전개') + ' 가 같은 명령 안 단독 리터럴 절대경로 대입이 아니다'
                            '(상대값 · 재대입 · 조건부 대입 · 대입 없음)')
        return lv
    except Exception:
        return distrust('판정 중 예외')


def sed_inplace(toks, j):
    """sed 인자(toks[j:] 절 끝까지)에 -i 가 있으면 (True, 파일 토큰 위치들). GNU sed 옵션 꼴 기준.
    -e · -f · -l 은 다음 인자를 먹고, -e · -f 가 없으면 첫 비옵션 인자가 스크립트다."""
    inplace = False
    script_given = False
    operands = []
    opts_done = False
    while j < len(toks) and toks[j] not in OPS:
        t = toks[j]
        if t in REDIR or t in FDDUP or t in INREDIR:
            j += 2                      # 리다이렉트 피연산자는 sed 인자가 아니다
            continue
        if t.isdigit() and j + 1 < len(toks) and (toks[j + 1] in REDIR or toks[j + 1] in FDDUP
                                                  or toks[j + 1] in INREDIR):
            j += 1
            continue
        if not opts_done and t == '--':
            opts_done = True
        elif not opts_done and t.startswith('--'):
            name, eq, _ = t.partition('=')
            if name == '--in-place':
                inplace = True
            elif name in ('--expression', '--file'):
                script_given = True
                if not eq:
                    j += 1
            elif name == '--line-length' and not eq:
                j += 1
        elif not opts_done and t.startswith('-') and t != '-':
            k = 1
            while k < len(t):
                c = t[k]
                if c == 'i':
                    inplace = True
                    break               # 나머지는 백업 접미사
                if c in 'efl':
                    if c in 'ef':
                        script_given = True
                    if k == len(t) - 1:
                        j += 1          # 값이 다음 인자
                    break
                k += 1
        else:
            operands.append(j)
        j += 1
    files = operands if script_given else operands[1:]
    return inplace, files


def main():
    try:
        cmd = (json.load(sys.stdin).get('tool_input') or {}).get('command') or ''
        flat = flatten(cmd).replace('\n', ' ; ')
        lx = shlex.shlex(flat, posix=True, punctuation_chars=True)
        lx.whitespace_split = True
        lx.commenters = ''
        toks = split_ops(list(lx))
    except (ValueError, RecursionError):
        out(True, [], True)
    lv = literal_vars(cmd, toks)
    hit = False
    at_cmd = True
    cur_mut = False
    need_tgt = False
    unres = False
    skip = False
    targets = []
    cd_base = None                      # 실재 디렉토리로 확정한 cd 기준 (None = 원래 cwd)
    cd_lost = False                     # 위치를 알 수 없는 cd 이후
    cd_total = 0                        # 지금까지 본 cd 수 (명령 치환 시작 위치 판정)
    list_cd = False                     # 이 and-or 목록 안에 cd 가 있었다
    cond = False                        # 지금 명령이 && · || 뒤(조건부 실행)다
    cond_cd = False                     # 조건부 cd · 실재 미확인 cd 가 있었다 — 목록이 끝나면(;) 위치 미상
    elem_cd = False                     # 이 파이프 원소 안에 cd 가 있었다
    sure = True                         # 이 목록에서 지금까지 실패할 수 있는 명령이 없었다(실재 확인된 cd 만)
    stack = []                          # ( · 표지 그룹 진입 때의 위치 · 목록 상태
    sed_files = set()                   # sed -i 가 고치는 파일 토큰 위치

    def add_target(t, pos):
        nonlocal unres
        if lv:
            def sub(m):
                v = lv.get(m.group(1) or m.group(2))
                return v[0] if v and v[1] < pos else m.group(0)   # 대입보다 앞선 사용은 그대로 둔다
            t = VARREF_RE.sub(sub, t)
        if is_abs(t) or '$' in t:
            if '$' in t:
                why('변수가 든 대상 ' + t + ' — ' + ('같은 명령 안 단독 리터럴 절대경로 대입으로 풀리지 않는다' if not WHY
                                                  else '위 불신 사유로 풀지 않는다'))
            targets.append(t)
        elif cd_base is not None:
            targets.append(cd_base.rstrip('/') + '/' + t)
        elif cd_lost:
            why('위치를 모르는 cd(변수 · 없는 디렉토리 · 조건부 · 파이프 · 백그라운드 · pushd) 뒤 상대경로 ' + t)
            unres = True
        else:
            targets.append(t)

    for i, t in enumerate(toks):
        if skip:
            skip = False
            continue
        if t.isdigit() and i + 1 < len(toks) and (toks[i + 1] in REDIR or toks[i + 1] in FDDUP
                                                  or toks[i + 1] in INREDIR):
            continue                    # fd 지정자(2>/dev/null · 2>&1 · 0< 의 숫자)
        if t in FDDUP or t in INREDIR:  # fd 복제 · 입력 리다이렉트 — 피연산자는 쓰기 대상이 아니다
            if i + 1 < len(toks):
                skip = True
            continue
        if t in REDIR:
            tgt = toks[i + 1] if i + 1 < len(toks) else ''
            if tgt.startswith('/dev/') or tgt.startswith('&'):
                skip = True
                continue
            hit = True
            if tgt:
                add_target(tgt, i + 1)
                skip = True
            else:
                unres = True            # 끝에 붙은 리다이렉트 — 대상 미상
            continue
        if t in OPS or t in (SUB_OPEN, BODY_OPEN, GRP_CLOSE):
            if need_tgt:
                unres = True            # MUT 절이 대상 0개로 끝남(rm -f 만 등)
            at_cmd = True
            cur_mut = False
            need_tgt = False
            if t in ('(', SUB_OPEN, BODY_OPEN):
                stack.append((t, cd_base, cd_lost, cd_total, list_cd, cond, cond_cd, elem_cd, sure))
                if t == SUB_OPEN:       # 치환은 끝에 모여 붙는다 — 앞선 cd 가 있으면 어디서 돌지 모른다
                    cd_base, cd_lost = None, bool(cd_total)
                list_cd = cond = cond_cd = elem_cd = False
                sure = True
            elif t in (')', GRP_CLOSE):
                if stack:
                    k, b0, l0, n0, list_cd, cond, cond_cd, elem_cd, sure = stack.pop()
                    sure = False        # 그룹은 실패할 수 있다
                    if k == BODY_OPEN and cd_total > n0:
                        cd_base, cd_lost = None, True   # 셸 본문(source 등)의 cd 는 밖에 남을 수 있다
                    else:
                        cd_base, cd_lost = b0, l0       # 서브셸 · 치환 안의 cd 는 밖에 남지 않는다
                else:
                    cd_base, cd_lost = None, True
            elif t in ('|', '|&'):
                if elem_cd:
                    cd_base, cd_lost = None, True
                elem_cd = False
            elif t == '&&':
                cond, elem_cd = True, False
            elif t == '||':
                if list_cd:
                    cd_base, cd_lost = None, True
                cond, elem_cd = True, False
            else:                       # ; (줄바꿈 포함) · &
                if (t == ';' and cond_cd) or (t == '&' and list_cd):
                    cd_base, cd_lost = None, True
                list_cd = cond = cond_cd = elem_cd = False
                sure = True
            continue
        if at_cmd:
            if re.match(r'^\w+\+?=', t):     # X=1 · X+=1 env-prefix
                continue
            if t not in ('cd', 'pushd', 'popd'):
                sure = False            # cd 밖 명령은 실패할 수 있다 — 그 뒤 && cd 는 조건부다
            if t in ('cd', 'pushd', 'popd'):
                j = i + 1
                while j < len(toks) and toks[j].startswith('-') and toks[j] != '-':
                    j += 1
                arg = toks[j] if j < len(toks) and toks[j] not in OPS else ''
                new = None
                if t == 'cd' and arg and '$' not in arg and not re.search(MASKED_RE, arg):
                    if is_abs(arg):
                        new = arg
                    elif cd_base is not None and arg != '-':
                        new = cd_base.rstrip('/') + '/' + arg
                if new is not None:
                    # `&&` 뒤 명령은 cd 가 성공했을 때만 돈다 — 목록 안에서는 실재 확인 없이 기준이다.
                    # 목록 밖(; · 줄바꿈 뒤)까지 남기려면 실재해야 한다(실패한 cd 면 뒤 명령이 원래 cwd 에서 돈다).
                    # 실재 확인을 못 하는 꼴(MSYS 마운트 /tmp 등)은 목록 안에서만 쓴다
                    if cond and not sure:
                        cond_cd = True  # 앞 명령이 실패하면 이 cd 는 안 돈다 — 목록 밖에선 위치 미상
                    cd_base, cd_lost = new, False
                    if not real_dir(new):
                        cond_cd = True
                        sure = False
                else:
                    cd_base, cd_lost = None, True
                    sure = False
                cd_total += 1
                list_cd = elem_cd = True
                at_cmd = False
                continue
            if t in MUT:
                hit = True
                if t == 'dd':
                    unres = True        # of= 인자는 뽑지 않는다 — 보수적으로 막는다
                    cur_mut = False
                else:
                    cur_mut = True
                    need_tgt = True
                at_cmd = False
                continue
            if t == 'sed':
                inplace, files = sed_inplace(toks, i + 1)
                if inplace:
                    hit = True
                    sed_files.update(files)
                    if not files:
                        unres = True    # 파일 없는 sed -i — 대상 미상
                at_cmd = False
                continue
            if t in WRAP:
                continue
            at_cmd = False
            continue
        if i in sed_files:
            add_target(t, i)
            continue
        if cur_mut:
            if t == '--' or t.startswith('-'):
                continue
            add_target(t, i)
            need_tgt = False
    if need_tgt:
        unres = True
    out(hit, targets, unres)


if __name__ == '__main__':
    main()
