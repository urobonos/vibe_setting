# fast-files.sh — 큰 docs 트리에서 *.md 목록을 빠르게 뽑는다 (hook 공용).
# find 는 파일 72만 개짜리 docs/{product} 트리에서 수 분이 걸려, 세션마다 도는 hook 이 겹쳐 쌓였다.
# rg --files 는 같은 트리를 약 8초에 훑는다. rg 는 Claude Code 번들(claude.exe 를 ARGV0=rg 로 부름)을 쓰고,
# 없으면 PATH 의 rg, 그것도 없으면 find 로 돌아간다. 결과는 find 와 같게 맞춘다(숨김·ignore 파일 포함).

# ff_rg_bin — 쓸 rg 실행 파일 경로("PATH" = PATH 의 rg). 없으면 빈 출력.
ff_rg_bin() {
  local c
  for c in "${CLAUDE_CODE_EXECPATH:-}" "${APPDATA:-}/npm/node_modules/@anthropic-ai/claude-code/bin/claude.exe"; do
    if [ -n "$c" ] && [ -x "$c" ]; then printf '%s' "$c"; return; fi
  done
  command -v rg >/dev/null 2>&1 && printf 'PATH'
}

# ff_md DIR [EXCLUDE_SUBDIR] — DIR 아래 *.md 경로를 "DIR/상대경로" 형태로 한 줄씩 흘려 낸다
# (버퍼링하지 않아 뒤에서 첫 줄만 보고 끊으면 바로 끝난다).
# EXCLUDE_SUBDIR 는 DIR 바로 아래 폴더 이름(예: backlog). Git Bash 는 '/' 인자를 경로로 바꾸므로 구분자는 '//'.
ff_md() {
  local dir="$1" ex="${2:-}" bin
  [ -d "$dir" ] || return 0
  bin=$(ff_rg_bin)
  if [ -z "$bin" ]; then
    if [ -n "$ex" ]; then find "$dir" -type f -name '*.md' -not -path "$dir/$ex/*" 2>/dev/null
    else find "$dir" -type f -name '*.md' 2>/dev/null; fi
    return 0
  fi
  local args=(--files --no-ignore --hidden --path-separator // -g '*.md')
  [ -n "$ex" ] && args+=(-g "!/$ex/**")
  if [ "$bin" = PATH ]; then
    (cd "$dir" && command rg "${args[@]}" 2>/dev/null)
  else
    (cd "$dir" && ARGV0=rg "$bin" "${args[@]}" 2>/dev/null)
  fi | sed "s|^|$dir/|"
  return 0
}

# ff_with_mtime — stdin 경로마다 "경로<TAB>YYYY-MM-DD" (find -printf '%p\t%TY-%Tm-%Td' 대체).
# stat 를 파일마다 부르면 10만 개에 1분이 넘어 python 한 프로세스로 읽는다.
ff_with_mtime() {
  python -I -X utf8 -c '
import os, sys, time
w = sys.stdout.write
for line in sys.stdin:
    p = line.rstrip("\n")
    try:
        w(p + "\t" + time.strftime("%Y-%m-%d", time.localtime(os.stat(p).st_mtime)) + "\n")
    except OSError:
        pass
'
}

# ff_any_md_since DIR YYYY-MM-DD — DIR 아래 그날 이후 수정된 *.md 하나를 내고 멈춘다 (없으면 빈 출력).
ff_any_md_since() {
  ff_md "$1" | python -I -X utf8 -c '
import os, sys, time
since = time.mktime(time.strptime(sys.argv[1], "%Y-%m-%d"))
for line in sys.stdin:
    p = line.rstrip("\n")
    try:
        if os.stat(p).st_mtime >= since:
            print(p); break
    except OSError:
        pass
' "$2"
}
