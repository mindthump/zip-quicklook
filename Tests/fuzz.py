"""Write damaged copies of every fixture: cut short, and with bytes changed (checksums repaired,
so that the damage gets past them to the parsers).   fuzz.py fixtures-dir output-dir"""
import pathlib, random, struct, sys, tarfile, zlib

rng = random.Random(1)
src, out = map(pathlib.Path, sys.argv[1:])
out.mkdir(parents=True, exist_ok=True)
for f in sorted(p for p in src.iterdir() if not p.name.startswith('.')):
    data = f.read_bytes()
    heads = []
    if f.suffix == '.tar':
        with tarfile.open(f) as t:
            heads = [m.offset for m in t]
    for i in range(40):
        (out / f'cut{i:03}-{f.name}').write_bytes(data[:rng.randrange(len(data))])
    for i in range(200):
        d = bytearray(data)
        start = 0
        if f.suffix == '.7z':
            off, size = struct.unpack('<QQ', data[12:28])
            # Aim at the header, or at the packed header just before it.
            start = 32 + off - (200 if i % 2 else 0)
        for _ in range(rng.choice((1, 1, 2, 8))):
            at = rng.choice(heads) + rng.randrange(512) if heads and i % 4 else rng.randrange(max(start, 0), len(d))
            d[at] = rng.choice((0, 1, 0x7F, 0x80, 0xFF, rng.randrange(256)))
        if f.suffix == '.7z':
            d[28:32] = struct.pack('<I', zlib.crc32(d[32+off:32+off+size]))
        for h in heads:
            d[h+148:h+156] = b' ' * 8
            d[h+148:h+156] = b'%06o\0 ' % sum(d[h:h+512])
        (out / f'bad{i:03}-{f.name}').write_bytes(d)
