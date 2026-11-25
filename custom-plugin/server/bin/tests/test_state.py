"""인증 중 표시(attempt) 경합 시험 — 임시 폴더만 쓴다. usage: py -3 bin/tests/test_state.py"""
import os
import sys
import tempfile

sys.stdout.reconfigure(encoding="utf-8")
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import server_common as sc  # noqa: E402

fail = n = 0


def check(label, got, want):
    global fail, n
    n += 1
    if got != want:
        fail += 1
        print("FAIL  ", label, got, "!=", want)


with tempfile.TemporaryDirectory() as st:
    path = os.path.join(st, "attempt")
    # 정상: 표시를 만들고 주인 잠금을 쥔다 → 살아 있음, 끝나면 사라짐
    fd = sc.begin_attempt(st, "kr_web001")
    check("begin ok", fd is not None, True)
    check("alive while held", sc.attempt_alive(st), True)
    check("second begin", sc.begin_attempt(st, "kr_web002"), None)
    sc.end_attempt(st, fd)
    check("end removes", os.path.exists(path), False)

    # 주인 잠금을 끝내 못 쥠(다른 쪽의 주인 확인이 계속 쥐고 있음) → 표시를 거두고 None. 잠금 없이 인증으로 가지 않는다
    real = sc._try_lock
    sc._try_lock = lambda fd: False
    try:
        check("no owner lock -> None", sc.begin_attempt(st, "kr_web001"), None)
    finally:
        sc._try_lock = real
    check("no owner lock -> marker gone", os.path.exists(path), False)

    # 몇 번 실패한 뒤 쥐면 그대로 진행(재시도)
    tries = {"n": 0}

    def flaky(fd):
        tries["n"] += 1
        return tries["n"] > 3 and real(fd)
    sc._try_lock = flaky
    try:
        fd = sc.begin_attempt(st, "kr_web001")
    finally:
        sc._try_lock = real
    check("lock after retries", fd is not None and sc.attempt_alive(st), True)
    check("row written", sc.read_attempt(st)[0], "kr_web001")
    sc.end_attempt(st, fd)

print(f"state cases {n} fail {fail}")
sys.exit(1 if fail else 0)
