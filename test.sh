#!/usr/bin/env bash
# Build the ziptoc CLI from the same parser and compare it with `unzip -l` on the fixtures.
# Needs only the Command Line Tools (swiftc, unzip, python3).
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build/test
swiftc -O -o build/test/ziptoc Shared/ZipDirectory.swift Shared/TOCRenderer.swift Tools/ziptoc/main.swift

# A ZIP64 archive with 70,000 entries is too big to keep in the repo, so make it here.
[[ -f build/test/many.zip ]] || python3 -c '
import zipfile, sys
with zipfile.ZipFile(sys.argv[1], "w", allowZip64=True) as z:
    for i in range(70000): z.writestr(f"f{i:05d}", b"")
' build/test/many.zip

fail=0
for f in Tests/fixtures/*.zip build/test/many.zip "$@"; do
    name=$(basename "$f")
    if [[ $name == notzip.zip ]]; then
        if build/test/ziptoc "$f" >/dev/null 2>&1; then echo "FAIL $name (should be rejected)"; fail=1
        else echo "ok   $name (rejected)"; fi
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
    want=$(unzip -l "$f" 2>/dev/null | awk '/^-{9}/{n++; next} n==1')
    got=$(build/test/ziptoc "$f" | awk '/^-{9}/{n++; next} n==1')
    if [[ "$want" == "$got" ]]; then echo "ok   $name"
    else echo "FAIL $name"; diff <(echo "$want") <(echo "$got") | head -20; fail=1; fi
done
build/test/ziptoc --html Tests/fixtures/basic.zip > build/test/basic.html
echo "HTML sample: build/test/basic.html"
exit $fail
