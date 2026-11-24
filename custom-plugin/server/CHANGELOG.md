# CHANGELOG — server

## 0.1.0 — 2026-11-24
- 신설. 인계 묶음(2026-11-23) 맥 전용 실행기(pw_get.sh·run_one_nt.sh·run_su3.exp)를 Windows 에서 도는 paramiko 접속층으로 대체.
- `bin/server_run.py`: 대장 이름 기반 접속, 인증 1회·실패 시 잠금, 읽기 조회 금지 패턴 검사, 승인 문구 필수·실행 기록, 호스트 키 지문 고정.
- hook: PreToolUse 가드(R1 비밀 파일 · R2 잠금 조작 · R3 우회 접속 · R4 대장·잠금 위치 변경 · R5 hook.php URL), UserPromptSubmit 잠금 해제.
- 스킬: `rules`, `run`.
- 미지원: 이미지 서버(OpenSSH 5.3) — paramiko 5.1 에 ssh-rsa·sha1 kex 없음(실측).
