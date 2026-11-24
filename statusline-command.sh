#!/usr/bin/env bash
# Claude Code statusLine command (no jq dependency)
# 외부 명령은 5초에 한 번 부르는 git 하나뿐이다 — 나머지는 전부 bash 내장으로 처리한다.
# (Windows + Git Bash 는 fork 가 비싸고, 이 스크립트는 열린 세션마다 화면 갱신 때 다시 뜬다)

IFS= read -r -d '' input 2>/dev/null || true

# first INPUT RE → REPLY = RE 첫 일치의 1번 그룹 (없으면 빈 문자열)
first() {
  REPLY=""
  [[ $1 =~ $2 ]] && REPLY=${BASH_REMATCH[1]}
}

# scoped INPUT OUTER_RE INNER_RE → OUTER 일치 구간을 앞에서부터 보며 INNER 가 처음 걸린 곳의 1번 그룹
scoped() {
  local rest=$1 m
  REPLY=""
  while [[ $rest =~ $2 ]]; do
    m=${BASH_REMATCH[0]}
    rest=${rest#*"$m"}
    if [[ $m =~ $3 ]]; then
      REPLY=${BASH_REMATCH[1]}
      return
    fi
  done
}

if [ -n "$input" ]; then
  re_pct='"used_percentage":([0-9]*)'
  first "$input" '"current_dir":"([^"]*)"'; cwd=$REPLY
  # 위치가 아니라 키로 읽는다 — rate_limits 의 하위 키(five_hour 등)는 있을 수도 없을 수도 있다
  scoped "${input%%\"rate_limits\"*}" '"context_window":.*' "$re_pct"; ctx=$REPLY
  scoped "$input" '"seven_day":\{[^}]*' "$re_pct"; seven_day=$REPLY
  first "$input" '"total_input_tokens":([0-9]*)'; total_in=$REPLY
  first "$input" '"session_id":"([^"]*)"'; sid=$REPLY
  first "$input" '"display_name":"([^"]*)"'; model_name=$REPLY
  scoped "$input" '"model":\{[^}]*' '"id":"([^"]*)"'; model_id=${REPLY%%\[*}
  scoped "$input" '"effort":\{[^}]*' '"level":"([^"]*)"'; effort_level=$REPLY
fi

[ -z "$cwd" ] && cwd=$PWD
cwd=${cwd//\\\\//}
cwd_name=$cwd
while [[ $cwd_name == ?*/ ]]; do cwd_name=${cwd_name%/}; done
[ "$cwd_name" != "/" ] && cwd_name=${cwd_name##*/}
seven_day=${seven_day:-}
ctx=${ctx:-}
sid8=${sid:0:8}
model_name=${model_name:-}

# 5초 TTL 캐시 — 매 갱신마다 git 을 띄우지 않는다. 파일 내용 = 1행 "기록 시각(epoch) 브랜치" · 2행 cwd
# 파일 이름은 cwd 끝 80자를 영문·숫자만 남긴 것이라 서로 다른 경로가 겹칠 수 있다 — 2행의 cwd 가 다르면 버린다
git_branch=""
if [ -n "$cwd" ]; then
  cache_key=${cwd//[^A-Za-z0-9]/_}
  [ ${#cache_key} -gt 80 ] && cache_key=${cache_key: -80}
  cache_file="/tmp/claude_statusline_br_${cache_key}"
  printf -v now '%(%s)T' -1
  cache_time=0; cache_cwd=""
  [ -f "$cache_file" ] && { read -r cache_time git_branch; IFS= read -r cache_cwd; } 2>/dev/null < "$cache_file"
  [[ $cache_time =~ ^[0-9]+$ ]] && [ "$cache_cwd" = "$cwd" ] || cache_time=0
  if [ $(( now - cache_time )) -ge 5 ]; then
    git_branch=$(git -C "$cwd" --no-optional-locks branch --show-current 2>/dev/null)
    printf '%s %s\n%s\n' "$now" "$git_branch" "$cwd" 2>/dev/null > "$cache_file"
  fi
fi

yellow='\033[33m'
cyan='\033[36m'
white='\033[37m'
dim='\033[2m'
reset='\033[0m'

if [ -n "$git_branch" ]; then
  path_display="${yellow}${cwd_name}${reset} ${dim}/${reset} ${cyan}${git_branch}${reset}"
else
  path_display="${yellow}${cwd_name}${reset}"
fi

usage=""
[ -n "$model_name" ] && usage="${model_name}${effort_level:+(${effort_level})}"
[ -n "$sid8" ] && usage="${usage:+${usage} / }${sid8}"
# 7d/ctx(+ac) 퍼센트를 4~6자리 코드로 결합 (순서: 7d·ctx·ac, 각 2자리 0-패딩, 99 초과는 99 고정 — 예: 0745)
if [ -n "$seven_day" ] || [ -n "$ctx" ]; then
  sd=${seven_day:-0}; [ "$sd" -gt 99 ] 2>/dev/null && sd=99
  cx=${ctx:-0}; [ "$cx" -gt 99 ] 2>/dev/null && cx=99
  printf -v pct_combined "%02d%02d" "$sd" "$cx"
  # 3번째 2자리 = autocompact 창 대비 사용률 (total_input_tokens*100/autoCompactWindow, 내림, 99 고정)
  # 창 = modelSettings 의 현재 모델 값(/autocompact 가 쓰는 곳) → 없으면 최상위 값. settings.json 은 2칸 들여쓰기 고정 서식이다
  in_ms=0; ms_key=""; model_window=""; top_window=""
  while IFS= read -r line || [ -n "$line" ]; do
    if [[ $line =~ ^\ \ \"modelSettings\"[[:space:]]*: ]]; then in_ms=1; continue; fi
    if [ "$in_ms" = 1 ]; then
      [[ $line == "  }"* ]] && in_ms=0
      if [[ $line == '    "'* ]]; then ms_key=${line#'    "'}; ms_key=${ms_key%%\"*}; fi
    fi
    if [ "$in_ms" = 1 ]; then
      [ "$ms_key" = "${model_id:-}" ] && [[ $line == *'"autoCompactWindow"'* ]] && model_window=${line//[^0-9]/}
    elif [[ $line == '  "autoCompactWindow"'* ]]; then
      top_window=${line//[^0-9]/}
    fi
  done 2>/dev/null < "$HOME/.claude/settings.json"
  ac_window=${model_window:-$top_window}
  if [ -n "$total_in" ] && [ -n "$ac_window" ] && [ "$ac_window" -gt 0 ] 2>/dev/null; then
    ac=$(( total_in * 100 / ac_window )); [ "$ac" -gt 99 ] && ac=99
    printf -v ac "%02d" "$ac"
    pct_combined="${pct_combined}${ac}"
  fi
  usage="${usage:+${usage} / }${pct_combined}"
fi

# 첫 줄을 비워 실제 내용을 한 칸 아래로 내린다 — 출력 줄 수 = 표시 행 수
if [ -n "$usage" ]; then
  printf "\n${path_display} ${dim}|${reset} ${white}${usage}${reset}"
else
  printf "\n${path_display}"
fi
