#!/usr/bin/env python3
"""jni-drift.py LIB SOURCE_DIR...: how far a source tree's JNI tables are from a built libandroid_runtime's.

A rebuilt library must register exactly the natives the android-all jar's Java declares, and the jar's own build
(an internal branch) has no public tag. This lists the {"name", "signature"} pairs in the sources' JNINativeMethod
tables whose name or signature string is not in the library at all: a cheap lower bound on the drift (a pair the
library has under another class is not noticed).
"""
import pathlib, re, subprocess, sys

lib, dirs = sys.argv[1], sys.argv[2:]
have = set(subprocess.run(["strings", "-a", "-n", "2", lib], capture_output=True, text=True).stdout.split("\n"))
pair = re.compile(r'\{\s*"([A-Za-z_$][\w$]*)"\s*,\s*"(\([^"]*\)[^"]*)"\s*,')
total = missing = 0
files = {}
for d in dirs:
    for f in sorted(pathlib.Path(d).rglob("*.cpp")):
        if not f.is_file():   # a dangling link in a sparse checkout
            continue
        for name, sig in pair.findall(f.read_text(errors="replace")):
            total += 1
            if name not in have or sig not in have:
                missing += 1
                files.setdefault(str(f), []).append(f"{name}{sig}")
for f, ms in files.items():
    print(f"{f}: {len(ms)}: {', '.join(ms[:4])}{' ...' if len(ms) > 4 else ''}")
print(f"{missing} of {total} table entries not found in {lib}")
