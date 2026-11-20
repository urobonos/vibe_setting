---
description: 분리 개발↔리뷰 루프를 **스텝 1개 = 프로세스 1개**로 돌린다 — 개발자·리뷰어·adversary 가 각각 독립 `claude -p` 로 뜨고 끝나면 사라지며, 상태는 오직 결과문서로 넘어간다. 메인 세션은 `RESULT.md` 하나만 흡수한다. 루프 계약은 `/taskflow:code` 를 그대로 상속한다. 짝 = `/taskflow:code`(메인 세션 내 실행) · `/taskflow:tick`(문서 기반 무인)
allowed-tools: Bash, Read, Glob, Grep, Skill
argument-hint: "{구현 요청} — 필수. 오래 걸리므로 run_in_background 로 띄운다"
---

`~/.claude/custom-plugin/taskflow/bin/code-loop.sh` 의 thin wrapper. **로직 재구현 0 — 인자를 그대로 넘긴다.**

```bash
bash ~/.claude/custom-plugin/taskflow/bin/code-loop.sh "$@"
```

**`run_in_background: true` 로 띄운다.** 루프 1회가 스텝 7개 이상(1라운드 클린 기준)이라 Bash 도구 타임아웃(10분)을 넘긴다. 완료되면 하니스가 알려주고, 그때 `RESULT.md` 만 읽는다 — 중간에 폴링하지 않는다. 폴링하면 메인 컨텍스트를 아끼려고 만든 커맨드가 메인 컨텍스트를 쓴다.

인자가 없으면 러너가 usage 를 낸다. 진행 중인 run 조회는 `bash ~/.claude/custom-plugin/taskflow/bin/code-loop.sh status`, 미완주분 재개는 `--resume {run}`.

### 진행 상황을 눈으로 보려면

러너는 시작하자마자 **로그 경로를 첫 줄에 낸다.** 백그라운드로 띄우면 stdout 이 호출한 쪽으로 가버려 터미널에는 아무것도 안 뜨므로, 그때 창구는 이 파일 하나다.

```bash
tail -f ~/.claude/state/code-loop/{run}/run.log
```

`{run}` 은 `code-loop.sh status` 가 알려준다. 로그에는 라운드 전이(`=== dev-loop 라운드 2/5`), 스텝 시작(`--- [rev-02-design] model=sonnet try=1`), 판정(`=== 라운드 2 판정: CLEAN`)이 시간과 함께 남는다.

**세션이 Monitor 로 지켜볼 때는 `tail -F` 를 직접 짜지 말고 `bash ~/.claude/custom-plugin/taskflow/bin/code-loop-watch.sh {run}... [-- 패턴]` 만 건다.** 맨 `tail -F` 는 Monitor 가 끝나도 고아로 남는다 — 이 스크립트는 run 마다 `--pid=<러너>` 를 붙여 러너와 함께 끝난다.

**루프는 로그 파일에만 쓰고 stdout 은 미러링이다.** 그래서 터미널을 닫거나 출력을 `head` 로 잘라도 루프는 끝까지 간다 — 수십 분짜리 작업이 파이프가 끊겼다고 조용히 죽으면 안 된다.

---

**이 커맨드는 `/taskflow:code` 를 재정의하지 않는다.** 1단계 범위 확인 · 크기 게이트 · 루프 종료 조건 · 반박 판정 · BASELINE 교차 확인 · 적대적 검증 게이트 · 캡(정규 5 · 게이트 2) 전부 `custom-plugin/taskflow/references/review-contract.md` §"루프 계약" 이 SSOT 다 (흐름 = `code.md`). **여기 소관은 그 루프를 어디서 도느냐 하나뿐이다.**

## 어떻게 도는가

```
메인 세션
  └ bash ~/.claude/custom-plugin/taskflow/bin/code-loop.sh "{요청}"      ← run_in_background 로 띄운다
       │
       ├ claude -p [spec]        opus:medium  → 00-spec.md (+ GATE 줄)
       │
       ├ dev-loop  (라운드당 프로세스 4개, 캡 5)
       │    claude -p [dev]            opus    → dev-NN.md
       │    └ 셸 독립 재검증 (LLM 프로세스 아님, verify_gate)
       │         기계검사·BASELINE 재실행 — 불일치면 [dev] 재보고 2회까지, 재보고 후 매번 재확인
       │    claude -p [rev-correctness] opus   ┐ 병렬
       │    claude -p [rev-design]      opus   ┘
       │    └ 셸 독립 재검증 (verify_rev_gate) — 인용 테스트 수치 재실행,
       │         불일치 역할만 개별 재검토 2회까지, 재검토 후 매번 재확인
       │         (재실행 요약을 못 읽으면 재검토 없이 판정 보류 → HOLD.md · RESULT 배너)
       │    셸 합본 (반박·양식 이탈 없음)         → rev-NN.md (+ VERDICT 줄)
       │    └ 아니면 claude -p [merge] sonnet → rev-NN.md
       │    └ 셸이 VERDICT 만 읽고 분기
       │
       ├ adv-loop  (캡 2 — CODE_LOOP_ADV_CAP, 0 = 무제한)
       │    claude -p [adversary]      opus    → adv-MM.md (+ VERDICT 줄)
       │    BROKEN → dev 재진입(정규 캡 계상) → 리뷰 1라운드
       │
       └ claude -p [result]            sonnet  → RESULT.md  ← 메인은 이것만 읽는다
```

**dev·rev·adv 등급(모델·effort)은 러너가 run 마다 정한다** (`CODE_LOOP_TIER=auto`, 기본).

- effort 는 medium 이 하한이자 시작값이다(전 역할). 위로는 승격으로만 오른다(sonnet ≤ high · opus ≤ xhigh, low·max 미사용).
- 시작 모델 = max(기계 최소치, spec 의 `TIER:` 줄). spec 제목·`SCOPE_FILES` 에 위험 영역(migration·sql·auth·결제·coin·PII·보안·세션·쿠키·권한)이 보이면 opus, 아니면 sonnet. 판정 줄이 없으면 opus. adv 는 opus. 모두 medium 으로 시작.
- 승격(올라가기만) = 리뷰 3라운드째 또는 adv 1회 깸 → dev·rev opus:high / adv 2회 이상 깸 → dev·rev·adv opus:xhigh.
- 이력 = `{run}/TIER.md` → RESULT.md 라운드 로그.
- 사람 지정이 이긴다 — `CODE_LOOP_MODEL_{DEV,REV,ADV}` · `CODE_LOOP_EFFORT_{DEV,REV,ADV}` 로 지정한 역할은 자동 결정·승격 모두 건너뛴다. `CODE_LOOP_TIER=off` 면 에이전트 정의 frontmatter `model:` 고정(effort 미지정).

**각 `claude -p` 의 프롬프트 = 에이전트 정의 전문 + 작업 지시다.** Agent 도구로 spawn 하는 것이 아니라 **프로세스 자체가 그 역할을 수행한다.** 그래서 정의 파일(`agents/*.md`)이 그대로 계약으로 작동하고, 모델은 정의 frontmatter 와 일치시킨다.

## 왜 스텝마다 프로세스인가 — 실측

2026-09-16, tick/code 세션 40개에서 **메인 컨텍스트를 키우는 출처**를 쟀다.

| 출처 | 호출 | ≈토큰 | 비중 |
|------|------|-------|------|
| 본체 Bash | 7,449 | 2,091,609 | **73%** |
| 본체 Read | 458 | 498,196 | 17% |
| subagent 반환 전부 | 588 | 236,832 | 7.6% |

**subagent 반환은 이미 1,121자 안팎으로 절단돼 들어온다** (step-developer 1,132 · reviewer 1,121 · adversary 1,121 — 균일한 것이 절단의 증거다). 즉 루프가 메인을 키우는 경로는 subagent 가 아니라 **본체가 직접 돌리는 도구 호출**이고, 그건 프로세스를 끊는 것 말고 줄일 방법이 없다.

비용 환산도 같은 방향이다. 같은 40세션에서 opus cache_read 가 전체 비용의 69.3%, sonnet subagent 전부가 1.5% 였다. **모델 티어를 내려서 얻을 것이 1% 미만인 반면, 컨텍스트 누적을 끊으면 세션 길이별 실측으로 턴당 0.271달러 → 0.109달러 다.**

> 달러 기호를 안 쓰는 이유: 하니스는 커맨드 본문의 달러-숫자 표기를 위치 인자로 치환한다. 금액을 그렇게 쓰면 사용자가 넘긴 인자가 그 자리에 박혀 문서가 깨진다 (2026-09-16 실측 — `/taskflow:code-loop 파이썬으로 hello world` 실행 시 `파이썬으로.271` 로 주입됐다). 본문에 달러 기호 뒤 숫자를 쓰지 않는다. 인자 전달용 표기는 예외다 — 위 실행 블록의 그것은 치환돼야 맞다.

### 왜 루프 전체를 headless 1개로 빼는 것으로는 부족한가

그렇게 하면 **누적이 메인에서 러너로 옮겨갈 뿐이다.** 러너가 5라운드를 warm 하게 들고 있으면 그 러너가 두 번째 장기 세션이 된다 — 실측에서 44% 를 쓴 세션이 11일간 안 끊은 대화형 세션이었던 것과 같은 모양이다.

그래서 라운드가 아니라 **스텝**을 프로세스 경계로 삼는다. **대가는 스텝마다 내는 `cache_write` 다 (read 의 20배 단가). 그래서 스텝 수를 늘리지 않는다** — 라운드당 4개가 상한이고, 여기에 스텝을 더 쪼개면 절감이 상쇄된다.

## 결과문서 규약

경로 = `~/.claude/state/code-loop/{run}/` (`{run}` = `{타임스탬프}-{slug}`). **산출물이 아니라 루프 상태이므로 `docs/` 에 두지 않는다** — 레포에도, `docs/{product}/` 에도 남기지 않는다.

| 파일 | 쓰는 쪽 | 내용 |
|------|---------|------|
| `00-spec.md` | spec 스텝 | 요청 · 성공 기준 · 테스트 범위 · 비목표 · 커밋 type·scope · worktree 절대경로(+ 기계 판독용 `WORKTREE:` 줄) · 성공 기준 개수 `CRITERIA:` 줄 · (형식 변경 시) 파급면·결함면 + `GATE:` 줄 |
| `dev-NN.md` | 개발자 | `FILES` / `TESTS` / `NOTES` / `BASELINE`(전·후) / `CRITERIA`(기준별 증거) / **`WHY`** |
| `.lock/pid` | 러너 | 루프 프로세스 PID. 살아 있으면 같은 run 의 재기동을 거부, 종료 시 제거 |
| `rev-NN-{correctness,design}.md` | 리뷰어 2인 | 각자의 판정 |
| `rev-NN.md` | 셸 합본 또는 merge 스텝 | 합본 + 반박 판정 결과 + `VERDICT:` 줄 |
| `adv-MM.md` | adversary | 재현 또는 시도 나열 + `VERDICT:` 줄 |
| `RESULT.md` | result 스텝 | 메인 반환용 — 변경 요약 · 라운드 로그 · 잔여 핸드오프 |

### VERDICT 계약 — 셸이 읽는 유일한 줄

판단은 모델이 하고 **분기는 셸이 한다.** 그 경계가 파일 마지막의 한 줄이다.

| 파일 | 허용 값 |
|------|---------|
| `00-spec.md` | `GATE: OK` · `GATE: TOO-LARGE` |
| `rev-NN.md` | `VERDICT: CLEAN` · `VERDICT: FINDINGS C=n H=n M=n` |
| `adv-MM.md` | `VERDICT: UPHELD` · `VERDICT: BROKEN` · `VERDICT: BROKEN-UNDECIDED` |

**줄이 없으면 루프를 중단한다 (fail-closed).** 셸은 "지적이 없다" 와 "판정을 못 받았다" 를 구분할 수 없고, 후자를 클린으로 읽으면 무검증 변경이 통과한다. `BROKEN-UNDECIDED` 만 예외로 회차·캡에 넣지 않고 같은 회차로 재스폰한다 — 코드 문제가 아니라 입력 조립 문제이기 때문이다 (code.md 의 `BROKEN: 판정 불가` 와 같은 처리). 재스폰은 별도 카운터로 3회까지, 넘으면 게이트를 닫는다.

**GATE 줄은 표기 변형을 인정한다.** spec 스텝이 `## GATE: OK` · `**GATE: OK**` 처럼 마크다운으로 쓰는 일이 실재한다(2026-09-17 실측 spec 25건 중 2건). 줄 전체가 판정 줄이면 앞의 `#`·`>`·`*`·공백과 값 뒤의 `*`·공백은 허용하고, 본문 중간의 언급(`- 이전엔 GATE: OK 였다`)은 판정으로 읽지 않는다. 러너(크기 게이트 분기)와 `gate-enforce.sh`(plan-before 게이트)가 **같은 함수**로 읽는다 — SSOT = `custom-plugin/taskflow/hooks/lib/code-loop-gate.sh`. 둘이 따로 패턴을 들고 있다가 hook 은 헤더형 OK 를 못 읽어 개발자가 5라운드 내내 코드를 못 썼고, 러너는 헤더형 TOO-LARGE 와 판정 줄 없음을 진행으로 읽었다.

### WHY 누적 — warm 유지를 대신하는 자리

`step-developer.md` 는 warm 유지를 의도로 명시한다 — *"앞 라운드에 무엇을 왜 했는지 기억하고 있어야 한다"*. 여기선 프로세스를 끊으므로 **그 기억을 문서가 진다.**

개발자는 `dev-NN.md` 에 `WHY` 를 반드시 남긴다: 무엇을 왜 그렇게 했는지, **남겨둔 선택지와 그 이유**, 반박(`REBUTTED`)이면 근거 3종(도달 불가 / 상위 처리 / 비목표 매칭) 중 무엇인지. 근거가 대화에 없으므로 **문서에 없으면 존재하지 않는 것과 같다.**

다음 라운드 개발자 입력에는 **`dev-*.md` 의 `WHY` 섹션만** 넣는다. 전문을 넣으면 프로세스를 끊은 값이 사라진다.

## dev-loop

```
NN = 1 .. 5
1. dev        fresh   입력 = 00-spec.md + rev-{NN-1}.md + dev-*.md 의 WHY
                      → dev-NN.md (FILES/TESTS/NOTES/BASELINE/WHY)
2. 리뷰어 2인  fresh 병렬  입력 = 00-spec.md + dev-NN.md + diff + rev-*.md 이력
                      → rev-NN-correctness.md · rev-NN-design.md
3. merge      셸 → 반박·양식 이탈 시 fresh LLM   합본 + REBUTTED 근거 3종 확인 + BASELINE 전·후 동일성 확인
                      → rev-NN.md + VERDICT
4. CLEAN → 셸 회귀 게이트(REGRESSION 줄 있을 때) → green 이면 adv-loop / FINDINGS·회귀 red → NN+1 / 캡 소진 → adv 안 돈다 (깰 것이 없다)
```

**셸 회귀 게이트 — 전체 회귀는 dev 자기신고가 아니라 셸 실측이다.** spec 의 `REGRESSION: {phpunit·pytest 명령}` 줄을 리뷰 CLEAN 뒤·adv 앞에 셸이 worktree 에서 분할 없이 1회 돌린다(명령당 `CODE_LOOP_REGRESSION_TIMEOUT_MIN`, 기본 60분). dev 의 Bash 600s 상한에 걸려 전체 unit 이 분할·생략되고 그 자백이 재보고 왕복을 만들던 자리다(10-12 ISS-1074·1090·1088·1030). red 면 1회 재실행 — green 이면 flaky 로 `reg-NN.md` 에 적고 통과, 아니면 dev 재진입(정규 캡 계상, 직전 지적 = `reg-NN.md`). adv BROKEN 수정분도 리뷰 CLEAN 뒤 같은 게이트를 지나고, red 면 잔여로 닫는다. 동시 run 의 메모리 압박과 샌드박스 DB 공유 때문에 공통 잠금(`state/code-loop/.regression.lock`)으로 직렬화한다 — 구현은 `bin/lib/regression-lock.sh` 하나이고, 같은 샌드박스를 쓰는 THINK 측정 스크립트도 이 lib 를 source 해 `regression_lock "{설명}"` / `regression_unlock` 으로 같은 잠금을 잡는다. 기본 `regression_lock` 은 저우선이라 대기 중인 code-loop 게이트(`regression_lock_high`)에 양보한다(기아 방지 `REGRESSION_LOCK_LOW_MAX_WAIT`, 기본 1800초). `REGRESSION_RESULT: GREEN|RED` 줄이 남은 라운드는 `--resume` 때 다시 돌리지 않는다. **해석 불가는 BROKEN 으로 멈춘다(fail-closed)** — 접두가 phpunit·pytest 인데 셸이 해석하지 못한 줄이 하나라도 있거나 돌릴 명령이 0 개면, 아무것도 돌리지 않고 `REGRESSION_RESULT: BROKEN`(줄 원문·사유)과 `BLOCKED.md` 를 남긴 뒤 종료 코드 `77` 로 멈춘다. 00-spec 결함이라 dev 가 고칠 수 없다. 00-spec 을 고친 뒤 `--resume` 하면 그 게이트부터 다시 해석한다. 접두가 없는 줄(`OK (N tests…)` 같은 설명문)은 건너뛴다. 자리표시 `<run 디렉토리>` 는 셸이 이 run 의 디렉토리(`C:/…`)로 바꾸고, 큰따옴표 안의 `;&|<>` 는 글자로 본다(`--filter "A|B"`).

**MUTATION 줄 — spec 이 완성형으로 쓰면 dev 는 다시 쓰지 않는다.** 삭제는 `==>` 뒤를 비운다. `(삭제)` 같은 괄호 설명문은 실행 전에 해석 불가로 돌린다(리터럴 치환 → crash 왕복, ISS-1067).

3번이 `code.md` 가 "본체" 에 맡긴 일이다. **그 본체도 여기선 단발이다** — 판단은 하되 라운드를 들고 있지 않는다.

**정체 정지 — 캡이 무제한(0)이어도 같은 자리를 도는 run 은 끊는다.** FINDINGS 라운드에서 ① dev 코드 diff 0 이 2라운드 연속(`wt-NN.sha` 지문 비교, git worktree 일 때만) ② 같은 `FINDINGS C=.. H=.. M=..` 문자열이 4라운드 연속이면 dev-loop 를 멈추고 adv 없이 RESULT.md 맨 위에 `> [미수렴]` 배너를 올린다. 둘 다 파일에서 세므로 `--resume` 해도 같은 라운드에서 다시 멈춘다.

## adv-loop

```
MM = 1 .. 3   (CODE_LOOP_ADV_CAP, 0 = 무제한)
1. adversary  fresh(opus)  입력 = 00-spec.md + rev-*.md 전문 + dev-*.md + diff
                           → adv-MM.md + VERDICT
2. UPHELD           → 종료
   BROKEN           → MM = 캡이면 dev 재진입 없이 종료 (exit 4, "adv 캡 도달")
                      아니면 dev 재진입(정규 캡 계상) → 리뷰 1라운드
                      └ CLEAN    → MM+1
                      └ FINDINGS → 게이트를 닫고 잔여로 넘긴다 (정규 루프로 안 되돌린다)
   BROKEN-UNDECIDED → 입력 조립 오류. 회차·캡에 넣지 않고 재스폰 (별도 3회 상한)
```

**`BROKEN` 뒤 리뷰 1라운드는 뺄 수 없다.** adversary 는 깨는 역할이지 판정 역할이 아니라서, 그 수정분을 아무도 안 보면 무검증 변경이 클린을 달고 남는다. 이 라운드는 **정규 캡(5)에 계상한다** — 게이트 캡 2회가 정규 캡을 늘리는 통로가 되면 클린 직전에 라운드가 무한히 열린다.

**adv 캡(기본 2)은 이 러너의 값이다.** 캡 회차에서 `BROKEN` 이면 고치러 들어가지 않고 멈춘다 — 재진입하면 그 수정을 반증할 adv 회차가 없다. worktree 는 커밋 없이 그대로 두고, run.log 에 `=== adv 캡 도달 (2/2) — dev 재진입 없이 종료`, RESULT.md 첫 줄에 `> [미수렴] dev=… adv=BROKEN (adv 캡 도달 2/2)`, `code-loop.sh status` 에 `adv 캡 도달` 로 남고 종료 코드는 4 다.

그 리뷰가 `FINDINGS` 를 내면 **게이트를 닫고 잔여로 넘긴다. 정규 루프로 되돌리지 않는다** — 되돌리면 방금 말한 그 통로가 그대로 생긴다. dev-loop 와 이 재진입은 `review_round()` 하나를 공유하므로 두 경로의 판정 기준이 갈라지지 않는다.

**adversary 만 `opus` 고정이다.** 이 역할만 "리뷰어가 통과시킨 것을 깨는" 일이고, 못 깨면 루프가 거기서 끝나므로 마지막 방어선의 판단력은 내리지 않는다.

## 메인에 반환

러너는 `RESULT.md` 를 stdout 으로 내보낸다. **메인은 그것만 흡수한다 — 여기 없는 것은 메인에 존재하지 않는다.**

**CLEAN+UPHELD 로 끝나면 러너가 정착 전 점검을 `> [정착 전 점검]` 배너로 RESULT.md 맨 위에 올린다 — 표시만 하고 막지 않는다.** worktree `.env` 의 `database.default.hostname` 이 loopback 인지(값은 출력하지 않는다, `.env` 가 없으면 그렇다고 적는다) · `DocblockCitationTest`/`EnvParityTest` 가 레포에 있으면 `phpunit --filter` 결과 · worktree 변경에 `docs/wbs/issue/**` 가 있고 `docs/wbs/tools/iss-list.py` 가 있으면 `--check` 의 `[ERR]` 수.

**CLEAN+UPHELD 가 아니면 RESULT.md 첫 줄은 `> [미수렴] dev=… adv=…` 다** (정체 정지면 그 사유가 붙는다). 중단(return·한도·TERM)은 run.log 끝에 `code-loop 종료 (abort=rc)` 로 남는다.

종료 코드: `0` 완주(RESULT 있음 — `[미수렴]` 여부는 첫 줄로 본다) · `1` 실패·중단 · `2` 크기 게이트(TOO-LARGE) · `3` 반환(착수 불가) · `4` adv 캡 도달 · `75` 사용량 한도 · `77` 사람 판단 정지(`BLOCKED.md` 에 사유 — dev 권한 거부면 `--resume` 은 dev 부터, 회귀 BROKEN 이면 00-spec 을 고친 뒤 그 게이트부터) · `143` TERM.

`RESULT.md` 가 없으면 루프가 완주하지 못한 것이고, 러너가 그 사실과 `--resume` 안내를 낸다. **조용히 성공으로 보이게 하지 않는다** — 메인이 잘못된 판단을 하는 것이 미완주보다 나쁘다.

**머지·push 하지 않는다 (§3).** worktree 와 커밋만 남기고 정착은 사용자가 한다.

## 이슈 문서 — 러너는 읽기만 한다 (시작에 기록, 종료에 로그·동기화)

이슈 번호가 정해지고(아래 출처) 기준 레포(BASE_ROOT)에 그 이슈 문서가 있으면 러너가 경로를 run 에 기록한다. 로직은 `bin/code-loop-issue.sh` 하나다.

| 시점 | 문서가 pending · progress | resolved |
|---|---|---|
| **시작** — spec 보다 먼저 | 경로를 `ISSUE` 에 기록, **문서 무변경** | 기록 없음 |
| **종료** — 완료·미수렴·게이트·반환·중단 전부(EXIT trap) | run.log 에 판정·사유 + 시트 동기화 | — |

- **러너는 메인 트리를 쓰지 않는다** — 폴더 이동·`git mv`·frontmatter·이력 전부. 상태 전이(pending → progress → resolved)는 THINK 계열 커밋 소관이다. 러너가 남긴 staged rename 이 THINK 의 같은 경로 커밋 뒤 develop `merge --ff-only` 를 막았다 (ISS-1344·1345, 2026-11-18 HUB 요청 — 2026-10-12 의 "전이는 러너, 이력은 허브" 분담을 대체).
- 시트 동기화(`tools/scripts/wbs-sheet-sync.sh {레포}`)는 문서 → 시트 외부 쓰기라 허용한다. 실패해도 run 은 계속한다 — 다음 동기화가 문서 기준으로 덮는다.
- **번호 출처는 둘뿐이다 — 명시값 `CODE_LOOP_ISSUE=ISS-N`(`none` 이면 끔) > 요청서 파일명 `request/claude_req<N>…`.** 요청 본문의 `ISS-N` 은 쓰지 않는다 — 배정문 상용구의 남의 번호를 잡으면 남의 이슈로 로그·동기화를 남긴다. `claude_feat`·`claude_reqmig`·`claude_reqbundle` 요청은 기록하지 않고, 출처가 없으면 log 1줄만 남긴다. `--resume` 은 시작 기록을 다시 하지 않고(`ISSUE_STARTED`), 종료 로그·동기화는 끝날 때마다 한다.
- 이슈 상태 규약 SSOT 는 레포 `docs/wbs/issue/README.md` §1(폴더 + frontmatter 를 같이 바꾼다)이다.

## 재개

스텝 산출 파일이 이미 있으면 그 스텝을 건너뛴다. 중단된 run 은 `code-loop.sh --resume {run}` 으로 마지막 스텝 다음부터 이어진다 (`code-loop.sh status` 로 목록). **요청 원문은 `00-spec.md` 가 SSOT 다** — 재개할 때 요청을 다시 받지 않는다.

**사용량 한도(`hit your session|weekly|usage limit`)에 걸린 스텝은 재시도하지 않는다.** 러너는 `!!! LIMIT resets={해제 시각}` 을 남기고 그 스텝의 산출 파일을 지운 뒤 종료 코드 75 로 멈춘다 — 자동 대기는 없다. 해제 뒤 `--resume {run}` 으로 그 스텝부터 이어진다.

## 측정 — 이 커맨드를 계속 쓸 근거

`RESULT.md` 라운드 로그에 **dev 라운드 수 · adv 회차 · 각 VERDICT** 를 기록한다.

**개발자를 끊는 것이 이 커맨드의 유일한 실질 리스크다.** warm 유지보다 나쁘면 **라운드 수가 먼저 늘어난다** — 같은 지적이 재발하거나 반박 근거를 못 만들어서다. 비교 baseline = `/taskflow:code` 의 1라운드 클린율.

**라운드 수가 유의미하게 늘면 개발자만 warm 으로 되돌린다** (리뷰어·adversary 는 원래 cold 라 무관). 되돌릴 지점 = `custom-plugin/taskflow/bin/code-loop.sh` 의 dev 스텝 + 본 파일 §dev-loop.

## SSOT

| 조각 | SSOT |
|------|------|
| 루프 계약 전부 (1단계·크기 게이트·종료 조건·반박 판정·BASELINE·적대적 게이트·캡) | `custom-plugin/taskflow/references/review-contract.md` |
| 개발 Agent 계약 | `custom-plugin/taskflow/agents/step-developer.md` |
| 리뷰어 계약 2종 | `custom-plugin/taskflow/agents/reviewer-{correctness,design}.md` |
| 적대적 검증 계약 | `custom-plugin/taskflow/agents/adversary.md` |
| 리뷰어 합본 규약 | `custom-plugin/taskflow/references/review-contract.md` §"코드 축" |
| **러너 (스텝 오케스트레이션 · VERDICT 분기 · 캡 · 재개)** | **`~/.claude/custom-plugin/taskflow/bin/code-loop.sh`** |
| worktree 생성·정착 | `custom-plugin/git/commands/{create,merge}.md` |
| 이슈 문서 기록 · 시트 동기화 호출 | `~/.claude/custom-plugin/taskflow/bin/code-loop-issue.sh` |

## Changelog

> 변경 이력 = `custom-plugin/taskflow/CHANGELOG.md` §`commands/code-loop.md` (2026-09-28 분리 — 실행 시 로드 불요)
