#!/usr/bin/env python3
"""agy 교차검증 — 같은 job 을 RENDER(Playwright)와 제미나이(agy)가 따로 잰 결과 JSON 두 개를 대조한다.

사용: python agy-crosscheck.py <job_dir> <render.json> [--repo C:/Works/hongcafe_local_athena]
  <job_dir>/gemini.json  = agy-renderer.sh --job 이 받은 제미나이 결과
  <render.json>          = RENDER 가 같은 스키마로 쓴 결과 (job_dir 밖에 두어 제미나이가 보지 못하게 한다)
결과: <job_dir>/crosscheck.json 저장 + 요약 출력. 어긋남이 0 이면 exit 0, 있으면 exit 1, 입력 오류는 exit 2.

대조 축 (이전 대조에서 어긋났던 것):
  db      — 양쪽 모두 @@aurora_version 값이 있고 DATABASE() 와 hostname 이 같은가
  measures — 같은 id 의 value 가 같은가 (어긋나면 양쪽 basis 를 나란히 보인다)
  code    — 인용한 file:line 의 실제 줄에 인용 문구가 있는가 (양쪽 각각 원본 파일로 재확인)
  cleanup — 임시 관리자 잔여가 양쪽 보고 모두 0 인가
"""
import json, sys, unicodedata
from pathlib import Path

SCHEMA_KEYS = ('db', 'measures', 'code_quotes', 'temp_admin_left')

def norm(v):
    if isinstance(v, str):
        s = unicodedata.normalize('NFKC', v).strip().replace(',', '')
        try: return float(s) if '.' in s else int(s)
        except ValueError: return s
    if isinstance(v, float) and v.is_integer(): return int(v)
    if isinstance(v, list): return [norm(x) for x in v]
    if isinstance(v, dict): return {k: norm(x) for k, x in v.items()}
    return v

def load(p):
    d = json.load(open(p, encoding='utf-8'))
    miss = [k for k in SCHEMA_KEYS if k not in d]
    if miss: raise SystemExit(f'{p}: 스키마 키 없음 {miss}')
    return d

def check_quotes(side, quotes, repo):
    bad = []
    for q in quotes:
        f = repo / q['file']; line = int(q['line'])
        if not f.is_file(): bad.append({**q, 'side': side, 'why': 'file 없음'}); continue
        lines = f.read_text(encoding='utf-8', errors='replace').splitlines()
        actual = lines[line - 1] if 0 < line <= len(lines) else ''
        if ' '.join(q['text'].split()) not in ' '.join(actual.split()):
            bad.append({**q, 'side': side, 'why': 'line 불일치', 'actual': actual.strip()[:160]})
    return bad

def main():
    args = sys.argv[1:]
    repo = Path('C:/Works/hongcafe_local_athena')
    if '--repo' in args:
        i = args.index('--repo'); repo = Path(args[i + 1]); del args[i:i + 2]
    if len(args) != 2: print(__doc__); sys.exit(2)
    job_dir = Path(args[0])
    g, r = load(job_dir / 'gemini.json'), load(args[1])
    out = {'db': [], 'measures': [], 'code': [], 'cleanup': []}

    for side, d in (('gemini', g), ('render', r)):
        if not str(d['db'].get('aurora_version') or '').strip(): out['db'].append(f'{side}: aurora_version 없음 (샌드박스 의심)')
        if d['db'].get('database') != 'athena_dev': out['db'].append(f"{side}: database={d['db'].get('database')}")
    if g['db'].get('hostname') != r['db'].get('hostname'): out['db'].append(f"hostname 다름 gemini={g['db'].get('hostname')} render={r['db'].get('hostname')}")

    gm = {m['id']: m for m in g['measures']}; rm = {m['id']: m for m in r['measures']}
    for i in sorted(set(gm) | set(rm)):
        a, b = gm.get(i), rm.get(i)
        if a is None or b is None: out['measures'].append({'id': i, 'why': 'gemini 누락' if a is None else 'render 누락'}); continue
        if norm(a.get('value')) != norm(b.get('value')):
            out['measures'].append({'id': i, 'gemini': a.get('value'), 'render': b.get('value'), 'gemini_basis': a.get('basis'), 'render_basis': b.get('basis')})

    out['code'] = check_quotes('gemini', g['code_quotes'], repo) + check_quotes('render', r['code_quotes'], repo)
    for side, d in (('gemini', g), ('render', r)):
        if norm(d['temp_admin_left']) != 0: out['cleanup'].append(f"{side}: temp_admin_left={d['temp_admin_left']}")

    n = sum(len(v) for v in out.values())
    out['summary'] = {'mismatch': n, 'measures_compared': len(set(gm) & set(rm)), 'quotes_checked': len(g['code_quotes']) + len(r['code_quotes'])}
    json.dump(out, open(job_dir / 'crosscheck.json', 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(json.dumps(out, ensure_ascii=False, indent=1))
    sys.exit(0 if n == 0 else 1)

if __name__ == '__main__':
    main()
