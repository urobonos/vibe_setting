# CHANGELOG — server

## 0.1.0 — 2026-11-24
- 신설. 인계 묶음(2026-11-23) 맥 전용 실행기(pw_get.sh·run_one_nt.sh·run_su3.exp)를 Windows 에서 도는 paramiko 접속층으로 대체.
- `bin/server_run.py`: 대장 이름 기반 접속, 인증 1회·실패·불확실 시 잠금, 인증 단계 동안만 있는 인증 중 표시(O_EXCL + OS 잠금으로
  주인 생존 판정, Windows 열기·지우기 경합은 1초 재시도, 주인 잠금을 못 쥐면 표시를 거두고 10)로 동시 인증 차단, 승인 = 최근 사용자 발화 대조 + 스크립트를 마지막으로
  고친 뒤 발화 + 발화 전체가 승인 대답(부정·취소·되묻기 없음, 낱말 위치, 「실행·시작」은 단독), 사람 없는 세션(`claude -p`·SDK)은
  승인 대조 전 12, 시작·끝 실행 기록, 호스트 키 지문 고정(지문은 사용자가
  붙여 넣어야 등록), 비밀번호 방식 사전 확인(auth none — 안 받는 서버엔 비밀번호를 보내지 않음), 비밀번호 변경 프롬프트에는
  응답하지 않음, 재시도 허용 60분·실행 끝에 소멸.
- `bin/server_lint.py`: 셸 낱말 분석 기반 읽기 조회 금지 패턴 검사($( )·백틱·산술 안 $( )·bash -c·su -c·eval·find -exec·xargs·
  awk·function 본문까지, sort -o 묶음 옵션, sed w).
- `bin/server_common.py`: 대장(UTF-8·포트 범위 검사)·잠금·재시도 허용·발화 기록·승인 대조·hook.php URL 정규화 공용.
  `bin/set_secret.ps1`: 사용자 비밀 입력(UTF-8, BOM 없음).
- hook: PreToolUse 가드(R1 비밀·대장, *.pw·*.cnf·*.{pw,cnf} 와일드카드, 작업 폴더·cd 기준 상대 경로 · R2 상태 파일·
  판정기·공용 모듈 직접 실행(경로·모듈 이름·해석기와 함께 쓴 잠금·승인 함수 이름) ·
  R3 우회 접속, 대장을 못 읽으면 접속 도구 전부 차단 · R4 대장·잠금 위치 인자 · R5 hook.php URL 변형 포함),
  UserPromptSubmit 발화 기록 + 「<이름> 다시」 정확 일치 해제(실행 중인 인증 중 표시는 건드리지 않음, 비대화 세션 `claude -p`·SDK 는
  기록·해제 안 함). 두 hook 공용 `hooks/server-py.sh`.
- 스킬: `rules`, `run`.
- 미지원: 이미지 서버(OpenSSH 5.3) — paramiko 5.1 에 ssh-rsa·sha1 kex 없음(실측).
