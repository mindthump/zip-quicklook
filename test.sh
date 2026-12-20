#!/usr/bin/env bash
# Build the ziptoc CLI from the same parsers and compare it with unzip, tar, Python's tarfile and 7zz on the fixtures.
# Needs only the Command Line Tools (swiftc, unzip, python3); 7zz is used if installed.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build/test
swiftc -O -I Modules -o build/test/ziptoc Shared/*.swift Tools/ziptoc/main.swift

# A ZIP64 archive with 70,000 entries is too big to keep in the repo, so make it here.
[[ -f build/test/many.zip ]] || python3 -c '
import zipfile, sys
with zipfile.ZipFile(sys.argv[1], "w", allowZip64=True) as z:
    for i in range(70000): z.writestr(f"f{i:05d}", b"")
' build/test/many.zip
# The same entries as a 7z, for a header big enough to exercise the LZMA decoder.
[[ -f build/test/many.7z ]] || tar --format 7zip -cf build/test/many.7z @build/test/many.zip

# A fixed zone unlike the fixtures' own, so timestamps stored in UTC have to be converted.
export TZ=Asia/Tokyo

fail=0
for f in Tests/fixtures/*.zip build/test/many.zip "$@"; do
    name=$(basename "$f")
    if [[ $name == notzip.zip ]]; then
        rc=0; build/test/ziptoc "$f" >/dev/null 2>&1 || rc=$?
        if [[ $rc == 1 ]]; then echo "ok   $name (rejected)"
        else echo "FAIL $name (should be rejected, exit $rc)"; fail=1; fi
        continue
    fi
    if [[ $name == overflow-*.zip ]]; then
        # Sizes or offsets near 2^64: any clean exit will do, a crash (exit > 128) won't.
        rc=0; build/test/ziptoc --html "$f" >/dev/null 2>&1 || rc=$?
        if (( rc <= 1 )); then echo "ok   $name (no crash)"
        else echo "FAIL $name (exit $rc)"; fail=1; fi
        continue
    fi
    if [[ $name == cp437.zip ]]; then
        # unzip prints the raw byte; we decode code page 437, so check the name directly.
        if build/test/ziptoc "$f" | grep -q 'naïve.txt'; then echo "ok   $name (decoded CP437)"
        else echo "FAIL $name"; build/test/ziptoc "$f"; fail=1; fi
        continue
    fi
    # Compare the entry lines only (length, date, time, name); unzip's header and
    # warnings (e.g. for prepended data) differ in ways that don't matter.
    # Apple's unzip prints each non-ASCII byte as "?", so do the same to ours.
    want=$({ LC_ALL=C unzip -l "$f" 2>/dev/null || true; } | LC_ALL=C awk '/^-{9}/{n++; next} n==1')
    got=$(build/test/ziptoc "$f" | LC_ALL=C tr '\200-\377' '?' | LC_ALL=C awk '/^-{9}/{n++; next} n==1')
    if [[ "$want" == "$got" ]]; then echo "ok   $name"
    else echo "FAIL $name"; diff <(echo "$want") <(echo "$got") | head -20 || true; fail=1; fi
done
if build/test/ziptoc Tests/fixtures/basic.zip | grep -q 'Café – notes.md'; then echo "ok   basic.zip (UTF-8 name)"
else echo "FAIL basic.zip (UTF-8 name)"; fail=1; fi

export LC_ALL=en_US.UTF-8
python3 Tests/compare.py build/test/ziptoc Tests/fixtures/{*.tar,*.tgz,*.tar.*,basic.7z,plainheader.7z,lzma2header.7z,bcj2.7z,encrypted.7z} || fail=1

# expect FILE TEXT...: the HTML preview contains each text.
expect() {
    local f=$1 html; shift
    html=$(build/test/ziptoc --html "$f" 2>&1) || true
    for text in "$@"; do
        if [[ $html == *"$text"* ]]; then echo "ok   $(basename "$f") ($text)"
        else echo "FAIL $(basename "$f") (no \"$text\")"; fail=1; fi
    done
}
expect build/test/many.7z '70,000 files' f19999
expect Tests/fixtures/encrypted.7z 'encrypted entries'
expect Tests/fixtures/encryptednames.7z 'file names in this archive are encrypted'
expect Tests/fixtures/renamed.gz '>note.txt<' '>7200<' '01-03-2020'
expect Tests/fixtures/noname.txt.gz '>noname.txt<' '>7200<'
expect Tests/fixtures/twice.txt.gz '>14400<'
expect Tests/fixtures/note.txt.bz2 '>note.txt<' '>7200<'
expect Tests/fixtures/note.txt.xz '>note.txt<' '>7200<'

# Cut off inside a file: what was read is listed, with a warning.
head -c 6000 Tests/fixtures/gnu.tar > build/test/cut.tar
expect build/test/cut.tar docs/readme.txt 'truncated or damaged'

# 3 GB of zeros in a small file: reading stops at the limit.
[[ -f build/test/huge.tgz && -f build/test/huge.gz ]] || python3 -c '
import gzip, sys, tarfile
zeros = gzip.compress(bytes(1 << 26))
info = tarfile.TarInfo("huge.bin"); info.size = 48 << 26
last = tarfile.TarInfo("unreached.txt")
with open(sys.argv[1], "wb") as f: f.write(gzip.compress(info.tobuf()) + zeros * 48 + gzip.compress(last.tobuf() + bytes(1024)))
with open(sys.argv[2], "wb") as f: f.write(zeros * 48)
' build/test/huge.tgz build/test/huge.gz
expect build/test/huge.tgz huge.bin 'too large to read in full'
expect build/test/huge.gz 'comes from the end of the gzip file'

# Damaged files may be rejected or partly listed, but must never crash.
python3 Tests/fuzz.py Tests/fixtures build/test/fuzz
rc=0; build/test/ziptoc --html build/test/fuzz/* >/dev/null 2>build/test/fuzz.log || rc=$?
if (( rc <= 1 )); then echo "ok   $(ls build/test/fuzz | wc -l | tr -d ' ') damaged files (no crash)"
else echo "FAIL damaged files (exit $rc)"; tail -3 build/test/fuzz.log; fail=1; fi

build/test/ziptoc --html Tests/fixtures/basic.zip > build/test/basic.html
echo "HTML sample: build/test/basic.html"
exit $fail
