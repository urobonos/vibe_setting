#!/usr/bin/env bash
# think-oneshot.sh 게이트·레인·settle·measure 단위 테스트 — 실 athena 레포·실 claude 없이 돈다.
# 가짜 claude(행동은 FAKE_ACT) · 가짜 php(PII·Docblock 결과는 FAKE_PII_RC·FAKE_DOC_RC) · 가짜 iss-list.py 를 쓴다.
# develop ff 는 OPS 소관이라 시험이 ops() 로 흉내 낸다.
# 실행: bash ~/.claude/custom-plugin/taskflow/bin/tests/think-oneshot-test.sh
SUT="$(cd "$(dirname "$0")/.." && pwd)/think-oneshot.sh"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export THINK_ONESHOT_REPO="$TMP/repo" THINK_ONESHOT_WT="$TMP/wt" THINK_ONESHOT_STATE="$TMP/state" THINK_ONESHOT_TIMEOUT_MIN=2 \
  THINK_ONESHOT_VERIFY_ROOT="$TMP/verify" THINK_ONESHOT_MEASURE_ROOT="$TMP/mroot" THINK_ONESHOT_LANES=2 THINK_ONESHOT_WAIT_MIN=0
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "   PASS $1"; else fail=$((fail + 1)); echo "   FAIL $1 — 기대 [$2] 실제 [$3]"; fi; }
R="$THINK_ONESHOT_REPO"; W="$THINK_ONESHOT_WT"; RQ="$R/docs/wbs/issue/request"

# ── 가짜 레포 ──
mkdir -p "$R/docs/wbs/issue/pending" "$R/docs/wbs/issue/progress" "$R/docs/wbs/tools" "$R/docs/wbs/phases" "$R/vendor/bin" "$R/app"
git -C "$R" init -q -b develop
printf 'docs/wbs/issue/request/\n' >> "$R/.git/info/exclude"   # 실 레포와 같이 요청서 폴더는 로컬 제외
printf 'vendor/\n' > "$R/.gitignore"
: > "$R/vendor/bin/phpunit"
printf 'x\n' > "$R/app/x.php"
printf '# ISS-1 기존\r\n상태: 대기\r\n' > "$R/docs/wbs/issue/pending/2026-11-01-ISS-1-a.md"
printf '# 결정\r\n' > "$R/docs/wbs/phases/2026-08-11-90-decisions-remaining.md"; printf '# 다른\r\n' > "$R/docs/wbs/phases/2026-08-11-10-other.md"
printf '# 규약\r\n\r\n**예외 도메인:** `local.test` · `Example.com`\r\n' > "$R/docs/wbs/issue/README.md"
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
open(p, 'w', encoding='utf-8', newline=os.environ.get('FAKE_NL', '\n')).write(out); print('[OK] %d건' % len(files))
PY
( cd "$R" && python docs/wbs/tools/iss-list.py >/dev/null ) && git -C "$R" add -A && git -C "$R" commit -qm init
# develop 밖 커밋(조상 아님) — SHA 인용 거부용
i=0; until [[ "$(git -C "$R" rev-parse --short=10 HEAD)" =~ [a-f] ]]; do i=$((i+1)); git -C "$R" commit -q --amend -m "init $i"; done
git -C "$R" checkout -q -b side; printf 'y\n' >> "$R/app/x.php"; git -C "$R" commit -qam side
until [[ "$(git -C "$R" rev-parse --short=10 HEAD)" =~ [a-f] ]]; do printf 'y\n' >> "$R/app/x.php"; git -C "$R" commit -qam side; done; SIDE=$(git -C "$R" rev-parse --short=10 HEAD)
git -C "$R" checkout -q develop; ANC=$(git -C "$R" rev-parse --short=10 HEAD)
mkdir -p "$RQ/ref"; printf 'a\n' > "$RQ/ref/req1-a.txt"

# ── 가짜 claude · php ──
mkdir -p "$TMP/bin"
cat > "$TMP/bin/claude" <<'SH'
#!/usr/bin/env bash
P=$(cat); printf '%s\n' "$P" > "$FAKE_PROMPT_OUT"
run=$(printf '%s\n' "$P" | sed -nE 's/^## 끝나면 (.*)\/RESULT\.md.*/\1/p')
MD=$(printf '%s\n' "$P" | sed -nE 's/^- 측정 폴더: (.*) — .*/\1/p')
RV=$(printf '%s\n' "$P" | grep -oE '예약된 ISS-[0-9]+' | head -1 | grep -oE '[0-9]+')
RQ="$THINK_ONESHOT_REPO/docs/wbs/issue/request"
echo "fake claude act=$FAKE_ACT cwd=$PWD"
echo '{"type":"result","total_cost_usd":0.125}'
res() { printf '## 판정: %s\nCOMMIT: %s\n## 변경 파일\n- x\n%s## 결정 거리\n- 없음\n## HUB 회신\nok\n' "$1" "$2" "${3:-}" > "$run/RESULT.md"; }
rec() { printf '상태: 진행 · %s\r\n' "$1" >> docs/wbs/issue/pending/2026-11-01-ISS-1-a.md; }
RT_OK=$'변이 — MUTATIONS: 1\n- 변이 뜻: x\nred team 사전 점검:\n  - app/x.php → 상수 반환 · 분기 생략\nred team(adv) — UPHELD'
pub() { { printf '%s\n' "$1"; printf '%s\n' "${FAKE_RT-$RT_OK}"; } > "$RQ/${FAKE_PUB:-claude_iss1_nov24.txt}"; }
MV=$(printf '## 측정값\n- setup develop SHA: %s\n_' "$ANC_SHA"); MV="${MV%_}"
case "$FAKE_ACT" in
  record|r_*) rec 기록; res 완료 "docs(wbs): ISS-1 결정 기록" ;;
  register|noiss) printf '# ISS-2\r\n' > docs/wbs/issue/pending/2026-11-18-ISS-2-b.md; printf 'ISS-2\tMember\r\n' >> docs/wbs/tools/iss-domain-map.tsv; res 완료 "docs(wbs): ISS-2 등재" ;;
  register4) printf '# ISS-4\r\n' > docs/wbs/issue/pending/2026-11-18-ISS-4-d.md; printf 'ISS-4\tMember\r\n' >> docs/wbs/tools/iss-domain-map.tsv; res 완료 "docs(wbs): ISS-4 등재" ;;
  regR)     printf '# ISS-%s\r\n' "$RV" > "docs/wbs/issue/pending/2026-11-18-ISS-$RV-r.md"; printf 'ISS-%s\tMember\r\n' "$RV" >> docs/wbs/tools/iss-domain-map.tsv; res 완료 "docs(wbs): ISS-$RV 등재" ;;
  nomap)    printf '# ISS-2\r\n' > docs/wbs/issue/pending/2026-11-18-ISS-2-b.md; res 완료 "docs(wbs): ISS-2 등재" ;;
  outside)  rec 기록; printf 'z\n' >> app/x.php; res 완료 "docs(wbs): ISS-1 기록" ;;
  commit)   rec 기록; git commit -qam self; res 완료 "docs(wbs): ISS-1 기록" ;;
  runid)    rec 기록; res 완료 "docs(wbs): ISS-1 기록 20261118-101010-x" ;;
  prefix)   rec 기록; res 완료 "ISS-1 기록" ;;
  long)     rec 기록; res 완료 "docs(wbs): $(printf '가%.0s' $(seq 1 70))" ;;
  badsha)   rec "근거 $SIDE_SHA"; res 완료 "docs(wbs): ISS-1 기록" ;;
  goodsha)  rec "근거 $ANC_SHA · BE abc1234def"; res 완료 "docs(wbs): ISS-1 기록" ;;
  return)   res 반환 "" ;;
  feat|feat_iss) mkdir -p docs/wbs/feature; printf '| FEAT-003 | 인증·권한 | 4 | FEAT-003-04 |\r\n' >> docs/wbs/feature/FEAT-LIST.md
            printf '상태: DONE · 담당 a***@corp.invalid · 예시 user@EXAMPLE.com\r\n' > docs/wbs/feature/2026-11-25-feat-003-04.md; res 완료 "docs(wbs): FEAT-003-04 종결" ;;
  feat_out) mkdir -p docs/wbs/feature; printf 'x\r\n' > docs/wbs/feature/FEAT-LIST.md; printf 'z\n' >> app/x.php; res 완료 "docs(wbs): FEAT 기록" ;;
  feat_pii) mkdir -p docs/wbs/feature; printf '담당 abc@corp.invalid · 예시 u@local.test\r\n' > docs/wbs/feature/2026-11-25-feat-x.md; res 완료 "docs(wbs): FEAT 기록" ;;
  dec_ok)   rec 기록; printf '| FEAT-003-06 | 결정 |\r\n' >> docs/wbs/phases/2026-08-11-90-decisions-remaining.md; res 완료 "docs(wbs): FEAT-003-06 결정 등재" ;;
  dec_other) rec 기록; printf 'x\r\n' >> docs/wbs/phases/2026-08-11-10-other.md; res 완료 "docs(wbs): ISS-1 기록" ;;
  dec_pii)  rec 기록; printf '담당 abc@corp.invalid\r\n' >> docs/wbs/phases/2026-08-11-90-decisions-remaining.md; res 완료 "docs(wbs): ISS-1 기록" ;;
  return_dirty) rec 기록; res 반환 "" ;;
  noresult) rec 기록 ;;
  noresult_new) printf '# ISS-7\r\n' > docs/wbs/issue/pending/2026-11-18-ISS-7-n.md ;;
  rename)   git mv app/x.php docs/wbs/issue/x.md; res 완료 "docs(wbs): 이동" ;;
  detach)   rec 기록; git commit -qam self; git checkout -q --detach HEAD~1 ;;
  hangulsha) rec "근거 ${SIDE_SHA}에서"; res 완료 "docs(wbs): ISS-1 기록" ;;
  ratelimit) echo 'API Error: 429 {"type":"rate_limit_error"}' ;;
  m_ok)     rec 측정; echo chain > "$MD/chain.log"; pub "근거 ref/req1-a.txt md5 $REF_MD5"; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  m_nosha)  rec 측정; echo chain > "$MD/chain.log"; res 완료 "docs(wbs): ISS-1 측정 기록" "$(printf '## 측정값\n- setup develop SHA: 없음\n_')" ;;
  m_nochain) rec 측정; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  m_mismatch) rec 측정; echo chain > "$MD/chain.log"; pub "근거 ref/req1-a.txt md5 $REF_MD5"; res 측정불일치 "" ;;
  m_pii)    rec 측정; echo chain > "$MD/chain.log"; pub "담당 abc@example.com"; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  m_noref)  rec 측정; echo chain > "$MD/chain.log"; pub "근거 ref/none.txt md5 $REF_MD5"; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  m_nomd5)  rec 측정; echo chain > "$MD/chain.log"; pub "근거 ref/req1-a.txt"; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  m_pii_nores) rec 측정; pub "담당 abc@example.com" ;;
  m_pii2)   rec 측정; echo chain > "$MD/chain.log"; pub "담당 abc@example.com"; printf 'zzz@example.com\n' > "$RQ/claude_iss2_nov24.txt"; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  m_refpii) rec 측정; echo chain > "$MD/chain.log"; printf 'x zz@example.com\n' > "$RQ/ref/new.txt"
            pub "근거 ref/new.txt md5 $(md5sum "$RQ/ref/new.txt" | cut -c1-32)"; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  m_other)  rec 측정; echo chain > "$MD/chain.log"; pub "근거 ref/req1-a.txt md5 $REF_MD5"; printf 'a bb@example.com\n' > "$RQ/claude_iss9_nov24.txt"
            res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  fm_new)   printf -- '---\r\n이슈: ISS-9\r\n상태: pending\r\n---\r\n' > docs/wbs/issue/pending/2026-11-24-new-thing.md
            printf 'ISS-9\tMember\r\n' >> docs/wbs/tools/iss-domain-map.tsv; res 완료 "docs(wbs): 새 이슈" ;;
  fm_mismatch) printf -- '---\r\n이슈: ISS-99\r\n---\r\n' > "docs/wbs/issue/pending/2026-11-24-ISS-$RV-f.md"
            printf 'ISS-%s\tMember\r\nISS-99\tMember\r\n' "$RV" >> docs/wbs/tools/iss-domain-map.tsv; res 완료 "docs(wbs): ISS-$RV 등재" ;;
  m_req)    rec 측정; echo chain > "$MD/chain.log"; pub "\`req1-a.txt\` → app/x.php md5 $REF_MD5"; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  m_reqnomd5) rec 측정; echo chain > "$MD/chain.log"; pub "\`req1-a.txt\` → app/x.php"; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  m_reqmiss) rec 측정; echo chain > "$MD/chain.log"; pub "\`req1-zz.txt\` → app/x.php"; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  m_md5two) rec 측정; echo chain > "$MD/chain.log"; pub "근거 ref/req1-a.txt md5 0123456789abcdef0123456789abcdef · LF $REF_MD5"; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  m_md5three) rec 측정; echo chain > "$MD/chain.log"
            pub "근거 ref/req1-a.txt md5 0123456789abcdef0123456789abcdef $REF_MD5 fedcba9876543210fedcba9876543210"; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  m_reffix) rec 측정; echo chain > "$MD/chain.log"; printf 'b\n' > "$RQ/ref/req1-a.txt"
            pub "근거 ref/req1-a.txt md5 $(md5sum "$RQ/ref/req1-a.txt" | cut -c1-32)"; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  m_orphan) # 모델이 백그라운드로 띄우고 떠난 측정 사슬 흉내 — 중간 셸이 곧 끝나 MSYS 부모가 끊긴다(실제: 네이티브 claude 경계).
            # 그래서 트리 회수로는 못 찾고 꼬리표로만 찾는다
            ( nohup sleep 120 > /dev/null 2>&1 & echo $! > "$FAKE_ORPHAN_PID" )
            ( THINK_ONESHOT_RUN_ID="${THINK_ONESHOT_RUN_ID:-}x" nohup sleep 120 > /dev/null 2>&1 & echo $! > "$FAKE_ORPHAN_PID.sib" )   # 꼬리표가 앞부분만 같은 남
            ( nohup bash -c 'exec -a ssh-agent sleep 120' > /dev/null 2>&1 & echo $! > "$FAKE_ORPHAN_PID.keep" )   # 꼬리표를 물려받은 공용 데몬
            rec 측정; echo chain > "$MD/chain.log"; pub "근거 ref/req1-a.txt md5 $REF_MD5"; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV"
            [ -n "${FAKE_ORPHAN_HANG:-}" ] && { sleep 30 & echo $! > "$FAKE_SLEEP_PID"; wait; } ;;
  m_sleep)  rec 측정; pub "담당 abc@example.com"; sleep 30 & echo $! > "$FAKE_SLEEP_PID"; wait ;;
  m_sleepok) pub "정상 본문"; sleep 30 & echo $! > "$FAKE_SLEEP_PID"; wait ;;
  m_sleepfix) printf 'c\n' > "$RQ/ref/req1-a.txt"; pub "근거 ref/req1-a.txt md5 x"; sleep 30 & echo $! > "$FAKE_SLEEP_PID"; wait ;;
  m_ns)     rec 측정; echo chain > "$MD/chain.log"; printf '%s\n' "근거 ref/req1-a.txt md5 $REF_MD5" 'Api\\Member\\X 확인' "$RT_OK" >> "$RQ/claude_iss1_nov24.txt"; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  m_case)   rec 측정; echo chain > "$MD/chain.log"; pub "근거 REF/req9-none.txt md5 $REF_MD5"; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  m_noeol)  rec 측정; echo chain > "$MD/chain.log"; printf '본문\n근거 ref/req1-a.txt' > "$RQ/claude_iss1_nov24.txt"; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  m_nscr)   rec 측정; echo chain > "$MD/chain.log"; printf '%s\r\n' "근거 ref/req1-a.txt md5 $REF_MD5" "변이 — MUTATIONS: 1" "red team 사전 점검:" "  - app/x.php → 상수 반환" "red team(adv) — UPHELD" >> "$RQ/claude_iss1_nov24.txt"; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  m_slowgate) rec 측정; echo chain > "$MD/chain.log"; printf 'x zz@example.com\n' > "$RQ/ref/new.txt"
            pub "근거 ref/new.txt md5 $(md5sum "$RQ/ref/new.txt" | cut -c1-32)"; : > "$FAKE_SLOW_MARK"; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  m_bs)     rec 측정; echo chain > "$MD/chain.log"; pub 'C:\\x\\request\\ref\\req9-none.txt'; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  m_badmd5) rec 측정; echo chain > "$MD/chain.log"; pub "근거 ref/req1-a.txt md5 0123456789abcdef0123456789abcdef"; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
  m_host)   rec 측정; echo chain > "$MD/chain.log"; pub "접속 10.1.2.3"; res 완료 "docs(wbs): ISS-1 측정 기록" "$MV" ;;
esac
SH
cat > "$TMP/bin/php" <<'SH'
#!/usr/bin/env bash
case "$*" in *IssueDocsPiiGuardTest*) exit "${FAKE_PII_RC:-0}" ;; *DocblockCitationTest*) exit "${FAKE_DOC_RC:-0}" ;; esac
exit 0
SH
chmod +x "$TMP/bin/claude" "$TMP/bin/php"
export PATH="$TMP/bin:$PATH" SIDE_SHA="$SIDE" ANC_SHA="$ANC" FAKE_PROMPT_OUT="$TMP/prompt.txt" \
  REF_MD5=$(md5sum "$RQ/ref/req1-a.txt" | cut -c1-32)

T() { local a="$1"; shift; FAKE_ACT="$a" bash "$SUT" run "$@" "$TMP/req-$a.md" > "$TMP/out-$a.txt" 2>&1; echo $?; }
req() { { [ -n "${2:-}" ] && printf '%b\n\n' "$2"; printf '요청 %s\n' "$1"; } > "$TMP/req-$1.md"; }   # $2 = 요청 머리(선택)
ahead() { git -C "$R" rev-list --count "develop..${1:-wip/think-oneshot}"; }
dirty() { git -C "$W" status --porcelain --untracked-files=all | wc -l | tr -d ' '; }
ops() { git -C "$R" merge -q --ff-only "${1:-wip/think-oneshot}"; }   # OPS 의 develop ff 흉내
has() { grep -q "$1" "$2" && echo yes || echo no; }
lastrun() { cat "$TMP/state/last-run"; }

echo "== init =="
bash "$SUT" init > "$TMP/init.txt" 2>&1; check "init exit" 0 $?
check "worktree 브랜치" "wip/think-oneshot" "$(git -C "$W" rev-parse --abbrev-ref HEAD)"
check "vendor 복사" yes "$([ -f "$W/vendor/bin/phpunit" ] && echo yes)"

echo "== 인자 =="
timeout 20 bash "$SUT" run --lane > /dev/null 2>&1; check "run --lane (번호 없음) → 1 (무한 루프 아님)" 1 $?
bash "$SUT" init --lane 9 > /dev/null 2>&1; check "init --lane 9 → 1" 1 $?
check "init 실패 뒤 쓰레기 worktree 없음" no "$([ -e "$W-" ] && echo yes || echo no)"
bash "$SUT" settle --lane > /dev/null 2>&1; check "settle --lane (번호 없음) → 1" 1 $?
THINK_ONESHOT_STATE="$TMP/empty" bash "$SUT" status > /dev/null 2>&1; check "run 폴더 없는 status → 0" 0 $?
THINK_ONESHOT_WT="$TMP/nowt" bash "$SUT" discard --yes --lane 2 > /dev/null 2>&1; check "worktree 없는 레인 discard → 1" 1 $?

echo "== 게이트 거부 (커밋 0 · worktree 깨끗 · 사유가 맞는 게이트) =="
declare -A why=([nomap]="domain-map 행 없음" [noiss]="예약 번호가 아니다" [outside]="허용 밖 경로: app/x.php" [commit]="HEAD 를 옮겼다" [runid]="run ID" \
  [prefix]="접두" [long]="72자 초과" [badsha]="develop 조상이 아닌 SHA" [return_dirty]="반환인데 파일을 고쳤다" \
  [rename]="허용 밖 경로: app/x.php" [hangulsha]="develop 조상이 아닌 SHA")
for a in nomap noiss outside commit runid prefix long badsha return_dirty rename hangulsha; do
  req "$a" "$([ "$a" = nomap ] && echo 'NEW_ISS: 1')"; check "$a → 4" 4 "$(T "$a")"; check "$a 커밋 없음" 0 "$(ahead)"; check "$a 깨끗" 0 "$(dirty)"
  check "$a 사유" yes "$(grep -q "${why[$a]}" "$TMP/out-$a.txt" && echo yes || { grep '게이트 거부' "$TMP/out-$a.txt"; })"
done
check "거부 패치 남김" yes "$([ -s "$(lastrun)/rejected.patch" ] && echo yes)"
check "미사용 예약 기록 (nomap 의 ISS-2 는 썼다)" no "$(grep -q 'ISS-2' "$TMP/state/iss-unused.log" 2>/dev/null && echo yes || echo no)"
req fm_new; check "frontmatter 로만 번호 단 새 ISS(예약 없음) → 4" 4 "$(T fm_new)"
check "fm_new 사유" yes "$(has 'ISS-9 는 예약 번호가 아니다' "$TMP/out-fm_new.txt")"; check "fm_new 커밋 없음" 0 "$(ahead)"
req fm_mismatch "NEW_ISS: 1"; check "파일 이름 · frontmatter 번호 다름 → 4" 4 "$(T fm_mismatch)"
check "fm_mismatch 사유" yes "$(has '번호가 다르다' "$TMP/out-fm_mismatch.txt")"
rm -f "$TMP/state/iss-next"   # 번호 예약 카운터 초기화 — 아래 등재 시험이 ISS-2 부터 쓰게
req record; check "PII red → 4" 4 "$(FAKE_PII_RC=1 T record)"; check "PII red 커밋 없음" 0 "$(ahead)"
check "Docblock red → 4" 4 "$(FAKE_DOC_RC=1 T record)"; check "Docblock red 커밋 없음" 0 "$(ahead)"
req noresult; check "RESULT 없음 → 5" 5 "$(T noresult)"; check "noresult 깨끗" 0 "$(dirty)"
req noresult_new; check "RESULT 없음(새 파일) → 5" 5 "$(T noresult_new)"
check "새 파일도 패치에 남김" yes "$(grep -q '^+++ b/.*ISS-7-n.md' "$(lastrun)/rejected.patch" && echo yes)"
req detach; check "커밋 후 분리 HEAD·RESULT 없음 → 5" 5 "$(T detach)"
check "detach 뒤 브랜치 복귀" "wip/think-oneshot" "$(git -C "$W" rev-parse --abbrev-ref HEAD)"; check "detach 뒤 모델 커밋 0" 0 "$(ahead)"
req return; check "반환 → 3" 3 "$(T return)"; check "반환 STATE" returned "$(cat "$(lastrun)/STATE")"
req ratelimit; check "429 → 5 (재시도 없음)" 5 "$(T ratelimit)"; check "429 사유" yes "$(has '레이트 리밋' "$TMP/out-ratelimit.txt")"

echo "== 통과 → 커밋 → settle(ff 대상 출력만) → OPS ff =="
req goodsha; check "조상 SHA·타 레포 SHA → 0" 0 "$(T goodsha)"; check "커밋 1개" 1 "$(ahead)"
check "커밋 메시지 그대로" "docs(wbs): ISS-1 기록" "$(git -C "$W" log -1 --format=%s)"
check "trailer 없음" "" "$(git -C "$W" log -1 --format=%b)"
check "실행 정보 — 레인" yes "$(has '^- 레인: 1' "$(lastrun)/RESULT.md")"
check "실행 정보 — 비용" yes "$(has '비용(USD): 0.1250' "$(lastrun)/RESULT.md")"
req record; check "미반영 커밋 레인뿐이면 바로 8" 8 "$(T record)"
bash "$SUT" settle > "$TMP/settle1.txt" 2>&1; check "settle exit" 0 $?
check "settle 은 develop 을 옮기지 않는다" 1 "$(ahead)"
check "ff 대상 · 부모 출력" yes "$(has "ff 대상: $(git -C "$R" rev-parse wip/think-oneshot) · 부모 = 현재 develop $(git -C "$R" rev-parse develop)" "$TMP/settle1.txt")"
ops; check "OPS ff 뒤 미반영 0" 0 "$(ahead)"

echo "== 결정 등재 파일 1개 — phases/ 의 그 파일만 허용 (결정 10) =="
req dec_other; check "phases 다른 파일 → 4" 4 "$(T dec_other)"; check "dec_other 사유" yes "$(has '허용 밖 경로: docs/wbs/phases/2026-08-11-10-other.md' "$TMP/out-dec_other.txt")"
req dec_pii; check "결정 파일 이메일 원문 → 4" 4 "$(T dec_pii)"; check "dec_pii 사유 · 값 안 찍음" "yes no" "$(has '이메일 원문 1건' "$TMP/out-dec_pii.txt") $(has 'abc@' "$TMP/out-dec_pii.txt")"
check "결정 파일 거부 뒤 커밋 없음 · 깨끗" "0 0" "$(ahead) $(dirty)"
check "프롬프트에 결정 파일" yes "$(has '결정 등재 파일 docs/wbs/phases/2026-08-11-90-decisions-remaining.md' "$TMP/prompt.txt")"
req dec_ok; check "결정 파일 기록 → 0" 0 "$(T dec_ok)"; check "dec_ok 커밋 1개" 1 "$(ahead)"
ops; check "dec_ok OPS ff 뒤 미반영 0" 0 "$(ahead)"

echo "== KIND: FEAT — docs/wbs/feature/** 허용 =="
req feat_iss; check "KIND 없는 요청이 feature 를 고치면 → 4" 4 "$(T feat_iss)"; check "feat_iss 사유" yes "$(has '허용 밖 경로: docs/wbs/feature' "$TMP/out-feat_iss.txt")"
check "ISS 프롬프트 범위 — feature 없음" "yes no" "$(has '고칠 수 있는 파일은 docs/wbs/issue/\*\* · docs/wbs/tools/iss-domain-map.tsv · 결정 등재 파일 [^ ]*remaining.md 뿐' "$TMP/prompt.txt") $(has '고칠 수 있는 파일은 .*docs/wbs/feature' "$TMP/prompt.txt")"
req feat_kind "KIND: MIG"; check "KIND 값 오류 → 1" 1 "$(T feat_kind)"
req feat_out "KIND: FEAT"; check "FEAT 요청도 그 밖 경로는 → 4" 4 "$(T feat_out)"; check "feat_out 사유" yes "$(has '허용 밖 경로: app/x.php' "$TMP/out-feat_out.txt")"
req feat_pii "KIND: FEAT"; check "feature 문서 이메일 원문 → 4" 4 "$(T feat_pii)"; check "feat_pii 사유 · 값 안 찍음" "yes no" "$(has '이메일 원문 1건' "$TMP/out-feat_pii.txt") $(has 'abc@' "$TMP/out-feat_pii.txt")"
check "FEAT 거부 뒤 커밋 없음 · 깨끗" "0 0" "$(ahead) $(dirty)"
req feat "KIND: FEAT\nTARGETS: FEAT-003-04, ISS-1"; check "FEAT 기록 → 0" 0 "$(T feat)"; check "FEAT 커밋 1개" 1 "$(ahead)"
check "FEAT 프롬프트 — feature 범위 · FEAT-LIST · 시트 안 건드림" "yes yes yes" "$(has '고칠 수 있는 파일은 docs/wbs/feature/\*\*' "$TMP/prompt.txt") $(has 'FEAT-LIST.md 표도 같이' "$TMP/prompt.txt") $(has '시트 FEAT 탭은 건드리지 않는다' "$TMP/prompt.txt")"
check "FEAT 프롬프트 — 범위 밖에 FEAT 없음" no "$(has '범위 밖: .*FEAT 문서' "$TMP/prompt.txt")"
check "FEAT 대상 — FEAT-LIST 가 더해진다" "FEAT-LIST FEAT-003-04 ISS-1" "$(cat "$TMP/state/pending-targets")"
printf 'w\n' >> "$R/app/x.php"; git -C "$R" commit -qam "develop 이동 — FEAT 커밋이 rebase · 재검사를 타게"
bash "$SUT" settle > "$TMP/settle-feat.txt" 2>&1; check "FEAT 레인 rebase settle → 0 (합집합 범위)" 0 $?
check "FEAT rebase 뒤 부모 = develop" "$(git -C "$R" rev-parse develop)" "$(git -C "$R" rev-parse wip/think-oneshot~1)"
ops; check "FEAT OPS ff 뒤 미반영 0" 0 "$(ahead)"
check "Docblock 상한 1200 · PII 는 600" "1 1" "$(grep -c 'DocblockCitationTest.php "$run/docblock.txt" 1200' "$SUT") $(grep -c 'timeout "${3:-600}"' "$SUT")"

echo "== 등재(예약 번호) → develop 이 앞서 ISS-LIST 충돌 → 재생성 rebase =="
req register "NEW_ISS: 1"; check "등재 → 0" 0 "$(T register)"
check "프롬프트에 예약 번호" yes "$(has '예약된 ISS-2' "$TMP/prompt.txt")"
check "ISS-LIST 에 ISS-2" 1 "$(git -C "$W" show HEAD:docs/wbs/issue/ISS-LIST.md | grep -c ISS-2)"
printf '# ISS-3\r\n' > "$R/docs/wbs/issue/pending/2026-11-18-ISS-3-c.md"
{ printf 'ISS-3\tMember\r\n'; cat "$R/docs/wbs/tools/iss-domain-map.tsv"; } > "$TMP/map" && cp "$TMP/map" "$R/docs/wbs/tools/iss-domain-map.tsv"   # 맨 앞 — wip 의 끝 줄 추가와 겹치지 않게
( cd "$R" && python docs/wbs/tools/iss-list.py >/dev/null ); git -C "$R" add -A; git -C "$R" commit -qm "다른 THINK 커밋"
bash "$SUT" settle > "$TMP/settle2.txt" 2>&1; rc=$?
check "충돌 settle exit" 0 "$rc"; [ "$rc" = 0 ] || sed 's/^/      /' "$TMP/settle2.txt"
check "rebase 뒤 부모 = develop" "$(git -C "$R" rev-parse develop)" "$(git -C "$R" rev-parse wip/think-oneshot~1)"
ops; check "ISS-LIST 에 2·3 모두" 2 "$(git -C "$R" show develop:docs/wbs/issue/ISS-LIST.md | grep -cE 'ISS-(2|3)-')"
check "반영 뒤 미반영 0" 0 "$(ahead)"

echo "== domain-map 끝 줄 동시 추가 → union 병합 =="
req register4 "NEW_ISS: 1"; check "등재(ISS-4) → 0" 0 "$(T register4)"
printf 'ISS-5\tCall\r\n' >> "$R/docs/wbs/tools/iss-domain-map.tsv"; git -C "$R" commit -qam "다른 등재 map"
bash "$SUT" settle > "$TMP/settle3.txt" 2>&1; rc=$?
check "map 충돌 settle → 0" 0 "$rc"; [ "$rc" = 0 ] || sed 's/^/      /' "$TMP/settle3.txt"
check "rebase 중단 상태 아님" no "$([ -d "$(git -C "$W" rev-parse --git-path rebase-merge)" ] && echo yes || echo no)"
ops; check "map 에 4·5 모두" 2 "$(git -C "$R" show develop:docs/wbs/tools/iss-domain-map.tsv | grep -cE '^ISS-(4|5)	')"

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
bash "$SUT" settle > /dev/null 2>&1; check "재 settle 도 7 (검사 없는 ff 대상 없음)" 7 $?
bash "$SUT" discard --yes > /dev/null 2>&1
printf 'ISS-8\tCall\r\n' >> "$R/docs/wbs/tools/iss-domain-map.tsv"; git -C "$R" commit -qam "map 보정"

echo "== 레인 2 · settle 은 한 레인씩 (앞 레인이 develop 에 들어가야 다음) =="
bash "$SUT" init --lane 2 > /dev/null 2>&1; check "init --lane 2" 0 $?
check "레인 2 브랜치" "wip/think-oneshot-2" "$(git -C "$W-2" rev-parse --abbrev-ref HEAD)"
req r_l1 "TARGETS: ISS-1"; check "레인 1 run → 0" 0 "$(T r_l1)"
req r_dup "TARGETS: ISS-1"; check "미정착 레인 1 과 대상 겹침 → 8" 8 "$(T r_dup)"
check "겹침 사유 = 미정착" yes "$(has '미정착 · ISS-1' "$TMP/out-r_dup.txt")"; check "레인 2 는 그대로" 0 "$(ahead wip/think-oneshot-2)"
req regR "TARGETS: ISS-50\nNEW_ISS: 1"; check "레인 1 미정착 → 레인 2 로 → 0" 0 "$(T regR)"
check "레인 2 에서 실행" yes "$(has '레인 2' "$TMP/out-regR.txt")"; check "레인 2 커밋 1" 1 "$(ahead wip/think-oneshot-2)"
req r_full "TARGETS: ISS-77"; check "두 레인 모두 미정착(실행 중 없음) → 바로 8" 8 "$(T r_full)"; check "r_full 사유" yes "$(has '빈 레인 없음' "$TMP/out-r_full.txt")"
bash "$SUT" settle > "$TMP/s5.txt" 2>&1; check "settle → 레인 1 먼저" 0 $?; check "레인 1 출력" yes "$(has '레인 1 ff 대상' "$TMP/s5.txt")"
bash "$SUT" settle --lane 2 > "$TMP/s6.txt" 2>&1; check "레인 1 ff 전 레인 2 → 7" 7 $?
bash "$SUT" settle > "$TMP/s7.txt" 2>&1; check "OPS 전 재 settle 은 다시 레인 1" yes "$(has '레인 1 ff 대상' "$TMP/s7.txt")"
ops; bash "$SUT" settle > "$TMP/s8.txt" 2>&1; check "레인 1 ff 뒤 settle → 레인 2" 0 $?
check "레인 2 출력" yes "$(has '레인 2 ff 대상' "$TMP/s8.txt")"
check "레인 2 부모 = 레인 1 이 들어간 develop" "$(git -C "$R" rev-parse develop)" "$(git -C "$R" rev-parse wip/think-oneshot-2~1)"
ops wip/think-oneshot-2; check "레인 2 정착" 0 "$(ahead wip/think-oneshot-2)"
bash "$SUT" status > "$TMP/status.txt" 2>&1; check "status 레인 2개" 2 "$(grep -c '^레인 [12]:' "$TMP/status.txt")"
req r_p1 "TARGETS: ISS-1"; check "레인 1 다시 run → 0" 0 "$(T r_p1)"
bash "$SUT" settle > /dev/null 2>&1; check "레인 1 ff 대기" 0 $?
printf 'z\n' >> "$R/app/x.php"; git -C "$R" commit -qam "다른 develop 커밋"   # ff 대기 중 develop 이동
bash "$SUT" settle > "$TMP/s9.txt" 2>&1; check "ff 불가가 된 대기는 풀고 다시 settle → 0" 0 $?
check "대기 해제 안내" yes "$(has '대기를 풀었다' "$TMP/s9.txt")"
check "새 develop 위로" "$(git -C "$R" rev-parse develop)" "$(git -C "$R" rev-parse wip/think-oneshot~1)"
ops; check "레인 1 정착" 0 "$(ahead)"

echo "== 대상 겹침 · 직렬 · --lane =="
mkdir -p "$TMP/state/.lock"; echo $$ > "$TMP/state/.lock/pid"; echo ISS-1 > "$TMP/state/.lock/targets"   # 레인 1 이 ISS-1 을 돌리는 중
req r_same "TARGETS: ISS-1"; check "겹침 → 대기 초과 8" 8 "$(T r_same)"
req r_serial; check "TARGETS 없음 = 직렬 → 8" 8 "$(T r_serial)"
req r_other "TARGETS: ISS-77"; check "안 겹침 → 레인 2 로 0" 0 "$(T r_other)"; check "레인 2 커밋" 1 "$(ahead wip/think-oneshot-2)"
rm -rf "$TMP/state/.lock"
bash "$SUT" discard --yes --lane 2 > /dev/null 2>&1; check "discard --lane 2" 0 "$(ahead wip/think-oneshot-2)"
req r_lane; check "--lane 2 지정 → 0" 0 "$(T r_lane --lane 2)"; check "레인 1 은 그대로" 0 "$(ahead)"
check "--lane 3 (레인 수 밖) → 1" 1 "$(T r_lane --lane 3)"
bash "$SUT" discard --yes --lane 2 > /dev/null 2>&1

echo "== measure 모드 =="
MD="$TMP/verify/m1"; mkdir -p "$MD"; echo 'echo setup' > "$MD/setup.sh"
MH="MODE: measure\nMEASURE_DIR: $MD\nPUBLISH: claude_iss1_nov24.txt"
mreset() { rm -f "$RQ/claude_iss1_nov24.txt" "$RQ/claude_iss2_nov24.txt" "$RQ/ref/new.txt" "$MD/chain.log"; }
mreset; req m_ok "$MH"; check "측정 완료 → 0" 0 "$(T m_ok)"; check "측정 커밋" 1 "$(ahead)"
check "요청서 발행" yes "$([ -f "$RQ/claude_iss1_nov24.txt" ] && echo yes)"
check "프롬프트 — 백슬래시·탭 금지 · @ 는 가림 꼴만" yes "$(has '백슬래시 · 탭을 넣지 않고, @ 는' "$TMP/prompt.txt")"
check "프롬프트 — 부하 게이트는 lib php_gate_exec 만" yes "$(has 'php_gate_exec .<명령>.*--list-tests. 수 대조와 regression_exec' "$TMP/prompt.txt")"
check "프롬프트 — tasklist 손 구현 지시 없음" no "$(has 'tasklist' "$TMP/prompt.txt")"
check "프롬프트 — DBGroup · 회귀 잠금" yes "$(has 'DBGroup.*regression_lock' "$TMP/prompt.txt")"
check "프롬프트 — 잠금 래퍼 regression_exec · 단위 슬롯" yes "$(has 'regression_exec "think-oneshot 레인 .*단위 슬롯(동시 2)' "$TMP/prompt.txt")"
bash "$SUT" discard --yes > /dev/null 2>&1
FP=claude_feat00305_nov25.txt; mreset; rm -f "$RQ/$FP"; req m_ok "KIND: FEAT\nMODE: measure\nMEASURE_DIR: $MD\nPUBLISH: $FP"
check "FEAT measure · feat 이름 발행 → 0" 0 "$(FAKE_PUB=$FP T m_ok)"; check "feat 요청서 발행 · 커밋" "yes 1" "$([ -f "$RQ/$FP" ] && echo yes) $(ahead)"
bash "$SUT" discard --yes > /dev/null 2>&1; rm -f "$RQ/$FP"
echo "== 비밀값 판정 — 실값은 잡고 검사 스크립트(패턴 · 변수 참조)는 통과 =="
eval "$(sed -n '/^SECRET_PATTERN_RE=/p; /^pub_secret() {/,/^}/p; /^pub_content() {/,/^}/p' "$SUT")"
sec() { printf '%s\n' "$1" > "$TMP/sec.txt"; pub_content "$TMP/sec.txt"; }
PEMB=$(printf 'MIIEowIBAAKCAQEA%.0s' 1 2 3 4)
for v in 'password = hunter2secret' 'api_key="Zx81kLmn0pq"' "secret='ab+cd/ef=='" 'token=ghp0123456789' \
         'aws AKIAABCDEFGHIJKLMNOP' 'sk-abcdefghijklmnopqrstuvwx' "$(printf -- '-----BEGIN RSA PRIVATE KEY-----\n%s\n-----END RSA PRIVATE KEY-----' "$PEMB")" \
         "\"private_key\": \"-----BEGIN PRIVATE KEY-----\\n$PEMB\\n-----END PRIVATE KEY-----\\n\"" \
         "$(printf -- 'key: |\n  -----BEGIN RSA PRIVATE KEY-----\n  Proc-Type: 4,ENCRYPTED\n\n  %s\n  -----END RSA PRIVATE KEY-----' "$PEMB")" \
         'password="S3cr3t?Pass1"' "password='Xy7!(kq9Z)'" 'api_key="abc|defgh12"' 'DB_PASSWORD=Pa*ssw0rd!' 'token=abc\def123' 'DB_PASSWORD="Qw3rty!(2024)"'; do
  check "실값 잡음: ${v%%$'\n'*}" '키 · 비밀값' "$(sec "$v")"
done
for v in "grep -qiE 'AKIA[0-9A-Z]{16}|-----BEGIN' \"\$f\"" 'token=$(cat "$TOKEN_FILE")' 'api_key="${API_KEY}"' 'password=$DB_PASS' \
         "token = '[A-Za-z0-9]{20,}'" 'secret=(\S+)' 'printf -- "-----BEGIN RSA PRIVATE KEY-----\n"' 'password = abc' \
         "$(printf -- 'grep -c -- "-----BEGIN RSA PRIVATE KEY-----" f\n\nsetup SHA:\n0123456789abcdef0123456789abcdef01234567')" \
         "re='(password|secret)=(.+)'" 'token=(\S+)'; do
  check "패턴 · 참조 통과: $v" '' "$(sec "$v")"
done
echo "== 비밀값 판정 — 합성 고정값(zz+번호)은 통과, 그 꼴 밖 · 뒤따르는 쿼리 값은 잡음 =="
for v in "// API_TOKEN = zz1332-a'];" 'token=zz1394-a&currency=USD' 'password = zz1306-secret' 'secret=zz1354-hermes-pw,' \
         'token="zz1394-a"&x=1' "SECRET = 'zz1332'" 'url?token=zz1394-a&user_id=7)' 'password=zz1354-cr;'; do
  check "합성값 통과: $v" '' "$(sec "$v")"
done
for v in 'token=zz1394-a&password=realsecret9' 'password="Ab&c=xyz123"' 'token=zz1394-a9fk2lmqpx7vrt3wz8yhb' \
         'password=zz12-abcd' 'secret=zz1394-abcdefghij' 'DB_PASSWORD=Pa&ssw0rd!' 'token=zz1394-a-b-c-d-e' "password=hunter2secret'];"; do
  check "합성 꼴 밖 잡음: $v" '키 · 비밀값' "$(sec "$v")"
done
echo "== red team 사전 점검 게이트 =="
eval "$(grep -m1 '^REDTEAM_MARK=' "$SUT")"; eval "$(sed -n '/^redteam_problem() {/,/^}/p' "$SUT")"
rt() { printf '%b' "$1" > "$TMP/rt.txt"; redteam_problem "$TMP/rt.txt"; }
check "판정 — 정상(표식이 MUTATIONS 줄 사이)" '' "$(rt '변이 — x\r\nMUTATIONS: 2\r\nred team 사전 점검:\r\n  - a.php → 상수 · 빈 배열\r\n  - b.php -> 분기 생략\r\n- 변이 뜻: y\r\nred team(adv) — z\r\n')"
check "판정 — 글머리 표식 · 머리 #" '' "$(rt '## 변이 — x\n- red team 사전 점검:\n  - a.php → b\n## red team(adv) — y\n')"
check "판정 — 하위 글머리는 항목 아님" '' "$(rt '변이 — x\nred team 사전 점검:\n  - a → b\n    - 설명\n  - c -> d\nred team(adv)\n')"
check "판정 — adv 머리 줄 없음(절 끝 모름)" '변이 절 없음' "$(rt '변이 — x\nred team 사전 점검:\n  - a → b\n')"
check "판정 — adv 머리 꼴 다름(**…**)" '변이 절 없음' "$(rt '변이 — x\n**red team(adv)**\nred team 사전 점검:\n  - a → b\n')"
check "판정 — 변이 절 없음" '변이 절 없음' "$(rt 'red team 사전 점검:\n  - a → b\n')"
check "판정 — 표식이 절 밖(adv 뒤)" '표식 줄 없음' "$(rt '변이 — x\nred team(adv) — y\nred team 사전 점검:\n  - a → b\n')"
check "판정 — 표식 줄 없음" '표식 줄 없음' "$(rt '변이 — x\nMUTATIONS: 1\nred team(adv)\n')"
check "판정 — 항목 0(들여쓰기 없음)" '항목 0' "$(rt '변이 — x\nred team 사전 점검:\n- a → b\nred team(adv)\n')"
check "판정 — 항목 0(빈 줄)" '항목 0' "$(rt '변이 — x\nred team 사전 점검:\n\n  - a → b\nred team(adv)\n')"
check "판정 — 화살표 없음" '항목 꼴 불일치(2번째 항목)' "$(rt '변이 — x\nred team 사전 점검:\n  - a → b\n  - c 우회\nred team(adv)\n')"
check "판정 — 대상 빈칸" '항목 꼴 불일치(1번째 항목)' "$(rt '변이 — x\nred team 사전 점검:\n  -  → b\nred team(adv)\n')"
check "판정 — 우회 꼴 빈칸" '항목 꼴 불일치(1번째 항목)' "$(rt '변이 — x\nred team 사전 점검:\n  - a ->  \nred team(adv)\n')"
check "판정 — 파일 없음" '요청서를 못 읽었다' "$(redteam_problem "$TMP/none-rt.txt")"
declare -A rtw=([none]='변이 절 없음' [nomark]='표식 줄 없음' [zero]='항목 0' [badform]='항목 꼴 불일치(1번째 항목)')
declare -A rtv=([none]='' [nomark]=$'변이 — x\nMUTATIONS: 1\nred team(adv)' [zero]=$'변이 — x\nred team 사전 점검:\nred team(adv)' [badform]=$'변이 — x\nred team 사전 점검:\n  - a 만\nred team(adv)')
for k in none nomark zero badform; do
  mreset; req m_ok "$MH"; check "게이트 $k → 3 (반환)" 3 "$(FAKE_RT="${rtv[$k]}" T m_ok)"
  check "게이트 $k STATE · 사유" "returned: red team 사전 점검 — ${rtw[$k]} (claude_iss1_nov24.txt)" "$(cat "$(lastrun)/STATE")"
  check "게이트 $k 커밋 없음 · 발행분 회수" "0 yes" "$(ahead) $([ -f "$(lastrun)/withdrawn/claude_iss1_nov24.txt" ] && [ ! -e "$RQ/claude_iss1_nov24.txt" ] && echo yes)"
done
check "프롬프트 — red team 사전 점검 표식" yes "$(has 'red team 사전 점검:. 줄을 두고' "$TMP/prompt.txt")"
bash "$SUT" discard --yes > /dev/null 2>&1; mreset
echo "== run 이 띄운 잔존 프로세스 회수 — 끝나는 모든 경로 · 다른 run · 꼬리표 없는 것은 그대로 =="
alive() { case "$1" in ""|none) echo none ;; *) kill -0 "$1" 2>/dev/null && echo alive || echo gone ;; esac; }   # pid 를 못 받았으면 gone 이 아니라 none
THINK_ONESHOT_RUN_ID=20990101-000000-L9-other nohup sleep 300 > /dev/null 2>&1 & OTHER=$!   # 다른 run 의 사슬
nohup sleep 300 > /dev/null 2>&1 & PLAIN=$!                                                  # 꼬리표 없는 프로세스(다른 세션)
op() { local o; o=$(cat "$TMP/orphan.pid$1" 2>/dev/null); echo "${o:-none}"; }
side() { echo "$(alive "$(op .sib)") $(alive "$(op .keep)")"; kill "$(op .sib)" "$(op .keep)" 2>/dev/null; }   # 앞부분만 같은 꼬리표 · 공용 데몬은 살아 있어야
oreset() { mreset; rm -f "$TMP/orphan.pid" "$TMP/orphan.pid.sib" "$TMP/orphan.pid.keep"; }
oreset; req m_orphan "$MH"; check "커밋 경로 → 0" 0 "$(FAKE_ORPHAN_PID="$TMP/orphan.pid" T m_orphan)"
o=$(op); check "커밋 경로 — 남은 사슬 회수" gone "$(alive "$o")"; kill "$o" 2>/dev/null
check "커밋 경로 — 앞부분만 같은 꼬리표 · 공용 데몬은 그대로" "alive alive" "$(side)"
# 회수는 게이트 · 커밋보다 먼저 — 사슬이 검사를 지난 뒤 요청서 · 레인을 다시 쓰지 못하게(시간 경합 없이 출력 순서로 본다)
check "회수가 커밋보다 먼저" yes "$(awk '/남은 프로세스 회수/ && !r { r = NR } /^=== 커밋/ && !c { c = NR } END { print (r && c && r < c) ? "yes" : "no" }' "$TMP/out-m_orphan.txt")"
check "회수 알림" yes "$(has '남은 프로세스 회수' "$TMP/out-m_orphan.txt")"
bash "$SUT" discard --yes > /dev/null 2>&1
oreset; check "반환 경로 → 3" 3 "$(FAKE_RT='' FAKE_ORPHAN_PID="$TMP/orphan.pid" T m_orphan)"
o=$(op); check "반환 경로 — 남은 사슬 회수" gone "$(alive "$o")"; kill "$o" 2>/dev/null; check "반환 경로 — 남 · 데몬 그대로" "alive alive" "$(side)"
oreset; check "거부 경로 → 4" 4 "$(FAKE_PII_RC=1 FAKE_ORPHAN_PID="$TMP/orphan.pid" T m_orphan)"
o=$(op); check "거부 경로 — 남은 사슬 회수" gone "$(alive "$o")"; kill "$o" 2>/dev/null; check "거부 경로 — 남 · 데몬 그대로" "alive alive" "$(side)"
oreset; rm -f "$TMP/sleep.pid"; req m_orphan "$MH"
FAKE_ACT=m_orphan FAKE_ORPHAN_HANG=1 FAKE_ORPHAN_PID="$TMP/orphan.pid" FAKE_SLEEP_PID="$TMP/sleep.pid" bash "$SUT" run "$TMP/req-m_orphan.md" > "$TMP/out-m_orphan_sig.txt" 2>&1 & sp=$!
for i in $(seq 100); do [ -s "$TMP/sleep.pid" ] && break; sleep 0.2; done
kill -TERM "$sp"; wait "$sp"; check "신호 경로 → 143" 143 $?
o=$(op); check "신호 경로 — 남은 사슬 회수" gone "$(alive "$o")"; kill "$o" 2>/dev/null; check "신호 경로 — 남 · 데몬 그대로" "alive alive" "$(side)"
check "다른 run · 꼬리표 없는 프로세스는 그대로" "alive alive" "$(alive "$OTHER") $(alive "$PLAIN")"
kill "$OTHER" "$PLAIN" 2>/dev/null
check "모델 환경에 run 꼬리표" 1 "$(grep -c 'THINK_ONESHOT_RUN_ID="$RUN_ID"' "$SUT")"
check "회수는 트리 종료(//T)를 쓰지 않는다" 0 "$(sed -n '/^run_reap() {/,/^}/p' "$SUT" | grep -c 'kill_tree\|//T')"
oreset
declare -A mwhy=([m_nosha]="setup SHA 없음" [m_nochain]="chain.log 없음" [m_pii]="이메일" [m_noref]="근거 사본 없음" \
  [m_badmd5]="md5 불일치" [m_host]="호스트 10.1.2.3")
for a in m_nosha m_nochain m_pii m_noref m_badmd5 m_host; do
  mreset; req "$a" "$MH"; check "$a → 4" 4 "$(T "$a")"; check "$a 커밋 없음" 0 "$(ahead)"; check "$a 깨끗" 0 "$(dirty)"
  check "$a 사유" yes "$(has "${mwhy[$a]}" "$TMP/out-$a.txt")"
done
check "PII 요청서는 격리" yes "$([ -f "$(lastrun)/quarantine/claude_iss1_nov24.txt" ] && [ ! -f "$RQ/claude_iss1_nov24.txt" ] && echo yes)"
mreset; req m_nomd5 "$MH"; check "md5 없는 인용 → 4" 4 "$(T m_nomd5)"; check "m_nomd5 사유" yes "$(has 'md5 1~2개' "$TMP/out-m_nomd5.txt")"
inq() { [ -f "$(lastrun)/quarantine/$1" ] && [ ! -e "$RQ/$1" ] && echo yes || echo no; }   # 격리됐고 발행 폴더엔 없다
inw() { [ -f "$(lastrun)/withdrawn/$1" ] && [ ! -e "$RQ/$1" ] && echo yes || echo no; }   # 회수됐고 발행 폴더엔 없다
mreset; req m_pii_nores "$MH"; check "RESULT 없어도 발행 게이트가 먼저 → 4" 4 "$(T m_pii_nores)"; check "RESULT 없음 PII 격리" yes "$(inq claude_iss1_nov24.txt)"
mreset; req m_pii2 "MODE: measure\nMEASURE_DIR: $MD\nPUBLISH: claude_iss1_nov24.txt, claude_iss2_nov24.txt"
check "PII 요청서 2개 → 4" 4 "$(T m_pii2)"; check "첫 요청서 격리" yes "$(inq claude_iss1_nov24.txt)"; check "둘째 요청서도 격리" yes "$(inq claude_iss2_nov24.txt)"
mreset; req m_refpii "$MH"; check "근거 사본에 PII → 4" 4 "$(T m_refpii)"; check "근거 사본 격리" yes "$(inq ref/new.txt)"
check "근거 사본 격리 뒤 요청서는 회수" yes "$(inw claude_iss1_nov24.txt)"
mreset; req m_ok "$MH"; check "발행 통과 · PII 가드 red → 4" 4 "$(FAKE_PII_RC=1 T m_ok)"; check "커밋 안 하면 발행분 회수" yes "$(inw claude_iss1_nov24.txt)"
mreset; printf 'old\n' > "$RQ/claude_iss1_nov24.txt"; req m_pii "$MH"; check "재발행 PII → 4" 4 "$(T m_pii)"
check "격리 뒤 이전본 복원" old "$(cat "$RQ/claude_iss1_nov24.txt" 2>/dev/null)"
mreset; rm -f "$RQ/claude_iss9_nov24.txt"; req m_other "$MH"; check "PUBLISH 밖 발행 → 0 (경고)" 0 "$(T m_other)"
check "PUBLISH 밖 경고에 내용 검사" yes "$(has 'PUBLISH 밖 요청서가 바뀌었다: claude_iss9_nov24.txt — 내용 검사: 이메일' "$(lastrun)/WARN.md")"
rm -f "$RQ/claude_iss9_nov24.txt"; bash "$SUT" discard --yes > /dev/null 2>&1
mreset; mkdir -p "$TMP/mroot/m1"; : > "$TMP/mroot/m1/.git"; req m_ok "$MH"; check "측정 worktree 남음 → 0 (경고)" 0 "$(T m_ok)"
check "측정 worktree 경고" yes "$(has '측정 worktree 가 남아 있다' "$(lastrun)/WARN.md")"
rm -rf "$TMP/mroot/m1"; bash "$SUT" discard --yes > /dev/null 2>&1
mreset; req m_mismatch "$MH"; check "측정불일치 → 6" 6 "$(T m_mismatch)"; check "측정불일치 커밋 없음" 0 "$(ahead)"; check "측정불일치 깨끗" 0 "$(dirty)"
check "측정불일치 발행분 회수" yes "$(inw claude_iss1_nov24.txt)"
mreset; req m_req "$MH"; check "ref/ 없는 사본 이름 인용(있음) → 0" 0 "$(T m_req)"; bash "$SUT" discard --yes > /dev/null 2>&1
mreset; req m_reqnomd5 "$MH"; check "사본 이름만 · md5 없음 → 4" 4 "$(T m_reqnomd5)"; check "m_reqnomd5 사유" yes "$(has 'md5 1~2개' "$TMP/out-m_reqnomd5.txt")"
mreset; req m_reqmiss "$MH"; check "ref/ 없는 사본 이름 인용(없음) → 4" 4 "$(T m_reqmiss)"
check "m_reqmiss 사유" yes "$(has '근거 사본 없음: ref/req1-zz.txt' "$TMP/out-m_reqmiss.txt")"; check "m_reqmiss 격리" yes "$(inq claude_iss1_nov24.txt)"
( . "$(dirname "$SUT")/lib/claude-run.sh"; ( ( sleep 20 & sleep 20 & wait ) & ( sleep 20 & wait ) & wait ) & pp=$!; sleep 1
  n1=$(msys_tree $pp 1 | wc -w); na=$(msys_tree $pp | wc -w); kill_tree $pp; echo "$n1 $na" ) > "$TMP/tree.txt" 2>&1
check "msys_tree 직계만(자식 2)" 2 "$(cut -d' ' -f1 "$TMP/tree.txt")"; check "msys_tree 전체(자식 2 + 손자 3)" 5 "$(cut -d' ' -f2 "$TMP/tree.txt")"
( F="$SUT"; eval "$(sed -n '/^SECRET_PATTERN_RE=/p; /^pub_secret() {/,/^}/p; /^pub_content() {/,/^}/p; /^ref_paths()/p; /^req_names()/p; /^cite_paths()/p; /^snap_req()/p; /^pub_pull() {/,/^}/p; /^pub_own() {/,/^}/p; /^pub_fixed()/p; /^pub_withdraw() {/,/^}/p' "$F")"
  REQDIR="$TMP/gs/rq"; run="$TMP/gs/run"; mkdir -p "$REQDIR/ref" "$run/pub-before"; printf 'a\n' > "$REQDIR/ref/req1-a.txt"
  PUB_BEFORE=$(snap_req); PUBLISH=claude_x.txt; PUB_ARMED=1; PUB_KEEP=""; PUB_TOLD=""
  printf 'password = hunter2secret\n' > "$REQDIR/ref/req1-a.txt"; printf '근거 ref/req1-a.txt md5 x\n' > "$REQDIR/claude_x.txt"
  pub_own; PUB_GATED=1; pub_withdraw ) > "$TMP/gs.txt" 2>&1
( F="$SUT"; eval "$(sed -n '/^SECRET_PATTERN_RE=/p; /^pub_secret() {/,/^}/p; /^pub_content() {/,/^}/p; /^ref_paths()/p; /^req_names()/p; /^cite_paths()/p; /^snap_req()/p; /^pub_pull() {/,/^}/p; /^pub_own() {/,/^}/p; /^pub_fixed()/p; /^pub_withdraw() {/,/^}/p' "$F")"
  REQDIR="$TMP/gq/rq"; run="$TMP/gq/run"; mkdir -p "$REQDIR/ref" "$run/pub-before"; printf 'a\n' > "$REQDIR/ref/req1-a.txt"
  PUB_BEFORE=$(snap_req); PUBLISH=claude_x.txt; PUB_ARMED=1; PUB_KEEP=""; PUB_TOLD=""
  printf 'secret = abcdefgh\n' > "$REQDIR/ref/new.txt"; printf 'password = hunter2secret\n' > "$REQDIR/ref/req1-a.txt"
  printf 'x@example.com ref/new.txt ref/req1-a.txt md5 x\n' > "$REQDIR/claude_x.txt"
  pub_own; PUB_GATED=1; pub_pull claude_x.txt quarantine; PUB_GATED=""; pub_withdraw ) > "$TMP/gq.txt" 2>&1
check "요청서 먼저 격리 뒤 신호 — 인용한 새 사본(비밀값) 격리" yes "$([ -f "$TMP/gq/run/quarantine/ref/new.txt" ] && [ ! -e "$TMP/gq/rq/ref/new.txt" ] && echo yes)"
check "요청서 먼저 격리 뒤 신호 — 비밀값 든 기존 사본 격리" yes "$([ -f "$TMP/gq/run/quarantine/ref/req1-a.txt" ] && [ ! -e "$TMP/gq/rq/ref/req1-a.txt" ] && echo yes)"
( eval "$(sed -n '/^reject() {/,/^}/p' "$SUT")"; restore() { kill -TERM $BASHPID; echo restored; }; mark() { :; }; trap 'echo on_sig; exit 143' TERM
  reject r b 사유 ) > "$TMP/rj.txt" 2>&1; rjc=$?
check "거부 도중 신호 무시 — 사유 출력 · 4" "4 1 0" "$rjc $(grep -c '게이트 거부' "$TMP/rj.txt") $(grep -c on_sig "$TMP/rj.txt")"
( eval "$(sed -n '/^restore() {/,/^}/p' "$SUT")"; g() { [ "$1" = reset ] && kill -TERM $BASHPID; return 0; }; trap 'echo on_sig; exit 143' TERM; LST="$TMP"
  restore "$TMP" b; echo done ) > "$TMP/rs.txt" 2>&1
( F="$SUT"; eval "$(sed -n '/^SECRET_PATTERN_RE=/p; /^pub_secret() {/,/^}/p; /^pub_content() {/,/^}/p; /^ref_paths()/p; /^req_names()/p; /^cite_paths()/p; /^snap_req()/p; /^pub_pull() {/,/^}/p; /^pub_own() {/,/^}/p' "$F")"
  REQDIR="$TMP/sp ace/rq"; run="$TMP/sp ace/run"; mkdir -p "$REQDIR/ref" "$run/quarantine"
  PUB_BEFORE=$(snap_req); PUBLISH=claude_x.txt; printf 's\n' > "$REQDIR/ref/new.txt"; printf 'ref/new.txt md5 x\n' > "$REQDIR/claude_x.txt"
  pub_own; echo "$OWN" ) > "$TMP/spc.txt" 2>&1
check "공백 경로에서도 인용 사본을 OWN 에" "claude_x.txt ref/new.txt" "$(cat "$TMP/spc.txt")"
check "복구 도중 신호 무시" "done" "$(cat "$TMP/rs.txt")"
( F="$SUT"; eval "$(sed -n '/^pub_pull() {/,/^}/p' "$F")"; REQDIR="$TMP/pp/rq"; run="$TMP/pp/run"; mkdir -p "$REQDIR" "$run/pub-before"
  printf 'old\n' > "$run/pub-before/a.txt"; printf 'new\n' > "$REQDIR/a.txt"; OWN="a.txt"
  cp() { command cp "$@"; [ "$3" = "$run/quarantine/a.txt" ] && exit 143; return 0; }; pub_pull a.txt quarantine ) >/dev/null 2>&1
check "격리 도중 끊겨도 원본 자리가 비지 않음" new "$(cat "$TMP/pp/rq/a.txt" 2>/dev/null)"
( F="$SUT"; eval "$(sed -n '/^pub_pull() {/,/^}/p' "$F")"; REQDIR="$TMP/pf/rq"; run="$TMP/pf/run"; mkdir -p "$REQDIR" "$run/pub-before"
  printf 'old\n' > "$run/pub-before/a.txt"; for f in a b c d; do printf 'pii\n' > "$REQDIR/$f.txt"; done; printf 'old\n' > "$run/pub-before/d.txt"; OWN="a.txt b.txt c.txt d.txt"
  cp() { case "$3" in "$run"/quarantine/*) return 1 ;; "$REQDIR/d.txt") return 1 ;; esac; command cp "$@"; }
  mv() { [ "$2" = "$run/quarantine/c.txt" ] && return 1; command mv "$@"; }
  pub_pull a.txt quarantine; echo "a=$?"; pub_pull b.txt quarantine; echo "b=$?"; pub_pull c.txt quarantine; echo "c=$?"; pub_pull d.txt quarantine; echo "d=$?"; echo "OWN=$OWN" ) > "$TMP/pf.txt" 2>&1
check "보관 실패 — 이전본 덮어씀 2 · mv 0 · 못 치움 1(둘)" "a=2 b=0 c=1 d=1 OWN=c.txt d.txt" "$(grep -E '^(a|b|c|d|OWN)=' "$TMP/pf.txt" | tr '\n' ' ' | sed 's/ $//')"
check "보관 실패 — 자리 상태" "old gone pii pii pii" "$(cat "$TMP/pf/rq/a.txt") $([ -e "$TMP/pf/rq/b.txt" ] && echo left || echo gone) $(cat "$TMP/pf/run/quarantine/b.txt") $(cat "$TMP/pf/rq/c.txt") $(cat "$TMP/pf/rq/d.txt")"
( F="$SUT"; eval "$(sed -n '/^SECRET_PATTERN_RE=/p; /^pub_secret() {/,/^}/p; /^pub_content() {/,/^}/p; /^ref_paths()/p; /^req_names()/p; /^cite_paths()/p; /^snap_req()/p; /^pub_pull() {/,/^}/p; /^pub_own() {/,/^}/p; /^pub_fixed()/p; /^pub_withdraw() {/,/^}/p' "$F")"
  REQDIR="$TMP/fw/rq"; run="$TMP/fw/run"; mkdir -p "$REQDIR/ref" "$run/pub-before"; printf 'a\n' > "$REQDIR/ref/req1-a.txt"
  PUB_BEFORE=$(snap_req); PUBLISH=claude_x.txt; PUB_ARMED=1; PUB_KEEP=""; PUB_TOLD=""; PUB_GATED=""; PUB_STORED=""
  printf 'password = hunter2secret\n' > "$REQDIR/ref/req1-a.txt"; printf '근거 ref/req1-a.txt md5 x\n' > "$REQDIR/claude_x.txt"
  cp() { case "$3" in "$run"/quarantine/*) return 1 ;; esac; command cp "$@"; }; mv() { case "$2" in "$run"/quarantine/*) return 1 ;; esac; command mv "$@"; }
  pub_withdraw ) > "$TMP/fw.txt" 2>&1
check "격리 실패면 격리했다 · 격리분 알림 없음" "0 0 1" "$(grep -c '격리했다' "$TMP/fw.txt") $(grep -c '격리분' "$TMP/fw.txt") $(grep -c '그 자리에 남았다' "$TMP/fw.txt")"
check "보관 실패 — WARN 버림 1 · 남음 2" "1 2" "$(grep -c '버렸다' "$TMP/pf/run/WARN.md") $(grep -c '그 자리에 남았다' "$TMP/pf/run/WARN.md")"
( F="$SUT"; eval "$(sed -n '/^SECRET_PATTERN_RE=/p; /^pub_secret() {/,/^}/p; /^pub_content() {/,/^}/p; /^ref_paths()/p; /^req_names()/p; /^cite_paths()/p; /^snap_req()/p; /^pub_pull() {/,/^}/p; /^pub_own() {/,/^}/p; /^pub_fixed()/p; /^pub_withdraw() {/,/^}/p' "$F")"
  REQDIR="$TMP/wq/rq"; run="$TMP/wq/run"; mkdir -p "$REQDIR/ref" "$run/pub-before" "$run/quarantine"
  PUB_BEFORE=$(snap_req); PUBLISH=claude_x.txt; PUB_ARMED=1; PUB_KEEP=""; PUB_TOLD=""; PUB_GATED=""
  printf 'x@example.com\n' > "$REQDIR/claude_x.txt"; pub_withdraw ) > "$TMP/wq.txt" 2>&1
check "회수에서도 비밀값 판은 격리 · 빈 폴더는 안 알림" "yes 0 1" "$([ -f "$TMP/wq/run/quarantine/claude_x.txt" ] && echo yes) $(grep -c '회수했다' "$TMP/wq.txt") $(grep -c '격리분' "$TMP/wq.txt")"
check "EXIT 회수는 신호 무시" 1 "$(grep -c "^trap 'trap \"\" TERM INT HUP; run_reap; pub_withdraw" "$SUT")"
check "게이트 검사 도중 신호 — 비밀값 든 기존 사본 격리" yes "$([ -f "$TMP/gs/run/quarantine/ref/req1-a.txt" ] && [ ! -e "$TMP/gs/rq/ref/req1-a.txt" ] && echo yes)"
mreset; req m_case "$MH"; check "대소문자 다른 인용(REF/) → 없는 사본 4" 4 "$(T m_case)"; check "m_case 사유" yes "$(has '근거 사본 없음: ref/req9-none.txt' "$TMP/out-m_case.txt")"
mreset; req m_noeol "$MH"; check "끝 개행 없는 md5 없는 인용 → 4" 4 "$(T m_noeol)"
mreset; printf '옛 인용 req1-a.txt (md5 없음)\r\n' > "$RQ/claude_iss1_nov24.txt"; req m_nscr "$MH"
check "CRLF 요청서 이어 쓰기 · 옛 줄 md5 없음 → 0" 0 "$(T m_nscr)"; bash "$SUT" discard --yes > /dev/null 2>&1
mreset; req m_bs "$MH"; check "백슬래시 경로도 인용 → 없는 사본 4" 4 "$(T m_bs)"; check "m_bs 사유" yes "$(has '근거 사본 없음: ref/req9-none.txt' "$TMP/out-m_bs.txt")"
mreset; printf '옛 인용 req1-a.txt (md5 없음)\n' > "$RQ/claude_iss1_nov24.txt"; req m_ns "$MH"
check "네임스페이스 백슬래시 · 옛 줄 md5 없는 인용 → 0" 0 "$(T m_ns)"; bash "$SUT" discard --yes > /dev/null 2>&1
mreset; req m_md5two "$MH"; check "md5 2개 중 하나 맞음 → 0" 0 "$(T m_md5two)"; bash "$SUT" discard --yes > /dev/null 2>&1
mreset; req m_md5three "$MH"; check "md5 3개 → 4" 4 "$(T m_md5three)"
mreset; req m_reffix "$MH"; check "이미 있던 근거 사본 수정 → 4" 4 "$(T m_reffix)"
check "m_reffix 사유" yes "$(has '이미 있던 근거 사본을 고쳤다' "$TMP/out-m_reffix.txt")"; check "m_reffix 알림 1회" 1 "$(grep -c '고친 판이 남아 있다' "$TMP/out-m_reffix.txt")"; check "m_reffix 는 격리 문구 없음" no "$(has '격리:' "$TMP/out-m_reffix.txt")"
check "고친 기존 사본은 그 자리(지우지 않음)" b "$(cat "$RQ/ref/req1-a.txt")"; check "m_reffix 요청서 회수" yes "$(inw claude_iss1_nov24.txt)"
printf 'a\n' > "$RQ/ref/req1-a.txt"
mreset; rm -f "$TMP/sleep.pid"; req m_sleep "$MH"
FAKE_ACT=m_sleep FAKE_SLEEP_PID="$TMP/sleep.pid" bash "$SUT" run "$TMP/req-m_sleep.md" > "$TMP/out-m_sleep.txt" 2>&1 & sp=$!
for i in $(seq 1 60); do [ -s "$TMP/sleep.pid" ] && break; sleep 0.5; done
kill -TERM "$sp"; wait "$sp"; check "모델 실행 중 TERM → 143" 143 $?
check "TERM 뒤 발행분(PII 판) 격리" yes "$(inq claude_iss1_nov24.txt)"
sleep 1; check "TERM 뒤 모델 자식 없음" no "$(kill -0 "$(cat "$TMP/sleep.pid" 2>/dev/null)" 2>/dev/null && echo yes || echo no)"
check "TERM 뒤 STATE" "signal 143" "$(cat "$(lastrun)/STATE")"
mreset; : > "$TMP/sleep.pid"; req m_sleepok "$MH"; check "시간 상한 → 5" 5 "$(THINK_ONESHOT_TIMEOUT_MIN=0.1 FAKE_SLEEP_PID="$TMP/sleep.pid" T m_sleepok)"
check "시간 상한 뒤 발행분 회수" yes "$(inw claude_iss1_nov24.txt)"
sleep 1; check "시간 상한 뒤 MSYS 자손 없음(lib 트리 회수)" no "$(kill -0 "$(cat "$TMP/sleep.pid" 2>/dev/null)" 2>/dev/null && echo yes || echo no)"
check "TERM 뒤 레인 잠금 해제" no "$([ -d "$TMP/state/.lock" ] && echo yes || echo no)"; check "TERM 뒤 깨끗" 0 "$(dirty)"
printf 'a\n' > "$RQ/ref/req1-a.txt"
mreset; : > "$TMP/sleep.pid"; req m_sleepfix "$MH"
FAKE_ACT=m_sleepfix FAKE_SLEEP_PID="$TMP/sleep.pid" bash "$SUT" run "$TMP/req-m_sleepfix.md" > "$TMP/out-m_sleepfix.txt" 2>&1 & sp=$!
for i in $(seq 1 60); do [ -s "$TMP/sleep.pid" ] && break; sleep 0.5; done
kill -TERM "$sp"; wait "$sp"; check "기존 사본 수정 중 TERM → 143" 143 $?
check "TERM 경로도 기존 사본 수정 알림" yes "$(has '고친 판이 남아 있다' "$TMP/out-m_sleepfix.txt")"; check "TERM 경로 고친 사본은 그 자리" c "$(cat "$RQ/ref/req1-a.txt")"
printf 'a\n' > "$RQ/ref/req1-a.txt"
printf '#!/bin/bash\n[ -e "${FAKE_SLOW_MARK:-/nonexistent}" ] && sleep 6\nexec /usr/bin/md5sum "$@"\n' > "$TMP/bin/md5sum"; chmod +x "$TMP/bin/md5sum"
mreset; req m_slowgate "$MH"; rm -f "$TMP/slow.mark" "$TMP/gp.pid"
( set -m; FAKE_ACT=m_slowgate FAKE_SLOW_MARK="$TMP/slow.mark" bash "$SUT" run "$TMP/req-m_slowgate.md" > "$TMP/out-m_slowgate.txt" 2>&1 & echo $! > "$TMP/gp.pid"; wait ) & gw=$!
for i in $(seq 1 60); do [ -e "$TMP/slow.mark" ] && break; sleep 0.5; done; sleep 1.5
kill -TERM -- -"$(cat "$TMP/gp.pid")" 2>/dev/null; wait "$gw"
check "그룹 TERM(게이트 검사 중) → 요청서 남지 않음" no "$([ -e "$RQ/claude_iss1_nov24.txt" ] && echo yes || echo no)"
check "그룹 TERM(게이트 검사 중) → 비밀값 사본 남지 않음" no "$([ -e "$RQ/ref/new.txt" ] && echo yes || echo no)"
check "그룹 TERM 뒤 레인 잠금 해제" no "$([ -d "$TMP/state/.lock" ] && echo yes || echo no)"; check "그룹 TERM 뒤 깨끗" 0 "$(dirty)"
rm -f "$TMP/slow.mark" "$TMP/bin/md5sum"
req m_bad "MODE: measure\nMEASURE_DIR: $TMP/elsewhere"; check "MEASURE_DIR 범위 밖 → 1" 1 "$(T m_bad)"
( eval "$(grep -m1 '^PUB_RE=' "$SUT")"; for n in claude_iss1360_nov25.txt claude_iss1360s1_nov25.txt claude_iss1339s12_nov24.txt claude_iss1s_nov24.txt claude_iss1s0_nov24.txt claude_iss1S1_nov24.txt claude_iss1s1s2_nov24.txt claude_iss1_s1_nov24.txt; do [[ "$n" =~ $PUB_RE ]] && printf 1 || printf 0; done ) > "$TMP/pubre.txt"
check "PUBLISH 이름 — 보완판 s<N> 허용 · 그 밖 꼴 거부" 11100000 "$(cat "$TMP/pubre.txt")"
( eval "$(grep -m1 '^PUB_FEAT_RE=' "$SUT")"; for n in claude_feat00304_nov17.txt claude_feat0030203_nov12.txt claude_feat00305s2_nov25.txt claude_feat_nov12.txt claude_feat00106_run2_nov11.txt claude_feat00106d9_nov12.txt claude_iss1_nov24.txt; do [[ "$n" =~ $PUB_FEAT_RE ]] && printf 1 || printf 0; done ) > "$TMP/pubfeat.txt"
check "FEAT PUBLISH 이름 — feat<N>[s<보완>] 만" 1110000 "$(cat "$TMP/pubfeat.txt")"
req p_feat "MODE: measure\nMEASURE_DIR: $MD\nPUBLISH: claude_feat00305_nov25.txt"; check "KIND 없는 feat 이름 → 1" 1 "$(T p_feat)"
check "p_feat 사유" yes "$(has 'feat 이름은 KIND: FEAT' "$TMP/out-p_feat.txt")"
req p_doc "PUBLISH: claude_iss1_nov24.txt"; check "doc 모드 PUBLISH → 1" 1 "$(T p_doc)"

echo "== discard =="
req record; T record >/dev/null; check "discard 전 1" 1 "$(ahead)"
bash "$SUT" discard > /dev/null 2>&1; check "--yes 없으면 거부" 1 $?
bash "$SUT" discard --yes > /dev/null 2>&1; check "discard exit" 0 $?
check "discard 뒤 0" 0 "$(ahead)"; check "패치 보존" yes "$(ls "$(lastrun)/discarded/"*.patch >/dev/null 2>&1 && echo yes)"

echo "== autocrlf + CRLF 로 쓰는 iss-list → settle 재생성 비교 (실 athena 와 같은 줄바꿈) =="
git -C "$R" config core.autocrlf true; export FAKE_NL=$'\r\n'
req regR "TARGETS: ISS-60\nNEW_ISS: 1"; check "CRLF 등재 → 0" 0 "$(T regR)"
printf '# ISS-70\r\n' > "$R/docs/wbs/issue/pending/2026-11-24-ISS-70-c.md"; printf 'ISS-70\tCall\r\n' >> "$R/docs/wbs/tools/iss-domain-map.tsv"
( cd "$R" && python docs/wbs/tools/iss-list.py >/dev/null ); git -C "$R" add -A; git -C "$R" commit -qm "다른 등재(CRLF)"
bash "$SUT" settle > "$TMP/s-crlf.txt" 2>&1; rc=$?
check "CRLF 재생성 settle → 0" 0 "$rc"; [ "$rc" = 0 ] || sed 's/^/      /' "$TMP/s-crlf.txt"
unset FAKE_NL; git -C "$R" config core.autocrlf false

echo "== restore — 커밋 안 한 run 의 회수본을 요청서 폴더로 (결정 9-H H-3)"
RS="$THINK_ONESHOT_STATE/20990101-000000-L1-rs"
rs_mk() { # $1 = STATE · $2 = 인용 md5(빈 값 = 실제 값)
  rm -rf "$RS" "$RQ/claude_rs.txt" "$RQ/ref/rs9-a.txt"; mkdir -p "$RS/withdrawn/ref" "$RS/pub-before" "$RS/quarantine" "$RQ/ref"
  printf '%s\n' "$1" > "$RS/STATE"
  printf 'rs 사본\n' > "$RS/withdrawn/ref/rs9-a.txt"; printf 'pw 사본\n' > "$RS/quarantine/q.txt"
  local m="${2:-$(md5sum "$RS/withdrawn/ref/rs9-a.txt" | cut -c1-32)}"
  printf '# 요청 rs\n' > "$RS/pub-before/claude_rs.txt"; cp "$RS/pub-before/claude_rs.txt" "$RQ/claude_rs.txt"
  printf '# 요청 rs\n근거 ref/rs9-a.txt md5 %s\n' "$m" > "$RS/withdrawn/claude_rs.txt"
}
rs_run() { bash "$SUT" restore "$@" > "$TMP/rs-out.txt" 2>&1; echo $?; }
rs_mk 'rejected: 커밋 메시지: 형식'
check "restore — 반려 run 복원 → 0" 0 "$(rs_run "$RS")"
check "restore — 요청서 · 사본이 회수본 그대로 · 격리분은 안 씀 · 기록" "yes yes no yes" \
  "$(cmp -s "$RS/withdrawn/claude_rs.txt" "$RQ/claude_rs.txt" && echo yes) $(cmp -s "$RS/withdrawn/ref/rs9-a.txt" "$RQ/ref/rs9-a.txt" && echo yes) $([ -e "$RQ/q.txt" ] && echo yes || echo no) $([ -s "$RS/restored.log" ] && echo yes)"
check "restore — 다시 부르면 같아서 건너뜀 → 0 · 씀 0개" "0 1" "$(rs_run "$RS") $(grep -c '씀 0개 · 같아서 건너뜀 2개' "$TMP/rs-out.txt")"
rs_mk 'returned'; printf '# 누가 고침\n' > "$RQ/claude_rs.txt"
check "restore — 회수 뒤 바뀐 자리면 하나도 안 씀 → 9" "9 no 고침" "$(rs_run "$RS") $([ -e "$RQ/ref/rs9-a.txt" ] && echo yes || echo no) $(grep -o '고침' "$RQ/claude_rs.txt")"
rs_mk 'measure-mismatch' 00000000000000000000000000000000
check "restore — 재검사(md5 불일치)에 걸리면 쓴 것을 되돌림 → 4" "4 1 no yes" \
  "$(rs_run "$RS") $(grep -c 'md5 불일치' "$TMP/rs-out.txt") $([ -e "$RQ/ref/rs9-a.txt" ] && echo yes || echo no) $(cmp -s "$RS/pub-before/claude_rs.txt" "$RQ/claude_rs.txt" && echo yes)"
rs_mk 'rejected: x'; printf 'password = hunter2secret\n' > "$RS/withdrawn/ref/rs9-a.txt"
sed -i "s/md5 .*/md5 $(md5sum "$RS/withdrawn/ref/rs9-a.txt" | cut -c1-32)/" "$RS/withdrawn/claude_rs.txt"
check "restore — 사본 비밀값이면 되돌림 → 4" "4 no" "$(rs_run "$RS") $([ -e "$RQ/ref/rs9-a.txt" ] && echo yes || echo no)"
for st in 'running (레인 1)' 'committed abc (레인 1)' 'settle-ready abc' discarded; do
  rs_mk "$st"; check "restore — STATE '$st' 는 거부 → 1 · 안 씀" "1 no" "$(rs_run "$RS") $([ -e "$RQ/ref/rs9-a.txt" ] && echo yes || echo no)"
done
rs_mk 'rejected: x'; mkdir -p "$TMP/fake-2099"; cp -r "$RS/." "$TMP/fake-2099/"
check "restore — STATE 밖 폴더는 거부 → 1" 1 "$(rs_run "$TMP/fake-2099")"
check "restore — 인자 없음 → 1" 1 "$(rs_run)"
RB="$THINK_ONESHOT_STATE/20990101-000001-L2-busy"; mkdir -p "$RB"; printf 'running (레인 2)\n' > "$RB/STATE"
printf 'MODE: measure\nPUBLISH: claude_rs.txt\n\n본문\n' > "$RB/request.md"
check "restore — 실행 중 run 이 같은 PUBLISH 면 안 씀 → 9" "9 no" "$(rs_run "$RS") $([ -e "$RQ/ref/rs9-a.txt" ] && echo yes || echo no)"
printf 'done\n' > "$RB/STATE"
check "restore — 그 run 이 끝나면 복원 → 0" 0 "$(rs_run "$RS")"
rm -rf "$RS" "$RB" "$TMP/fake-2099" "$RQ/claude_rs.txt" "$RQ/ref/rs9-a.txt"

git -C "$R" worktree remove --force "$W" 2>/dev/null; git -C "$R" worktree remove --force "$W-2" 2>/dev/null
echo "== 결과: PASS $pass / FAIL $fail"
[ "$fail" = 0 ]
