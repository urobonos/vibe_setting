#!/usr/bin/env bash
# working-scan.sh — working/ 태스크 문서 훑기 단일 SSOT
#
# 목적: working/ 스캔을 load·save 등이 각자 인라인 grep 으로 재작성해 drift 가 생기지
#       않도록, 한 함수가 working/ 모든 문서(unified + step 평면)를 파싱해 구조화 TSV 로 반환한다.
#       find + awk 단일 패스로 처리한다(파일마다 서브셸을 띄우면 Windows Git Bash 에서 크게 느려진다).
#       status 는 '첫 상태 키워드'만 추출한다 — '상태: Partial (긴 부연 설명…)' 처럼 줄 전체를
#       잡으면 상태 정확 매칭(Pending/ReadyToMerge)이 실패한다.
#
# 사용:
#   source "$(dirname "${BASH_SOURCE[0]}")/lib/working-scan.sh"   # hooks/ 기준
#   working_scan [product|all] [min_age_min]
#   - min_age_min : 생략(0) = 필터 없음(기존 동작). N>0 = 최종 수정된 지 N분 초과인 문서만
#     (find -mmin +N). 방금 다른 세션이 저장한 문서를 바로 채가는 경합 완화용.
#
# 출력 (TSV, 문서 1개당 1줄):
#   파일경로 \t date(YYYY-MM-DD) \t product \t 작업명 \t status \t is_step(0|1)
#   - status  = 문서 첫 '^Status:'(unified) / '^상태:'(step frontmatter) 라인의 **첫 상태 키워드**
#               (Plan Complete/In Progress/ReadyToMerge/NeedsDecision/Pending/Partial/Parked/Done/초안 등).
#               '상태: Partial (부연…)' → 'Partial'. 없으면 '-'.
#   - is_step = 1(파일명 '-step-NN-') / 0(unified)
#   - product = docs/{product}/ 디렉토리 prefix 매칭(가장 긴 것 우선). filter 지정 시 그 product 만.

WORKING_ROOT="${WORKING_ROOT:-$HOME/.claude/docs/working}"
WORKING_SCAN_DOCS_ROOT="${WORKING_SCAN_DOCS_ROOT:-$HOME/.claude/docs}"

working_scan() {
  local filter="${1:-all}" min_age_min="${2:-0}"
  [ -d "$WORKING_ROOT" ] || return 0

  # product 목록 1회 산출 (docs/*/ basename, working·references 제외) — 파일마다 순회 안 함
  local prod_list
  prod_list=$(cd "$WORKING_SCAN_DOCS_ROOT" 2>/dev/null && ls -d */ 2>/dev/null \
    | sed 's:/$::' | grep -vxE 'working|references' | tr '\n' ' ')

  local age_opt=()
  [ "${min_age_min:-0}" -gt 0 ] 2>/dev/null && age_opt=(-mmin "+$min_age_min")

  # find(1) + awk(1) 단일 패스 — 파일명 파싱·product 매칭·status 첫 키워드 전부 awk 내부
  find "$WORKING_ROOT" -mindepth 2 -maxdepth 2 -name '*.md' "${age_opt[@]}" -print0 2>/dev/null | xargs -0 -r awk \
    -v filter="$filter" -v products="$prod_list" '
    function emit() {
      if (path=="" || product=="") return
      if (filter!="all" && product!=filter) return
      printf "%s\t%s\t%s\t%s\t%s\t%s\n", path, date, product, task, status, is_step
    }
    BEGIN {
      np=split(products, P, " ")
      # 상태 키워드 — 실제 status 값이 부연보다 앞서 매칭되도록 두 단어형·특이형을 앞에 둔다
      nk=split("Plan Complete|Analysis Complete|In Progress|ReadyToMerge|NeedsDecision|Pending|Partial|Parked|Done|초안|완료|폐기|Abandoned", KW, "|")
    }
    FILENAME != seen {
      emit()
      seen=FILENAME; path=FILENAME
      n=split(FILENAME, pp, "/"); fname=pp[n]
      # 날짜 폴더(YYYYMMDD)만 태스크로 본다 — 비-날짜 폴더는 성격이 서로 다르지만 어느 쪽도
      #   작업 대상이 아니다: `backlog/` 는 사용자 관리 잔여 목록,
      #   `dispatch/` 는 다세션 분배 풀(`dispatch-utils.sh` 가 claim/done 을 따로 관리한다).
      #   product 매칭에 기댈 수 없다 — 파일명 규약
      #   `{yyyy-mm-dd}-{slug}.md` 에 product 토큰이 없는데 slug 앞머리가 docs/ 디렉토리명과
      #   겹치면 통과한다(실측: `hooks-guard-followups` → product=hooks). `^[0-9]{8}$` 는 이미
      #   working-heartbeat.sh·working-lifecycle.sh·working-register.sh·output-naming-check.sh·
      #   load.md 5곳이 쓰는 판정식 — 그대로 재사용해 극성이 갈라지는 걸 막는다.
      #   find 의 -not -path 가 아니라 여기서 거르는 이유: root 자신에 backlog 성분이 있으면
      #   (예: WORKING_ROOT=…/backlog/working) find 패턴이 전 태스크를 조용히 삼킨다(실측).
      #   -mindepth/-maxdepth 2 라 pp[n-1] 은 항상 root 직속 폴더다.
      if (pp[n-1] !~ /^[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]$/) { path=""; next }
      if (fname ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/) { date=substr(fname,1,10) } else { path=""; next }
      rest=substr(fname,12); sub(/\.md$/,"",rest)
      is_step=(fname ~ /-step-[0-9]+-/)?1:0
      product=""; task=""; best=0
      for (i=1;i<=np;i++) {
        pfx=P[i]"-"
        if (substr(rest,1,length(pfx))==pfx && length(P[i])>best) { product=P[i]; task=substr(rest,length(pfx)+1); best=length(P[i]) }
      }
      if (is_step) sub(/-step-[0-9]+-.*$/,"",task)
      status="-"; got=0
    }
    !got && /^(Status|상태):/ {
      line=$0; sub(/^(Status|상태):[[:space:]]*/,"",line)
      for (i=1;i<=nk;i++) if (index(line,KW[i])) { status=KW[i]; break }
      got=1
    }
    END { emit() }
  '
}

# sid8 세션 생존 판정 — transcript mtime 이 WORKING_SESSION_DEAD_SEC(기본 3600) 안이면 살아있다.
#   REGISTRY active 인데 세션이 죽었으면 registry_claim 이 영원히 TAKEN 을 반환해(그 함수는
#   $7=="active" 만 보고 막는다) 그 slug 를 다시는 못 잡는다 — 호출자가 이 함수로 죽은 점유를 가린다.
working_session_alive() {
  local sid8="$1" newest mt
  [ -n "$sid8" ] && [ "$sid8" != "-" ] || return 1
  newest=$(ls -t "$HOME"/.claude/projects/*/"$sid8"*.jsonl 2>/dev/null | head -1)
  [ -n "$newest" ] || return 1
  mt=$(stat -c %Y "$newest" 2>/dev/null) || return 1
  [ $(( $(date +%s) - mt )) -lt "${WORKING_SESSION_DEAD_SEC:-3600}" ]
}


# task 완료 게이트 — 특정 task 의 unified + 모든 step 을 스캔해 미해결건을 라인별로 출력.
# 출력이 있으면(=미해결 존재) 완료(Done) 차단. 출력 0줄 = 게이트 통과.
#   working_gate_blockers <product> <작업명>
# 검사: 미머지 step(ReadyToMerge/Done 외) / step NeedsDecision / unified NeedsDecision / 미체크박스 / 잔여 섹션
working_gate_blockers() {
  local product="$1" taskname="$2"
  [ -n "$product" ] && [ -n "$taskname" ] || return 0
  local path date prod task st is_step
  working_scan "$product" | while IFS=$'\t' read -r path date prod task st is_step; do
    [ "$task" = "$taskname" ] || continue
    if [ "$is_step" = 1 ]; then
      case "$st" in
        ReadyToMerge|Done|완료) : ;;
        NeedsDecision) echo "판단 대기 step: $(basename "$path")" ;;
        *) echo "미처리 step: $(basename "$path") (상태=$st)" ;;
      esac
    else
      [ "$st" = "NeedsDecision" ] && echo "판단 미해결: NeedsDecision"
      grep -qE '^\s*- \[ \]' "$path" 2>/dev/null && echo "미체크박스 잔존: $(grep -cE '^\s*- \[ \]' "$path")건"
      grep -qE '^##[[:space:]]+(잔여|TODO|Follow-up)' "$path" 2>/dev/null && echo "잔여 섹션 존재"
    fi
  done
}
