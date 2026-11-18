#!/usr/bin/env bash
# think-oneshot.sh 게이트·settle 단위 테스트 — 실 athena 레포·실 claude 없이 돈다.
# 가짜 claude(행동은 FAKE_ACT) · 가짜 php(PII·Docblock 결과는 FAKE_PII_RC·FAKE_DOC_RC) · 가짜 iss-list.py 를 쓴다.
# 실행: bash ~/.claude/custom-plugin/taskflow/bin/tests/think-oneshot-test.sh
SUT="$(cd "$(dirname "$0")/.." && pwd)/think-oneshot.sh"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export THINK_ONESHOT_REPO="$TMP/repo" THINK_ONESHOT_WT="$TMP/wt" THINK_ONESHOT_STATE="$TMP/state" THINK_ONESHOT_TIMEOUT_MIN=2
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "   PASS $1"; else fail=$((fail + 1)); echo "   FAIL $1 — 기대 [$2] 실제 [$3]"; fi; }
R="$THINK_ONESHOT_REPO"; W="$THINK_ONESHOT_WT"

# ── 가짜 레포 ──
mkdir -p "$R/docs/wbs/issue/pending" "$R/docs/wbs/issue/progress" "$R/docs/wbs/tools" "$R/vendor/bin" "$R/app"
git -C "$R" init -q -b develop
printf 'vendor/\n' > "$R/.gitignore"
: > "$R/vendor/bin/phpunit"
printf 'x\n' > "$R/app/x.php"
printf '# ISS-1 기존\r\n상태: 대기\r\n' > "$R/docs/wbs/issue/pending/2026-11-01-ISS-1-a.md"
printf 'ISS-1\tMember\r\nISS-90\tCall\r\nISS-91\tCall\r\nISS-92\tCall\r\n' > "$R/docs/wbs/tools/iss-domain-map.tsv"
cat > "$R/docs/wbs/tools/iss-list.py" <<'PY'
import sys, os, re
root = 'docs/wbs/issue'
files = sorted(f for d in ('pending', 'progress', 'resolved') if os.path.isdir(f'{root}/{d}') for f in os.listdir(f'{root}/{d}'))
mp = open('docs/wbs/tools/iss-domain-map.tsv', encoding='utf-8').read()
for f in files:
    m = re.search(r'ISS-\d+', f)
    if m and m.group(0) + '\t' not in mp:
        print('[ERR] 도메인 미배정 ' + f, file=sys.stderr)
out = ''.join(f + '\n' for f in files)
p = root + '/ISS-LIST.md'
if '--next' in sys.argv:
    print('ISS-%d' % (max([int(re.search(r'ISS-(\d+)', f).group(1)) for f in files] or [0]) + 1)); sys.exit(0)
if '--check' in sys.argv:
    sys.exit(0 if os.path.exists(p) and open(p, encoding='utf-8').read() == out else 1)
open(p, 'w', encoding='utf-8', newline='\n').write(out); print('[OK] %d건' % len(files))
PY
( cd "$R" && python docs/wbs/tools/iss-list.py >/dev/null ) && git -C "$R" add -A && git -C "$R" commit -qm init
# develop 밖 커밋(조상 아님) — SHA 인용 거부용
git -C "$R" checkout -q -b side; printf 'y\n' >> "$R/app/x.php"; git -C "$R" commit -qam side; SIDE=$(git -C "$R" rev-parse --short=10 HEAD)
git -C "$R" checkout -q develop; ANC=$(git -C "$R" rev-parse --short=10 HEAD)

# ── 가짜 claude · php ──
mkdir -p "$TMP/bin"
cat > "$TMP/bin/claude" <<'SH'
#!/usr/bin/env bash
run=$(sed -nE 's/^## 끝나면 (.*)\/RESULT\.md.*/\1/p')
echo "fake claude act=$FAKE_ACT cwd=$PWD"
res() { printf '## 판정: %s\nCOMMIT: %s\n## 변경 파일\n- x\n## 결정 거리\n- 없음\n## HUB 회신\nok\n' "$1" "$2" > "$run/RESULT.md"; }
rec() { printf '상태: 진행 · %s\r\n' "$1" >> docs/wbs/issue/pending/2026-11-01-ISS-1-a.md; }
case "$FAKE_ACT" in
  record)   rec 기록; res 완료 "docs(wbs): ISS-1 결정 기록" ;;
  register) printf '# ISS-2\r\n' > docs/wbs/issue/pending/2026-11-18-ISS-2-b.md; printf 'ISS-2\tMember\r\n' >> docs/wbs/tools/iss-domain-map.tsv; res 완료 "docs(wbs): ISS-2 등재" ;;
  register4) printf '# ISS-4\r\n' > docs/wbs/issue/pending/2026-11-18-ISS-4-d.md; printf 'ISS-4\tMember\r\n' >> docs/wbs/tools/iss-domain-map.tsv; res 완료 "docs(wbs): ISS-4 등재" ;;
  nomap)    printf '# ISS-2\r\n' > docs/wbs/issue/pending/2026-11-18-ISS-2-b.md; res 완료 "docs(wbs): ISS-2 등재" ;;
  outside)  rec 기록; printf 'z\n' >> app/x.php; res 완료 "docs(wbs): ISS-1 기록" ;;
  commit)   rec 기록; git commit -qam self; res 완료 "docs(wbs): ISS-1 기록" ;;
  runid)    rec 기록; res 완료 "docs(wbs): ISS-1 기록 20261118-101010-x" ;;
  prefix)   rec 기록; res 완료 "ISS-1 기록" ;;
  long)     rec 기록; res 완료 "docs(wbs): $(printf '가%.0s' $(seq 1 70))" ;;
  badsha)   rec "근거 $SIDE_SHA"; res 완료 "docs(wbs): ISS-1 기록" ;;
  goodsha)  rec "근거 $ANC_SHA · BE abc1234def"; res 완료 "docs(wbs): ISS-1 기록" ;;
  return)   res 반환 "" ;;
  return_dirty) rec 기록; res 반환 "" ;;
  noresult) rec 기록 ;;
  noresult_new) printf '# ISS-7\r\n' > docs/wbs/issue/pending/2026-11-18-ISS-7-n.md ;;
  rename)   git mv app/x.php docs/wbs/issue/x.md; res 완료 "docs(wbs): 이동" ;;
  detach)   rec 기록; git commit -qam self; git checkout -q --detach HEAD~1 ;;
  hangulsha) rec "근거 ${SIDE_SHA}에서"; res 완료 "docs(wbs): ISS-1 기록" ;;
esac
SH
cat > "$TMP/bin/php" <<'SH'
#!/usr/bin/env bash
case "$*" in *IssueDocsPiiGuardTest*) exit "${FAKE_PII_RC:-0}" ;; *DocblockCitationTest*) exit "${FAKE_DOC_RC:-0}" ;; esac
exit 0
SH
chmod +x "$TMP/bin/claude" "$TMP/bin/php"
export PATH="$TMP/bin:$PATH" SIDE_SHA="$SIDE" ANC_SHA="$ANC"

T() { FAKE_ACT="$1" bash "$SUT" run "$TMP/req-$1.md" > "$TMP/out-$1.txt" 2>&1; echo $?; }
req() { printf '요청 %s\n' "$1" > "$TMP/req-$1.md"; }
ahead() { git -C "$R" rev-list --count develop..wip/think-oneshot; }
dirty() { git -C "$W" status --porcelain --untracked-files=all | wc -l | tr -d ' '; }

echo "== init =="
bash "$SUT" init > "$TMP/init.txt" 2>&1; check "init exit" 0 $?
check "worktree 브랜치" "wip/think-oneshot" "$(git -C "$W" rev-parse --abbrev-ref HEAD)"
check "vendor 복사" yes "$([ -f "$W/vendor/bin/phpunit" ] && echo yes)"

echo "== 게이트 거부 (커밋 0 · worktree 깨끗 · 사유가 맞는 게이트) =="
declare -A why=([nomap]="domain-map 행 없음" [outside]="허용 밖 경로: app/x.php" [commit]="HEAD 를 옮겼다" [runid]="run ID" \
  [prefix]="접두" [long]="72자 초과" [badsha]="develop 조상이 아닌 SHA" [return_dirty]="반환인데 파일을 고쳤다" \
  [rename]="허용 밖 경로: app/x.php" [hangulsha]="develop 조상이 아닌 SHA")
for a in nomap outside commit runid prefix long badsha return_dirty rename hangulsha; do
  req "$a"; check "$a → 4" 4 "$(T "$a")"; check "$a 커밋 없음" 0 "$(ahead)"; check "$a 깨끗" 0 "$(dirty)"
  check "$a 사유" yes "$(grep -q "${why[$a]}" "$TMP/out-$a.txt" && echo yes || { grep '게이트 거부' "$TMP/out-$a.txt"; })"
done
check "거부 패치 남김" yes "$([ -s "$(cat "$TMP/state/last-run")/rejected.patch" ] && echo yes)"
req record; check "PII red → 4" 4 "$(FAKE_PII_RC=1 T record)"; check "PII red 커밋 없음" 0 "$(ahead)"
check "Docblock red → 4" 4 "$(FAKE_DOC_RC=1 T record)"; check "Docblock red 커밋 없음" 0 "$(ahead)"
req noresult; check "RESULT 없음 → 5" 5 "$(T noresult)"; check "noresult 깨끗" 0 "$(dirty)"
req noresult_new; check "RESULT 없음(새 파일) → 5" 5 "$(T noresult_new)"
check "새 파일도 패치에 남김" yes "$(grep -q '^+++ b/.*ISS-7-n.md' "$(cat "$TMP/state/last-run")/rejected.patch" && echo yes)"
req detach; check "커밋 후 분리 HEAD·RESULT 없음 → 5" 5 "$(T detach)"
check "detach 뒤 $BR 복귀" "wip/think-oneshot" "$(git -C "$W" rev-parse --abbrev-ref HEAD)"; check "detach 뒤 모델 커밋 0" 0 "$(ahead)"
req return; check "반환 → 3" 3 "$(T return)"; check "반환 STATE" returned "$(cat "$(cat "$TMP/state/last-run")/STATE")"

echo "== 통과 → 커밋 → settle ff =="
req goodsha; check "조상 SHA·타 레포 SHA → 0" 0 "$(T goodsha)"; check "커밋 1개" 1 "$(ahead)"
check "커밋 메시지 그대로" "docs(wbs): ISS-1 기록" "$(git -C "$W" log -1 --format=%s)"
check "trailer 없음" "" "$(git -C "$W" log -1 --format=%b)"
req record; check "미반영 커밋 있으면 run 거부 → 1" 1 "$(T record)"
bash "$SUT" settle > "$TMP/settle1.txt" 2>&1; check "settle ff exit" 0 $?
check "develop = wip" "$(git -C "$R" rev-parse wip/think-oneshot)" "$(git -C "$R" rev-parse develop)"

echo "== 등재 → develop 이 앞서 ISS-LIST 충돌 → 재생성 rebase → ff =="
req register; check "등재 → 0" 0 "$(T register)"
check "ISS-LIST 에 ISS-2" 1 "$(git -C "$W" show HEAD:docs/wbs/issue/ISS-LIST.md | grep -c ISS-2)"
printf '# ISS-3\r\n' > "$R/docs/wbs/issue/pending/2026-11-18-ISS-3-c.md"
{ printf 'ISS-3\tMember\r\n'; cat "$R/docs/wbs/tools/iss-domain-map.tsv"; } > "$TMP/map" && cp "$TMP/map" "$R/docs/wbs/tools/iss-domain-map.tsv"   # 맨 앞 — wip 의 끝 줄 추가와 겹치지 않게
( cd "$R" && python docs/wbs/tools/iss-list.py >/dev/null ); git -C "$R" add -A; git -C "$R" commit -qm "다른 THINK 커밋"
bash "$SUT" settle > "$TMP/settle2.txt" 2>&1; rc=$?
check "충돌 settle exit" 0 "$rc"
[ "$rc" = 0 ] || sed 's/^/      /' "$TMP/settle2.txt"
check "ISS-LIST 에 2·3 모두" 2 "$(git -C "$R" show develop:docs/wbs/issue/ISS-LIST.md | grep -cE 'ISS-(2|3)-')"
check "반영 뒤 미반영 0" 0 "$(ahead)"

echo "== ISS-LIST 밖 충돌(domain-map 끝 줄 동시 추가) → 보류 7 =="
req register4; check "등재(ISS-4) → 0" 0 "$(T register4)"
printf 'ISS-5\tCall\r\n' >> "$R/docs/wbs/tools/iss-domain-map.tsv"; git -C "$R" commit -qam "다른 등재 map"
bash "$SUT" settle > "$TMP/settle3.txt" 2>&1; check "map 충돌 settle → 7" 7 $?
check "보류 뒤 wip 1 앞섬 유지" 1 "$(ahead)"
check "rebase 중단 상태 아님" no "$([ -d "$(git -C "$W" rev-parse --git-path rebase-merge)" ] && echo yes || echo no)"
bash "$SUT" discard --yes > /dev/null 2>&1

echo "== 게이트 밖 커밋은 settle 거부 =="
req record; check "기록 → 0" 0 "$(T record)"
printf 'm\r\n' >> "$W/docs/wbs/issue/pending/2026-11-01-ISS-1-a.md"; git -C "$W" commit -qam "손 커밋"
bash "$SUT" settle > /dev/null 2>&1; check "gated 불일치 → 7" 7 $?; check "develop 불변" 2 "$(ahead)"
bash "$SUT" discard --yes > /dev/null 2>&1

echo "== rebase 뒤 검사 실패 → 되돌림, 재 settle 도 7 =="
req record; check "기록 → 0" 0 "$(T record)"; before=$(git -C "$R" rev-parse wip/think-oneshot)
printf '# ISS-8\r\n' > "$R/docs/wbs/issue/pending/2026-11-18-ISS-8-m.md"   # domain-map 행 없이 develop 에 들어온 등재
( cd "$R" && python docs/wbs/tools/iss-list.py >/dev/null 2>&1 ); git -C "$R" add -A; git -C "$R" commit -qm "map 누락 등재"
bash "$SUT" settle > "$TMP/settle4.txt" 2>&1; check "사후 검사 실패 → 7" 7 $?
check "wip 를 rebase 전으로" "$before" "$(git -C "$R" rev-parse wip/think-oneshot)"; check "worktree 깨끗" 0 "$(dirty)"
bash "$SUT" settle > /dev/null 2>&1; check "재 settle 도 7 (검사 없는 ff 없음)" 7 $?
check "develop 에 미반영" 1 "$(ahead)"
bash "$SUT" discard --yes > /dev/null 2>&1
printf 'ISS-8\tCall\r\n' >> "$R/docs/wbs/tools/iss-domain-map.tsv"; git -C "$R" commit -qam "map 보정"

echo "== discard =="
req record; T record >/dev/null; check "discard 전 1" 1 "$(ahead)"
bash "$SUT" discard > /dev/null 2>&1; check "--yes 없으면 거부" 1 $?
bash "$SUT" discard --yes > /dev/null 2>&1; check "discard exit" 0 $?
check "discard 뒤 0" 0 "$(ahead)"; check "패치 보존" yes "$(ls "$(cat "$TMP/state/last-run")/discarded/"*.patch >/dev/null 2>&1 && echo yes)"

git -C "$R" worktree remove --force "$W" 2>/dev/null
echo "== 결과: PASS $pass / FAIL $fail"
[ "$fail" = 0 ]
