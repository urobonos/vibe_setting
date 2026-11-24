#!/usr/bin/env bash
# claude -p 를 시간 상한 안에서 띄우는 공용 함수 — code-loop.sh · think-oneshot.sh 가 source 한다 (SSOT)

# claude 를 시간 상한 안에서 돌린다. $1 분 / $2 출력 파일 / 나머지 = claude 인자, stdin 은 그대로 claude 로 간다.
# 상한을 넘기면 124. timeout 만으로는 claude 가 띄운 자식(Bash 도구의 bash·python 등)이 남는다.
# 그래서 --foreground 로 TERM 을 안쪽 bash 만 받게 하고, 그 trap 이 claude 래퍼의 *그 시점* winpid 로
# taskkill //T 를 건다 — 기동 직후에 읽은 winpid 는 래퍼가 exec 하기 전 값이라 트리 뿌리가 아니다.
# 출력은 파이프가 아니라 파일로 받는다 — 트리 종료를 빠져나간 자손이 파이프를 쥐고 있으면 뒤의
# sed 가 그 자손이 끝날 때까지 막혀 상한이 무의미해진다. taskkill 이 없으면 kill 로 폴백한다.
# 호출부가 바깥 신호를 받으면 이 timeout 에 TERM 을 주면 같은 회수를 탄다.
# 단 timeout 이 자식을 기록하기 전에 TERM 을 받으면 자식을 두고 끝난다(실측: 기동 0.1초 안 신호 12회 중 7회 고아).
# 그래서 CLAUDE_RUN_CTL=<접두> 를 주면 claude PID 를 <접두>.pid 에 쓰고, <접두>.stop 이 이미 있으면 스스로 끝낸다.
# 호출부는 .stop 을 먼저 만들고 → TERM → wait 뒤 .pid 의 트리를 끝낸다. 어느 순서로 엇갈려도 한쪽이 잡는다
claude_with_timeout() {
  local min="$1" outf="$2"; shift 2
  /usr/bin/timeout --foreground --kill-after=60 "${min}m" bash -c "$(declare -f msys_tree kill_tree)"'
    o="$1"; shift; s=""
    trap '\''s=1'\'' TERM   # claude 를 띄우는 사이 온 TERM 도 놓치지 않는다(기본 동작이면 bash 만 죽고 claude 가 고아)
    claude "$@" <&0 > "$o" 2>&1 &
    c=$!
    [ -n "${CLAUDE_RUN_CTL:-}" ] && echo "$c" > "$CLAUDE_RUN_CTL.pid"
    trap '\''kill_tree "$c"; exit 124'\'' TERM
    { [ -n "$s" ] || { [ -n "${CLAUDE_RUN_CTL:-}" ] && [ -e "$CLAUDE_RUN_CTL.stop" ]; }; } && { kill_tree "$c"; exit 124; }
    wait "$c"' _ "$outf" "$@"
}

# $1 의 MSYS 자손 PID — /proc ppid 표를 한 번 읽어(builtin read, fork 없음) 따라간다. $2=1 이면 직계 자식만
msys_tree() {
  local f x q="$1" one="${2:-}" out="" n; local -A ch=()
  for f in /proc/[0-9]*/ppid; do { read -r x < "$f"; } 2>/dev/null && { n="${f%/ppid}"; ch[$x]+=" ${n#/proc/}"; }; done
  while [ -n "$q" ]; do set -- $q; q=""; for x; do for n in ${ch[$x]:-}; do out="$out $n"; q="$q $n"; done; done
    [ "$one" = 1 ] && break; done
  echo $out
}

# $1 과 그 자손을 끝낸다 — taskkill //T 트리에서 빠지는 MSYS 자손(실측: 백그라운드 sleep)이 있어
# taskkill 전에 MSYS 자손 목록을 떠 두고 끝난 뒤 남은 것을 KILL 한다. taskkill 이 없으면 kill 로 폴백한다.
# bash -c 안에서는 "$(declare -f msys_tree kill_tree)" 로 같은 정의를 넣어 쓴다
kill_tree() {
  local c="$1" all w k; all="$c $(msys_tree "$c")"; w=$(cat /proc/$c/winpid 2>/dev/null)
  { [ -n "$w" ] && taskkill //T //F //PID "$w" >/dev/null 2>&1; } || kill "$c" 2>/dev/null
  for k in $all; do kill -KILL "$k" 2>/dev/null; done
}

