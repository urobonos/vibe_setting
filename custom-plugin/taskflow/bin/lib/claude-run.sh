#!/usr/bin/env bash
# claude -p 를 시간 상한 안에서 띄우는 공용 함수 — code-loop.sh · think-oneshot.sh 가 source 한다 (SSOT)

# claude 를 시간 상한 안에서 돌린다. $1 분 / $2 출력 파일 / 나머지 = claude 인자, stdin 은 그대로 claude 로 간다.
# 상한을 넘기면 124. timeout 만으로는 claude 가 띄운 자식(Bash 도구의 bash·python 등)이 남는다.
# 그래서 --foreground 로 TERM 을 안쪽 bash 만 받게 하고, 그 trap 이 claude 래퍼의 *그 시점* winpid 로
# taskkill //T 를 건다 — 기동 직후에 읽은 winpid 는 래퍼가 exec 하기 전 값이라 트리 뿌리가 아니다.
# 출력은 파이프가 아니라 파일로 받는다 — 트리 종료를 빠져나간 자손이 파이프를 쥐고 있으면 뒤의
# sed 가 그 자손이 끝날 때까지 막혀 상한이 무의미해진다. taskkill 이 없으면 kill 로 폴백한다.
claude_with_timeout() {
  local min="$1" outf="$2"; shift 2
  /usr/bin/timeout --foreground --kill-after=60 "${min}m" bash -c '
    o="$1"; shift
    claude "$@" <&0 > "$o" 2>&1 &
    c=$!
    trap '\''w=$(cat /proc/$c/winpid 2>/dev/null)
          { [ -n "$w" ] && taskkill //T //F //PID "$w" >/dev/null 2>&1; } || kill "$c" 2>/dev/null
          exit 124'\'' TERM
    wait "$c"' _ "$outf" "$@"
}

