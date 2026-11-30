#!/usr/bin/env bash
# worktree-enforce.sh Bash 모드 — 같은 명령 안 단독 리터럴 대입 변수 치환(bash-mutation-parse.py literal_vars) 검증.
#
# 통과 케이스가 대조군이다. 차단 케이스는 값을 면제 경로 D 로 고정하고 형태만 바꾼다 —
# 차단 사유가 경로가 아니라 "믿을 수 없는 형태" 임을 가른다. 통과 케이스가 2 면 파서가 안 붙은 것이다.
set -uo pipefail

HOOK="${1:-$(cd "$(dirname "$0")/.." && pwd)/worktree-enforce.sh}"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
check() {
  if [ "$2" = "$3" ]; then printf '   PASS %s (exit=%s)\n' "$1" "$3"; pass=$((pass+1))
  else printf '   FAIL %s — 기대 exit=%s 실제 exit=%s\n' "$1" "$2" "$3"; fail=$((fail+1)); fi
}

# cwd = 비면제 git 레포. 미해석이면 cwd 기준으로 떨어져 차단된다
A="$TMP/repo-a"; mkdir -p "$A/src"
git -C "$A" init -q 2>/dev/null
printf 'x\n' > "$A/src/f.txt"
git -C "$A" add src/f.txt 2>/dev/null
git -C "$A" -c user.email=t@t -c user.name=t commit -qm init 2>/dev/null
D="$TMP/h/.claude/docs/x"          # */.claude/docs/* 면제 매칭

run_bash() { # $1 명령
  local cmd; cmd=$(python -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$1")
  printf '{"session_id":"wtvl-1","tool_name":"Bash","cwd":"%s","tool_input":{"command":%s}}' "$A" "$cmd" \
  | (cd "$A" && bash "$HOOK") > "$TMP/o.txt" 2>&1
  echo $?
}

echo "== 통과 — 단독 리터럴 대입 (대조군) =="
check "① N=D; mkdir -p \$N/lib"            0 "$(run_bash "N=$D; mkdir -p \$N/lib")"
check "② \"\${N}/lib\""                     0 "$(run_bash "N=$D; mkdir -p \"\${N}/lib\"")"
check "③ N=D && touch \"\$N/a\""            0 "$(run_bash "N=$D && touch \"\$N/a\"")"
check "⑯ 리다이렉트 > \$D/run.log"           0 "$(run_bash "D=$D; echo hi > \$D/run.log")"
check "㉒ 자식 셸 실행 뒤 리다이렉트"        0 "$(run_bash "N=$D; bash x.sh > \$N/out")"

echo "== 차단 — 치환 후 레포 경로 =="
check "④ N=레포 경로"                        2 "$(run_bash "N=$A/src; mkdir \$N/x")"

echo "== 차단 — 믿을 수 없는 형태 (값은 면제 경로 D) =="
check "⑤ false || N=D"                       2 "$(run_bash "false || N=$D; mkdir \$N/a")"
check "⑥ read N"                             2 "$(run_bash "N=$D; read N; mkdir \$N/a")"
check "⑦ 제어 예약어 for"                    2 "$(run_bash "N=$D; for N in a; do :; done; mkdir \$N/a")"
check "⑧ 재대입"                             2 "$(run_bash "N=$D; N=$A; mkdir \$N/a")"
check "⑨ 사용이 대입보다 먼저"               2 "$(run_bash "mkdir \$N/a; N=$D")"
check "⑩ 서브셸 ( :; N=D ) — 괄호 깊이"      2 "$(run_bash "( :; N=$D ); mkdir \$N/a")"
check "⑪ source"                             2 "$(run_bash "N=$D; source x.sh; mkdir \$N/a")"
check "⑫ 값에 .."                            2 "$(run_bash "N=$D/../../../repo-a; mkdir \$N/a")"
check "⑬ env-prefix N=D mkdir"               2 "$(run_bash "N=$D mkdir \$N/a")"
check "⑭ 값에 \$HOME"                        2 "$(run_bash "N=\$HOME/.claude/docs/x; mkdir \$N/a")"
check "⑮ 명령 치환 S=\$(pwd)"                2 "$(run_bash "S=\$(pwd); mkdir \$S/a")"
check "⑰ 작은따옴표 '\$N/b'"                 2 "$(run_bash "N=$D; echo x > '\$N/b'")"
check "⑱ 이스케이프 \\\$N/b"                 2 "$(run_bash "N=$D; echo x > \\\$N/b")"
check "⑲ if/then 안 대입"                    2 "$(run_bash "if true; then
N=$D
fi; mkdir \$N/a")"
check "⑳ \$(N=D) 안쪽 대입"                  2 "$(run_bash "echo \$(N=$D); mkdir \$N/a")"
check "㉑ \$N_x (다른 이름)"                 2 "$(run_bash "N=$D; mkdir \$N_x/a")"
check "㉓ \${N:-x} (연산자 전개)"            2 "$(run_bash "N=$D; mkdir \${N:-x}/b")"

echo "== 차단 — 이름 토큰 없이 값을 바꾸는 경로 (리뷰 재현분) =="
check "㉔ IFS 대입 (단어 분리)"                     2 "$(run_bash "IFS=/; N=$D; touch \$N")"
check "㉕ \$_ 마지막 인자"                   2 "$(run_bash "_=$D; true $A/src; touch \$_/p")"
check "㉖ PWD ← cd"                          2 "$(run_bash "PWD=$D; cd $A/src; touch \$PWD/p")"
check "㉗ OLDPWD ← cd"                       2 "$(run_bash "OLDPWD=$D; cd $A/src; cd /; touch \$OLDPWD/p")"
check "㉘ builtin read (REPLY)"                      2 "$(run_bash "REPLY=$D; read < $A/src/f.txt; touch \$REPLY/r")"
check "㉙ builtin mapfile (MAPFILE)"                 2 "$(run_bash "MAPFILE=$D; mapfile < $A/src/f.txt; touch \$MAPFILE.m")"
check "㉚ builtin getopts (OPTARG)"                  2 "$(run_bash "OPTARG=$D; getopts a: o -a $A/src; touch \$OPTARG/g")"
check "㉛ declare \$x= 간접"                 2 "$(run_bash "N=$D; x=N; declare \$x=$A/src; touch \$N/d")"
check "㉜ printf -v \$x 간접"                2 "$(run_bash "N=$D; x=N; printf -v \$x %s $A/src; touch \$N/p")"
check "㉝ declare N\$z= 이름 일부 전개"       2 "$(run_bash "N=$D; declare N\$z=$A/src; touch \$N/d")"
check "㉞ nameref declare -n R=N"            2 "$(run_bash "N=$D; declare -n R=N; R=$A/src; touch \$N/n")"
check "㉟ builtin command · source"                    2 "$(run_bash "N=$D; command source $A/src/s.sh; touch \$N/c")"
check "㊱ builtin ."                         2 "$(run_bash "N=$D; builtin . $A/src/s.sh; touch \$N/b")"
check "㊲ builtin eval \$x="                 2 "$(run_bash "N=$D; x=N; builtin eval \$x=$A/src; touch \$N/e")"
check "㊳ 배열 첨자 산술 a[N=5]"             2 "$(run_bash "N=$D; a[N=5]=1; mkdir \$N/a")"
check "㊴ 부분 문자열 산술 \${a:\$x=1}"       2 "$(run_bash "N=$D; echo \${a:\$x=1}; mkdir \$N/a")"
check "㊵ 값에 glob (리터럴 경로가 없어 git 확인을 비껴감)" 2 "$(run_bash "N=$TMP/rep?-a/src; mkdir \$N/a")"
check "㊶ trap \$x (환경 변수 간접)"     2 "$(run_bash "N=$D; trap \$x DEBUG; mkdir \$N/a")"

check "㊷ BASHPID (셸이 다시 씀 · BASH 접두)" 2 "$(run_bash "BASHPID=$D; mkdir -p \$BASHPID/a")"
check "㊸ BASH_COMMAND (BASH 접두)"          2 "$(run_bash "BASH_COMMAND=$D; mkdir -p \$BASH_COMMAND/a")"
check "㊹ 복합 대입 첨자 산술 a=([N\"\"1=7]=1)" 2 "$(run_bash "N1=$D; a=([N\"\"1=7]=1); touch \$N1.q")"
check "㊺ test -v a\[x\] 첨자 산술"          2 "$(run_bash "N1=$D; x=N\${e}1=7; test -v a\[x\]; touch \$N1.t")"
check "㊻ wait -p \$x (빈 전개로 이름 이어 붙임)" 2 "$(run_bash "N1=$D; x=N\${e}1; sleep 0 & wait -p \$x; touch \$N1.w")"
check "㊼ read N\"\"1 (빈 따옴표로 이름 이어 붙임)" 2 "$(run_bash "N1=$D; echo; touch \$N1.r; read N\"\"1 < x")"
check "㊽ 남은 \$ 전개 (\$e)"                 2 "$(run_bash "N=$D; echo \$e; mkdir \$N/a")"

echo "== 통과 — 과잉 차단이 아니어야 하는 정상 사용 =="
check "㊾ printf (-v 없음) > \$N/a.md"        0 "$(run_bash "N=$D; printf \"%s\n\" x > \$N/a.md")"
check "㊿ 경로 안 IFS 글자 NOTIFS.md"         0 "$(run_bash "N=$D; mkdir -p \$N; echo done > \$N/NOTIFS.md")"
check "51 cd 뒤 절대 대상"                    0 "$(run_bash "N=$D; cd $A && mkdir -p \$N/c")"

echo "== 차단 — 전개 · glob 으로 만든 명령 이름 (3차 리뷰 재현분) =="
check "52 중괄호 전개 {export,}"              2 "$(run_bash "N=$D; {export,} Y=1; touch \$N/br")"
check "53 {declare,} N{1,}="                 2 "$(run_bash "N1=$D; {declare,} N{1,}=$A/src; touch \$N1/dc")"
check "54 glob 명령 이름 expor?"             2 "$(run_bash "N=$D; expor? Y=1; touch \$N/gl")"
check "55 N{1..1} 순차 전개 + test -v"       2 "$(run_bash "N1=$D; {test,} -v a\[N{1..1}=7\]; touch \$N1.t2")"
check "56 리다이렉트 뒤 명령 자리 >x export" 2 "$(run_bash "N=$D; >x export Y=1; touch \$N/rr")"

echo "== 통과 — 인자 자리 builtin 낱말 · fd 리다이렉트 =="
check "57 npm test > \$N/log"                 0 "$(run_bash "N=$D; npm test > \$N/log")"
check "58 make test 2>&1 | tee \$N/log"       0 "$(run_bash "N=$D; make test 2>&1 | tee \$N/log")"

echo "== 차단 — 명령 자리 추적 어긋남 (4차 리뷰 재현분) =="
check "59 입력 fd 지정자 0< 뒤 eval"          2 "$(run_bash "N=$D; 0</dev/null eval :; touch \$N/fd")"
check "60 X+=1 env-prefix 뒤 eval"            2 "$(run_bash "N=$D; X+=1 eval :; touch \$N/pe")"
check "61 역슬래시 이어 붙이기 N\1"           2 "$(run_bash "N1=$D; echo N\1=x; touch \$N1/bs")"

echo "== 차단 — 대상 추출 루프의 같은 어긋남 (5차 리뷰 · 기존 누수) =="
check "62 0</dev/null rm 레포 상대경로"       2 "$(run_bash "0</dev/null rm src/f.txt")"
check "63 X+=1 rm 레포 상대경로"              2 "$(run_bash "X+=1 rm src/f.txt")"

echo "== 차단 — 연산자 뒤 줄바꿈은 이어진 줄 (5차 리뷰 재현분) =="
check "64 false &&⏎N1=D"                      2 "$(run_bash "false &&
N1=$D; touch \$N1.t1")"
check "65 true ||⏎N1=D"                       2 "$(run_bash "true ||
N1=$D; touch \$N1.t2")"
check "66 echo |⏎N1=D"                        2 "$(run_bash "echo |
N1=$D; touch \$N1.t3")"
check "67 대조 — 일반 줄바꿈 뒤 대입은 통과"   0 "$(run_bash "echo a
N1=$D; touch \$N1.t4")"

echo "== 미해석 대체 판정 메시지 — 조치가 「리터럴 절대경로」 인가 (A) =="
run_bash "N=$D; sed 's/a/b/' x > \$N/o" > /dev/null
grep -q '쓰기 대상 경로를 풀지 못해' "$TMP/o.txt" && grep -q '리터럴 절대경로' "$TMP/o.txt"; check "68 미해석 → 분리 메시지" 0 "$?"
run_bash "echo a > $A/src/f.txt" > /dev/null
grep -q 'worktree 진입 필수' "$TMP/o.txt" && ! grep -q '풀지 못해' "$TMP/o.txt"; check "69 대조 — 해석된 레포 대상은 기존 메시지" 0 "$?"

echo "== sed -i 는 편집이다 (C) =="
check "70 sed -i 레포 파일"                   2 "$(run_bash "sed -i 's/x/y/' $A/src/f.txt")"
check "71 sed -i.bak 레포 파일"               2 "$(run_bash "sed -i.bak 's/x/y/' $A/src/f.txt")"
check "72 sed -Ei 결합 옵션"                  2 "$(run_bash "sed -Ei 's/x/y/' $A/src/f.txt")"
check "73 sed --in-place -e 스크립트"         2 "$(run_bash "sed --in-place -e 's/x/y/' $A/src/f.txt")"
check "74 sed -i 상대경로(cwd=레포)"          2 "$(run_bash "sed -i 's/x/y/' src/f.txt")"
check "75 sed -i 면제 경로"                   0 "$(run_bash "sed -i 's/x/y/' $D/f.txt")"
check "76 sed -i 파일 둘 중 하나 레포"        2 "$(run_bash "sed -i -e 's/x/y/' $D/f.txt $A/src/f.txt")"
check "77 xargs sed -i (파일 미상)"           2 "$(run_bash "ls | xargs sed -i 's/x/y/'")"
check "78 대조 — sed -n 읽기"                 0 "$(run_bash "sed -n 1p $A/src/f.txt")"
check "79 대조 — sed 스크립트만 레포 경로처럼" 0 "$(run_bash "sed -e 's/x/y/' -i $D/f.txt")"
check "80 대조 — sed 출력 리다이렉트 면제"    0 "$(run_bash "sed 's/x/y/' $A/src/f.txt > $D/o.txt")"

echo
echo "===== PASS $pass / FAIL $fail ====="
[ "$fail" -eq 0 ]
