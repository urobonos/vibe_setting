# CHANGELOG — server

## 0.1.0 — 2026-11-24
- 신설. 인계 묶음(2026-11-23) 맥 전용 실행기(pw_get.sh·run_one_nt.sh·run_su3.exp)를 Windows 에서 도는 paramiko 접속층으로 대체.
- `bin/server_run.py`: 대장 이름 기반 접속, 인증 1회·실패·불확실 시 잠금, 인증 중 표시(O_EXCL)로 동시 실행 차단,
  승인 문구를 최근 사용자 발화와 대조, 시작·끝 실행 기록, 호스트 키 지문 고정, 비밀번호 변경 프롬프트에는 응답하지 않음.
- `bin/server_lint.py`: 셸 낱말 분석 기반 읽기 조회 금지 패턴 검사($( )·백틱·bash -c·su -c·eval·find -exec·xargs·awk 안까지).
- `bin/server_common.py`: 대장·잠금·재시도 허용·발화 기록 공용. `bin/set_secret.ps1`: 사용자 비밀 입력(UTF-8, BOM 없음).
- hook: PreToolUse 가드(R1 비밀·대장 · R2 상태 파일 · R3 우회 접속 · R4 대장·잠금 위치 변경 · R5 hook.php URL 변형 포함),
  UserPromptSubmit 발화 기록 + 「<이름> 다시」 정확 일치 해제.
- 스킬: `rules`, `run`.
- 미지원: 이미지 서버(OpenSSH 5.3) — paramiko 5.1 에 ssh-rsa·sha1 kex 없음(실측).
