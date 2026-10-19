#!/usr/bin/env bash
[ "${SKIP_HOOKS:-0}" = "1" ] && exit 0
source "$(dirname "${BASH_SOURCE[0]}")/lib/log-helper.sh" 2>/dev/null && log_event "dangerous-ops-guard" "enter" "pid=$$"

# block telemetry wrapper — 정의 실패와 독립: log_event 미정의여도 echo+exit 2 항상 보장
block_exit() {
  command -v log_event >/dev/null 2>&1 && log_event "dangerous-ops-guard" "block" "reason=$1"
  echo "$2" >&2
  exit 2
}

# PreToolUse Hook: 파괴적 명령 차단 + 비가역적 작업 Checkpoint 경고
# 통합: dangerous-command-guard.sh + checkpoint-guard.sh
#
# 1단계: 파괴적 Bash 명령 물리적 차단 (exit 2)
#   - rm -rf/-r/-f, git push --force, reset --hard, clean -f, branch -D, checkout/restore .
#   - DROP/TRUNCATE, kill -9/pkill/killall, chmod 777, chown, Co-Authored-By·Claude-Session trailer
# 2단계: Checkpoint 경고 (exit 0, stdout 주입)
#   - DB 마이그레이션 파일 생성/수정 (Write/Edit)
#   - 프로덕션 SSM 명령 (Bash)
#   - 마이그레이션 실행 (Bash)

STDIN_DATA=$(cat)

TOOL_NAME=""
[[ "$STDIN_DATA" =~ \"tool_name\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]] && TOOL_NAME="${BASH_REMATCH[1]}"

# --- Write/Edit: DB 마이그레이션 파일 Checkpoint ---
if [[ "$TOOL_NAME" == "Write" || "$TOOL_NAME" == "Edit" ]]; then
  # file_path 추출 — bash 내장 (escape 드문 필드라 python 起動 불요)
  FILE=""
  [[ "$STDIN_DATA" =~ \"file_path\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]] && FILE="${BASH_REMATCH[1]}"

  if echo "$FILE" | grep -qE 'app/Database/Migrations/'; then
    echo ""
    echo "━━━ CHECKPOINT: DB 마이그레이션 파일 감지 ━━━"
    echo "파일: $FILE"
    echo ""
    echo "DB 스키마 변경은 비가역적 작업입니다."
    echo "사용자 승인을 받은 뒤 Claude 가 직접 실행합니다. 승인 요청 시 다음을 보고하세요:"
    echo "  1. 변경할 테이블/컬럼 목록"
    echo "  2. 기존 데이터 영향 범위"
    echo "  3. 롤백 전략"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  fi

  exit 0
fi

# --- Bash 도구만 검사 ---
if [[ "$TOOL_NAME" != "Bash" ]]; then
  exit 0
fi

# python 호출 timeout prefix — hook 이 kill 될 때 파이프 안 python 손자가
#   Windows 에서 고아로 남는 것을 막는다. Why = hooks/lib/hook-input.sh §HOOK_PY_TIMEOUT SSOT.
#   본 파일은 hook-input.sh 를 source 하지 않는 자체 검출 경로라 지역 변수로 둔다.
_TO=""
command -v timeout >/dev/null 2>&1 && _TO="timeout 2"

# command 추출 — bash 내장 primary (python 起動 회피). escape 된 따옴표 가능 → STDIN 에 \" 흔적 있으면 python 재파싱(정확성 우선).
COMMAND=""
[[ "$STDIN_DATA" =~ \"command\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]] && COMMAND="${BASH_REMATCH[1]}"
if [ -z "$COMMAND" ] || [[ "$STDIN_DATA" == *'\"'* ]]; then
  _PY=""
  if command -v python3 >/dev/null 2>&1; then _PY=python3
  elif command -v python >/dev/null 2>&1; then _PY=python; fi
  if [ -n "$_PY" ]; then
    # shellcheck disable=SC2086  # _TO 는 "timeout 2" 두 토큰으로 분리돼야 한다
    _pc=$(echo "$STDIN_DATA" | $_TO "$_PY" -c "
import json, sys
try:
    d = json.load(sys.stdin)
    print(d.get('tool_input', {}).get('command', ''))
except:
    print('')
" 2>/dev/null)
    [ -n "$_pc" ] && COMMAND="$_pc"
  fi
fi
# python 부재·bash 실패 시 grep+sed 백스톱 (fail-open → fail-soft)
if [ -z "$COMMAND" ]; then
  COMMAND=$(echo "$STDIN_DATA" | grep -o '"command"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*:[[:space:]]*"\([^"]*\)"/\1/')
fi

if [ -z "$COMMAND" ]; then
  exit 0
fi

LOWER_CMD="${COMMAND,,}"

# step-01 공유 lib ADD-alongside 판정 (기존 grep 백스톱 위에 OR — git -C/--git-dir·wrapper·개행·force -f 정규화).
#   lib 실패(python 부재 등) 시 '0' → 기존 grep 백스톱이 단독 작동 (회귀 0). matrix 가 strict superset 증명 전까지 grep 유지.
GG_LIB="$(dirname "${BASH_SOURCE[0]}")/lib/git-guard.py"
GG_PY=""
if command -v python3 >/dev/null 2>&1; then GG_PY=python3
elif command -v python >/dev/null 2>&1; then GG_PY=python; fi
# 배칭: 모든 detector 를 all 모드로 1회 호출 후 캐시 (python 起動 최대 7회→1회).
#   GG_ALL 빈 문자열(python 부재/실패) → gg_detect 전부 0 → 기존 grep 백스톱 단독 작동 (회귀 0, 원 동작 보존).
GG_ALL=""
if [ -n "$GG_PY" ]; then
  # shellcheck disable=SC2086  # _TO 는 "timeout 2" 두 토큰으로 분리돼야 한다
  GG_ALL=$(printf '%s' "$COMMAND" | $_TO "$GG_PY" "$GG_LIB" all 2>/dev/null)
  GG_ALL="${GG_ALL//$'\r'/}"   # Windows python stdout CRLF(\r\n) → LF. 없으면 라인매칭 '=1\n' 이 '=1\r\n' 에 빗나감.
fi
# GG_ALL 캐시 조회 — return 0/1 (subshell $() 없이 if 로 직접 호출, fork 0)
gg_is() {
  case $'\n'"$GG_ALL"$'\n' in
    *$'\n'"$1=1"$'\n'*) return 0 ;;
    *) return 1 ;;
  esac
}

# ===== headless code-loop 스텝 전용 (code-loop.sh 가 CODE_LOOP_SPEC export) =====
# claude -p 는 턴이 1개라 background 완료 알림을 받을 다음 턴이 없다 → 산출물 없이 종료.
# stash 는 그 조기 종료 시 변경분을 숨긴 채 남긴다.
if [ -n "${CODE_LOOP_SPEC:-}" ]; then
  if [[ "$STDIN_DATA" =~ \"run_in_background\"[[:space:]]*:[[:space:]]*true ]]; then
    block_exit "codeloop-background" "[BLOCKED] code-loop headless 스텝에서 run_in_background 금지 — 턴이 1개라 완료 알림을 받지 못하고 산출물 없이 끝난다. 같은 명령을 foreground 로 다시 실행하라 (오래 걸리면 대상 테스트를 좁혀라)."
  fi
  if printf '%s\n' "$LOWER_CMD" | grep -qE '(^|[;&|(]|[[:space:]])git([[:space:]]+-[cC][[:space:]]+[^[:space:]]+)*[[:space:]]+stash([[:space:]]*($|[;&|)])|[[:space:]]+(push|pop|apply|drop|save|clear|create|store|branch|-))'; then
    block_exit "codeloop-stash" "[BLOCKED] code-loop headless 스텝에서 git stash 금지 — 조기 종료 시 변경분이 stash 에 갇힌다. 원복은 git show HEAD:<path> > <path> 또는 파일 복사로 하라 (stash list/show 조회는 허용)."
  fi
fi

# ===== 루트·드라이브·홈 전체 find 차단 =====
# 도구 타임아웃은 Windows 에서 손자 프로세스를 죽이지 않는다 — 전체 스캔 find 는 호출이 끝난 뒤에도
# 고아로 남아 코어를 점유한다 (예: `find / -maxdepth 6` 이 코어 1개를 100% 점유해 hook 전부가 타임아웃될 수 있다).
# 대화 기록 실측 find 2,801회 중 이 형태 53회. 좁은 경로의 find 는 금방 끝나므로 막지 않는다.
if printf '%s\n' "$LOWER_CMD" | grep -qE "(^|[;&|(])[[:space:]]*find[[:space:]]+(-[hlp][[:space:]]+)*[\"']?(/|/[a-z]/?|[a-z]:[/\\\\]*|~/?|\\\$\{?home\}?/?|/[a-z]/users(/[^/[:space:]\"']+)?/?)[\"']?([[:space:]]|\$)"; then
  block_exit "find-root-scan" "[BLOCKED] 루트·드라이브·홈 전체 find 금지 — 타임아웃 뒤에도 고아 프로세스로 남아 CPU 를 점유한다. 대신: Glob 도구(파일명) · Grep 도구(내용) · 셸이면 rg --files <좁힌 경로> 또는 git ls-files. find 를 꼭 써야 하면 시작 경로를 프로젝트 하위로 좁혀라 (CLAUDE.md §4.2 파일 탐색 도구)."
fi

# ===== 파괴적 명령 차단 (exit 2) =====

# 1. 파일 삭제 — rm -rf, rm -r, rm -f
if gg_is rm-destructive || { [ -z "$GG_ALL" ] && echo "$COMMAND" | grep -qE '^\s*rm\s+-(r|f|rf|fr)\b'; }; then
  block_exit "rm-rf" "[BLOCKED] 파괴적 삭제 명령 차단: rm with -r/-f 플래그 (sudo/세미콜론/wrapper/롱옵션 포함, plain 'rm file' 제외) — 삭제 대상을 확인하고 사용자에게 승인을 요청하세요."
fi

# 2. Git 파괴적 명령
if gg_is force-push || { [ -z "$GG_ALL" ] && echo "$COMMAND" | grep -qE 'git\s+push\s+.*--force'; }; then
  block_exit "force-push" "[BLOCKED] force push 차단 (--force/-f/git -C 정규화 포함) — 원격 히스토리가 파괴됩니다. 사용자 명시 승인 후 수동 실행하세요."
fi
if gg_is reset-hard || { [ -z "$GG_ALL" ] && echo "$COMMAND" | grep -qE 'git\s+reset\s+--hard'; }; then
  block_exit "reset-hard" "[BLOCKED] git reset --hard 차단 (git -C 정규화 포함) — 커밋되지 않은 변경이 모두 손실됩니다. 사용자 승인 후 수동 실행하세요."
fi
if gg_is clean-f || { [ -z "$GG_ALL" ] && echo "$COMMAND" | grep -qE 'git\s+clean\s+.*-f'; }; then
  block_exit "clean-f" "[BLOCKED] git clean -f 차단 (git -C 정규화 포함) — 추적되지 않는 파일이 삭제됩니다. 사용자 승인 후 수동 실행하세요."
fi
# git branch -D — 머지 안 된 브랜치 강제 삭제 차단.
# 예외: worktree 정착 정리용 단일 `git branch -D wip/…` 만 면제 (사용자 명시 승인 — worktree 머지·remove·wip 정리 Claude 자동화).
#   임의 브랜치(feature/main/master 등) -D 는 차단 유지. command 생성 형태 = 개별 호출 단일 `git branch -D wip/{sid}-{slug}`.
#   단일 라인 전체 매칭(`^…$`)으로 결합 명령(`&&`/`;`/`|`) 안 임의 -D 우회 차단.
if gg_is branch-D || { [ -z "$GG_ALL" ] \
     && echo "$COMMAND" | grep -qE 'git\s+branch\s+.*-D\b' \
     && ! echo "$COMMAND" | grep -qE '^[[:space:]]*git[[:space:]]+branch[[:space:]]+-D[[:space:]]+wip/[^ ;&|]+[[:space:]]*$'; }; then
  block_exit "branch-D" "[BLOCKED] git branch -D 차단 — 머지되지 않은 브랜치가 삭제됩니다. git branch -d 또는 사용자 승인 후 수동 실행하세요. (worktree 정리용 단일 'git branch -D wip/…' 만 면제, lib 도 동일 면제 내장)"
fi
if gg_is checkout-dot || { [ -z "$GG_ALL" ] && echo "$COMMAND" | grep -qE 'git\s+checkout\s+\.\s*$'; }; then
  block_exit "checkout-dot" "[BLOCKED] git checkout . 차단 (git -C 정규화 포함, '--' 뒤 파일명은 면제) — 모든 수정사항이 되돌려집니다. 사용자 승인 후 수동 실행하세요."
fi
if gg_is restore-dot || { [ -z "$GG_ALL" ] && echo "$COMMAND" | grep -qE 'git\s+restore\s+\.\s*$'; }; then
  block_exit "restore-dot" "[BLOCKED] git restore . 차단 (git -C 정규화 포함, '--' 뒤 파일명은 면제) — 모든 수정사항이 되돌려집니다. 사용자 승인 후 수동 실행하세요."
fi

# 3. DB 파괴적 명령
_re_drop='drop[[:space:]]+(table|database)|truncate[[:space:]]+table'
if [[ "$LOWER_CMD" =~ $_re_drop ]]; then
  block_exit "db-drop-truncate" "[BLOCKED] DB 파괴 명령 차단: DROP/TRUNCATE 감지 — 사용자 승인 후 수동 실행하세요."
fi

# 4. 프로세스 강제 종료
_re_kill='(kill[[:space:]]+-9|pkill[[:space:]]|killall[[:space:]])'
if [[ "$COMMAND" =~ $_re_kill ]]; then
  block_exit "kill-process" "[BLOCKED] 프로세스 강제 종료 차단 — 서비스 중단 위험. 사용자 승인 후 수동 실행하세요."
fi

# 5. 위험한 권한 변경
if [[ "$COMMAND" =~ chmod[[:space:]]+777 ]]; then
  block_exit "chmod-777" "[BLOCKED] chmod 777 차단 — 보안 취약점. 최소 권한 원칙에 따라 적절한 권한을 설정하세요."
fi
if [[ "$COMMAND" =~ ^[[:space:]]*chown[[:space:]] ]]; then
  block_exit "chown" "[BLOCKED] chown 차단 — 파일 소유권 변경은 사용자 승인 후 수동 실행하세요."
fi

# 6. Co-Authored-By·Claude-Session trailer 차단 (라인 시작 + 콜론 형식만 매칭, 본문 단어 언급은 허용)
# CLAUDE.md §4.1 "Co-Authored-By·Claude-Session 라인 금지" SSOT 룰. trailer 형식(예: "Co-Authored-By: Claude...")만 차단.
# Claude-Session 은 하니스 attribution 지시가 매 세션 주입하므로 prior 가 아니라 지시로 들어온다 — 같은 경로로 막는다.
# 본문에 "Co-Authored-By 단일화" 같이 설명용 단어 사용은 통과시킨다 (형식이 아닌 단어 언급까지 막으면 false positive 가 된다).
# bash =~ 의 ^ 는 문자열 전체 시작에만 걸려 heredoc·여러 줄 -m 의 trailer 를 놓친다 → 줄 단위 grep.
# 별도 -m 인자·--trailer 로 넣는 trailer 도 같은 결과라 함께 잡는다.
# bash 1차 추출(63행)은 JSON escape 를 풀지 않아 `\"` 없는 heredoc(-F- <<'EOF')의 개행이 리터럴 \n 으로 남는다 → 여기서 개행으로 편다.
if printf '%s\n' "${LOWER_CMD//\\n/$'\n'}" | grep -qE "(^|-m[[:space:]]+[\"']?|--trailer[=[:space:]]+[\"']?)[[:space:]]*(co-authored-by|claude-session):"; then
  block_exit "attribution-trailer" "[BLOCKED] attribution trailer 차단 — 커밋 메시지의 Co-Authored-By: / Claude-Session: 형식 trailer 라인은 사용하지 마세요. 하니스 attribution 지시보다 CLAUDE.md §4.1 이 우선합니다. (본문 내 단어 언급은 허용)"
fi

# ===== Checkpoint 경고 (exit 0) =====

# SSM send-command — 조회계/변경계 분류
#
# 무인 tick 이 조회계 SSM 을 승인 대기 없이 돌 수 있게 "조회냐 변경이냐"를 여기서 판정한다.
# 산문 룰로 두면 판정 주체가 Claude 자신이라 안전장치가 아니다 — send-command 는 임의 셸이고
# `grep x y` 와 `grep x y; rm -rf /` 가 같은 명령 형태로 들어온다.
#
# 판정 결과:
#   readonly → [SSM-READONLY-OK] — tick 무인 실행 허용 (사용자 승인 불요)
#   review   → 기존 Checkpoint 경고 — 사용자 승인 후 Claude 직접 실행
#
# exit 2 로 올리지 않는 이유: §4.2 "exit 0 경고 = 승인 후 직접 실행 신호" 계약을 깨면
#   사용자가 이미 승인한 변경계 명령까지 hook 이 막아 기존 흐름이 죽는다. 본 분기는
#   차단 강화가 아니라 조회계 라벨링이다.
#
# env 판정을 인스턴스 ID 로 안 하는 이유: 리전당 SSM 인스턴스가 1대뿐이고
#   (us-east-1 i-0183f9ab360cc9d80 / ap-northeast-1 i-00e741e10d528c7e5) 그 한 대가
#   prd/dev/stg 를 함께 호스팅한다(env 구분 = /works/hongcafe-global/{env}/be 경로).
#   인스턴스로는 env 를 못 가르므로 명령 본문의 prd 마커를 배제하는 쪽으로 간다.
#
# 판정 불가 = review (fail-closed).
if [[ "$COMMAND" =~ aws[[:space:]]+ssm[[:space:]]+send-command ]]; then
  SSM_VERDICT="review"

  if [[ "$COMMAND" == *"commands="* ]]; then
    SSM_PAYLOAD="${COMMAND#*commands=}"
    # commands=["a","b"] 의 배열 안쪽만 — 뒤따르는 --region 등 플래그가 세그먼트로 새지 않게
    SSM_PAYLOAD="${SSM_PAYLOAD#*[}"
    SSM_PAYLOAD="${SSM_PAYLOAD%%]*}"
    SSM_LOWER=$(printf '%s' "$SSM_PAYLOAD" | tr '[:upper:]' '[:lower:]')

    # 탈락 조건: prd 마커 / 셸 체이닝 / 리다이렉트 / 명령치환
    #   체이닝(; && || &)을 막아야 파이프 세그먼트 검사가 의미를 갖는다 (뒤에 변경계를 못 붙임)
    if [[ "$SSM_LOWER" != *"/prd/"* && "$SSM_LOWER" != *"prd_"* && "$SSM_LOWER" != *"_prd"* \
       && "$SSM_PAYLOAD" != *";"*  && "$SSM_PAYLOAD" != *"&"*   && "$SSM_PAYLOAD" != *">"* \
       && "$SSM_PAYLOAD" != *'`'*  && "$SSM_PAYLOAD" != *'$('* ]]; then
      SSM_VERDICT="readonly"
      # 배열 원소(",")와 파이프(|)로 쪼개 각 세그먼트의 첫 명령을 화이트리스트에 대조
      while IFS= read -r seg; do
        [ -z "$seg" ] && continue
        if   [[ "$seg" =~ ^(tail|grep|cat|ls|printenv)([[:space:]]|$) ]]; then :
        elif [[ "$seg" =~ ^systemctl[[:space:]]+status([[:space:]]|$) ]]; then :
        elif [[ "$seg" =~ ^git[[:space:]]+(log|status|diff)([[:space:]]|$) ]]; then :
        else SSM_VERDICT="review"; break
        fi
      done <<< "$(printf '%s' "$SSM_PAYLOAD" | sed 's/","/\n/g' | tr '|' '\n' \
                   | sed 's/^[]["'"'"' ]*//; s/[]["'"'"' ]*$//')"
    fi
  fi

  if [ "$SSM_VERDICT" = "readonly" ]; then
    echo "[SSM-READONLY-OK] 조회계 SSM 판정 — 무인(tick) 실행 허용, 사용자 승인 불요."
    echo "  화이트리스트: tail/grep/cat/ls/printenv · systemctl status · git log|status|diff"
    echo "  (prd 마커·체이닝·리다이렉트·명령치환 부재 확인됨)"
  else
    echo ""
    echo "━━━ CHECKPOINT: 프로덕션 서버 원격 명령 감지 ━━━"
    echo "명령: $COMMAND"
    echo ""
    echo "조회계 화이트리스트 비해당 (변경계 또는 판정 불가 = fail-closed)."
    echo "반드시 사용자에게 다음을 확인받으세요:"
    echo "  1. 실행할 명령의 정확한 내용"
    echo "  2. 서비스 영향 범위"
    echo "  3. 롤백 방법"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  fi
fi

# php spark migrate
if [[ "$COMMAND" =~ php[[:space:]]+spark[[:space:]]+migrate ]]; then
  echo ""
  echo "━━━ CHECKPOINT: DB 마이그레이션 실행 감지 ━━━"
  echo "명령: $COMMAND"
  echo ""
  echo "DB 마이그레이션은 비가역적 작업입니다."
  echo "사용자 승인을 받은 뒤 Claude 가 직접 실행합니다. 승인 요청 시 명령 내용과 영향 범위를 보고하세요."
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
fi

exit 0
