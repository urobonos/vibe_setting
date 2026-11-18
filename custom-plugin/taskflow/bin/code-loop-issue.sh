#!/usr/bin/env bash
# code-loop 시작 때 이슈 문서를 찾아 run 에 기록하고, 종료 때 결과를 로그로 남기고 시트에 동기화한다.
#
#   code-loop-issue.sh start {결과문서 dir} {요청}   요청서의 ISS-N 문서 경로를 기록 (읽기만)
#   code-loop-issue.sh end   {결과문서 dir} {결과}   결과를 로그로 남기고 시트 동기화
#
# 러너는 메인 트리를 쓰지 않는다 — 폴더 이동·git mv·frontmatter·이력 전부. 문서 상태 전이는
# THINK 계열 커밋 소관이다. 러너가 남긴 staged rename 이 THINK 의 같은 경로 커밋 뒤 develop
# ff 를 막았다 (ISS-1344·1345, 2026-11-18 HUB 요청). 이슈 문서는 pending/progress 어디에
# 있든 경로만 읽고, resolved 면 기록하지 않는다 (재run 이면 허브가 상태를 판단한다).
#
# 이슈와 무관한 요청이거나 문서·기준 레포를 못 찾으면 아무것도 하지 않고 0 으로 끝난다.
# 시트 동기화는 문서 → 시트 외부 쓰기라 메인 트리를 건드리지 않는다. 실패해도 run 을 막지 않는다.
#
# 이슈 번호는 두 출처에서만 정한다 — 명시값(CODE_LOOP_ISSUE) > 요청서 파일명(request/claude_req<N>…).
# 요청 본문의 첫 ISS-N 은 쓰지 않는다: 배정문 상용구의 남의 번호를 잡으면 남의 이슈로 종료 로그·
# 동기화를 남긴다. 출처가 없으면 기록하지 않는다. claude_feat·claude_reqmig·claude_reqbundle 은 ISS 체계가 아니라 비운다.
#
# 환경변수: CODE_LOOP_ISSUE — ISS-N(또는 N) 이면 그 번호, none 이면 기록하지 않는다. 파일명보다 우선.
#           CODE_LOOP_ISSUE_SYNC_CMD — 동기화 명령(뒤에 레포 루트가 붙는다). 테스트가 stub 으로 바꾼다.
set -uo pipefail

SYNC_CMD="${CODE_LOOP_ISSUE_SYNC_CMD:-bash $HOME/.claude/custom-plugin/tools/scripts/wbs-sheet-sync.sh}"
ISS_SUB="docs/wbs/issue"

log() { echo "--- [issue] $*"; }

sync_sheet() {
  local root="$1"
  if eval "$SYNC_CMD \"\$root\"" > /dev/null 2>&1; then
    log "시트 동기화 완료"
  else
    log "시트 동기화 실패 — run 은 계속한다. 다음 동기화가 문서 기준으로 덮는다"
  fi
}

resolve_id() {
  local explicit="${CODE_LOOP_ISSUE:-}" n
  if [ -n "$explicit" ]; then
    [ "$explicit" = none ] && { log "CODE_LOOP_ISSUE=none — 기록 안 함" >&2; return 0; }
    n=$(printf '%s' "$explicit" | grep -xE '(ISS-)?[0-9]+' | grep -oE '[0-9]+')
    [ -n "$n" ] && printf 'ISS-%s' "$n" || log "CODE_LOOP_ISSUE='$explicit' 해석 불가 — 기록 안 함" >&2
    return 0
  fi
  n=$(printf '%s' "$1" | grep -oE 'request[\/]claude_req[0-9]+' | head -1 | grep -oE '[0-9]+$')
  if [ -n "$n" ]; then printf 'ISS-%s' "$n"; else log "요청서 파일명에 ISS 번호 없음 — 기록 안 함" >&2; fi
}

cmd_start() {
  local dir="$1" request="$2" root id f folder
  root=$(cat "$dir/BASE_ROOT" 2>/dev/null)
  [ -n "$root" ] && [ -d "$root/$ISS_SUB" ] || return 0
  id=$(resolve_id "$request")
  [ -n "$id" ] || return 0
  f=$(ls "$root/$ISS_SUB"/{pending,progress,resolved}/*-"$id"-*.md 2>/dev/null | head -1)
  if [ -z "$f" ]; then log "$id 문서 없음 — 기록 안 함"; return 0; fi
  folder=$(basename "$(dirname "$f")")
  if [ "$folder" = resolved ]; then
    log "$id 는 resolved — 기록 안 함 (재run 이면 허브가 상태를 판단한다)"
    return 0
  fi
  printf '%s\n' "$f" > "$dir/ISSUE"
  log "$id $folder — 문서 무변경 (상태 전이는 THINK 커밋 소관)"
}

cmd_end() {
  local dir="$1" outcome="$2" f root
  f=$(cat "$dir/ISSUE" 2>/dev/null)
  [ -n "$f" ] || return 0
  root=$(cat "$dir/BASE_ROOT" 2>/dev/null)
  log "$(basename "$f") 종료 — $outcome"
  [ -n "$root" ] && sync_sheet "$root"
  return 0
}

case "${1:-}" in
  start) cmd_start "${2:?dir}" "${3:-}" ;;
  end)   cmd_end "${2:?dir}" "${3:-종료}" ;;
  *)     sed -n '2,5p' "$0" | sed 's/^# \?//'; exit 1 ;;
esac
