# taskflow 플러그인 변경 이력

각 커맨드·에이전트 본문의 `## Changelog` 를 옮겨 모은 파일이다 (2026-09-28). 본문은 실행 때마다 로드되므로 이력은 여기에만 쓴다.

## agents/cold-reviewer.md

- 2026-08-19: 2축 분리 — 7개 축을 한 패스에 보면 실측이 필요한 축이 얕아진다. 본 파일은 하위 호환 포인터로만 남는다 (`tick.md`·`watch.md`·`review.md` 가 이 이름으로 참조 중이라 삭제하지 않는다)

## agents/reviewer-correctness.md

- 2026-09-10: **`Bash` 변이 금지 명문화 + 실행 범위 타깃 한정.** "Edit/Write 부재 = 기계적 강제" 가 `sed -i`·`git checkout`·`git stash` 로 뚫려 있었고 이쪽이 더 위험하다 — 중단되면 되돌릴 주체가 없다(실측 2건: 리뷰 변이가 남은 RED 커밋 · 한도 종료 후 원 로직 복원 방치). 전량 스위트는 픽스처 마이그레이션이 실 테이블을 갈아엎은 실측(`ISS-720`)과 `dropTable` 로 stage 테이블 7개 소실 이력이 있는데, 여기는 3 Agent 가 **병렬로 도는 자리**라 한 번의 전량 실행이 나머지 둘의 근거를 함께 무너뜨린다. 동반: `exit 0` 을 green 으로 읽지 않음 · `BASELINE` 입력 수용
- 2026-08-19: 신설 — `cold-reviewer` 에서 기능 정합 축(§1·§5·§6)을 분리. 7개 축을 한 패스에 보면 실측이 필요한 무거운 축이 얕아진다. 동반: `근거: 실행|정적` 필수화 · `BLOCKERS` 카운트 · 이전 라운드 이력 입력 · untracked 직접 조회 · 재현 시나리오 없는 `High` 강등

## agents/reviewer-design.md

- 2026-09-10: **`Bash` 변이 금지 명문화.** "Edit/Write 부재 = 기계적 강제" 가 `sed -i`·`git checkout`·`git stash` 로 뚫려 있었다 — 중단되면 되돌릴 주체가 없어 변이가 커밋에 섞인다(실측 2건). 근거 SSOT = `reviewer-correctness.md` Changelog 동일 항목
- 2026-08-19: 신설 — `cold-reviewer` 에서 설계 축(§2·§3·§4·§7)을 분리. 동반: 비목표 축 `[범위밖]` 강등 · `FIXED` 산출물 과설계 재지적 금지(루프 진동 차단) · 이전 라운드 이력 입력

## agents/step-developer.md

- 2026-09-28: **`CRITERIA` 반환 항목 — 성공 기준마다 실행 증거 1줄.** 패치 후 70 run 라운드1 고유 지적 8~9건이 성공 기준을 실행하지 않은 채 반환한 것이었다(Skipped 를 통과로 읽음 · 변이 판별력 미시도 · 지정 대조 생략). `code-loop.sh` `verify_criteria` 가 리뷰 전에 누락·자백을 되돌린다
- 2026-09-23: **background 실행·`git stash` 금지 (§"하지 않는 것").** headless 1턴이라 background 완료 알림을 못 받고 산출물 없이 종료, 두 번째엔 변경분이 stash 에 갇힌 채 끝났다 (ISS-181 step-01 2회 재현). 기계 차단 = `dangerous-ops-guard.sh` (`CODE_LOOP_SPEC` 설정 시)
- 2026-09-22: **`code-loop.sh` 가 반환을 셸에서 독립 재검증한다 (§"셸이 독립 재검증한다").** 여태 `BASELINE`·기계검사 둘 다 자기신고 그대로 리뷰어에게 넘어갔다 — 리뷰어가 다시 실행해 잡긴 했지만 그건 리뷰 라운드 토큰을 다 쓴 뒤였다. dev 직후·리뷰 전에 셸이 같은 명령을 직접 재실행해 값싸게 먼저 거른다. 정규 DEV_CAP 은 안 쓰고, 재시도(2회)를 다 써도 런을 막지 않고 리뷰어에게 넘긴다(리뷰어는 어차피 자체 재실행 판정이라 이중 방어).
- 2026-09-21: **라운드 실측 기반 4건 — 43 run · 130 지적 분류 결과.** ① **서술 정합 절 신설**(좌표·주석·자기 보고 숫자) — 단일 최대 축 36건(28%)인데 지침이 없었다. ② **재사용 먼저 재설계** — 이름 기반 `grep` 은 원천적으로 안 걸린다(18건 중 8건), 테스트 스텁이 11건, "못 쓴다" 오판이 5건. ③ **기계 검사 조건부 → 무조건** — "도구가 있으면" 이라 안 돌았고 포맷 지적 6건이 샜다. ④ **빈 diff 반환 금지** — 구현 없이 문서만 쓴 반환 10건이 각각 라운드를 태웠다. 추정 효과 = 43 run 중 라운드 전환 대상 다수, 근거 = `state/code-loop` 43 run 전수 분류
- 2026-09-11: **새로 쓴 테스트는 green 까지 책임진다 (red 인 채 반환 금지, 시도 3회 한도).** 기존 문서는 "테스트가 없으면 쓴다" 까지만 강제했고 **쓴 테스트가 red 일 때 무엇을 하는지가 비어 있었다** — 그 빈자리에서 assertion 완화·`markTestSkipped()`·기대값을 실제 출력에 맞춰 고쳐 쓰기로 빠지는 경로가 열린다. 그렇게 통과한 테스트는 커버리지가 있는 것처럼 보이면서 아무것도 증명하지 않아 **없는 것보다 나쁘다.** red 원인을 3분기(내 변경 오류 / 테스트 오작성 / 범위 밖 기존 결함)로 가르고, 범위 밖이면 고치지도 지우지도 말고 본체에 넘긴다. CI4 배치·작성 SSOT = `backend:php8` `references/testing.md`
- 2026-09-10: **반환 전 기계 검사 추가 (`php -l` · php-cs-fixer · phpstan, 변경 파일만).** 목적은 품질이 아니라 **속도·토큰**이다 — 같은 지적도 리뷰어가 잡으면 ①읽기 ②쓰기 ③합치기 ④고치기 ⑤재확인 다섯 번의 토큰이 드는데 도구가 잡으면 명령 1회다. 실측(`hongcafe_local_athena`)으로 `Low` 지적이 거의 매 라운드 1건씩 나오는데 `code.md` 4-ter 린터는 **린터 미설치라 항상 skip** 이었고, phpstan 을 넣자 `variable.undefined` 244 · `method.notFound` 196 · `property.notFound` 89 가 나왔다 — 전부 리뷰어가 읽어서 찾던 축이다
- 2026-09-10: **착수 전 기준선 실행 필수화 (`BASELINE` 반환 항목).** 개발자만 실측 탈출구를 갖고 있었다 — 리뷰어는 `근거: 실행` 을 계약으로 강제받는데 이쪽은 "안 돌렸으면 그 사실과 이유" 로 통과됐고, 그래서 **안 도는 코드가 리뷰 라운드를 태웠다.** 버그 수정은 red 재현 실패 시 **고치지 않고 반환**(재현 없는 수정은 원인 귀속이 안 된다 — 실측으로 원인 2개가 확정처럼 적혔으나 검증된 것은 1개, 나머지는 판별력 0인 채 남았다) · 신규·리팩터는 현행 green 캡처(회귀 대조) · 전량 스위트 금지 · `exit 0` 을 green 으로 읽지 않음(phpunit 은 fatal 에도 `0`)
- 2026-08-19: 품질 우선 개정 4건 — **`REBUTTED` 반박 경로** (가짜 양성이 전부 방어 코드로 귀결되어 다음 라운드에 과설계로 재지적되던 진동 차단) · **등급별 처리 분리** (`Low` ①②③ 을 라운드로 고치면 결함 수정과 미용 수정이 같은 diff 에 섞여 다음 라운드 판정이 흐려진다) · **`git add -N` 필수화** (새로 쓴 테스트가 untracked 라 리뷰어에게 안 보여 테스트 축 지적이 라운드마다 재발) · **`FIXED`·`DEFERRED` 반환 항목** (받은 지적의 전건 소진 여부를 본체가 교차 확인할 수 없던 구멍)
- 2026-08-19: **반박 근거는 커밋이 아니라 코드 주석으로** — 반박은 응답으로만 오가고 세션과 함께 사라져 다음 사람이 같은 자리를 다시 묻는다. 커밋 메시지에 박으면 그 LLM 판단이 틀렸을 때 사람을 오도한다(주석은 코드와 함께 검토되지만 커밋 메시지는 아니다). 정착은 squash 1커밋이고 포맷 SSOT 는 `custom-plugin/git/skills/push/SKILL.md` (`code.md` §"정착은 1커밋으로")

## commands/analyze.md

- 2026-09-28: 강제 hook 표의 공통 차단 3행(V5·V2·V4)을 `references/doc-gate-hooks.md` 로 추출
- 2026-09-23: T1 판정을 `gate=2` → `/tmp/claude_autoiter_{sid}` 마커로 교체. gate-init 이 매 세션 gate=2 로 시작해 T1 이 항상 참이었다(자동진행 미요청에도 plan 자동 전이)
- 2026-09-22: **모델 등급 정정 — `taskflow:analyzer` opus → sonnet, 본 파일 frontmatter `model: opus` 제거.** 직전 위임 커밋에서 `plan.md`→`taskflow:planner`(opus) 패턴을 그대로 유추 적용했는데, 근거가 없었다 — Critical~Low 판정은 `reviewer-correctness`/`reviewer-design`(둘 다 sonnet)과 같은 급이고, 사용자의 opus 명시 요구도 planning 에 한정됐지 analyze 에는 없었다. 사용자 질문("analyze가 opus가 필요함?")이 계기
- 2026-09-22: **분석 생성 본체를 `taskflow:analyzer` 서브에이전트로 위임** (신규 `custom-plugin/taskflow/agents/analyzer.md`, model: opus 고정) + frontmatter `model: opus` 추가(main 세션 몫인 인자 해석·위임·relay 용, belt-and-suspenders). 근거 = 본 커맨드가 원래 model 지정이 없어 항상 세션 기본 모델을 탔다는 점 — `plan.md`→`taskflow:planner` 위임(같은 날)과 동일 이유. T1(gate=2)·`/taskflow:plan` 전이 판단은 main 세션에 남긴다(세션 상태·다음 슬래시 호출은 위임 범위 밖)
- 2026-09-16: **§강제 hook 표 drift 정정 (analyze·plan·execute·review 동시).** 세 갈래였다 — ① 체크리스트 임계를 `≥ 30` 으로 복사해 뒀는데 hook 은 2026-09-04 에 5 로 내렸다(`unified-template.md`·`task-docs/SKILL.md` 는 그때 같이 고쳐졌고 이 계열 4개만 남았다) ② V1 차단 강도가 정반대였다 — "tasks/ 이동 후 exit 2" 로 적었으나 그 조건이 바로 **강등** 조건이고 `v_template_guard` 는 `add_block` 0건이다 ③ 실제로 차단하는 V5(e2e 5점)·V2(참조 출처)가 표에 아예 없었다. **값과 하드 줄번호를 지우고 hook 포인터만 남긴다** — 복사해 둔 값이 이 drift 를 만들었다 (CLAUDE.md §4.4)
- 2026-08-05: `## 변경 표면 인벤토리` 신설 (호출부·read 경로 / 회귀 기준선 / 재사용 자산 / 테스트 커버 4종, 수정 대상 ≥1 조건부) + 동작 표 ③-2 행. 근거 = plan 의 §파급면·§결함면·DoD 검증이 심볼 단위 실측을 전제하는데 analyze 가 판정만 넘겨 plan 이 추측하거나 `해당 없음` 으로 비우던 경로 (`plan.md` 2026-08-05 정정과 짝)
- 2026-08-03: 구 `## 차별점` 표 → `## 짝 슬래시` 포인터로 축약 (전체 맵 SSOT = `execute.md` §"워크플로우 맵") + V4 임계를 등급 스케일로 적던 오기 정정 (당시 값 = 문서 총합 ≥ 30 평면값 — **그 값은 2026-09-04 에 인하됐다**. 현행 하한은 hook 이 SSOT) + 하드 줄번호 → 함수명
- 2026-05-15: 신설

## commands/auto.md

- 2026-09-10: 직렬 필수 순서에 **기준선(코드 변경 전)** 삽입 — 절차 SSOT = `execute.md` §"step 순차 소비" 3-bis
- 2026-05-13: worktree-first 확장
- 2026-06-05: QA 게이트 연동

## bin/think-oneshot.sh

- 2026-11-24: **measure 모드 · 레인 6 병렬 · settle 은 ff 대상까지** (사용자 결정 「5 ok」 HUB 전달 · 사용자 지시 「헤드리스 레인 6개까지」 THINK 전달 · THINK 정정 「develop ff 는 OPS」).
  - **measure**: 요청 머리 `MODE: measure` · `MEASURE_DIR` · `PUBLISH`.
    - 측정 폴더 · 요청서 폴더 · 측정 트리 루트를 add-dir 로 연다.
    - 요청서 발행 게이트는 모델 종료 직후, 어떤 종료 경로보다 먼저 돈다. 대상은 바뀐 PUBLISH 파일과 그 파일이 인용한 바뀐 ref/ 사본 전부다. 이메일 · 키 · 127.0.0.1 밖 호스트 · amazonaws/ncloud 를 보고, 본문의 ref/ 경로와 `req<번호>…txt` 이름(ref/ 접두가 없어도)은 request/ref/ 에 있어야 한다. 사본을 인용한 줄(어느 꼴이든)은 사본 1개 + md5 1~2개(CRLF · LF 값)이고, 그중 하나가 맞아야 한다. 이미 있던 근거 사본을 고치면 거부한다(md5 로 고정 — 되돌릴 판이 없어 비밀값이 든 경우에만 격리). 인용 추출은 백슬래시를 / 로 보고 대소문자를 가리지 않는다(백슬래시 · REF/ 꼴도 인용, PHP 네임스페이스는 통과). 끝 개행 없는 마지막 줄도 검사한다. 인용 검사는 run 이 더한 줄만 본다 — 이미 있던 요청서를 이어 쓸 때 md5 없던 옛 줄로 거부하지 않는다. 문제 있는 파일은 전부 run 폴더 quarantine/ 으로 옮기고 이전본을 되돌린다.
    - 커밋하지 않는 모든 종료(거부 4 · 반환 3 · 측정불일치 6 · 시간 초과 · 429 5 · TERM/INT/HUP)에서는 EXIT 트랩이 남은 발행분을 withdrawn/ 으로 회수한다. 신호면 모델 트리를 먼저 끝내고 커밋 전이면 레인 worktree 를 되돌린다(claude 는 백그라운드 + wait 로 띄워 트랩이 바로 돈다). 커밋 ~ gated.sha 기록 구간은 신호를 막는다.
    - 프롬프트: php 부하 게이트는 프로세스 수가 아니라 「20초 사이 CPU 시간이 늘어난 php 2개 이상이면 대기」.
    - 완료 판정에는 `## 측정값` 절의 develop 조상 setup SHA 와 chain.log 가 있어야 한다.
  - **레인**: 레인 1 = `$WT`, 레인 N = `$WT-N`. 브랜치 · 상태 폴더 · 잠금이 레인마다 따로 있다. 레인 선택 · ISS 예약 · settle 은 전역 잠금 `$STATE/.gm` 안에서 돈다. 잠금은 `bin/lib/regression-lock.sh` 의 자리만 바꿔 재사용하며, 죽은 잠금 회수 경합은 lib 의 .reclaim 이 막는다.
    - `TARGETS` 가 실행 중 레인이나 develop 에 아직 안 들어간 레인(pending-targets)과 겹치면 기다린다. 머리가 없으면 직렬이다.
    - `NEW_ISS: N` 은 번호를 `$STATE/iss-next` 로 원자 예약해 프롬프트에 넣는다. 예약 밖 새 ISS 는 거부한다. 번호는 iss-list.py 와 같이 frontmatter `이슈:` 로 읽고, 없으면 파일 이름에서 읽는다. 둘이 다르면 거부한다.
    - RESULT.md 에 「실행 정보」(레인 · 비용 · 예약 · 미사용)를 남긴다.
  - **settle 은 develop 을 옮기지 않는다**:
    - 레인 하나를 그때의 develop 위로 rebase 한다. ISS-LIST 충돌은 재생성하고, iss-domain-map.tsv 충돌은 union 병합한다(기존 7 에서 변경 — 레인 병렬이면 끝 줄 동시 추가가 흔하고, 번호는 예약이라 행이 겹치지 않는다).
    - 재검사 뒤 「ff 대상 SHA · 부모 = 현재 develop」을 출력한다.
    - 앞 레인 대상이 develop 조상이 되기 전에는 다른 레인을 7 로 보류한다(`$STATE/settle-pending`). develop 이 움직여 ff 할 수 없게 된 대기는 풀고 그 레인부터 다시 settle 한다.
  - 종료 코드 6(측정불일치) · 8(빈 레인 없음 — 미반영 커밋 레인뿐이면 바로 · 대상 겹침 대기 초과) · 129/130/143(신호)을 추가했다. 429 는 재시도 없이 5 다.
  - **비호환**: doc 모드도 `NEW_ISS` 머리 없이는 새 ISS 를 등재하지 않는다.
  - 동반: `bin/lib/claude-run.sh` 에 `msys_tree` · `kill_tree` 를 두고 시간 초과 트랩과 code-loop `regression_run` 이 함께 쓴다 — taskkill 트리에서 빠지는 MSYS 자손(백그라운드 sleep 실측)을 /proc ppid 표로 따라가 KILL 한다. `CLAUDE_RUN_CTL=<접두>` 를 주면 claude PID 를 `<접두>.pid` 에 쓰고 `<접두>.stop` 이 있으면 스스로 끝낸다 — 기동 직후 신호에서 모델이 고아로 남던 경합(0.1초 안 신호 12회 중 7회) 차단, 수정 후 34회 중 0회.
  - 회귀 = `bin/tests/think-oneshot-test.sh` 253건(autocrlf + CRLF 재생성 settle 포함).

- 2026-11-18: **신설 — THINK 헤드리스 1단계 시범** (사용자 결정, HUB 전달 「좁은 1단계만 지금 시범」). 결정·결과 기록과 ISS 등재 요청 1건을 `claude -p` 1회(opus·xhigh 고정)로 처리한다. 모델은 전용 worktree `wip/think-oneshot` 에서 문서만 고치고, 커밋 규칙(모델 커밋 금지·허용 경로·domain-map 행·ISS-LIST 재생성 `--check`·PII 가드·Docblock·develop 조상 SHA·`docs(wbs): ` 72자·run ID·서명 줄 금지)은 셸 게이트가 강제한다. develop 반영은 `settle` 로 분리했다 — 측정 창 상태는 메시지로만 오므로 HUB 가 부른다. 근거 실측: THINK 요청 201건 중 순수 판정 약 10%, 첫 회신 중앙값 8.7분. 동반: `claude_with_timeout` 을 `bin/lib/claude-run.sh` 로 옮겨 code-loop 와 공유. 회귀 = `bin/tests/think-oneshot-test.sh`

## commands/code-loop.md

- 2026-11-20: **회귀 잠금 우선순위 — 기본 `regression_lock` 은 저우선, code-loop 게이트만 `regression_lock_high`.** 잠금이 mkdir 경합이라 순번이 없어 THINK 측정이 연달아 먼저 잡고 code-loop 셸 회귀 게이트가 46~57분 기다렸다(HUB 실측). 우선 대기자(`regression_lock_high`)는 기다리는 동안 `$REGRESSION_LOCK.wait-$BASHPID` 표지 파일을 세우고(디렉토리면 state 의 run 디렉토리로 오인 — dryrun 16건 실패로 확인), 저우선은 살아 있는 표지가 있으면 시도하지 않고 양보한다. 기아 방지로 `REGRESSION_LOCK_LOW_MAX_WAIT`(기본 1800초) 뒤엔 똑같이 경합. 기본을 저우선에 둬 기존 THINK 스크립트 11개·규칙을 모르는 새 호출자가 수정 없이 양보한다(리뷰 High). 주인이 죽은 표지는 kill -0 으로 걸러 치운다. 테스트 31건(대조: 양보 끔 3/29 저우선 선점 → 켬 0/29).
- 2026-11-20: **회귀 잠금 공용 lib `bin/lib/regression-lock.sh`** (HUB 전달 · THINK 제보, 1328 측정 사슬 ↔ 1282 s5 reg-01 동시 실행). THINK 측정은 `output/verification/regression.lock`(pid 없음 — 죽으면 영구 점유), code-loop 는 `state/code-loop/.regression.lock` 로 갈려 같은 athena_dev 를 동시에 썼다. 잠금을 lib 로 떼어 code-loop 가 source 하고 THINK 도 같은 lib 를 쓴다. 자리는 code-loop 쪽 유지, 소유 = 잡은 셸 `$BASHPID`, 설명은 `owner` 파일, 해제는 내 pid 일 때만. 리뷰 반영: set -e 호출자 안전(`|| true`), 죽은 소유자 회수는 `.reclaim` 표식 안에서 pid 재확인 후에만(회수 경합으로 둘이 함께 들어가던 기존 결함), pid 없이 60초 넘게 방치된 잠금·표식 회수, lib source 실패 시 러너 중단(fail-closed). 테스트 `tests/regression-lock-test.sh` 21건(잠금 없는 대조군 겹침 5 → 0). `tests/code-loop-mut-owner.sh` 함수 추출에 b19fd1d 신규 함수 포함.
- 2026-11-19: **변이 스크래치에 명령이 가리키는 gitignore 파일을 옮긴다** (HUB 전달 · BE-WORKER 제보, ISS-1365 mut 전량 `judged=0`). 스크래치는 ignore 되지 않은 untracked 만 옮겨 backend `.gitignore:105` 의 `tests/_worktree_bootstrap.php` 가 빠졌고 대조군이 `Cannot open bootstrap script` 로 죽었다. MUTATION 명령 토큰(`--opt=경로` 값 포함) 중 상대경로·root 에 존재·ignore 대상인 파일만 복사 — ignore 전체(vendor·build) 는 옮기지 않는다. 복사는 vendor-pool ensure **뒤**(앞이면 명령의 `vendor/bin/phpunit` 이 먼저 복사돼 ensure 가 convert 로 빠짐 — 리뷰 High), 스크래치에서도 ignore 될 때만 남긴다(자기 자신을 ignore 하는 하위 .gitignore — 리뷰 Medium). 실측: 실 backend worktree 에서 수정 전 `Cannot open` → 수정 후 OK(18 tests). 테스트 `tests/code-loop-mut-ignored.sh` 16건(리뷰 전 순서 대조군은 3건 실패).
- 2026-11-19: **변이 스크래치·회귀 잠금 소유 PID 를 `$BASHPID` 로** (HUB 제안 · THINK 분석, ISS-1306 mut-04 `judged=0 invalid=54`). 루프는 `tee_run` 의 서브셸이라 `$$`(호출 셸)가 먼저 죽으면 다른 run 의 고아 청소가 살아 있는 스크래치를 지우고, 회귀 잠금도 뺏긴다. 실측: 호출 셸 종료 시 `$$` 소유 = 지워짐, `$BASHPID` = 생존. 제안된 basename 유일화는 하지 않음 — 같은 이름 동시 add/remove 165회 실패 0(재현 안 됨). 테스트 `tests/code-loop-mut-owner.sh` 8건(`$$` 대조군 포함, 고정 sleep 대신 완료 신호 대기 — 리뷰가 부하 중 대조군 불안정 지적).

- 2026-11-18: **이슈 문서 — 러너는 읽기만** (HUB 요청, 사용자 「밤새 진행 가능한 건 전부 진행」 범위). `code-loop-issue.sh start` 의 pending → progress `git mv`·frontmatter 수정·착수 동기화를 뺐다. 러너가 메인 트리에 남긴 staged rename 이 THINK 의 같은 경로 커밋 뒤 develop ff 를 막았다(ISS-1344 run 20261118-151352 · ISS-1345 run 20261118-162907). 이제 pending/progress 어디에 있든 경로만 기록하고, 종료 로그·시트 동기화는 그대로. 상태 전이는 THINK 계열 커밋 소관 — 2026-10-12 분담을 대체. 테스트: `tests/code-loop-issue-test.sh` 가 index 포함 메인 트리 무변경을 검사.

- 2026-11-18: **셸 재검증 phpstan — 설정 없는 CI4 레포에 임시 설정** (HUB 경유 사용자 결정 「GLOBAL-SETTING 진행」, ISS-1302 BE run 2회 재현). 레포에 phpstan 설정이 없으면 `lang`·`config`·`service` 등 CI4 전역 함수가 function.notFound 로 잡혀 dev 반환과 늘 어긋났다. `phpstan_ci4_neon` 이 run 디렉토리에 level 0 + `system/Common.php` bootstrap + 헬퍼·`app/Common.php` scan 설정을 써서 `-c` 로 넘긴다. 레포 설정이 있으면 그대로. 설정 파일 판정은 `phpstan_repo_neon` 하나로 모으고 `phpstan.dist.neon` 도 인식(리뷰 지적). 백엔드 app 전체 실측: function.notFound 2814→11(남은 11건은 실제 미정의), 나머지 오류 목록 diff 0. 테스트 `tests/code-loop-phpstan-ci4.sh` 18건.
- 2026-11-12: **셸 회귀 게이트 fail-closed** (HUB 경유 사용자 승인, THINK 실측). 접두가 phpunit·pytest 인 REGRESSION 줄을 해석하지 못해도 건너뛰고 `REGRESSION_RESULT: GREEN` 을 써서, run 2개가 회귀를 0 회 돌리고 GREEN 이었다(10-20 FEAT-002-01-02 = 큰따옴표 안 `|` · 11-11 ISS-1280 보완 1 = 미치환 `<run 디렉토리>`). ① 해석 불가 또는 실행 0 → `BROKEN` + `BLOCKED.md` + 종료 `77`. dev 는 00-spec 을 못 고치므로 RED(dev 재진입)로 두지 않는다. BROKEN 은 resume 때 재사용하지 않는다 ② `<run 디렉토리>` → run 디렉토리 자동 치환 ③ `safe_cmd_with_prefix` — 큰따옴표 안 `;&|<>` 는 리터럴(`$(`·백틱은 계속 거부). 함께 닫는다: 닫히지 않은 큰따옴표 거부(그대로면 bash 문법 오류 → RED → dev 소진), 큰따옴표 밖 `$'…'` 거부(안의 `\'` 를 상태기계가 따옴표 닫힘으로 오인해 `;` 뒤 명령이 실행됐다 — cold 리뷰 실행 재현). 과거 고유 REGRESSION 줄 250개 중 거부 3개가 정확히 위 두 꼴이고, 설명문 11개는 접두가 없다. REGRESSION 줄이 있는 spec 325개 중 명령 0 개인 spec 은 0 개라 새 규칙이 과거 run 을 멈췄을 경우는 없다. 회귀 = dryrun `AT2`
- 2026-10-26: **토큰·속도 개선 2건** (사용자 "개선가능한것들 반영해봐", 10-20 이후 run 72개 실측 근거). ① `review_round` — 직전 라운드 CLEAN + worktree 지문(`wt-NN.sha`) 동일이면 리뷰어 2인을 부르지 않고 `rev-NN.md` 를 셸이 `VERDICT: CLEAN` 으로 쓴다(셸 회귀 red 뒤 dev 가 코드를 안 바꾼 라운드). 회귀 게이트는 그대로 다시 돈다. 직전 FINDINGS(무변경 반박 판정 필요)·adv 수정분 라운드는 생략하지 않는다. ② `bin/vendor-pool.sh ensure` — vendor 가 이미 같은 pool 의 하드링크 클론(`.lock-sha` 일치 + autoload 표본 4파일 inode 일치)이면 convert(4.6만 파일 재클론, 평균 80초)를 건너뛴다. 실측 72 run 에서 `vendor 이미 존재 → convert` 118회·하드링크 115회였다(이 중 생략 가능분은 이후 run.log 의 `재클론 생략` 줄로 센다 — dump-autoload 된 vendor 는 여전히 convert). 회귀 = dryrun `AT1`
- 2026-10-23: 이슈 번호 출처를 **명시값(`CODE_LOOP_ISSUE`, `none` 이면 끔) > 요청서 파일명(`request/claude_req<N>…`)** 둘로 한정 — 본문 첫 `ISS-N` 을 잡던 탓에 FEAT-009-05 R1 이 배정문 상용구의 `ISS-1179` 를 자기 이슈로 잡았다(대상이 progress 라 무해, pending 이었으면 남의 이슈를 옮기고 시트까지 동기화). `claude_feat`·`claude_reqmig`·`claude_reqbundle` 은 전이하지 않는다. 출처가 없으면 옮기지 않는다 — 놓친 전이는 허브가 흡수 커밋으로 채운다 (THINK 판독 · HUB 제안)
- 2026-10-12: 이슈 전이에서 **이력 행 쓰기 제거** — 러너가 run 마다 메인 트리에 미커밋 이력 행을 남겨 정착 ff 를 막았다(ISS-HUB 지적, ISS-1074 재run). pending → progress 전이(폴더 + frontmatter)만 남기고, 이미 progress 인 재run 은 문서 무변경. 결과는 run.log, 이력은 허브가 커밋. 사용자 결정 "이력 행 제거·전이만 유지" — 같은 날 앞선 "이력 행" 결정을 대체.
- 2026-10-12: **셸 회귀 게이트 + MUTATION 템플릿 고정** (ISS-WORKER 제안 → ISS-THINK 판정 1·3 채택, 2 는 1 에 흡수). spec `REGRESSION:` 줄을 리뷰 CLEAN 뒤·adv 앞 셸이 1회 실행 — red 면 1회 재실행(flaky 판별) 후 dev 재진입, 전 run 공통 mkdir 잠금(Git Bash 에 flock 없음). 변이 조각이 `(삭제)` 류 설명문이면 해석 불가, spec 프롬프트에 "삭제 = 빈 치환"·"spec 이 쓴 MUTATION 은 dev 가 다시 쓰지 않는다". TEMP tempnam 고갈 점검은 프로젝트 운영 사안이라 미반영.
- 2026-10-12: haiku 를 effort 없이 지정하면 기본 `high` (사용자 지시). 미지정이면 `--effort` 가 안 넘어가 CLI 기본값에 맡겨지고 run.log 에도 안 남았다(ISS-1088·1030).
- 2026-10-12: **이슈 문서 상태 전이 + 시트 동기화** (`bin/code-loop-issue.sh` 신설). 요청의 첫 `ISS-N` 문서를 spec 전에 pending → progress(`git mv` + frontmatter + 이력), 어떤 종료든 EXIT trap 에서 이력 1행 — progress 유지, resolved 는 정착 쪽 소관. 두 시점 모두 `wbs-sheet-sync.sh` 호출. 문서 변경은 본 체크아웃에 미커밋. 사용자 결정 3건(완료·미수렴 모두 progress 유지, 미커밋).
- 2026-10-12: 리뷰 라운드 캡 기본값 0(무제한) → 5 — 클린 도달 run 의 99.8% 가 5라운드 이내.
- 2026-09-29: MUTATION 조각 = 한 줄·파일 안 유일. 러너는 이스케이프를 풀지 않는다(PHP 소스의 리터럴 `
`·FQCN 을 깨뜨린다). 0곳이면 기존대로 "없다"(조각에 `
`·`	` 가 있으면 "여러 줄 조각 미지원" 원인 문구), 2곳 이상이면 첫 위치를 조용히 변이하지 않고 "모호" 로 해석 불가 — 첫 매치 치환이 의도와 다른 곳을 변이해 red/green 을 오판할 수 있었다(run 760 · ISS-THKING). spec 프롬프트·step-developer 규약에 반영, step-developer FILES 는 한 줄 한 파일 명시
- 2026-09-29: 요청에 `WORKTREE:` 줄이 있으면 vendor-pool ensure(하드링크 ~72초)를 spec 과 겹쳐 백그라운드로 돌리고 spec 뒤에 join — spec 프롬프트에 vendor 명령(phpunit·spark·phpstan·composer) 금지 공지. spec 이 다른 worktree 를 고르면 직렬 ensure 로 폴백, 요청에 없으면 기존 직렬 그대로. 러너가 worktree 를 미리 만드는 안은 미포함. dryrun AH
- 2026-09-29: 변이 스크래치 대조를 `git status --untracked-files=all` 로 — 기본값이 새 디렉토리 속 untracked 를 디렉토리 한 줄로 접어, 새 디렉토리를 만드는 step 은 늘 "변경 파일 집합 불일치" 로 변이 판정이 무효였다(run 20260929-110429 mut-01, 같은 날 추가한 단계별 진단으로 확정)
- 2026-09-29: **스텝 시간 상한 · 변이 스크래치 경합/진단 · phpstan excludePaths.** ① `claude -p` 를 `timeout --foreground --kill-after=60` 로 감싼다 — 상한은 성공 run 222개 스텝 최대 소요의 약 2~2.5배(dev 180분 · spec/adv/rev/dev(adv) 100분 · merge/result 40분, `CODE_LOOP_STEP_TIMEOUT_MIN` 로 일괄 재정의). 124/137 이면 run 폴더 `TIMEOUT.md` 기록 · 재시도 없음. 초과 시 trap 이 그 시점 winpid 로 `taskkill //T` — timeout 만으로는 python.exe 가 남았다(실 claude 재현, 수정 후 3/3 잔존 0). 출력은 파이프 대신 파일로 받아 살아남은 자손이 sed 를 막지 못하게 한다 ② 고아 스크래치 청소는 `owner.pid` 소유 러너가 죽은 것만(동시 run 이 남의 진행 중 스크래치를 지우던 경합) ③ 스크래치 준비 실패를 worktree add / diff apply / vendor-pool ensure / 변경 파일 집합 불일치 4단계로 나누고 stderr·경로 목록 차이를 `mut-NN.md` 에 남긴다(run 20260929-091648 간헐 실패 원인 미상) ④ phpstan 이 `No files found to analyse` 뿐이면(에러 줄 없음) skip(excludePaths) — view 만 바꾼 run 이 재보고를 소진했다(run 723). dryrun AF·AG
- 2026-09-29: **실행 증거 없는 CLEAN 차단 (run 20260929-073124, ISS-971).** worktree 에 `.env` 가 없어 DB 테스트 23건 전건 skip(assertion 0)인 채 CLEAN·UPHELD 가 났다. ① `vendor-pool.sh ensure` 가 원본 레포 `.env.sandbox`(없으면 `.env`)를 `.env` 로 복사(기존 값은 유지). 원본 `.env` 는 Aurora 라 복사만으론 여전히 전건 skip 이었다 — sandbox 로 ISS-971 23건 101 assertions 실측 ② 변이 대조군이 assertion 0 이면 GREEN 이 아니라 판정 무효 ③ 마지막 dev BASELINE 이 assertion 0 이면 RESULT 맨 위 `> [미검증]` ④ FILES 의 `(삭제)` 항목은 기계검사 제외. dryrun AE 3건(수정 전 러너 2 FAIL 확인)
- 2026-09-29: **phpstan 은 변경 줄 에러만 · 변이 검증은 기계검사와 독립.** 첫 실전 run(20260928-230103, ISS-970)에서 파일 전체 phpstan 이 무관한 기존 에러 1건으로 매 라운드 불일치를 내 변이 검증이 0회 돌았고, dev 는 그 에러를 없애려 범위 밖 수정을 했다. `phpstan_new_errors` 가 `git diff -U0 HEAD` 의 변경 줄에 걸린 에러만 남긴다(추적 안 된 새 파일은 전 줄). dryrun AD 4건(수정 전 러너 4 FAIL 확인)
- 2026-09-28: **범위 이탈 드러내기 (`scope_violations`).** spec `SCOPE_FILES: glob, …` 밖에서 바뀐 파일을 매 리뷰 라운드 `scope-NN.md` 로 리뷰어에게 넘기고, 종료 시 남아 있으면 RESULT.md 맨 위에 `> [§3 범위 변경]` 으로 올린다. 막지 않는다 — 필요한 범위 확장까지 막으면 교착된다. ISS-292 step-10: dev 가 비목표(`getCallListCount()` 내부)를 넘어 CallModel.php 를 고쳤는데 리뷰 2축이 범위 이탈을 결함으로 세지 않았다
- 2026-11-05: **판정 안 된 변이는 통과가 아니다.** `verify_mutations` 가 judged·invalid 를 세어 `MUTATION_RESULT:` 를 report 에 남기고, `judged == 0` 또는 `judged < MUTATIONS` 면 fail 이다. WORKTREE 없음·스크래치 실패도 기준이 있으면 fail. 대조군 출력 끝 5줄을 report 에 남기고, 변이 `!!!` 줄을 재보고 프롬프트에 원문으로 싣는다. 리뷰어 프롬프트에 「판정 무효 = 판별력 미검증」. 재시도 소진 뒤 리뷰어로 넘기는 것은 그대로다. ISS-1246: 세 라운드 변이 33건이 전부 대조군 red 로 무효였는데 게이트를 지나갔다
- 2026-11-05: **리뷰어·adversary 에 `--disallowed-tools Edit,NotebookEdit`.** `--allowed-tools` 는 자동 허용일 뿐 제한이 아니었다(FEAT-009-03 rev-03 이 hook 거부 뒤 Write 로 스크래치를 다시 썼다). Write 는 결과 파일 때문에 남기고, 정의에 「Write 는 결과 파일 1개에만 · 거부 뒤 다른 도구로 재시도 금지」 를 넣었다
- 2026-09-28: **변이 red 셸 검증 (`verify_mutations`).** spec `MUTATIONS: N` + spec/dev `MUTATION: 파일 | 원문 ==> 변이 | phpunit 명령`. 셸이 일회용 스크래치 worktree(HEAD + dev diff + untracked + vendor-pool 하드링크, 이식 후 변경 파일 집합 일치 단언)에서 대조군 green 확인 → 실 소스 변이 → red 요구 → 스크래치 통째 제거. 대조군이 green 이 아니면 판정 무효(dev 탓 아님), dev worktree 파일 sha256 이 바뀌면 중단. 결과 `mut-NN.md` 는 리뷰어 입력. ISS-694: 변이를 흉내 내는 항상 참 테스트가 네 번 지적되고도 남았다
- 2026-09-28: **adversary 재현 결함 강등 차단.** 재현까지 한 결함을 "성공 기준 밖" 으로 `잔여 의심` 에 내리고 UPHELD 를 선언하던 형태(UPHELD 8건 중 5건에서 본체가 정착 직전 추가 수정 — ISS-520·415·694)를 막는다. 정의: diff 가 바꾼 경로의 재현된 오동작 · diff 가 추가한 테스트의 판별력 0 재현 = 기준 밖이어도 BROKEN. 셸: UPHELD 반환의 `재현된 이탈:` 이 `없음` 이 아니면 BROKEN 으로 승격(`has_reproduced_deviation`)
- 2026-09-28: **합본 셸화 (`merge_reviews_shell`).** 개발자 반환에 실제 반박 항목(`REBUTTED:` 아래 `- [등급]`)이 없고 두 리뷰어 문서가 반환 양식(VERDICT + `- [등급]` 지적 줄)을 지키면 셸이 지적 줄을 이어붙이고 C/H/M 을 세어 `VERDICT` 줄을 쓴다. 판단이 필요한 라운드(반박 판정·양식 이탈)만 LLM 합본으로 폴백 — 합본 스텝은 run 시간의 7%(중앙 1.8분/라운드)였다. 과거 run 재생 대조로 셸 판정 = LLM 판정 확인
- 2026-09-28: **run 잠금 + 성공 기준 증거 게이트.** ① `tee_run` 이 `{run}/.lock` 을 mkdir 원자 잠금으로 잡고 루프 PID 를 기록한다 — 살아 있으면 재기동 거부, 죽은 잠금은 인수, 종료 시 제거 (run `20260925-112255`: 진행 중 `--resume` 재기동 → dev-01 2개 동시 편집 → Fatal). ② spec 에 `CRITERIA: N`, dev 에 `CRITERIA` 섹션 — `verify_criteria` 가 `verify_gate` 맨 앞에서 기준 누락·미실행 자백을 되돌린다(재보고 캡 공유, 소진 시 리뷰어로). 구버전 spec 은 skip
- 2026-09-22: **`verify_mechanical` phpstan/php-cs-fixer 오탐 수정 — worktree 밖 cwd + 전역 바이너리 사용.** off-by-one 수정(아래 항목) 배포 이후 첫 실전 재발 재검증에서 발견(run `20260922-160417`) — `phpstan analyse`가 러너 cwd(worktree 밖)에서 그대로 실행돼 그 자리의 config(또는 config 없음)를 주워 diff 와 무관한 클래스까지 "unknown class" 로 떴다. worktree 루트로 `cd` 후 그 worktree 자신의 `vendor/bin/{phpstan,php-cs-fixer}`(없으면 전역 바이너리로 폴백)를 쓰도록 수정. `bin/code-loop.sh`만 수정, 리뷰어/개발자 계약 불변
- 2026-09-22: **`verify_gate`·`verify_rev_gate` 재시도 캡 off-by-one 수정.** 실전 첫 트리거(run `20260922-120222`, ISS-878)에서 발견 — 기존 루프는 "확인 → 불일치 시 재생성"을 CAP(2)회 반복하는데 확인이 재생성보다 먼저라, 캡이 소진되는 시점의 **마지막 재생성본은 재확인 없이 그대로 합본/다음 단계로 넘어갔다**(가장 확인이 필요한 마지막 시도가 검증을 안 받는 구조). 두 함수 모두 `while [ try -lt CAP ]`를 무한루프+break로 바꿔 "매 반복 top에서 항상 먼저 확인, 그 다음 캡 소진 판단" 순서로 정정 — 재시도 예산(최대 2회 재생성)은 그대로, 확인 횟수만 CAP+1(3회)로 정정. `bin/code-loop.sh`만 수정, 리뷰어/개발자 계약 불변
- 2026-09-22: **rev-loop(리뷰어 병렬) 에도 셸 독립 재검증(`verify_rev_gate`) 대칭 삽입 (두 리뷰어 wait 직후·합본 이전).** `bin/code-loop.sh`만 수정 — 리뷰어 계약(`reviewer-{correctness,design}.md`)엔 신규 필드를 안 넣는다. 리뷰어가 인용하는 `` `명령` → OK (N tests, M assertions) `` idiom 만 재실행 대조(`verify_rev_baseline_counts_file`) — dev측과 달리 리뷰어 반환은 구조화 필드가 없어 "무변경"·"바이트 일치" 같은 자유서술 주장은 명령의 실제 측정 범위와 어긋나는 사례(실측)가 있어 자동대조 대상에서 뺐다. 불일치는 correctness/design 중 실제로 어긋난 역할만 개별 재검토 요청, 소진해도 합본을 막지 않는다.
- 2026-09-22: **dev-loop 에 셸 독립 재검증(`verify_gate`) 삽입 (dev 직후·rev 이전).** `bin/code-loop.sh`·`step-developer.md`·`code.md` 3파일. 개발 Agent 반환의 `FILES` 기계검사(php -l·cs-fixer·phpstan)와 `BASELINE`(phpunit `N tests, M assertions` 형식 한정) 을 셸이 직접 재실행해 자기신고를 대체한다 — 리뷰어 토큰 다섯 배(읽기·쓰기·합치기·고치기·재확인)를 쓰기 전에 명령 1회로 거른다. 정규 DEV_CAP 은 안 쓰고 불일치 재보고는 2회 한도, 소진해도 런을 막지 않고 리뷰어에게 넘긴다(리뷰어는 이미 자체 재실행 판정이라 이중 방어). 00-spec.md 에 기계 판독용 `WORKTREE:` 줄 추가 — 기계검사가 `FILES` 상대경로를 풀 기준점. 실측(state/code-loop 전수)으로 BASELINE 이 phpunit 형식만은 아니라(diff·git status 류 다수) 자동판정 범위를 그 형식일 때로 한정
- 2026-09-17: **GATE 판정 줄 읽기를 공용 함수로** (`hooks/lib/code-loop-gate.sh`) — 러너·hook 이 각자 `^GATE:` 를 grep 하다 갈라졌다. 헤더·강조 표기 인정, 판정 줄 없음은 중단(fail-closed, 이전엔 진행). ISS-5 세션 보고. hook 테스트 5 → 9, 드라이런 42 → 51 (수정 전 hook 2 FAIL · 러너 6 FAIL 로 반응 확인)

- 2026-09-16: 신설. 메인 컨텍스트 누적 실측(본체 Bash 73% · Read 17% · subagent 반환 7.6%)에 근거 — subagent 반환은 이미 절단돼 들어오므로 줄일 여지가 없고 남는 경로는 프로세스를 끊는 것뿐이었다. **루프 전체를 headless 1개로 빼는 안을 먼저 만들었다가 폐기했다**(러너가 라운드를 warm 하게 들면 누적이 메인에서 러너로 옮겨갈 뿐). 스텝을 경계로 삼는 현재 구조로 교체. 루프 계약 재정의 0 — 상태 매체만 warm → 결과문서로 바뀌었다. 드라이런 20케이스 통과(캡 소진·adv 재진입 계상·크기 게이트·VERDICT fail-closed·산출 미생성 재시도·재개 보존)

## commands/code.md

- 2026-09-22: **2단계(worktree)에 vendor pool 연동 추가.** 신규 worktree 는 vendor 가 gitignore 대상이라 매번 없이 시작해 여기서 매 run 이 걸렸다 — `bin/vendor-pool.sh ensure` 로 pool 있으면 하드링크 클론(수 초), 없으면 최초 1회 composer install 후 pool 화(다음부턴 재사용). PHP 레포 아니면 자동 skip. `bin/vendor-pool.sh`(build/convert/status)·`vendor-lock-stamp.sh` 는 그 전까지 미커밋 수동 스크립트였음 — 이번에 `ensure` 추가와 함께 최초 커밋
- 2026-09-22: **리뷰어 판정 재검증(`verify_rev_gate`) 추가 — dev측 대칭.** 리뷰어가 인용하는 `` `명령` → OK (N tests, M assertions) `` idiom 을 셸이 직접 재실행해 대조한다. "무변경"·"바이트 일치" 서술은 명령 실측 범위와 주장 범위가 어긋나는 사례가 확인돼(실측: rev 문서 406건) 자동대조에서 뺐고, 이를 위해 리뷰어 계약에 신규 필드를 추가하지 않았다 — 이 idiom 1종만 다룬다. 불일치는 해당 역할(correctness/design)만 개별 재검토 요청(2회), 소진해도 합본을 막지 않는다.
- 2026-09-22: **`code-loop.sh` 자동 러너의 기준선·기계검사 대조가 문자열 비교에서 독립 재실행으로 승격.** 여태 "같은 명령인가" 만 보고 실제 출력·통과 여부는 리뷰어가(비싸게) 재확인했다. 이제 셸이 dev 반환 직후·리뷰 전에 직접 재실행해 자기신고를 1차로 대체한다(`bin/code-loop.sh` `verify_mechanical`·`verify_baseline_counts`·`verify_gate`). 불일치 재시도는 정규 DEV_CAP 을 쓰지 않고, 재시도(2회) 소진 후에도 런을 막지 않고 리뷰어에게 넘긴다 — 리뷰어 대체가 아니라 리뷰어 토큰을 아끼는 전처리이기 때문이다. `BASELINE` 이 phpunit 표준 형식이 아닌 run(diff·git status 류)은 자동대조 대상 밖이고 기존대로 리뷰어가 판정한다(실측: `state/code-loop` 전수 확인 결과 비-phpunit 형식이 드물지 않다). 상세 = `step-developer.md` §"셸이 독립 재검증한다"
- 2026-09-10: **§"기계 검사를 앞으로 당긴다" 신설 + 4-ter 를 no-op 기본으로.** 4-ter 는 "린터 --fix 1회 (없으면 건너뜀)" 이었는데 실측 레포에 린터가 설치돼 있지 않아 **항상 건너뛰고 있었다** — 기계가 처리하기로 한 `Low` 축이 매 라운드 리뷰어·개발자 손을 거치고 있었다. 검사를 개발 Agent 반환 직전으로 당기면 그 지적이 **생성 자체가 안 된다**. 도구 없는 레포는 no-op 이고 4-ter 가 원래대로 동작한다
- 2026-09-10: **§"기준선을 교차 확인한다" 신설 (흐름 3단계 뒤).** 개발 Agent 가 착수 전·반환 전 같은 명령을 돌리게 하고(`step-developer.md` §"돌려봐야 검증"), 본체는 **두 명령이 같은지**만 본다 — 다르면 대조가 아니라 새 관측이라 "고쳤다" 의 근거가 없다. 재현 실패는 반려가 아니라 **정지**다(요청 자체가 틀렸거나 이미 해소됐을 수 있다). 리뷰어 입력에 `BASELINE` 동봉 — `근거: 실행` 을 요구받는 쪽이 덮는 명령을 매번 새로 찾고 있었고, 그 탐색이 전량 스위트로 넓히려는 유인이 된다
- 2026-09-01: 게이트 캡 회계 명시 — **게이트발 재진입 라운드는 정규 캡(5회)에 계상.** 구 4-bis 의 "캡에 포함, 최대 1회만 재진입" 이 08-31 교체 때 함께 사라져 클린 직전에 라운드가 무제한으로 열릴 수 있었다. `review.md` 의 "게이트 1회" 표기도 SSOT(캡 2회)와 어긋나 회수 표기를 제거
- 2026-08-31: **4-bis 를 무이력 리뷰어 재스폰 → `taskflow:adversary` 적대적 검증 게이트로 교체.** 무이력 재스폰은 프레임만 지우고 사각지대는 남겼다 — 리뷰어가 못 본 이유는 이력을 봐서가 아니라 대조 기준에 맞춰 보라고 계약돼 있어서고, 그 기준의 틈은 기준을 지키는 역할이 볼 수 없다. 눈이 아니라 목표를 뒤집었다(판정→반증 · 나열→재현 1건 · 기준 준수→기준 공격). 이력은 반대로 **통째로 넘긴다**(공격 대상). 캡 2회 · 재현 없으면 `UPHELD`
- 2026-08-27: 흐름 4단계에 `subagent_type` 명시 + SSOT 표 단방향화 — spawn 규약은 `watch.md` §"코드 축" 참조로 통일하고, 구 "루프 운영 = `tick.md`" 행은 역참조라 **개발 Agent 운영**으로 좁혔다. 합본 규칙은 규약 쪽으로 이관(순환 제거), 여기 소관은 루프 제어만
- 2026-07-31: 신설 — tick 의 루프 코어를 문서·claim 없이 단발로 쓰는 진입점. 로직 재구현 0(계약 전부 포인터)
- 2026-08-05: 잔여 핸드오프 추가 — `Critical`·`High` 잔여는 `/taskflow:draft` 로 §분석·§계획까지 넘긴다. tick 의 `NeedsDecision` 이 없어 잔여가 응답과 함께 증발하던 구멍. 분석·계획 로직은 여전히 재구현 0
- 2026-08-19: 품질 우선 개정 — **리뷰어 2축 분리**(7축을 한 패스에 보면 실측이 필요한 무거운 축이 얕아지던 구멍. 두 리뷰어 모두 `sonnet` — 08-10 하향 정합) · **종료 조건 C·H·M 0**("머지 후 처리 가능" 을 종료 사유로 쓰던 통로 차단) · **캡 5회**(2축 분리로 늘어난 지적량을 3회로는 못 소화한다) · **종료 전 무이력 최종 검증**(이력을 받은 리뷰어의 "이미 처리됨" 프레임이 만드는 거짓 클린) · **테스트 범위 명시**(리뷰어가 커버리지 축을 라운드마다 새로 파서 `Medium` 이 수렴하지 않던 축) · **비목표 필수화**(안 적힌 것을 상상해 채운 지적 → 방어 코드 → 다음 라운드 과설계 지적의 진동) · **크기 게이트**(캡 소진 후에야 크기 문제였음을 알게 되던 낭비) · **반박 판정**(가짜 양성이 전부 코드 변경으로 귀결되던 통로) · **라운드 이력**(닫힌 판정의 재개봉) · **라운드 로그**(튜닝할 데이터가 안 남던 구멍) · **4-ter 린터**(`Low` ①②③ 을 라운드로 태우던 낭비)
- 2026-08-19: **정착 squash 1커밋** — 중간 커밋이 리뷰를 통과한 적이 없고, 린터 커밋이 `git blame` 을 오염시킨다. 커밋 포맷은 `skills/push/SKILL.md` 포인터(재정의 0)이고 메시지는 **제목 한 줄** — 성공 기준·비목표·라운드 수는 입력이거나 프로세스 메타데이터라 이력에 남기지 않는다. type·scope 는 1단계에서 확정한다(파생 변경에 휘둘려 매번 달라지던 것). 반박 근거는 커밋이 아니라 코드 주석으로 남긴다 (`step-developer.md` §"지적이 틀렸으면 반박한다")

## commands/control.md

- 2026-07-23: 신설 → step ReadyToMerge + 완료 게이트 + working-scan 재사용

## commands/deploy.md

- 2026-08-03: 구 `## 차별점` 표 → `## 짝 슬래시` 포인터로 축약 (전체 맵 SSOT = `execute.md` §"워크플로우 맵")
- 2026-05-15: 신설

## commands/draft.md

- 2026-08-06: working/ 스캔 루트를 날짜 폴더(YYYYMMDD)로 한정 — backlog/·dispatch/ 등 비-날짜 폴더 제외 (선행 `working-scan.sh` a7081c6 · `working-lifecycle.sh` 7a5512a 와 동일 축)
- 2026-08-03: 구 `## 차별점` 표 → `## 짝 슬래시` 포인터로 축약 (전체 맵 SSOT = `execute.md` §"워크플로우 맵")
- 2026-06-23: 신설

## commands/execute.md

- 2026-09-28: 강제 hook 표의 공통 차단 3행(V5·V2·V4)을 `references/doc-gate-hooks.md` 로 추출
- 2026-09-16: **§강제 hook 표 drift 정정 (analyze·plan·execute·review 동시).** 실측 계기 = 문서 작업 2건이 연속으로 V5(e2e 5점)에 차단됐는데 **표에 그 행이 없었다.** 셋이 갈려 있었다 — ① 체크리스트 임계 `≥ 30`(2곳: 동작 5단계 ③ · hook 표)인데 hook 은 2026-09-04 에 5 로 인하 ② V1 을 "exit 2 (tasks/ 이동 후)" 로 적었으나 실제로는 `add_block` 0건이고 그 조건(`tasks/` + `Status: Done|Partial`)이 바로 **강등** 조건이다 ③ 실제 차단인 V5·V2 누락. **차단하는 것을 표 위로 올리고 값·하드 줄번호는 hook 에 위임한다** (CLAUDE.md §4.4)
- 2026-09-10: **§"step 순차 소비" 에 3-bis 기준선(코드 변경 전) 추가.** 같은 개발 루프인데 **진입점에 따라 계약이 갈려 있었다** — `/taskflow:code`·`/taskflow:tick` 은 `step-developer` 가 착수 전 실행을 계약으로 지는데, 이 경로는 본체가 직접 코드를 써서 아무 계약이 없었다(grep 실증: 이 파일에 `step-developer` 0건). 버그=red 재현 / 신규=green 캡처 · **재현 실패 시 고치지 않고 보고** · 전·후 같은 명령. §"코드 변경 = verify + review 필수 체인" 의 앞쪽 짝이고, `/taskflow:auto` 는 이 절을 SSOT 로 상속한다
- 2026-08-03: **`## 워크플로우 맵` 신설 = 슬래시 배치 SSOT 로 승격.** 11개 커맨드가 각자 갖고 있던 구 `## 차별점` 표(90줄, 내용이 서로 갈려 `save.md` 의 폐기 필터 drift 를 낳았다)를 여기 1벌로 모으고 나머지는 `## 짝 슬래시` 1~2줄 포인터로 축약. 무인 계열(tick·watch·control·code)이 11벌 어디에도 없던 누락도 함께 메움. 그룹 판정 기준 = **마커·claim 유무** (read-only·claim 없는 control·code 는 ② 아님)
- 2026-05-15: 신설
- 2026-05-29: step 순차 소비 연동
- 2026-06-05: QA 게이트 추가

## commands/feasibility.md

- 2026-05-15: 신설

## commands/load.md

- 2026-09-28: ① 잔존 작업 스캔 168줄을 `bin/load-scan.sh` 로 추출(본문은 호출 1줄 + 출력 태그 표). 주석으로만 있던 그룹 B(섹션 없는 미체크 문서)를 실제로 구현. 구 블록과 인자 5종 출력 대조 일치
- 2026-08-03: 구 `## 차별점` 표 → `## 짝 슬래시` 포인터로 축약 (전체 맵 SSOT = `execute.md` §"워크플로우 맵") + 폐기 `/taskflow:dispatch` 안내 정정(plan 흡수) + `#tag claim` 헤딩 정렬
- 2026-07-29: `{작업명}` 로드 시 `tick: allow` → `pause (by sid, 날짜)` 하강 (본 슬래시의 유일한 mutation). 복원 = `/taskflow:save`
- 2026-07-22: 자동 실행 금지 명문화 — `#tag`·`{작업명}` 미지정 호출은 출력 후 정지
- 2026-07-16: `#tag` 배타 claim·로드 흡수 (구 claim/consume)
- 2026-06-18: cwd 필터 기본 해제 — 인자 없음 = 전 product 잔여 노출
- 2026-06-15: 분배 풀 통합
- 2026-05-14: 신설

## commands/parallel.md

- 2026-05-18: marker 시스템 전체 폐기 (parallel-mode-marker.sh + parallel-reminder.sh + `/taskflow:parallel비활성` 짝 슬래시 일괄 제거) — "단일 응답 내 instruction" 모델로 단순화. Why: marker 60분 활성 + hook 2개 = SSOT 분기·누적 복잡도 + Skill tool 미트리거 한계 (CLAUDE.md §4.4 "장기 관점 추천" 정합).

## commands/plan.md

- 2026-09-28: 강제 hook 표의 공통 차단 3행(V5·V2·V4)을 `references/doc-gate-hooks.md` 로 추출
- 2026-09-22: **`Agent` 호출 시 `model: "opus"` 파라미터 명시 필수화** (신규 §"model 파라미터 명시 필수"). 근거 = frontmatter `model: opus` 단독 신뢰 시 세션 기본 모델(Sonnet 5)로 조용히 대체되는 사례 실측 — 글로벌 `settings.json` `env.CLAUDE_CODE_SUBAGENT_MODEL` 이 원인 후보. Agent 도구 호출 파라미터가 공식 우선순위 최상위라 명시하면 이 경로는 해소된다
- 2026-09-22: **계획 생성 본체를 `taskflow:planner` 서브에이전트로 위임** (신규 `custom-plugin/taskflow/agents/planner.md`, model: opus 고정). main 세션은 인자 해석 후 위임·결과 relay 만 담당. 근거 = 슬래시 frontmatter `model:` 이 턴 단위로만 유효해 §3 승인 대기로 턴이 끊기면 세션 기본 모델로 되돌아갈 수 있다는 점(공식 문서 확인) — 에이전트 정의 단위 `model:` 은 그 위험이 없다
- 2026-09-22: ⑥ 마커에 `계획 생성 모델` self-report 라인 추가 — `model: opus` frontmatter 지정이 턴 단위로만 유효함(공식 문서 확인)에 따라, §3 승인 대기로 턴이 끊긴 뒤 세션 기본 모델로 되돌아갔는지 사후 확인용
- 2026-09-16: **§강제 hook 표 drift 정정 (analyze·plan·execute·review 동시).** 체크리스트 임계 `≥ 30` → 존재 강제(hook SSOT, 2026-09-04 에 5 로 인하된 것을 이 계열 4개가 놓쳤다) · V1 차단 강도 정정(경고다 — "tasks/ 이동 후" 는 차단이 아니라 강등 조건) · 실제로 차단하는 V5(e2e 5점)·V2(참조 출처) 행 추가. 값을 복사해 둔 것이 원인이라 숫자를 지우고 포인터만 남긴다
- 2026-08-05: §파급면·§결함면 발동 축을 **골격 → 변경 성격**으로 이동 (경량 골격에도 필수화, §"파급면·결함면 — 골격 무관 공통" 신설). 근거 = 도입 후 실측 step 23개 중 파급면 보유 8개, 누락 쪽에 룰 근거였던 `image-upload` step-05·06 이 포함(경량 골격이라 섹션 부재) → 재검토 ④·Audit ⑤ 검사식이 공회전. 동반: 결함면에 **회귀·동시성** 2축 추가 (`cold-reviewer` §1 과 1:1) + DoD **검증 명령 행** 필수화 (`step-developer` `TESTS:` ↔ 리뷰어 6축 대조 기준) + Audit ⑤ 2행 추가
- 2026-08-03: step `## 결함면` 추가 (경계값·예외/트랜잭션·타입계약, 해당 시) + 재검토 ④ 결함 체크. 근거 = 반려 지적 208건 중 이 3축이 75건이고 셋 다 `step-developer` 정의에 대응 항목이 없던 유일한 축. 전건 박제 안 함 (반려 2위 = 문서·기록 불일치 58건)
- 2026-07-29: step `## 파급면` 필수화 (read 경로 / 형제 / `해당 없음` 명시) + 재검토 ④ 파급 체크 + Plan Audit ⑤ 커버리지 행
- 2026-05-29: step 스캐폴드 확장
- 2026-05-15: 신설

## commands/retro.md

- 2026-08-03: 구 `## 차별점` 표 → `## 짝 슬래시` 포인터로 축약 (전체 맵 SSOT = `execute.md` §"워크플로우 맵")
- 2026-05-15: 신설

## commands/review.md

- 2026-09-16: 체크리스트 임계 `총합 ≥ 30`(구 `unified) MIN=30` 인용) → **존재 강제**(V4 `v_checklist_count` 의 `MIN` 이 SSOT). hook 은 2026-09-04 에 5 로 내렸는데 taskflow 커맨드 4개가 값을 복사해 둔 채 낡아 있었다. 본 파일은 §강제 hook 표가 없어 V5·V2 행 추가는 비대상 (analyze·plan·execute 만)
- 2026-08-31: **①.5 루프 종료 뒤 적대적 검증 게이트 추가** (`taskflow:adversary` · 배선 SSOT = `code.md`). C·H·M 0 은 종료 후보이지 종료가 아니다 — 리뷰어는 대조 기준에 맞춰 보므로 기준의 틈은 못 본다. 여기 고유는 여전히 수정 주체(본체) 하나뿐
- 2026-08-27: **①.5 를 1회 판정 → 루프로 승격 + 리뷰어 2인 병렬.** 1회 판정의 근거("사람이 결과를 보고 정한다")는 바로 위 문단이 실측으로 부정한 그 전제였다. 그대로 두는 동안 사람 경로만 리뷰어 1인·1회로 남아, 코드를 제대로 검증하려면 `/taskflow:tick`·`/taskflow:code` 로 새는 구조였다. spawn 규약 = `watch.md` §"코드 축" / 루프 제어 = `code.md` — 여기 고유는 수정 주체(본체)뿐
- 2026-08-03: 구 `## 차별점` 표 → `## 짝 슬래시` 포인터로 축약 (전체 맵 SSOT = `execute.md` §"워크플로우 맵") + Self-Critique "≥ 20" 4곳 제거 (당시 게이트 = 문서 총합 ≥ 30 — **그 값은 2026-09-04 에 인하됐다**. 현행 하한은 hook 이 SSOT)
- 2026-07-31: **①.5 cold 판정 추가** (코드 변경 시) — self-critique 만으로는 자기가 쓴 코드의 결함이 안 보인다. `simplify` 앞에 두는 것이 필수(뒤에 두면 리뷰 대상이 리뷰 중에 움직인다). 1회 판정만 — 클린까지 반복은 무인 경로 소관
- 2026-05-15: 신설

## commands/save.md

- 2026-08-03: 구 `## 차별점` 표 → `## 짝 슬래시` 포인터로 축약 (전체 맵 SSOT = `execute.md` §"워크플로우 맵") + load 필터 서술 정정(Status: Partial → 잔여 미체크 ≥1, Status 무관) + 하드 줄번호 제거
- 2026-07-29: 발주문서(`## 원본 추적`) 보유 task 가 Done 되면 원본 경로에 `{yyyy-mm-dd}-통합사이드이펙트.md` 생성. 0건이면 미생성
- 2026-07-29: 무인 마커 복원 (`pause` → `allow`) — 본 세션 sid 것만, Done 은 `tasks/` 이동 전에
- 2026-07-16: 즉시 이동 모드 흡수 (`save now` — 구 `/taskflow:done`)
- 2026-07-09: 정착 주체 정정
- 2026-06-15: 분배 태그 정리 (DISPATCH)
- 2026-05-14: 신설

## commands/survey.md

- 2026-08-06: working/ 스캔 루트를 날짜 폴더(YYYYMMDD)로 한정 — backlog/·dispatch/ 등 비-날짜 폴더 제외 (선행 `working-scan.sh` a7081c6 · `working-lifecycle.sh` 7a5512a 와 동일 축)
- 2026-08-03: 구 `## 차별점` 표 → `## 짝 슬래시` 포인터로 축약 (전체 맵 SSOT = `execute.md` §"워크플로우 맵")
- 2026-06-09: 신설

## commands/sweep.md

- 2026-09-04: 신설. 초안은 순회 도구를 자체 구현했으나 콜드 리뷰 2라운드 + 적대적 검증이 안전 판정을 세 번 뚫었고, 그 과정에서 대상 레포 `tools/regression/` 이 같은 문제를 이미 더 정확히 풀어둔 것을 발견해 **자체 구현을 폐기하고 wrapper 로 전환**했다.

## commands/tick-loop.md

- 2026-08-04: **`/taskflow:tick-team` 폐기 흡수 (§3 사용자 승인).** 병렬 축은 본 커맨드의 슬롯(독립 프로세스)이 이미 대체하고 있었고, 4축 대조 3축 열세(워커 단위·leader 컨텍스트 누적·장애 격리)가 근거. 대조표는 §"왜 `tick-team` 이 없어졌나" 로 남겨 재제안을 막는다. tick-team 이 갖고 있던 SSOT 2개(`하니스 자동 상속`·`카탈로그 미등재 fallback`)는 `tick.md` 로 이관
- 2026-07-28: graceful stop — 진행 중 tick 을 완주시키고 다음 iteration 만 막는다. 즉시 중단 = `stop --now`. 시그널 대신 플래그 파일
- 2026-07-28: 병렬 슬롯 — `tick-loop <간격> <N>`, 상태를 `state/tick-loop/{슬롯}.*` 로 분리. 상한 `min(16, cores−2)`
- 2026-07-28: 자식 kill 시 루프 잔존 픽스 (exit ≥128 break, `trap INT TERM`, `stop` 이 자식 먼저 kill)
- 2026-07-28: 신설 — `/loop` 의 컨텍스트 누적(실측 5.1배) 대안. 매 iteration 새 프로세스 + detach

## commands/tick.md

- 2026-08-31: **리뷰 루프 지적 0건 뒤에 적대적 검증 게이트 추가** (`taskflow:adversary` · 캡 2회 · 배선 SSOT = `code.md`). 리뷰어는 그 step 의 대조 기준 안에서만 보므로 기준의 틈은 기준을 지키는 역할이 볼 수 없다 — 무인 경로엔 결과를 보는 사람 눈도 없어 이 자리가 §2-bis 2 가 샜던 지점이다. `BROKEN` 재현물은 반려 블록에 그대로 붙여 다음 tick 이 이어받는다
- 2026-08-27: 리뷰 루프 spawn 을 `watch.md` §"코드 축" 포인터로 축약 — 계약 SSOT 를 watch 로 선언해놓고 바로 아래에서 `subagent_type` 을 다시 적고 있었고, 그게 리뷰어 2인화가 tick 에 전파되지 않은 원인이었다. fallback 표·SSOT 표도 리뷰어 2인으로 갱신
- 2026-08-10: **리뷰어도 `sonnet` 으로 하향** (사용자 지시). 08-06 개발자 하향 이후 남아 있던 비대칭이 사라져 tick 두 Agent 모두 sonnet 이다. **관측 지표에 머지 후 결함을 추가한다** — 반려 라운드 수만 보면 리뷰가 느슨해져 라운드가 줄어든 것을 개선으로 오독한다 (하향의 실패 모드는 "라운드 증가" 가 아니라 "조용한 통과"). 되돌림 = `cold-reviewer.md:5` 1줄
- 2026-08-06: **개발자만 `sonnet` 으로 하향** (리뷰어는 `opus` 유지 — 08-10 에 리뷰어도 하향되어 종료). 07-31 의 opus 고정은 계획↔개발↔리뷰 판정축이 정렬되기 전 판단이었고, `78f0a8d`(08-03)로 `step-developer` 가 `cold-reviewer` 판정축을 작성 기준으로 선반영하면서 전제가 바뀌었다. 정렬 이후 반려 실측은 아직 0건 — **하향 근거도 유지 근거도 없는 상태에서 측정을 택했다.** 판정 지표 = 반려 라운드 수(`working_rejections`), 관측 대상 = 08-06 athena cdn-purge step-01~09(성격 분산). 라운드가 유의미하게 늘면 되돌린다
- 2026-07-31: 반려 재작업 시 `reset --soft` 로 커밋을 되돌리는 안 **검토 후 채택 안 함** (2-bis 2에 사유 명시). 근거 = (a) `머지 전 리뷰 포인트` 기록 실측 보유율 0/20 이라 base 해시도 안 남을 공산이 크고 (b) 커밋 지저분함은 가역이라 PR squash 로 사후 해결되며 (c) 무인 루프는 커밋 이력이 유일한 추적 수단
- 2026-07-31: 개발자도 전용 정의(`step-developer`)로 분리 + **두 Agent `model: opus` 명시**. `tick-loop.sh` 세션 기본값이 sonnet 이라 모델 생략 시 무인 경로에서만 sonnet 을 상속하던 갭을 막는다. 커밋 주체 = 본체(개발 Agent 가 중간 커밋하면 리뷰어에게 빈 diff 가 간다)
- 2026-07-31: **개발도 Agent 위임** (본체는 지휘·기록·상태 전이만) + 리뷰어를 `cold-reviewer` 전용 정의로 수렴. 개발 Agent 는 `SendMessage` 로 warm 유지(라운드마다 재구축 회피), 리뷰어만 매 라운드 cold 신규. `isolation: worktree` 금지 — 본체 worktree 밖에 커밋이 쌓여 머지 사다리가 어긋난다
- 2026-07-30: **review = cold Agent 루프(지적 0건까지, 5회 한도)로 교체** + verify 를 리뷰 뒤로 이동. 자기검열(`/taskflow:review` = Self-Critique+simplify)만으로 `ReadyToMerge` 를 붙여 watch 가 첫 독립 판정을 하던 구조가 반려 왕복의 원인이었다. 계약 SSOT = `watch.md` §"코드 축". 사람 경로(`execute.md`)는 무변경
- 2026-07-29: `pause` 마커 값 + `allow ↔ pause` 폐쇄 전이. `deny` 와 값을 분리(복원 시 무인 범위 확대 방지)
- 2026-07-29: 반려 소비 범위 = 지적 + 그 심볼의 호출부 전건. **"미해소 체크박스 그것뿐" 철회**
- 2026-07-29: EC2 조회계 SSM 을 승인 없이 허용 (변경계·판정 불가는 fail-closed 유지)
- 2026-07-28: 신선도 필터 5분 — claim 후보만 적용, 완료 게이트는 미적용
- 2026-07-28: 반려 소비 모드 (2-bis 2) — 착수 전 반려 검사 후 worktree 재사용. 상태 값은 늘리지 않음
- 2026-07-28: 무인 허용 마커 화이트리스트 (`tick: allow`). 인자 명시 호출은 면제
- 2026-07-23: 신설 — step 단위 ReadyToMerge + 완료 게이트 재설계

## commands/verify.md

- 2026-08-03: 구 `## 차별점` 표 → `## 짝 슬래시` 포인터로 축약 (전체 맵 SSOT = `execute.md` §"워크플로우 맵") + `verify + review` 포인터 리터럴 정렬
- 2026-05-15: 신설

## commands/watch.md

- 2026-09-10: **§"코드 축" 리뷰어 입력에 `BASELINE` 동봉을 추가** (무인 코드리뷰 계약 SSOT 이므로 `tick` 도 상속). 없으면 리뷰어가 덮는 명령을 스스로 찾고, 그 탐색이 전량 스위트로 넓히려는 유인이 된다 — 이 환경에서 그건 실 테이블을 갈아엎는다. 부재 시엔 **부재를 명시**한다(조용히 비우지 않는다). 배선 SSOT = `code.md` §"기준선을 교차 확인한다"
- 2026-08-31: **적대적 검증 게이트(`taskflow:adversary`)는 watch 에서 돌리지 않음을 명시.** 게이트는 클린을 만든 루프의 종료 게이트라 생산 경로(`code`·`tick`·`review`)에만 붙는다 — 재확인 자리에 red-team 을 또 붙이면 같은 코드에 두 번 붙고, 없애려던 왕복이 되살아난다 (배선 SSOT = `code.md`)
- 2026-08-27: **리뷰어 1인(구 `cold-reviewer`) → 2인 병렬(`reviewer-correctness`·`reviewer-design`).** 2026-08-19 축 분리가 agent 정의에만 반영되고 호출부 4곳이 따라오지 않아 전 경로가 1인 7축 한 패스로 돌고 있었다(§6 얕아짐 = 분리 사유 그대로 재발). 반환 **합본 규칙을 본 절에 신설** — 2인을 띄우는 모든 경로가 공유하므로 루프 제어(`code.md`)가 아니라 규약 쪽에 둔다
- 2026-08-03: **681 → 601줄 감축 + SSOT 2건 이관.** `## cwd 에 국한되지 않는다` = 무인 계열 공통 cwd 규약 SSOT 로 **선언**(tick 은 포인터), `## 카탈로그 미등재 fallback` 은 반대로 **내보냄**(slash·agent 공통 — 2026-08-04 tick-team 폐기로 `tick.md` 로 재이관). 중복 제거 = worktree 판별 awk 2벌→1벌 / "보유율 0/20" 3회→1회 / 반려 블록 예시 2곳→1곳(양식 SSOT = 본 파일) / 출력 예 53줄→대표 3블록. 판정 표·계약은 전건 보존, 삭감분은 Why 산문뿐. `### D2 순서` 를 헤딩으로 승격(포인터 해결용)
- 2026-07-31: 리뷰어를 **`cold-reviewer` 전용 agent 정의로 수렴** — 리뷰 관점·판정축·반환 양식·수정 불가(Edit/Write 부재)가 정의에 박히고, 본체가 조립하는 것은 diff+DoD 뿐. 매 spawn 프롬프트 재조립이 곧 리뷰 편차라는 §"재확인" 문단의 원인을 제거
- 2026-07-30: §"코드 축 — 변경분 리뷰" 를 **무인 코드리뷰 계약 SSOT** 로 명시 (tick 리뷰 루프가 같은 계약을 포인터 참조). B 트랙 동작 무변경 — tick 이 클린을 만든 뒤의 **재확인** 성격만 명문화
- 2026-07-29: 죽은 `tick: pause` → `allow` 회수 (C 트랙 게이트 밖). mutation 경계 3→4개
- 2026-07-29: B 트랙 = 리뷰 선행 + 머지 사다리 (L1 ff-only → L2 범위 cherry-pick → L3 non-merge 개별 → L4 보고). **선행 필터(반려 있으면 리뷰 skip) 철회**
- 2026-07-29: G2 사전조사 첨부 + Status drift 보수 채택(어느 줄에라도 `NeedsDecision`/`Done` 이면 막는 쪽) + orphan lock 매 iteration 제거
- 2026-07-29: 문서 단위 lock (`state/watch/locks/`). **인스턴스 통째 직렬화 철회** — 다른 문서를 보는 watch 까지 막혔다
- 2026-07-29: `watch-snapshot.sh` lib 로드 판정을 변수 존재 → 함수 존재(`declare -F`)로 수정
- 2026-07-29: C 트랙 신설 — 1h+ 무진행에 tick claim 게이트(G1~G4/OK) 적용해 첫 실패 게이트만 제거. 나열식 보고는 채택 안 함(실측 13건 중 11건이 OK 라 진짜 병목이 묻힌다)
- 2026-07-28: 신선도 필터 5분 (`WATCH_MIN_AGE_SEC`). `find -mmin` 절단 대신 값 유지 방식
- 2026-07-28: 반려 왕복 정합 — 반려 보고를 `tick: allow` 마커로 분기, 반려 step 의 worktree·커밋 보존
- 2026-07-28: repo별 착지 브랜치 정책 + cwd 비종속 (`git -C` 만, `cd` 금지)
- 2026-07-28: 해소를 독립 B 트랙으로 분리. **A 하위 단계 배치 철회** — `ReadyToMerge` 가 스냅샷에 박혀 있어 머지 대상이 영구 0건이 됐다
- 2026-07-28: 축별 검증(코드=리뷰 / 문서=정합성) + `ReadyToMerge` 자동 해소. read-only 계약 해제
- 2026-07-27: 신설 — 스냅샷 diff 기반 변경분 검증 + sessions 관측 모드

## commands/debate.md

- 2026-09-28: 스킬 본문을 재수록하던 동작·팀 구성·spawn 트리·비용·Skip 표를 걷어내고 스킬 포인터만 남김 (116 → 63줄)
