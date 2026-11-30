#!/usr/bin/env bash
# worktree-enforce.sh #10(gitignore 면제) 의 판정 기준이 cwd 가 아니라 target 인지 검증.
#
# cwd 기준(`git -C "$(pwd)" check-ignore`)이면 cwd 와 target 이 서로 다른 레포일 때
# check-ignore 가 "outside repository" 로 조회 자체를 실패해, 실제로는 ignored 인 파일이
# 비면제로 떨어져 차단된다.
#
# 핵심 질문 = "면제가 넓어지기만 한 건 아닌가" — 추적 파일은 여전히 차단돼야 한다.
set -uo pipefail

HOOK="${1:-$(cd "$(dirname "$0")/.." && pwd)/worktree-enforce.sh}"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
check() {
  if [ "$2" = "$3" ]; then printf '   PASS %s (exit=%s)\n' "$1" "$3"; pass=$((pass+1))
  else printf '   FAIL %s — 기대 exit=%s 실제 exit=%s\n' "$1" "$2" "$3"; fail=$((fail+1)); fi
}

# 레포 A = target 이 사는 곳. ignored 디렉토리와 추적 파일을 함께 둔다
A="$TMP/repo-a"; mkdir -p "$A/state" "$A/src"
git -C "$A" init -q 2>/dev/null
printf 'state/\n' > "$A/.gitignore"
printf 'x\n' > "$A/src/tracked.txt"
git -C "$A" add .gitignore src/tracked.txt 2>/dev/null
git -C "$A" -c user.email=t@t -c user.name=t commit -qm init 2>/dev/null
printf 'x\n' > "$A/state/ignored.md"

# 레포 B = cwd 로 쓸 다른 레포 (크로스 레포 상황 재현)
B="$TMP/repo-b"; mkdir -p "$B"
git -C "$B" init -q 2>/dev/null
printf 'y\n' > "$B/f.txt"
git -C "$B" add f.txt 2>/dev/null
git -C "$B" -c user.email=t@t -c user.name=t commit -qm init 2>/dev/null

run_hook() { # $1 cwd  $2 target
  printf '{"session_id":"wtig-1","tool_name":"Write","cwd":"%s","tool_input":{"file_path":"%s"}}' "$1" "$2" \
  | (cd "$1" && bash "$HOOK") > "$TMP/o.txt" 2>&1
  echo $?
}

echo "== 1. cwd=다른 레포, target=ignored → 면제 (이번 정정의 목적) =="
check "크로스 레포 ignored" 0 "$(run_hook "$B" "$A/state/ignored.md")"

echo "== 2. cwd=같은 레포, target=ignored → 면제 (기존 동작 보존) =="
check "동일 레포 ignored" 0 "$(run_hook "$A" "$A/state/ignored.md")"

echo "== 3. cwd=다른 레포, target=추적 파일 → 차단 (면제가 넓어지지 않았나) =="
check "크로스 레포 추적" 2 "$(run_hook "$B" "$A/src/tracked.txt")"

echo "== 4. cwd=같은 레포, target=추적 파일 → 차단 (기존 동작 보존) =="
check "동일 레포 추적" 2 "$(run_hook "$A" "$A/src/tracked.txt")"

echo "== 5. ignored 디렉토리 밑 신규 파일(아직 없음) → 면제 =="
# dirname 이 존재하므로 최근접 조상 = state/ 자체
check "ignored 신규 파일" 0 "$(run_hook "$B" "$A/state/new-file.md")"

echo "== 6. target 이 git 밖 → 통과 (기존 동작 보존) =="
mkdir -p "$TMP/plain"
check "git 밖" 0 "$(run_hook "$B" "$TMP/plain/x.txt")"

# Bash cp 의 glob 인자 — MSYS 는 glob 든 인자를 Windows 경로로 바꾸지 않아 check-ignore 가 rc 128 로 실패하던 꼴
run_bash() { # $1 cwd  $2 command
  python -c 'import json,sys; print(json.dumps({"session_id":"wtig-1","tool_name":"Bash","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$1" "$2" \
  | (cd "$1" && bash "$HOOK") > "$TMP/o.txt" 2>&1
  echo $?
}
printf 'x\n' > "$A/state/pre-a.txt"; printf 'x\n' > "$A/state/pre-b.txt"
echo "== 7. ignored 디렉토리의 glob 원본 → 면제 (* ? [] 세 꼴) =="
check "glob * 원본" 0 "$(run_bash "$B" "cp -n $A/state/pre-* $TMP/plain/")"
check "glob ? 원본" 0 "$(run_bash "$B" "cp -n $A/state/pre-?.txt $TMP/plain/")"
check "glob [] 원본" 0 "$(run_bash "$B" "cp -n $A/state/pre-[ab].txt $TMP/plain/")"
echo "== 8. 추적 디렉토리의 glob 대상 → 여전히 차단 =="
check "추적 glob 원본" 2 "$(run_bash "$B" "cp -n $A/src/tr* $TMP/plain/")"
check "추적 glob 목적지" 2 "$(run_bash "$B" "rm -f $A/src/*.txt")"

echo
echo "===== PASS $pass / FAIL $fail ====="
[ "$fail" -eq 0 ]
