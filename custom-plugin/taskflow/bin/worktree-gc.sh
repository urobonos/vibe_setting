#!/bin/bash
# worktree-gc.sh — ~/.claude/worktrees/* 중 "정착 끝나고 치우지 않은" worktree 후보를 판정한다.
#
# 기본은 dry-run(목록만). 실제 제거는 --apply 일 때만 하고, 후보 전원에게 `git worktree remove`(--force 없음)
# 를 건다 — 미커밋 변경이 있으면 git 이 거부한다. wip/* 브랜치만 `branch -D`.
#
# 왜 이름·커밋 수만으로 못 정하나: 갓 만든 worktree 는 정의상 `merged + ahead 0` 이라, 정착을 끝낸 것과
# 아직 시작도 안 한 것의 지문이 같다. 그래서 후보는 아래를 전부 만족해야 한다.
#   1. 브랜치가 target(main worktree 의 현재 브랜치)에 병합됐고 ahead 0
#   2. 미커밋 변경·untracked 0  (git status --porcelain 빈 값)
#   3. 마지막 활동이 MIN_AGE_HOURS(기본 48h) 이전 — 디렉토리·HEAD·index mtime 중 최신 기준
#   4. 소유자가 없다 — 아래 제외 사유에 걸리면 후보가 아니다
#        run      : state/code-loop/*/00-spec.md 의 `WORKTREE:` 가 가리킴 (BASE_ROOT·wt-*.sha 를 가진 run 포함.
#                   종료된 run 도 --resume 으로 되살 수 있어 나이를 따지지 않는다)
#        request  : $WORKS_DIR/*/docs/wbs/issue/request/*.txt 의 `WORKTREE:` 줄이 가리킴 (발행됐지만 아직 안 돈 요청서)
#        young    : 3 의 나이 조건 미달 (방금 만들었거나 지금 쓰는 중)
#        dirty    : 2 위반
#        unmerged : 1 위반
#
# 출력(stdout, TSV): STATE<TAB>reason<TAB>dir<TAB>branch   STATE = CANDIDATE | KEEP
# 마지막 줄: SUMMARY<TAB>total=N<TAB>candidate=N<TAB>run=N ... (stderr 가 아니라 stdout)
#
# 환경: WORKTREES_DIR · CODE_LOOP_STATE · WORKS_DIR · MIN_AGE_HOURS (테스트가 격리 경로를 주입한다)
#
# 사용: worktree-gc.sh [--apply]

APPLY=0
[ "${1:-}" = "--apply" ] && APPLY=1

HOME_DIR="${HOME}/.claude"
WORKTREES_DIR="${WORKTREES_DIR:-$HOME_DIR/worktrees}"
CODE_LOOP_STATE="${CODE_LOOP_STATE:-$HOME_DIR/state/code-loop}"
WORKS_DIR="${WORKS_DIR:-/c/Works}"
MIN_AGE_HOURS="${MIN_AGE_HOURS:-48}"

# 경로 비교용 정규화 — C:\x · C:/x · /c/x 를 같은 소문자 `c:/x` 로 (끝 슬래시 제거)
norm() {
  printf '%s' "$1" | tr 'A-Z\134' 'a-z/' | sed -E 's#^/([a-z])/#\1:/#; s#/+$##'
}

# 소유자 집합 — "reason<TAB>정규화경로" 줄. spec·요청서의 WORKTREE: 값은 첫 토큰(뒤 `(브랜치 …)` 설명 제외).
# run 이 수백 개라 파일마다 프로세스를 띄우지 않고 grep·sed 를 한 번씩만 돌린다.
collect() { # $1=reason, 나머지=파일 목록(glob 확장분)
  local reason=$1; shift
  [ -e "$1" ] || return 0
  grep -h '^WORKTREE:' "$@" 2>/dev/null \
    | sed -E 's/^WORKTREE:[[:space:]]*//; s/[[:space:]].*$//' \
    | tr 'A-Z\134' 'a-z/' | sed -E "s#^/([a-z])/#\1:/#; s#/+\$##; s/^/${reason}\t/"
}
owners=$(
  collect run "$CODE_LOOP_STATE"/*/00-spec.md
  collect request "$WORKS_DIR"/*/docs/wbs/issue/request/*.txt
)

now=$(date +%s)
total=0; n_cand=0; n_run=0; n_request=0; n_young=0; n_dirty=0; n_unmerged=0

newest_mtime() {
  local m=0 f t
  for f in "$@"; do
    [ -e "$f" ] || continue
    t=$(stat -c %Y "$f" 2>/dev/null) || continue
    [ "$t" -gt "$m" ] && m=$t
  done
  echo "$m"
}

for wt_dir in "$WORKTREES_DIR"/*/; do
  [ -d "$wt_dir" ] || continue
  wt="${wt_dir%/}"
  git -C "$wt" rev-parse --is-inside-work-tree >/dev/null 2>&1 || continue
  branch=$(git -C "$wt" rev-parse --abbrev-ref HEAD 2>/dev/null)
  [ -z "$branch" ] && continue
  total=$((total + 1))
  key=$(norm "$wt")

  reason=""
  own=$(printf '%s\n' "$owners" | awk -F'\t' -v k="$key" '$2==k{print $1}' | sort -ru | head -1)
  [ -n "$own" ] && reason="$own"

  # 싼 판정부터 — 나이는 stat 만 쓰므로 git 호출이 큰 병합·상태 판정 앞에 둔다 (대부분 여기서 걸러진다)
  if [ -z "$reason" ]; then
    gd=$(git -C "$wt" rev-parse --absolute-git-dir 2>/dev/null)
    last=$(newest_mtime "$wt" "$gd/HEAD" "$gd/index")
    [ $(( (now - last) / 3600 )) -lt "$MIN_AGE_HOURS" ] && reason="young"
  fi

  if [ -z "$reason" ]; then
    main_wt=$(git -C "$wt" worktree list 2>/dev/null | awk 'NR==1{print $1}')
    target=$(git -C "$main_wt" rev-parse --abbrev-ref HEAD 2>/dev/null)
    ahead=$(git -C "$main_wt" rev-list --count "${target}..${branch}" 2>/dev/null)
    merged=$(git -C "$main_wt" branch --merged "$target" --list "$branch" 2>/dev/null)
    if [ -z "$target" ] || [ -z "$merged" ] || [ "${ahead:-1}" != "0" ]; then
      reason="unmerged"
    elif [ -n "$(git -C "$wt" status --porcelain 2>/dev/null)" ]; then
      reason="dirty"
    fi
  fi

  if [ -z "$reason" ]; then
    n_cand=$((n_cand + 1))
    printf 'CANDIDATE\t-\t%s\t%s\n' "$wt" "$branch"
    if [ "$APPLY" = "1" ]; then
      git -C "$main_wt" worktree remove "$wt" \
        && case "$branch" in wip/*) git -C "$main_wt" branch -D "$branch" >/dev/null ;; esac
    fi
  else
    printf 'KEEP\t%s\t%s\t%s\n' "$reason" "$wt" "$branch"
    case "$reason" in
      run) n_run=$((n_run + 1)) ;; request) n_request=$((n_request + 1)) ;;
      young) n_young=$((n_young + 1)) ;; dirty) n_dirty=$((n_dirty + 1)) ;;
      unmerged) n_unmerged=$((n_unmerged + 1)) ;;
    esac
  fi
done

printf 'SUMMARY\ttotal=%s\tcandidate=%s\trun=%s\trequest=%s\tyoung=%s\tdirty=%s\tunmerged=%s\tmode=%s\n' \
  "$total" "$n_cand" "$n_run" "$n_request" "$n_young" "$n_dirty" "$n_unmerged" "$([ "$APPLY" = 1 ] && echo apply || echo dry-run)"
exit 0
