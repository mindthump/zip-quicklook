"""Compare ziptoc's listing of tar and 7z archives with other tools' (names, sizes, dates).

compare.py ziptoc archive...
"""
import datetime, re, shutil, subprocess, sys, tarfile, unicodedata


def run(*cmd):
    return subprocess.run(cmd, capture_output=True, text=True, encoding='utf-8', check=True).stdout


def ours(tool, path):
    body = run(tool, path).split('\n---------')[1].split('\n', 1)[1]
    return [(m[4].rstrip('/'), int(m[1]), m[2], m[3])
            for m in (re.match(r' *(\d+)  (.{10}) (.{5})   (.*)', line) for line in body.splitlines())]


def bsdtar(path):
    rows = []
    for line in run('/usr/bin/tar', '-tvf', path).splitlines():
        f = line.split(None, 8)
        day = datetime.datetime.strptime(' '.join(f[5:8]), '%b %d %Y')  # fixtures are old enough to show the year
        name = re.sub(r' (->|link to) .*', '', f[8])
        # macOS tar prints decomposed accents, whatever the archive holds.
        name = unicodedata.normalize('NFC', name)
        rows.append((name.rstrip('/'), int(f[4]), day.strftime('%m-%d-%Y')))
    return rows


def python_tar(path):
    with tarfile.open(path) as t:
        return [(m.name.rstrip('/'), m.size, *datetime.datetime.fromtimestamp(int(m.mtime)).strftime('%m-%d-%Y %H:%M').split())
                for m in t]


def seven_zip(path):
    rows = []
    for block in run('7zz', 'l', '-slt', '-ba', '-psecret', path).strip().split('\n\n'):
        f = dict(line.split(' = ', 1) for line in block.splitlines() if ' = ' in line)
        y, m, d, hm = re.match(r'(\d+)-(\d+)-(\d+) (\d+:\d+)', f['Modified']).groups()
        rows.append((f['Path'], int(f['Size']), f'{m}-{d}-{y}', hm))
    return rows


tool, *paths = sys.argv[1:]
failed = False
for path in paths:
    got = ours(tool, path)
    checks = {'bsdtar': ([r[:3] for r in got], bsdtar(path))}
    if not path.endswith('.7z'):
        checks['tarfile'] = (got, python_tar(path))
    elif shutil.which('7zz'):
        checks['7zz'] = (got, seven_zip(path))
    for name, (a, b) in checks.items():
        ok = bool(a) and a == b
        failed |= not ok
        print('ok  ' if ok else 'FAIL', path.rsplit('/', 1)[-1], f'(vs {name}, {len(a)} entries)')
        if not ok:
            print(*[f'  ours {x}\n  want {y}' for x, y in zip(a, b) if x != y][:5], f'  counts {len(a)} {len(b)}', sep='\n')
sys.exit(failed)
