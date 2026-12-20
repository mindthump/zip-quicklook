#!/usr/bin/env bash
# Rebuild the tar, 7z and single-file fixtures. Needs bsdtar (macOS tar), python3 and 7zz.
set -euo pipefail
cd "$(dirname "$0")/fixtures"
out=$PWD
src=$(mktemp -d); trap 'rm -rf "${src:?}"' EXIT
export COPYFILE_DISABLE=1 TZ=America/Los_Angeles
cd "$src"
long=$(printf 'a-long-folder-name-%02d/' 1 2 3 4 5 6 7)
mkdir -p docs "$long"
printf 'hello hello hello\n%.0s' {1..400} > docs/readme.txt
echo 'notes' > 'Café – notes.md'
echo 'deep' > "${long}file.txt"
: > empty.txt
ln -s docs/readme.txt link
ln docs/readme.txt hard.txt
touch -t 202001021530 docs/readme.txt empty.txt; touch -t 202107040915 'Café – notes.md' "${long}file.txt"
touch -h -t 202001021530 link
find . -type d -exec touch -t 202107040915 {} +
all=(docs "Café – notes.md" a-long-folder-name-01 empty.txt link hard.txt)

rm -f "${out:?}"/*.{tar,tgz,tar.*,7z,gz,bz2,xz}
tar --format gnutar -cf "$out/gnu.tar" "${all[@]}"
tar --format pax -cf "$out/pax.tar" "${all[@]}"
tar --format ustar -czf "$out/ustar.tgz" "${all[@]}"
tar --format pax -czf "$out/pax.tar.gz" "${all[@]}"
tar --format gnutar -cjf "$out/gnu.tar.bz2" "${all[@]}"
tar --format pax -cJf "$out/pax.tar.xz" "${all[@]}"
# A sparse file: the size stored in the header is far smaller than the real one.
python3 -c 'f=open("sparse.bin","wb"); f.write(b"x"*4096); f.seek(50<<20); f.write(b"y"*4096)'
touch -t 202001021530 sparse.bin
tar --format pax -czf "$out/sparse.tar.gz" sparse.bin empty.txt

z() { 7zz a -bso0 -bsp0 "$@" docs 'Café – notes.md' a-long-folder-name-01 empty.txt; }
z "$out/basic.7z"
z -mhc=off -ms=off "$out/plainheader.7z"
z -mf=BCJ2 "$out/bcj2.7z"
z -psecret "$out/encrypted.7z"
z -psecret -mhe=on "$out/encryptednames.7z"
# 7zz always packs the header with LZMA, so repack a plain one with LZMA2.
python3 - "$out/plainheader.7z" "$out/lzma2header.7z" <<'P'
import lzma, struct, sys, zlib
d = open(sys.argv[1], 'rb').read()
off, size = struct.unpack('<QQ', d[12:28])
header = d[32+off:32+off+size]
packed = lzma.compress(header, lzma.FORMAT_RAW, filters=[{'id': lzma.FILTER_LZMA2, 'preset': 6}])
num = lambda n: b'\xff' + struct.pack('<Q', n)
enc = (b'\x17\x06' + num(off) + b'\x01\x09' + num(len(packed)) + b'\x00'
       + b'\x07\x0b\x01\x00\x01\x21\x21\x01\x18\x0c' + num(size) + b'\x00\x00')
start = struct.pack('<QQI', off + len(packed), len(enc), zlib.crc32(enc))
open(sys.argv[2], 'wb').write(d[:8] + struct.pack('<I', zlib.crc32(start)) + start + d[32:32+off] + packed + enc)
P

cp docs/readme.txt note.txt; touch -t 202001021530 note.txt
gzip -c note.txt > "$out/renamed.gz"
gzip -n < note.txt > "$out/noname.txt.gz"
cat "$out/noname.txt.gz" "$out/noname.txt.gz" > "$out/twice.txt.gz"
bzip2 -c note.txt > "$out/note.txt.bz2"
python3 -c 'import lzma,sys; sys.stdout.buffer.write(lzma.compress(open("note.txt","rb").read()))' > "$out/note.txt.xz"
