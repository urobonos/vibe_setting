"""승인 판정 단위 대조 — is_yes(발화 전체가 승인 대답인가) · approval_check(시각 순서·조각·사유). 3차 검수 재현 포함."""
import json
import os
import sys
import subprocess
import tempfile
import time

sys.stdout.reconfigure(encoding="utf-8")
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import server_common as sc  # noqa: E402

YES = ["예", "네", "넵", "ㅇㅇ", "ok", "Yes", "진행", "진행해 주세요", "네 진행해주세요", "예 진행", "승인합니다",
       "장영환 승인 kr_web001 예", "kr_web001 진행해", "진행 부탁드립니다", "실행", "시작합니다", "ok 진행",
       "test-approver yes", "네 실행", "실행해 주세요"]
NO = ["kr_web001 배포 진행 상황 확인해줘", "web001 승인 대기 건수 세줘", "web001 배치 진행 중인지 확인해줘",
      "web001 로그 파일 네 개만 봐줘", "web001 진행 안 해", "아직 승인 안 났어요, 기다려 주세요",
      "kr_web001 nginx 예전 설정이랑 비교해줘", "look at kr_web001 nginx config", "kr_web001 nginx 설정 봐줘",
      "진행하지 마", "네, 근데 잠깐만요", "ok but stop", "아니요", "실행 중인 프로세스 보여줘", "예시 보여줘", "",
      # 4차 검수: 거절·되묻기 · 다른 일을 시키는 「…실행」「…시작」
      "네, 취소해 주세요", "ok cancel", "yes abort", "네 그만하세요", "네, 진행하지 말아 주세요", "네?", "진행?",
      "작업 취소 진행해 주세요", "never mind ok", "테스트 먼저 실행", "백업부터 시작",
      "kr_web001 디스크 조회 스크립트 실행해줘"]

fail = 0
for s in YES:
    if not sc.is_yes(s):
        fail += 1
        print("MISS  ", s)
for s in NO:
    if sc.is_yes(s):
        fail += 1
        print("FALSE+", repr(s))


def check(label, got, want):
    global fail
    if got != want:
        fail += 1
        print("FAIL  ", label, got, "!=", want)


with tempfile.TemporaryDirectory() as st:
    now = time.time()
    rows = [(now - 7200, "kr_web001 예 진행"),                       # 60분 밖
            (now - 600, "kr_web001 디스크 조회 스크립트 실행해줘"),   # 요청 — 스크립트 쓰기 전
            (now - 300, "kr_web001 nginx 예전 설정이랑 비교해줘"),
            (now - 60, "장영환 승인 kr_web001 예")]
    with open(os.path.join(st, "prompts.jsonl"), "w", encoding="utf-8") as f:
        f.writelines(json.dumps({"t": t, "p": p}, ensure_ascii=False) + "\n" for t, p in rows)
    script_t = now - 400
    ac = sc.approval_check
    check("after-script", ac(st, "장영환 승인 kr_web001 예", script_t)[1], "")
    check("fragment", ac(st, "승인 kr_web001 예", script_t)[1], "")
    check("request-before-script", ac(st, "kr_web001 디스크 조회 스크립트 실행해줘", script_t), (None, "BEFORE SCRIPT"))
    check("request-no-script-order", ac(st, "kr_web001 디스크 조회 스크립트 실행해줘", 0), (None, "NOT A YES"))
    check("cut-word", ac(st, "kr_web001 nginx 예", script_t), (None, "NOT A YES"))
    check("too-old", ac(st, "kr_web001 예 진행", 0), (None, "NOT FOUND"))
    check("made-up", ac(st, "안성민 승인 예", script_t), (None, "NOT FOUND"))
    check("short", ac(st, "예", script_t), (None, "NOT FOUND"))
    check("script-edited", ac(st, "장영환 승인 kr_web001 예", now - 10), (None, "BEFORE SCRIPT"))

# 비대화 세션(claude -p·SDK): 판정 함수 + 접속층이 승인 대조 전에 12 UNATTENDED 로 멈춘다(대조군: 대화형은 NOT FOUND)
for env, want in (({"CLAUDE_CODE_SESSION_ATTENDED": "0"}, True), ({"CLAUDE_CODE_ENTRYPOINT": "sdk-cli"}, True),
                  ({"CLAUDE_CODE_SESSION_ATTENDED": "1", "CLAUDE_CODE_ENTRYPOINT": "cli"}, False), ({}, False)):
    keep = {k: os.environ.pop(k, None) for k in ("CLAUDE_CODE_SESSION_ATTENDED", "CLAUDE_CODE_ENTRYPOINT")}
    os.environ.update(env)
    check(f"unattended {env}", sc.unattended(), want)
    for k, v in keep.items():
        os.environ.pop(k, None)
        if v is not None:
            os.environ[k] = v
RUN = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "server_run.py")
with tempfile.TemporaryDirectory() as d:
    sec, st = os.path.join(d, "sec"), os.path.join(d, "st")
    os.makedirs(sec)
    with open(os.path.join(sec, "servers.tsv"), "w", encoding="utf-8") as f:
        f.write("\t".join(["t", "hc3", "127.0.0.1", "2222", "su", "dev"]) + "\n")
    scr = os.path.join(d, "s.sh")
    with open(scr, "w", encoding="utf-8", newline="\n") as f:
        f.write("uname -a\n")
    for att, want in (("0", "APPROVAL UNATTENDED"), ("1", "APPROVAL NOT FOUND")):
        env = dict(os.environ, CLAUDE_CODE_SESSION_ATTENDED=att, CLAUDE_CODE_ENTRYPOINT="cli")
        r = subprocess.run([sys.executable, RUN, "t", scr, "--secrets-dir", sec, "--state-dir", st,
                            "--approval", "네 진행합니다"], env=env, capture_output=True, text=True, encoding="utf-8")
        check(f"run attended={att}", (r.returncode, want in r.stdout + r.stderr), (12, True))

n = len(YES) + len(NO) + 9 + 4 + 2
print(f"approval cases {n} fail {fail}")
sys.exit(1 if fail else 0)
