#!/usr/bin/env python3
"""Removes the device-only blocks from project.yml before 'xcodegen generate' in the Simulator workflow.

llama.swift ships llama.cpp as a binary XCFramework without an iOS Simulator slice, so the Simulator build leaves it
out; the app code checks canImport(LlamaSwift) and the onboard engine reports itself unavailable there.
Blocks are delimited by '# >>> device-only' and '# <<< device-only' comment lines.
"""
import sys

path = sys.argv[1] if len(sys.argv) > 1 else "project.yml"
out, skipping, removed = [], False, 0
for line in open(path):
    tag = line.strip()
    if tag.startswith("# >>> device-only"):
        skipping = True; continue
    if tag.startswith("# <<< device-only"):
        skipping = False; continue
    if skipping:
        removed += 1; continue
    out.append(line)
assert not skipping, "unterminated device-only block"
open(path, "w").write("".join(out))
print("strip_device_only: removed %d lines from %s" % (removed, path))
