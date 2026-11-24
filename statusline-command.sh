#!/usr/bin/env bash
# Claude Code statusLine command (no jq dependency)

input=$(cat 2>/dev/null || true)

if [ -n "$input" ]; then
  cwd=$(echo "$input" | grep -o '"current_dir":"[^"]*"' | head -1 | sed 's/"current_dir":"//;s/"//')
  # 위치가 아니라 키로 읽는다 — rate_limits 의 하위 키(five_hour 등)는 있을 수도 없을 수도 있다
  ctx=$(echo "$input" | sed 's/"rate_limits".*//' | grep -o '"context_window":.*' | grep -o '"used_percentage":[0-9]*' | head -1 | grep -o '[0-9]*$')
  seven_day=$(echo "$input" | grep -o '"seven_day":{[^}]*' | grep -o '"used_percentage":[0-9]*' | head -1 | grep -o '[0-9]*$')
  total_in=$(echo "$input" | grep -o '"total_input_tokens":[0-9]*' | head -1 | grep -o '[0-9]*$')
  sid=$(echo "$input" | grep -o '"session_id":"[^"]*"' | head -1 | sed 's/"session_id":"//;s/"//')
  model_name=$(echo "$input" | grep -o '"display_name":"[^"]*"' | head -1 | sed 's/"display_name":"//;s/"//')
  model_id=$(echo "$input" | grep -o '"model":{[^}]*' | grep -o '"id":"[^"]*"' | head -1 | sed 's/"id":"//;s/"//;s/\[.*//')
  effort_level=$(echo "$input" | grep -o '"effort":{[^}]*' | grep -o '"level":"[^"]*"' | head -1 | sed 's/"level":"//;s/"//')
fi

[ -z "$cwd" ] && cwd=$(pwd)
cwd=$(echo "$cwd" | sed 's/\\\\/\//g')
cwd_name=$(basename "$cwd")
seven_day=${seven_day:-}
ctx=${ctx:-}
sid8=${sid:0:8}
model_name=${model_name:-}

# 5초 TTL 캐시 — Windows + Git Bash 환경에서 매 토큰마다 git fork 비용 누적 방지
git_branch=""
if [ -n "$cwd" ]; then
  cache_key=$(echo "$cwd" | md5sum 2>/dev/null | cut -c1-8)
  cache_file="/tmp/claude_statusline_branch_${cache_key}"
  cache_age=999
  if [ -f "$cache_file" ]; then
    cache_mtime=$(stat -c %Y "$cache_file" 2>/dev/null || echo 0)
    cache_age=$(( $(date +%s) - cache_mtime ))
  fi
  if [ "$cache_age" -lt 5 ] && [ -f "$cache_file" ]; then
    git_branch=$(cat "$cache_file" 2>/dev/null)
  else
    git_branch=$(git -C "$cwd" --no-optional-locks branch --show-current 2>/dev/null)
    echo "$git_branch" > "$cache_file" 2>/dev/null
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
  pct_combined=$(printf "%02d%02d" "$sd" "$cx")
  # 3번째 2자리 = autocompact 창 대비 사용률 (total_input_tokens*100/autoCompactWindow, 내림, 99 고정)
  # 창 = modelSettings 의 현재 모델 값(/autocompact 가 쓰는 곳) → 없으면 최상위 값. settings.json 은 2칸 들여쓰기 고정 서식이다
  ac_window=$(awk -v mid="${model_id:-}" '
    /^  "modelSettings"[[:space:]]*:/ { in_ms = 1; next }
    in_ms && /^  [}]/ { in_ms = 0 }
    in_ms && /^    "/ { key = $0; sub(/^    "/, "", key); sub(/".*/, "", key) }
    in_ms && key == mid && /"autoCompactWindow"/ { value = $0; gsub(/[^0-9]/, "", value); model_window = value }
    !in_ms && /^  "autoCompactWindow"/ { value = $0; gsub(/[^0-9]/, "", value); top_window = value }
    END { print (model_window != "" ? model_window : top_window) }
  ' "$HOME/.claude/settings.json" 2>/dev/null)
  if [ -n "$total_in" ] && [ -n "$ac_window" ] && [ "$ac_window" -gt 0 ] 2>/dev/null; then
    ac=$(( total_in * 100 / ac_window )); [ "$ac" -gt 99 ] && ac=99
    pct_combined="${pct_combined}$(printf "%02d" "$ac")"
  fi
  usage="${usage:+${usage} / }${pct_combined}"
fi

# 첫 줄을 비워 실제 내용을 한 칸 아래로 내린다 — 출력 줄 수 = 표시 행 수
if [ -n "$usage" ]; then
  printf "\n${path_display} ${dim}|${reset} ${white}${usage}${reset}"
else
  printf "\n${path_display}"
fi
